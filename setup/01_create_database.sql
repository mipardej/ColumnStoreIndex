/*============================================================================
  ColumnStoreDemo - Setup 01: create database
  Target : SQL Server 2022 (Developer Edition recommended). 2019 works for
           everything except the ordered-CCI demo (5.5).
  Effect : DROPS and recreates database [ColumnStoreDemo].
============================================================================*/
USE master;
GO
SET NOCOUNT ON;

DECLARE @major int = CONVERT(int, SERVERPROPERTY('ProductMajorVersion'));
IF @major < 15
BEGIN
    RAISERROR('This demo needs SQL Server 2019 (15.x) or later. Found major version %d.', 16, 1, @major);
    SET NOEXEC ON;   -- stop the rest of the script
END
GO

IF DB_ID(N'ColumnStoreDemo') IS NOT NULL
BEGIN
    ALTER DATABASE ColumnStoreDemo SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE ColumnStoreDemo;
END
GO

CREATE DATABASE ColumnStoreDemo;
GO

-- Simple recovery => minimally logged bulk loads, small log during setup.
ALTER DATABASE ColumnStoreDemo SET RECOVERY SIMPLE;

-- Pre-size files so setup is not dominated by autogrowth.
ALTER DATABASE ColumnStoreDemo MODIFY FILE (NAME = N'ColumnStoreDemo',     SIZE = 8GB, FILEGROWTH = 1GB);
ALTER DATABASE ColumnStoreDemo MODIFY FILE (NAME = N'ColumnStoreDemo_log', SIZE = 4GB, FILEGROWTH = 1GB);
GO

-- Highest compatibility level the instance supports (160 on 2022, 150 on 2019).
-- Batch mode on rowstore needs >= 150.
DECLARE @compat int = CASE WHEN CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) >= 16 THEN 160 ELSE 150 END;
DECLARE @sql nvarchar(200) = N'ALTER DATABASE ColumnStoreDemo SET COMPATIBILITY_LEVEL = ' + CONVERT(nvarchar(10), @compat) + N';';
EXEC (@sql);
GO

-- Query Store would capture all our demo noise; keep it out of the way.
ALTER DATABASE ColumnStoreDemo SET QUERY_STORE = OFF;
GO

SET NOEXEC OFF;
GO
SELECT name, compatibility_level, recovery_model_desc FROM sys.databases WHERE name = N'ColumnStoreDemo';
GO
