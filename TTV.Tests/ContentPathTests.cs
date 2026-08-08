using Shouldly;
using TTV.Infrastructure;

namespace TTV.Tests;

public class ContentPathTests
{
    private static readonly string Root = Path.GetFullPath(Path.Combine(Path.GetTempPath(), "ttv-media"));

    [Fact]
    public void CombinesOrdinarySegmentsUnderTheRoot()
    {
        var path = ContentPath.CombineUnderRoot(Root, "LimitedAccess", "lesson-1.mp4");

        path.ShouldBe(Path.Combine(Root, "LimitedAccess", "lesson-1.mp4"));
    }

    [Fact]
    public void RejectsSegmentsThatWalkOutOfTheRoot()
    {
        Should.Throw<InvalidOperationException>(
            () => ContentPath.CombineUnderRoot(Root, "..", "secrets.json"));
    }

    [Fact]
    public void RejectsSegmentsThatWalkOutAndBackIntoASibling()
    {
        Should.Throw<InvalidOperationException>(
            () => ContentPath.CombineUnderRoot(Root, "LimitedAccess/../../elsewhere", "file.mp4"));
    }

    [Fact]
    public void RejectsAnAbsoluteSegment()
    {
        // Path.Combine discards everything before an absolute segment, so without the check this
        // returns the attacker's path outright rather than something under the root.
        var absolute = Path.GetFullPath(Path.Combine(Path.GetTempPath(), "elsewhere"));

        Should.Throw<InvalidOperationException>(
            () => ContentPath.CombineUnderRoot(Root, absolute, "file.mp4"));
    }

    [Fact]
    public void RejectsASiblingDirectoryWhoseNameSharesTheRootsPrefix()
    {
        Should.Throw<InvalidOperationException>(
            () => ContentPath.CombineUnderRoot(Root, "..", "ttv-media-backup", "file.mp4"));
    }

    [Fact]
    public void RejectsTheRootItself()
    {
        // Nothing legitimate resolves to the bare root, and allowing it would mean a stream loader
        // could be handed a directory rather than a file.
        Should.Throw<InvalidOperationException>(
            () => ContentPath.CombineUnderRoot(Root, "."));
    }
}
