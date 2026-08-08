using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;

namespace TTV.Web.Hosting;

public static class SecurityHeadersExtensions
{
    /// <summary>
    /// Adds the response headers neither service sets today.
    /// </summary>
    /// <remarks>
    /// Registered through <c>OnStarting</c> with a present-check on every header, so it fills gaps
    /// rather than competing: Duende's own headers on the protocol endpoints and the
    /// <c>SecurityHeaders</c> attribute on the Razor pages both still win. Writing the headers
    /// inline before <c>next()</c> would invert that — the attribute guards on
    /// <c>ContainsKey</c>, so an earlier write silently suppresses the stricter policy.
    /// </remarks>
    public static IApplicationBuilder UseTtvSecurityHeaders(this IApplicationBuilder app)
    {
        return app.Use((context, next) =>
        {
            context.Response.OnStarting(static state =>
            {
                var headers = ((HttpContext)state).Response.Headers;

                // Stops a browser from second-guessing Content-Type. Matters most on the file
                // streaming endpoints, where the content is attacker-influenced by definition.
                if (!headers.ContainsKey("X-Content-Type-Options"))
                {
                    headers.Append("X-Content-Type-Options", "nosniff");
                }

                // Bearer tokens still ride in the query string on /videos and /documents, so a
                // referrer leaving this origin is a credential leaving this origin.
                if (!headers.ContainsKey("Referrer-Policy"))
                {
                    headers.Append("Referrer-Policy", "no-referrer");
                }

                // Deliberately no X-Frame-Options. IdentityServer's check-session endpoint is
                // *designed* to be framed by the SPA, and a blanket DENY here breaks silent renew.
                // Framing is controlled by frame-ancestors in the CSP instead, which can name the
                // allowed origins rather than answering yes or no.
                return Task.CompletedTask;
            }, context);

            return next();
        });
    }
}
