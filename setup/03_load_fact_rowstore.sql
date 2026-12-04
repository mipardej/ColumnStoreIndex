/*============================================================================
  ColumnStoreDemo - Setup 03: the rowstore fact table (source of truth)

  dbo.FactSales_Rowstore
    - @Rows rows (default 20,000,000 => ~19 full columnstore rowgroups)
    - SalesID is ascending AND correlated with OrderDate, like a real
      append-only sales table (orders arrive in date order).
    - Values are pseudo-random but deterministic (MD5 of SalesID), so every
      rebuild gives identical data and identical demo numbers.
    - Classic OLTP-style indexing: clustered PK on SalesID, NCIs on
      CustomerID and OrderDateKey.

  Runtime: roughly 3-6 minutes for 20M rows on a laptop.
  Scale @Rows down (e.g. 10,000,000) for a weak demo machine; keep it
  >= 8,000,000 so you still get a meaningful number of rowgroups.
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
GO

DROP TABLE IF EXISTS dbo.FactSales_Rowstore;
CREATE TABLE dbo.FactSales_Rowstore
(
    SalesID      bigint        NOT NULL,
    OrderDateKey int           NOT NULL,
    OrderDate    date          NOT NULL,
    ShipDate     date          NOT NULL,
    StoreID      int           NOT NULL,
    ProductID    int           NOT NULL,
    CustomerID   int           NOT NULL,
    Channel      varchar(10)   NOT NULL,
    PaymentType  varchar(10)   NOT NULL,
    Quantity     smallint      NOT NULL,
    UnitPrice    decimal(10,2) NOT NULL,
    Discount     decimal(4,2)  NOT NULL,
    SalesAmount  decimal(12,2) NOT NULL,
    OrderNumber  varchar(20)   NOT NULL,
    Notes        nvarchar(200) NULL,
    CONSTRAINT PK_FactSales_Rowstore PRIMARY KEY CLUSTERED (SalesID)
);
GO

DECLARE @Rows      bigint = 20000000;
DECLARE @StartDate date   = '20210101';
DECLARE @Days      int    = DATEDIFF(DAY, '20210101', '20251231') + 1;   -- 1826

WITH L0 AS (SELECT 1 AS c FROM (VALUES (1),(1),(1),(1),(1),(1),(1),(1),(1),(1)) AS v(c)),  -- 10
     L1 AS (SELECT 1 AS c FROM L0 AS a CROSS JOIN L0 AS b),                                -- 100
     L2 AS (SELECT 1 AS c FROM L1 AS a CROSS JOIN L1 AS b),                                -- 10,000
     L3 AS (SELECT 1 AS c FROM L2 AS a CROSS JOIN L2 AS b),                                -- 100,000,000
     Nums AS (SELECT TOP (@Rows) CONVERT(bigint, ROW_NUMBER() OVER (ORDER BY (SELECT NULL))) AS n FROM L3)
INSERT INTO dbo.FactSales_Rowstore WITH (TABLOCK)
(
    SalesID, OrderDateKey, OrderDate, ShipDate, StoreID, ProductID, CustomerID,
    Channel, PaymentType, Quantity, UnitPrice, Discount, SalesAmount, OrderNumber, Notes
)
SELECT
    Nums.n,
    CONVERT(int, CONVERT(char(8), v.OrderDate, 112)),
    v.OrderDate,
    DATEADD(DAY, 1 + (r.r4 / 10) % 7, v.OrderDate),
    v.StoreID,
    v.ProductID,
    v.CustomerID,
    CASE WHEN (r.r1 / 200) % 10 < 6 THEN 'Store'
         WHEN (r.r1 / 200) % 10 < 9 THEN 'Online'
         ELSE 'Phone' END,
    CHOOSE((r.r2 / 5000) % 4 + 1, 'Card', 'Cash', 'Voucher', 'Transfer'),
    v.Quantity,
    pr.UnitPrice,
    v.Discount,
    CONVERT(decimal(12,2), v.Quantity * pr.UnitPrice * (1 - v.Discount)),
    CONCAT('SO', RIGHT(CONCAT('000000000', Nums.n), 9)),
    CASE r.r4 % 50
         WHEN 0 THEN N'Customer requested gift wrapping and a handwritten note'
         WHEN 1 THEN N'Deliver to the back entrance, call before arrival'
         ELSE NULL END
FROM Nums
CROSS APPLY (SELECT HASHBYTES('MD5', CONVERT(binary(8), Nums.n)) AS h) AS hh
CROSS APPLY (SELECT CONVERT(int, SUBSTRING(hh.h,  1, 4)) & 2147483647 AS r1,
                    CONVERT(int, SUBSTRING(hh.h,  5, 4)) & 2147483647 AS r2,
                    CONVERT(int, SUBSTRING(hh.h,  9, 4)) & 2147483647 AS r3,
                    CONVERT(int, SUBSTRING(hh.h, 13, 4)) & 2147483647 AS r4) AS r
CROSS APPLY (SELECT DATEADD(DAY, CONVERT(int, (Nums.n - 1) * @Days / @Rows), @StartDate) AS OrderDate,
                    1 + r.r1 % 200    AS StoreID,
                    1 + r.r2 % 5000   AS ProductID,
                    1 + r.r3 % 200000 AS CustomerID,
                    CONVERT(smallint, 1 + r.r4 % 10) AS Quantity,
                    CONVERT(decimal(4,2), CASE (r.r3 / 200000) % 10 WHEN 0 THEN 0.10
                                                                     WHEN 1 THEN 0.05
                                                                     ELSE 0 END) AS Discount) AS v
CROSS APPLY (SELECT CONVERT(decimal(10,2), 5 + (v.ProductID * 37) % 500 + 0.99) AS UnitPrice) AS pr
OPTION (MAXDOP 0);
GO

-- Typical "well-indexed OLTP" secondary indexes
CREATE NONCLUSTERED INDEX IX_FactSales_Rowstore_CustomerID   ON dbo.FactSales_Rowstore (CustomerID);
CREATE NONCLUSTERED INDEX IX_FactSales_Rowstore_OrderDateKey ON dbo.FactSales_Rowstore (OrderDateKey);
GO

SELECT COUNT_BIG(*) AS rows, MIN(OrderDate) AS first_day, MAX(OrderDate) AS last_day
FROM dbo.FactSales_Rowstore;
GO
