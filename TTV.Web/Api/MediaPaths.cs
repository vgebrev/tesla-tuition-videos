namespace TTV.Web.Api;

/// <summary>
/// The endpoints that stream a file rather than return JSON.
/// </summary>
/// <remarks>
/// Two pieces of host configuration key off this set and both exist for the same underlying reason —
/// these responses are consumed by a &lt;video&gt; element or a download link, which are plain
/// browser navigations rather than fetch() calls. That is why they are the only paths allowed to
/// carry the bearer token in the query string, and why they get their own rate-limit window: range
/// requests make one lesson many requests. Keeping the list in one place stops the two from drifting
/// into disagreeing about which endpoints are media.
/// </remarks>
internal static class MediaPaths
{
    private static readonly string[] Paths = ["/videos", "/documents"];

    public static bool Contains(PathString path) =>
        Paths.Any(mediaPath => path.StartsWithSegments(mediaPath, StringComparison.OrdinalIgnoreCase));
}
