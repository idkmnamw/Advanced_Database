/*
Member 4 | Q5 optimisation: permanent-table vertical partitioning
SQL Server 2022. Run the whole file in VS Code with no text selected.

Source (read-only): GSHG_Team.dbo.Cancellation, Reservation and Hotel.
Destination: GSHG_M4_Optimisation, created if it does not exist.
Reruns reload only the four m4bench tables in the destination.
Use @Copies = 1 for the sample or 5000 for the synthetic benchmark.

Both versions use the same seeded data, reservation lookup, date filter,
aggregation and comparable indexes. Only the cancellation layout differs.
The four benchmark tables and their keys remain after disconnecting.
The two report outputs are temporary scratch tables used for comparison.
*/

USE [master];
GO
IF DB_ID(N'GSHG_Team') IS NULL
    THROW 51400, 'Build GSHG_Team on this SQL Server instance first.', 1;
IF DB_ID(N'GSHG_M4_Optimisation') IS NULL
    EXEC (N'CREATE DATABASE [GSHG_M4_Optimisation];');
GO

USE [GSHG_M4_Optimisation];
GO
IF DB_NAME() <> N'GSHG_M4_Optimisation'
    THROW 51401, 'Benchmark setup must run in GSHG_M4_Optimisation.', 1;

IF SCHEMA_ID(N'm4bench') IS NULL
    EXEC (N'CREATE SCHEMA m4bench AUTHORIZATION dbo;');

IF OBJECT_ID(N'm4bench.ReservationLookup', N'U') IS NULL
    CREATE TABLE m4bench.ReservationLookup (
        ReservationID int NOT NULL PRIMARY KEY CLUSTERED,
        HotelID int NOT NULL
    );

IF OBJECT_ID(N'm4bench.CancellationWide', N'U') IS NULL
    CREATE TABLE m4bench.CancellationWide (
        CancellationID int NOT NULL PRIMARY KEY CLUSTERED,
        ReservationID int NOT NULL UNIQUE,
        CancelledAt datetime2(0) NOT NULL,
        ChargeAmount decimal(12,2) NOT NULL CHECK (ChargeAmount >= 0),
        Reason nvarchar(200) NULL,
        CONSTRAINT FK_M4Wide_Reservation FOREIGN KEY (ReservationID)
            REFERENCES m4bench.ReservationLookup (ReservationID)
    );

IF OBJECT_ID(N'm4bench.CancellationCore', N'U') IS NULL
    CREATE TABLE m4bench.CancellationCore (
        CancellationID int NOT NULL PRIMARY KEY CLUSTERED,
        ReservationID int NOT NULL UNIQUE,
        CancelledAt datetime2(0) NOT NULL,
        ChargeAmount decimal(12,2) NOT NULL CHECK (ChargeAmount >= 0),
        CONSTRAINT FK_M4Core_Reservation FOREIGN KEY (ReservationID)
            REFERENCES m4bench.ReservationLookup (ReservationID)
    );

IF OBJECT_ID(N'm4bench.CancellationReason', N'U') IS NULL
    CREATE TABLE m4bench.CancellationReason (
        CancellationID int NOT NULL PRIMARY KEY CLUSTERED,
        Reason nvarchar(200) NOT NULL,
        CONSTRAINT FK_M4Reason_CancellationCore FOREIGN KEY (CancellationID)
            REFERENCES m4bench.CancellationCore (CancellationID)
    );
GO

IF DB_NAME() <> N'GSHG_M4_Optimisation'
    THROW 51401, 'Benchmark setup must run in GSHG_M4_Optimisation.', 1;
IF @@TRANCOUNT <> 0
    THROW 51402, 'Run the benchmark with no open transaction.', 1;

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @ReportYear int = 2026;
DECLARE @Copies int = 5000;
IF @ReportYear NOT BETWEEN 1 AND 9998 OR @Copies NOT BETWEEN 1 AND 10000
    THROW 51403, 'Choose a report year from 1 to 9998 and 1 to 10000 copies.', 1;

DECLARE @StartOfYear date = DATEFROMPARTS(@ReportYear, 1, 1);
DECLARE @StartOfNextYear date = DATEADD(YEAR, 1, @StartOfYear);

DROP TABLE IF EXISTS #M4PSeed, #M4PBefore, #M4PAfter;

-- Copy the source once; both layouts start from exactly the same rows.
;WITH Digits AS (
    SELECT n FROM (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS d(n)
), Copies AS (
    SELECT 1 + a.n + 10*b.n + 100*c.n + 1000*d.n AS CopyNumber
    FROM Digits AS a CROSS JOIN Digits AS b
    CROSS JOIN Digits AS c CROSS JOIN Digits AS d
)
SELECT CONVERT(int, ROW_NUMBER() OVER (ORDER BY c.CancellationID, n.CopyNumber)) AS TestID,
       r.HotelID, c.CancelledAt, c.ChargeAmount, c.Reason
INTO #M4PSeed
FROM [GSHG_Team].dbo.Cancellation AS c
JOIN [GSHG_Team].dbo.Reservation AS r ON r.ReservationID = c.ReservationID
CROSS JOIN Copies AS n
WHERE n.CopyNumber <= @Copies;

DECLARE @BenchmarkRows bigint = (SELECT COUNT_BIG(*) FROM #M4PSeed);
IF @BenchmarkRows = 0
    THROW 51404, 'The source has no cancellation rows to benchmark.', 1;
IF NOT EXISTS (
    SELECT 1 FROM #M4PSeed
    WHERE CancelledAt >= @StartOfYear AND CancelledAt < @StartOfNextYear
)
    THROW 51405, 'No source cancellations match the chosen report year.', 1;

-- Verify that the split is backed by an enabled, trusted foreign key.
IF NOT EXISTS (
    SELECT 1 FROM sys.foreign_keys
    WHERE name = N'FK_M4Reason_CancellationCore'
      AND parent_object_id = OBJECT_ID(N'm4bench.CancellationReason', N'U')
      AND referenced_object_id = OBJECT_ID(N'm4bench.CancellationCore', N'U')
      AND is_disabled = 0 AND is_not_trusted = 0
)
    THROW 51406, 'The reason-to-core foreign key is missing, disabled or untrusted.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    -- Reload in foreign-key order. No source tables are changed.
    DELETE FROM m4bench.CancellationReason;
    DELETE FROM m4bench.CancellationCore;
    DELETE FROM m4bench.CancellationWide;
    DELETE FROM m4bench.ReservationLookup;

    INSERT m4bench.ReservationLookup (ReservationID, HotelID)
    SELECT TestID, HotelID FROM #M4PSeed;

    INSERT m4bench.CancellationWide (CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason)
    SELECT TestID, TestID, CancelledAt, ChargeAmount, Reason FROM #M4PSeed;

    INSERT m4bench.CancellationCore (CancellationID, ReservationID, CancelledAt, ChargeAmount)
    SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount FROM m4bench.CancellationWide;

    INSERT m4bench.CancellationReason (CancellationID, Reason)
    SELECT CancellationID, Reason FROM m4bench.CancellationWide WHERE Reason IS NOT NULL;

    -- Reconstruct all original rows, including cancellations without a reason.
    IF EXISTS (
        SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason
        FROM m4bench.CancellationWide
        EXCEPT
        SELECT c.CancellationID, c.ReservationID, c.CancelledAt, c.ChargeAmount, d.Reason
        FROM m4bench.CancellationCore AS c
        LEFT JOIN m4bench.CancellationReason AS d ON d.CancellationID = c.CancellationID
    )
    OR EXISTS (
        SELECT c.CancellationID, c.ReservationID, c.CancelledAt, c.ChargeAmount, d.Reason
        FROM m4bench.CancellationCore AS c
        LEFT JOIN m4bench.CancellationReason AS d ON d.CancellationID = c.CancellationID
        EXCEPT
        SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason
        FROM m4bench.CancellationWide
    )
        THROW 51407, 'The partitioned tables do not reconstruct the original rows.', 1;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

-- Rebuild benchmark indexes after reloading to reduce differences in page packing.
ALTER INDEX ALL ON m4bench.ReservationLookup REBUILD;
ALTER INDEX ALL ON m4bench.CancellationWide REBUILD;
ALTER INDEX ALL ON m4bench.CancellationCore REBUILD;
ALTER INDEX ALL ON m4bench.CancellationReason REBUILD;

-- Refresh comparable table statistics before collecting either measurement.
UPDATE STATISTICS m4bench.CancellationWide WITH FULLSCAN;
UPDATE STATISTICS m4bench.CancellationCore WITH FULLSCAN;
UPDATE STATISTICS m4bench.ReservationLookup WITH FULLSCAN;

-- Only the two Q5 queries are measured. Read logical reads in Messages.
BEGIN TRY
    PRINT 'BEFORE: Q5 using the permanent wide cancellation table';
    SET STATISTICS IO ON;
    SET STATISTICS TIME ON;

    SELECT r.HotelID, MONTH(c.CancelledAt) AS MonthNumber, COUNT_BIG(*) AS CancellationCount
    INTO #M4PBefore
    FROM m4bench.CancellationWide AS c
    JOIN m4bench.ReservationLookup AS r ON r.ReservationID = c.ReservationID
    WHERE c.CancelledAt >= @StartOfYear AND c.CancelledAt < @StartOfNextYear
    GROUP BY ROLLUP (r.HotelID, MONTH(c.CancelledAt));

    PRINT 'AFTER: Q5 using the permanent narrow cancellation table';
    SELECT r.HotelID, MONTH(c.CancelledAt) AS MonthNumber, COUNT_BIG(*) AS CancellationCount
    INTO #M4PAfter
    FROM m4bench.CancellationCore AS c
    JOIN m4bench.ReservationLookup AS r ON r.ReservationID = c.ReservationID
    WHERE c.CancelledAt >= @StartOfYear AND c.CancelledAt < @StartOfNextYear
    GROUP BY ROLLUP (r.HotelID, MONTH(c.CancelledAt));

    SET STATISTICS TIME OFF;
    SET STATISTICS IO OFF;
END TRY
BEGIN CATCH
    SET STATISTICS TIME OFF;
    SET STATISTICS IO OFF;
    THROW;
END CATCH;

IF EXISTS (
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4PBefore
    EXCEPT
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4PAfter
)
OR EXISTS (
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4PAfter
    EXCEPT
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4PBefore
)
    THROW 51408, 'The permanent-table optimisation changed the Q5 results.', 1;

SELECT DB_NAME() AS BenchmarkDatabase,
       @ReportYear AS ReportYear,
       @Copies AS CopiesPerSourceRow,
       @BenchmarkRows / @Copies AS SourceCancellations,
       @BenchmarkRows AS BenchmarkRows,
       (SELECT COUNT_BIG(*) FROM m4bench.CancellationReason) AS ReasonsStoredSeparately,
       (SELECT CancellationCount FROM #M4PAfter
        WHERE HotelID IS NULL AND MonthNumber IS NULL) AS Q5GrandTotal,
       'PASS: foreign key enabled and trusted; full records and Q5 results match' AS VerificationResult;

SELECT CASE WHEN a.HotelID IS NULL THEN N'All hotels' ELSE h.HotelName END AS HotelName,
       a.MonthNumber,
       CASE WHEN a.HotelID IS NULL THEN N'Grand total'
            WHEN a.MonthNumber IS NULL THEN N'Hotel subtotal'
            ELSE N'Monthly detail' END AS RowType,
       a.CancellationCount
FROM #M4PAfter AS a
LEFT JOIN [GSHG_Team].dbo.Hotel AS h ON h.HotelID = a.HotelID
ORDER BY CASE WHEN a.HotelID IS NULL THEN 1 ELSE 0 END, a.HotelID,
         CASE WHEN a.MonthNumber IS NULL THEN 1 ELSE 0 END, a.MonthNumber;

DROP TABLE #M4PAfter, #M4PBefore, #M4PSeed;
