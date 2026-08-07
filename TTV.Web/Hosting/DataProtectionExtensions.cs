using System.Security.Cryptography.X509Certificates;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace TTV.Web.Hosting;

/// <summary>
/// Data Protection setup shared by the API and Auth hosts. It lives here rather than in each
/// host because the two must agree on the application name to be interoperable at all, and a
/// literal duplicated across two <c>Program.cs</c> files is exactly the kind of thing that drifts.
/// </summary>
public static class DataProtectionExtensions
{
    /// <summary>
    /// The application discriminator. Left unset, this defaults to the <em>content root path</em>,
    /// so it changes with the deployment layout — moving from IIS to a container, or even running
    /// from a second clone of the repository, silently produces a different key ring.
    /// <para>
    /// That matters more here than in a typical app: Duende sets both
    /// <c>KeyManagement.DataProtectKeys</c> and <c>PersistentGrants.DataProtectData</c>, so the
    /// RS256 signing key in <c>auth_ops.Keys</c> and every row in <c>auth_ops.PersistedGrants</c>
    /// are protected with this key ring. A changed discriminator rotates the signing key and logs
    /// every user out.
    /// </para>
    /// </summary>
    private const string ApplicationName = "TTV";

    /// <summary>
    /// Configures Data Protection from the <c>DataProtection</c> configuration section:
    /// <list type="bullet">
    /// <item><description><c>KeyRingPath</c> — directory for the key ring. Unset leaves the
    /// framework default (<c>~/.aspnet/DataProtection-Keys</c> on Linux,
    /// <c>%LOCALAPPDATA%</c> on Windows), which is what local development wants. Containers must
    /// set it to a persistent volume or the ring is regenerated on every recreate.</description></item>
    /// <item><description><c>CertificatePath</c> / <c>CertificatePassword</c> — PKCS#12 file used
    /// to encrypt the ring at rest. Required once <c>KeyRingPath</c> is set on a non-Windows host,
    /// because there is no DPAPI to fall back on.</description></item>
    /// <item><description><c>AllowUnencryptedKeys</c> — deliberate opt-out of that
    /// requirement.</description></item>
    /// </list>
    /// </summary>
    public static IServiceCollection AddTtvDataProtection(
        this IServiceCollection services,
        IConfiguration configuration)
    {
        var settings = configuration.GetSection("DataProtection");
        var builder = services.AddDataProtection().SetApplicationName(ApplicationName);

        var keyRingPath = settings["KeyRingPath"];
        if (!string.IsNullOrWhiteSpace(keyRingPath))
        {
            builder.PersistKeysToFileSystem(new DirectoryInfo(keyRingPath));
        }

        var certificatePath = settings["CertificatePath"];
        if (!string.IsNullOrWhiteSpace(certificatePath))
        {
            // The private key is needed to *un*protect, not just protect, so this must be a PKCS#12
            // with the key attached. Replacing the certificate later needs
            // UnprotectKeysWithAnyCertificate to keep the previous one readable during the overlap.
            builder.ProtectKeysWithCertificate(
                X509CertificateLoader.LoadPkcs12FromFile(certificatePath, settings["CertificatePassword"]));
        }
        else if (!string.IsNullOrWhiteSpace(keyRingPath)
                 && !OperatingSystem.IsWindows()
                 && !settings.GetValue("AllowUnencryptedKeys", false))
        {
            // Windows falls back to DPAPI automatically; nothing else does. Data Protection would
            // only log a warning here and carry on writing the ring — including Duende's signing
            // key — to disk in plaintext, which is the one outcome this whole exercise is meant to
            // prevent. Fail loudly instead.
            throw new InvalidOperationException(
                "DataProtection:KeyRingPath is set but DataProtection:CertificatePath is not. On a " +
                "non-Windows host there is no DPAPI fallback, so the key ring would be written " +
                "unencrypted. Configure a certificate, or set DataProtection:AllowUnencryptedKeys " +
                "to true to accept that.");
        }

        return services;
    }
}
