/*============================================================================
  DEMO 2 - Where columnstore wins: scans + aggregations + batch mode
  Duration: ~10 min

  Message: the speed comes from TWO separate things, and you can measure
  each one:
    (a) reading less  - only the referenced columns, compressed, minus
                        eliminated segments              -> STATISTICS IO
    (b) processing smarter - batch mode, ~900 rows per operator call,
                        aggregate pushdown into the scan -> STATISTICS TIME (CPU)
  And since SQL Server 2019 you can get (b) on rowstore too.

  Batch mode on rowstore (2019+, compat 150) is a heuristic: a table of
  131,072+ rows, join/aggregate/window operators, then cost. Blockers
  include LOB columns.

  Turn on "Include Actual Execution Plan" (Ctrl+M) and show the Messages tab.
  Run every query ONCE before the session (warm cache) - we compare
  warm-cache CPU and reads, not disk speed of the demo laptop.
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
SET STATISTICS IO, TIME ON;
GO

/*--------------------------------------------------------------------------
  2.1  Typical ad hoc analytics: revenue by year / category / region
       ROWSTORE, ROW MODE (what you got before SQL Server 2019)
  EXPECT: clustered index scan, ~hundreds of thousands of logical reads,
          several seconds of CPU.
--------------------------------------------------------------------------*/
SELECT  d.CalendarYear, p.Category, s.Region,
        SUM(f.SalesAmount) AS Revenue,
        SUM(f.Quantity)    AS Units,
        COUNT_BIG(*)       AS Orders
FROM dbo.FactSales_Rowstore AS f
JOIN dbo.DimDate    AS d ON d.DateKey   = f.OrderDateKey
JOIN dbo.DimProduct AS p ON p.ProductID = f.ProductID
JOIN dbo.DimStore   AS s ON s.StoreID   = f.StoreID
GROUP BY d.CalendarYear, p.Category, s.Region
ORDER BY d.CalendarYear, p.Category, s.Region
OPTION (USE HINT('DISALLOW_BATCH_MODE'));
GO

/*--------------------------------------------------------------------------
  2.2  Same query, ROWSTORE, BATCH MODE ON ROWSTORE (compat level >= 150)
  EXPECT: same logical reads (still reads every page), noticeably less CPU.
          Plan: Clustered Index Scan with "Actual Execution Mode = Batch".
  TALK:   if the heuristics don't pick batch mode on your build, that's a
          point in itself: on rowstore it is a guess, on columnstore it is
          the default.
  CHECK:  needs compat level >= 150 and Enterprise/Developer edition.
          If it stays in row mode, the Extended Event batch_mode_heuristics
          shows which check failed. USE HINT('ALLOW_BATCH_MODE') does NOT
          force it - it only overrides BATCH_MODE_ON_ROWSTORE = OFF.
--------------------------------------------------------------------------*/
SELECT  d.CalendarYear, p.Category, s.Region,
        SUM(f.SalesAmount) AS Revenue,
        SUM(f.Quantity)    AS Units,
        COUNT_BIG(*)       AS Orders
FROM dbo.FactSales_Rowstore AS f
JOIN dbo.DimDate    AS d ON d.DateKey   = f.OrderDateKey
JOIN dbo.DimProduct AS p ON p.ProductID = f.ProductID
JOIN dbo.DimStore   AS s ON s.StoreID   = f.StoreID
GROUP BY d.CalendarYear, p.Category, s.Region
ORDER BY d.CalendarYear, p.Category, s.Region;
GO

/*--------------------------------------------------------------------------
  2.3  COLUMNSTORE, but ROW MODE forced
  EXPECT: logical reads ~0, lob logical reads small (only 4 columns read).
          CPU still high: we read less, but process row by row.
  TALK:   this isolates the "read less" half of the win.
--------------------------------------------------------------------------*/
--SELECT  d.CalendarYear, p.Category, s.Region,
--        SUM(f.SalesAmount) AS Revenue,
--        SUM(f.Quantity)    AS Units,
--        COUNT_BIG(*)       AS Orders
--FROM dbo.FactSales_CCI AS f
--JOIN dbo.DimDate    AS d ON d.DateKey   = f.OrderDateKey
--JOIN dbo.DimProduct AS p ON p.ProductID = f.ProductID
--JOIN dbo.DimStore   AS s ON s.StoreID   = f.StoreID
--GROUP BY d.CalendarYear, p.Category, s.Region
--ORDER BY d.CalendarYear, p.Category, s.Region
--OPTION (USE HINT('DISALLOW_BATCH_MODE'));
--GO

/*--------------------------------------------------------------------------
  2.4  COLUMNSTORE, BATCH MODE (the normal case)
  EXPECT: fastest by a wide margin - usually 10x+ less CPU than 2.1.
--------------------------------------------------------------------------*/
SELECT  d.CalendarYear, p.Category, s.Region,
        SUM(f.SalesAmount) AS Revenue,
        SUM(f.Quantity)    AS Units,
        COUNT_BIG(*)       AS Orders
FROM dbo.FactSales_CCI AS f
JOIN dbo.DimDate    AS d ON d.DateKey   = f.OrderDateKey
JOIN dbo.DimProduct AS p ON p.ProductID = f.ProductID
JOIN dbo.DimStore   AS s ON s.StoreID   = f.StoreID
GROUP BY d.CalendarYear, p.Category, s.Region
ORDER BY d.CalendarYear, p.Category, s.Region;
GO

/*--------------------------------------------------------------------------
  2.5  Aggregate pushdown + string predicate pushdown
  EXPECT: in the plan, Columnstore Index Scan properties show
          "Actual Number of Locally Aggregated Rows" ~ all qualifying rows,
          and the Hash Match receives almost nothing.
          The Channel = 'Online' filter is applied inside the scan.
--------------------------------------------------------------------------*/
SELECT  f.StoreID, SUM(f.SalesAmount) AS Revenue, COUNT_BIG(*) AS Orders
FROM dbo.FactSales_CCI AS f
WHERE f.Channel = 'Online'
GROUP BY f.StoreID;
GO

/*--------------------------------------------------------------------------
  2.6  Column count matters: you pay per column referenced
  EXPECT: lob logical reads grow with every column you add.
  TALK:   SELECT * against a columnstore is the anti-pattern.
--------------------------------------------------------------------------*/
SELECT SUM(SalesAmount) AS Revenue
FROM dbo.FactSales_CCI;
GO
SELECT SUM(SalesAmount)  AS Revenue,
       MAX(OrderNumber)  AS MaxOrderNumber,
       MAX(Notes)        AS MaxNotes,
       MAX(ShipDate)     AS MaxShipDate,
       MAX(PaymentType)  AS MaxPayment,
       SUM(UnitPrice)    AS SumPrice,
       MAX(CustomerID)   AS MaxCustomer
FROM dbo.FactSales_CCI;
GO

SET STATISTICS IO, TIME OFF;
GO
