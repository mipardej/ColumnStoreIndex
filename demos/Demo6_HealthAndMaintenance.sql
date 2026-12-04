/*============================================================================
  DEMO 6 - Health check & maintenance: "how do I know it's quietly losing?"
  Duration: ~4 min (can be cut to just 6.1 if short on time)

  Message: columnstore degrades silently. One query tells you if yours did.
  Run after Demo 5 (uses dbo.LoadTarget, ~5.2M rows).
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
GO

/*==========================================================================
  6.1  The one query to take home: columnstore health for a database
       Red flags:
         - avg_rows_per_rg far below 1,048,576           (load path / trims)
         - delta_store_rows large and not shrinking      (trickle loads, OPEN RGs)
         - deleted_pct > 10-20 %                         (updates/deletes)
         - trim reasons other than BULKLOAD/RESIDUAL     (memory, dictionary)
==========================================================================*/
SELECT  OBJECT_SCHEMA_NAME(rg.object_id) + N'.' + OBJECT_NAME(rg.object_id)            AS table_name,
        i.name                                                                           AS index_name,
        COUNT(*)                                                                         AS row_groups,
        SUM(CASE WHEN rg.state_desc = 'COMPRESSED' THEN 1 ELSE 0 END)                    AS compressed_rgs,
        SUM(CASE WHEN rg.state_desc IN ('OPEN', 'CLOSED') THEN rg.total_rows ELSE 0 END) AS delta_store_rows,
        AVG(CASE WHEN rg.state_desc = 'COMPRESSED' THEN rg.total_rows END)               AS avg_rows_per_rg,
        SUM(CASE WHEN rg.state_desc = 'COMPRESSED' AND rg.total_rows < 1048576 / 2
                 THEN 1 ELSE 0 END)                                                      AS rgs_under_half_full,
        CONVERT(decimal(5,1), 100.0 * SUM(rg.deleted_rows) / NULLIF(SUM(rg.total_rows), 0)) AS deleted_pct,
        STRING_AGG(CASE WHEN rg.trim_reason_desc NOT IN ('NO_TRIM', 'BULKLOAD', 'RESIDUAL_ROW_GROUP')
                        THEN rg.trim_reason_desc END, ', ')                              AS suspicious_trims
FROM sys.dm_db_column_store_row_group_physical_stats AS rg
JOIN sys.indexes AS i ON i.object_id = rg.object_id AND i.index_id = rg.index_id
WHERE rg.state_desc <> 'TOMBSTONE'
GROUP BY rg.object_id, i.name
ORDER BY table_name;
GO

/*==========================================================================
  6.2  Deletes leave holes: delete every 3rd row
  EXPECT: total_rows unchanged, deleted_rows ~33 %. Scans still read
          (and then filter out) the deleted rows.
==========================================================================*/
DELETE FROM dbo.LoadTarget WHERE SalesID % 3 = 0;
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
GO

/*==========================================================================
  6.3  REORGANIZE: online, cheap, merges / recompresses rowgroups whose
       deleted fraction is > 10 %, compresses CLOSED delta stores.
       (COMPRESS_ALL_ROW_GROUPS = ON also forces OPEN ones.)
  EXPECT: deleted_rows back to 0, rowgroups merged (trim_reason REORG),
          row_groups count drops.
==========================================================================*/
ALTER INDEX CCI_LoadTarget ON dbo.LoadTarget REORGANIZE;
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
GO

/*==========================================================================
  6.4  REBUILD: offline by default (ONLINE = ON on Enterprise/Developer),
       rewrites everything. On 2022 an ordered CCI is re-sorted on its ORDER
       key during the rebuild (within the memory grant).
       Use per partition on large tables.
==========================================================================*/
ALTER INDEX CCI_LoadTarget ON dbo.LoadTarget REBUILD WITH (MAXDOP = 1);
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget', @Detail = 0;
GO

SELECT COUNT(*) FROM dbo.LoadTarget

/*  WRAP-UP:
    - Schedule REORGANIZE after loads (cheap) instead of blind REBUILDs.
    - REBUILD (per partition) when ordering / rowgroup quality must be
      restored.
    - Monitor with 6.1 - before users notice.                              */
