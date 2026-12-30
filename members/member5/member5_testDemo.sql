USE GSHG_Team;
GO
-- 1. Procedure: expect a bill total of 1130.00
BEGIN TRANSACTION;
UPDATE dbo.Reservation
SET Status = 'Checked Out',
    ActualCheckInAt = '2027-01-26T15:00:00',
    ActualCheckOutAt = '2027-01-28T11:00:00'
WHERE ReservationID = 8;
EXEC dbo.usp_FinaliseBill @ReservationID = 8, @At = '2027-01-28T11:05:00';
ROLLBACK TRANSACTION;
GO
-- 2. Procedure: already finalised, expect error 55011
EXEC dbo.usp_FinaliseBill @ReservationID = 1;
GO
-- 3. Constraint: card payment with no reference, expect CK_M5_Payment_Reference
INSERT dbo.Payment (BillID, TransactionAt, TransactionType, Amount, PaymentMethod)
VALUES (2, '2027-01-07T10:00:00', 'PAYMENT', 10, 'CARD');
GO
-- 4. Trigger: refunds would exceed the payment of 300, expect error 55002
INSERT dbo.Payment (BillID, TransactionAt, TransactionType, Amount,
                    PaymentMethod, ReferenceNo, OriginalPaymentID)
VALUES (2, '2027-01-07T10:00:00', 'REFUND', 260, 'CARD', N'TEST-1', 2);
GO