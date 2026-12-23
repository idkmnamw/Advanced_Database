-- Member 4 | GSHG_Team: constraints and cancellation / no-show features
-- In VS Code select GSHG_Member4_Demo for testing, or GSHG_Team when integrating.
-- Requires the current shared schema, where dbo.BillLine accepts PENALTY.
-- Uses the selected database; this file does not create or replace the shared tables.
-- Design constraint: the shared CK_Cancellation already checks ChargeAmount >= 0.
-- Main assessed procedure: usp_CancelReservation. Main assessed trigger: trg_NoShow_Validate.
-- Supporting no-show procedure uses the same agreed prices and billing helper.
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
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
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
           OR r.Status NOT IN ('Pending','Confirmed','Cancelled')
           OR EXISTS (SELECT 1 FROM dbo.NoShow n WITH (UPDLOCK,HOLDLOCK) WHERE n.ReservationID = i.ReservationID)
    )
        THROW 51021, 'Invalid cancellation time/status, actual arrival, or conflicting no-show.', 1;
END;
GO

CREATE OR ALTER TRIGGER dbo.trg_NoShow_Validate
ON dbo.NoShow
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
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
           OR r.Status NOT IN ('Confirmed','Cancelled')
           OR EXISTS (SELECT 1 FROM dbo.Cancellation c WITH (UPDLOCK,HOLDLOCK) WHERE c.ReservationID = i.ReservationID)
    )
        THROW 51022, 'No-show requires a passed deadline, no actual arrival and no guest cancellation.', 1;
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

        INSERT dbo.Cancellation (ReservationID, CancelledAt, ChargeAmount, Reason)
        VALUES (@ReservationID, @CancelledAt, @Charge, @Reason);
        UPDATE dbo.Reservation SET Status = 'Cancelled' WHERE ReservationID = @ReservationID;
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
            @ActualCheckIn DATETIME2(0), @PlanID INT, @RoomCount INT,
            @PricedRooms INT, @CompleteRooms INT, @FirstNight DECIMAL(12,2),
            @StayTotal DECIMAL(12,2), @Basis VARCHAR(20), @Fraction DECIMAL(5,4),
            @Charge DECIMAL(12,2)=0;
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Status = Status, @Deadline = NoShowDeadlineAt, @PlanID = RatePlanID,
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
        SELECT @Basis=NoShowBasis,@Fraction=NoShowFraction
        FROM dbo.RatePlan WITH (HOLDLOCK) WHERE RatePlanID=@PlanID;

        IF @Basis<>'NONE'
        BEGIN
            SELECT @RoomCount=COUNT(*),@PricedRooms=COALESCE(SUM(FirstNightCount),0),
                   @CompleteRooms=COALESCE(SUM(AllNightsComplete),0),
                   @FirstNight=COALESCE(SUM(FirstNightAmount),0),@StayTotal=COALESCE(SUM(StayAmount),0)
            FROM dbo.vw_Member4_RoomCharges WITH (HOLDLOCK)
            WHERE ReservationID=@ReservationID;
            IF @RoomCount=0 THROW 51005,'No booked rooms were found for this penalty.',1;
            IF (@Basis='FIRST_NIGHT' AND @PricedRooms<>@RoomCount)
               OR (@Basis='FULL_STAY' AND @CompleteRooms<>@RoomCount)
                THROW 51006,'Agreed prices required by the rate plan are missing or outside the stay.',1;
            SET @Charge=ROUND(CASE WHEN @Basis='FIRST_NIGHT' THEN @FirstNight ELSE @StayTotal END * @Fraction,2);
        END;
        INSERT dbo.NoShow (ReservationID, RecordedAt, ChargeAmount, Notes)
        VALUES (@ReservationID, @RecordedAt, @Charge, @Notes);
        UPDATE dbo.Reservation SET Status = 'Cancelled' WHERE ReservationID = @ReservationID;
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

