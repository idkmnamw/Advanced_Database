-- Member 2 | Duplicating non-key attributes + Option 2 | SQL Server 2022
-- Run after the shared build. Replaces the old optimisation and Option 2 files.
-- Room.MaxOccupancy is authoritative. The copy follows current capacity, even for past bookings.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET XACT_ABORT ON;
GO
-- NULL means no physical room assigned. Use dynamic SQL so setup is atomic.
BEGIN TRY
    BEGIN TRANSACTION;
    IF COL_LENGTH('dbo.ReservationRoom','MaxOccupancy') IS NULL
        ALTER TABLE dbo.ReservationRoom ADD MaxOccupancy smallint NULL;

    -- Handle new bookings, reassignments, unassignments and direct edits to the copy.
    EXEC(N'CREATE OR ALTER TRIGGER dbo.tr_M2_AssignmentCapacity
    ON dbo.ReservationRoom AFTER INSERT, UPDATE AS
    BEGIN
        SET NOCOUNT ON;
        IF NOT (UPDATE(RoomID) OR UPDATE(MaxOccupancy)) RETURN;
        IF TRIGGER_NESTLEVEL(@@PROCID) > 1 RETURN;
        UPDATE rr SET MaxOccupancy = rm.MaxOccupancy
        FROM dbo.ReservationRoom AS rr
        JOIN inserted AS i ON i.ReservationRoomID = rr.ReservationRoomID
        LEFT JOIN dbo.Room AS rm WITH (HOLDLOCK) ON rm.RoomID = rr.RoomID
        WHERE rr.MaxOccupancy IS DISTINCT FROM rm.MaxOccupancy;
    END;');

    -- Propagate capacity changes to every assignment for each changed room.
    EXEC(N'CREATE OR ALTER TRIGGER dbo.tr_M2_RoomCapacity
    ON dbo.Room AFTER UPDATE AS
    BEGIN
        SET NOCOUNT ON;
        IF NOT UPDATE(MaxOccupancy) RETURN;
        UPDATE rr SET MaxOccupancy = i.MaxOccupancy
        FROM dbo.ReservationRoom AS rr
        JOIN inserted AS i ON i.RoomID = rr.RoomID
        WHERE rr.MaxOccupancy IS DISTINCT FROM i.MaxOccupancy;
    END;');

    -- Populate existing rows and repair any stale values on rerun.
    EXEC(N'UPDATE rr SET MaxOccupancy = rm.MaxOccupancy
           FROM dbo.ReservationRoom AS rr
           LEFT JOIN dbo.Room AS rm ON rm.RoomID = rr.RoomID
           WHERE rr.MaxOccupancy IS DISTINCT FROM rm.MaxOccupancy;');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- Option 2. The first lookup still needs Room to translate the displayed room number.
-- The final roster now reads capacity directly from the assignment.
CREATE OR ALTER PROCEDURE dbo.usp_M2_Option2
    @ReservationID int = NULL,
    @RoomNumber nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- No booking selected: list bookings with assigned rooms.
    IF @ReservationID IS NULL
    BEGIN
        SELECT r.ReservationID, h.HotelName, r.Status,
               CONVERT(date,r.ScheduledCheckInAt) AS ArrivalDate
        FROM dbo.Reservation AS r
        JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
        WHERE EXISTS (SELECT 1 FROM dbo.ReservationRoom AS rr
                      WHERE rr.ReservationID = r.ReservationID AND rr.RoomID IS NOT NULL)
        ORDER BY r.ReservationID;
        RETURN;
    END;

    IF NOT EXISTS (SELECT 1 FROM dbo.Reservation WHERE ReservationID = @ReservationID)
        THROW 52101, 'Booking not found. Select an existing reservation ID.', 1;

    -- Booking selected: offer only its assigned physical rooms.
    IF @RoomNumber IS NULL
    BEGIN
        SELECT rr.ReservationID, rm.RoomNumber, rr.MaxOccupancy
        FROM dbo.ReservationRoom AS rr
        JOIN dbo.Room AS rm ON rm.RoomID = rr.RoomID
        WHERE rr.ReservationID = @ReservationID
        ORDER BY rm.RoomNumber;
        RETURN;
    END;

    -- Resolve the displayed room number within the booking's hotel.
    DECLARE @AssignmentID int;
    SELECT @AssignmentID = rr.ReservationRoomID
    FROM dbo.ReservationRoom AS rr
    JOIN dbo.Reservation AS r ON r.ReservationID = rr.ReservationID
    JOIN dbo.Room AS rm ON rm.RoomID = rr.RoomID AND rm.HotelID = r.HotelID
    WHERE rr.ReservationID = @ReservationID AND rm.RoomNumber = @RoomNumber;

    IF @AssignmentID IS NULL
        THROW 52102, 'Room is not assigned to this booking. Check the room number.', 1;

    -- One row per occupant. COUNT ignores the empty row for an unoccupied room.
    SELECT r.ReservationID, h.HotelName, @RoomNumber AS RoomNumber, r.Status AS BookingStatus,
           COUNT(o.GuestID) OVER () AS AssignedGuests,
           rr.MaxOccupancy AS MaximumCapacity,
           o.GuestID,
           CASE WHEN o.GuestID IS NULL THEN N'No guests assigned'
                ELSE CONCAT_WS(N' ',g.FirstName,g.LastName) END AS GuestName
    FROM dbo.ReservationRoom AS rr
    JOIN dbo.Reservation AS r ON r.ReservationID = rr.ReservationID
    JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
    LEFT JOIN dbo.RoomOccupant AS o ON o.ReservationRoomID = rr.ReservationRoomID
    LEFT JOIN dbo.Guest AS g ON g.GuestID = o.GuestID
    WHERE rr.ReservationRoomID = @AssignmentID
    ORDER BY o.GuestID;
END;
GO
