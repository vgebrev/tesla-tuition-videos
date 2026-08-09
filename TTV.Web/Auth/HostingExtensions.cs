using Duende.IdentityServer;
using Duende.IdentityServer.Services;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.EntityFrameworkCore;
using Serilog;
using Serilog.Events;
using System.Globalization;
using System.Threading.RateLimiting;
using TTV.Application;
using TTV.Application.BackgroundJobs;
using TTV.Application.Managers;
using TTV.Domain.DomainServices;
using TTV.Domain.DomainServices.BackgroundJobs;
using TTV.Infrastructure.BackgroundJobs;
using TTV.Infrastructure.DataAccess;
using TTV.Infrastructure.Notifications;
using TTV.Infrastructure.Notifications.Email;
using TTV.Infrastructure.Notifications.Templates;
using TTV.Web.Auth.Data;
using TTV.Web.Auth.Models;
using TTV.Web.Hosting;

namespace TTV.Web.Auth;

internal static class HostingExtensions
{
    /// <summary>Partition key for requests the credentials policy deliberately does not limit.</summary>
    private const string NoLimiterPartition = "none";

    public static WebApplication ConfigureServices(this WebApplicationBuilder builder)
    {
        var migrationsAssembly = typeof(Program).Assembly.GetName().Name;
        var connectionString = builder.Configuration.GetConnectionString("IdentityServer");

        // Configure Identity Server settings
        builder.Services.Configure<IdentityServerSettings>(builder.Configuration.GetSection("IdentityServerSettings"));
        builder.Services.AddScoped<Config>();

        builder.Services.AddTtvForwardedHeaders(builder.Configuration);
        builder.Services.AddTtvDataProtection(builder.Configuration);

        // Read once and share. IdentityServer's own CORS check and the CORS middleware policy below
        // have to agree, and two separate reads of the same key is how they stop agreeing.
        var allowedOrigins = builder.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>() ?? [];

        builder.Services.AddSingleton<ICorsPolicyService>((container) =>
        {
            var logger = container.GetRequiredService<ILogger<DefaultCorsPolicyService>>();
            return new DefaultCorsPolicyService(logger)
            {
                // GetSection(...).Get<string[]>(), not GetValue<string[]>(): GetValue reads
                // section.Value, which is null for an array section, so this silently bound to
                // null and IdentityServer's own CORS check allowed nothing.
                AllowedOrigins = allowedOrigins
            };
        });

        // Mirrors the API's policy (TTV.Web/Api/Program.cs). A *default* policy specifically, so
        // the pipeline can call the parameterless UseCors() — see the note there for why that
        // matters to IdentityServer.
        builder.Services.AddCors(options =>
        {
            options.AddDefaultPolicy(policy => policy.WithOrigins(allowedOrigins).AllowAnyHeader().AllowAnyMethod());
        });
        builder.Services.AddRateLimiter(options =>
        {
            options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;

            options.AddPolicy(RateLimitPolicies.Credentials, context =>
            {
                // Submissions only. The GET of a login page is ordinary navigation — a user
                // reloading, or bouncing through an OIDC redirect — and counting it would spend
                // the budget on traffic that cannot guess a password.
                if (!HttpMethods.IsPost(context.Request.Method))
                {
                    return RateLimitPartition.GetNoLimiter(NoLimiterPartition);
                }

                // RemoteIpAddress is the real client here: UseForwardedHeaders runs first, and on
                // IIS in-process ANCM supplies it directly. If it is somehow unavailable, fail
                // *open* rather than partitioning every caller into one shared bucket — that would
                // turn a hosting misconfiguration into a site-wide lockout.
                var clientIp = context.Connection.RemoteIpAddress;
                if (clientIp is null)
                {
                    return RateLimitPartition.GetNoLimiter(NoLimiterPartition);
                }

                return RateLimitPartition.GetFixedWindowLimiter(clientIp.ToString(), _ => new FixedWindowRateLimiterOptions
                {
                    // Deliberately generous. Credential stuffing runs to thousands of attempts, so
                    // 4/minute stops it dead, while leaving room for a school or office behind a
                    // single NAT address to log a class in without tripping the limit.
                    PermitLimit = 20,
                    Window = TimeSpan.FromMinutes(5),
                    QueueLimit = 0
                });
            });

            options.OnRejected = (context, _) =>
            {
                if (context.Lease.TryGetMetadata(MetadataName.RetryAfter, out var retryAfter))
                {
                    context.HttpContext.Response.Headers.RetryAfter =
                        ((int)retryAfter.TotalSeconds).ToString(CultureInfo.InvariantCulture);
                }

                // Warning, not Information: this is the signal that someone is working through a
                // credential list, and it is the only place that would show up.
                context.HttpContext.RequestServices
                    .GetRequiredService<ILogger<RateLimiterOptions>>()
                    .LogWarning("Rate limit rejected {Method} {Path} from {ClientIp}",
                        context.HttpContext.Request.Method,
                        context.HttpContext.Request.Path,
                        context.HttpContext.Connection.RemoteIpAddress);

                return ValueTask.CompletedTask;
            };
        });

        builder.Services.AddRazorPages();
        builder.Services.AddDbContext<ApplicationDbContext>(options =>
            options.UseSqlServer(connectionString));

        // Reports the identity database, not just the process. The host's monitoring probes this in
        // place of a Docker healthcheck — the chiseled runtime image has no shell and no curl, so
        // there is nothing inside the container that could run one.
        builder.Services.AddHealthChecks().AddCheck<IdentityDatabaseHealthCheck>("identity-database");

        builder.Services.AddIdentity<ApplicationUser, ApplicationRole>()
            .AddEntityFrameworkStores<ApplicationDbContext>()
            .AddDefaultTokenProviders();

        builder.Services
            .AddIdentityServer(options =>
            {
                options.Events.RaiseErrorEvents = true;
                options.Events.RaiseInformationEvents = true;
                options.Events.RaiseFailureEvents = true;
                options.Events.RaiseSuccessEvents = true;

                // see https://docs.duendesoftware.com/identityserver/v6/fundamentals/resources/
                options.EmitStaticAudienceClaim = true;
            })
            .AddConfigurationStore(options =>
            {
                options.DefaultSchema = "auth_cfg";
                options.ConfigureDbContext = b => b.UseSqlServer(connectionString,
                    sql => sql.MigrationsAssembly(migrationsAssembly));
            })
            .AddOperationalStore(options =>
            {
                options.DefaultSchema = "auth_ops";
                options.ConfigureDbContext = b => b.UseSqlServer(connectionString,
                    sql => sql.MigrationsAssembly(migrationsAssembly));
            })
            .AddAspNetIdentity<ApplicationUser>()
            .AddProfileService<CustomProfileService>();

        var authBuilder = builder.Services.AddAuthentication();
        
        if (builder.Configuration["Authentication:Google:Enabled"] == "True")
        {
            authBuilder.AddGoogle("Google", options =>
            {
                options.SignInScheme = IdentityServerConstants.ExternalCookieAuthenticationScheme;
                options.SaveTokens = true;
                options.ClientId = builder.Configuration["Authentication:Google:ClientId"];
                options.ClientSecret = builder.Configuration["Authentication:Google:ClientSecret"];
            });
        }
        if (builder.Configuration["Authentication:Facebook:Enabled"] == "True")
        {
            authBuilder.AddFacebook("Facebook", options =>
                {
                    options.SignInScheme = IdentityServerConstants.ExternalCookieAuthenticationScheme;

                    options.AppId = builder.Configuration["Authentication:Facebook:AppId"];
                    options.AppSecret = builder.Configuration["Authentication:Facebook:AppSecret"];
                });
        }
        
        // TTV Services (for password reset)
        builder.Services.AddDbContextFactory<DataContext>(options => options.UseSqlServer(builder.Configuration.GetConnectionString("DataContext")));

        builder.Services.AddScoped<IEmailSender, EmailSender>();
        builder.Services.AddScoped<INotificationBuilder, NotificationBuilder>();
        builder.Services.AddScoped<INotificationManager, NotificationManager>();
        builder.Services.AddScoped<INotificationSender, EmailNotificationSender>();
        builder.Services.AddScoped<ITemplateRenderer, TemplateRenderer>();
        builder.Services.AddScoped<IUnitOfWorkFactory, UnitOfWorkFactory>();

        // Background jobs
        builder.Services.AddSingleton<IBackgroundJobQueue, BackgroundJobQueue>();
        builder.Services.AddHostedService<BackgroundJobService>();
        builder.Services.AddScoped<CreatePasswordResetNotification>();
        builder.Services.AddScoped<SendNotification>();

        builder.Services.Configure<SystemSettings>(builder.Configuration.GetSection(nameof(SystemSettings)));
        builder.Services.Configure<IdentityOptions>(options =>
        {
            options.Password.RequireDigit = false;
            options.Password.RequireLowercase = false;
            options.Password.RequireNonAlphanumeric = false;
            options.Password.RequireUppercase = false;
            options.Password.RequiredLength = 1;
            options.Password.RequiredUniqueChars = 1;
        });

        return builder.Build();
    }

    public static WebApplication ConfigurePipeline(this WebApplication app)
    {
        // First, before anything reads the scheme. IdentityServer derives its issuer and the URLs
        // in the discovery document from Request.Scheme, so behind a TLS-terminating proxy it
        // advertises http:// endpoints and clients reject the flow.
        app.UseForwardedHeaders();
        app.UseSerilogRequestLogging(options =>
        {
            // Must stay false — the query string on the authorize endpoint carries the full OIDC
            // request, and on the API's media endpoints it carries a bearer token. It is the
            // default; pinned so that enabling it is a deliberate act rather than an easy one.
            options.IncludeQueryInRequestPath = false;

            // Serilog's default, plus one exception: the health probe. At one call every thirty
            // seconds it is thousands of identical lines a day, enough to push genuine history out
            // of the retained files. Verbose is below the configured minimum, so those lines are
            // dropped — but a probe that fails still logs, because the status check comes first.
            options.GetLevel = (httpContext, _, exception) =>
                exception is not null || httpContext.Response.StatusCode > 499
                    ? LogEventLevel.Error
                    : httpContext.Request.Path.StartsWithSegments(HealthEndpoints.Path, StringComparison.OrdinalIgnoreCase)
                        ? LogEventLevel.Verbose
                        : LogEventLevel.Information;
        });

        if (!app.Environment.IsDevelopment())
        {
            app.UseHsts();
        }

        app.UseTtvSecurityHeaders();

        // Parameterless, and that is the whole point. UseCors(Action<CorsPolicyBuilder>) builds a
        // policy inline and applies it directly, which never consults ICorsPolicyProvider — and
        // IdentityServer implements its per-client CORS by *decorating* that provider. So the old
        // inline AllowAnyOrigin here did not merely widen the policy, it meant Duende's
        // ICorsPolicyService was dead code. Resolving the default policy through the provider puts
        // it back in the path.
        app.UseCors();

        if (app.Environment.IsDevelopment())
        {
            app.UseDeveloperExceptionPage();
        }
        var allowedCorsOrigins = app.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>();
        app.Use(async (context, next) =>
        {
            // IdentityServer's protocol endpoints (the check-session iframe, form-post callbacks)
            // serve inline scripts and publish a matching sha256 CSP hash themselves, computed from
            // the script at runtime. Duende only emits that header when one is not already present,
            // so setting ours here would suppress it and the browser would block the script. Leave
            // those responses alone — Duende's own policy is the stricter one anyway
            // (default-src 'none'), and a hash hard-coded here goes stale on every Duende upgrade.
            if (!context.Request.Path.StartsWithSegments("/connect"))
            {
                // Deferred to OnStarting, and only applied if nothing else has set one. Appending
                // it inline here suppressed the SecurityHeaders attribute on the Razor pages: that
                // attribute runs later (OnResultExecuting) and guards on ContainsKey, so it found
                // this header already present and skipped its own. The result was that login,
                // register and password reset — the pages most worth protecting — ran on this
                // permissive policy instead of the strict one written for them
                // (default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'self').
                // Now this is the fallback for everything that has no policy of its own.
                context.Response.OnStarting(() =>
                {
                    if (!context.Response.Headers.ContainsKey("Content-Security-Policy"))
                    {
                        context.Response.Headers.Append("Content-Security-Policy", $"default-src 'self' data: gap: https://ssl.gstatic.com 'unsafe-eval'; connect-src 'self' wss:; style-src 'self' https://fonts.googleapis.com; font-src 'self' data: https://fonts.gstatic.com; img-src 'self' data: content: https:; media-src *; script-src 'self' 'unsafe-eval'; frame-ancestors 'self' {string.Join(" ", allowedCorsOrigins)}");
                    }
                    return Task.CompletedTask;
                });
            }
            await next();
        });
        app.UseStaticFiles();
        app.UseRouting();
        // After UseRouting, or the endpoint's [EnableRateLimiting] metadata has not been resolved
        // yet and the policy silently never applies.
        app.UseRateLimiter();
        app.UseIdentityServer();
        app.UseAuthorization();

        app.MapRazorPages()
            .RequireAuthorization();

        // Mapped separately, so RequireAuthorization above does not reach it — the host's monitoring
        // has no credentials and should not need any. Reachable only on the loopback-published
        // container port, and the response is the health status and nothing else.
        app.MapHealthChecks(HealthEndpoints.Path);

        return app;
    }
}