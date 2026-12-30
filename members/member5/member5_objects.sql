-- Member 5: constraint, trigger, function, stored procedure.
-- Run after 01_build.sql.
USE GSHG_Team;
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- 1. CONSTRAINT: every non-cash transaction needs a reference number.
IF OBJECT_ID(N'dbo.CK_M5_Payment_Reference', N'C') IS NULL
    ALTER TABLE dbo.Payment WITH CHECK ADD CONSTRAINT CK_M5_Payment_Reference
    CHECK (PaymentMethod = 'CASH' OR LEN(LTRIM(RTRIM(ISNULL(ReferenceNo, N'')))) > 0);
GO

-- 2. TRIGGER: refunds must match a payment on the same bill and not exceed it.
CREATE OR ALTER TRIGGER dbo.tr_M5_Payment_ValidateRefund
ON dbo.Payment
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Affected TABLE (PaymentID INT PRIMARY KEY);
    INSERT @Affected (PaymentID)
    SELECT COALESCE(OriginalPaymentID, PaymentID) FROM inserted
    UNION
    SELECT COALESCE(OriginalPaymentID, PaymentID) FROM deleted;

    -- Lock the original payments so two refunds cannot both pass at once.
    DECLARE @Locked INT;
    SELECT @Locked = COUNT(*)
    FROM dbo.Payment WITH (UPDLOCK, HOLDLOCK)
    WHERE PaymentID IN (SELECT PaymentID FROM @Affected);

    IF EXISTS (
        SELECT 1
        FROM dbo.Payment AS rf
        JOIN dbo.Payment AS op ON op.PaymentID = rf.OriginalPaymentID
        WHERE op.PaymentID IN (SELECT PaymentID FROM @Affected)
          AND (op.TransactionType <> 'PAYMENT'
               OR op.BillID <> rf.BillID
               OR rf.TransactionAt < op.TransactionAt))
        THROW 55001, 'A refund must follow a payment on the same bill.', 1;

    IF EXISTS (
        SELECT 1
        FROM dbo.Payment AS op
        JOIN dbo.Payment AS rf WITH (READCOMMITTEDLOCK)
          ON rf.OriginalPaymentID = op.PaymentID
        WHERE op.PaymentID IN (SELECT PaymentID FROM @Affected)
        GROUP BY op.PaymentID, op.Amount
        HAVING SUM(rf.Amount) > op.Amount)
        THROW 55002, 'Total refunds cannot exceed the original payment.', 1;
END;
GO

-- 3. FUNCTION (T-SQL feature): one row of bill figures for a reservation.
CREATE OR ALTER FUNCTION dbo.fnBillBalance (@ReservationID INT)
RETURNS TABLE
AS
RETURN
    SELECT r.ReservationID, b.BillID, b.FinalisedAt,
           ISNULL(l.RoomCharges, 0)      AS RoomCharges,
           ISNULL(l.ServiceCharges, 0)   AS ServiceCharges,
           ISNULL(l.EquipmentCharges, 0) AS EquipmentCharges,
           ISNULL(l.OtherCharges, 0)     AS OtherCharges,
           ISNULL(l.Penalties, 0)        AS Penalties,
           ISNULL(l.Discounts, 0)        AS Discounts,
           ISNULL(l.BillTotal, 0)        AS BillTotal,
           ISNULL(p.Payments, 0)         AS Payments,
           ISNULL(p.Refunds, 0)          AS Refunds,
           ISNULL(l.BillTotal, 0) - ISNULL(p.Payments, 0)
               + ISNULL(p.Refunds, 0)    AS Outstanding
    FROM dbo.Reservation AS r
    LEFT JOIN dbo.Bill AS b ON b.ReservationID = r.ReservationID
    OUTER APPLY (
        SELECT SUM(CASE WHEN LineType = 'ROOM' THEN Quantity * UnitAmount END) AS RoomCharges,
               SUM(CASE WHEN LineType = 'SERVICE' THEN Quantity * UnitAmount END) AS ServiceCharges,
               SUM(CASE WHEN LineType = 'EQUIPMENT' THEN Quantity * UnitAmount END) AS EquipmentCharges,
               SUM(CASE WHEN LineType = 'OTHER' THEN Quantity * UnitAmount END) AS OtherCharges,
               SUM(CASE WHEN LineType = 'PENALTY' THEN Quantity * UnitAmount END) AS Penalties,
               SUM(CASE WHEN LineType = 'DISCOUNT' THEN Quantity * UnitAmount END) AS Discounts,
               SUM(Quantity * UnitAmount) AS BillTotal
        FROM dbo.BillLine WHERE BillID = b.BillID) AS l
    OUTER APPLY (
        SELECT SUM(CASE WHEN TransactionType = 'PAYMENT' THEN Amount END) AS Payments,
               SUM(CASE WHEN TransactionType = 'REFUND' THEN Amount END) AS Refunds
        FROM dbo.Payment WHERE BillID = b.BillID) AS p
    WHERE r.ReservationID = @ReservationID;
GO

-- 4. STORED PROCEDURE: post charges once and finalise a checked-out bill.
CREATE OR ALTER PROCEDURE dbo.usp_FinaliseBill
    @ReservationID INT,
    @At DATETIME2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @At = ISNULL(@At, SYSDATETIME());

    BEGIN TRANSACTION;

    IF NOT EXISTS (SELECT 1 FROM dbo.Reservation WITH (UPDLOCK, HOLDLOCK)
                   WHERE ReservationID = @ReservationID AND Status = 'Checked Out')
        THROW 55010, 'Only a checked-out reservation can be finalised.', 1;

    DECLARE @BillID INT, @FinalisedAt DATETIME2(0);
    SELECT @BillID = BillID, @FinalisedAt = FinalisedAt
    FROM dbo.Bill WITH (UPDLOCK, HOLDLOCK)
    WHERE ReservationID = @ReservationID;

    IF @FinalisedAt IS NOT NULL
        THROW 55011, 'This bill is already finalised.', 1;

    IF @BillID IS NULL
    BEGIN
        INSERT dbo.Bill (ReservationID, CreatedAt) VALUES (@ReservationID, @At);
        SET @BillID = SCOPE_IDENTITY();
    END;

    ;WITH Charges AS (
        SELECT CAST('ROOM' AS VARCHAR(20)) AS LineType,
               CAST(N'Room charge' AS NVARCHAR(250)) AS Description,
               CAST(CONCAT('ROOM:', rr.ReservationRoomID) AS VARCHAR(100)) AS PostingKey,
               CAST(1 AS DECIMAL(10,2)) AS Quantity,
               CAST(SUM(n.BaseRoomAmount + n.OccupancyAmount) AS DECIMAL(12,2)) AS UnitAmount
        FROM dbo.ReservationRoom AS rr
        JOIN dbo.BookedNight AS n ON n.ReservationRoomID = rr.ReservationRoomID
        WHERE rr.ReservationID = @ReservationID
        GROUP BY rr.ReservationRoomID
        UNION ALL
        SELECT 'DISCOUNT', N'Room discount', CONCAT('DISC:', rr.ReservationRoomID),
               1, -SUM(n.RoomDiscountAmount)
        FROM dbo.ReservationRoom AS rr
        JOIN dbo.BookedNight AS n ON n.ReservationRoomID = rr.ReservationRoomID
        WHERE rr.ReservationID = @ReservationID
        GROUP BY rr.ReservationRoomID
        HAVING SUM(n.RoomDiscountAmount) > 0
        UNION ALL
        SELECT 'SERVICE', s.ServiceName, CONCAT('SERVICE:', sp.ServicePurchaseID),
               sp.Quantity, sp.UnitPriceCharged
        FROM dbo.ServicePurchase AS sp
        JOIN dbo.HotelService AS hs ON hs.HotelServiceID = sp.HotelServiceID
        JOIN dbo.Service AS s ON s.ServiceID = hs.ServiceID
        WHERE sp.ReservationID = @ReservationID AND sp.Status <> 'CANCELLED'
        UNION ALL
        -- Quantity = units x nights (at least one night).
        SELECT 'EQUIPMENT', he.EquipmentName, CONCAT('EQUIP:', a.EquipmentAllocationID),
               a.Quantity * CASE WHEN DATEDIFF(DAY, a.StartAt, a.EndAt) < 1 THEN 1
                                 ELSE DATEDIFF(DAY, a.StartAt, a.EndAt) END,
               a.NightlyUnitPriceCharged
        FROM dbo.EquipmentAllocation AS a
        JOIN dbo.ReservationRoom AS rr ON rr.ReservationRoomID = a.ReservationRoomID
        JOIN dbo.HotelEquipment AS he ON he.HotelEquipmentID = a.HotelEquipmentID
        WHERE rr.ReservationID = @ReservationID AND a.Status <> 'CANCELLED'
    )
    INSERT dbo.BillLine (BillID, LineType, Description, PostingKey, Quantity, UnitAmount, PostedAt)
    SELECT @BillID, c.LineType, c.Description, c.PostingKey, c.Quantity, c.UnitAmount, @At
    FROM Charges AS c
    WHERE NOT EXISTS (SELECT 1 FROM dbo.BillLine AS x
                      WHERE x.BillID = @BillID AND x.PostingKey = c.PostingKey);

    UPDATE dbo.Bill SET FinalisedAt = @At WHERE BillID = @BillID;

    COMMIT TRANSACTION;

    SELECT * FROM dbo.fnBillBalance(@ReservationID);
END;
GO