-- Read-only check of the original sample data. Run the whole file.
USE [GSHG_Team];
GO
IF DB_NAME() <> N'GSHG_Team'
    THROW 51000, 'Select GSHG_Team or run the build file first.', 1;
IF NOT EXISTS (
    SELECT 1
    FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID(N'dbo.BillLine', N'U')
      AND name = N'CK_BillLine'
      AND is_disabled = 0 AND is_not_trusted = 0
      AND definition LIKE N'%''PENALTY''%'
      AND definition NOT LIKE N'%''CANCELLATION''%'
      AND definition NOT LIKE N'%''NOSHOW''%'
)
    THROW 51002, 'The PENALTY build is missing. Run 01_build.sql on a fresh database first.', 1;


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
), ExpectedPenalties AS (
    SELECT ReservationID, CONCAT('CANCELLATION:', ReservationID) AS PostingKey, ChargeAmount
    FROM dbo.Cancellation WHERE ChargeAmount > 0
    UNION ALL
    SELECT ReservationID, CONCAT('NOSHOW:', ReservationID), ChargeAmount
    FROM dbo.NoShow WHERE ChargeAmount > 0
), PostedPenalties AS (
    SELECT b.ReservationID, l.PostingKey, l.Quantity * l.UnitAmount AS PostedAmount
    FROM dbo.Bill b JOIN dbo.BillLine l ON l.BillID = b.BillID
    WHERE l.LineType = 'PENALTY'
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
    UNION ALL
    SELECT N'Cumulative refunds do not exceed the original payment', COUNT_BIG(*)
    FROM (
        SELECT p.PaymentID
        FROM dbo.Payment p JOIN dbo.Payment r ON r.OriginalPaymentID = p.PaymentID
        WHERE p.TransactionType = 'PAYMENT' AND r.TransactionType = 'REFUND'
        GROUP BY p.PaymentID, p.Amount
        HAVING SUM(r.Amount) > p.Amount
    ) AS ExcessRefunds
    UNION ALL
    SELECT N'One matching PENALTY per positive event and no unmatched penalty lines', COUNT_BIG(*)
    FROM ExpectedPenalties e
    FULL OUTER JOIN PostedPenalties p
      ON p.ReservationID = e.ReservationID AND p.PostingKey = e.PostingKey
    WHERE e.PostingKey IS NULL OR p.PostingKey IS NULL OR e.ChargeAmount <> p.PostedAmount
    UNION ALL
    SELECT N'Room lines use booked gross charges before separate discounts', COUNT_BIG(*)
    FROM (
        SELECT b.ReservationID, SUM(l.Quantity * l.UnitAmount) AS RoomTotal
        FROM dbo.Bill b JOIN dbo.BillLine l ON l.BillID = b.BillID
        WHERE l.LineType = 'ROOM'
        GROUP BY b.ReservationID
    ) AS PostedRooms
    LEFT JOIN (
        SELECT rr.ReservationID, SUM(n.BaseRoomAmount + n.OccupancyAmount) AS GrossTotal
        FROM dbo.ReservationRoom rr
        JOIN dbo.BookedNight n ON n.ReservationRoomID = rr.ReservationRoomID
        GROUP BY rr.ReservationID
    ) AS BookedRooms ON BookedRooms.ReservationID = PostedRooms.ReservationID
    WHERE BookedRooms.GrossTotal IS NULL OR PostedRooms.RoomTotal <> BookedRooms.GrossTotal
)
SELECT CheckName, Issues, CASE WHEN Issues = 0 THEN 'PASS' ELSE 'CHECK' END AS Result
FROM Checks;

-- Expected outcomes on untouched seed data. This check makes no writes.
IF OBJECT_ID(N'dbo.fnRoomFree', N'FN') IS NULL
BEGIN
    PRINT 'CHECK: Run 02_room_availability.sql, then rerun these checks.';
    RETURN;
END;
-- Compile the calls after checking that the function exists.
EXEC sys.sp_executesql N'
SELECT c.TestCase, c.ExpectedFree, a.ActualFree,
       CASE WHEN a.ActualFree = c.ExpectedFree THEN ''PASS'' ELSE ''CHECK'' END AS Result
FROM (VALUES
    (1, N''Existing booking blocks room'', 101, ''2027-01-26T15:00:00'', ''2027-01-28T11:00:00'', NULL, 0),
    (2, N''Exclude the current assignment'', 101, ''2027-01-26T15:00:00'', ''2027-01-28T11:00:00'', 81, 1),
    (3, N''Back-to-back bookings do not overlap'', 101, ''2027-01-24T11:00:00'', ''2027-01-26T15:00:00'', NULL, 1),
    (4, N''In-progress maintenance blocks past expected end'', 103, ''2027-01-20T15:00:00'', ''2027-01-21T11:00:00'', NULL, 0),
    (5, N''Planned maintenance blocks within scheduled window'', 204, ''2027-01-25T15:00:00'', ''2027-01-26T11:00:00'', NULL, 0),
    (6, N''Invalid time range rejected'', 101, ''2027-01-22T15:00:00'', ''2027-01-22T15:00:00'', NULL, 0)
) AS c(SortOrder, TestCase, RoomID, StartAt, EndAt, ExcludeID, ExpectedFree)
CROSS APPLY (VALUES (dbo.fnRoomFree(c.RoomID, c.StartAt, c.EndAt, c.ExcludeID))) AS a(ActualFree)
ORDER BY c.SortOrder;';
