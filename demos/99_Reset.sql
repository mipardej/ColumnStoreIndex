/*============================================================================
  Reset between rehearsals: removes everything the demos create.
  The base tables (FactSales_Rowstore, FactSales_CCI, FactSales_CCI_Unsorted,
  dimensions) are never modified by the demos (Demo 3 updates roll back).
============================================================================*/
USE ColumnStoreDemo;
GO
DROP TABLE IF EXISTS dbo.Anatomy;
DROP TABLE IF EXISTS dbo.LoadTarget;
DROP TABLE IF EXISTS dbo.WideStrings;

IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FactSales_CCI_CustomerID' AND object_id = OBJECT_ID(N'dbo.FactSales_CCI'))
    DROP INDEX IX_FactSales_CCI_CustomerID ON dbo.FactSales_CCI;
GO
CHECKPOINT;
GO

-- Sanity check: base tables are still in pristine shape
EXEC dbo.usp_RowGroups N'dbo.FactSales_CCI',          @Detail = 0;
EXEC dbo.usp_RowGroups N'dbo.FactSales_CCI_Unsorted', @Detail = 0;
GO

-- Optional: warm the cache before going on stage (runs the big scans once)
SELECT COUNT_BIG(*), SUM(SalesAmount) FROM dbo.FactSales_Rowstore WITH (INDEX(1)) OPTION (USE HINT('DISALLOW_BATCH_MODE'));
SELECT COUNT_BIG(*), SUM(SalesAmount), MAX(OrderNumber), MAX(Notes) FROM dbo.FactSales_CCI;
SELECT COUNT_BIG(*), SUM(SalesAmount) FROM dbo.FactSales_CCI_Unsorted;
GO
