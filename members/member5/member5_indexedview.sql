-- Member 5 optimisation: indexed view of monthly payment totals.
USE GSHG_Team;
GO
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;   -- clears a cancelled run
GO
SET ANSI_NULLS, ANSI_PADDING, ANSI_WARNINGS, ARITHABORT, CONCAT_NULL_YIELDS_NULL, QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;
GO
CREATE OR ALTER VIEW dbo.vw_M5_PaymentMonthly
WITH SCHEMABINDING
AS
SELECT r.HotelID, p.PaymentMethod, p.TransactionType,
       DATEFROMPARTS(YEAR(p.TransactionAt), MONTH(p.TransactionAt), 1) AS PaymentMonth,
       SUM(p.Amount) AS TotalAmount,
       COUNT_BIG(*)  AS TransactionCount
FROM dbo.Payment AS p
JOIN dbo.Bill AS b ON b.BillID = p.BillID
JOIN dbo.Reservation AS r ON r.ReservationID = b.ReservationID
GROUP BY r.HotelID, p.PaymentMethod, p.TransactionType,
         DATEFROMPARTS(YEAR(p.TransactionAt), MONTH(p.TransactionAt), 1);
GO
-- ALTER VIEW drops the index, so this runs every time.
CREATE UNIQUE CLUSTERED INDEX UCX_M5_PaymentMonthly
ON dbo.vw_M5_PaymentMonthly (HotelID, PaymentMethod, TransactionType, PaymentMonth);
GO

-- Comparison test. Everything from here is rolled back at the end.
BEGIN TRANSACTION;

-- Skip the refund check for the test rows; ROLLBACK turns it back on.
IF OBJECT_ID(N'dbo.tr_M5_Payment_ValidateRefund', N'TR') IS NOT NULL
    DISABLE TRIGGER dbo.tr_M5_Payment_ValidateRefund ON dbo.Payment;

INSERT dbo.Payment (BillID, TransactionAt, TransactionType, Amount, PaymentMethod)
SELECT TOP (50000) b.BillID,
       DATEADD(DAY, ABS(CHECKSUM(NEWID())) % 365, CAST('2030-01-01' AS DATETIME2(0))),
       'PAYMENT', 10, 'CASH'
FROM dbo.Bill AS b
CROSS JOIN sys.all_objects AS a
CROSS JOIN sys.all_objects AS c;

SET STATISTICS IO, TIME ON;

PRINT '--- Base tables ---';
SELECT r.HotelID, p.PaymentMethod, p.TransactionType, SUM(p.Amount) AS TotalAmount
FROM dbo.Payment AS p
JOIN dbo.Bill AS b ON b.BillID = p.BillID
JOIN dbo.Reservation AS r ON r.ReservationID = b.ReservationID
WHERE p.TransactionAt >= '2030-03-01' AND p.TransactionAt < '2030-04-01'
GROUP BY r.HotelID, p.PaymentMethod, p.TransactionType
ORDER BY r.HotelID, p.PaymentMethod
OPTION (EXPAND VIEWS);   -- stops SQL Server from using the indexed view

PRINT '--- Indexed view ---';
SELECT HotelID, PaymentMethod, TransactionType, TotalAmount
FROM dbo.vw_M5_PaymentMonthly WITH (NOEXPAND)
WHERE PaymentMonth = '2030-03-01'
ORDER BY HotelID, PaymentMethod;

SET STATISTICS IO, TIME OFF;

ROLLBACK TRANSACTION;
GO