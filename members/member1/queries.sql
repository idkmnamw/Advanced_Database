USE GSHG_Team;
GO

-- (i) available rooms for a hotel, check-in date, check-out date and category
-- dates are turned into datetimes with the hotel's default checkin/checkout time
DECLARE @Hotel INT = 1, @InDate DATE = '2027-01-26', @OutDate DATE = '2027-01-28', @Category NVARCHAR(40) = N'Deluxe';
DECLARE @InAt DATETIME2(0), @OutAt DATETIME2(0);

SELECT @InAt  = DATEADD(SECOND, DATEDIFF(SECOND, '00:00', DefaultCheckInTime),  CAST(@InDate AS DATETIME2(0))),
       @OutAt = DATEADD(SECOND, DATEDIFF(SECOND, '00:00', DefaultCheckOutTime), CAST(@OutDate AS DATETIME2(0)))
FROM dbo.Hotel WHERE HotelID = @Hotel;

SELECT h.HotelName, ro.RoomID, ro.RoomNumber, c.CategoryName, ro.MaxOccupancy,
       IIF(ro.IsAccessible = 1, 'Yes', 'No') AS Accessible
FROM dbo.Room ro
JOIN dbo.Hotel h ON h.HotelID = ro.HotelID
JOIN dbo.RoomCategory c ON c.CategoryID = ro.CategoryID
WHERE ro.HotelID = @Hotel
  AND c.CategoryName = @Category
  AND ro.IsActive = 1
  AND NOT EXISTS (SELECT 1 FROM dbo.ReservationRoom rr
                  JOIN dbo.Reservation r ON r.ReservationID = rr.ReservationID
                  WHERE rr.RoomID = ro.RoomID
                    AND r.Status IN ('Pending','Confirmed','Checked In')
                    AND COALESCE(r.ActualCheckInAt, r.ScheduledCheckInAt) < @OutAt
                    AND r.ScheduledCheckOutAt > @InAt)
  AND NOT EXISTS (SELECT 1 FROM dbo.RoomMaintenance m
                  WHERE m.RoomID = ro.RoomID
                    AND m.StartAt < @OutAt
                    AND (m.Status = 'IN_PROGRESS' OR (m.Status = 'PLANNED' AND m.ExpectedEndAt > @InAt)))
ORDER BY ro.RoomNumber;
GO


-- same thing using the function
DECLARE @Hotel INT = 1, @InDate DATE = '2027-01-26', @OutDate DATE = '2027-01-28', @Category NVARCHAR(40) = N'Deluxe';
DECLARE @InAt DATETIME2(0), @OutAt DATETIME2(0);
SELECT @InAt  = DATEADD(SECOND, DATEDIFF(SECOND, '00:00', DefaultCheckInTime),  CAST(@InDate AS DATETIME2(0))),
       @OutAt = DATEADD(SECOND, DATEDIFF(SECOND, '00:00', DefaultCheckOutTime), CAST(@OutDate AS DATETIME2(0)))
FROM dbo.Hotel WHERE HotelID = @Hotel;

SELECT ro.RoomID, ro.RoomNumber, c.CategoryName
FROM dbo.Room ro
JOIN dbo.RoomCategory c ON c.CategoryID = ro.CategoryID
WHERE ro.HotelID = @Hotel AND c.CategoryName = @Category
  AND dbo.fnRoomFree(ro.RoomID, @InAt, @OutAt, NULL) = 1;
GO


-- (ii) confirmed reservations at a hotel
-- one row per room, so a 2-room booking shows twice
DECLARE @Hotel INT = 1;

SELECT r.ReservationID,
       CONCAT_WS(' ', g.FirstName, g.LastName) AS GuestName,
       c.CategoryName AS RoomCategory,
       CAST(r.ScheduledCheckInAt AS DATE) AS CheckInDate,
       CAST(r.ScheduledCheckOutAt AS DATE) AS CheckOutDate
FROM dbo.Reservation r
JOIN dbo.Guest g ON g.GuestID = r.BookingGuestID
JOIN dbo.ReservationRoom rr ON rr.ReservationID = r.ReservationID
JOIN dbo.RoomCategory c ON c.CategoryID = rr.RequestedCategoryID
WHERE r.HotelID = @Hotel
  AND r.Status = 'Confirmed'
ORDER BY r.ScheduledCheckInAt, r.ReservationID, c.CategoryName;
GO


-- (iii) all reservations with a status description
SELECT r.ReservationID, h.HotelName,
       CONCAT_WS(' ', g.FirstName, g.LastName) AS GuestName,
       CAST(r.ScheduledCheckInAt AS DATE) AS CheckInDate,
       CAST(r.ScheduledCheckOutAt AS DATE) AS CheckOutDate,
       r.Status,
       CASE r.Status
            WHEN 'Pending'     THEN 'Booking received, not confirmed yet'
            WHEN 'Confirmed'   THEN 'Confirmed, guest has not arrived'
            WHEN 'Checked In'  THEN 'Guest is currently staying'
            WHEN 'Checked Out' THEN 'Stay completed'
            WHEN 'Cancelled'   THEN 'Booking cancelled'
            ELSE 'Unknown status'
       END AS StatusDescription
FROM dbo.Reservation r
JOIN dbo.Hotel h ON h.HotelID = r.HotelID
JOIN dbo.Guest g ON g.GuestID = r.BookingGuestID
ORDER BY r.ReservationID;
GO


-- (iv) most booked room category at a hotel in a date range
-- counted by check-in date, cancelled not counted, RANK() so ties both show
DECLARE @Hotel INT = 2, @From DATE = '2026-01-01', @To DATE = '2026-12-31';

SELECT HotelName, CategoryName, TimesBooked
FROM (SELECT h.HotelName, c.CategoryName, COUNT(*) AS TimesBooked,
             RANK() OVER (ORDER BY COUNT(*) DESC) AS rnk
      FROM dbo.ReservationRoom rr
      JOIN dbo.Reservation r ON r.ReservationID = rr.ReservationID
      JOIN dbo.RoomCategory c ON c.CategoryID = rr.RequestedCategoryID
      JOIN dbo.Hotel h ON h.HotelID = r.HotelID
      WHERE r.HotelID = @Hotel
        AND r.ScheduledCheckInAt >= @From
        AND r.ScheduledCheckInAt < DATEADD(DAY, 1, @To)
        AND r.Status <> 'Cancelled'
      GROUP BY h.HotelName, c.CategoryName) t
WHERE rnk = 1
ORDER BY CategoryName;
GO


-- (v) confirmed reservations by hotel and category with ROLLUP
-- COUNT(DISTINCT) so a booking with 2 categories counts once in the hotel subtotal
SELECT CASE WHEN GROUPING(h.HotelName) = 1 THEN 'GRAND TOTAL' ELSE h.HotelName END AS Hotel,
       CASE WHEN GROUPING(h.HotelName) = 1 THEN ''
            WHEN GROUPING(c.CategoryName) = 1 THEN 'Subtotal'
            ELSE c.CategoryName END AS Category,
       COUNT(DISTINCT r.ReservationID) AS ConfirmedReservations
FROM dbo.Reservation r
JOIN dbo.Hotel h ON h.HotelID = r.HotelID
JOIN dbo.ReservationRoom rr ON rr.ReservationID = r.ReservationID
JOIN dbo.RoomCategory c ON c.CategoryID = rr.RequestedCategoryID
WHERE r.Status = 'Confirmed'
GROUP BY ROLLUP (h.HotelName, c.CategoryName)
ORDER BY GROUPING(h.HotelName), h.HotelName, GROUPING(c.CategoryName), c.CategoryName;
GO


-- (vi) active hotels with no confirmed reservations in a month
-- a stay counts for the month if any night falls in it conditions go in the ON part, otherwise the LEFT JOIN acts like an INNER JOIN

DECLARE @Year INT = 2027, @Month INT = 1;
DECLARE @MStart DATETIME2(0) = DATEFROMPARTS(@Year, @Month, 1);
DECLARE @MNext DATETIME2(0) = DATEADD(MONTH, 1, @MStart);

SELECT h.HotelID, h.HotelName, h.Country
FROM dbo.Hotel h
LEFT JOIN dbo.Reservation r
       ON r.HotelID = h.HotelID
      AND r.Status = 'Confirmed'
      AND r.ScheduledCheckInAt < @MNext
      AND r.ScheduledCheckOutAt > @MStart
WHERE r.ReservationID IS NULL
  AND h.IsActive = 1
ORDER BY h.HotelID;
GO


-- (vii) extra: booking demand per hotel
-- room nights, number of bookings, average days booked ahead, ranked by room nights
-- nights and lead time done in separate subqueries so multi-room bookings aren't double counted
SELECT h.HotelName,
       ISNULL(b.Bookings, 0) AS Bookings,
       ISNULL(n.RoomNights, 0) AS RoomNights,
       b.AvgDaysAhead,
       RANK() OVER (ORDER BY ISNULL(n.RoomNights, 0) DESC) AS DemandRank
FROM dbo.Hotel h
LEFT JOIN (SELECT r.HotelID,
                  SUM(DATEDIFF(DAY, CAST(r.ScheduledCheckInAt AS DATE), CAST(r.ScheduledCheckOutAt AS DATE))) AS RoomNights
           FROM dbo.Reservation r
           JOIN dbo.ReservationRoom rr ON rr.ReservationID = r.ReservationID
           WHERE r.Status <> 'Cancelled'
           GROUP BY r.HotelID) n ON n.HotelID = h.HotelID
LEFT JOIN (SELECT HotelID, COUNT(*) AS Bookings,
                  CAST(AVG(DATEDIFF(DAY, BookedAt, ScheduledCheckInAt) * 1.0) AS DECIMAL(6,1)) AS AvgDaysAhead
           FROM dbo.Reservation
           WHERE Status <> 'Cancelled'
           GROUP BY HotelID) b ON b.HotelID = h.HotelID
ORDER BY DemandRank;
GO
