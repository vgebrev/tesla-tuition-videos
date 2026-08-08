namespace TTV.Web.Auth;

public static class RateLimitPolicies
{
    /// <summary>
    /// Applied to the pages that accept credentials — login, register and password reset.
    /// Partitioned by client IP and counts submissions only, so ordinary navigation is unaffected.
    /// </summary>
    public const string Credentials = "credentials";
}
