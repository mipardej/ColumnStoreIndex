/*============================================================================
  ColumnStoreDemo - Setup 05: helper procedures used during the demos

  dbo.usp_TableSizes                       size of every user table
  dbo.usp_RowGroups      @TableName        rowgroup summary / trim reasons / detail
  dbo.usp_ColumnSizes    @TableName        per-column segment + dictionary size
  dbo.usp_Segments       @TableName, @Col  per-segment min/max for one column
  dbo.usp_SegmentOverlap @TableName, @Col, @Low, @High
                                           how many segments COULD contain a range
  dbo.usp_ResetLoadTarget                  empty CCI table for the load demos

  The same queries without the procedure wrapper, with comments on which
  DMVs / catalog views they read and why: demos\Appendix_MetadataQueries.sql
============================================================================*/
USE ColumnStoreDemo;
GO

/*--------------------------------------------------------------------------*/
CREATE OR ALTER PROCEDURE dbo.usp_TableSizes
AS
BEGIN
    SET NOCOUNT ON;
    SELECT  OBJECT_SCHEMA_NAME(x.object_id) + N'.' + OBJECT_NAME(x.object_id) AS table_name,
            i.type_desc                                                         AS base_storage,
            x.row_count,
            CONVERT(decimal(12,1), x.base_pages  * 8 / 1024.0)                  AS base_mb,
            CONVERT(decimal(12,1), x.total_pages * 8 / 1024.0)                  AS total_mb_incl_nci
    FROM
    (
        SELECT  ps.object_id,
                SUM(CASE WHEN ps.index_id IN (0, 1) THEN ps.row_count       ELSE 0 END) AS row_count,
                SUM(CASE WHEN ps.index_id IN (0, 1) THEN ps.used_page_count ELSE 0 END) AS base_pages,
                SUM(ps.used_page_count)                                                 AS total_pages
        FROM sys.dm_db_partition_stats AS ps
        JOIN sys.tables AS t ON t.object_id = ps.object_id
        WHERE t.is_ms_shipped = 0
        GROUP BY ps.object_id
    ) AS x
    JOIN sys.indexes AS i ON i.object_id = x.object_id AND i.index_id IN (0, 1)
    ORDER BY total_mb_incl_nci DESC;
END
GO

/*--------------------------------------------------------------------------*/
CREATE OR ALTER PROCEDURE dbo.usp_RowGroups
    @TableName sysname,
    @Detail    bit = 1
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @obj int = OBJECT_ID(@TableName);
    IF @obj IS NULL
    BEGIN
        RAISERROR('Table %s not found.', 16, 1, @TableName);
        RETURN;
    END;

    -- 1) summary
    SELECT  @TableName                                                            AS table_name,
            COUNT(*)                                                              AS row_groups,
            SUM(CASE WHEN state_desc = 'COMPRESSED' THEN 1 ELSE 0 END)            AS compressed,
            SUM(CASE WHEN state_desc = 'OPEN'       THEN 1 ELSE 0 END)            AS [open],
            SUM(CASE WHEN state_desc = 'CLOSED'     THEN 1 ELSE 0 END)            AS closed,
            SUM(CASE WHEN state_desc = 'TOMBSTONE'  THEN 1 ELSE 0 END)            AS tombstone,
            SUM(CASE WHEN state_desc <> 'TOMBSTONE' THEN total_rows ELSE 0 END)   AS total_rows,
            SUM(deleted_rows)                                                     AS deleted_rows,
            SUM(CASE WHEN state_desc IN ('OPEN', 'CLOSED') THEN total_rows ELSE 0 END) AS delta_store_rows,
            AVG(CASE WHEN state_desc = 'COMPRESSED' THEN total_rows END)          AS avg_rows_per_compressed_rg,
            MIN(CASE WHEN state_desc = 'COMPRESSED' THEN total_rows END)          AS min_rows_per_compressed_rg,
            CONVERT(decimal(12,2), SUM(size_in_bytes) / 1048576.0)                AS size_mb
    FROM sys.dm_db_column_store_row_group_physical_stats
    WHERE object_id = @obj;

    -- 2) why compressed rowgroups are smaller than 1,048,576 rows
    SELECT  ISNULL(trim_reason_desc, 'n/a (not compressed)') AS trim_reason_desc,
            state_desc,
            COUNT(*)        AS row_groups,
            SUM(total_rows) AS rows
    FROM sys.dm_db_column_store_row_group_physical_stats
    WHERE object_id = @obj
    GROUP BY trim_reason_desc, state_desc
    ORDER BY row_groups DESC;

    -- 3) detail
    IF @Detail = 1
        SELECT  partition_number,
                row_group_id,
                state_desc,
                total_rows,
                deleted_rows,
                CONVERT(decimal(12,2), size_in_bytes / 1048576.0) AS size_mb,
                trim_reason_desc,
                transition_to_compressed_state_desc,
                has_vertipaq_optimization,
                created_time
        FROM sys.dm_db_column_store_row_group_physical_stats
        WHERE object_id = @obj
        ORDER BY partition_number, row_group_id;
END
GO

/*--------------------------------------------------------------------------*/
CREATE OR ALTER PROCEDURE dbo.usp_ColumnSizes
    @TableName sysname
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @obj int = OBJECT_ID(@TableName);

    WITH seg AS
    (
        SELECT  s.column_id,
                COUNT(*)            AS segments,
                SUM(s.on_disk_size) AS seg_bytes,
                MAX(s.encoding_type) AS encoding_type
        FROM sys.column_store_segments AS s
        JOIN sys.partitions AS p ON p.hobt_id = s.hobt_id
        WHERE p.object_id = @obj
        GROUP BY s.column_id
    ),
    dict AS
    (
        SELECT  d.column_id,
                COUNT(*)            AS dictionaries,
                SUM(d.on_disk_size) AS dict_bytes
        FROM sys.column_store_dictionaries AS d
        JOIN sys.partitions AS p ON p.hobt_id = d.hobt_id
        WHERE p.object_id = @obj
        GROUP BY d.column_id
    )
    SELECT  ISNULL(c.name, CONCAT('(internal, column_id ', seg.column_id, ')')) AS column_name,
            TYPE_NAME(c.user_type_id)                                     AS data_type,
            seg.segments,
            CASE seg.encoding_type
                 WHEN 1 THEN 'VALUE_BASED'
                 WHEN 2 THEN 'VALUE_HASH_BASED (dictionary)'
                 WHEN 3 THEN 'STRING_HASH_BASED (dictionary)'
                 WHEN 4 THEN 'STORE_BY_VALUE_BASED'
                 WHEN 5 THEN 'STRING_STORE_BY_VALUE_BASED'
                 ELSE CONVERT(varchar(10), seg.encoding_type) END         AS encoding,
            CONVERT(decimal(12,2), seg.seg_bytes / 1048576.0)             AS segment_mb,
            ISNULL(dict.dictionaries, 0)                                  AS dictionaries,
            CONVERT(decimal(12,2), ISNULL(dict.dict_bytes, 0) / 1048576.0) AS dictionary_mb,
            CONVERT(decimal(12,2), (seg.seg_bytes + ISNULL(dict.dict_bytes, 0)) / 1048576.0) AS total_mb
    FROM seg
    -- LEFT JOIN: segments of internal columns (no row in sys.columns) must
    -- still show up, or the totals here won't match Demo 1.3
    LEFT JOIN sys.columns AS c ON c.object_id = @obj AND c.column_id = seg.column_id
    LEFT JOIN dict ON dict.column_id = seg.column_id
    ORDER BY total_mb DESC;
END
GO

/*--------------------------------------------------------------------------
  min_data_id / max_data_id: for value-encoded integer/date columns these are
  the (encoded) min and max of the segment. The SHAPE is what matters:
  narrow, ascending, non-overlapping ranges = elimination works.
--------------------------------------------------------------------------*/
CREATE OR ALTER PROCEDURE dbo.usp_Segments
    @TableName  sysname,
    @ColumnName sysname
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @obj int = OBJECT_ID(@TableName);

    SELECT  p.partition_number,
            s.segment_id,
            s.row_count,
            s.min_data_id,
            s.max_data_id,
            s.max_data_id - s.min_data_id AS range_width,
            s.encoding_type,
            CONVERT(decimal(12,3), s.on_disk_size / 1048576.0) AS size_mb
    FROM sys.column_store_segments AS s
    JOIN sys.partitions AS p ON p.hobt_id = s.hobt_id
    JOIN sys.columns    AS c ON c.object_id = p.object_id AND c.column_id = s.column_id
    WHERE p.object_id = @obj
      AND c.name = @ColumnName
    ORDER BY p.partition_number, s.segment_id;
END
GO

/*--------------------------------------------------------------------------*/
CREATE OR ALTER PROCEDURE dbo.usp_SegmentOverlap
    @TableName  sysname,
    @ColumnName sysname,
    @Low        bigint,
    @High       bigint
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @obj int = OBJECT_ID(@TableName);

    SELECT  @TableName                                                        AS table_name,
            @ColumnName                                                       AS column_name,
            COUNT(*)                                                          AS total_segments,
            SUM(CASE WHEN s.min_data_id <= @High AND s.max_data_id >= @Low THEN 1 ELSE 0 END) AS segments_that_must_be_read,
            SUM(CASE WHEN s.min_data_id <= @High AND s.max_data_id >= @Low THEN 0 ELSE 1 END) AS segments_that_can_be_skipped
    FROM sys.column_store_segments AS s
    JOIN sys.partitions AS p ON p.hobt_id = s.hobt_id
    JOIN sys.columns    AS c ON c.object_id = p.object_id AND c.column_id = s.column_id
    WHERE p.object_id = @obj
      AND c.name = @ColumnName;
END
GO

/*--------------------------------------------------------------------------*/
CREATE OR ALTER PROCEDURE dbo.usp_ResetLoadTarget
AS
BEGIN
    SET NOCOUNT ON;
    DROP TABLE IF EXISTS dbo.LoadTarget;
    SELECT TOP (0) * INTO dbo.LoadTarget FROM dbo.FactSales_Rowstore;
    CREATE CLUSTERED COLUMNSTORE INDEX CCI_LoadTarget ON dbo.LoadTarget;
END
GO

PRINT 'Helper procedures created.';
GO
