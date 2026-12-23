/*
Member 4 | Q5 optimisation: vertical partitioning
Run this whole file in GSHG_Team. Only session-local temporary tables are
created. The shared Cancellation table and its data are not changed.

Before: the cancellation row also stores its optional reason.
After: a narrow core stores report fields; a detail table stores reasons.
In a persistent design the detail primary key is also a foreign key to the core.
*/
USE [GSHG_Team];
GO
SET NOCOUNT ON;

IF DB_NAME() <> N'GSHG_Team'
    THROW 51200, 'Run this experiment in GSHG_Team.', 1;

DECLARE @ReportYear int = 2026;
DECLARE @StartOfYear date = DATEFROMPARTS(@ReportYear, 1, 1);
DECLARE @StartOfNextYear date = DATEADD(YEAR, 1, @StartOfYear);

DROP TABLE IF EXISTS #M4Wide, #M4Core, #M4Reason, #M4Before, #M4After;

CREATE TABLE #M4Wide (
    CancellationID int NOT NULL PRIMARY KEY CLUSTERED,
    ReservationID int NOT NULL UNIQUE,
    CancelledAt datetime2(0) NOT NULL,
    ChargeAmount decimal(12,2) NOT NULL CHECK (ChargeAmount >= 0),
    Reason nvarchar(200) NULL
);

CREATE TABLE #M4Core (
    CancellationID int NOT NULL PRIMARY KEY CLUSTERED,
    ReservationID int NOT NULL UNIQUE,
    CancelledAt datetime2(0) NOT NULL,
    ChargeAmount decimal(12,2) NOT NULL CHECK (ChargeAmount >= 0)
);

CREATE TABLE #M4Reason (
    CancellationID int NOT NULL PRIMARY KEY CLUSTERED,
    Reason nvarchar(200) NOT NULL
);

-- Snapshot the data once so the two versions use identical rows.
INSERT #M4Wide (CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason)
SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason
FROM dbo.Cancellation;

INSERT #M4Core (CancellationID, ReservationID, CancelledAt, ChargeAmount)
SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount FROM #M4Wide;

INSERT #M4Reason (CancellationID, Reason)
SELECT CancellationID, Reason FROM #M4Wide WHERE Reason IS NOT NULL;

-- Confirm a LEFT JOIN reconstructs all original rows including NULL reasons.
IF EXISTS (
    SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason FROM #M4Wide
    EXCEPT
    SELECT c.CancellationID, c.ReservationID, c.CancelledAt, c.ChargeAmount, d.Reason
    FROM #M4Core AS c LEFT JOIN #M4Reason AS d ON d.CancellationID = c.CancellationID
)
OR EXISTS (
    SELECT c.CancellationID, c.ReservationID, c.CancelledAt, c.ChargeAmount, d.Reason
    FROM #M4Core AS c LEFT JOIN #M4Reason AS d ON d.CancellationID = c.CancellationID
    EXCEPT
    SELECT CancellationID, ReservationID, CancelledAt, ChargeAmount, Reason FROM #M4Wide
)
    THROW 51201, 'The partitioned tables do not reconstruct the original rows.', 1;

-- Same join, filter and aggregation on both versions of Q5.
-- In VS Code Messages, compare the logical reads for #M4Wide and #M4Core.
PRINT 'BEFORE: monthly cancellation report against the wide table';
SET STATISTICS IO ON;
SET STATISTICS TIME ON;

SELECT r.HotelID, MONTH(c.CancelledAt) AS MonthNumber, COUNT_BIG(*) AS CancellationCount
INTO #M4Before
FROM #M4Wide AS c
JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
WHERE c.CancelledAt >= @StartOfYear AND c.CancelledAt < @StartOfNextYear
GROUP BY ROLLUP (r.HotelID, MONTH(c.CancelledAt));

PRINT 'AFTER: same report against the narrow table';

SELECT r.HotelID, MONTH(c.CancelledAt) AS MonthNumber, COUNT_BIG(*) AS CancellationCount
INTO #M4After
FROM #M4Core AS c
JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
WHERE c.CancelledAt >= @StartOfYear AND c.CancelledAt < @StartOfNextYear
GROUP BY ROLLUP (r.HotelID, MONTH(c.CancelledAt));

SET STATISTICS TIME OFF;
SET STATISTICS IO OFF;

IF EXISTS (
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4Before
    EXCEPT
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4After
)
OR EXISTS (
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4After
    EXCEPT
    SELECT HotelID, MonthNumber, CancellationCount FROM #M4Before
)
    THROW 51202, 'Vertical partitioning changed the report results.', 1;

SELECT @ReportYear AS ReportYear,
       (SELECT COUNT(*) FROM #M4Wide) AS SourceCancellations,
       (SELECT COUNT(*) FROM #M4Reason) AS ReasonsStoredSeparately,
       (SELECT CancellationCount FROM #M4After
        WHERE HotelID IS NULL AND MonthNumber IS NULL) AS GrandTotal,
       'PASS: full records and report results match' AS Result;

SELECT CASE WHEN a.HotelID IS NULL THEN N'All hotels' ELSE h.HotelName END AS HotelName,
       a.MonthNumber,
       CASE WHEN a.HotelID IS NULL THEN N'Grand total'
            WHEN a.MonthNumber IS NULL THEN N'Hotel subtotal'
            ELSE N'Monthly detail' END AS RowType,
       a.CancellationCount
FROM #M4After AS a
LEFT JOIN dbo.Hotel AS h ON h.HotelID = a.HotelID
ORDER BY CASE WHEN a.HotelID IS NULL THEN 1 ELSE 0 END, a.HotelID,
         CASE WHEN a.MonthNumber IS NULL THEN 1 ELSE 0 END, a.MonthNumber;

DROP TABLE #M4Before, #M4After, #M4Reason, #M4Core, #M4Wide;
