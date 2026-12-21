-- Read-only check of the original sample data. Run the whole file.
USE [GSHG_Shared_v2];
GO
IF DB_NAME() <> N'GSHG_Shared_v2'
    THROW 51000, 'Select GSHG_Shared_v2 or run the build file first.', 1;

SELECT DB_NAME() AS DatabaseName, COUNT(*) AS TableCount, 23 AS Expected,
       CASE WHEN COUNT(*)=23 THEN 'PASS' ELSE 'CHECK' END AS Result
FROM sys.tables WHERE is_ms_shipped=0;

SELECT COUNT(*) AS ForeignKeyCount, 33 AS Expected,
       CASE WHEN COUNT(*)=33 AND SUM(CONVERT(int,is_disabled)+CONVERT(int,is_not_trusted))=0
            THEN 'PASS' ELSE 'CHECK' END AS Result
FROM sys.foreign_keys;

WITH Expected AS (
    SELECT * FROM (VALUES
        (N'Hotel', 4),
        (N'RoomCategory', 4),
        (N'Room', 24),
        (N'RatePlan', 3),
        (N'RoomRate', 7280),
        (N'Guest', 30),
        (N'Reservation', 71),
        (N'ReservationRoom', 79),
        (N'RoomOccupant', 133),
        (N'BookedNight', 181),
        (N'Service', 5),
        (N'HotelService', 20),
        (N'ServicePurchase', 26),
        (N'HotelEquipment', 8),
        (N'EquipmentAllocation', 5),
        (N'ReservationDateChange', 9),
        (N'RoomCategoryChange', 5),
        (N'Cancellation', 13),
        (N'NoShow', 4),
        (N'Bill', 50),
        (N'BillLine', 82),
        (N'Payment', 52),
        (N'RoomMaintenance', 8)
    ) AS SeedCounts(TableName, ExpectedRows)
), Actual AS (
    SELECT t.name AS TableName, SUM(p.rows) AS ActualRows
    FROM sys.tables t JOIN sys.partitions p ON p.object_id=t.object_id
    WHERE t.schema_id=SCHEMA_ID(N'dbo') AND p.index_id IN (0,1)
    GROUP BY t.name
)
SELECT e.TableName,e.ExpectedRows,a.ActualRows,
       CASE WHEN a.ActualRows=e.ExpectedRows THEN 'PASS' ELSE 'CHECK' END AS Result
FROM Expected e LEFT JOIN Actual a ON a.TableName=e.TableName
ORDER BY e.TableName;

-- Read-only checks of the fixture. Zero issues means the current data passes;
-- these checks do not enforce the rules for future writes.
;WITH ActiveRooms AS (
    SELECT rr.ReservationID, rr.RoomID,
           COALESCE(r.ActualCheckInAt, r.ScheduledCheckInAt) AS StartAt,
           r.ScheduledCheckOutAt AS EndAt
    FROM dbo.ReservationRoom rr
    JOIN dbo.Reservation r ON r.ReservationID = rr.ReservationID
    WHERE rr.RoomID IS NOT NULL
      AND r.Status IN ('Pending', 'Confirmed', 'Checked In')
), Checks AS (
    SELECT N'Assigned room matches hotel, category and accessibility' AS CheckName, COUNT_BIG(*) AS Issues
    FROM dbo.ReservationRoom rr
    JOIN dbo.Reservation r ON r.ReservationID = rr.ReservationID
    JOIN dbo.Room rm ON rm.RoomID = rr.RoomID
    WHERE rm.HotelID <> r.HotelID OR rm.CategoryID <> rr.RequestedCategoryID
       OR (rr.AccessibleRequired = 1 AND rm.IsAccessible = 0)
       OR (r.Status IN ('Pending', 'Confirmed', 'Checked In') AND rm.IsActive = 0)
    UNION ALL
    SELECT N'No overlapping active room assignments', COUNT_BIG(*)
    FROM ActiveRooms a JOIN ActiveRooms b
      ON a.RoomID = b.RoomID AND a.ReservationID < b.ReservationID
     AND a.StartAt < b.EndAt AND b.StartAt < a.EndAt
    UNION ALL
    SELECT N'No active assignments overlapping planned or in-progress maintenance', COUNT_BIG(*)
    FROM ActiveRooms a JOIN dbo.RoomMaintenance m ON m.RoomID = a.RoomID
    WHERE m.StartAt < a.EndAt
      AND (m.Status = 'IN_PROGRESS' OR (m.Status = 'PLANNED' AND a.StartAt < m.ExpectedEndAt))
    UNION ALL
    SELECT N'No reservation has both a cancellation and a no-show', COUNT_BIG(*)
    FROM dbo.Cancellation c JOIN dbo.NoShow n ON n.ReservationID = c.ReservationID
    UNION ALL
    SELECT N'Purchased service belongs to the booking hotel', COUNT_BIG(*)
    FROM dbo.ServicePurchase sp
    JOIN dbo.HotelService hs ON hs.HotelServiceID = sp.HotelServiceID
    JOIN dbo.Reservation r ON r.ReservationID = sp.ReservationID
    WHERE hs.HotelID <> r.HotelID
    UNION ALL
    SELECT N'Refund references a payment on the same bill', COUNT_BIG(*)
    FROM dbo.Payment refund
    LEFT JOIN dbo.Payment original ON original.PaymentID = refund.OriginalPaymentID
    WHERE refund.TransactionType = 'REFUND'
      AND (original.PaymentID IS NULL OR original.TransactionType <> 'PAYMENT'
           OR original.BillID <> refund.BillID)
)
SELECT CheckName, Issues, CASE WHEN Issues = 0 THEN 'PASS' ELSE 'CHECK' END AS Result
FROM Checks;
