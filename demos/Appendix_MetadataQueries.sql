/*============================================================================
  APPENDIX - the raw metadata queries behind the helper procedures
  

  Join keys to remember:
    sys.partitions.hobt_id  ->  sys.column_store_segments.hobt_id
                            ->  sys.column_store_dictionaries.hobt_id
                            ->  sys.internal_partitions.hobt_id (via object/partition)
    row_group_id (rowgroup DMV) = segment_id (segments)
============================================================================*/
USE ColumnStoreDemo;
GO
DECLARE @t sysname = N'dbo.FactSales_CCI';   -- change to any columnstore table

/*--------------------------------------------------------------------------
  A.1  Rowgroups  (behind usp_RowGroups)
       DMV, not a catalog view: it is the only source that shows delta
       stores (OPEN/CLOSED), TOMBSTONEs and the trim reason.
--------------------------------------------------------------------------*/
SELECT  rg.partition_number,
        rg.row_group_id,
        rg.state_desc,                           -- OPEN / CLOSED / COMPRESSED / TOMBSTONE
        rg.total_rows,                           -- incl. deleted rows
        rg.deleted_rows,                         -- delete bitmap entries
        rg.size_in_bytes,
        rg.trim_reason_desc,                     -- why < 1,048,576 rows
        rg.transition_to_compressed_state_desc,  -- who compressed it
        rg.has_vertipaq_optimization,
        rg.created_time,
        rg.closed_time
FROM sys.dm_db_column_store_row_group_physical_stats AS rg
WHERE rg.object_id = OBJECT_ID(@t)
ORDER BY rg.partition_number, rg.row_group_id;

-- Same idea on SQL Server 2014 (catalog view, no trim reason):
-- SELECT * FROM sys.column_store_row_groups WHERE object_id = OBJECT_ID(@t);

/*--------------------------------------------------------------------------
  A.2  Segments of one column  (behind usp_Segments)
       Catalog view keyed by hobt_id only -> join sys.partitions first.
       Only COMPRESSED rowgroups have segments.
--------------------------------------------------------------------------*/
SELECT  p.partition_number,
        s.segment_id,                 -- = row_group_id
        c.name AS column_name,
        s.row_count,
        s.min_data_id,                -- encoded min (real value for value-encoded ints)
        s.max_data_id,                -- encoded max
        s.encoding_type,              -- 1 value, 2/3 dictionary, 4/5 store-by-value
        s.base_id,
        s.magnitude,
        s.has_nulls,
        s.on_disk_size
FROM sys.column_store_segments AS s
JOIN sys.partitions AS p ON p.hobt_id   = s.hobt_id
JOIN sys.columns    AS c ON c.object_id = p.object_id
                        AND c.column_id = s.column_id
WHERE p.object_id = OBJECT_ID(@t)
  AND c.name = N'OrderDateKey'
ORDER BY p.partition_number, s.segment_id;

/*--------------------------------------------------------------------------
  A.3  Elimination prediction  (behind usp_SegmentOverlap)
       skip  <=> max < @lo OR min > @hi
--------------------------------------------------------------------------*/
DECLARE @lo bigint = 20240301, @hi bigint = 20240331;

SELECT  COUNT(*)                                                                         AS total_segments,
        SUM(CASE WHEN s.min_data_id <= @hi AND s.max_data_id >= @lo THEN 1 ELSE 0 END) AS must_read,
        SUM(CASE WHEN s.min_data_id <= @hi AND s.max_data_id >= @lo THEN 0 ELSE 1 END) AS can_skip
FROM sys.column_store_segments AS s
JOIN sys.partitions AS p ON p.hobt_id   = s.hobt_id
JOIN sys.columns    AS c ON c.object_id = p.object_id AND c.column_id = s.column_id
WHERE p.object_id = OBJECT_ID(@t)
  AND c.name = N'OrderDateKey';

/*--------------------------------------------------------------------------
  A.4  Column footprint = segments + dictionaries  (behind usp_ColumnSizes)
       Aggregate each side first, THEN join - a direct join would multiply
       segment rows by dictionary rows and inflate both sums.
--------------------------------------------------------------------------*/
WITH seg AS
(
    SELECT s.column_id, COUNT(*) AS segments, SUM(s.on_disk_size) AS seg_bytes
    FROM sys.column_store_segments AS s
    JOIN sys.partitions AS p ON p.hobt_id = s.hobt_id
    WHERE p.object_id = OBJECT_ID(@t)
    GROUP BY s.column_id
),
dict AS
(
    SELECT d.column_id,
           COUNT(*)                                          AS dictionaries,
           SUM(CASE WHEN d.dictionary_id = 0 THEN 1 ELSE 0 END) AS global_dicts,   -- primary
           SUM(d.entry_count)                                AS entries,
           SUM(d.on_disk_size)                               AS dict_bytes
    FROM sys.column_store_dictionaries AS d
    JOIN sys.partitions AS p ON p.hobt_id = d.hobt_id
    WHERE p.object_id = OBJECT_ID(@t)
    GROUP BY d.column_id
)
SELECT  ISNULL(c.name, CONCAT('(internal, column_id ', seg.column_id, ')')) AS name,
        seg.segments,
        seg.seg_bytes,
        ISNULL(dict.dictionaries, 0) AS dictionaries,
        ISNULL(dict.global_dicts, 0) AS global_dicts,
        ISNULL(dict.entries, 0)      AS dictionary_entries,
        ISNULL(dict.dict_bytes, 0)   AS dict_bytes
FROM seg
LEFT JOIN sys.columns AS c ON c.object_id = OBJECT_ID(@t) AND c.column_id = seg.column_id   -- keep internal columns
LEFT JOIN dict ON dict.column_id = seg.column_id
ORDER BY seg.seg_bytes + ISNULL(dict.dict_bytes, 0) DESC;

/*--------------------------------------------------------------------------
  A.5  Table size  (behind usp_TableSizes)
       used_page_count includes LOB pages = where compressed segments live.
       index_id 0/1 = the table itself, > 1 = nonclustered indexes.
--------------------------------------------------------------------------*/
SELECT  OBJECT_NAME(ps.object_id) AS table_name,
        i.name                    AS index_name,
        i.type_desc,
        ps.row_count,
        ps.in_row_used_page_count,       -- B-tree / delta store pages
        ps.lob_used_page_count,          -- columnstore segments
        ps.used_page_count * 8 / 1024    AS used_mb
FROM sys.dm_db_partition_stats AS ps
JOIN sys.indexes AS i ON i.object_id = ps.object_id AND i.index_id = ps.index_id
WHERE ps.object_id IN (OBJECT_ID(N'dbo.FactSales_Rowstore'), OBJECT_ID(N'dbo.FactSales_CCI'))
ORDER BY table_name, i.index_id;

/*--------------------------------------------------------------------------
  A.6  Hidden internal rowsets: delta stores, delete bitmap, mapping index
       Pairs well with Demo 1.6 (run it after the DELETE on dbo.Anatomy).
--------------------------------------------------------------------------*/
SELECT  OBJECT_NAME(ip.object_id) AS table_name,
        ip.partition_number,
        ip.internal_object_type_desc,   -- COLUMN_STORE_DELTA_STORE / _DELETE_BITMAP / _DELETE_BUFFER / _MAPPING_INDEX
        ip.row_group_id,
        ip.rows,
        ip.data_compression_desc
FROM sys.internal_partitions AS ip
WHERE ip.object_id = OBJECT_ID(@t);

/*--------------------------------------------------------------------------
  A.7  Ordered CCI key (SQL Server 2022+)
--------------------------------------------------------------------------*/
IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16
    EXEC sys.sp_executesql
        N'SELECT OBJECT_NAME(ic.object_id) AS table_name, c.name AS column_name, ic.column_store_order_ordinal
          FROM sys.index_columns AS ic
          JOIN sys.columns       AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
          WHERE ic.column_store_order_ordinal > 0;';
GO
