/*============================================================================
  DEMO 5 - Myth #3: "Segment elimination just happens"
  Duration: ~10 min

  Message: elimination is a simple min/max check per segment. It only
  works if (1) the data is physically clustered on the filtered column,
  (2) the predicate can be compared to min/max directly, and (3) new loads
  do not smear wide ranges into new rowgroups.

  Watch the Messages tab for:  "Segment reads N, segment skipped M."
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
GO

/*==========================================================================
  5.1  Same data, same index type, different physical order
  EXPECT sorted  : narrow, ascending OrderDateKey range per segment
  EXPECT unsorted: EVERY segment spans 20210101 .. 20251231
==========================================================================*/
EXEC dbo.usp_Segments N'dbo.FactSales_CCI',          N'OrderDateKey';
EXEC dbo.usp_Segments N'dbo.FactSales_CCI_Unsorted', N'OrderDateKey';

EXEC dbo.usp_SegmentOverlap N'dbo.FactSales_CCI',          N'OrderDateKey', 20240301, 20240331;
EXEC dbo.usp_SegmentOverlap N'dbo.FactSales_CCI_Unsorted', N'OrderDateKey', 20240301, 20240331;
GO

/*==========================================================================
  5.2  One month of revenue
  EXPECT sorted  : Segment reads 1-2, segment skipped ~18
  EXPECT unsorted: Segment reads ~20, segment skipped 0
==========================================================================*/
SET STATISTICS IO, TIME ON;
GO
SELECT SUM(SalesAmount) AS Revenue, COUNT_BIG(*) AS Orders
FROM dbo.FactSales_CCI
WHERE OrderDateKey BETWEEN 20240301 AND 20240331;

SELECT SUM(SalesAmount) AS Revenue, COUNT_BIG(*) AS Orders
FROM dbo.FactSales_CCI_Unsorted
WHERE OrderDateKey BETWEEN 20240301 AND 20240331;
GO

/*==========================================================================
  5.3  Predicate shape - all on the SORTED table, all return the same rows
==========================================================================*/

-- a) Range on the date column itself              EXPECT: elimination
SELECT SUM(SalesAmount) AS Revenue
FROM dbo.FactSales_CCI
WHERE OrderDate >= '20240301' AND OrderDate < '20240401';

-- b) Function on the column                       EXPECT: segment skipped 0
SELECT SUM(SalesAmount) AS Revenue
FROM dbo.FactSales_CCI
WHERE YEAR(OrderDate) = 2024 AND MONTH(OrderDate) = 3;

-- c) Conversion on the column                     EXPECT: segment skipped 0
SELECT SUM(SalesAmount) AS Revenue
FROM dbo.FactSales_CCI
WHERE LEFT(CONVERT(char(8), OrderDateKey), 6) = '202403';

-- d) Filter on the DIMENSION (star-schema style)
--    OBSERVED (2022, batch mode, DOP 8): Segment reads 1, skipped 19.
--    The query has no range on OrderDateKey, but the batch-mode hash join
--    builds a bitmap from the 31 matching DateKeys and pushes it into the
--    columnstore scan (plan: Predicate PROBE(Opt_Bitmap...)). The bitmap
--    also carries the min/max of those keys, so rowgroups outside that
--    range are skipped AT RUN TIME.
--    TALK: the engine can rescue you here, but only with this plan shape:
--          batch mode + hash join + bitmap pushed into the scan.
SELECT SUM(f.SalesAmount) AS Revenue
FROM dbo.FactSales_CCI AS f
JOIN dbo.DimDate       AS d ON d.DateKey = f.OrderDateKey
WHERE d.CalendarYear = 2024 AND d.MonthNumber = 3;

-- d2) Same query, row mode                         EXPECT: segment skipped 0
--    Row-mode bitmaps filter rows but don't skip rowgroups.
--    VERIFY IN REHEARSAL - if it still skips, drop d2 and keep the TALK above.
SELECT SUM(f.SalesAmount) AS Revenue
FROM dbo.FactSales_CCI AS f
JOIN dbo.DimDate       AS d ON d.DateKey = f.OrderDateKey
WHERE d.CalendarYear = 2024 AND d.MonthNumber = 3
OPTION (USE HINT('DISALLOW_BATCH_MODE'));

-- e) Same intent, range resolved first             EXPECT: elimination is back
--    (works with variables/parameters: elimination is evaluated at run time)
DECLARE @lo int, @hi int;
SELECT @lo = MIN(DateKey), @hi = MAX(DateKey)
FROM dbo.DimDate WHERE CalendarYear = 2024 AND MonthNumber = 3;

SELECT SUM(f.SalesAmount) AS Revenue
FROM dbo.FactSales_CCI AS f
JOIN dbo.DimDate       AS d ON d.DateKey = f.OrderDateKey
WHERE f.OrderDateKey BETWEEN @lo AND @hi;

-- f) OR across columns                             EXPECT: segment skipped 0
SELECT SUM(SalesAmount) AS Revenue
FROM dbo.FactSales_CCI
WHERE OrderDateKey BETWEEN 20240301 AND 20240331
   OR StoreID = 17;
GO
SET STATISTICS IO, TIME OFF;
GO

/*==========================================================================
  5.4  Late-arriving data smears a perfect table
       Load 4 full, perfectly ordered rowgroups (Jan 2021 - mid Jan 2022),
       then one "correction feed" of 1,048,576 rows spread over all of 2021.
  EXPECT: before - query for one week reads 1 segment, skips 3
          after  - reads 2: the late rowgroup spans the entire year and
                   will be read by EVERY 2021 query from now on.
==========================================================================*/
EXEC dbo.usp_ResetLoadTarget;
GO
INSERT INTO dbo.LoadTarget
SELECT * FROM dbo.FactSales_Rowstore WHERE SalesID <= 4194304      -- 4 x 1,048,576
OPTION (MAXDOP 1);
GO
EXEC dbo.usp_Segments N'dbo.LoadTarget', N'OrderDateKey';

SET STATISTICS IO ON;
SELECT SUM(SalesAmount) AS Revenue FROM dbo.LoadTarget WHERE OrderDateKey BETWEEN 20210607 AND 20210613;
SET STATISTICS IO OFF;
GO

-- the late feed: 2021 rows in customer order (= random dates within 2021)
INSERT INTO dbo.LoadTarget
SELECT TOP (1048576) * FROM dbo.FactSales_CCI_Unsorted WHERE OrderDateKey < 20220101
OPTION (MAXDOP 1);
GO
EXEC dbo.usp_Segments N'dbo.LoadTarget', N'OrderDateKey';

SET STATISTICS IO ON;
SELECT SUM(SalesAmount) AS Revenue FROM dbo.LoadTarget WHERE OrderDateKey BETWEEN 20210607 AND 20210613;
SET STATISTICS IO OFF;
GO

/*==========================================================================
  5.5  Fix: ORDERED clustered columnstore (SQL Server 2022+)
       Rebuild with ORDER and MAXDOP 1 for the tightest segments.
       (ORDER sorts within the available memory grant; with MAXDOP > 1
        or a small grant you get "mostly" sorted, not perfect.)
==========================================================================*/
IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16
BEGIN
    EXEC (N'CREATE CLUSTERED COLUMNSTORE INDEX CCI_LoadTarget ON dbo.LoadTarget
            ORDER (OrderDateKey)
            WITH (DROP_EXISTING = ON, MAXDOP = 1);');
END
ELSE
BEGIN
    -- SQL Server 2019 and older: the classic workaround
    CREATE CLUSTERED INDEX CCI_LoadTarget ON dbo.LoadTarget (OrderDateKey) WITH (DROP_EXISTING = ON);
    CREATE CLUSTERED COLUMNSTORE INDEX CCI_LoadTarget ON dbo.LoadTarget WITH (DROP_EXISTING = ON, MAXDOP = 1);
END;
GO
EXEC dbo.usp_Segments N'dbo.LoadTarget', N'OrderDateKey';

IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16      -- 2022+: shows the ORDER key
    EXEC (N'SELECT c.name AS order_column, ic.column_store_order_ordinal
            FROM sys.index_columns AS ic
            JOIN sys.columns       AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
            WHERE ic.object_id = OBJECT_ID(N''dbo.LoadTarget'') AND ic.column_store_order_ordinal > 0;');

SET STATISTICS IO ON;
SELECT SUM(SalesAmount) AS Revenue FROM dbo.LoadTarget WHERE OrderDateKey BETWEEN 20210607 AND 20210613;
SET STATISTICS IO OFF;
GO

/*  WRAP-UP:
    - Elimination = min/max per segment. Ordered data or nothing.
    - Order is set at LOAD / BUILD time; ORDER BY in INSERT...SELECT is not
      a guarantee, parallelism scrambles it, late data smears it.
    - Write predicates as direct ranges on the fact column; resolve
      dimension filters to key ranges when it matters.
    - Partitioning on the same key gives you a coarse, guaranteed
      elimination layer (and per-partition rebuilds).
    - Strings: segment elimination on string columns only from SQL Server
      2022 (and not for LOB types).                                        */
