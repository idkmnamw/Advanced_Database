-- Advanced Database Systems: GSHG - Member 3

USE [GSHG_Team];
GO

-- Q1: Regular nightly and 10% promotional rates for Deluxe rooms
-- Change @HotelID to 1 (Kuala Lumpur), 2 (Penang), 3 (Bangkok), or 4 (Singapore).
DECLARE @HotelID INT = 1;

SELECT h.HotelName,
       rc.CategoryName,
       rr.StayDate,
       rr.BaseNightlyRate AS RegularNightlyRate,
       CAST(rr.BaseNightlyRate * 0.90 AS DECIMAL(12,2)) AS PromotionalNightlyRate
FROM dbo.RoomRate AS rr
INNER JOIN dbo.Hotel AS h ON h.HotelID = rr.HotelID
INNER JOIN dbo.RoomCategory AS rc ON rc.CategoryID = rr.CategoryID
WHERE rr.HotelID = @HotelID
  AND rc.CategoryName = N'Deluxe'
ORDER BY rr.StayDate;
GO

-- Q2: Optional services selected for a specified reservation.
-- Exclude cancelled purchases; use actual agreed unit price, not list price.
DECLARE @ReservationID INT = 1;

SELECT sp.ReservationID,
       s.ServiceName,
       sp.Quantity,
       s.ChargingBasis,
       sp.UnitPriceCharged,
       CAST(sp.Quantity * sp.UnitPriceCharged AS DECIMAL(19,2)) AS CalculatedCharge
FROM dbo.ServicePurchase AS sp
INNER JOIN dbo.HotelService AS hs ON hs.HotelServiceID = sp.HotelServiceID
INNER JOIN dbo.Service AS s ON s.ServiceID = hs.ServiceID
WHERE sp.ReservationID = @ReservationID
  AND sp.Status <> 'CANCELLED'
ORDER BY sp.ServicePurchaseID;
GO

-- Q3: Optional services never purchased at any hotel.
-- "Never purchased" means no purchase record has ever existed.
SELECT s.ServiceID,
       s.ServiceName,
       s.ServiceType,
       s.ChargingBasis
FROM dbo.Service AS s
WHERE NOT EXISTS (
    SELECT 1
    FROM dbo.HotelService AS hs
    INNER JOIN dbo.ServicePurchase AS sp ON sp.HotelServiceID = hs.HotelServiceID
    WHERE hs.ServiceID = s.ServiceID
)
ORDER BY s.ServiceID;
GO

-- Q4: Total value of breakfast packages sold by each hotel in January 2027.
-- Use PurchasedAt (sale date), count BOOKED and DELIVERED, exclude CANCELLED.
-- LEFT JOIN returns all hotels, including hotels with no breakfast sales.
DECLARE @MonthStart DATE = '20270101';
DECLARE @MonthEnd DATE = DATEADD(MONTH, 1, @MonthStart);

;WITH BreakfastSales AS (
    SELECT hs.HotelID,
           SUM(CAST(sp.Quantity AS INT)) AS PackagesSold,
           SUM(sp.Quantity * sp.UnitPriceCharged) AS BreakfastSalesValue
    FROM dbo.ServicePurchase AS sp
    INNER JOIN dbo.HotelService AS hs ON hs.HotelServiceID = sp.HotelServiceID
    INNER JOIN dbo.Service AS s ON s.ServiceID = hs.ServiceID
    WHERE s.ServiceType = 'BREAKFAST'
      AND sp.PurchasedAt >= @MonthStart
      AND sp.PurchasedAt < @MonthEnd
      AND sp.Status <> 'CANCELLED'
    GROUP BY hs.HotelID
)
SELECT h.HotelID,
       h.HotelName,
       COALESCE(bs.PackagesSold, 0) AS PackagesSold,
       COALESCE(bs.BreakfastSalesValue, 0.00) AS TotalBreakfastSales
FROM dbo.Hotel AS h
LEFT JOIN BreakfastSales AS bs ON bs.HotelID = h.HotelID
ORDER BY h.HotelID;
GO

-- Q5: Optional-service revenue by hotel and service type
-- Optimization strategy: Early aggregation before joins
-- Revenue includes delivered services only.

;WITH RevenueByService AS
(
    SELECT HotelServiceID,
           SUM(Quantity * UnitPriceCharged) AS ServiceRevenue
    FROM dbo.ServicePurchase
    WHERE Status = 'DELIVERED'
    GROUP BY HotelServiceID
)
SELECT
    CASE
        WHEN GROUPING(h.HotelID) = 1 THEN 'Grand Total'
        ELSE h.HotelName
    END AS HotelName,

    CASE
        WHEN GROUPING(h.HotelID) = 1 THEN 'All Services'
        WHEN GROUPING(s.ServiceType) = 1 THEN 'Hotel Subtotal'
        ELSE s.ServiceType
    END AS ServiceType,

    SUM(rs.ServiceRevenue) AS TotalServiceRevenue

FROM RevenueByService AS rs
INNER JOIN dbo.HotelService AS hs
    ON rs.HotelServiceID = hs.HotelServiceID
INNER JOIN dbo.Hotel AS h
    ON hs.HotelID = h.HotelID
INNER JOIN dbo.Service AS s
    ON hs.ServiceID = s.ServiceID

GROUP BY ROLLUP
(
    (h.HotelID, h.HotelName),
    s.ServiceType
)

ORDER BY GROUPING(h.HotelID),
         h.HotelID,
         GROUPING(s.ServiceType),
         s.ServiceType;
GO

-- Q6: Five reservations with the highest optional-service charges
-- for services scheduled/delivered during calendar year 2026.
-- End date is exclusive; BOOKED and DELIVERED are counted, CANCELLED excluded.
DECLARE @StartDate DATE = '20260101';
DECLARE @EndDateExclusive DATE = '20270101';

SELECT TOP (5)
       r.ReservationID,
       h.HotelName,
       SUM(sp.Quantity * sp.UnitPriceCharged) AS TotalOptionalServiceCharges
FROM dbo.ServicePurchase AS sp
INNER JOIN dbo.Reservation AS r ON r.ReservationID = sp.ReservationID
INNER JOIN dbo.Hotel AS h ON h.HotelID = r.HotelID
WHERE sp.ServiceAt >= @StartDate
  AND sp.ServiceAt < @EndDateExclusive
  AND sp.Status <> 'CANCELLED'
GROUP BY r.ReservationID, h.HotelName
ORDER BY TotalOptionalServiceCharges DESC, r.ReservationID;
GO

-- Q7 (additional): Service popularity at each hotel.
-- Sort by the number of non-cancelled purchase records, not quantity:
-- quantities are measured in different charging units across services.
-- Include all hotel offerings, with zero counts for unsold services.
SELECT h.HotelName,
       s.ServiceName,
       s.ChargingBasis,
       COUNT(sp.ServicePurchaseID) AS PurchaseCount,
       COALESCE(SUM(CAST(sp.Quantity AS INT)), 0) AS TotalQuantitySold
FROM dbo.HotelService AS hs
INNER JOIN dbo.Hotel AS h ON h.HotelID = hs.HotelID
INNER JOIN dbo.Service AS s ON s.ServiceID = hs.ServiceID
LEFT JOIN dbo.ServicePurchase AS sp
    ON sp.HotelServiceID = hs.HotelServiceID
   AND sp.Status <> 'CANCELLED'
GROUP BY h.HotelID, h.HotelName, s.ServiceID, s.ServiceName, s.ChargingBasis
ORDER BY h.HotelID, PurchaseCount DESC, s.ServiceName;
GO
