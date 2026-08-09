using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using TTV.Web.Auth.Data;

namespace TTV.Web.Auth;

/// <summary>
/// Reports whether the identity database is reachable.
/// </summary>
/// <remarks>
/// <para>
/// This checks <see cref="ApplicationDbContext"/> rather than the application's own
/// <c>DataContext</c>, because it is the database this service cannot work without: the Identity
/// tables, the Duende configuration store and the persisted grants all live behind the same
/// <c>ConnectionStrings:IdentityServer</c> value. They happen to share a database with the
/// application today, but they are separately configurable and the probe should follow the one that
/// matters here.
/// </para>
/// <para>
/// Written by hand rather than using <c>AddDbContextCheck</c> so that the check costs no additional
/// package: <c>IHealthCheck</c> comes from the ASP.NET Core shared framework, whereas the EF Core
/// health-check integration is a separate reference.
/// </para>
/// </remarks>
public sealed class IdentityDatabaseHealthCheck(ApplicationDbContext dbContext) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        try
        {
            return await dbContext.Database.CanConnectAsync(cancellationToken)
                ? HealthCheckResult.Healthy("Identity database reachable.")
                : HealthCheckResult.Unhealthy("Identity database is not reachable.");
        }
        catch (Exception exception)
        {
            return HealthCheckResult.Unhealthy("Identity database connectivity check failed.", exception);
        }
    }
}
