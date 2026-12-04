/*============================================================================
  DEMO 3 - Myth #1: "Columnstore is always faster"
  Duration: ~8 min

  Message: columnstore answers "summarize a lot of rows, few columns".
  It is bad at "give me THIS row / these few rows, all columns", at
  "TOP n by key", and at modifying rows. Each of these quietly loses to a
  plain B-tree - and nothing warns you.

  Ctrl+M on, Messages tab visible.
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
SET STATISTICS IO, TIME ON;
GO

/*--------------------------------------------------------------------------
  3.1  Singleton lookup by key, all columns
  EXPECT rowstore : clustered index seek, 3-4 logical reads, 0 ms.
  EXPECT CCI      : elimination keeps it to ONE rowgroup (SalesID is
                    sorted), but it must decompress 15 segments of
                    ~1M rows to return 1 row: hundreds of lob reads.
  EXPECT unsorted : no elimination on SalesID -> every rowgroup.
--------------------------------------------------------------------------*/
DECLARE @id bigint = 12345678;

SELECT * FROM dbo.FactSales_Rowstore     WHERE SalesID = @id;
SELECT * FROM dbo.FactSales_CCI          WHERE SalesID = @id;
SELECT * FROM dbo.FactSales_CCI_Unsorted WHERE SalesID = @id;
GO

/*--------------------------------------------------------------------------
  3.2  "Show me this customer's history" - ~100 rows, all columns
  EXPECT rowstore: NCI seek + ~100 key lookups, a few hundred reads, ~0 ms.
  EXPECT CCI     : full scan of every rowgroup (CustomerID is random within
                   the date-ordered rowgroups), noticeably more CPU.
--------------------------------------------------------------------------*/
DECLARE @cust int = 4242;

SELECT * FROM dbo.FactSales_Rowstore WHERE CustomerID = @cust ORDER BY OrderDate;
SELECT * FROM dbo.FactSales_CCI      WHERE CustomerID = @cust ORDER BY OrderDate;
GO

/*--------------------------------------------------------------------------
  3.3  The fix that people forget exists (SQL Server 2016+):
       a nonclustered B-tree index ON TOP of a clustered columnstore.
  EXPECT: index seek + lookups into the CCI. Back to milliseconds.
  TALK:   cost = extra storage + every load/delete now maintains a B-tree
          too (slower loads). Add it for the access path you actually need.
--------------------------------------------------------------------------*/
CREATE NONCLUSTERED INDEX IX_FactSales_CCI_CustomerID ON dbo.FactSales_CCI (CustomerID);
GO
DECLARE @cust int = 4242;
SELECT * FROM dbo.FactSales_CCI WHERE CustomerID = @cust ORDER BY OrderDate;
GO
DROP INDEX IX_FactSales_CCI_CustomerID ON dbo.FactSales_CCI;
GO

/*--------------------------------------------------------------------------
  3.4  "Latest 10 orders" - TOP n ORDER BY key
  EXPECT rowstore: backward scan of the clustered index, reads ~a handful of pages.
  EXPECT CCI     : scans the whole table (Top N Sort over all rows) - columnstore
                   has no order to walk.
--------------------------------------------------------------------------*/
SELECT TOP (10) SalesID, OrderDate, CustomerID, SalesAmount
FROM dbo.FactSales_Rowstore ORDER BY SalesID DESC;

SELECT TOP (10) SalesID, OrderDate, CustomerID, SalesAmount
FROM dbo.FactSales_CCI ORDER BY SalesID DESC;
GO

/*--------------------------------------------------------------------------
  3.5  Updates: correct a discount for one week of orders (~75k rows)
       Done in a transaction and rolled back, so the demo data stays clean.
  EXPECT: CCI update is slower and writes far more log:
          every updated row = delete-bitmap entry + a new row in a delta store.
--------------------------------------------------------------------------*/
SET STATISTICS IO OFF;
GO
BEGIN TRANSACTION;
    UPDATE dbo.FactSales_Rowstore
       SET Discount = 0.15, SalesAmount = CONVERT(decimal(12,2), Quantity * UnitPrice * 0.85)
     WHERE OrderDateKey BETWEEN 20240301 AND 20240307;

    SELECT 'Rowstore' AS target, dt.database_transaction_log_record_count AS log_records,
           CONVERT(decimal(12,1), dt.database_transaction_log_bytes_used / 1048576.0) AS log_mb
    FROM sys.dm_tran_database_transactions AS dt
    JOIN sys.dm_tran_current_transaction   AS ct ON ct.transaction_id = dt.transaction_id
    WHERE dt.database_id = DB_ID();
ROLLBACK TRANSACTION;
GO
BEGIN TRANSACTION;
    UPDATE dbo.FactSales_CCI
       SET Discount = 0.15, SalesAmount = CONVERT(decimal(12,2), Quantity * UnitPrice * 0.85)
     WHERE OrderDateKey BETWEEN 20240301 AND 20240307;

    SELECT 'Columnstore' AS target, dt.database_transaction_log_record_count AS log_records,
           CONVERT(decimal(12,1), dt.database_transaction_log_bytes_used / 1048576.0) AS log_mb
    FROM sys.dm_tran_database_transactions AS dt
    JOIN sys.dm_tran_current_transaction   AS ct ON ct.transaction_id = dt.transaction_id
    WHERE dt.database_id = DB_ID();

    -- the side effect, visible inside the transaction:
    SELECT state_desc, COUNT(*) AS row_groups, SUM(total_rows) AS rows, SUM(deleted_rows) AS deleted_rows
    FROM sys.dm_db_column_store_row_group_physical_stats
    WHERE object_id = OBJECT_ID(N'dbo.FactSales_CCI')
    GROUP BY state_desc;
ROLLBACK TRANSACTION;
GO

SET STATISTICS TIME OFF;
GO

/*  WRAP-UP for this demo - when rowstore wins:
    - point lookups / small ranges on a key that is not the CCI's sort order
    - SELECT * of a few rows (you decompress whole segments for each column)
    - TOP n ORDER BY key
    - frequent UPDATEs / singleton DELETEs
    - small tables (< a few million rows: few rowgroups, little to gain)
    Answer is often "both": CCI + targeted NCI, or rowstore + NCCI.        */
