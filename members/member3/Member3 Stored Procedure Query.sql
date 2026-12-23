USE GSHG_Team;
GO

CREATE OR ALTER PROCEDURE dbo.SP_AddServicePurchase
    @ReservationID INT,
    @HotelServiceID INT,
    @Quantity SMALLINT,
    @PurchasedAt DATETIME2(0),
    @ServiceAt DATETIME2(0)
AS
BEGIN
    SET NOCOUNT ON;

    -- Validate quantity
    IF @Quantity IS NULL OR @Quantity <= 0
        THROW 52001, 'Quantity must be greater than zero.', 1;

    -- Validate purchase and service dates
    IF @PurchasedAt IS NULL
       OR @ServiceAt IS NULL
       OR @PurchasedAt > @ServiceAt
        THROW 52002, 'Invalid service purchase dates.', 1;

    -- Insert the purchase using the hotel's current service price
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
    SELECT
        r.ReservationID,
        hs.HotelServiceID,
        @PurchasedAt,
        @ServiceAt,
        @Quantity,
        hs.UnitPrice,
        'BOOKED'
    FROM dbo.Reservation AS r
    INNER JOIN dbo.HotelService AS hs
        ON hs.HotelID = r.HotelID
    WHERE r.ReservationID = @ReservationID
      AND hs.HotelServiceID = @HotelServiceID
      AND hs.IsAvailable = 1
      AND r.Status IN ('Pending', 'Confirmed', 'Checked In')
      AND @PurchasedAt >= r.BookedAt;

    -- Reject if the reservation or service is invalid
    IF @@ROWCOUNT = 0
        THROW 52003,
        'Invalid reservation, hotel service, availability or booking date.', 1;

    -- Display the newly created service purchase
    DECLARE @NewID INT = CONVERT(INT, SCOPE_IDENTITY());

    SELECT *,
           Quantity * UnitPriceCharged AS CalculatedCharge
    FROM dbo.ServicePurchase
    WHERE ServicePurchaseID = @NewID;
END;
GO

--Test successful service purchase--
BEGIN TRANSACTION;

EXEC dbo.SP_AddServicePurchase
    @ReservationID = 6,
    @HotelServiceID = 22,
    @Quantity = 1,
    @PurchasedAt = '2027-01-07T10:00:00',
    @ServiceAt = '2027-01-26T16:00:00';

ROLLBACK TRANSACTION;


-- Test invalid hotel service
BEGIN TRY
    BEGIN TRANSACTION;

    EXEC dbo.SP_AddServicePurchase
        @ReservationID = 6,
        @HotelServiceID = 11,
        @Quantity = 2,
        @PurchasedAt = '2027-01-07T10:00:00',
        @ServiceAt = '2027-01-26T08:00:00';

    ROLLBACK TRANSACTION;
    SELECT 'FAIL: Invalid hotel service accepted' AS TestResult;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;

    SELECT ERROR_NUMBER() AS ErrorNumber,
           ERROR_MESSAGE() AS ErrorMessage;
END CATCH;
GO

-- Test invalid quantity
BEGIN TRY
    BEGIN TRANSACTION;

    EXEC dbo.SP_AddServicePurchase
        @ReservationID = 6,
        @HotelServiceID = 22,
        @Quantity = 0,
        @PurchasedAt = '2027-01-07T10:00:00',
        @ServiceAt = '2027-01-26T16:00:00';

    ROLLBACK TRANSACTION;
    SELECT 'FAIL: Invalid quantity accepted' AS TestResult;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;

    SELECT ERROR_NUMBER() AS ErrorNumber,
           ERROR_MESSAGE() AS ErrorMessage;
END CATCH;
GO