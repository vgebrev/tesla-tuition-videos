using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.IdentityModel.Tokens;
using Serilog;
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

    app.UseCors();
    app.UseQueryStringAuthentication();
    app.UseAuthentication();
    app.UseAuthorization();

    app.MapControllers();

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