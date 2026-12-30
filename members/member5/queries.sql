-- Member 5 queries. Run the objects and indexed view scripts first.
USE GSHG_Team;
GO
-- i. Bill breakdown for one reservation
DECLARE @ReservationID INT = 1;
SELECT * FROM dbo.fnBillBalance(@ReservationID);
GO
-- ii. Checked-out reservations with an outstanding balance
SELECT r.ReservationID, CONCAT(g.FirstName, N' ', g.LastName) AS GuestName,
       h.HotelName, r.ActualCheckOutAt, f.BillTotal, f.Payments, f.Refunds, f.Outstanding
FROM dbo.Reservation AS r
JOIN dbo.Guest AS g ON g.GuestID = r.BookingGuestID
JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
CROSS APPLY dbo.fnBillBalance(r.ReservationID) AS f
WHERE r.Status = 'Checked Out' AND f.Outstanding > 0
ORDER BY f.Outstanding DESC;
GO
-- iii. Rooms under maintenance as at a chosen time
DECLARE @AsAt DATETIME2(0) = '2027-01-16T12:00:00';  -- use SYSDATETIME() for now
SELECT h.HotelName, rm.RoomNumber, m.StartAt AS MaintenanceStart,
       m.ExpectedEndAt AS ExpectedCompletion, m.Status, m.Reason
FROM dbo.RoomMaintenance AS m
JOIN dbo.Room AS rm ON rm.RoomID = m.RoomID
JOIN dbo.Hotel AS h ON h.HotelID = rm.HotelID
WHERE m.StartAt <= @AsAt
  AND (m.Status = 'IN_PROGRESS' OR (m.Status = 'PLANNED' AND m.ExpectedEndAt > @AsAt))
ORDER BY h.HotelName, rm.RoomNumber;
GO
-- iv. Active rooms with no completed stay in [@From, @To)
DECLARE @From DATETIME2(0) = '2026-01-01', @To DATETIME2(0) = '2026-04-01';
SELECT h.HotelName, rm.RoomNumber
FROM dbo.Room AS rm
JOIN dbo.Hotel AS h ON h.HotelID = rm.HotelID
WHERE rm.IsActive = 1
  AND NOT EXISTS (
      SELECT 1
      FROM dbo.ReservationRoom AS rr
      JOIN dbo.Reservation AS r ON r.ReservationID = rr.ReservationID
      WHERE rr.RoomID = rm.RoomID AND r.Status = 'Checked Out'
        AND r.ActualCheckInAt < @To AND r.ActualCheckOutAt > @From)
ORDER BY h.HotelName, rm.RoomNumber;
GO
-- v. Payments by hotel and method for one month, with ROLLUP
DECLARE @Month DATE = '2026-03-01';
SELECT CASE WHEN GROUPING(h.HotelName) = 1 THEN N'GRAND TOTAL' ELSE h.HotelName END AS Hotel,
       CASE WHEN GROUPING(h.HotelName) = 1 THEN ''
            WHEN GROUPING(v.PaymentMethod) = 1 THEN 'SUBTOTAL'
            ELSE v.PaymentMethod END AS PaymentMethod,
       SUM(CASE WHEN v.TransactionType = 'PAYMENT' THEN v.TotalAmount ELSE 0 END) AS PaymentsReceived,
       SUM(CASE WHEN v.TransactionType = 'REFUND' THEN v.TotalAmount ELSE 0 END) AS Refunds,
       SUM(CASE WHEN v.TransactionType = 'PAYMENT' THEN v.TotalAmount
                ELSE -v.TotalAmount END) AS NetCollected
FROM dbo.vw_M5_PaymentMonthly AS v WITH (NOEXPAND)
JOIN dbo.Hotel AS h ON h.HotelID = v.HotelID
WHERE v.PaymentMonth = @Month
GROUP BY ROLLUP (h.HotelName, v.PaymentMethod)
ORDER BY GROUPING(h.HotelName), h.HotelName, GROUPING(v.PaymentMethod), v.PaymentMethod;
GO
-- vi. Highest revenue from completed stays in a quarter.
--     Revenue = bill lines net of discounts, excluding penalties,
--     for stays that actually checked out in the quarter.
DECLARE @Year INT = 2026, @Quarter INT = 1;
DECLARE @Start DATE = DATEFROMPARTS(@Year, (@Quarter - 1) * 3 + 1, 1);
SELECT TOP (1) WITH TIES h.HotelName, SUM(l.Quantity * l.UnitAmount) AS Revenue
FROM dbo.Reservation AS r
JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
JOIN dbo.Bill AS b ON b.ReservationID = r.ReservationID
JOIN dbo.BillLine AS l ON l.BillID = b.BillID
WHERE r.Status = 'Checked Out' AND l.LineType <> 'PENALTY'
  AND r.ActualCheckOutAt >= @Start AND r.ActualCheckOutAt < DATEADD(QUARTER, 1, @Start)
GROUP BY h.HotelID, h.HotelName
ORDER BY Revenue DESC;
GO
-- vii. Collection position by hotel: billed, collected and still owed
SELECT h.HotelName,
       SUM(f.BillTotal) AS Billed,
       SUM(f.Payments - f.Refunds) AS Collected,
       SUM(f.Outstanding) AS NetOutstanding,
       CAST(100.0 * SUM(f.Payments - f.Refunds) / NULLIF(SUM(f.BillTotal), 0)
            AS DECIMAL(7,2)) AS CollectionRatePercent
FROM dbo.Reservation AS r
JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
CROSS APPLY dbo.fnBillBalance(r.ReservationID) AS f
WHERE f.BillID IS NOT NULL
GROUP BY h.HotelID, h.HotelName
ORDER BY NetOutstanding DESC;
GO