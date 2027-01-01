-- Plain catalogue query with no side effects: run it on the old server too and compare the output.
SET NOCOUNT ON;
SELECT s.name + '.' + t.name AS [Table], SUM(p.rows) AS [Rows]
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
GROUP BY s.name, t.name
ORDER BY s.name, t.name;
