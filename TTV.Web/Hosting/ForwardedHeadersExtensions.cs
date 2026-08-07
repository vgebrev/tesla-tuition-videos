using System.Net;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace TTV.Web.Hosting;

/// <summary>
/// Forwarded-header setup shared by the API and Auth hosts.
/// </summary>
public static class ForwardedHeadersExtensions
{
    /// <summary>
    /// Configures <see cref="ForwardedHeadersOptions"/> from the <c>ForwardedHeaders</c>
    /// configuration section (<c>KnownProxies</c>, <c>KnownNetworks</c>). The middleware itself is
    /// added by each host with <c>UseForwardedHeaders</c>, which must be the <em>first</em> thing
    /// in the pipeline — it rewrites <c>Request.Scheme</c> and
    /// <c>Connection.RemoteIpAddress</c>, and anything registered ahead of it reads the pre-rewrite
    /// values.
    /// <para>
    /// Without this, both apps see the reverse proxy's address as the client and <c>http</c> as the
    /// scheme. For the API that misreports every logged client IP; for Auth it is worse —
    /// IdentityServer builds its issuer and redirect URIs from the request scheme, so the discovery
    /// document advertises <c>http://</c> URLs and the OIDC flow breaks.
    /// </para>
    /// </summary>
    public static IServiceCollection AddTtvForwardedHeaders(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        var settings = configuration.GetSection("ForwardedHeaders");

        return services.Configure<ForwardedHeadersOptions>(options =>
        {
            options.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;

            // These default to loopback only, so out of the box the headers are ignored unless the
            // proxy is on the same host — which is why nothing needs configuring in development.
            // Behind IIS/ARR the proxy is the WSL2 gateway and has to be named explicitly. Note
            // these are *added* to the loopback defaults: clearing them and trusting every peer is
            // the standard way to turn this middleware into a client-IP spoofing primitive.
            foreach (var proxy in settings.GetSection("KnownProxies").Get<string[]>() ?? [])
            {
                options.KnownProxies.Add(IPAddress.Parse(proxy));
            }

            foreach (var network in settings.GetSection("KnownNetworks").Get<string[]>() ?? [])
            {
                // KnownIPNetworks, not the KnownNetworks property — that one is obsolete as of
                // .NET 10, as is the Microsoft.AspNetCore.HttpOverrides.IPNetwork it holds. Both
                // names are in scope here, hence the qualification.
                options.KnownIPNetworks.Add(System.Net.IPNetwork.Parse(network));
            }
        });
    }
}
