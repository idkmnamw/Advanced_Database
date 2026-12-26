-- Member 2 | Guests and Room Occupancy | SQL Server 2022
-- Run Member 2 files 01 through 04 first.
-- Member 2 step 5 of 5. Run in numeric order. Step 02 creates the view used by 03 and 05.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- Q1. Count completed stays as an occupant. Include guests with zero stays.
SELECT g.GuestID, CONCAT_WS(N' ',g.FirstName,g.LastName) AS GuestName,
       COUNT(DISTINCT r.ReservationID) AS CompletedStays
FROM dbo.Guest AS g
LEFT JOIN dbo.RoomOccupant AS o ON o.GuestID = g.GuestID
LEFT JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = o.ReservationRoomID
LEFT JOIN dbo.Reservation AS r ON r.ReservationID = rr.ReservationID
                              AND r.Status = N'Checked Out'
GROUP BY g.GuestID, g.FirstName, g.LastName
ORDER BY CompletedStays DESC, g.GuestID;
GO

-- Q2. Sample roster: Aisha (41), Jo (8), Kai (0).
EXEC dbo.usp_M2_RoomGuests @ReservationID = 1, @RoomID = 102;
GO

-- Q3. Capacity comes from step 04. Room supplies the hotel and room number. Full room assignments. Count each assignment separately across repeat visits.
SELECT rr.ReservationID, rr.ReservationRoomID, rm.HotelID, rm.RoomNumber,
       COUNT(*) AS OccupantCount, rr.MaxOccupancy
FROM dbo.ReservationRoom AS rr
JOIN dbo.Room AS rm ON rm.RoomID = rr.RoomID
JOIN dbo.RoomOccupant AS o ON o.ReservationRoomID = rr.ReservationRoomID
GROUP BY rr.ReservationID, rr.ReservationRoomID, rm.HotelID, rm.RoomNumber, rr.MaxOccupancy
HAVING COUNT(*) = rr.MaxOccupancy
ORDER BY rr.ReservationID, rr.ReservationRoomID;
GO

-- Q4. A child (2-17) and an adult (18+) anywhere in the same reservation.
SELECT ReservationID, HotelID,
       SUM(CASE WHEN AgeGroup = 'Adult' THEN 1 ELSE 0 END) AS Adults,
       SUM(CASE WHEN AgeGroup = 'Child' THEN 1 ELSE 0 END) AS Children
FROM dbo.vM2Occupants
GROUP BY ReservationID, HotelID
HAVING SUM(CASE WHEN AgeGroup = 'Adult' THEN 1 ELSE 0 END) > 0
   AND SUM(CASE WHEN AgeGroup = 'Child' THEN 1 ELSE 0 END) > 0
ORDER BY ReservationID;
GO

-- Sample grand total: 5 (2 adults, 2 children, 1 infant).
-- Q5. Night of @StayDate. Actual arrival required. Checkout day is excluded.
-- Use scheduled departure for open stays. Keep hotels and groups with zero guests.
DECLARE @StayDate date = '20270103';
WITH Staying AS (
    SELECT DISTINCT v.HotelID, v.GuestID, v.AgeGroup
    FROM dbo.vM2Occupants AS v
    JOIN dbo.Reservation AS r ON r.ReservationID = v.ReservationID
    WHERE v.RoomID IS NOT NULL AND r.Status IN (N'Checked In',N'Checked Out')
      AND r.ActualCheckInAt < DATEADD(day,1,@StayDate)
      AND COALESCE(r.ActualCheckOutAt,r.ScheduledCheckOutAt) >= DATEADD(day,1,@StayDate)
)
SELECT h.HotelID,
       CASE WHEN GROUPING(h.HotelID) = 1 THEN N'Grand total' ELSE MAX(h.HotelName) END AS HotelName,
       CASE WHEN GROUPING(h.HotelID) = 1 THEN 'All ages'
            WHEN GROUPING(c.AgeGroup) = 1 THEN 'Hotel subtotal' ELSE c.AgeGroup END AS AgeCategory,
       COUNT(s.GuestID) AS GuestCount
FROM dbo.Hotel AS h
CROSS JOIN (VALUES ('Adult'),('Child'),('Infant')) AS c(AgeGroup)
LEFT JOIN Staying AS s ON s.HotelID = h.HotelID AND s.AgeGroup = c.AgeGroup
GROUP BY ROLLUP(h.HotelID,c.AgeGroup)
ORDER BY GROUPING(h.HotelID), h.HotelID, GROUPING(c.AgeGroup), c.AgeGroup;
GO

-- Q6. Accessible rooms with named occupants. Both input nights are inclusive.
-- Include planned and past assignments, excluding cancellations and no-shows.
DECLARE @FirstNight date = '20270101', @LastNight date = '20270131';
SELECT h.HotelName, rm.RoomNumber, v.ReservationID, v.GuestName,
       r.Status, r.ScheduledCheckInAt, r.ScheduledCheckOutAt
FROM dbo.vM2Occupants AS v
JOIN dbo.Reservation AS r ON r.ReservationID = v.ReservationID
JOIN dbo.Room AS rm ON rm.RoomID = v.RoomID
JOIN dbo.Hotel AS h ON h.HotelID = v.HotelID
WHERE rm.IsAccessible = 1 AND r.Status <> N'Cancelled'
  AND NOT EXISTS (SELECT 1 FROM dbo.NoShow AS n WHERE n.ReservationID = r.ReservationID)
  AND r.ScheduledCheckInAt < DATEADD(day,1,@LastNight)
  AND r.ScheduledCheckOutAt >= DATEADD(day,1,@FirstNight)
ORDER BY h.HotelName, rm.RoomNumber, r.ScheduledCheckInAt, v.GuestID;
GO

-- Q7. Which five hotels used the largest share of occupied room capacity?
-- Each completed room-night contributes its guests and available places.
-- Clip actual stays to the report period. Vacant rooms are outside this metric.
DECLARE @StartDate date = '20260101', @EndExclusive date = '20270201';
WITH RoomStays AS (
    SELECT r.HotelID, rr.ReservationRoomID, rr.MaxOccupancy, COUNT(*) AS Guests,
           DATEDIFF(day, GREATEST(@StartDate,CAST(r.ActualCheckInAt AS date)),
                         LEAST(@EndExclusive,CAST(r.ActualCheckOutAt AS date))) AS Nights
    FROM dbo.ReservationRoom AS rr
    JOIN dbo.RoomOccupant AS o ON o.ReservationRoomID = rr.ReservationRoomID
    JOIN dbo.Reservation AS r ON r.ReservationID = rr.ReservationID
    WHERE rr.RoomID IS NOT NULL AND r.Status = N'Checked Out'
      AND r.ActualCheckInAt < @EndExclusive AND r.ActualCheckOutAt > @StartDate
    GROUP BY r.HotelID, rr.ReservationRoomID, rr.MaxOccupancy, r.ActualCheckInAt, r.ActualCheckOutAt
)
SELECT TOP (5) h.HotelID, h.HotelName, SUM(s.Nights) AS OccupiedRoomNights,
       SUM(s.Guests * s.Nights) AS GuestNights,
       CAST(100.0 * SUM(s.Guests * s.Nights) /
            NULLIF(SUM(s.MaxOccupancy * s.Nights),0) AS decimal(6,2)) AS CapacityUsedPct
FROM RoomStays AS s
JOIN dbo.Hotel AS h ON h.HotelID = s.HotelID
WHERE s.Nights > 0
GROUP BY h.HotelID, h.HotelName
ORDER BY CapacityUsedPct DESC, h.HotelID;
GO

