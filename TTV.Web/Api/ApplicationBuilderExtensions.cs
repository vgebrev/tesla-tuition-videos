using System.Net;
using System.Web;

namespace TTV.Web.Api;

public static class ApplicationBuilderExtensions
{
    public static IApplicationBuilder UseQueryStringAuthentication(this IApplicationBuilder app)
    {
        app.Use(async (context, next) =>
        {
            // Scoped deliberately, to MediaPaths — the only paths allowed to carry the bearer token
            // in the query string, because a <video> element and a plain download link cannot set an
            // Authorization header. Promoting ?access_token= on every path means a token that leaks
            // through a browser history, a Referer or a proxy log can be replayed against the whole
            // API; scoped, it only opens the two endpoints that already had to expose it.
            if (MediaPaths.Contains(context.Request.Path)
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
}
