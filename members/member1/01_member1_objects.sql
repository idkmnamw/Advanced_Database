-- Member 1 (Sivasankari, TP067541) - reservations & room availability
-- run after database/01_build.sql and database/02_room_availability.sql
-- my test rows use ID 9001+ and get deleted at the end 

USE GSHG_Team;
GO

/*
constraint:
checkout time must be before checkin time (so a room can be turned over on the same day) 
no-show deadline must be after checkin time
*/
ALTER TABLE dbo.Hotel
ADD CONSTRAINT CK_Hotel_Times
CHECK (DefaultCheckOutTime < DefaultCheckInTime AND DefaultNoShowDeadlineTime > DefaultCheckInTime);
GO

-- should fail: checkout 16:00 after checkin 15:00
UPDATE dbo.Hotel SET DefaultCheckOutTime = '16:00' WHERE HotelID = 1;
GO
-- should fail: deadline 14:00 before checkin 15:00
UPDATE dbo.Hotel SET DefaultNoShowDeadlineTime = '14:00' WHERE HotelID = 1;
GO
-- hotels unchanged
SELECT HotelID, HotelName, DefaultCheckInTime, DefaultCheckOutTime, DefaultNoShowDeadlineTime FROM dbo.Hotel;
GO


-- function dbo.fnRoomFree (code in database/02_room_availability.sql)
-- 1 = free, 0 = not free
SELECT dbo.fnRoomFree(101, '2027-01-26 15:00', '2027-01-28 11:00', NULL) AS booked;        -- 0 
SELECT dbo.fnRoomFree(101, '2027-01-26 15:00', '2027-01-28 11:00', 81)   AS skip_itself;   -- 1
SELECT dbo.fnRoomFree(101, '2027-01-24 11:00', '2027-01-26 15:00', NULL) AS back_to_back;  -- 1
SELECT dbo.fnRoomFree(103, '2027-01-20 15:00', '2027-01-21 11:00', NULL) AS in_progress;   -- 0
SELECT dbo.fnRoomFree(204, '2027-01-25 15:00', '2027-01-26 11:00', NULL) AS planned;       -- 0
SELECT dbo.fnRoomFree(101, '2027-01-22 15:00', '2027-01-22 15:00', NULL) AS bad_period;    -- 0
SELECT dbo.fnRoomFree(104, '2027-01-26 15:00', '2027-01-28 11:00', NULL) AS free_room;     -- 1
GO


/*
trigger:
when a room is put on a ReservationRoom row, check:
same hotel, same category as requested, accessible if needed, and not booked/under maintenance
*/
CREATE OR ALTER TRIGGER dbo.trgRoomClash
ON dbo.ReservationRoom
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT UPDATE(RoomID) RETURN;

    IF EXISTS (SELECT 1 FROM inserted i
               JOIN dbo.Reservation r ON r.ReservationID = i.ReservationID
               JOIN dbo.Room ro ON ro.RoomID = i.RoomID
               WHERE ro.HotelID <> r.HotelID)
    BEGIN
        RAISERROR('Room is not in the same hotel as the reservation.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM inserted i
               JOIN dbo.Room ro ON ro.RoomID = i.RoomID
               WHERE ro.CategoryID <> i.RequestedCategoryID)
    BEGIN
        RAISERROR('Room category does not match the requested category.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM inserted i
               JOIN dbo.Room ro ON ro.RoomID = i.RoomID
               WHERE i.AccessibleRequired = 1 AND ro.IsAccessible = 0)
    BEGIN
        RAISERROR('Guest needs an accessible room.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM inserted i
               JOIN dbo.Reservation r ON r.ReservationID = i.ReservationID
               WHERE i.RoomID IS NOT NULL
                 AND r.Status IN ('Pending','Confirmed','Checked In')
                 AND dbo.fnRoomFree(i.RoomID, COALESCE(r.ActualCheckInAt, r.ScheduledCheckInAt),
                                    r.ScheduledCheckOutAt, i.ReservationRoomID) = 0)
    BEGIN
        RAISERROR('Room is already booked or under maintenance for these dates.', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END
END
GO

-- test booking 9001: KL, 26 jan 15:00 - 27 jan 11:00
-- (res 8 has rooms 101 and 102 on 26-28 jan, 103 is under maintenance)
SET IDENTITY_INSERT dbo.Reservation ON;
INSERT dbo.Reservation (ReservationID, HotelID, BookingGuestID, RatePlanID, BookedAt, Status,
       ScheduledCheckInAt, ScheduledCheckOutAt, NoShowDeadlineAt, ActualCheckInAt, ActualCheckOutAt)
VALUES (9001, 1, 1, 1, '2027-01-10 10:00', 'Confirmed', '2027-01-26 15:00', '2027-01-27 11:00', '2027-01-26 22:00', NULL, NULL);
SET IDENTITY_INSERT dbo.Reservation OFF;
SET IDENTITY_INSERT dbo.ReservationRoom ON;
GO

-- fail: 101 booked by res 8
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9101, 9001, 1, 101, 0);
GO
-- fail: 103 maintenance
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9102, 9001, 1, 103, 0);
GO
-- fail: 201 is a Penang room
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9103, 9001, 1, 201, 0);
GO
-- fail: 104 is Deluxe, Standard requested
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9104, 9001, 1, 104, 0);
GO
-- fail: accessible needed, 104 not accessible
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9105, 9001, 2, 104, 1);
GO
-- ok: 104 Deluxe is free
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9106, 9001, 2, 104, 0);
GO
-- fail (update): move 9106 to 102, res 8 has it
UPDATE dbo.ReservationRoom SET RoomID = 102 WHERE ReservationRoomID = 9106;
GO

SET IDENTITY_INSERT dbo.ReservationRoom OFF;
SELECT * FROM dbo.ReservationRoom WHERE ReservationID = 9001;   -- only 9106 / room 104
GO


/*stored procedure:
-assigns a free room to a ReservationRoom row with no room yet
-picks same hotel + category, accessible if required, big enough for the occupants,
-non-accessible rooms first. returns 0 ok, -1 not found, -2 wrong status, -3 has room, -4 none free
*/
CREATE OR ALTER PROCEDURE dbo.SPassignRoom
    @RRID INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @ResID INT, @Hotel INT, @Cat INT, @InAt DATETIME2(0), @OutAt DATETIME2(0),
            @Status VARCHAR(20), @Access BIT, @CurRoom INT, @Pax INT, @Room INT, @RoomNo NVARCHAR(10);

    IF NOT EXISTS (SELECT 1 FROM dbo.ReservationRoom WHERE ReservationRoomID = @RRID)
    BEGIN
        SELECT @RRID AS ReservationRoomID, 'Failed' AS Outcome, 'Reservation room not found.' AS Message;
        RETURN -1;
    END

    SELECT @ResID = r.ReservationID, @Hotel = r.HotelID, @Cat = rr.RequestedCategoryID,
           @InAt = r.ScheduledCheckInAt, @OutAt = r.ScheduledCheckOutAt, @Status = r.Status,
           @Access = rr.AccessibleRequired, @CurRoom = rr.RoomID
    FROM dbo.ReservationRoom rr
    JOIN dbo.Reservation r ON r.ReservationID = rr.ReservationID
    WHERE rr.ReservationRoomID = @RRID;

    IF @Status NOT IN ('Pending','Confirmed')
    BEGIN
        SELECT @RRID AS ReservationRoomID, 'Failed' AS Outcome,
               CONCAT('Reservation ', @ResID, ' is ', @Status, '.') AS Message;
        RETURN -2;
    END

    IF @CurRoom IS NOT NULL
    BEGIN
        SELECT @RRID AS ReservationRoomID, 'Failed' AS Outcome,
               CONCAT('Already has room ', @CurRoom, '.') AS Message;
        RETURN -3;
    END

    SELECT @Pax = COUNT(*) FROM dbo.RoomOccupant WHERE ReservationRoomID = @RRID;

    SELECT TOP 1 @Room = RoomID, @RoomNo = RoomNumber
    FROM dbo.Room
    WHERE HotelID = @Hotel
      AND CategoryID = @Cat
      AND (@Access = 0 OR IsAccessible = 1)
      AND MaxOccupancy >= @Pax
      AND dbo.fnRoomFree(RoomID, @InAt, @OutAt, NULL) = 1
    ORDER BY IsAccessible, RoomNumber;

    IF @Room IS NULL
    BEGIN
        SELECT @RRID AS ReservationRoomID, 'Failed' AS Outcome, 'No free room for these dates.' AS Message;
        RETURN -4;
    END

    UPDATE dbo.ReservationRoom SET RoomID = @Room WHERE ReservationRoomID = @RRID;

    SELECT @RRID AS ReservationRoomID, 'Success' AS Outcome,
           CONCAT('Room ', @RoomNo, ' assigned to reservation ', @ResID, '.') AS Message;
    RETURN 0;
END
GO

EXEC dbo.SPassignRoom 9999;   -- not found
GO
EXEC dbo.SPassignRoom 11;     -- res 1 checked out
GO
EXEC dbo.SPassignRoom 61;     -- already has room 202
GO
EXEC dbo.SPassignRoom 91;     -- res 9 Bangkok Standard -> gets 301
SELECT * FROM dbo.ReservationRoom WHERE ReservationRoomID = 91;
GO
-- no free room: Standard for 9001 (101 booked, 103 maintenance)
SET IDENTITY_INSERT dbo.ReservationRoom ON;
INSERT dbo.ReservationRoom (ReservationRoomID, ReservationID, RequestedCategoryID, RoomID, AccessibleRequired) VALUES (9107, 9001, 1, NULL, 0);
SET IDENTITY_INSERT dbo.ReservationRoom OFF;
GO
EXEC dbo.SPassignRoom 9107;
GO


/*optimisation strategy:covering non-clustered indexes
- availability checks look up bookings and maintenance by room, so index those (before/after test in 02_member1_index_test.sql)
*/
CREATE NONCLUSTERED INDEX idx_ResRoom_Room ON dbo.ReservationRoom (RoomID) INCLUDE (ReservationID);
CREATE NONCLUSTERED INDEX idx_Res_Hotel_Status ON dbo.Reservation (HotelID, Status, ScheduledCheckInAt, ScheduledCheckOutAt) INCLUDE (BookingGuestID);
CREATE NONCLUSTERED INDEX idx_Maint_Room ON dbo.RoomMaintenance (RoomID, StartAt) INCLUDE (ExpectedEndAt, Status);
GO

SELECT OBJECT_NAME(object_id) AS TableName, name AS IndexName, type_desc
FROM sys.indexes WHERE name LIKE 'idx_%';
GO


-- Q6 clean up test rows
DELETE FROM dbo.ReservationRoom WHERE ReservationID = 9001;
DELETE FROM dbo.Reservation WHERE ReservationID = 9001;
UPDATE dbo.ReservationRoom SET RoomID = NULL WHERE ReservationRoomID = 91;
GO
-- put identity back to the last sample row
DECLARE @r INT = (SELECT MAX(ReservationID) FROM dbo.Reservation);
DECLARE @rr INT = (SELECT MAX(ReservationRoomID) FROM dbo.ReservationRoom);
DBCC CHECKIDENT ('dbo.Reservation', RESEED, @r);
DBCC CHECKIDENT ('dbo.ReservationRoom', RESEED, @rr);
GO
SELECT (SELECT COUNT(*) FROM dbo.Reservation) AS Reservations,          -- 71
       (SELECT COUNT(*) FROM dbo.ReservationRoom) AS ReservationRooms;  -- 79
GO
