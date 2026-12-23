USE GSHG_Team;
GO
--Before Optimization--
--Member 3 Question 5--
SET STATISTICS IO ON;
SET STATISTICS TIME ON;

SELECT CASE WHEN GROUPING(h.HotelID) = 1
            THEN 'Grand Total'
            ELSE h.HotelName
       END AS HotelName,

       CASE WHEN GROUPING(h.HotelID) = 1
            THEN 'All Services'
            WHEN GROUPING(s.ServiceType) = 1
            THEN 'Hotel Subtotal'
            ELSE s.ServiceType
       END AS ServiceType,

       SUM(sp.Quantity * sp.UnitPriceCharged)
           AS TotalServiceRevenue

FROM dbo.ServicePurchase AS sp
INNER JOIN dbo.HotelService AS hs
    ON hs.HotelServiceID = sp.HotelServiceID
INNER JOIN dbo.Hotel AS h
    ON h.HotelID = hs.HotelID
INNER JOIN dbo.Service AS s
    ON s.ServiceID = hs.ServiceID

WHERE sp.Status = 'DELIVERED'

GROUP BY ROLLUP
(
    (h.HotelID, h.HotelName),
    s.ServiceType
)

ORDER BY GROUPING(h.HotelID),
         h.HotelID,
         GROUPING(s.ServiceType),
         s.ServiceType;

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;
GO

--After Optimization--
SET STATISTICS IO ON;
SET STATISTICS TIME ON;

;WITH RevenueByService AS
(
    SELECT HotelServiceID,
           SUM(Quantity * UnitPriceCharged)
               AS ServiceRevenue
    FROM dbo.ServicePurchase
    WHERE Status = 'DELIVERED'
    GROUP BY HotelServiceID
)
SELECT CASE WHEN GROUPING(h.HotelID) = 1
            THEN 'Grand Total'
            ELSE h.HotelName
       END AS HotelName,

       CASE WHEN GROUPING(h.HotelID) = 1
            THEN 'All Services'
            WHEN GROUPING(s.ServiceType) = 1
            THEN 'Hotel Subtotal'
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

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;
GO

--Results--
SELECT COUNT(*) AS BeforeAggregation,
       COUNT(DISTINCT HotelServiceID) AS AfterAggregation,
       CAST(
           (1.0 - COUNT(DISTINCT HotelServiceID) * 1.0
           / NULLIF(COUNT(*), 0)) * 100
           AS DECIMAL(10,2)
       ) AS ReductionPercentage
FROM dbo.ServicePurchase
WHERE Status = 'DELIVERED';