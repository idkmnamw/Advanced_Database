-- Member 4 | GSHG_Team: constraints and cancellation / no-show features
-- Team installation. For local testing, change only the USE statement in a private copy.
-- Requires the current shared schema, where dbo.BillLine accepts PENALTY.
-- Installs modules and one checked history constraint; it does not replace tables.
-- Member 4 constraint: CK_DateChange_BeforeArrival. Existing CK_Cancellation remains in the shared build.
-- Main assessed procedure: usp_CancelReservation. Main assessed trigger: trg_Cancellation_Validate.
-- Supporting no-show procedure uses the same agreed prices and billing helper.
USE [GSHG_Team];
GO
-- Validate old history as well as new writes.
IF NOT EXISTS (
    SELECT 1 FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID(N'dbo.ReservationDateChange',N'U')
      AND name = N'CK_DateChange_BeforeArrival'
)
    ALTER TABLE dbo.ReservationDateChange WITH CHECK
      ADD CONSTRAINT CK_DateChange_BeforeArrival
      CHECK (ChangedAt < OldCheckInAt AND ChangedAt < NewCheckInAt);
ELSE
    ALTER TABLE dbo.ReservationDateChange WITH CHECK CHECK CONSTRAINT CK_DateChange_BeforeArrival;
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER VIEW dbo.vw_Member4_RoomCharges
AS
SELECT rr.ReservationID,rr.ReservationRoomID,
       SUM(CASE WHEN bn.StayDate=CAST(r.ScheduledCheckInAt AS DATE) THEN 1 ELSE 0 END) AS FirstNightCount,
       COALESCE(SUM(CASE WHEN bn.StayDate=CAST(r.ScheduledCheckInAt AS DATE)
                        THEN bn.BaseRoomAmount+bn.OccupancyAmount-bn.RoomDiscountAmount ELSE 0 END),0) AS FirstNightAmount,
       COALESCE(SUM(bn.BaseRoomAmount+bn.OccupancyAmount-bn.RoomDiscountAmount),0) AS StayAmount,
       CASE WHEN COUNT(bn.StayDate)=DATEDIFF(DAY,CAST(r.ScheduledCheckInAt AS DATE),CAST(r.ScheduledCheckOutAt AS DATE))
                  AND MIN(bn.StayDate)=CAST(r.ScheduledCheckInAt AS DATE)
                  AND MAX(bn.StayDate)=DATEADD(DAY,-1,CAST(r.ScheduledCheckOutAt AS DATE))
            THEN 1 ELSE 0 END AS AllNightsComplete
FROM dbo.ReservationRoom rr
JOIN dbo.Reservation r ON r.ReservationID=rr.ReservationID
LEFT JOIN dbo.BookedNight bn ON bn.ReservationRoomID=rr.ReservationRoomID
GROUP BY rr.ReservationID,rr.ReservationRoomID,r.ScheduledCheckInAt,r.ScheduledCheckOutAt;
GO

-- One no-show price calculation for both the procedure and the trigger.
CREATE OR ALTER VIEW dbo.vw_Member4_NoShowCharge
AS
SELECT r.ReservationID, p.NoShowBasis,
       CASE WHEN p.NoShowBasis = 'NONE' THEN CONVERT(decimal(38,2), 0)
            WHEN amounts.RoomCount = 0 THEN NULL
            WHEN p.NoShowBasis = 'FIRST_NIGHT' AND amounts.PricedRooms = amounts.RoomCount
              THEN CONVERT(decimal(38,2), ROUND(amounts.FirstNight * p.NoShowFraction, 2))
            WHEN p.NoShowBasis = 'FULL_STAY' AND amounts.CompleteRooms = amounts.RoomCount
              THEN CONVERT(decimal(38,2), ROUND(amounts.StayTotal * p.NoShowFraction, 2))
       END AS ExpectedCharge
FROM dbo.Reservation AS r
JOIN dbo.RatePlan AS p ON p.RatePlanID = r.RatePlanID
OUTER APPLY (
    SELECT COUNT(*) AS RoomCount, SUM(v.FirstNightCount) AS PricedRooms,
           SUM(v.AllNightsComplete) AS CompleteRooms, SUM(v.FirstNightAmount) AS FirstNight,
           SUM(v.StayAmount) AS StayTotal
    FROM dbo.vw_Member4_RoomCharges AS v WHERE v.ReservationID = r.ReservationID
) AS amounts;
GO

-- Internal helper: called by the two event procedures in their transaction.
CREATE OR ALTER PROCEDURE dbo.usp_Member4_PostTermination
    @ReservationID int, @PostedAt datetime2(0), @Kind varchar(20), @Charge decimal(12,2)
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 51033,'Call the cancellation or no-show procedure.',1;

    UPDATE dbo.ServicePurchase SET Status='CANCELLED'
    WHERE ReservationID=@ReservationID AND Status='BOOKED';

    UPDATE a SET Status='CANCELLED'
    FROM dbo.EquipmentAllocation a JOIN dbo.ReservationRoom rr ON rr.ReservationRoomID=a.ReservationRoomID
    WHERE rr.ReservationID=@ReservationID AND a.Status='RESERVED';

    IF @Charge=0 RETURN;

    DECLARE @BillID int,@FinalisedAt datetime2(0);
    SELECT @BillID=BillID,@FinalisedAt=FinalisedAt FROM dbo.Bill WITH (UPDLOCK,HOLDLOCK)
    WHERE ReservationID=@ReservationID;
    IF @FinalisedAt IS NOT NULL THROW 51034,'Cannot add a penalty to a finalised bill.',1;
    IF @BillID IS NULL
    BEGIN
        INSERT dbo.Bill (ReservationID,CreatedAt) VALUES (@ReservationID,@PostedAt);
        SET @BillID=CONVERT(int,SCOPE_IDENTITY());
    END;
    INSERT dbo.BillLine (BillID,LineType,Description,PostingKey,Quantity,UnitAmount,PostedAt)
    VALUES (@BillID,'PENALTY',
      CASE @Kind WHEN 'NOSHOW' THEN N'No-show penalty' ELSE N'Late cancellation fee' END,
      CONCAT(@Kind,':',@ReservationID),1,@Charge,@PostedAt);
END;
GO
-- Preserve reservation facts used to interpret historical penalty events.
CREATE OR ALTER TRIGGER dbo.trg_Reservation_ProtectPenaltyHistory
ON dbo.Reservation AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
      SELECT 1 FROM inserted i JOIN deleted d ON d.ReservationID=i.ReservationID
      WHERE (i.HotelID<>d.HotelID OR i.BookingGuestID<>d.BookingGuestID OR i.RatePlanID<>d.RatePlanID)
       OR (d.Status='Cancelled' AND (i.Status<>d.Status OR i.BookedAt<>d.BookedAt
         OR i.ScheduledCheckInAt<>d.ScheduledCheckInAt OR i.ScheduledCheckOutAt<>d.ScheduledCheckOutAt
         OR i.NoShowDeadlineAt<>d.NoShowDeadlineAt))
    ) THROW 51037,'Booking identity and cancelled reservation history cannot be changed.',1;
END;
GO
CREATE OR ALTER TRIGGER dbo.trg_Cancellation_Validate
ON dbo.Cancellation
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1 FROM deleted AS d
        WHERE NOT EXISTS (SELECT 1 FROM inserted AS i WHERE i.CancellationID = d.CancellationID)
    )
        THROW 51028, 'Cancellation and no-show history cannot be deleted.', 1;

    -- Both event triggers take an update lock on the reservation until commit.
    DECLARE @LockedReservations bigint;
    SELECT @LockedReservations=COUNT_BIG(*)
    FROM dbo.Reservation r WITH (UPDLOCK,HOLDLOCK)
    JOIN inserted i ON i.ReservationID=r.ReservationID;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN deleted d ON d.CancellationID=i.CancellationID
        WHERE i.ReservationID<>d.ReservationID OR i.CancelledAt<>d.CancelledAt
           OR i.ChargeAmount<>d.ChargeAmount
    )
        THROW 51023, 'Cancellation identity, timestamp and assessed charge are historical facts.', 1;
    IF EXISTS (
        SELECT 1 FROM inserted i
        JOIN dbo.Reservation r ON r.ReservationID = i.ReservationID
        WHERE i.CancelledAt < r.BookedAt OR i.CancelledAt >= r.ScheduledCheckInAt
           OR r.ActualCheckInAt IS NOT NULL
           OR r.Status <> 'Cancelled'
           OR EXISTS (SELECT 1 FROM dbo.NoShow n WITH (UPDLOCK,HOLDLOCK) WHERE n.ReservationID = i.ReservationID)
    )
        THROW 51021, 'Invalid cancellation time/status, actual arrival, or conflicting no-show.', 1;

    -- For a new event, independently validate the amount against the booked rates.
    -- Updates can change only the reason; historic amounts are immutable above.
    IF EXISTS (
        SELECT 1
        FROM inserted AS i
        LEFT JOIN deleted AS d ON d.CancellationID = i.CancellationID
        JOIN dbo.Reservation AS r ON r.ReservationID = i.ReservationID
        OUTER APPLY (
            SELECT COUNT(*) AS RoomCount,
                   COALESCE(SUM(v.FirstNightCount), 0) AS PricedRooms,
                   COALESCE(SUM(v.FirstNightAmount), 0) AS ExpectedCharge
            FROM dbo.vw_Member4_RoomCharges AS v
            WHERE v.ReservationID = i.ReservationID
        ) AS fee
        WHERE d.CancellationID IS NULL
          AND (
              (i.CancelledAt <= DATEADD(HOUR, -48, r.ScheduledCheckInAt) AND i.ChargeAmount <> 0)
           OR (i.CancelledAt > DATEADD(HOUR, -48, r.ScheduledCheckInAt)
               AND (fee.RoomCount = 0 OR fee.PricedRooms <> fee.RoomCount
                    OR i.ChargeAmount <> fee.ExpectedCharge))
          )
    )
        THROW 51026, 'Cancellation amount must match the booked first-night charges and the 48-hour rule.', 1;
END;
GO

CREATE OR ALTER TRIGGER dbo.trg_NoShow_Validate
ON dbo.NoShow
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1 FROM deleted AS d
        WHERE NOT EXISTS (SELECT 1 FROM inserted AS i WHERE i.NoShowID = d.NoShowID)
    )
        THROW 51028, 'Cancellation and no-show history cannot be deleted.', 1;

    -- Both event triggers take an update lock on the reservation until commit.
    DECLARE @LockedReservations bigint;
    SELECT @LockedReservations=COUNT_BIG(*)
    FROM dbo.Reservation r WITH (UPDLOCK,HOLDLOCK)
    JOIN inserted i ON i.ReservationID=r.ReservationID;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN deleted d ON d.NoShowID=i.NoShowID
        WHERE i.ReservationID<>d.ReservationID OR i.RecordedAt<>d.RecordedAt
           OR i.ChargeAmount<>d.ChargeAmount
    )
        THROW 51024, 'No-show identity, timestamp and assessed charge are historical facts.', 1;
    IF EXISTS (
        SELECT 1 FROM inserted i
        JOIN dbo.Reservation r ON r.ReservationID = i.ReservationID
        WHERE i.RecordedAt <= r.NoShowDeadlineAt OR r.ActualCheckInAt IS NOT NULL
           OR r.Status <> 'Cancelled'
           OR EXISTS (SELECT 1 FROM dbo.Cancellation c WITH (UPDLOCK,HOLDLOCK) WHERE c.ReservationID = i.ReservationID)
    )
        THROW 51022, 'No-show requires a cancelled booking, passed deadline, no arrival and no guest cancellation.', 1;

    IF EXISTS (
        SELECT 1 FROM inserted AS i
        LEFT JOIN deleted AS d ON d.NoShowID = i.NoShowID
        LEFT JOIN dbo.vw_Member4_NoShowCharge AS q ON q.ReservationID = i.ReservationID
        WHERE d.NoShowID IS NULL
          AND (q.ExpectedCharge IS NULL OR i.ChargeAmount <> q.ExpectedCharge)
    )
        THROW 51027, 'No-show charge must match the booked rate plan and booked nights.', 1;
END;
GO

-- Referenced rate-plan terms must not be changed retrospectively.
CREATE OR ALTER TRIGGER dbo.trg_RatePlan_ProtectBookedTerms
ON dbo.RatePlan
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (
        SELECT 1 FROM inserted i JOIN deleted d ON d.RatePlanID=i.RatePlanID
        WHERE (i.NoShowBasis<>d.NoShowBasis OR i.NoShowFraction<>d.NoShowFraction)
          AND EXISTS (SELECT 1 FROM dbo.Reservation r WHERE r.RatePlanID=i.RatePlanID)
    )
        THROW 51025,'Create a new rate-plan version instead of changing booked penalty terms.',1;
END;
GO

-- 3. MEMBER 4'S CHOSEN STORED PROCEDURE.
-- Pending and Confirmed follow the SAME late-cancellation rule.
-- Early cancellations cost zero without requiring unused price quotations.
-- Late cancellations require an agreed first-night amount for every booked room.
-- Less than 48 hours means > check-in minus 48 hours, NOT DATEDIFF(HOUR,...) < 48.
CREATE OR ALTER PROCEDURE dbo.usp_CancelReservation
    @ReservationID INT,
    @CancelledAt DATETIME2(0),
    @Reason NVARCHAR(200) = NULL,
    @ShowResult BIT = 1
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT<>0
    BEGIN
        RAISERROR('Run this procedure without an open transaction.',16,1);
        RETURN;
    END;
    SET XACT_ABORT ON;
    IF @ReservationID IS NULL OR @CancelledAt IS NULL
        THROW 51000, 'Reservation ID and cancellation timestamp are required.', 1;
    DECLARE @Status VARCHAR(20), @BookedAt DATETIME2(0), @CheckIn DATETIME2(0),
            @ActualCheckIn DATETIME2(0), @RoomCount INT, @PricedRooms INT,
            @Charge DECIMAL(12,2) = 0;
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status = Status, @BookedAt = BookedAt,
               @CheckIn = ScheduledCheckInAt,
               @ActualCheckIn = ActualCheckInAt
        FROM dbo.Reservation WITH (UPDLOCK, HOLDLOCK)
        WHERE ReservationID = @ReservationID;

        IF @Status IS NULL THROW 51001, 'Reservation does not exist.', 1;
        IF EXISTS (SELECT 1 FROM dbo.Cancellation WHERE ReservationID = @ReservationID)
           OR EXISTS (SELECT 1 FROM dbo.NoShow WHERE ReservationID = @ReservationID)
            THROW 51003, 'A cancellation or no-show already exists.', 1;
        IF @Status NOT IN ('Pending','Confirmed') OR @ActualCheckIn IS NOT NULL
            THROW 51002, 'Only an unoccupied Pending or Confirmed booking can be cancelled.', 1;
        IF @CancelledAt < @BookedAt OR @CancelledAt >= @CheckIn
            THROW 51004, 'Cancellation must be on/after booking and before scheduled check-in.', 1;

        IF @CancelledAt > DATEADD(HOUR,-48,@CheckIn)
        BEGIN
            SELECT @RoomCount=COUNT(*),@PricedRooms=COALESCE(SUM(FirstNightCount),0),
                   @Charge=COALESCE(SUM(FirstNightAmount),0)
            FROM dbo.vw_Member4_RoomCharges WITH (HOLDLOCK)
            WHERE ReservationID=@ReservationID;
            IF @RoomCount=0 THROW 51005,'Late cancellation has no booked rooms to price.',1;
            IF @PricedRooms<>@RoomCount THROW 51006,'An agreed first-night price is missing.',1;
        END;

        -- The trigger requires the reservation to be cancelled first. Everything
        -- remains in this transaction, so a later failure undoes the status change.
        UPDATE dbo.Reservation SET Status = 'Cancelled' WHERE ReservationID = @ReservationID;
        INSERT dbo.Cancellation (ReservationID, CancelledAt, ChargeAmount, Reason)
        VALUES (@ReservationID, @CancelledAt, @Charge, NULLIF(TRIM(@Reason), N''));
        EXEC dbo.usp_Member4_PostTermination @ReservationID, @CancelledAt, 'CANCELLATION', @Charge;
        COMMIT TRANSACTION;
        IF @ShowResult = 1
            SELECT @ReservationID AS ReservationID, 'Cancelled' AS Status, @Charge AS CancellationCharge;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Extra procedure supports no-show records using the BOOKED rate plan.
CREATE OR ALTER PROCEDURE dbo.usp_RecordNoShow
    @ReservationID INT,
    @RecordedAt DATETIME2(0),
    @Notes NVARCHAR(200) = NULL,
    @ShowResult BIT = 1
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT<>0
    BEGIN
        RAISERROR('Run this procedure without an open transaction.',16,1);
        RETURN;
    END;
    SET XACT_ABORT ON;
    IF @ReservationID IS NULL OR @RecordedAt IS NULL
        THROW 51000, 'Reservation ID and no-show timestamp are required.', 1;
    DECLARE @Status VARCHAR(20), @Deadline DATETIME2(0),
            @ActualCheckIn DATETIME2(0), @Basis VARCHAR(20),
            @Charge DECIMAL(12,2)=0;
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status = Status, @Deadline = NoShowDeadlineAt,
               @ActualCheckIn = ActualCheckInAt
        FROM dbo.Reservation WITH (UPDLOCK, HOLDLOCK)
        WHERE ReservationID = @ReservationID;
        IF @Status IS NULL THROW 51001, 'Reservation does not exist.', 1;
        IF EXISTS (SELECT 1 FROM dbo.Cancellation WHERE ReservationID = @ReservationID)
           OR EXISTS (SELECT 1 FROM dbo.NoShow WHERE ReservationID = @ReservationID)
            THROW 51003, 'A cancellation or no-show already exists.', 1;
        IF @Status <> 'Confirmed' OR @ActualCheckIn IS NOT NULL
            THROW 51002, 'Only a Confirmed booking without actual check-in can become a no-show.', 1;
        IF @RecordedAt <= @Deadline THROW 51012, 'The no-show deadline has not passed.', 1;
        SELECT @Basis = NoShowBasis, @Charge = ExpectedCharge
        FROM dbo.vw_Member4_NoShowCharge WITH (HOLDLOCK)
        WHERE ReservationID = @ReservationID;
        IF @Basis IS NULL OR @Charge IS NULL
            THROW 51006, 'Booked-night prices required by the no-show plan are missing or incomplete.', 1;

        -- The event trigger expects the terminal status before the event insert.
        UPDATE dbo.Reservation SET Status = 'Cancelled' WHERE ReservationID = @ReservationID;
        INSERT dbo.NoShow (ReservationID, RecordedAt, ChargeAmount, Notes)
        VALUES (@ReservationID, @RecordedAt, @Charge, NULLIF(TRIM(@Notes), N''));
        EXEC dbo.usp_Member4_PostTermination @ReservationID, @RecordedAt, 'NOSHOW', @Charge;
        COMMIT TRANSACTION;
        IF @ShowResult = 1
            SELECT @ReservationID AS ReservationID, @Basis AS NoShowBasis, @Charge AS NoShowCharge;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Amend one reservation before arrival. Supply either both new dates, or
-- one reservation-room ID, new category and new physical room. For affected
-- nights provide an approved quote as an array of objects using the exact
-- BookedNight column names below. Date changes preserve overlapping prices;
-- quote only the added nights. Category changes require all nights for that room.
-- The quoted base rate must match the published rate for that hotel, date and
-- category. Occupancy amounts and discounts are components of the approved quote.
-- Use N'[]' if a date amendment adds no nights.
CREATE OR ALTER PROCEDURE dbo.usp_Member4_AmendReservation
    @ReservationID int,
    @ChangedAt datetime2(0),
    @Quote nvarchar(max),
    @NewCheckInAt datetime2(0) = NULL,
    @NewCheckOutAt datetime2(0) = NULL,
    @ReservationRoomID int = NULL,
    @NewCategoryID int = NULL,
    @NewRoomID int = NULL,
    @Reason nvarchar(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT <> 0
    BEGIN
        RAISERROR('Run this procedure without an open transaction.', 16, 1);
        RETURN;
    END;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
    IF @ReservationID IS NULL OR @ChangedAt IS NULL OR COALESCE(ISJSON(@Quote, ARRAY), 0) <> 1
        THROW 51040, 'Supply a reservation, change timestamp and a JSON array of approved nightly prices.', 1;

    DECLARE @IsDate bit;
    IF @NewCheckInAt IS NOT NULL AND @NewCheckOutAt IS NOT NULL
       AND @ReservationRoomID IS NULL AND @NewCategoryID IS NULL AND @NewRoomID IS NULL
        SET @IsDate = 1;
    ELSE IF @NewCheckInAt IS NULL AND @NewCheckOutAt IS NULL
         AND @ReservationRoomID IS NOT NULL AND @NewCategoryID IS NOT NULL AND @NewRoomID IS NOT NULL
        SET @IsDate = 0;
    ELSE THROW 51041, 'Supply either both stay dates or a room assignment, category and replacement room.', 1;

    DECLARE @Incoming TABLE (
        ReservationRoomID int, StayDate date, BaseRoomAmount decimal(12,2),
        OccupancyAmount decimal(12,2), RoomDiscountAmount decimal(12,2)
    );
    INSERT @Incoming
    SELECT ReservationRoomID, StayDate, BaseRoomAmount, OccupancyAmount, RoomDiscountAmount
    FROM OPENJSON(@Quote) WITH (
        ReservationRoomID int, StayDate date, BaseRoomAmount decimal(12,2),
        OccupancyAmount decimal(12,2), RoomDiscountAmount decimal(12,2)
    );
    IF EXISTS (
        SELECT 1 FROM @Incoming
        WHERE ReservationRoomID IS NULL OR StayDate IS NULL OR BaseRoomAmount IS NULL
           OR OccupancyAmount IS NULL OR RoomDiscountAmount IS NULL
           OR BaseRoomAmount < 0 OR OccupancyAmount < 0
           OR RoomDiscountAmount < 0 OR RoomDiscountAmount > BaseRoomAmount + OccupancyAmount
    ) OR EXISTS (
        SELECT 1 FROM @Incoming GROUP BY ReservationRoomID, StayDate HAVING COUNT(*) > 1
    )
        THROW 51042, 'The quote has missing, duplicate or invalid nightly values.', 1;

    DECLARE @Status varchar(20), @OldIn datetime2(0), @OldOut datetime2(0),
            @OldDeadline datetime2(0), @NewDeadline datetime2(0), @BookedAt datetime2(0),
            @ActualIn datetime2(0), @HotelID int, @OldCategoryID int, @OldRoomID int,
            @Accessible bit, @OldNet decimal(12,2), @NewNet decimal(12,2),
            @Start date, @End date;
    DECLARE @Affected TABLE (ReservationRoomID int PRIMARY KEY, RoomID int NULL);
    DECLARE @NeedsQuote TABLE (ReservationRoomID int, StayDate date, PRIMARY KEY (ReservationRoomID, StayDate));

    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status = Status, @OldIn = ScheduledCheckInAt, @OldOut = ScheduledCheckOutAt,
               @OldDeadline = NoShowDeadlineAt, @BookedAt = BookedAt,
               @ActualIn = ActualCheckInAt, @HotelID = HotelID
        FROM dbo.Reservation WITH (UPDLOCK)
        WHERE ReservationID = @ReservationID;
        IF @Status IS NULL OR @Status NOT IN ('Pending','Confirmed') OR @ActualIn IS NOT NULL
            THROW 51043, 'Only an existing Pending or Confirmed booking without check-in can be amended.', 1;
        IF @ChangedAt < @BookedAt OR @ChangedAt >= @OldIn
            THROW 51044, 'Amendments must be recorded from booking creation and before original check-in.', 1;
        IF EXISTS (
            SELECT 1 FROM dbo.Bill AS b
            WHERE b.ReservationID = @ReservationID
              AND (b.FinalisedAt IS NOT NULL OR EXISTS (
                  SELECT 1 FROM dbo.BillLine AS l
                  WHERE l.BillID = b.BillID AND l.LineType IN ('ROOM','DISCOUNT')
              ))
        )
            THROW 51045, 'Resolve finalised or already posted room billing before amending the booking.', 1;

        IF @IsDate = 1
        BEGIN
            IF @ChangedAt >= @NewCheckInAt OR CAST(@NewCheckInAt AS date) >= CAST(@NewCheckOutAt AS date)
               OR (@NewCheckInAt = @OldIn AND @NewCheckOutAt = @OldOut)
                THROW 51046, 'Choose different future stay dates with at least one night.', 1;

            -- Preserve the booking's existing grace interval relative to check-in.
            SET @NewDeadline = DATEADD(SECOND, DATEDIFF(SECOND, @OldIn, @OldDeadline), @NewCheckInAt);
            IF @NewDeadline >= @NewCheckOutAt
                THROW 51047, 'The new stay must end after its recalculated no-show deadline.', 1;

            IF EXISTS (
                SELECT 1 FROM dbo.ServicePurchase AS s
                WHERE s.ReservationID = @ReservationID AND s.Status <> 'CANCELLED'
                  AND (s.ServiceAt < @NewCheckInAt OR s.ServiceAt >= @NewCheckOutAt)
            ) OR EXISTS (
                SELECT 1 FROM dbo.EquipmentAllocation AS e
                JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = e.ReservationRoomID
                WHERE rr.ReservationID = @ReservationID AND e.Status <> 'CANCELLED'
                  AND (e.StartAt < @NewCheckInAt OR e.EndAt > @NewCheckOutAt)
            )
                THROW 51048, 'Reschedule services or equipment lying outside the amended stay first.', 1;

            INSERT @Affected
            SELECT ReservationRoomID, RoomID FROM dbo.ReservationRoom WITH (UPDLOCK)
            WHERE ReservationID = @ReservationID;
        END
        ELSE
        BEGIN
            SET @NewCheckInAt = @OldIn;
            SET @NewCheckOutAt = @OldOut;
            SELECT @OldCategoryID = RequestedCategoryID, @OldRoomID = RoomID,
                   @Accessible = AccessibleRequired
            FROM dbo.ReservationRoom WITH (UPDLOCK)
            WHERE ReservationRoomID = @ReservationRoomID AND ReservationID = @ReservationID;
            IF @OldCategoryID IS NULL OR @NewCategoryID = @OldCategoryID
                THROW 51049, 'Select a room assignment in this booking and a different category.', 1;
            IF NOT EXISTS (
                SELECT 1 FROM dbo.Room AS ro
                WHERE ro.RoomID = @NewRoomID AND ro.HotelID = @HotelID
                  AND ro.CategoryID = @NewCategoryID AND ro.IsActive = 1
                  AND (@Accessible = 0 OR ro.IsAccessible = 1)
                  AND ro.MaxOccupancy >= (
                      SELECT COUNT(*) FROM dbo.RoomOccupant WHERE ReservationRoomID = @ReservationRoomID
                  )
            )
                THROW 51050, 'Replacement room must match hotel, category, accessibility and capacity.', 1;

            INSERT @Affected VALUES (@ReservationRoomID, @NewRoomID);
        END;

        SET @Start = CAST(@NewCheckInAt AS date);
        SET @End = CAST(@NewCheckOutAt AS date);
        IF DATEDIFF(DAY, @Start, @End) NOT BETWEEN 1 AND 366
            THROW 51051, 'Amendments are limited to stays of 1 to 366 nights.', 1;
        IF NOT EXISTS (SELECT 1 FROM @Affected)
           OR EXISTS (
               SELECT 1 FROM @Affected AS a
               JOIN dbo.vw_Member4_RoomCharges AS q ON q.ReservationRoomID = a.ReservationRoomID
               WHERE q.AllNightsComplete = 0
           )
            THROW 51052, 'Amendments require existing room assignments with complete nightly prices.', 1;
        IF EXISTS (
            SELECT 1 FROM dbo.ReservationDateChange AS dc
            WHERE dc.ReservationID = @ReservationID AND dc.ChangedAt >= @ChangedAt
        ) OR EXISTS (
            SELECT 1 FROM dbo.RoomCategoryChange AS cc
            JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = cc.ReservationRoomID
            WHERE rr.ReservationID = @ReservationID AND cc.ChangedAt >= @ChangedAt
        )
            THROW 51055, 'A new amendment must be later than the saved change history.', 1;

        -- Moving a stay earlier can change whether a room has an adult.
        IF EXISTS (
            SELECT 1 FROM @Affected AS a
            WHERE EXISTS (SELECT 1 FROM dbo.RoomOccupant AS ro WHERE ro.ReservationRoomID = a.ReservationRoomID)
              AND NOT EXISTS (
                  SELECT 1 FROM dbo.RoomOccupant AS ro
                  JOIN dbo.Guest AS g ON g.GuestID = ro.GuestID
                  WHERE ro.ReservationRoomID = a.ReservationRoomID
                    AND g.DateOfBirth <= DATEADD(YEAR, -18, @Start)
              )
        )
            THROW 51056, 'Each occupied room must still have an adult on the revised stay date.', 1;

        IF EXISTS (
            SELECT 1 FROM @Affected AS a WHERE a.RoomID IS NOT NULL
              AND dbo.fnRoomFree(a.RoomID, @NewCheckInAt, @NewCheckOutAt, a.ReservationRoomID) = 0
        )
            THROW 51053, 'A room is unavailable for the proposed stay.', 1;

        ;WITH Nights AS (
            SELECT @Start AS StayDate
            UNION ALL
            SELECT DATEADD(DAY,1,StayDate) FROM Nights WHERE DATEADD(DAY,1,StayDate) < @End
        )
        INSERT @NeedsQuote (ReservationRoomID, StayDate)
        SELECT a.ReservationRoomID, d.StayDate
        FROM @Affected AS a CROSS JOIN Nights AS d
        LEFT JOIN dbo.BookedNight AS n ON n.ReservationRoomID = a.ReservationRoomID AND n.StayDate = d.StayDate
        WHERE @IsDate = 0 OR n.ReservationRoomID IS NULL
        OPTION (MAXRECURSION 366);

        IF EXISTS (
            SELECT ReservationRoomID, StayDate FROM @NeedsQuote
            EXCEPT SELECT ReservationRoomID, StayDate FROM @Incoming
        ) OR EXISTS (
            SELECT ReservationRoomID, StayDate FROM @Incoming
            EXCEPT SELECT ReservationRoomID, StayDate FROM @NeedsQuote
        )
            THROW 51054, 'Provide exactly one approved price for every added or repriced room-night.', 1;

        -- Only validate new/repriced nights. Existing agreed prices are retained.
        -- Category changes use the replacement category, not the old assignment.
        IF EXISTS (
            SELECT 1
            FROM @Incoming AS q
            JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = q.ReservationRoomID
            LEFT JOIN dbo.RoomRate AS rt
              ON rt.HotelID = @HotelID
             AND rt.StayDate = q.StayDate
             AND rt.CategoryID = COALESCE(@NewCategoryID, rr.RequestedCategoryID)
            WHERE rt.RoomRateID IS NULL OR q.BaseRoomAmount <> rt.BaseNightlyRate
        )
            THROW 51057, 'Quoted base price must match the published room rate.', 1;

        SELECT @OldNet = SUM(n.BaseRoomAmount + n.OccupancyAmount - n.RoomDiscountAmount)
        FROM dbo.BookedNight AS n JOIN @Affected AS a ON a.ReservationRoomID = n.ReservationRoomID;

        IF @IsDate = 1
            UPDATE dbo.Reservation
            SET ScheduledCheckInAt = @NewCheckInAt, ScheduledCheckOutAt = @NewCheckOutAt,
                NoShowDeadlineAt = @NewDeadline
            WHERE ReservationID = @ReservationID;
        ELSE
            UPDATE dbo.ReservationRoom SET RequestedCategoryID = @NewCategoryID, RoomID = @NewRoomID
            WHERE ReservationRoomID = @ReservationRoomID;

        DELETE n
        FROM dbo.BookedNight AS n JOIN @Affected AS a ON a.ReservationRoomID = n.ReservationRoomID
        WHERE @IsDate = 0 OR n.StayDate < @Start OR n.StayDate >= @End;
        INSERT dbo.BookedNight (ReservationRoomID, StayDate, BaseRoomAmount, OccupancyAmount, RoomDiscountAmount)
        SELECT ReservationRoomID, StayDate, BaseRoomAmount, OccupancyAmount, RoomDiscountAmount FROM @Incoming;

        SELECT @NewNet = SUM(n.BaseRoomAmount + n.OccupancyAmount - n.RoomDiscountAmount)
        FROM dbo.BookedNight AS n JOIN @Affected AS a ON a.ReservationRoomID = n.ReservationRoomID;

        IF @IsDate = 1
            INSERT dbo.ReservationDateChange
                (ReservationID, ChangedAt, OldCheckInAt, OldCheckOutAt, NewCheckInAt,
                 NewCheckOutAt, OldNetRoomTotal, NewNetRoomTotal, Reason)
            VALUES (@ReservationID, @ChangedAt, @OldIn, @OldOut, @NewCheckInAt,
                    @NewCheckOutAt, @OldNet, @NewNet, NULLIF(TRIM(@Reason), N''));
        ELSE
            INSERT dbo.RoomCategoryChange
                (ReservationRoomID, ChangedAt, OldCategoryID, NewCategoryID, OldRoomID, NewRoomID,
                 OldNetRoomTotal, NewNetRoomTotal, Reason)
            VALUES (@ReservationRoomID, @ChangedAt, @OldCategoryID, @NewCategoryID, @OldRoomID, @NewRoomID,
                    @OldNet, @NewNet, NULLIF(TRIM(@Reason), N''));

        COMMIT TRANSACTION;
        SELECT @ReservationID AS ReservationID,
               CASE WHEN @IsDate = 1 THEN 'DATE' ELSE 'CATEGORY' END AS AmendmentType,
               @OldNet AS OldNetRoomTotal, @NewNet AS NewNetRoomTotal,
               @NewNet - @OldNet AS RoomPriceDifference;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
