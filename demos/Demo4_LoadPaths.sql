/*============================================================================
  DEMO 4 - Myth #2: "Any bulk load is a good load"
  Duration: ~12 min

  Message: the SAME rows can end up as perfect 1,048,576-row compressed
  rowgroups, as dozens of undersized ones, or as an uncompressed delta
  store - depending only on HOW you load them. The magic numbers:
      102,400   rows per batch (per thread!) -> direct to compressed rowgroup
      1,048,576 rows                         -> maximum rowgroup size
  Nothing fails, nothing warns. You only see it in the DMVs.

  Source for all loads: dbo.FactSales_Rowstore (ordered by SalesID).
  Target: dbo.LoadTarget, an empty CCI recreated by dbo.usp_ResetLoadTarget.
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
GO

/*==========================================================================
  4.1  Trickle load: 100 batches x 10,000 rows
       (= SSIS default DefaultBufferMaxRows, many ORM / app batch sizes)
  EXPECT: ONE OPEN rowgroup with 1,000,000 rows - all in the delta store,
          uncompressed, row format. The tuple mover will NOT compress it:
          it only compresses CLOSED rowgroups (1,048,576 rows).
          (SQL 2019+: a background merge task may compress old OPEN
          rowgroups after an internal threshold - not on stage, not
          something to plan a load around.)
==========================================================================*/
EXEC dbo.usp_ResetLoadTarget;
GO
DECLARE @i int = 0, @batch int = 10000;
WHILE @i < 100
BEGIN
    INSERT INTO dbo.LoadTarget
    SELECT * FROM dbo.FactSales_Rowstore
    WHERE SalesID >  @i      * @batch
      AND SalesID <= (@i + 1) * @batch;
    SET @i += 1;
END;
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
GO

-- How does a query feel against a delta store?
SET STATISTICS IO, TIME ON;
SELECT StoreID, SUM(SalesAmount) AS Revenue FROM dbo.LoadTarget GROUP BY StoreID;
SET STATISTICS IO, TIME OFF;
GO
-- EXPECT: "logical reads" in the thousands (B-tree pages), not lob reads.

-- Fix: compress it explicitly
ALTER INDEX CCI_LoadTarget ON dbo.LoadTarget REORGANIZE WITH (COMPRESS_ALL_ROW_GROUPS = ON);
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';    -- COMPRESSED + TOMBSTONE; size_mb drops a lot
GO
SET STATISTICS IO, TIME ON;
SELECT StoreID, SUM(SalesAmount) AS Revenue FROM dbo.LoadTarget GROUP BY StoreID;
SET STATISTICS IO, TIME OFF;
GO

/*==========================================================================
  4.2  The 102,400 threshold - one row makes the difference
  EXPECT: batch of 102,399 -> OPEN delta rowgroup
          batch of 102,400 -> COMPRESSED rowgroup, trim_reason BULKLOAD
==========================================================================*/
EXEC dbo.usp_ResetLoadTarget;
GO
INSERT INTO dbo.LoadTarget
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID BETWEEN 1 AND 102399;

INSERT INTO dbo.LoadTarget
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID BETWEEN 200001 AND 302400;
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
GO

/*==========================================================================
  4.3  "We bulk load!" - in batches of 150,000
       Every batch >= 102,400 so everything is compressed. Looks healthy.
  EXPECT: 10 COMPRESSED rowgroups x 150,000 rows, trim_reason BULKLOAD,
          vs. 2 rowgroups (1,048,576 + 451,424) for a single 1.5M insert.
  TALK:   7x more rowgroups for the same data: worse compression, more
          segment metadata, fewer rows per batch-mode pass.
          bcp -b / BULK INSERT BATCHSIZE / SqlBulkCopy.BatchSize /
          ADF "write batch size" / SSIS "Maximum insert commit size"
          all control this.
==========================================================================*/
EXEC dbo.usp_ResetLoadTarget;
GO
DECLARE @i int = 0, @batch int = 150000;
WHILE @i < 10
BEGIN
    INSERT INTO dbo.LoadTarget
    SELECT * FROM dbo.FactSales_Rowstore
    WHERE SalesID >  @i      * @batch
      AND SalesID <= (@i + 1) * @batch;
    SET @i += 1;
END;
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget', @Detail = 0;
GO

EXEC dbo.usp_ResetLoadTarget;
GO
INSERT INTO dbo.LoadTarget
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID <= 1500000;
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget', @Detail = 0;
-- Compare: row_groups, avg_rows_per_compressed_rg, size_mb
GO

/*==========================================================================
  4.4  Parallel load with TABLOCK: each thread builds its OWN rowgroups
       Set @dop to the number of cores on the demo machine (>= 4).
  EXPECT: 2,000,000 rows at DOP 8 -> ~8 rowgroups of ~250,000 (BULKLOAD)
          2,000,000 rows at DOP 1 -> 1,048,576 + 951,424
  BONUS : 600,000 rows at DOP 8 -> ~75,000 per thread < 102,400
          -> the whole "bulk load" lands in delta stores.
  ALSO  : parallel threads interleave the input -> rowgroups overlap on
          SalesID/date. That kills elimination (see Demo 5).
==========================================================================*/
EXEC dbo.usp_ResetLoadTarget;
GO
INSERT INTO dbo.LoadTarget WITH (TABLOCK)
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID <= 2000000
OPTION (MAXDOP 8);
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
EXEC dbo.usp_Segments  N'dbo.LoadTarget', N'SalesID';        -- overlapping ranges
GO

--SELECT SalesId FROM dbo.LoadTarget WHERE SalesId > 1700000

EXEC dbo.usp_ResetLoadTarget;
GO
INSERT INTO dbo.LoadTarget WITH (TABLOCK)
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID <= 2000000
OPTION (MAXDOP 1);
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
EXEC dbo.usp_Segments  N'dbo.LoadTarget', N'SalesID';        -- clean, ascending ranges
GO

-- BONUS: the "parallel bulk load that is actually a trickle load"
EXEC dbo.usp_ResetLoadTarget;
GO
INSERT INTO dbo.LoadTarget WITH (TABLOCK)
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID <= 600000
OPTION (MAXDOP 8);
GO
EXEC dbo.usp_RowGroups N'dbo.LoadTarget';
GO

/*==========================================================================
  4.5  Dictionary pressure: rowgroups trimmed by the 16 MB dictionary limit
       A 256-char string with 300,000 distinct values, repeated.
  EXPECT: rowgroups far below 1,048,576 with trim_reason DICTIONARY_SIZE.
          (Exact sizes vary by version/build - the reason code is the point.)
  TALK:   wide, high-cardinality strings (GUIDs as varchar, URLs, JSON,
          free text) shrink your rowgroups no matter how you load.
==========================================================================*/
DROP TABLE IF EXISTS dbo.WideStrings;
CREATE TABLE dbo.WideStrings
(
    id      int          NOT NULL,
    Payload varchar(300) NOT NULL,
    INDEX CCI_WideStrings CLUSTERED COLUMNSTORE
);
GO
WITH L0 AS (SELECT 1 AS c FROM (VALUES (1),(1),(1),(1),(1),(1),(1),(1),(1),(1)) AS v(c)),
     L1 AS (SELECT 1 AS c FROM L0 AS a CROSS JOIN L0 AS b),
     L2 AS (SELECT 1 AS c FROM L1 AS a CROSS JOIN L1 AS b),
     L3 AS (SELECT 1 AS c FROM L2 AS a CROSS JOIN L2 AS b),
     Nums AS (SELECT TOP (3000000) CONVERT(bigint, ROW_NUMBER() OVER (ORDER BY (SELECT NULL))) AS n FROM L3)
INSERT INTO dbo.WideStrings WITH (TABLOCK) (id, Payload)
SELECT CONVERT(int, n),
       REPLICATE(CONVERT(char(64), HASHBYTES('SHA2_256', CONVERT(binary(8), n % 300000)), 2), 4)
FROM Nums
OPTION (MAXDOP 1);
GO

--SELECT TOP 100 * FROM dbo.WideStrings

EXEC dbo.usp_RowGroups  N'dbo.WideStrings', @Detail = 0;
EXEC dbo.usp_ColumnSizes N'dbo.WideStrings';
GO

/*==========================================================================
  4.6  Memory pressure (talk-only, no live demo)
       Compressing a rowgroup needs a memory grant. Big/wide rows + high
       DOP + small grant => rowgroups trimmed with MEMORY_LIMITATION.
       Check your production tables:
==========================================================================*/
SELECT  OBJECT_SCHEMA_NAME(object_id) + N'.' + OBJECT_NAME(object_id) AS table_name,
        trim_reason_desc,
        COUNT(*)        AS row_groups,
        AVG(total_rows) AS avg_rows
FROM sys.dm_db_column_store_row_group_physical_stats
WHERE state_desc = 'COMPRESSED'
  AND total_rows < 1048576
GROUP BY object_id, trim_reason_desc
ORDER BY table_name, row_groups DESC;
GO

/*  WRAP-UP - a "good load" is:
    - >= 102,400 rows per batch PER THREAD, ideally close to 1,048,576
    - into a table/partition where it lands in the order you filter on
    - with DOP chosen deliberately (TABLOCK => parallel => more, smaller,
      overlapping rowgroups)
    - followed by a check of sys.dm_db_column_store_row_group_physical_stats */
