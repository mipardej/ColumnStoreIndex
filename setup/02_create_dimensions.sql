/*============================================================================
  ColumnStoreDemo - Setup 02: dimension tables
  DimDate (2021-2025), DimProduct (5,000), DimStore (200), DimCustomer (200,000)
  All values are deterministic so every rehearsal produces the same data.
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
SET LANGUAGE us_english;   -- DATENAME output
GO

/*----------------------------------------------------------------------------
  DimDate
----------------------------------------------------------------------------*/
DROP TABLE IF EXISTS dbo.DimDate;
CREATE TABLE dbo.DimDate
(
    DateKey         int          NOT NULL CONSTRAINT PK_DimDate PRIMARY KEY CLUSTERED,
    [Date]          date         NOT NULL,
    CalendarYear    smallint     NOT NULL,
    CalendarQuarter tinyint      NOT NULL,
    MonthNumber     tinyint      NOT NULL,
    [MonthName]     varchar(10)  NOT NULL,
    DayOfMonth      tinyint      NOT NULL,
    DayOfWeekName   varchar(10)  NOT NULL,
    IsWeekend       bit          NOT NULL
);

WITH n AS
(
    SELECT TOP (DATEDIFF(DAY, '20210101', '20251231') + 1)
           ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS i
    FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b
),
d AS (SELECT DATEADD(DAY, CONVERT(int, i), CONVERT(date, '20210101')) AS dt FROM n)
INSERT INTO dbo.DimDate
SELECT CONVERT(int, CONVERT(char(8), dt, 112)),
       dt,
       YEAR(dt),
       DATEPART(QUARTER, dt),
       MONTH(dt),
       DATENAME(MONTH, dt),
       DAY(dt),
       DATENAME(WEEKDAY, dt),
       CASE WHEN DATENAME(WEEKDAY, dt) IN ('Saturday', 'Sunday') THEN 1 ELSE 0 END
FROM d;
GO

/*----------------------------------------------------------------------------
  DimProduct  (ListPrice formula is reused by the fact generator)
----------------------------------------------------------------------------*/
DROP TABLE IF EXISTS dbo.DimProduct;
CREATE TABLE dbo.DimProduct
(
    ProductID   int           NOT NULL CONSTRAINT PK_DimProduct PRIMARY KEY CLUSTERED,
    ProductName varchar(50)   NOT NULL,
    Category    varchar(20)   NOT NULL,
    Subcategory varchar(40)   NOT NULL,
    Brand       varchar(20)   NOT NULL,
    Color       varchar(10)   NOT NULL,
    ListPrice   decimal(10,2) NOT NULL
);

WITH n AS
(
    SELECT TOP (5000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS id
    FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b
),
c AS
(
    SELECT id,
           CHOOSE(id % 10 + 1, 'Bikes', 'Components', 'Clothing', 'Accessories', 'Electronics',
                               'Home', 'Garden', 'Toys', 'Sports', 'Books') AS Category
    FROM n
)
INSERT INTO dbo.DimProduct
SELECT id,
       CONCAT('Product ', RIGHT(CONCAT('0000', id), 5)),
       Category,
       CONCAT(Category, ' - Line ', (id / 10) % 5 + 1),
       CONCAT('Brand ', CHAR(65 + id % 26)),
       CHOOSE(id % 6 + 1, 'Black', 'White', 'Red', 'Blue', 'Silver', 'Green'),
       CONVERT(decimal(10,2), 5 + (id * 37) % 500 + 0.99)
FROM c;
GO

/*----------------------------------------------------------------------------
  DimStore
----------------------------------------------------------------------------*/
DROP TABLE IF EXISTS dbo.DimStore;
CREATE TABLE dbo.DimStore
(
    StoreID   int         NOT NULL CONSTRAINT PK_DimStore PRIMARY KEY CLUSTERED,
    StoreName varchar(30) NOT NULL,
    Region    varchar(10) NOT NULL,
    Country   varchar(20) NOT NULL,
    OpenDate  date        NOT NULL
);

WITH n AS
(
    SELECT TOP (200) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS id
    FROM sys.all_objects
)
INSERT INTO dbo.DimStore
SELECT id,
       CONCAT('Store ', RIGHT(CONCAT('00', id), 3)),
       CHOOSE(id % 5 + 1, 'North', 'South', 'East', 'West', 'Central'),
       CHOOSE(id % 10 + 1, 'Poland', 'Germany', 'Czechia', 'Slovakia', 'Austria',
                           'Netherlands', 'Denmark', 'Sweden', 'France', 'Italy'),
       DATEADD(DAY, -(id * 13), CONVERT(date, '20201231'))
FROM n;
GO

/*----------------------------------------------------------------------------
  DimCustomer
----------------------------------------------------------------------------*/
DROP TABLE IF EXISTS dbo.DimCustomer;
CREATE TABLE dbo.DimCustomer
(
    CustomerID   int           NOT NULL CONSTRAINT PK_DimCustomer PRIMARY KEY CLUSTERED,
    CustomerName nvarchar(50)  NOT NULL,
    Segment      varchar(20)   NOT NULL,
    Country      varchar(20)   NOT NULL,
    BirthYear    smallint      NOT NULL
);

WITH n AS
(
    SELECT TOP (200000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS id
    FROM sys.all_objects AS a CROSS JOIN sys.all_objects AS b
)
INSERT INTO dbo.DimCustomer WITH (TABLOCK)
SELECT id,
       CONCAT(N'Customer ', RIGHT(CONCAT('00000', id), 6)),
       CHOOSE(id % 3 + 1, 'Consumer', 'Corporate', 'Small Business'),
       CHOOSE(id % 10 + 1, 'Poland', 'Germany', 'Czechia', 'Slovakia', 'Austria',
                           'Netherlands', 'Denmark', 'Sweden', 'France', 'Italy'),
       CONVERT(smallint, 1950 + id % 55)
FROM n;
GO

SELECT 'DimDate' AS tbl, COUNT(*) AS rows FROM dbo.DimDate
UNION ALL SELECT 'DimProduct',  COUNT(*) FROM dbo.DimProduct
UNION ALL SELECT 'DimStore',    COUNT(*) FROM dbo.DimStore
UNION ALL SELECT 'DimCustomer', COUNT(*) FROM dbo.DimCustomer;
GO
