using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.Tokens;
using Serilog;
using Serilog.Events;
using TTV.Infrastructure.DataAccess;
using TTV.Web.Api;
using TTV.Web.Hosting;

// Console only. This runs before configuration is read, so a file sink here writes to Logs/ under
// the content root unconditionally — which throws on a read-only container filesystem, at the one
// moment when the logger that would explain why does not exist yet. The configured sinks in
// appsettings.json replace this as soon as UseSerilog runs.
Log.Logger = new LoggerConfiguration()
    .WriteTo.Console()
    .Enrich.FromLogContext()
    .CreateBootstrapLogger();

// The time zone is worth stating explicitly: the domain records timestamps with DateTime.Now, so
// every PlacedOn, IssuedAt and CreatedOn is in whatever local zone the process happens to have.
// A container without TZ set is UTC, which is silently two hours off for this business.
Log.Information("Starting TTV.Web.Api (time zone {TimeZone}, UTC offset {UtcOffset})",
    TimeZoneInfo.Local.Id, TimeZoneInfo.Local.GetUtcOffset(DateTime.UtcNow));
try
{
    var builder = WebApplication.CreateBuilder(args);

    builder.Host.UseSerilog((context, services, configuration) => configuration
        .ReadFrom.Configuration(context.Configuration)
        .Enrich.FromLogContext());

    builder.Services.AddTtvForwardedHeaders(builder.Configuration);
    builder.Services.AddTtvDataProtection(builder.Configuration);

    builder.Services.AddCors(options =>
    {
        options.AddDefaultPolicy(policy =>
        {
            var allowedOrigins = builder.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>();
            policy.WithOrigins(allowedOrigins ?? []).AllowAnyHeader().AllowAnyMethod();
        });
    });

    builder.Services.AddControllers();
    builder.Services.AddEndpointsApiExplorer();
    builder.Services.AddSwaggerGen();

    builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme)
        .AddJwtBearer(JwtBearerDefaults.AuthenticationScheme, options =>
        {
            options.Authority = builder.Configuration["IdentityServer:Authority"];
            options.TokenValidationParameters = new TokenValidationParameters()
            {
                ValidAudience = builder.Configuration["IdentityServer:Audience"],
                ValidIssuer = builder.Configuration["IdentityServer:Authority"],
                ValidTypes = ["at+jwt"],
            };
        });
    builder.Services.AddHttpContextAccessor();
    builder.Services.AddTtvRateLimiter();

    // Reports the database, not just the process. The host's monitoring probes this in place of a
    // Docker healthcheck — the chiseled runtime image has no shell and no curl, so there is nothing
    // inside the container that could run one.
    builder.Services.AddHealthChecks().AddCheck<DataContextHealthCheck>("database");

    builder.Services.AddTtvServices(builder.Configuration);

    var app = builder.Build();

    // First, before anything reads the scheme or the client address. UseHttpsRedirection would
    // otherwise see the proxy's http hop and bounce a request that already arrived over TLS, and
    // UseSerilogRequestLogging would record the proxy as the client on every line.
    app.UseForwardedHeaders();
    app.UseSerilogRequestLogging(options =>
    {
        // Must stay false. /videos and /documents carry the bearer token in the query string
        // (a <video> element cannot set a header), so turning this on writes access tokens into
        // every log file and every retained archive. It is the default — pinned here so that
        // enabling it for troubleshooting is a deliberate act rather than an easy one.
        options.IncludeQueryInRequestPath = false;

        // Serilog's default, plus one exception: the health probe. At one call every thirty seconds
        // it is thousands of identical lines a day, which is enough to push genuine history out of
        // the retained files. Verbose is below the configured minimum, so those lines are dropped —
        // but a probe that fails still logs, because the status check comes first.
        options.GetLevel = (httpContext, _, exception) =>
            exception is not null || httpContext.Response.StatusCode > 499
                ? LogEventLevel.Error
                : httpContext.Request.Path.StartsWithSegments(HealthEndpoints.Path, StringComparison.OrdinalIgnoreCase)
                    ? LogEventLevel.Verbose
                    : LogEventLevel.Information;
    });

    app.UseTtvSecurityHeaders();

    if (app.Environment.IsDevelopment())
    {
        app.UseSwagger();
        app.UseSwaggerUI();
    }
    else
    {
        app.UseHsts();
    }

    app.UseHttpsRedirection();

    // Explicit rather than left to WebApplication's implicit insertion, because UseRateLimiter below
    // has to sit after it and the ordering only reads as deliberate if both are visible.
    app.UseRouting();

    app.UseCors();
    app.UseQueryStringAuthentication();
    app.UseAuthentication();

    // After UseAuthentication, so the limiter can partition on the authenticated subject and fall
    // back to the client address only for anonymous traffic. The cost is that an anonymous flood
    // still pays for JWT validation before being rejected; that is cheap and cached, and the
    // alternative — one shared bucket per NAT address — would penalise a whole school for one pupil.
    app.UseRateLimiter();

    app.UseAuthorization();

    app.MapControllers();

    // Anonymous by design: it is reachable only on the loopback-published container port, and the
    // response is the health status and nothing else.
    app.MapHealthChecks(HealthEndpoints.Path);

    app.Run();
}
catch (Exception exception)
{
    Log.Fatal(exception, "Application terminated unexpectedly.");
}
finally
{
    Log.CloseAndFlush();
}