USE GSHG_Team;
GO

SELECT *
FROM dbo.ServicePurchase
WHERE PurchasedAt > ServiceAt;

--Create the Contraint--
IF NOT EXISTS
(
    SELECT 1
    FROM sys.check_constraints
    WHERE name = 'CK_ServicePurchase_ValidDates'
      AND parent_object_id = OBJECT_ID('dbo.ServicePurchase')
)
BEGIN
    ALTER TABLE dbo.ServicePurchase
    WITH CHECK ADD CONSTRAINT CK_ServicePurchase_ValidDates
    CHECK (PurchasedAt <= ServiceAt);
END;

--Verify the constraint exists--
SELECT name AS ConstraintName,
       definition AS ConstraintDefinition
FROM sys.check_constraints
WHERE parent_object_id = OBJECT_ID('dbo.ServicePurchase');

--Test valid data--
BEGIN TRANSACTION;

UPDATE dbo.ServicePurchase
SET PurchasedAt = '2027-01-01T09:00:00'
WHERE ServicePurchaseID = 1;

SELECT ServicePurchaseID, PurchasedAt, ServiceAt
FROM dbo.ServicePurchase
WHERE ServicePurchaseID = 1;

ROLLBACK TRANSACTION;

--Test Invalid Data--
BEGIN TRY
    BEGIN TRANSACTION;

    UPDATE dbo.ServicePurchase
    SET PurchasedAt = '2027-01-05T10:00:00'
    WHERE ServicePurchaseID = 1;

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0
        ROLLBACK TRANSACTION;

    SELECT ERROR_NUMBER() AS ErrorNumber,
           ERROR_MESSAGE() AS ErrorMessage;
END CATCH;