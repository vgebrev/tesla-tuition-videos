using System.Globalization;
using System.Security.Claims;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.RateLimiting;
using TTV.Web.Hosting;

namespace TTV.Web.Api;

public static class RateLimitingExtensions
{
    private const string NoLimiterPartition = "none";

    /// <summary>
    /// Ordinary JSON traffic. A page load fires a handful of calls and an admin screen a few more, so
    /// this is invisible in normal use while still bounding catalogue scraping and guessing at
    /// voucher codes against <c>PUT /discount-vouchers/{voucherCode}/order/{orderId}</c>.
    /// </summary>
    private const int ApiPermitLimit = 120;

    /// <summary>
    /// Media is chatty in a way JSON is not, and the difference is structural rather than a matter of
    /// user behaviour. Both stream endpoints return <c>Results.File</c> with
    /// <c>enableRangeProcessing</c>, so one lesson is one request per range the browser asks for and
    /// every seek adds more, and the lessons page pulls a thumbnail per card from under
    /// <c>/videos</c> as well. Sizing the general limit to survive that would make it meaningless, so
    /// media gets its own looser window instead.
    /// </summary>
    private const int MediaPermitLimit = 300;

    /// <summary>
    /// Six segments across the window, so it slides in ten-second steps. This is the whole reason for
    /// preferring a sliding window here: a fixed window lets a caller spend a full budget in the last
    /// second of one window and another in the first second of the next, which is precisely the burst
    /// that would otherwise interrupt someone scrubbing through a video.
    /// </summary>
    private const int SegmentsPerWindow = 6;

    private static readonly TimeSpan Window = TimeSpan.FromMinutes(1);

    public static IServiceCollection AddTtvRateLimiter(this IServiceCollection services)
    {
        services.AddRateLimiter(options =>
        {
            options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;

            // A global limiter rather than [EnableRateLimiting] attributes, unlike the Auth service.
            // There the policy applies to four known pages; here there are nine controllers and more
            // will be added, and an attribute that has to be remembered on each new one is a control
            // that silently stops covering the newest code.
            options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(httpContext =>
            {
                // The probe the host's monitoring calls. Rate-limiting it would turn a busy moment
                // into a false outage alert.
                if (httpContext.Request.Path.StartsWithSegments(HealthEndpoints.Path, StringComparison.OrdinalIgnoreCase))
                {
                    return RateLimitPartition.GetNoLimiter(NoLimiterPartition);
                }

                var partitionKey = ResolvePartitionKey(httpContext);
                if (partitionKey is null)
                {
                    return RateLimitPartition.GetNoLimiter(NoLimiterPartition);
                }

                // Distinct key prefixes, so a user's media budget and their JSON budget are separate
                // buckets rather than one shared pool that a video would always drain first.
                return MediaPaths.Contains(httpContext.Request.Path)
                    ? RateLimitPartition.GetSlidingWindowLimiter($"media:{partitionKey}", _ => WindowOptions(MediaPermitLimit))
                    : RateLimitPartition.GetSlidingWindowLimiter($"api:{partitionKey}", _ => WindowOptions(ApiPermitLimit));
            });

            options.OnRejected = (context, _) =>
            {
                // The lease usually carries no RetryAfter metadata here — verified, not assumed: a
                // sliding window with QueueLimit = 0 rejects without computing one, so relying on
                // the metadata alone means a 429 with no guidance at all. Fall back to the segment
                // duration, which is when the oldest segment next rolls off and permits can free.
                var retryAfter = context.Lease.TryGetMetadata(MetadataName.RetryAfter, out var leaseRetryAfter)
                    ? leaseRetryAfter
                    : Window / SegmentsPerWindow;

                context.HttpContext.Response.Headers.RetryAfter =
                    ((int)Math.Ceiling(retryAfter.TotalSeconds)).ToString(CultureInfo.InvariantCulture);

                // Warning, because in normal use this should not fire at all. A rejection here is
                // either abuse or a limit set too low for real usage, and both are worth seeing.
                context.HttpContext.RequestServices
                    .GetRequiredService<ILogger<RateLimiterOptions>>()
                    .LogWarning("Rate limit rejected {Method} {Path} from {ClientIp}",
                        context.HttpContext.Request.Method,
                        context.HttpContext.Request.Path,
                        context.HttpContext.Connection.RemoteIpAddress);

                return ValueTask.CompletedTask;
            };
        });

        return services;
    }

    /// <summary>
    /// Prefers the authenticated subject over the client address, falling back to the address for
    /// anonymous traffic and to no limit at all when neither is available.
    /// </summary>
    /// <remarks>
    /// Partitioning on the address alone would be actively wrong for this audience: a school puts a
    /// whole class behind one NAT address, so one pupil streaming a lesson would spend the budget for
    /// the room. This is the reason <c>UseRateLimiter</c> sits after <c>UseAuthentication</c> in the
    /// pipeline rather than immediately after <c>UseRouting</c> — the subject claim does not exist
    /// before then.
    /// </remarks>
    private static string? ResolvePartitionKey(HttpContext httpContext)
    {
        var subject = httpContext.User.FindFirst("sub")?.Value
                      ?? httpContext.User.FindFirst(ClaimTypes.NameIdentifier)?.Value;

        if (!string.IsNullOrEmpty(subject))
        {
            return $"user:{subject}";
        }

        // Fail open rather than collapsing every anonymous caller into a single shared bucket, which
        // would turn a hosting misconfiguration into a site-wide lockout. UseForwardedHeaders runs
        // first, so behind IIS this is the real client rather than the proxy.
        var clientIp = httpContext.Connection.RemoteIpAddress;
        return clientIp is null ? null : $"ip:{clientIp}";
    }

    private static SlidingWindowRateLimiterOptions WindowOptions(int permitLimit) => new()
    {
        PermitLimit = permitLimit,
        Window = Window,
        SegmentsPerWindow = SegmentsPerWindow,

        // No queueing. Holding a request until a permit frees up is worse than refusing it here:
        // the caller is a browser that has already started playing, and a delayed range response
        // stalls the video where a 429 lets the player retry.
        QueueLimit = 0
    };
}
