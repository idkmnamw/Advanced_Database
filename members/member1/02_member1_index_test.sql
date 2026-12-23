--separate db with 100k bookings, run the availability lookup before and after the indexes

--test db (drop the old one if it's still there from the earlier test)
USE master;
GO
IF DB_ID('GSHG_IndexTest') IS NOT NULL
BEGIN
    ALTER DATABASE GSHG_IndexTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE GSHG_IndexTest;
END
GO
CREATE DATABASE GSHG_IndexTest;
GO
USE GSHG_IndexTest;
GO

/*tables
only PKs at the start so only the clustered PK index exists
(IDs are INT here just to make generating 100k rows easier)
*/
CREATE TABLE Reservation
(ReservationID INT PRIMARY KEY,
 HotelID VARCHAR(5) NOT NULL,
 BookingGuestID VARCHAR(5) NOT NULL,
 Status VARCHAR(20) NOT NULL,
 ScheduledCheckInAt DATETIME2(0) NOT NULL,
 ScheduledCheckOutAt DATETIME2(0) NOT NULL);
GO
CREATE TABLE ReservationRoom
(ReservationRoomID INT PRIMARY KEY,
 ReservationID INT NOT NULL REFERENCES Reservation(ReservationID),
 RequestedCategoryID VARCHAR(4) NOT NULL,
 RoomID VARCHAR(5) NULL);
GO
CREATE TABLE RoomMaintenance
(MaintenanceID INT PRIMARY KEY,
 RoomID VARCHAR(5) NOT NULL,
 StartAt DATETIME2(0) NOT NULL,
 ExpectedEndAt DATETIME2(0) NOT NULL,
 ActualEndAt DATETIME2(0) NULL,
 Status VARCHAR(20) NOT NULL);
GO

/*procedure to fill the tables
500 rooms (R0001-R0500) x 200 back to back 2 night stays = 100,000 bookings
every 10th booking is cancelled, every 5th room gets a PLANNED maintenance
*/
CREATE PROCEDURE LoadTestData
AS
SET NOCOUNT ON
BEGIN
    DECLARE @r INT = 1, @s INT, @id INT = 1, @room VARCHAR(5), @in DATETIME2(0)

    BEGIN TRAN
    WHILE @r <= 500
    BEGIN
        SET @room = 'R' + RIGHT('0000' + CAST(@r AS VARCHAR(4)), 4)
        SET @s = 0
        SET @in = '2026-01-01 15:00'
        WHILE @s < 200
        BEGIN
            INSERT INTO Reservation VALUES
            (@id, 'H00' + CAST((@r % 4) + 1 AS VARCHAR(1)), 'G001',
             CASE WHEN @id % 10 = 0 THEN 'Cancelled' ELSE 'Confirmed' END,
             @in, DATEADD(HOUR, 45, @in))          -- 15:00 day 1 -> 12:00 day 3
            INSERT INTO ReservationRoom VALUES (@id, @id, 'C01', @room)
            SET @in = DATEADD(DAY, 2, @in)
            SET @s += 1
            SET @id += 1
        END
        IF @r % 5 = 0
            INSERT INTO RoomMaintenance VALUES (@r, @room, '2027-02-01 09:00', '2027-02-05 17:00', NULL, 'PLANNED')
        SET @r += 1
    END
    COMMIT TRAN
END
GO

--run once only
EXEC LoadTestData;
GO

--check row counts
SELECT COUNT(*) AS Reservations FROM Reservation;
SELECT COUNT(*) AS ReservationRooms FROM ReservationRoom;
SELECT COUNT(*) AS Maintenance FROM RoomMaintenance;
GO

/*BEFORE index
same logic as dbo.fnRoomFree, checking room R0250 for 5-10 june 2026
*/
SET STATISTICS IO ON
SET STATISTICS TIME ON

SELECT rr.ReservationRoomID, r.ReservationID, r.ScheduledCheckInAt, r.ScheduledCheckOutAt, r.Status
FROM ReservationRoom rr JOIN Reservation r ON rr.ReservationID = r.ReservationID
WHERE rr.RoomID = 'R0250'
AND r.Status IN ('Pending','Confirmed','Checked In')
AND r.ScheduledCheckInAt < '2026-06-10 12:00' AND r.ScheduledCheckOutAt > '2026-06-05 15:00';

SELECT * FROM RoomMaintenance
WHERE RoomID = 'R0250'
AND StartAt < '2027-02-04 12:00'
AND (Status = 'IN_PROGRESS' OR (Status = 'PLANNED' AND ExpectedEndAt > '2027-02-02 15:00'));

SET STATISTICS IO OFF
SET STATISTICS TIME OFF
GO

--create the same indexes as 01_member1_objects.sql
CREATE NONCLUSTERED INDEX idx_ResRoom_Room ON ReservationRoom (RoomID) INCLUDE (ReservationID);
CREATE NONCLUSTERED INDEX idx_Res_Hotel_Status ON Reservation (HotelID, Status, ScheduledCheckInAt, ScheduledCheckOutAt) INCLUDE (BookingGuestID);
CREATE NONCLUSTERED INDEX idx_Maint_Room ON RoomMaintenance (RoomID, StartAt) INCLUDE (ExpectedEndAt, Status);
GO

/*
AFTER index - exact same queries above, compare logical reads + plan
before should be Clustered Index Scan on ReservationRoom, after should be Index Seek on idx_ResRoom_Room
*/
SET STATISTICS IO ON
SET STATISTICS TIME ON

SELECT rr.ReservationRoomID, r.ReservationID, r.ScheduledCheckInAt, r.ScheduledCheckOutAt, r.Status
FROM ReservationRoom rr JOIN Reservation r ON rr.ReservationID = r.ReservationID
WHERE rr.RoomID = 'R0250'
AND r.Status IN ('Pending','Confirmed','Checked In')
AND r.ScheduledCheckInAt < '2026-06-10 12:00' AND r.ScheduledCheckOutAt > '2026-06-05 15:00';

SELECT * FROM RoomMaintenance
WHERE RoomID = 'R0250'
AND StartAt < '2027-02-04 12:00'
AND (Status = 'IN_PROGRESS' OR (Status = 'PLANNED' AND ExpectedEndAt > '2027-02-02 15:00'));

SET STATISTICS IO OFF
SET STATISTICS TIME OFF
GO
