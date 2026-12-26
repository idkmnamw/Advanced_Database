-- Member 2 | Guests and Room Occupancy | SQL Server 2022
-- Run after 01_build, 02_room_availability and 03_verify in SSMS.
-- Member 2 step 3 of 5. Run in numeric order. Step 02 creates the view used by 03 and 05.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- Validate all rooms touched by an occupant edit, including the old room on a move.
-- Insert the adult first or insert the entire party in one statement.
-- Empty assignments are allowed while organising a booking.
CREATE OR ALTER TRIGGER dbo.tr_M2_ValidateOccupants
ON dbo.RoomOccupant
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Affected TABLE (ReservationRoomID int PRIMARY KEY);
    INSERT @Affected
    SELECT ReservationRoomID FROM inserted
    UNION
    SELECT ReservationRoomID FROM deleted;

    IF EXISTS (
        SELECT 1 FROM @Affected AS a
        JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = a.ReservationRoomID
        JOIN dbo.Room AS rm ON rm.RoomID = rr.RoomID
        JOIN dbo.RoomOccupant AS o WITH (UPDLOCK,HOLDLOCK)
          ON o.ReservationRoomID = rr.ReservationRoomID
        GROUP BY rr.ReservationRoomID, rm.MaxOccupancy
        HAVING COUNT(*) > rm.MaxOccupancy
    )
        THROW 52001, 'Room capacity exceeded.', 1;

    IF EXISTS (
        SELECT 1 FROM @Affected AS a
        JOIN dbo.vM2Occupants AS v ON v.ReservationRoomID = a.ReservationRoomID
        GROUP BY v.ReservationRoomID
        HAVING MAX(v.AgeYears) < 18 OR MIN(v.AgeYears) < 0
    )
        THROW 52002, 'Check birth dates. Each occupied room needs an adult aged 18 or above.', 1;

    IF EXISTS (
        SELECT 1 FROM inserted AS i
        JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = i.ReservationRoomID
        JOIN dbo.RoomOccupant AS o WITH (UPDLOCK,HOLDLOCK) ON o.GuestID = i.GuestID
        JOIN dbo.ReservationRoom AS otherRoom ON otherRoom.ReservationRoomID = o.ReservationRoomID
        WHERE otherRoom.ReservationID = rr.ReservationID
          AND o.ReservationRoomID <> i.ReservationRoomID
    )
        THROW 52003, 'Guest already occupies another room on this reservation.', 1;
END;
GO

-- Recheck existing occupants when a different physical room is assigned.
CREATE OR ALTER TRIGGER dbo.tr_M2_CheckRoomMove
ON dbo.ReservationRoom AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(RoomID) RETURN;
    IF EXISTS (
        SELECT 1
        FROM inserted AS i
        JOIN dbo.Room AS rm WITH (HOLDLOCK) ON rm.RoomID = i.RoomID
        JOIN dbo.RoomOccupant AS o WITH (UPDLOCK,HOLDLOCK)
          ON o.ReservationRoomID = i.ReservationRoomID
        GROUP BY i.ReservationRoomID, rm.MaxOccupancy
        HAVING COUNT(*) > rm.MaxOccupancy
    )
        THROW 52005, 'The selected room cannot accommodate all assigned guests.', 1;
END;
GO

-- Capacity is a current value shared by all assignments, including completed stays.
CREATE OR ALTER TRIGGER dbo.tr_M2_CheckCapacityReduction
ON dbo.Room AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(MaxOccupancy) RETURN;
    IF EXISTS (
        SELECT 1 FROM inserted AS i
        JOIN deleted AS d ON d.RoomID = i.RoomID
        JOIN dbo.ReservationRoom AS rr WITH (UPDLOCK,HOLDLOCK) ON rr.RoomID = i.RoomID
        JOIN dbo.RoomOccupant AS o WITH (UPDLOCK,HOLDLOCK)
          ON o.ReservationRoomID = rr.ReservationRoomID
        WHERE i.MaxOccupancy < d.MaxOccupancy
        GROUP BY rr.ReservationRoomID, i.MaxOccupancy
        HAVING COUNT(*) > i.MaxOccupancy
    )
        THROW 52006, 'An existing room assignment exceeds the proposed capacity.', 1;
END;
GO
