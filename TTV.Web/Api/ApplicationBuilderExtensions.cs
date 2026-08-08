using System.Net;
using System.Web;

namespace TTV.Web.Api;

public static class ApplicationBuilderExtensions
{
    /// <summary>
    /// The only paths allowed to carry the bearer token in the query string. A &lt;video&gt; element
    /// and a plain download link cannot set an Authorization header, which is why the mechanism
    /// exists at all — but that constraint applies to these two endpoints and nowhere else.
    /// </summary>
    private static readonly string[] QueryStringAuthenticationPaths = ["/videos", "/documents"];

    public static IApplicationBuilder UseQueryStringAuthentication(this IApplicationBuilder app)
    {
        app.Use(async (context, next) =>
        {
            // Scoped deliberately. Promoting ?access_token= on every path means a token that leaks
            // through a browser history, a Referer or a proxy log can be replayed against the whole
            // API; scoped, it only opens the two endpoints that already had to expose it.
            if (IsQueryStringAuthenticationPath(context.Request.Path)
                && string.IsNullOrWhiteSpace(context.Request.Headers[nameof(HttpRequestHeader.Authorization)]))
            {
                var queryString = HttpUtility.ParseQueryString(context.Request.QueryString.Value ?? string.Empty);

                string? token = queryString["access_token"];
                if (!string.IsNullOrWhiteSpace(token))
                {
                    context.Request.Headers.Append(nameof(HttpRequestHeader.Authorization), new[] { $"Bearer {token}" });
                }
            }

            await next();
        });
        return app;
    }

    private static bool IsQueryStringAuthenticationPath(PathString path) =>
        QueryStringAuthenticationPaths.Any(allowed => path.StartsWithSegments(allowed, StringComparison.OrdinalIgnoreCase));
}
