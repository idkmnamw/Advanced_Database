/*
GSHG Team | Member 4: changes, cancellations and no-shows
SQL Server 2022 | Database: GSHG_Team
Runs seven read-only reports. Build the team database first.
Run the whole file, or select one complete block between GO lines.
The default periods match the supplied sample data. Times are hotel-local.
Q2 reports date-change history. The amendment procedure in features.sql writes
date and category changes; reporting Q2 does not edit bookings.
*/

-- Q1 | Late cancellations and the fee assessed at the time
-- Exactly 48 hours is not late. Use the saved fee, not today's room rate.
USE [GSHG_Team];
GO
SELECT r.ReservationID,
       h.HotelName,
       CONCAT(g.FirstName, N' ', g.LastName) AS BookingGuest,
       r.ScheduledCheckInAt,
       c.CancelledAt,
       CAST(DATEDIFF_BIG(SECOND, c.CancelledAt, r.ScheduledCheckInAt)
            / 3600.0 AS decimal(9,5)) AS HoursBeforeCheckIn,
       c.ChargeAmount AS CancellationChargeMYR
FROM dbo.Cancellation AS c
JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
JOIN dbo.Guest AS g ON g.GuestID = r.BookingGuestID
WHERE c.CancelledAt > DATEADD(HOUR, -48, r.ScheduledCheckInAt)
  AND c.CancelledAt < r.ScheduledCheckInAt
ORDER BY c.CancelledAt DESC, r.ReservationID;
GO

-- Q2 | Original and revised stay dates for changes made in a month
-- Use ChangedAt (when the amendment happened), not the stay month.
DECLARE @ChangeMonth date = '20270101'; -- First day of the chosen month.

SELECT dc.ReservationID,
       h.HotelName,
       dc.ChangedAt,
       dc.OldCheckInAt,
       dc.OldCheckOutAt,
       dc.NewCheckInAt,
       dc.NewCheckOutAt,
       dc.OldNetRoomTotal AS OldRoomTotalMYR,
       dc.NewNetRoomTotal AS NewRoomTotalMYR,
       dc.NewNetRoomTotal - dc.OldNetRoomTotal AS RoomPriceDifferenceMYR
FROM dbo.ReservationDateChange AS dc
JOIN dbo.Reservation AS r ON r.ReservationID = dc.ReservationID
JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
WHERE dc.ChangedAt >= @ChangeMonth
  AND dc.ChangedAt < DATEADD(MONTH, 1, @ChangeMonth)
ORDER BY dc.ChangedAt, dc.DateChangeID;
GO

-- Q3 | Guests who cancelled more than one reservation
-- Count by booking guest ID so guests with the same name stay separate.
SELECT g.GuestID,
       CONCAT(g.FirstName, N' ', g.LastName) AS BookingGuest,
       COUNT(*) AS CancelledReservations
FROM dbo.Cancellation AS c
JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
JOIN dbo.Guest AS g ON g.GuestID = r.BookingGuestID
GROUP BY g.GuestID, g.FirstName, g.LastName
HAVING COUNT(*) > 1
ORDER BY CancelledReservations DESC, g.GuestID;
GO

-- Q4 | No-show counts by hotel for a date range
-- Start is included; the day after the last reporting day is excluded.
DECLARE @NoShowStart date = '20270101';
DECLARE @NoShowEndExclusive date = '20270301';

;WITH NoShowsByHotel AS (
    SELECT r.HotelID, COUNT(*) AS NoShowCount
    FROM dbo.NoShow AS n
    JOIN dbo.Reservation AS r ON r.ReservationID = n.ReservationID
    WHERE n.RecordedAt >= @NoShowStart
      AND n.RecordedAt < @NoShowEndExclusive
    GROUP BY r.HotelID
)
SELECT h.HotelID,
       h.HotelName,
       COALESCE(n.NoShowCount, 0) AS NoShowCount
FROM dbo.Hotel AS h
LEFT JOIN NoShowsByHotel AS n ON n.HotelID = h.HotelID
ORDER BY NoShowCount DESC, h.HotelID;
GO

-- Q5 | Monthly cancellations, hotel subtotals and grand total
-- Count by cancellation date. Detail rows show months with cancellations.
DECLARE @CancellationYear int = 2026;

;WITH CancellationMonths AS (
    SELECT r.HotelID, MONTH(c.CancelledAt) AS MonthNumber
    FROM dbo.Cancellation AS c
    JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
    WHERE c.CancelledAt >= DATEFROMPARTS(@CancellationYear, 1, 1)
      AND c.CancelledAt < DATEFROMPARTS(@CancellationYear + 1, 1, 1)
), Totals AS (
    SELECT HotelID,
           MonthNumber,
           GROUPING(HotelID) AS IsGrandTotal,
           GROUPING(MonthNumber) AS IsMonthTotal,
           COUNT(*) AS CancellationCount
    FROM CancellationMonths
    GROUP BY ROLLUP (HotelID, MonthNumber)
)
SELECT CASE WHEN t.IsGrandTotal = 1 THEN N'All hotels'
            ELSE h.HotelName END AS HotelName,
       @CancellationYear AS CancellationYear,
       t.MonthNumber AS CancellationMonth,
       CASE WHEN t.IsGrandTotal = 1 THEN N'Grand total'
            WHEN t.IsMonthTotal = 1 THEN N'Hotel subtotal'
            ELSE N'Monthly detail' END AS RowType,
       t.CancellationCount
FROM Totals AS t
LEFT JOIN dbo.Hotel AS h ON h.HotelID = t.HotelID
ORDER BY t.IsGrandTotal, t.HotelID, t.IsMonthTotal, t.MonthNumber;
GO

-- Q6 | Hotel with the highest guest cancellation rate
-- Cohort: reservations scheduled to arrive in the selected year,
-- excluding those still Pending. No-shows stay in the denominator.
-- Rate = 100 * reservations with a Cancellation row / eligible reservations.
DECLARE @ArrivalYear int = 2027;

;WITH HotelCounts AS (
    SELECT r.HotelID,
           COUNT(*) AS EligibleReservations,
           COUNT(c.CancellationID) AS CancelledReservations
    FROM dbo.Reservation AS r
    LEFT JOIN dbo.Cancellation AS c ON c.ReservationID = r.ReservationID
    WHERE r.Status <> 'Pending'
      AND r.ScheduledCheckInAt >= DATEFROMPARTS(@ArrivalYear, 1, 1)
      AND r.ScheduledCheckInAt < DATEFROMPARTS(@ArrivalYear + 1, 1, 1)
    GROUP BY r.HotelID
), Rates AS (
    SELECT HotelID, EligibleReservations, CancelledReservations,
           CAST(CancelledReservations AS decimal(19,8))
               / EligibleReservations AS CancellationRate
    FROM HotelCounts
), TopHotels AS (
    SELECT TOP (1) WITH TIES HotelID, EligibleReservations,
           CancelledReservations, CancellationRate
    FROM Rates
    ORDER BY CancellationRate DESC
)
SELECT h.HotelID, h.HotelName, @ArrivalYear AS ArrivalYear,
       t.EligibleReservations, t.CancelledReservations,
       CAST(100 * t.CancellationRate AS decimal(6,2)) AS CancellationRatePercent
FROM TopHotels AS t
JOIN dbo.Hotel AS h ON h.HotelID = t.HotelID
ORDER BY h.HotelID;
GO

-- Q7 | Additional report: assessed penalty amounts by hotel and event type
-- These are amounts assessed, not payments received. Include zero-fee events.
DECLARE @PenaltyYear int = 2027;

;WITH PenaltyEvents AS (
    SELECT r.HotelID, 'CANCELLATION' AS EventType, c.ChargeAmount
    FROM dbo.Cancellation AS c
    JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
    WHERE c.CancelledAt >= DATEFROMPARTS(@PenaltyYear, 1, 1)
      AND c.CancelledAt < DATEFROMPARTS(@PenaltyYear + 1, 1, 1)
    UNION ALL
    SELECT r.HotelID, 'NO_SHOW', n.ChargeAmount
    FROM dbo.NoShow AS n
    JOIN dbo.Reservation AS r ON r.ReservationID = n.ReservationID
    WHERE n.RecordedAt >= DATEFROMPARTS(@PenaltyYear, 1, 1)
      AND n.RecordedAt < DATEFROMPARTS(@PenaltyYear + 1, 1, 1)
)
SELECT h.HotelID, h.HotelName,
       SUM(CASE WHEN e.EventType = 'CANCELLATION' THEN 1 ELSE 0 END) AS CancellationCount,
       SUM(CASE WHEN e.EventType = 'CANCELLATION' THEN e.ChargeAmount ELSE 0 END) AS CancellationChargesMYR,
       SUM(CASE WHEN e.EventType = 'NO_SHOW' THEN 1 ELSE 0 END) AS NoShowCount,
       SUM(CASE WHEN e.EventType = 'NO_SHOW' THEN e.ChargeAmount ELSE 0 END) AS NoShowChargesMYR,
       COALESCE(SUM(e.ChargeAmount), 0) AS TotalAssessedMYR
FROM dbo.Hotel AS h
LEFT JOIN PenaltyEvents AS e ON e.HotelID = h.HotelID
GROUP BY h.HotelID, h.HotelName
ORDER BY TotalAssessedMYR DESC, h.HotelID;
GO
