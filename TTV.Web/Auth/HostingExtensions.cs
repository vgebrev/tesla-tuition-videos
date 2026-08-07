using Duende.IdentityServer;
using Duende.IdentityServer.Services;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Serilog;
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
    public static WebApplication ConfigureServices(this WebApplicationBuilder builder)
    {
        var migrationsAssembly = typeof(Program).Assembly.GetName().Name;
        var connectionString = builder.Configuration.GetConnectionString("IdentityServer");

        // Configure Identity Server settings
        builder.Services.Configure<IdentityServerSettings>(builder.Configuration.GetSection("IdentityServerSettings"));
        builder.Services.AddScoped<Config>();

        builder.Services.AddTtvForwardedHeaders(builder.Configuration);
        builder.Services.AddTtvDataProtection(builder.Configuration);

        builder.Services.AddSingleton<ICorsPolicyService>((container) =>
        {
            var logger = container.GetRequiredService<ILogger<DefaultCorsPolicyService>>();
            return new DefaultCorsPolicyService(logger)
            {
                // GetSection(...).Get<string[]>(), not GetValue<string[]>(): GetValue reads
                // section.Value, which is null for an array section, so this silently bound to
                // null and IdentityServer's own CORS check allowed nothing. It went unnoticed
                // because the blanket AllowAnyOrigin in ConfigurePipeline masks it.
                AllowedOrigins = builder.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>() ?? []
            };
        });
        builder.Services.AddRazorPages();
        builder.Services.AddDbContext<ApplicationDbContext>(options =>
            options.UseSqlServer(connectionString));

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
        app.UseSerilogRequestLogging();
        app.UseCors(app => app.AllowAnyHeader().AllowAnyMethod().AllowAnyOrigin());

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
                context.Response.Headers.Append("Content-Security-Policy", $"default-src 'self' data: gap: https://ssl.gstatic.com 'unsafe-eval'; connect-src 'self' wss:; style-src 'self' https://fonts.googleapis.com; font-src 'self' data: https://fonts.gstatic.com; img-src 'self' data: content: https:; media-src *; script-src 'self' 'unsafe-eval'; frame-ancestors 'self' {string.Join(" ", allowedCorsOrigins)}");
            }
            await next();
        });
        app.UseStaticFiles();
        app.UseRouting();
        app.UseIdentityServer();
        app.UseAuthorization();

        app.MapRazorPages()
            .RequireAuthorization();

        return app;
    }
}