namespace TTV.Infrastructure;

public static class ContentPath
{
    /// <summary>
    /// Combines <paramref name="root"/> with <paramref name="segments"/> and asserts the result is
    /// still inside <paramref name="root"/>.
    /// </summary>
    /// <remarks>
    /// The segments come from the database, and there is no write path to those columns today —
    /// content is seeded by TTV.DatabaseDeploy. So this is defence in depth, not a fix for a live
    /// hole. It is worth the three lines because the failure it guards against is silent: an
    /// absolute segment makes <see cref="Path.Combine(string[])"/> discard everything before it,
    /// and a <c>..</c> segment walks out of the media root, both without any error.
    /// </remarks>
    /// <exception cref="InvalidOperationException">The combined path escapes <paramref name="root"/>.</exception>
    public static string CombineUnderRoot(string root, params string[] segments)
    {
        var fullRoot = Path.GetFullPath(root);
        var combined = Path.GetFullPath(Path.Combine([root, .. segments]));

        // Compare against the root with a trailing separator, so a sibling directory whose name
        // merely starts with the root's ("/media" vs "/media-backup") is not treated as inside it.
        var rootWithSeparator = fullRoot.EndsWith(Path.DirectorySeparatorChar)
            ? fullRoot
            : fullRoot + Path.DirectorySeparatorChar;

        if (!combined.StartsWith(rootWithSeparator, StringComparison.Ordinal))
        {
            throw new InvalidOperationException(
                $"Resolved content path '{combined}' is outside the configured root '{fullRoot}'.");
        }

        return combined;
    }
}
