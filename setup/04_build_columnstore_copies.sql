/*============================================================================
  ColumnStoreDemo - Setup 04: columnstore copies of the same data

  dbo.FactSales_CCI
      Built the "right" way: rows arrive in SalesID (= date) order and the
      CCI is built with MAXDOP = 1 so that order survives. Every rowgroup
      covers a narrow, non-overlapping date range => great elimination.

  dbo.FactSales_CCI_Unsorted
      Same 20M rows, same CCI, built from a table that was clustered on
      CustomerID (a very common "we just converted it" scenario).
      Every rowgroup covers ALL dates => segment elimination on dates is dead.

  Technique: rowstore clustered index first, then
      CREATE CLUSTERED COLUMNSTORE INDEX ... WITH (DROP_EXISTING = ON, MAXDOP = 1)
  The index names must match for DROP_EXISTING.
  Why not CCI ... ORDER (col)? It is 2022+ only, it is a best-effort sort
  (overlaps with DOP > 1 or a small memory grant), and Demo 5.5 shows it
  on stage as the fix.

  Runtime: several minutes (two 20M-row sorts + two serial CCI builds).
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
GO

/*---------------------------- sorted copy ---------------------------------*/
DROP TABLE IF EXISTS dbo.FactSales_CCI;
SELECT * INTO dbo.FactSales_CCI FROM dbo.FactSales_Rowstore;
GO
CREATE CLUSTERED INDEX CCI_FactSales_CCI ON dbo.FactSales_CCI (SalesID);
GO
CREATE CLUSTERED COLUMNSTORE INDEX CCI_FactSales_CCI ON dbo.FactSales_CCI
    WITH (DROP_EXISTING = ON, MAXDOP = 1);
GO

/*--------------------------- unsorted copy --------------------------------*/
DROP TABLE IF EXISTS dbo.FactSales_CCI_Unsorted;
SELECT * INTO dbo.FactSales_CCI_Unsorted FROM dbo.FactSales_Rowstore;
GO
CREATE CLUSTERED INDEX CCI_FactSales_CCI_Unsorted ON dbo.FactSales_CCI_Unsorted (CustomerID);
GO
CREATE CLUSTERED COLUMNSTORE INDEX CCI_FactSales_CCI_Unsorted ON dbo.FactSales_CCI_Unsorted
    WITH (DROP_EXISTING = ON, MAXDOP = 1);
GO

/*---------- make sure no rowgroup is left OPEN/CLOSED/TOMBSTONE -----------*/
ALTER INDEX CCI_FactSales_CCI          ON dbo.FactSales_CCI          REORGANIZE;
ALTER INDEX CCI_FactSales_CCI_Unsorted ON dbo.FactSales_CCI_Unsorted REORGANIZE;
GO

-- shrink the log back after the big builds (SIMPLE recovery)
CHECKPOINT;
DBCC SHRINKFILE (N'ColumnStoreDemo_log', 1024) WITH NO_INFOMSGS;
GO

SELECT OBJECT_NAME(object_id) AS table_name, state_desc, COUNT(*) AS row_groups, SUM(total_rows) AS rows
FROM sys.dm_db_column_store_row_group_physical_stats
GROUP BY OBJECT_NAME(object_id), state_desc
ORDER BY table_name;
GO
