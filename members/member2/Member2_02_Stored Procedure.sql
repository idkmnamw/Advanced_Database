-- Member 2 | Guests and Room Occupancy | SQL Server 2022
-- Run after 01_build, 02_room_availability and 03_verify in SSMS.
-- Member 2 step 2 of 5. Run in numeric order. Step 02 creates the view used by 03 and 05.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- Shared reporting view. Age is fixed at scheduled arrival, even on long stays.
-- DATEADD handles a February 29 birthday as February 28 in non-leap years.
CREATE OR ALTER VIEW dbo.vM2Occupants AS
SELECT r.ReservationID, r.HotelID, rr.ReservationRoomID, rr.RoomID,
       g.GuestID, CONCAT_WS(N' ',g.FirstName,g.LastName) AS GuestName,
       a.AgeYears,
       CASE WHEN a.AgeYears < 2 THEN 'Infant'
            WHEN a.AgeYears < 18 THEN 'Child' ELSE 'Adult' END AS AgeGroup
FROM dbo.Reservation AS r
JOIN dbo.ReservationRoom AS rr ON rr.ReservationID = r.ReservationID
JOIN dbo.RoomOccupant AS o ON o.ReservationRoomID = rr.ReservationRoomID
JOIN dbo.Guest AS g ON g.GuestID = o.GuestID
CROSS APPLY (VALUES (DATEDIFF(year,g.DateOfBirth,r.ScheduledCheckInAt))) AS y(YearsApart)
CROSS APPLY (VALUES (y.YearsApart -
    CASE WHEN DATEADD(year,y.YearsApart,g.DateOfBirth) > r.ScheduledCheckInAt
         THEN 1 ELSE 0 END)) AS a(AgeYears);
GO

-- Q2 procedure: front desk roster for a specific reservation and physical room.
CREATE OR ALTER PROCEDURE dbo.usp_M2_RoomGuests
    @ReservationID int, @RoomID int
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.ReservationRoom
                   WHERE ReservationID = @ReservationID AND RoomID = @RoomID)
        THROW 52004, 'This room is not assigned to that reservation.', 1;

    SELECT v.ReservationID, rm.RoomNumber, v.GuestID, v.GuestName, v.AgeYears, v.AgeGroup
    FROM dbo.vM2Occupants AS v
    JOIN dbo.Room AS rm ON rm.RoomID = v.RoomID
    WHERE v.ReservationID = @ReservationID AND v.RoomID = @RoomID
    ORDER BY v.AgeYears DESC, v.GuestID;
END;
GO

