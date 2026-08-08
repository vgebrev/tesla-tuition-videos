// Copyright (c) Duende Software. All rights reserved.
// See LICENSE in the project root for license information.


using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Mvc.RazorPages;

namespace TTV.Web.Auth.Pages;

public class SecurityHeadersAttribute : ActionFilterAttribute
{
    public override void OnResultExecuting(ResultExecutingContext context)
    {
        var result = context.Result;
        if (result is PageResult)
        {
            // https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/X-Content-Type-Options
            if (!context.HttpContext.Response.Headers.ContainsKey("X-Content-Type-Options"))
            {
                context.HttpContext.Response.Headers.Append("X-Content-Type-Options", "nosniff");
            }

            // https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/X-Frame-Options
            if (!context.HttpContext.Response.Headers.ContainsKey("X-Frame-Options"))
            {
                context.HttpContext.Response.Headers.Append("X-Frame-Options", "SAMEORIGIN");
            }

            // No Content-Security-Policy here, deliberately. This attribute arrived with Duende's
            // template and its policy was written for the stock UI, not for these pages: it has no
            // style-src (so Google Fonts is blocked), no img-src (so the data: URI that draws the
            // form-switch dot is blocked), and frame-ancestors 'none' (so the SPA cannot frame this
            // service, which breaks silent renew and leaves the user apparently logged out after a
            // refresh). Browsers also prefer frame-ancestors over the X-Frame-Options set above,
            // so it silently overrode that too.
            //
            // It never actually applied — every write here is guarded on ContainsKey, and the
            // pipeline's CSP middleware set the header first. Turning it on in 2026-08 broke all
            // three of the above. The policy for these pages comes from _Layout.cshtml's <meta>
            // tag and the middleware in ConfigurePipeline; the protocol endpoints under /connect
            // are excluded there and carry Duende's own policy instead.
            //
            // A tighter policy for the credential pages is still worth having, but it has to be
            // written against what these pages actually load and verified in a browser, not
            // inherited from a template.

            // https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Referrer-Policy
            var referrer_policy = "no-referrer";
            if (!context.HttpContext.Response.Headers.ContainsKey("Referrer-Policy"))
            {
                context.HttpContext.Response.Headers.Append("Referrer-Policy", referrer_policy);
            }
        }
    }
}