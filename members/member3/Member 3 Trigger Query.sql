USE GSHG_Team;
GO

CREATE OR ALTER TRIGGER dbo.TR_ValidateServicePurchase
ON dbo.ServicePurchase
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF EXISTS
    (
        SELECT 1
        FROM inserted AS i
        INNER JOIN dbo.Reservation AS r
            ON i.ReservationID = r.ReservationID
        INNER JOIN dbo.HotelService AS hs
            ON i.HotelServiceID = hs.HotelServiceID
        WHERE r.HotelID <> hs.HotelID
    )
    BEGIN
        THROW 52010,
        'Service purchase rejected: the service must belong to the same hotel as the reservation.',
        1;
    END;
END;
GO

--Verify Trigger Exists--
SELECT name AS TriggerName,
       is_disabled AS IsDisabled
FROM sys.triggers
WHERE parent_id = OBJECT_ID('dbo.ServicePurchase');

--Test Valid Isert--
BEGIN TRANSACTION;

INSERT INTO dbo.ServicePurchase
(
    ReservationID,
    HotelServiceID,
    PurchasedAt,
    ServiceAt,
    Quantity,
    UnitPriceCharged,
    Status
)
VALUES
(
    6,
    22,
    '2027-01-07T10:00:00',
    '2027-01-26T16:00:00',
    1,
    20.00,
    'BOOKED'
);

SELECT *
FROM dbo.ServicePurchase
WHERE ServicePurchaseID = SCOPE_IDENTITY();

ROLLBACK TRANSACTION;

--Test Invalid Insert--
BEGIN TRY
    BEGIN TRANSACTION;

    INSERT INTO dbo.ServicePurchase
    (
        ReservationID,
        HotelServiceID,
        PurchasedAt,
        ServiceAt,
        Quantity,
        UnitPriceCharged,
        Status
    )
    VALUES
    (
        6,
        11,
        '2027-01-07T10:00:00',
        '2027-01-26T08:00:00',
        2,
        25.00,
        'BOOKED'
    );

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;

    SELECT ERROR_NUMBER() AS ErrorNumber,
           ERROR_MESSAGE() AS ErrorMessage;
END CATCH;

--Test Invalid UPDATE--
BEGIN TRY
    BEGIN TRANSACTION;

    UPDATE dbo.ServicePurchase
    SET HotelServiceID = 21
    WHERE ServicePurchaseID = 1;

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;

    SELECT ERROR_NUMBER() AS ErrorNumber,
           ERROR_MESSAGE() AS ErrorMessage;
END CATCH;

SELECT COUNT(*) AS TotalServicePurchases
FROM dbo.ServicePurchase;