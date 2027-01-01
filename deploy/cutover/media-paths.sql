-- One "mount|relative path" line per file the API opens. Mirrors VideoStreamLoader and
-- DocumentStreamLoader. An empty RelativePath must not produce a leading slash.
SET NOCOUNT ON;
SELECT CAST(Root + '|' + CASE WHEN Dir = '' THEN '' ELSE Dir + '/' END + Name AS nvarchar(3000))
FROM (
    SELECT N'videos' AS Root, RelativePath AS Dir, Filename AS Name FROM Video
    UNION
    SELECT N'videos', CASE WHEN RelativePath = '' THEN '' ELSE RelativePath + '/' END + 'Thumbnails', Thumbnail FROM Video
    UNION
    SELECT N'documents', RelativePath, Filename FROM [Document]
) AS files
ORDER BY 1;
