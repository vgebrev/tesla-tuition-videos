using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;

namespace TTV.Infrastructure.DataAccess;

/// <summary>
/// Reports whether the application database is reachable.
/// </summary>
/// <remarks>
/// Deliberately not <c>AddDbContextCheck&lt;DataContext&gt;()</c>: both hosts register the context
/// through <see cref="IDbContextFactory{TContext}"/> rather than as a scoped service, so the
/// built-in check has nothing to resolve and would fail at startup rather than at probe time.
/// </remarks>
public sealed class DataContextHealthCheck(IDbContextFactory<DataContext> contextFactory) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        try
        {
            await using var dataContext = await contextFactory.CreateDbContextAsync(cancellationToken);

            return await dataContext.Database.CanConnectAsync(cancellationToken)
                ? HealthCheckResult.Healthy("Application database reachable.")
                : HealthCheckResult.Unhealthy("Application database is not reachable.");
        }
        catch (Exception exception)
        {
            // CanConnectAsync swallows the provider's own exceptions and returns false, but creating
            // the context still throws outright on a malformed or missing connection string — which
            // is the likeliest failure the first time this runs in a new environment.
            return HealthCheckResult.Unhealthy("Application database connectivity check failed.", exception);
        }
    }
}
