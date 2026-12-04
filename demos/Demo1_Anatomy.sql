/*============================================================================
  DEMO 1 - Anatomy: rowgroups, segments, dictionaries, delta store
  Session segment: "How columnstore actually stores your table"
  Duration: ~8 min

  Message: a columnstore is NOT "an index on columns". It is a table chopped
  into rowgroups (up to 1,048,576 rows), each rowgroup chopped into one
  compressed segment per column, plus a row-mode delta store and a delete
  bitmap on the side. Everything else in this session follows from that.
============================================================================*/
USE ColumnStoreDemo;
GO
SET NOCOUNT ON;
GO

/*--------------------------------------------------------------------------
  1.1  Same 20M rows, three tables. Look at the sizes.
  EXPECT: FactSales_Rowstore several GB incl. NCIs; both CCIs a fraction of it.
          The UNSORTED CCI is a bit bigger - sort order affects compression too.
--------------------------------------------------------------------------*/
EXEC dbo.usp_TableSizes;
GO

/*--------------------------------------------------------------------------
  1.2  Rowgroups
  EXPECT: ~19 COMPRESSED rowgroups of 1,048,576 rows + one smaller last one.
          trim_reason for the last one: RESIDUAL_ROW_GROUP (just the leftovers).
--------------------------------------------------------------------------*/
EXEC dbo.usp_RowGroups N'dbo.FactSales_CCI';
GO

/*--------------------------------------------------------------------------
  1.3  Segments = rowgroups x columns
  NOTE: counts what the engine stores, internal columns included.
        Observed: 16 columns = the table's 15 + an undocumented internal
        column_id 65535 (no sys.columns row, one segment per rowgroup).
        usp_ColumnSizes (1.4) lists it as "(internal, column_id 65535)".
--------------------------------------------------------------------------*/
SELECT  COUNT(*)                     AS segments,
        COUNT(DISTINCT s.segment_id) AS row_groups,
        COUNT(DISTINCT s.column_id)  AS columns
FROM sys.column_store_segments AS s
JOIN sys.partitions AS p ON p.hobt_id = s.hobt_id
WHERE p.object_id = OBJECT_ID(N'dbo.FactSales_CCI');
GO

/*--------------------------------------------------------------------------
  1.4  Which columns cost what?
  EXPECT: OrderNumber (unique string) and SalesAmount dominate.
          Channel / PaymentType (3-4 distinct values) are almost free.
          Notes (mostly NULL) is tiny.
  TALK:   cardinality and data type drive compression, not the row count.
--------------------------------------------------------------------------*/
EXEC dbo.usp_ColumnSizes N'dbo.FactSales_CCI';
GO

/*--------------------------------------------------------------------------
  1.5  Segment metadata: min/max per segment  (the basis of elimination)
  EXPECT: ascending, non-overlapping OrderDateKey ranges, ~3 months each.
          Keep this result on screen - we come back to it in Demo 5.
--------------------------------------------------------------------------*/
EXEC dbo.usp_Segments N'dbo.FactSales_CCI', N'CustomerId';
GO
SELECT TOP 20 * FROM dbo.FactSales_CCI

SELECT s.column_id, s.segment_id, s.primary_dictionary_id, s.secondary_dictionary_id
FROM sys.column_store_segments AS s
JOIN sys.partitions AS p ON p.hobt_id = s.hobt_id
WHERE p.object_id = OBJECT_ID(N'dbo.FactSales_CCI') AND s.column_id IN (2, 3);
/*--------------------------------------------------------------------------
  1.6  The delta store and the delete bitmap in 60 seconds
--------------------------------------------------------------------------*/
DROP TABLE IF EXISTS dbo.Anatomy;
CREATE TABLE dbo.Anatomy
(
    id  int         NOT NULL,
    val varchar(10) NOT NULL,
    INDEX CCI_Anatomy CLUSTERED COLUMNSTORE
);
GO

-- Small insert => goes to an OPEN delta rowgroup (a plain B-tree, row format)
INSERT INTO dbo.Anatomy (id, val) VALUES (1, 'a'), (2, 'b'), (3, 'c');
EXEC dbo.usp_RowGroups N'dbo.Anatomy', @Detail = 1;      -- EXPECT: 1 OPEN, 3 rows
GO

-- Delete from the delta store => physical delete, nothing left behind
DELETE FROM dbo.Anatomy WHERE id = 2;
EXEC dbo.usp_RowGroups N'dbo.Anatomy', @Detail = 1;      -- EXPECT: OPEN, 2 rows
GO

-- Force compression (normally the tuple mover does this for CLOSED rowgroups)
ALTER INDEX CCI_Anatomy ON dbo.Anatomy REORGANIZE WITH (COMPRESS_ALL_ROW_GROUPS = ON);
EXEC dbo.usp_RowGroups N'dbo.Anatomy', @Detail = 1;      -- EXPECT: COMPRESSED (2 rows) + TOMBSTONE (old delta)
GO

-- Delete from a compressed rowgroup => only a bit in the delete bitmap
DELETE FROM dbo.Anatomy WHERE id = 3;
EXEC dbo.usp_RowGroups N'dbo.Anatomy', @Detail = 1;      -- EXPECT: COMPRESSED total_rows 2, deleted_rows 1
GO

-- UPDATE = mark old row deleted + insert new version into a delta store
UPDATE dbo.Anatomy SET val = 'z' WHERE id = 1;
EXEC dbo.usp_RowGroups N'dbo.Anatomy', @Detail = 1;      -- EXPECT: COMPRESSED (2 total, 2 deleted) + new OPEN (1 row)
GO

SELECT * FROM dbo.Anatomy

/*  TALK:
    - The compressed rowgroup is immutable. Deletes are bitmap flags,
      updates are delete + insert. Remember this for Demo 3 and Demo 6.
    - The tuple mover is a background task (about every 5 minutes). It
      compresses CLOSED rowgroups (full delta stores, 1,048,576 rows), marks
      the old delta store TOMBSTONE, and later removes tombstones.
    - An OPEN rowgroup is not compressed by it. Since SQL Server 2019 a
      background merge task MAY compress old OPEN rowgroups after an
      internal threshold - undocumented timing, so don't rely on it.
      REORGANIZE WITH (COMPRESS_ALL_ROW_GROUPS = ON) does it now.        */

DROP TABLE IF EXISTS dbo.Anatomy;
GO
