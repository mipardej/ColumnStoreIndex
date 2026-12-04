# ColumnStoreDemo

Demo kit for the session **"SQL Server Columnstore Index: When It Wins, When It Quietly Loses"**.

- [setup/](setup): builds the `ColumnStoreDemo` database
- [demos/](demos): the scripts with comments


## Requirements

- SQL Server **2022** (Developer Edition) is recommended. **2019** works for everything except the ordered CCI in Demo 5.5, which falls back to the classic rebuild workaround.
- SSMS 19+ (or Azure Data Studio), with `sqlcmd` on PATH if you use the PowerShell runner.
- About 15 GB of free disk. 16 GB RAM is recommended.

## Build the database

```powershell
.\setup\RunSetup.ps1 -ServerInstance localhost
```

Or open and run `setup\01`…`05` in SSMS, in order. The full build takes ~10–20 minutes for 20 M rows.

| Object | Contents |
|---|---|
| `DimDate` | 2021-01-01 … 2025-12-31 |
| `DimProduct` | 5,000 products, 10 categories |
| `DimStore` | 200 stores, 5 regions, 10 countries |
| `DimCustomer` | 200,000 customers |
| `FactSales_Rowstore` | 20 M rows. Clustered PK on SalesID (date-correlated), NCIs on CustomerID and OrderDateKey |
| `FactSales_CCI` | Same rows. CCI built in SalesID/date order with MAXDOP 1, which gives tight segments |
| `FactSales_CCI_Unsorted` | Same rows. CCI built from a table clustered on CustomerID, so every segment covers all dates |
| `usp_*` helpers | `usp_TableSizes`, `usp_RowGroups`, `usp_ColumnSizes`, `usp_Segments`, `usp_SegmentOverlap`, `usp_ResetLoadTarget` |

The data is deterministic: values are derived from an MD5 hash of SalesID, so every rebuild gives the same numbers.

## Demo order

| Script | Topic |
|---|---|
| `Demo1_Anatomy.sql` | Rowgroups, segments, dictionaries, delta store, delete bitmap |
| `Demo2_WhereItWins.sql` | Rowstore vs CCI, row mode vs batch mode, aggregate pushdown |
| `Demo3_WhereItLoses.sql` | Point lookups, small ranges, TOP n, updates; CCI + NCI |
| `Demo4_LoadPaths.sql` | Trickle loads, the 102,400 threshold, batch size, parallel load, dictionary trims |
| `Demo5_SegmentElimination.sql` | Sorted vs unsorted, predicate shapes, late-arriving data, ordered CCI |
| `Demo6_HealthAndMaintenance.sql` | Health query, deletes, REORGANIZE vs REBUILD |
| `99_Reset.sql` | Cleans up between rehearsals and warms the cache |
| `Appendix_MetadataQueries.sql` | The raw DMV and catalog-view queries behind the `usp_*` helpers, plus `sys.internal_partitions` |

Demos 1–3 and 5.1–5.3 only read the base tables (Demo 3's update is rolled back). Demos 4, 5.4+ and 6 work on the scratch table `dbo.LoadTarget`. Run Demo 6 after Demo 5.

The `EXPECT:` comments describe the *shape* of each result. Exact reads, timings and rowgroup sizes depend on the build and the hardware, so record your own numbers during rehearsal.
