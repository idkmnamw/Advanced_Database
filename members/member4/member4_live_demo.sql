-- GSHG | Member 4 presentation: one SQL file for VS Code
-- Setup: on a LOCAL presentation copy with fictional data, run database/01_build.sql,
-- database/02_room_availability.sql, and members/member4/features.sql. Select GSHG_Team.
-- Group order: Members 1 and 3 first; Member 4 next. Allow Member 5 to show the bills afterward.
--
-- Leave @DemoMode at PREVIEW for the read-only starting state. For the live demo,
-- change it to LIVE and run the whole file (no text selected). Successful procedures
-- commit sample bookings 6, 7 and 8. Use LIVE once per fresh copy; never use it on a
-- shared working database. To show the saved results again, switch to REVIEW.
--
-- What to say: "One minute changes the cancellation fee. After a late cancellation
-- the room becomes available again, and the penalty appears on the bill."
-- Keep queries.sql and optimisation.sql open separately for questions.
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @DemoMode varchar(10) = 'PREVIEW'; -- PREVIEW | LIVE | REVIEW
DECLARE @DemoCheckIn datetime2(0) = '2027-01-26T15:00:00',
        @DemoCheckOut datetime2(0) = '2027-01-28T11:00:00';

IF DB_NAME() <> N'GSHG_Team' OR @@TRANCOUNT <> 0
    THROW 51301, 'Select your local GSHG_Team sample database with no open transaction.', 1;
IF @DemoMode IS NULL OR @DemoMode NOT IN ('PREVIEW', 'LIVE', 'REVIEW')
    THROW 51302, 'Set @DemoMode to PREVIEW, LIVE, or REVIEW.', 1;

IF @DemoMode = 'PREVIEW'
BEGIN
    SELECT DB_NAME() AS DatabaseName,
           CASE WHEN (SELECT COUNT(*) FROM dbo.Reservation
                      WHERE ReservationID IN (6,7,8) AND Status = 'Confirmed'
                        AND ActualCheckInAt IS NULL) = 3
                  AND NOT EXISTS (SELECT 1 FROM dbo.Cancellation WHERE ReservationID IN (6,7,8))
                  AND NOT EXISTS (SELECT 1 FROM dbo.NoShow WHERE ReservationID IN (6,7,8))
                THEN 'Sample bookings are untouched'
                ELSE 'Bookings already changed: use a fresh copy for LIVE or use REVIEW'
           END AS SampleState;
    SELECT ReservationID, Status, ScheduledCheckInAt, NoShowDeadlineAt
    FROM dbo.Reservation WHERE ReservationID IN (6,7,8) ORDER BY ReservationID;
    RETURN;
END;

IF @DemoMode = 'LIVE'
BEGIN
    DECLARE @Booking8Room int;
    IF OBJECT_ID(N'dbo.usp_CancelReservation', N'P') IS NULL
       OR OBJECT_ID(N'dbo.usp_RecordNoShow', N'P') IS NULL
       OR OBJECT_ID(N'dbo.fnRoomFree', N'FN') IS NULL
       OR OBJECT_ID(N'dbo.vw_Member4_RoomCharges', N'V') IS NULL
       OR OBJECT_ID(N'dbo.vw_Member4_NoShowCharge', N'V') IS NULL
       OR NOT EXISTS (
           SELECT 1 FROM sys.triggers
           WHERE object_id = OBJECT_ID(N'dbo.trg_Cancellation_Validate', N'TR') AND is_disabled = 0
       )
       OR NOT EXISTS (
           SELECT 1 FROM sys.triggers
           WHERE object_id = OBJECT_ID(N'dbo.trg_NoShow_Validate', N'TR') AND is_disabled = 0
       )
       OR NOT EXISTS (
           SELECT 1 FROM sys.check_constraints
           WHERE parent_object_id = OBJECT_ID(N'dbo.ReservationDateChange', N'U')
             AND name = N'CK_DateChange_BeforeArrival' AND is_disabled = 0
       )
        THROW 51321, 'Run the shared setup and Member 4 features.sql first.', 1;
    IF (SELECT COUNT(*) FROM dbo.Reservation
        WHERE ReservationID IN (6, 7, 8) AND Status = 'Confirmed' AND ActualCheckInAt IS NULL) <> 3
       OR EXISTS (SELECT 1 FROM dbo.Cancellation WHERE ReservationID IN (6,7,8))
       OR EXISTS (SELECT 1 FROM dbo.NoShow WHERE ReservationID IN (6,7,8))
        THROW 51322, 'This demo needs fresh sample bookings 6, 7 and 8.', 1;

    -- Verify that this is the expected fixture before running any write examples.
    IF NOT EXISTS (SELECT 1 FROM dbo.Reservation WHERE ReservationID = 6
                   AND NoShowDeadlineAt = '2027-01-25T22:00:00')
       OR NOT EXISTS (SELECT 1 FROM dbo.Reservation WHERE ReservationID = 7
                      AND ScheduledCheckInAt = '2027-01-22T15:00:00'
                      AND BookedAt <= '2027-01-20T15:00:00')
       OR NOT EXISTS (SELECT 1 FROM dbo.Reservation WHERE ReservationID = 8
                      AND ScheduledCheckInAt = @DemoCheckIn AND ScheduledCheckOutAt = @DemoCheckOut
                      AND BookedAt <= '2027-01-24T15:01:00')
       OR NOT EXISTS (SELECT 1 FROM dbo.ReservationRoom WHERE ReservationID = 8 AND RoomID = 101)
       OR NOT EXISTS (SELECT 1 FROM dbo.vw_Member4_NoShowCharge WHERE ReservationID = 6 AND ExpectedCharge = 320)
       OR NOT EXISTS (SELECT 1 FROM dbo.vw_Member4_RoomCharges WHERE ReservationID = 8
                      GROUP BY ReservationID HAVING SUM(FirstNightAmount) = 500
                                                    AND SUM(FirstNightCount) = COUNT(*))
       OR EXISTS (SELECT 1 FROM dbo.Bill WHERE ReservationID IN (6, 7, 8) AND FinalisedAt IS NOT NULL)
        THROW 51303, 'The sample dates, rates, assignments or bills have changed. Use a fresh presentation copy.', 1;

    -- 1. Constraint: a date change cannot be recorded at the original check-in.
    -- Exercise the constraint against a sample history row, then roll back.
    IF NOT EXISTS (
        SELECT 1 FROM dbo.ReservationDateChange WHERE DateChangeID = 9 AND ReservationID = 67
    )
        THROW 51311, 'Expected date change 9 for sample booking 67.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        UPDATE dbo.ReservationDateChange
        SET ChangedAt = OldCheckInAt
        WHERE DateChangeID = 9 AND ReservationID = 67;

        ROLLBACK TRANSACTION;
        THROW 51312, 'Expected the CHECK constraint to reject a change at check-in.', 1;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() <> 547
           OR ERROR_MESSAGE() NOT LIKE N'%CK_DateChange_BeforeArrival%' THROW;
        SELECT N'PASS: CK_DateChange_BeforeArrival rejected a change at check-in' AS DemoResult;
    END CATCH;

    -- 2. Member 1's availability function: room 101 is blocked by booking 8.
    SELECT @Booking8Room = ReservationRoomID FROM dbo.ReservationRoom
    WHERE ReservationID = 8 AND RoomID = 101;
    DECLARE @Before bit = dbo.fnRoomFree(101, @DemoCheckIn, @DemoCheckOut, NULL);
    IF @Before IS NULL OR @Before <> 0
       OR ISNULL(dbo.fnRoomFree(101, @DemoCheckIn, @DemoCheckOut, @Booking8Room), 0) <> 1
        THROW 51323, 'Expected booking 8 to be the only blocker for room 101.', 1;

    -- 3. Compare exactly 48 hours with 47 hours and 59 minutes.
    EXEC dbo.usp_CancelReservation 7, '2027-01-20T15:00:00', N'Exactly 48 hours', 0;
    EXEC dbo.usp_CancelReservation 8, '2027-01-24T15:01:00', N'47 hours 59 minutes', 0;

    IF NOT EXISTS (SELECT 1 FROM dbo.Cancellation WHERE ReservationID = 7 AND ChargeAmount = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.Cancellation WHERE ReservationID = 8 AND ChargeAmount = 500)
        THROW 51324, 'Unexpected charge at the 48-hour boundary.', 1;

    SELECT c.ReservationID,
           DATEDIFF(MINUTE, c.CancelledAt, r.ScheduledCheckInAt) AS MinutesBeforeCheckIn,
           c.ChargeAmount, r.Status
    FROM dbo.Cancellation AS c JOIN dbo.Reservation AS r ON r.ReservationID = c.ReservationID
    WHERE c.ReservationID IN (7, 8)
    ORDER BY c.ReservationID;

    DECLARE @After bit = dbo.fnRoomFree(101, @DemoCheckIn, @DemoCheckOut, NULL);
    IF @After IS NULL OR @After <> 1
        THROW 51325, 'Expected room 101 to be free after cancellation.', 1;
    SELECT 101 AS RoomID,
           CASE @Before WHEN 0 THEN 'Booked' ELSE 'Available' END AS BeforeCancellation,
           CASE @After WHEN 1 THEN 'Available' ELSE 'Booked' END AS AfterCancellation;

    -- 4. Show the assessed cancellation trigger. Booking 6 is still Confirmed,
    -- so a direct cancellation row cannot be saved. Roll back even if it slips through.
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT dbo.Cancellation (ReservationID, CancelledAt, ChargeAmount, Reason)
        VALUES (6, '2027-01-23T15:00:00', 0, N'Trigger demo');
        ROLLBACK TRANSACTION;
        THROW 51326, 'The cancellation trigger should have rejected the direct insert.', 1;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() <> 51021 THROW;
        SELECT N'Cancellation trigger blocked a direct insert for a confirmed booking' AS DemoResult,
               ERROR_NUMBER() AS ExpectedError;
    END CATCH;

    -- 5. A booking already cancelled by the guest cannot also be marked no-show.
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT dbo.NoShow (ReservationID, RecordedAt, ChargeAmount, Notes)
        VALUES (8, '2027-01-26T22:01:00', 500, N'Conflicting no-show demo');
        ROLLBACK TRANSACTION;
        THROW 51327, 'Expected the conflicting no-show to be rejected.', 1;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() <> 51022 THROW;
        SELECT N'No-show trigger blocked an already cancelled booking' AS DemoResult,
               ERROR_NUMBER() AS ExpectedError;
    END CATCH;

    -- 6. A different guest actually missed the saved 22:00 deadline.
    EXEC dbo.usp_RecordNoShow 6, '2027-01-25T22:01:00', N'Guest did not arrive', 0;
    IF NOT EXISTS (SELECT 1 FROM dbo.NoShow WHERE ReservationID = 6 AND ChargeAmount = 320)
        THROW 51328, 'Expected the booked rate plan to produce a 320 no-show charge.', 1;

    -- 7. Billing handoff. There should be one PENALTY line each for 6 and 8.
    IF (SELECT COUNT(*) FROM dbo.Bill b JOIN dbo.BillLine l ON l.BillID = b.BillID
        WHERE b.ReservationID IN (6, 7, 8) AND l.LineType = 'PENALTY') <> 2
       OR NOT EXISTS (SELECT 1 FROM dbo.Bill b JOIN dbo.BillLine l ON l.BillID = b.BillID
        WHERE b.ReservationID = 6 AND l.LineType = 'PENALTY'
          AND l.PostingKey = 'NOSHOW:6' AND l.Quantity * l.UnitAmount = 320)
       OR NOT EXISTS (SELECT 1 FROM dbo.Bill b JOIN dbo.BillLine l ON l.BillID = b.BillID
        WHERE b.ReservationID = 8 AND l.LineType = 'PENALTY'
          AND l.PostingKey = 'CANCELLATION:8' AND l.Quantity * l.UnitAmount = 500)
        THROW 51329, 'Expected two penalty lines, and none for the free cancellation.', 1;

END;

-- Results at the end of LIVE, or any time in read-only REVIEW. Reads the saved rows.
-- A missing event before LIVE is shown as 'Not recorded'. Availability is current.
SELECT r.ReservationID,
       CASE WHEN c.ReservationID IS NOT NULL THEN 'Cancellation'
            WHEN n.ReservationID IS NOT NULL THEN 'No-show'
            ELSE 'Not recorded' END AS Event,
       COALESCE(c.CancelledAt, n.RecordedAt) AS EventTime,
       COALESCE(c.ChargeAmount, n.ChargeAmount) AS AssessedChargeRM,
       p.PostedPenaltyRM,
       r.Status AS ReservationStatus
FROM dbo.Reservation AS r
LEFT JOIN dbo.Cancellation AS c ON c.ReservationID = r.ReservationID
LEFT JOIN dbo.NoShow AS n ON n.ReservationID = r.ReservationID
OUTER APPLY (
    SELECT SUM(l.Quantity * l.UnitAmount) AS PostedPenaltyRM
    FROM dbo.Bill AS b
    JOIN dbo.BillLine AS l ON l.BillID = b.BillID
    WHERE b.ReservationID = r.ReservationID AND l.LineType = 'PENALTY'
) AS p
WHERE r.ReservationID IN (6,7,8)
ORDER BY CASE r.ReservationID WHEN 7 THEN 1 WHEN 8 THEN 2 ELSE 3 END;

SELECT 101 AS RoomID, @DemoCheckIn AS FromDate, @DemoCheckOut AS ToDate,
       CASE dbo.fnRoomFree(101, @DemoCheckIn, @DemoCheckOut, NULL)
            WHEN 1 THEN 'Available' WHEN 0 THEN 'Booked or blocked' ELSE 'Unknown' END AS CurrentAvailability;
