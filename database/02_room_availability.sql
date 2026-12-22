-- Shared scalar function for room availability (Member 1, also used for booking amendments).
-- Run after 01_build.sql. Re-running replaces the function with this version.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
IF DB_NAME() <> N'GSHG_Team'
    THROW 51000, 'Select GSHG_Team.', 1;
IF NOT EXISTS (
    SELECT 1
    FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID(N'dbo.BillLine', N'U')
      AND name = N'CK_BillLine'
      AND is_disabled = 0 AND is_not_trusted = 0
      AND definition LIKE N'%''PENALTY''%'
      AND definition NOT LIKE N'%''CANCELLATION''%'
      AND definition NOT LIKE N'%''NOSHOW''%'
)
    THROW 51002, 'The PENALTY build is missing. Run 01_build.sql on a fresh database first.', 1;

IF OBJECT_ID(N'dbo.Room',N'U') IS NULL
   OR OBJECT_ID(N'dbo.Reservation',N'U') IS NULL
   OR OBJECT_ID(N'dbo.ReservationRoom',N'U') IS NULL
   OR OBJECT_ID(N'dbo.RoomMaintenance',N'U') IS NULL
    THROW 51001, 'Run 01_build.sql first.', 1;

-- Returns 1 if the room can be used for [CheckInAt, CheckOutAt), otherwise 0.
-- Pass the booked room's own ReservationRoomID as the last argument when re-checking it,
-- so it does not clash with itself; otherwise pass NULL.
EXEC sys.sp_executesql N'
CREATE OR ALTER FUNCTION dbo.fnRoomFree
(
    @RoomID int,
    @CheckInAt datetime2(0),
    @CheckOutAt datetime2(0),
    @ExcludeReservationRoomID int
)
RETURNS bit
AS
BEGIN
    -- invalid period
    IF @CheckInAt IS NULL OR @CheckOutAt IS NULL OR @CheckInAt >= @CheckOutAt
        RETURN 0;

    -- missing or inactive room
    IF NOT EXISTS (SELECT 1 FROM dbo.Room WHERE RoomID = @RoomID AND IsActive = 1)
        RETURN 0;

    -- active booking overlapping the period (early arrival uses ActualCheckInAt)
    IF EXISTS (
        SELECT 1
        FROM dbo.ReservationRoom rr
        JOIN dbo.Reservation r ON r.ReservationID = rr.ReservationID
        WHERE rr.RoomID = @RoomID
          AND (@ExcludeReservationRoomID IS NULL OR rr.ReservationRoomID <> @ExcludeReservationRoomID)
          AND r.Status IN (''Pending'', ''Confirmed'', ''Checked In'')
          AND COALESCE(r.ActualCheckInAt, r.ScheduledCheckInAt) < @CheckOutAt
          AND r.ScheduledCheckOutAt > @CheckInAt
    )
        RETURN 0;

    -- PLANNED blocks its scheduled window; IN_PROGRESS blocks until completed
    IF EXISTS (
        SELECT 1
        FROM dbo.RoomMaintenance m
        WHERE m.RoomID = @RoomID AND m.StartAt < @CheckOutAt
          AND (m.Status = ''IN_PROGRESS''
               OR (m.Status = ''PLANNED'' AND m.ExpectedEndAt > @CheckInAt))
    )
        RETURN 0;

    RETURN 1;
END;';
PRINT 'dbo.fnRoomFree installed.';
