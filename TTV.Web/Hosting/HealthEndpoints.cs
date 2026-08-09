namespace TTV.Web.Hosting;

/// <summary>
/// The health probe path, shared by both hosts.
/// </summary>
/// <remarks>
/// Three separate things key off this path — the endpoint itself, the rate limiter's exemption for
/// it, and the request-log filter that keeps a probe every thirty seconds out of the log files — and
/// a literal in three places is a literal that eventually disagrees with itself.
/// </remarks>
public static class HealthEndpoints
{
    public const string Path = "/health";
}
