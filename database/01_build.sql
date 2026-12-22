-- SQL Server 2022. Run this whole file. Creates GSHG_Team and loads fictional data.
-- Re-running leaves existing tables and data untouched.
-- Then run 02_room_availability.sql and 03_verify.sql on the same SQL Server.
USE [master];
GO

IF DB_ID(N'GSHG_Team') IS NULL
    EXEC (N'CREATE DATABASE [GSHG_Team];');
GO

USE [GSHG_Team];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
IF DB_NAME() <> N'GSHG_Team'
    THROW 51000, 'Could not select GSHG_Team. Check the preceding SQL Server error.', 1;
IF @@TRANCOUNT <> 0
    THROW 51001, 'Open a new query connection and run this whole file there.', 1;

IF EXISTS (SELECT 1 FROM sys.tables WHERE is_ms_shipped = 0)
BEGIN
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
        THROW 51002, 'GSHG_Team already contains an older or different schema. No changes made. Use a fresh database name.', 1;

    SELECT DB_NAME() AS DatabaseName, COUNT(*) AS UserTables,
           'Existing PENALTY build found. No changes made.' AS SetupStatus
    FROM sys.tables WHERE is_ms_shipped = 0;
    RETURN;
END;

BEGIN TRY
BEGIN TRANSACTION;

-- 1. Shared structure: 23 tables and 33 foreign keys.
CREATE TABLE dbo.[Hotel] (
    [HotelID] INT IDENTITY(1,1) NOT NULL,
    [HotelName] NVARCHAR(120) NOT NULL,
    [Country] NVARCHAR(80) NOT NULL,
    [City] NVARCHAR(80) NOT NULL,
    [Address] NVARCHAR(250) NOT NULL,
    [TimeZoneName] NVARCHAR(80) NOT NULL,
    [DefaultCheckInTime] TIME(0) NOT NULL,
    [DefaultCheckOutTime] TIME(0) NOT NULL,
    [DefaultNoShowDeadlineTime] TIME(0) NOT NULL,
    [IsActive] BIT NOT NULL,
    PRIMARY KEY (HotelID)
);

CREATE TABLE dbo.[RoomCategory] (
    [CategoryID] INT IDENTITY(1,1) NOT NULL,
    [CategoryName] NVARCHAR(40) NOT NULL UNIQUE,
    [Description] NVARCHAR(200) NULL,
    PRIMARY KEY (CategoryID)
);

CREATE TABLE dbo.[Room] (
    [RoomID] INT IDENTITY(1,1) NOT NULL,
    [HotelID] INT NOT NULL,
    [CategoryID] INT NOT NULL,
    [RoomNumber] NVARCHAR(10) NOT NULL,
    [MaxOccupancy] SMALLINT NOT NULL,
    [IsAccessible] BIT NOT NULL,
    [IsActive] BIT NOT NULL,
    PRIMARY KEY (RoomID),
    FOREIGN KEY (HotelID) REFERENCES dbo.[Hotel] (HotelID),
    FOREIGN KEY (CategoryID) REFERENCES dbo.[RoomCategory] (CategoryID),
    UNIQUE (HotelID,RoomNumber),
    CONSTRAINT CK_Room CHECK (MaxOccupancy>0)
);

CREATE TABLE dbo.[RatePlan] (
    [RatePlanID] INT IDENTITY(1,1) NOT NULL,
    [PlanCode] VARCHAR(30) NOT NULL UNIQUE,
    [PlanName] NVARCHAR(80) NOT NULL,
    [NoShowBasis] VARCHAR(20) NOT NULL,
    [NoShowFraction] DECIMAL(5,4) NOT NULL,
    [IsActive] BIT NOT NULL,
    PRIMARY KEY (RatePlanID),
    CONSTRAINT CK_RatePlan CHECK (NoShowBasis IN ('NONE','FIRST_NIGHT','FULL_STAY') AND NoShowFraction BETWEEN 0 AND 1 AND (NoShowBasis <> 'NONE' OR NoShowFraction=0))
);

CREATE TABLE dbo.[RoomRate] (
    [RoomRateID] INT IDENTITY(1,1) NOT NULL,
    [HotelID] INT NOT NULL,
    [CategoryID] INT NOT NULL,
    [StayDate] DATE NOT NULL,
    [BaseNightlyRate] DECIMAL(12,2) NOT NULL,
    [IncludedOccupants] SMALLINT NOT NULL,
    [AdultAdditionalRate] DECIMAL(12,2) NOT NULL,
    [ChildAdditionalRate] DECIMAL(12,2) NOT NULL,
    PRIMARY KEY (RoomRateID),
    FOREIGN KEY (HotelID) REFERENCES dbo.[Hotel] (HotelID),
    FOREIGN KEY (CategoryID) REFERENCES dbo.[RoomCategory] (CategoryID),
    UNIQUE (HotelID,CategoryID,StayDate),
    CONSTRAINT CK_RoomRate CHECK (BaseNightlyRate>=0 AND IncludedOccupants>=1 AND ChildAdditionalRate BETWEEN 0 AND AdultAdditionalRate)
);

CREATE TABLE dbo.[Guest] (
    [GuestID] INT IDENTITY(1,1) NOT NULL,
    [FirstName] NVARCHAR(80) NOT NULL,
    [LastName] NVARCHAR(80) NULL,
    [DateOfBirth] DATE NOT NULL,
    [Email] NVARCHAR(150) NULL,
    [Phone] NVARCHAR(30) NULL,
    PRIMARY KEY (GuestID)
);

CREATE TABLE dbo.[Reservation] (
    [ReservationID] INT IDENTITY(1,1) NOT NULL,
    [HotelID] INT NOT NULL,
    [BookingGuestID] INT NOT NULL,
    [RatePlanID] INT NOT NULL,
    [BookedAt] DATETIME2(0) NOT NULL,
    [Status] VARCHAR(20) NOT NULL,
    [ScheduledCheckInAt] DATETIME2(0) NOT NULL,
    [ScheduledCheckOutAt] DATETIME2(0) NOT NULL,
    [NoShowDeadlineAt] DATETIME2(0) NOT NULL,
    [ActualCheckInAt] DATETIME2(0) NULL,
    [ActualCheckOutAt] DATETIME2(0) NULL,
    PRIMARY KEY (ReservationID),
    FOREIGN KEY (HotelID) REFERENCES dbo.[Hotel] (HotelID),
    FOREIGN KEY (BookingGuestID) REFERENCES dbo.[Guest] (GuestID),
    FOREIGN KEY (RatePlanID) REFERENCES dbo.[RatePlan] (RatePlanID),
    CONSTRAINT CK_Reservation CHECK (BookedAt<=ScheduledCheckInAt AND CAST(ScheduledCheckOutAt AS date)>CAST(ScheduledCheckInAt AS date)
 AND NoShowDeadlineAt>=ScheduledCheckInAt AND NoShowDeadlineAt<ScheduledCheckOutAt AND
 ((Status IN ('Pending','Confirmed','Cancelled') AND ActualCheckInAt IS NULL AND ActualCheckOutAt IS NULL)
 OR (Status='Checked In' AND ActualCheckInAt IS NOT NULL AND ActualCheckOutAt IS NULL)
 OR (Status='Checked Out' AND ActualCheckInAt IS NOT NULL AND ActualCheckOutAt IS NOT NULL AND ActualCheckOutAt>ActualCheckInAt)))
);

CREATE TABLE dbo.[ReservationRoom] (
    [ReservationRoomID] INT IDENTITY(1,1) NOT NULL,
    [ReservationID] INT NOT NULL,
    [RequestedCategoryID] INT NOT NULL,
    [RoomID] INT NULL,
    [AccessibleRequired] BIT NOT NULL,
    PRIMARY KEY (ReservationRoomID),
    FOREIGN KEY (ReservationID) REFERENCES dbo.[Reservation] (ReservationID),
    FOREIGN KEY (RequestedCategoryID) REFERENCES dbo.[RoomCategory] (CategoryID),
    FOREIGN KEY (RoomID) REFERENCES dbo.[Room] (RoomID)
);

CREATE TABLE dbo.[RoomOccupant] (
    [ReservationRoomID] INT NOT NULL,
    [GuestID] INT NOT NULL,
    PRIMARY KEY (ReservationRoomID, GuestID),
    FOREIGN KEY (ReservationRoomID) REFERENCES dbo.[ReservationRoom] (ReservationRoomID),
    FOREIGN KEY (GuestID) REFERENCES dbo.[Guest] (GuestID)
);

CREATE TABLE dbo.[BookedNight] (
    [ReservationRoomID] INT NOT NULL,
    [StayDate] DATE NOT NULL,
    [BaseRoomAmount] DECIMAL(12,2) NOT NULL,
    [OccupancyAmount] DECIMAL(12,2) NOT NULL,
    [RoomDiscountAmount] DECIMAL(12,2) NOT NULL,
    PRIMARY KEY (ReservationRoomID, StayDate),
    FOREIGN KEY (ReservationRoomID) REFERENCES dbo.[ReservationRoom] (ReservationRoomID),
    CONSTRAINT CK_BookedNight CHECK (BaseRoomAmount>=0 AND OccupancyAmount>=0 AND RoomDiscountAmount BETWEEN 0 AND BaseRoomAmount+OccupancyAmount)
);

CREATE TABLE dbo.[Service] (
    [ServiceID] INT IDENTITY(1,1) NOT NULL,
    [ServiceName] NVARCHAR(80) NOT NULL UNIQUE,
    [ServiceType] VARCHAR(30) NOT NULL,
    [ChargingBasis] VARCHAR(20) NOT NULL,
    PRIMARY KEY (ServiceID),
    CONSTRAINT CK_Service CHECK (ChargingBasis IN ('PER_PERSON','PER_ROOM','PER_RESERVATION') AND ServiceType IN ('AIRPORT_TRANSFER','BREAKFAST','PARKING','SPA','OTHER'))
);

CREATE TABLE dbo.[HotelService] (
    [HotelServiceID] INT IDENTITY(1,1) NOT NULL,
    [HotelID] INT NOT NULL,
    [ServiceID] INT NOT NULL,
    [UnitPrice] DECIMAL(12,2) NOT NULL,
    [IsAvailable] BIT NOT NULL,
    PRIMARY KEY (HotelServiceID),
    FOREIGN KEY (HotelID) REFERENCES dbo.[Hotel] (HotelID),
    FOREIGN KEY (ServiceID) REFERENCES dbo.[Service] (ServiceID),
    UNIQUE (HotelID,ServiceID),
    CONSTRAINT CK_HotelService CHECK (UnitPrice>=0)
);

CREATE TABLE dbo.[ServicePurchase] (
    [ServicePurchaseID] INT IDENTITY(1,1) NOT NULL,
    [ReservationID] INT NOT NULL,
    [HotelServiceID] INT NOT NULL,
    [PurchasedAt] DATETIME2(0) NOT NULL,
    [ServiceAt] DATETIME2(0) NOT NULL,
    [Quantity] SMALLINT NOT NULL,
    [UnitPriceCharged] DECIMAL(12,2) NOT NULL,
    [Status] VARCHAR(15) NOT NULL,
    PRIMARY KEY (ServicePurchaseID),
    FOREIGN KEY (ReservationID) REFERENCES dbo.[Reservation] (ReservationID),
    FOREIGN KEY (HotelServiceID) REFERENCES dbo.[HotelService] (HotelServiceID),
    CONSTRAINT CK_ServicePurchase CHECK (Quantity>0 AND UnitPriceCharged>=0 AND Status IN ('BOOKED','DELIVERED','CANCELLED'))
);

CREATE TABLE dbo.[HotelEquipment] (
    [HotelEquipmentID] INT IDENTITY(1,1) NOT NULL,
    [HotelID] INT NOT NULL,
    [EquipmentName] NVARCHAR(40) NOT NULL,
    [TotalUnits] SMALLINT NOT NULL,
    [NightlyUnitPrice] DECIMAL(12,2) NOT NULL,
    PRIMARY KEY (HotelEquipmentID),
    FOREIGN KEY (HotelID) REFERENCES dbo.[Hotel] (HotelID),
    UNIQUE (HotelID,EquipmentName),
    CONSTRAINT CK_HotelEquipment CHECK (EquipmentName IN ('Extra Bed','Baby Cot') AND TotalUnits>=0 AND NightlyUnitPrice>=0)
);

CREATE TABLE dbo.[EquipmentAllocation] (
    [EquipmentAllocationID] INT IDENTITY(1,1) NOT NULL,
    [ReservationRoomID] INT NOT NULL,
    [HotelEquipmentID] INT NOT NULL,
    [StartAt] DATETIME2(0) NOT NULL,
    [EndAt] DATETIME2(0) NOT NULL,
    [Quantity] SMALLINT NOT NULL,
    [NightlyUnitPriceCharged] DECIMAL(12,2) NOT NULL,
    [Status] VARCHAR(15) NOT NULL,
    PRIMARY KEY (EquipmentAllocationID),
    FOREIGN KEY (ReservationRoomID) REFERENCES dbo.[ReservationRoom] (ReservationRoomID),
    FOREIGN KEY (HotelEquipmentID) REFERENCES dbo.[HotelEquipment] (HotelEquipmentID),
    CONSTRAINT CK_EquipmentAllocation CHECK (EndAt>StartAt AND Quantity>0 AND NightlyUnitPriceCharged>=0 AND Status IN ('RESERVED','USED','CANCELLED'))
);

CREATE TABLE dbo.[ReservationDateChange] (
    [DateChangeID] INT IDENTITY(1,1) NOT NULL,
    [ReservationID] INT NOT NULL,
    [ChangedAt] DATETIME2(0) NOT NULL,
    [OldCheckInAt] DATETIME2(0) NOT NULL,
    [OldCheckOutAt] DATETIME2(0) NOT NULL,
    [NewCheckInAt] DATETIME2(0) NOT NULL,
    [NewCheckOutAt] DATETIME2(0) NOT NULL,
    [OldNetRoomTotal] DECIMAL(12,2) NOT NULL,
    [NewNetRoomTotal] DECIMAL(12,2) NOT NULL,
    [Reason] NVARCHAR(200) NULL,
    PRIMARY KEY (DateChangeID),
    FOREIGN KEY (ReservationID) REFERENCES dbo.[Reservation] (ReservationID),
    CONSTRAINT CK_ReservationDateChange CHECK (CAST(OldCheckOutAt AS date)>CAST(OldCheckInAt AS date) AND CAST(NewCheckOutAt AS date)>CAST(NewCheckInAt AS date) AND (OldCheckInAt<>NewCheckInAt OR OldCheckOutAt<>NewCheckOutAt) AND OldNetRoomTotal>=0 AND NewNetRoomTotal>=0)
);

CREATE TABLE dbo.[RoomCategoryChange] (
    [CategoryChangeID] INT IDENTITY(1,1) NOT NULL,
    [ReservationRoomID] INT NOT NULL,
    [ChangedAt] DATETIME2(0) NOT NULL,
    [OldCategoryID] INT NOT NULL,
    [NewCategoryID] INT NOT NULL,
    [OldRoomID] INT NULL,
    [NewRoomID] INT NULL,
    [OldNetRoomTotal] DECIMAL(12,2) NOT NULL,
    [NewNetRoomTotal] DECIMAL(12,2) NOT NULL,
    [Reason] NVARCHAR(200) NULL,
    PRIMARY KEY (CategoryChangeID),
    FOREIGN KEY (ReservationRoomID) REFERENCES dbo.[ReservationRoom] (ReservationRoomID),
    FOREIGN KEY (OldCategoryID) REFERENCES dbo.[RoomCategory] (CategoryID),
    FOREIGN KEY (NewCategoryID) REFERENCES dbo.[RoomCategory] (CategoryID),
    FOREIGN KEY (OldRoomID) REFERENCES dbo.[Room] (RoomID),
    FOREIGN KEY (NewRoomID) REFERENCES dbo.[Room] (RoomID),
    CONSTRAINT CK_RoomCategoryChange CHECK (OldCategoryID<>NewCategoryID AND OldNetRoomTotal>=0 AND NewNetRoomTotal>=0)
);

CREATE TABLE dbo.[Cancellation] (
    [CancellationID] INT IDENTITY(1,1) NOT NULL,
    [ReservationID] INT NOT NULL UNIQUE,
    [CancelledAt] DATETIME2(0) NOT NULL,
    [ChargeAmount] DECIMAL(12,2) NOT NULL,
    [Reason] NVARCHAR(200) NULL,
    PRIMARY KEY (CancellationID),
    FOREIGN KEY (ReservationID) REFERENCES dbo.[Reservation] (ReservationID),
    CONSTRAINT CK_Cancellation CHECK (ChargeAmount>=0)
);

CREATE TABLE dbo.[NoShow] (
    [NoShowID] INT IDENTITY(1,1) NOT NULL,
    [ReservationID] INT NOT NULL UNIQUE,
    [RecordedAt] DATETIME2(0) NOT NULL,
    [ChargeAmount] DECIMAL(12,2) NOT NULL,
    [Notes] NVARCHAR(200) NULL,
    PRIMARY KEY (NoShowID),
    FOREIGN KEY (ReservationID) REFERENCES dbo.[Reservation] (ReservationID),
    CONSTRAINT CK_NoShow CHECK (ChargeAmount>=0)
);

CREATE TABLE dbo.[Bill] (
    [BillID] INT IDENTITY(1,1) NOT NULL,
    [ReservationID] INT NOT NULL UNIQUE,
    [CreatedAt] DATETIME2(0) NOT NULL,
    [FinalisedAt] DATETIME2(0) NULL,
    PRIMARY KEY (BillID),
    FOREIGN KEY (ReservationID) REFERENCES dbo.[Reservation] (ReservationID),
    CONSTRAINT CK_Bill CHECK (FinalisedAt IS NULL OR FinalisedAt>=CreatedAt)
);

CREATE TABLE dbo.[BillLine] (
    [BillLineID] INT IDENTITY(1,1) NOT NULL,
    [BillID] INT NOT NULL,
    [LineType] VARCHAR(20) NOT NULL,
    [Description] NVARCHAR(250) NOT NULL,
    [PostingKey] VARCHAR(100) NOT NULL,
    [Quantity] DECIMAL(10,2) NOT NULL,
    [UnitAmount] DECIMAL(12,2) NOT NULL,
    [PostedAt] DATETIME2(0) NOT NULL,
    PRIMARY KEY (BillLineID),
    FOREIGN KEY (BillID) REFERENCES dbo.[Bill] (BillID),
    UNIQUE (BillID,PostingKey),
    CONSTRAINT CK_BillLine CHECK (
        Quantity > 0 AND (
            (LineType = 'DISCOUNT' AND UnitAmount < 0) OR
            (LineType = 'PENALTY' AND UnitAmount > 0) OR
            (LineType IN ('ROOM','SERVICE','EQUIPMENT','OTHER') AND UnitAmount >= 0)
        )
    )
);

CREATE TABLE dbo.[Payment] (
    [PaymentID] INT IDENTITY(1,1) NOT NULL,
    [BillID] INT NOT NULL,
    [TransactionAt] DATETIME2(0) NOT NULL,
    [TransactionType] VARCHAR(10) NOT NULL,
    [Amount] DECIMAL(12,2) NOT NULL,
    [PaymentMethod] VARCHAR(20) NOT NULL,
    [ReferenceNo] NVARCHAR(80) NULL,
    [OriginalPaymentID] INT NULL,
    PRIMARY KEY (PaymentID),
    FOREIGN KEY (BillID) REFERENCES dbo.[Bill] (BillID),
    FOREIGN KEY (OriginalPaymentID) REFERENCES dbo.[Payment] (PaymentID),
    CONSTRAINT CK_Payment CHECK (PaymentMethod IN ('CASH','CARD','BANK_TRANSFER','E_WALLET') AND Amount>0 AND ((TransactionType='PAYMENT' AND OriginalPaymentID IS NULL) OR (TransactionType='REFUND' AND OriginalPaymentID IS NOT NULL AND OriginalPaymentID<>PaymentID)))
);

CREATE TABLE dbo.[RoomMaintenance] (
    [MaintenanceID] INT IDENTITY(1,1) NOT NULL,
    [RoomID] INT NOT NULL,
    [StartAt] DATETIME2(0) NOT NULL,
    [ExpectedEndAt] DATETIME2(0) NOT NULL,
    [ActualEndAt] DATETIME2(0) NULL,
    [Status] VARCHAR(15) NOT NULL,
    [Reason] NVARCHAR(200) NOT NULL,
    PRIMARY KEY (MaintenanceID),
    FOREIGN KEY (RoomID) REFERENCES dbo.[Room] (RoomID),
    CONSTRAINT CK_RoomMaintenance CHECK (ExpectedEndAt>StartAt AND ((Status='COMPLETED' AND ActualEndAt IS NOT NULL AND ActualEndAt>StartAt) OR (Status IN ('PLANNED','IN_PROGRESS','CANCELLED') AND ActualEndAt IS NULL)))
);

CREATE UNIQUE INDEX UX_AssignedRoom ON dbo.ReservationRoom(ReservationID,RoomID) WHERE RoomID IS NOT NULL;

-- 2. Shared fictional sample data: run with the schema above as one transaction.
-- Reservations 1-10 are the original hand-made edge cases (January 2027).
-- Reservations 11+ are generated history for 2026 and future bookings for Feb-Mar 2027.
SET IDENTITY_INSERT dbo.Hotel ON;
INSERT dbo.Hotel ([HotelID], [HotelName], [Country], [City], [Address], [TimeZoneName], [DefaultCheckInTime], [DefaultCheckOutTime], [DefaultNoShowDeadlineTime], [IsActive]) VALUES
    (1, N'GSHG Kuala Lumpur', N'Malaysia', N'Kuala Lumpur', N'Demo property', N'Singapore Standard Time', N'15:00:00', N'11:00:00', N'22:00:00', 1),
    (2, N'GSHG Penang', N'Malaysia', N'George Town', N'Demo property', N'Singapore Standard Time', N'15:00:00', N'11:00:00', N'22:00:00', 1),
    (3, N'GSHG Bangkok', N'Thailand', N'Bangkok', N'Demo property', N'SE Asia Standard Time', N'15:00:00', N'11:00:00', N'22:00:00', 1),
    (4, N'GSHG Singapore', N'Singapore', N'Singapore', N'Demo property', N'Singapore Standard Time', N'15:00:00', N'11:00:00', N'22:00:00', 1);
SET IDENTITY_INSERT dbo.Hotel OFF;

SET IDENTITY_INSERT dbo.RoomCategory ON;
INSERT dbo.RoomCategory ([CategoryID], [CategoryName], [Description]) VALUES
    (1, N'Standard', NULL),
    (2, N'Deluxe', NULL),
    (3, N'Family', NULL),
    (4, N'Suite', NULL);
SET IDENTITY_INSERT dbo.RoomCategory OFF;

SET IDENTITY_INSERT dbo.Room ON;
INSERT dbo.Room ([RoomID], [HotelID], [CategoryID], [RoomNumber], [MaxOccupancy], [IsAccessible], [IsActive]) VALUES
    (101, 1, 1, N'101', 2, 0, 1),
    (102, 1, 2, N'102', 3, 1, 1),
    (103, 1, 1, N'103', 2, 0, 1),
    (104, 1, 2, N'104', 3, 0, 1),
    (105, 1, 3, N'105', 4, 0, 1),
    (106, 1, 4, N'106', 4, 0, 1),
    (201, 2, 1, N'101', 2, 0, 1),
    (202, 2, 2, N'102', 3, 1, 1),
    (203, 2, 1, N'103', 2, 0, 1),
    (204, 2, 2, N'104', 3, 0, 1),
    (205, 2, 3, N'105', 4, 0, 1),
    (206, 2, 4, N'106', 4, 0, 1),
    (301, 3, 1, N'101', 2, 0, 1),
    (302, 3, 2, N'102', 3, 1, 1),
    (303, 3, 1, N'103', 2, 0, 1),
    (304, 3, 2, N'104', 3, 0, 1),
    (305, 3, 3, N'105', 4, 0, 1),
    (306, 3, 4, N'106', 4, 0, 1),
    (401, 4, 1, N'101', 2, 0, 1),
    (402, 4, 2, N'102', 3, 1, 1),
    (403, 4, 1, N'103', 2, 0, 1),
    (404, 4, 2, N'104', 3, 0, 1),
    (405, 4, 3, N'105', 4, 0, 1),
    (406, 4, 4, N'106', 4, 0, 1);
SET IDENTITY_INSERT dbo.Room OFF;

SET IDENTITY_INSERT dbo.RatePlan ON;
INSERT dbo.RatePlan ([RatePlanID], [PlanCode], [PlanName], [NoShowBasis], [NoShowFraction], [IsActive]) VALUES
    (1, N'FLEX', N'Flexible', N'FIRST_NIGHT', 1, 1),
    (2, N'HALF', N'Half stay', N'FULL_STAY', 0.5, 1),
    (3, N'FREE', N'No penalty', N'NONE', 0, 1);
SET IDENTITY_INSERT dbo.RatePlan OFF;

-- Nightly rates for every hotel, category and date from 1 Jan 2026 to 31 Mar 2027.
-- Base rate = 200 / 300 / 400 / 500 by category, +20 per hotel; 20% peak uplift 15-31 Dec 2026.
WITH Days AS (
    SELECT CAST('2026-01-01' AS date) AS StayDate
    UNION ALL SELECT DATEADD(day, 1, StayDate) FROM Days WHERE StayDate < '2027-03-31'
)
INSERT dbo.RoomRate (HotelID, CategoryID, StayDate, BaseNightlyRate, IncludedOccupants, AdultAdditionalRate, ChildAdditionalRate)
SELECT h.HotelID, c.CategoryID, d.StayDate,
       ROUND((100 + 100*c.CategoryID + 20*(h.HotelID-1)) * CASE WHEN d.StayDate BETWEEN '2026-12-15' AND '2026-12-31' THEN 1.2 ELSE 1 END, 0),
       2, 50, 25
FROM Days d CROSS JOIN dbo.Hotel h CROSS JOIN dbo.RoomCategory c
ORDER BY h.HotelID, c.CategoryID, d.StayDate
OPTION (MAXRECURSION 1000);

SET IDENTITY_INSERT dbo.Guest ON;
INSERT dbo.Guest ([GuestID], [FirstName], [LastName], [DateOfBirth], [Email], [Phone]) VALUES
    (1, N'Aisha', N'Demo', N'1985-04-08', NULL, NULL),
    (2, N'Daniel', N'Demo', N'1989-01-12', NULL, NULL),
    (3, N'Jo', N'Demo', N'2018-05-15', NULL, NULL),
    (4, N'Kai', N'Demo', N'2026-03-17', NULL, NULL),
    (5, N'Mira', N'Demo', N'2012-02-29', NULL, NULL),
    (6, N'Wei', N'Demo', N'1999-05-12', NULL, NULL);
SET IDENTITY_INSERT dbo.Guest OFF;

SET IDENTITY_INSERT dbo.Guest ON;
INSERT dbo.Guest ([GuestID], [FirstName], [LastName], [DateOfBirth], [Email], [Phone]) VALUES
    (7, N'Farid', N'Demo', N'1966-08-03', NULL, NULL),
    (8, N'Mei Ling', N'Demo', N'1960-11-11', NULL, NULL),
    (9, N'Ravi', N'Demo', N'1985-11-26', NULL, NULL),
    (10, N'Siti', N'Demo', N'1971-07-06', NULL, NULL),
    (11, N'Tom', N'Demo', N'1982-10-06', NULL, NULL),
    (12, N'Nurul', N'Demo', N'1977-05-22', NULL, NULL),
    (13, N'Arjun', N'Demo', N'1999-02-21', NULL, NULL),
    (14, N'Hana', N'Demo', N'2002-06-10', NULL, NULL),
    (15, N'Lucas', N'Demo', N'1964-05-25', NULL, NULL),
    (16, N'Priya', N'Demo', N'2001-05-14', NULL, NULL),
    (17, N'Haziq', N'Demo', N'1992-04-06', NULL, NULL),
    (18, N'Emma', N'Demo', N'1981-06-08', NULL, NULL),
    (19, N'Ken', N'Demo', N'1985-08-13', NULL, NULL),
    (20, N'Sofia', N'Demo', N'1970-08-12', NULL, NULL),
    (21, N'Ahmad', N'Demo', N'1980-10-27', NULL, NULL),
    (22, N'Lina', N'Demo', N'1967-04-28', NULL, NULL),
    (23, N'Ben', N'Demo', N'1963-06-16', NULL, NULL),
    (24, N'Yuki', N'Demo', N'1976-09-04', NULL, NULL),
    (25, N'Omar', N'Demo', N'2017-07-13', NULL, NULL),
    (26, N'Grace', N'Demo', N'2019-02-25', NULL, NULL),
    (27, N'Ethan', N'Demo', N'2016-05-19', NULL, NULL),
    (28, N'Zara', N'Demo', N'2015-02-26', NULL, NULL),
    (29, N'Leo', N'Demo', N'2025-06-20', NULL, NULL),
    (30, N'Ivy', N'Demo', N'2025-05-24', NULL, NULL);
SET IDENTITY_INSERT dbo.Guest OFF;

SET IDENTITY_INSERT dbo.Service ON;
INSERT dbo.Service ([ServiceID], [ServiceName], [ServiceType], [ChargingBasis]) VALUES
    (1, N'Breakfast', N'BREAKFAST', N'PER_PERSON'),
    (2, N'Parking', N'PARKING', N'PER_ROOM'),
    (3, N'Airport transfer', N'AIRPORT_TRANSFER', N'PER_RESERVATION'),
    (4, N'Spa', N'SPA', N'PER_PERSON'),
    (5, N'Late checkout', N'OTHER', N'PER_ROOM');
SET IDENTITY_INSERT dbo.Service OFF;

SET IDENTITY_INSERT dbo.HotelService ON;
INSERT dbo.HotelService ([HotelServiceID], [HotelID], [ServiceID], [UnitPrice], [IsAvailable]) VALUES
    (11, 1, 1, 25, 1),
    (12, 1, 2, 20, 1),
    (13, 1, 3, 100, 1),
    (14, 1, 4, 120, 1),
    (15, 1, 5, 60, 1),
    (21, 2, 1, 25, 1),
    (22, 2, 2, 20, 1),
    (23, 2, 3, 100, 1),
    (24, 2, 4, 120, 1),
    (25, 2, 5, 60, 1),
    (31, 3, 1, 25, 1),
    (32, 3, 2, 20, 1),
    (33, 3, 3, 100, 1),
    (34, 3, 4, 120, 1),
    (35, 3, 5, 60, 1),
    (41, 4, 1, 35, 1),
    (42, 4, 2, 20, 1),
    (43, 4, 3, 110, 1),
    (44, 4, 4, 130, 1),
    (45, 4, 5, 70, 1);
SET IDENTITY_INSERT dbo.HotelService OFF;

SET IDENTITY_INSERT dbo.HotelEquipment ON;
INSERT dbo.HotelEquipment ([HotelEquipmentID], [HotelID], [EquipmentName], [TotalUnits], [NightlyUnitPrice]) VALUES
    (11, 1, N'Extra Bed', 2, 40),
    (12, 1, N'Baby Cot', 3, 0),
    (21, 2, N'Extra Bed', 2, 40),
    (22, 2, N'Baby Cot', 3, 0),
    (31, 3, N'Extra Bed', 2, 40),
    (32, 3, N'Baby Cot', 3, 0),
    (41, 4, N'Extra Bed', 2, 40),
    (42, 4, N'Baby Cot', 3, 0);
SET IDENTITY_INSERT dbo.HotelEquipment OFF;

SET IDENTITY_INSERT dbo.Reservation ON;
INSERT dbo.Reservation ([ReservationID], [HotelID], [BookingGuestID], [RatePlanID], [BookedAt], [Status], [ScheduledCheckInAt], [ScheduledCheckOutAt], [NoShowDeadlineAt], [ActualCheckInAt], [ActualCheckOutAt]) VALUES
    (1, 1, 1, 1, N'2026-12-20T09:00:00', N'Checked Out', N'2027-01-02T15:00:00', N'2027-01-04T11:00:00', N'2027-01-02T22:00:00', N'2027-01-02T15:00:00', N'2027-01-04T11:00:00'),
    (2, 2, 2, 1, N'2026-12-20T09:00:00', N'Checked Out', N'2027-01-03T15:00:00', N'2027-01-05T11:00:00', N'2027-01-03T22:00:00', N'2027-01-03T15:00:00', N'2027-01-05T11:00:00'),
    (3, 1, 1, 1, N'2026-12-20T09:00:00', N'Cancelled', N'2027-01-08T15:00:00', N'2027-01-10T11:00:00', N'2027-01-08T22:00:00', NULL, NULL),
    (4, 1, 1, 1, N'2026-12-20T09:00:00', N'Cancelled', N'2027-01-11T15:00:00', N'2027-01-13T11:00:00', N'2027-01-11T22:00:00', NULL, NULL),
    (5, 2, 2, 2, N'2026-12-20T09:00:00', N'Cancelled', N'2027-01-12T15:00:00', N'2027-01-14T11:00:00', N'2027-01-12T22:00:00', NULL, NULL),
    (6, 2, 2, 1, N'2026-12-20T09:00:00', N'Confirmed', N'2027-01-25T15:00:00', N'2027-01-27T11:00:00', N'2027-01-25T22:00:00', NULL, NULL),
    (7, 1, 1, 1, N'2026-12-20T09:00:00', N'Confirmed', N'2027-01-22T15:00:00', N'2027-01-24T11:00:00', N'2027-01-22T22:00:00', NULL, NULL),
    (8, 1, 1, 1, N'2026-12-20T09:00:00', N'Confirmed', N'2027-01-26T15:00:00', N'2027-01-28T11:00:00', N'2027-01-26T22:00:00', NULL, NULL),
    (9, 3, 6, 3, N'2026-12-20T09:00:00', N'Pending', N'2027-01-22T15:00:00', N'2027-01-23T11:00:00', N'2027-01-22T22:00:00', NULL, NULL),
    (10, 2, 6, 1, N'2026-12-20T09:00:00', N'Checked In', N'2027-01-17T15:00:00', N'2027-01-20T11:00:00', N'2027-01-17T22:00:00', N'2027-01-17T15:00:00', NULL);
SET IDENTITY_INSERT dbo.Reservation OFF;

SET IDENTITY_INSERT dbo.Reservation ON;
INSERT dbo.Reservation ([ReservationID], [HotelID], [BookingGuestID], [RatePlanID], [BookedAt], [Status], [ScheduledCheckInAt], [ScheduledCheckOutAt], [NoShowDeadlineAt], [ActualCheckInAt], [ActualCheckOutAt]) VALUES
    (11, 1, 6, 2, N'2025-11-17T15:00:00', N'Checked Out', N'2026-01-04T15:00:00', N'2026-01-06T11:00:00', N'2026-01-04T22:00:00', N'2026-01-04T18:00:00', N'2026-01-06T10:15:00'),
    (12, 4, 8, 2, N'2025-11-13T09:00:00', N'Checked Out', N'2026-01-04T15:00:00', N'2026-01-07T11:00:00', N'2026-01-04T22:00:00', N'2026-01-04T20:00:00', N'2026-01-07T11:00:00'),
    (13, 1, 11, 1, N'2025-12-02T11:00:00', N'Checked Out', N'2026-01-18T15:00:00', N'2026-01-20T11:00:00', N'2026-01-18T22:00:00', N'2026-01-18T15:00:00', N'2026-01-20T10:15:00'),
    (14, 4, 2, 1, N'2026-01-14T09:00:00', N'Checked Out', N'2026-01-25T15:00:00', N'2026-01-27T11:00:00', N'2026-01-25T22:00:00', N'2026-01-25T15:30:00', N'2026-01-27T10:45:00'),
    (15, 2, 18, 1, N'2026-01-06T13:00:00', N'Checked Out', N'2026-02-01T15:00:00', N'2026-02-04T11:00:00', N'2026-02-01T22:00:00', N'2026-02-01T20:00:00', N'2026-02-04T10:15:00'),
    (16, 1, 7, 2, N'2026-01-10T16:00:00', N'Cancelled', N'2026-02-20T15:00:00', N'2026-02-23T11:00:00', N'2026-02-20T22:00:00', NULL, NULL),
    (17, 2, 8, 2, N'2026-01-07T08:00:00', N'Checked Out', N'2026-02-15T15:00:00', N'2026-02-17T11:00:00', N'2026-02-15T22:00:00', N'2026-02-15T20:00:00', N'2026-02-17T10:45:00'),
    (18, 2, 9, 1, N'2026-02-13T17:00:00', N'Checked Out', N'2026-02-16T15:00:00', N'2026-02-18T11:00:00', N'2026-02-16T22:00:00', N'2026-02-16T16:30:00', N'2026-02-18T09:30:00'),
    (19, 2, 7, 3, N'2026-02-06T11:00:00', N'Checked Out', N'2026-02-17T15:00:00', N'2026-02-19T11:00:00', N'2026-02-17T22:00:00', N'2026-02-17T15:00:00', N'2026-02-19T09:30:00'),
    (20, 2, 7, 1, N'2026-03-01T18:00:00', N'Cancelled', N'2026-04-06T15:00:00', N'2026-04-08T11:00:00', N'2026-04-06T22:00:00', NULL, NULL),
    (21, 1, 8, 1, N'2025-12-21T08:00:00', N'Checked Out', N'2026-02-21T15:00:00', N'2026-02-22T11:00:00', N'2026-02-21T22:00:00', N'2026-02-21T20:00:00', N'2026-02-22T10:45:00'),
    (22, 1, 16, 2, N'2026-02-24T19:00:00', N'Checked Out', N'2026-03-07T15:00:00', N'2026-03-09T11:00:00', N'2026-03-07T22:00:00', N'2026-03-07T16:30:00', N'2026-03-09T10:45:00'),
    (23, 2, 8, 3, N'2025-12-27T17:00:00', N'Checked Out', N'2026-03-08T15:00:00', N'2026-03-11T11:00:00', N'2026-03-08T22:00:00', N'2026-03-08T18:00:00', N'2026-03-11T10:45:00'),
    (24, 4, 11, 3, N'2026-03-12T10:00:00', N'Checked Out', N'2026-03-22T15:00:00', N'2026-03-24T11:00:00', N'2026-03-22T22:00:00', N'2026-03-22T15:00:00', N'2026-03-24T11:00:00'),
    (25, 4, 9, 2, N'2026-03-12T19:00:00', N'Checked Out', N'2026-03-22T15:00:00', N'2026-03-24T11:00:00', N'2026-03-22T22:00:00', N'2026-03-22T20:00:00', N'2026-03-24T11:00:00'),
    (26, 2, 7, 1, N'2026-03-12T08:00:00', N'Cancelled', N'2026-03-23T15:00:00', N'2026-03-27T11:00:00', N'2026-03-23T22:00:00', NULL, NULL),
    (27, 1, 10, 3, N'2026-02-13T09:00:00', N'Checked Out', N'2026-04-09T15:00:00', N'2026-04-11T11:00:00', N'2026-04-09T22:00:00', N'2026-04-09T16:30:00', N'2026-04-11T10:15:00'),
    (28, 2, 12, 3, N'2026-03-12T20:00:00', N'Cancelled', N'2026-04-09T15:00:00', N'2026-04-10T11:00:00', N'2026-04-09T22:00:00', NULL, NULL),
    (29, 4, 8, 1, N'2026-04-02T09:00:00', N'Checked Out', N'2026-04-09T15:00:00', N'2026-04-11T11:00:00', N'2026-04-09T22:00:00', N'2026-04-09T15:00:00', N'2026-04-11T09:30:00'),
    (30, 2, 1, 1, N'2026-03-20T20:00:00', N'Checked Out', N'2026-04-16T15:00:00', N'2026-04-18T11:00:00', N'2026-04-16T22:00:00', N'2026-04-16T18:00:00', N'2026-04-18T10:15:00'),
    (31, 4, 9, 2, N'2026-03-10T12:00:00', N'Checked Out', N'2026-05-07T15:00:00', N'2026-05-11T11:00:00', N'2026-05-07T22:00:00', N'2026-05-07T20:00:00', N'2026-05-11T11:00:00'),
    (32, 4, 16, 3, N'2026-04-06T12:00:00', N'Cancelled', N'2026-05-10T15:00:00', N'2026-05-11T11:00:00', N'2026-05-10T22:00:00', NULL, NULL),
    (33, 3, 9, 1, N'2026-04-26T11:00:00', N'Checked Out', N'2026-05-17T15:00:00', N'2026-05-18T11:00:00', N'2026-05-17T22:00:00', N'2026-05-17T20:00:00', N'2026-05-18T11:00:00'),
    (34, 4, 12, 2, N'2026-04-09T20:00:00', N'Cancelled', N'2026-05-17T15:00:00', N'2026-05-18T11:00:00', N'2026-05-17T22:00:00', NULL, NULL),
    (35, 1, 17, 2, N'2026-04-30T11:00:00', N'Cancelled', N'2026-06-10T15:00:00', N'2026-06-12T11:00:00', N'2026-06-10T22:00:00', NULL, NULL),
    (36, 2, 18, 1, N'2026-06-05T20:00:00', N'Cancelled', N'2026-06-12T15:00:00', N'2026-06-14T11:00:00', N'2026-06-12T22:00:00', NULL, NULL),
    (37, 2, 9, 1, N'2026-06-06T20:00:00', N'Checked Out', N'2026-06-19T15:00:00', N'2026-06-23T11:00:00', N'2026-06-19T22:00:00', N'2026-06-19T18:00:00', N'2026-06-23T11:00:00'),
    (38, 1, 7, 1, N'2026-04-16T08:00:00', N'Checked Out', N'2026-06-20T15:00:00', N'2026-06-23T11:00:00', N'2026-06-20T22:00:00', N'2026-06-20T20:00:00', N'2026-06-23T10:45:00'),
    (39, 2, 7, 3, N'2026-06-15T13:00:00', N'Checked Out', N'2026-07-03T15:00:00', N'2026-07-07T11:00:00', N'2026-07-03T22:00:00', N'2026-07-03T15:30:00', N'2026-07-07T11:00:00'),
    (40, 1, 1, 2, N'2026-05-13T10:00:00', N'Checked Out', N'2026-07-04T15:00:00', N'2026-07-08T11:00:00', N'2026-07-04T22:00:00', N'2026-07-04T20:00:00', N'2026-07-08T09:30:00'),
    (41, 1, 9, 1, N'2026-06-22T11:00:00', N'Checked Out', N'2026-07-13T15:00:00', N'2026-07-16T11:00:00', N'2026-07-13T22:00:00', N'2026-07-13T20:00:00', N'2026-07-16T11:00:00'),
    (42, 1, 9, 1, N'2026-06-06T18:00:00', N'Checked Out', N'2026-07-25T15:00:00', N'2026-07-28T11:00:00', N'2026-07-25T22:00:00', N'2026-07-25T15:00:00', N'2026-07-28T11:00:00'),
    (43, 2, 9, 1, N'2026-06-19T15:00:00', N'Cancelled', N'2026-08-03T15:00:00', N'2026-08-06T11:00:00', N'2026-08-03T22:00:00', NULL, NULL),
    (44, 3, 1, 1, N'2026-06-03T19:00:00', N'Checked Out', N'2026-08-13T15:00:00', N'2026-08-16T11:00:00', N'2026-08-13T22:00:00', N'2026-08-13T18:00:00', N'2026-08-16T10:15:00'),
    (45, 1, 7, 1, N'2026-08-15T10:00:00', N'Cancelled', N'2026-08-18T15:00:00', N'2026-08-20T11:00:00', N'2026-08-18T22:00:00', NULL, NULL),
    (46, 2, 9, 1, N'2026-07-11T17:00:00', N'Cancelled', N'2026-08-19T15:00:00', N'2026-08-20T11:00:00', N'2026-08-19T22:00:00', NULL, NULL),
    (47, 1, 8, 3, N'2026-06-23T08:00:00', N'Checked Out', N'2026-09-05T15:00:00', N'2026-09-06T11:00:00', N'2026-09-05T22:00:00', N'2026-09-05T16:30:00', N'2026-09-06T10:15:00'),
    (48, 2, 15, 2, N'2026-09-09T14:00:00', N'Checked Out', N'2026-09-14T15:00:00', N'2026-09-16T11:00:00', N'2026-09-14T22:00:00', N'2026-09-14T16:30:00', N'2026-09-16T11:00:00'),
    (49, 3, 8, 3, N'2026-08-28T13:00:00', N'Checked Out', N'2026-09-19T15:00:00', N'2026-09-21T11:00:00', N'2026-09-19T22:00:00', N'2026-09-19T16:30:00', N'2026-09-21T11:00:00'),
    (50, 1, 6, 1, N'2026-09-04T15:00:00', N'Cancelled', N'2026-09-21T15:00:00', N'2026-09-23T11:00:00', N'2026-09-21T22:00:00', NULL, NULL),
    (51, 1, 12, 1, N'2026-07-23T08:00:00', N'Checked Out', N'2026-09-23T15:00:00', N'2026-09-27T11:00:00', N'2026-09-23T22:00:00', N'2026-09-23T15:00:00', N'2026-09-27T10:15:00'),
    (52, 2, 9, 2, N'2026-09-26T16:00:00', N'Checked Out', N'2026-10-04T15:00:00', N'2026-10-08T11:00:00', N'2026-10-04T22:00:00', N'2026-10-04T18:00:00', N'2026-10-08T11:00:00'),
    (53, 3, 17, 2, N'2026-09-09T20:00:00', N'Checked Out', N'2026-10-11T15:00:00', N'2026-10-14T11:00:00', N'2026-10-11T22:00:00', N'2026-10-11T20:00:00', N'2026-10-14T11:00:00'),
    (54, 3, 13, 1, N'2026-08-05T16:00:00', N'Cancelled', N'2026-10-15T15:00:00', N'2026-10-17T11:00:00', N'2026-10-15T22:00:00', NULL, NULL),
    (55, 1, 22, 2, N'2026-09-12T10:00:00', N'Checked Out', N'2026-10-23T15:00:00', N'2026-10-25T11:00:00', N'2026-10-23T22:00:00', N'2026-10-23T15:00:00', N'2026-10-25T10:45:00'),
    (56, 1, 19, 1, N'2026-10-16T10:00:00', N'Checked Out', N'2026-11-04T15:00:00', N'2026-11-07T11:00:00', N'2026-11-04T22:00:00', N'2026-11-04T15:30:00', N'2026-11-07T10:15:00'),
    (57, 3, 8, 2, N'2026-10-14T17:00:00', N'Checked Out', N'2026-11-05T15:00:00', N'2026-11-07T11:00:00', N'2026-11-05T22:00:00', N'2026-11-05T15:30:00', N'2026-11-07T10:45:00'),
    (58, 2, 13, 3, N'2026-09-19T11:00:00', N'Cancelled', N'2026-11-08T15:00:00', N'2026-11-10T11:00:00', N'2026-11-08T22:00:00', NULL, NULL),
    (59, 3, 15, 2, N'2026-11-13T18:00:00', N'Checked Out', N'2026-11-21T15:00:00', N'2026-11-24T11:00:00', N'2026-11-21T22:00:00', N'2026-11-21T15:30:00', N'2026-11-24T09:30:00'),
    (60, 2, 21, 2, N'2026-10-30T14:00:00', N'Checked Out', N'2026-12-05T15:00:00', N'2026-12-07T11:00:00', N'2026-12-05T22:00:00', N'2026-12-05T18:00:00', N'2026-12-07T10:15:00'),
    (61, 1, 24, 3, N'2026-11-14T16:00:00', N'Checked Out', N'2026-12-07T15:00:00', N'2026-12-09T11:00:00', N'2026-12-07T22:00:00', N'2026-12-07T16:30:00', N'2026-12-09T10:15:00'),
    (62, 2, 1, 1, N'2026-11-12T13:00:00', N'Checked Out', N'2026-12-07T15:00:00', N'2026-12-09T11:00:00', N'2026-12-07T22:00:00', N'2026-12-07T20:00:00', N'2026-12-09T11:00:00'),
    (63, 3, 8, 3, N'2026-10-12T12:00:00', N'Checked Out', N'2026-12-21T15:00:00', N'2026-12-23T11:00:00', N'2026-12-21T22:00:00', N'2026-12-21T15:30:00', N'2026-12-23T10:45:00'),
    (64, 1, 13, 1, N'2027-01-19T16:00:00', N'Pending', N'2027-02-09T15:00:00', N'2027-02-10T11:00:00', N'2027-02-09T22:00:00', NULL, NULL),
    (65, 3, 15, 3, N'2027-01-31T18:00:00', N'Pending', N'2027-02-13T15:00:00', N'2027-02-17T11:00:00', N'2027-02-13T22:00:00', NULL, NULL),
    (66, 2, 1, 1, N'2026-12-20T16:00:00', N'Confirmed', N'2027-02-19T15:00:00', N'2027-02-21T11:00:00', N'2027-02-19T22:00:00', NULL, NULL),
    (67, 3, 8, 1, N'2026-12-10T20:00:00', N'Confirmed', N'2027-02-20T15:00:00', N'2027-02-22T11:00:00', N'2027-02-20T22:00:00', NULL, NULL),
    (68, 2, 9, 1, N'2027-01-04T15:00:00', N'Pending', N'2027-02-23T15:00:00', N'2027-02-25T11:00:00', N'2027-02-23T22:00:00', NULL, NULL),
    (69, 2, 22, 1, N'2026-12-26T14:00:00', N'Confirmed', N'2027-03-03T15:00:00', N'2027-03-05T11:00:00', N'2027-03-03T22:00:00', NULL, NULL),
    (70, 3, 8, 1, N'2027-02-19T08:00:00', N'Confirmed', N'2027-03-21T15:00:00', N'2027-03-25T11:00:00', N'2027-03-21T22:00:00', NULL, NULL),
    (71, 3, 22, 2, N'2027-03-03T19:00:00', N'Confirmed', N'2027-03-22T15:00:00', N'2027-03-24T11:00:00', N'2027-03-22T22:00:00', NULL, NULL);
SET IDENTITY_INSERT dbo.Reservation OFF;

SET IDENTITY_INSERT dbo.ReservationRoom ON;
INSERT dbo.ReservationRoom ([ReservationRoomID], [ReservationID], [RequestedCategoryID], [RoomID], [AccessibleRequired]) VALUES
    (11, 1, 2, 102, 1),
    (21, 2, 1, 201, 0),
    (31, 3, 1, 101, 0),
    (41, 4, 1, 101, 0),
    (51, 5, 1, 201, 0),
    (61, 6, 2, 202, 1),
    (71, 7, 1, 101, 0),
    (72, 7, 2, 102, 1),
    (81, 8, 1, 101, 0),
    (82, 8, 2, 102, 1),
    (91, 9, 1, NULL, 0),
    (101, 10, 1, 201, 0);
SET IDENTITY_INSERT dbo.ReservationRoom OFF;

SET IDENTITY_INSERT dbo.ReservationRoom ON;
INSERT dbo.ReservationRoom ([ReservationRoomID], [ReservationID], [RequestedCategoryID], [RoomID], [AccessibleRequired]) VALUES
    (111, 11, 2, 102, 1),
    (121, 12, 2, 402, 0),
    (122, 12, 1, 403, 0),
    (131, 13, 1, 103, 0),
    (141, 14, 1, 403, 0),
    (151, 15, 2, 202, 0),
    (152, 15, 1, 201, 0),
    (161, 16, 1, 101, 0),
    (171, 17, 1, 203, 0),
    (181, 18, 1, 201, 0),
    (191, 19, 1, 203, 0),
    (201, 20, 1, 203, 0),
    (211, 21, 2, 104, 0),
    (221, 22, 2, 102, 0),
    (231, 23, 1, 201, 0),
    (241, 24, 2, 402, 0),
    (251, 25, 1, 401, 0),
    (252, 25, 2, 404, 0),
    (261, 26, 1, 201, 0),
    (271, 27, 2, 104, 0),
    (272, 27, 1, 103, 0),
    (281, 28, 2, 202, 0),
    (291, 29, 3, 405, 0),
    (301, 30, 3, 205, 0),
    (311, 31, 1, 403, 0),
    (321, 32, 4, 406, 0),
    (331, 33, 1, 301, 0),
    (341, 34, 4, 406, 0),
    (351, 35, 2, 102, 0),
    (361, 36, 1, 201, 0),
    (371, 37, 2, 202, 0),
    (381, 38, 1, 103, 0),
    (391, 39, 2, 204, 0),
    (401, 40, 1, 103, 0),
    (411, 41, 2, 102, 0),
    (421, 42, 1, 103, 0),
    (431, 43, 1, 203, 0),
    (441, 44, 2, 302, 0),
    (451, 45, 1, 103, 0),
    (461, 46, 3, 205, 0),
    (462, 46, 1, 201, 0),
    (471, 47, 1, 103, 0),
    (481, 48, 3, 205, 0),
    (491, 49, 3, 305, 0),
    (501, 50, 4, 106, 0),
    (511, 51, 1, 101, 0),
    (521, 52, 2, 202, 0),
    (531, 53, 2, 304, 0),
    (541, 54, 3, 305, 0),
    (551, 55, 1, 101, 0),
    (561, 56, 1, 103, 0),
    (571, 57, 2, 304, 0),
    (581, 58, 1, 203, 0),
    (591, 59, 3, 305, 0),
    (601, 60, 2, 202, 0),
    (611, 61, 1, 103, 0),
    (621, 62, 2, 204, 0),
    (622, 62, 1, 203, 0),
    (631, 63, 1, 301, 0),
    (641, 64, 1, NULL, 0),
    (651, 65, 2, NULL, 0),
    (661, 66, 1, 201, 0),
    (671, 67, 1, 301, 0),
    (681, 68, 2, NULL, 0),
    (691, 69, 4, 206, 0),
    (701, 70, 1, 303, 0),
    (711, 71, 3, 305, 0);
SET IDENTITY_INSERT dbo.ReservationRoom OFF;

INSERT dbo.RoomOccupant ([ReservationRoomID], [GuestID]) VALUES
    (11, 1),
    (11, 3),
    (11, 4),
    (21, 2),
    (21, 5),
    (31, 1),
    (41, 1),
    (51, 2),
    (61, 2),
    (61, 3),
    (71, 1),
    (72, 6),
    (81, 1),
    (82, 6),
    (101, 6);

INSERT dbo.RoomOccupant ([ReservationRoomID], [GuestID]) VALUES
    (111, 6),
    (121, 8),
    (121, 28),
    (122, 18),
    (131, 11),
    (141, 2),
    (141, 12),
    (151, 18),
    (151, 23),
    (152, 8),
    (161, 7),
    (171, 8),
    (181, 9),
    (181, 1),
    (191, 7),
    (201, 7),
    (201, 25),
    (211, 8),
    (211, 3),
    (211, 27),
    (221, 16),
    (231, 8),
    (241, 11),
    (241, 14),
    (241, 3),
    (251, 9),
    (252, 10),
    (252, 1),
    (252, 27),
    (261, 7),
    (261, 2),
    (271, 10),
    (272, 22),
    (272, 14),
    (281, 12),
    (291, 8),
    (291, 30),
    (291, 24),
    (291, 28),
    (301, 1),
    (301, 24),
    (311, 9),
    (311, 24),
    (321, 16),
    (321, 8),
    (321, 28),
    (321, 11),
    (331, 9),
    (331, 3),
    (341, 12),
    (351, 17),
    (361, 18),
    (361, 21),
    (371, 9),
    (371, 12),
    (381, 7),
    (391, 7),
    (391, 26),
    (391, 17),
    (401, 1),
    (401, 13),
    (411, 9),
    (411, 1),
    (411, 20),
    (421, 9),
    (431, 9),
    (431, 17),
    (441, 1),
    (451, 7),
    (461, 9),
    (462, 6),
    (471, 8),
    (471, 25),
    (481, 15),
    (491, 8),
    (491, 12),
    (491, 18),
    (491, 6),
    (501, 6),
    (501, 27),
    (501, 29),
    (511, 12),
    (521, 9),
    (521, 30),
    (521, 18),
    (531, 17),
    (531, 6),
    (531, 10),
    (541, 13),
    (541, 18),
    (551, 22),
    (551, 24),
    (561, 19),
    (571, 8),
    (581, 13),
    (581, 17),
    (591, 15),
    (601, 21),
    (601, 24),
    (601, 16),
    (611, 24),
    (621, 1),
    (621, 12),
    (621, 3),
    (622, 6),
    (622, 14),
    (631, 8),
    (641, 13),
    (651, 15),
    (661, 1),
    (671, 8),
    (671, 7),
    (681, 9),
    (691, 22),
    (701, 8),
    (711, 22),
    (711, 23),
    (711, 7);

INSERT dbo.BookedNight ([ReservationRoomID], [StayDate], [BaseRoomAmount], [OccupancyAmount], [RoomDiscountAmount]) VALUES
    (11, N'2027-01-02', 300, 0, 0),
    (11, N'2027-01-03', 300, 0, 0),
    (21, N'2027-01-03', 220, 0, 0),
    (21, N'2027-01-04', 220, 0, 0),
    (31, N'2027-01-08', 200, 0, 0),
    (31, N'2027-01-09', 200, 0, 0),
    (41, N'2027-01-11', 200, 0, 0),
    (41, N'2027-01-12', 200, 0, 0),
    (51, N'2027-01-12', 220, 0, 0),
    (51, N'2027-01-13', 220, 0, 0),
    (61, N'2027-01-25', 320, 0, 0),
    (61, N'2027-01-26', 320, 0, 0),
    (71, N'2027-01-22', 200, 0, 0),
    (71, N'2027-01-23', 200, 0, 0),
    (72, N'2027-01-22', 300, 0, 0),
    (72, N'2027-01-23', 300, 0, 0),
    (81, N'2027-01-26', 200, 0, 0),
    (81, N'2027-01-27', 200, 0, 0),
    (82, N'2027-01-26', 300, 0, 0),
    (82, N'2027-01-27', 300, 0, 0),
    (91, N'2027-01-22', 240, 0, 0),
    (101, N'2027-01-17', 220, 0, 0),
    (101, N'2027-01-18', 220, 0, 0),
    (101, N'2027-01-19', 220, 0, 0);

INSERT dbo.BookedNight ([ReservationRoomID], [StayDate], [BaseRoomAmount], [OccupancyAmount], [RoomDiscountAmount]) VALUES
    (111, N'2026-01-04', 300, 0, 0),
    (111, N'2026-01-05', 300, 0, 0),
    (121, N'2026-01-04', 360, 0, 0),
    (121, N'2026-01-05', 360, 0, 0),
    (121, N'2026-01-06', 360, 0, 0),
    (122, N'2026-01-04', 260, 0, 0),
    (122, N'2026-01-05', 260, 0, 0),
    (122, N'2026-01-06', 260, 0, 0),
    (131, N'2026-01-18', 200, 0, 0),
    (131, N'2026-01-19', 200, 0, 0),
    (141, N'2026-01-25', 260, 0, 0),
    (141, N'2026-01-26', 260, 0, 0),
    (151, N'2026-02-01', 320, 0, 0),
    (151, N'2026-02-02', 320, 0, 0),
    (151, N'2026-02-03', 320, 0, 0),
    (152, N'2026-02-01', 220, 0, 0),
    (152, N'2026-02-02', 220, 0, 0),
    (152, N'2026-02-03', 220, 0, 0),
    (161, N'2026-02-20', 200, 0, 20),
    (161, N'2026-02-21', 200, 0, 20),
    (161, N'2026-02-22', 200, 0, 20),
    (171, N'2026-02-15', 220, 0, 0),
    (171, N'2026-02-16', 220, 0, 0),
    (181, N'2026-02-16', 220, 0, 0),
    (181, N'2026-02-17', 220, 0, 0),
    (191, N'2026-02-17', 220, 0, 0),
    (191, N'2026-02-18', 220, 0, 0),
    (201, N'2026-04-06', 220, 0, 0),
    (201, N'2026-04-07', 220, 0, 0),
    (211, N'2026-02-21', 300, 25, 0),
    (221, N'2026-03-07', 300, 0, 0),
    (221, N'2026-03-08', 300, 0, 0),
    (231, N'2026-03-08', 220, 0, 22),
    (231, N'2026-03-09', 220, 0, 22),
    (231, N'2026-03-10', 220, 0, 22),
    (241, N'2026-03-22', 360, 25, 0),
    (241, N'2026-03-23', 360, 25, 0),
    (251, N'2026-03-22', 260, 0, 0),
    (251, N'2026-03-23', 260, 0, 0),
    (252, N'2026-03-22', 360, 25, 0),
    (252, N'2026-03-23', 360, 25, 0),
    (261, N'2026-03-23', 220, 0, 22),
    (261, N'2026-03-24', 220, 0, 22),
    (261, N'2026-03-25', 220, 0, 22),
    (261, N'2026-03-26', 220, 0, 22),
    (271, N'2026-04-09', 300, 0, 0),
    (271, N'2026-04-10', 300, 0, 0),
    (272, N'2026-04-09', 200, 0, 0),
    (272, N'2026-04-10', 200, 0, 0),
    (281, N'2026-04-09', 320, 0, 0),
    (291, N'2026-04-09', 460, 25, 0),
    (291, N'2026-04-10', 460, 25, 0),
    (301, N'2026-04-16', 420, 0, 0),
    (301, N'2026-04-17', 420, 0, 0),
    (311, N'2026-05-07', 260, 0, 0),
    (311, N'2026-05-08', 260, 0, 0),
    (311, N'2026-05-09', 260, 0, 0),
    (311, N'2026-05-10', 260, 0, 0),
    (321, N'2026-05-10', 560, 75, 0),
    (331, N'2026-05-17', 240, 0, 0),
    (341, N'2026-05-17', 560, 0, 0),
    (351, N'2026-06-10', 300, 0, 30),
    (351, N'2026-06-11', 300, 0, 30),
    (361, N'2026-06-12', 220, 0, 0),
    (361, N'2026-06-13', 220, 0, 0),
    (371, N'2026-06-19', 320, 0, 0),
    (371, N'2026-06-20', 320, 0, 0),
    (371, N'2026-06-21', 320, 0, 0),
    (371, N'2026-06-22', 320, 0, 0),
    (381, N'2026-06-20', 200, 0, 0),
    (381, N'2026-06-21', 200, 0, 0),
    (381, N'2026-06-22', 200, 0, 0),
    (391, N'2026-07-03', 320, 50, 0),
    (391, N'2026-07-04', 320, 50, 0),
    (391, N'2026-07-05', 320, 50, 0),
    (391, N'2026-07-06', 320, 50, 0),
    (401, N'2026-07-04', 200, 0, 0),
    (401, N'2026-07-05', 200, 0, 0),
    (401, N'2026-07-06', 200, 0, 0),
    (401, N'2026-07-07', 200, 0, 0),
    (411, N'2026-07-13', 300, 50, 0),
    (411, N'2026-07-14', 300, 50, 0),
    (411, N'2026-07-15', 300, 50, 0),
    (421, N'2026-07-25', 200, 0, 0),
    (421, N'2026-07-26', 200, 0, 0),
    (421, N'2026-07-27', 200, 0, 0),
    (431, N'2026-08-03', 220, 0, 0),
    (431, N'2026-08-04', 220, 0, 0),
    (431, N'2026-08-05', 220, 0, 0),
    (441, N'2026-08-13', 340, 0, 34),
    (441, N'2026-08-14', 340, 0, 34),
    (441, N'2026-08-15', 340, 0, 34),
    (451, N'2026-08-18', 200, 0, 0),
    (451, N'2026-08-19', 200, 0, 0),
    (461, N'2026-08-19', 420, 0, 0),
    (462, N'2026-08-19', 220, 0, 0),
    (471, N'2026-09-05', 200, 0, 0),
    (481, N'2026-09-14', 420, 0, 0),
    (481, N'2026-09-15', 420, 0, 0),
    (491, N'2026-09-19', 440, 100, 0),
    (491, N'2026-09-20', 440, 100, 0),
    (501, N'2026-09-21', 500, 0, 0),
    (501, N'2026-09-22', 500, 0, 0),
    (511, N'2026-09-23', 200, 0, 0),
    (511, N'2026-09-24', 200, 0, 0),
    (511, N'2026-09-25', 200, 0, 0),
    (511, N'2026-09-26', 200, 0, 0),
    (521, N'2026-10-04', 320, 0, 0),
    (521, N'2026-10-05', 320, 0, 0),
    (521, N'2026-10-06', 320, 0, 0),
    (521, N'2026-10-07', 320, 0, 0),
    (531, N'2026-10-11', 340, 50, 39),
    (531, N'2026-10-12', 340, 50, 39),
    (531, N'2026-10-13', 340, 50, 39),
    (541, N'2026-10-15', 440, 0, 0),
    (541, N'2026-10-16', 440, 0, 0),
    (551, N'2026-10-23', 200, 0, 0),
    (551, N'2026-10-24', 200, 0, 0),
    (561, N'2026-11-04', 200, 0, 0),
    (561, N'2026-11-05', 200, 0, 0),
    (561, N'2026-11-06', 200, 0, 0),
    (571, N'2026-11-05', 340, 0, 0),
    (571, N'2026-11-06', 340, 0, 0),
    (581, N'2026-11-08', 220, 0, 22),
    (581, N'2026-11-09', 220, 0, 22),
    (591, N'2026-11-21', 440, 0, 0),
    (591, N'2026-11-22', 440, 0, 0),
    (591, N'2026-11-23', 440, 0, 0),
    (601, N'2026-12-05', 320, 50, 0),
    (601, N'2026-12-06', 320, 50, 0),
    (611, N'2026-12-07', 200, 0, 0),
    (611, N'2026-12-08', 200, 0, 0),
    (621, N'2026-12-07', 320, 25, 34.5),
    (621, N'2026-12-08', 320, 25, 34.5),
    (622, N'2026-12-07', 220, 0, 22),
    (622, N'2026-12-08', 220, 0, 22),
    (631, N'2026-12-21', 288, 0, 0),
    (631, N'2026-12-22', 288, 0, 0),
    (641, N'2027-02-09', 200, 0, 20),
    (651, N'2027-02-13', 340, 0, 34),
    (651, N'2027-02-14', 340, 0, 34),
    (651, N'2027-02-15', 340, 0, 34),
    (651, N'2027-02-16', 340, 0, 34),
    (661, N'2027-02-19', 220, 0, 0),
    (661, N'2027-02-20', 220, 0, 0),
    (671, N'2027-02-20', 240, 0, 0),
    (671, N'2027-02-21', 240, 0, 0),
    (681, N'2027-02-23', 320, 0, 0),
    (681, N'2027-02-24', 320, 0, 0),
    (691, N'2027-03-03', 520, 0, 0),
    (691, N'2027-03-04', 520, 0, 0),
    (701, N'2027-03-21', 240, 0, 0),
    (701, N'2027-03-22', 240, 0, 0),
    (701, N'2027-03-23', 240, 0, 0),
    (701, N'2027-03-24', 240, 0, 0),
    (711, N'2027-03-22', 440, 50, 49),
    (711, N'2027-03-23', 440, 50, 49);

SET IDENTITY_INSERT dbo.ServicePurchase ON;
INSERT dbo.ServicePurchase ([ServicePurchaseID], [ReservationID], [HotelServiceID], [PurchasedAt], [ServiceAt], [Quantity], [UnitPriceCharged], [Status]) VALUES
    (1, 1, 11, N'2027-01-01T10:00:00', N'2027-01-03T08:00:00', 2, 25, N'DELIVERED'),
    (2, 1, 12, N'2027-01-01T10:00:00', N'2027-01-02T16:00:00', 1, 20, N'DELIVERED'),
    (3, 2, 23, N'2027-01-01T10:00:00', N'2027-01-03T15:30:00', 1, 100, N'DELIVERED'),
    (4, 6, 21, N'2027-01-01T10:00:00', N'2027-01-26T08:00:00', 2, 25, N'BOOKED'),
    (5, 8, 11, N'2026-12-22T10:00:00', N'2027-01-27T08:00:00', 2, 25, N'BOOKED');
SET IDENTITY_INSERT dbo.ServicePurchase OFF;

SET IDENTITY_INSERT dbo.ServicePurchase ON;
INSERT dbo.ServicePurchase ([ServicePurchaseID], [ReservationID], [HotelServiceID], [PurchasedAt], [ServiceAt], [Quantity], [UnitPriceCharged], [Status]) VALUES
    (6, 11, 13, N'2025-11-17T17:00:00', N'2026-01-05T16:00:00', 1, 100, N'DELIVERED'),
    (7, 12, 43, N'2025-11-13T11:00:00', N'2026-01-05T16:00:00', 1, 110, N'DELIVERED'),
    (8, 12, 44, N'2025-11-13T11:00:00', N'2026-01-05T16:00:00', 1, 130, N'DELIVERED'),
    (9, 23, 23, N'2025-12-27T19:00:00', N'2026-03-09T16:00:00', 1, 100, N'DELIVERED'),
    (10, 25, 42, N'2026-03-12T21:00:00', N'2026-03-23T16:00:00', 2, 20, N'DELIVERED'),
    (11, 25, 43, N'2026-03-12T21:00:00', N'2026-03-23T16:00:00', 1, 110, N'DELIVERED'),
    (12, 27, 14, N'2026-02-13T11:00:00', N'2026-04-10T16:00:00', 1, 120, N'DELIVERED'),
    (13, 29, 44, N'2026-04-02T11:00:00', N'2026-04-10T16:00:00', 2, 130, N'DELIVERED'),
    (14, 37, 23, N'2026-06-06T22:00:00', N'2026-06-20T16:00:00', 1, 100, N'DELIVERED'),
    (15, 38, 12, N'2026-04-16T10:00:00', N'2026-06-21T16:00:00', 3, 20, N'DELIVERED'),
    (16, 39, 21, N'2026-06-15T15:00:00', N'2026-07-04T08:00:00', 12, 25, N'DELIVERED'),
    (17, 40, 11, N'2026-05-13T12:00:00', N'2026-07-05T08:00:00', 8, 25, N'DELIVERED'),
    (18, 41, 13, N'2026-06-22T13:00:00', N'2026-07-14T16:00:00', 1, 100, N'DELIVERED'),
    (19, 44, 33, N'2026-06-03T21:00:00', N'2026-08-14T16:00:00', 1, 100, N'DELIVERED'),
    (20, 55, 11, N'2026-09-12T12:00:00', N'2026-10-24T08:00:00', 4, 25, N'DELIVERED'),
    (21, 56, 14, N'2026-10-16T12:00:00', N'2026-11-05T16:00:00', 1, 120, N'DELIVERED'),
    (22, 62, 22, N'2026-11-12T15:00:00', N'2026-12-08T16:00:00', 2, 20, N'DELIVERED'),
    (23, 66, 21, N'2026-12-20T17:00:00', N'2027-02-20T08:00:00', 2, 25, N'BOOKED'),
    (24, 69, 21, N'2026-12-26T15:00:00', N'2027-03-04T08:00:00', 2, 25, N'BOOKED'),
    (25, 70, 31, N'2027-02-19T09:00:00', N'2027-03-22T08:00:00', 2, 25, N'BOOKED'),
    (26, 71, 31, N'2027-03-03T20:00:00', N'2027-03-23T08:00:00', 2, 25, N'BOOKED');
SET IDENTITY_INSERT dbo.ServicePurchase OFF;

SET IDENTITY_INSERT dbo.EquipmentAllocation ON;
INSERT dbo.EquipmentAllocation ([EquipmentAllocationID], [ReservationRoomID], [HotelEquipmentID], [StartAt], [EndAt], [Quantity], [NightlyUnitPriceCharged], [Status]) VALUES
    (1, 11, 12, N'2027-01-02T15:00:00', N'2027-01-04T11:00:00', 1, 0, N'USED'),
    (2, 81, 11, N'2027-01-26T15:00:00', N'2027-01-28T11:00:00', 1, 40, N'RESERVED');
SET IDENTITY_INSERT dbo.EquipmentAllocation OFF;

SET IDENTITY_INSERT dbo.EquipmentAllocation ON;
INSERT dbo.EquipmentAllocation ([EquipmentAllocationID], [ReservationRoomID], [HotelEquipmentID], [StartAt], [EndAt], [Quantity], [NightlyUnitPriceCharged], [Status]) VALUES
    (3, 121, 41, N'2026-01-04T15:00:00', N'2026-01-07T11:00:00', 1, 40, N'USED'),
    (4, 191, 21, N'2026-02-17T15:00:00', N'2026-02-19T11:00:00', 1, 40, N'USED'),
    (5, 311, 41, N'2026-05-07T15:00:00', N'2026-05-11T11:00:00', 1, 40, N'USED');
SET IDENTITY_INSERT dbo.EquipmentAllocation OFF;

INSERT dbo.ReservationDateChange ([ReservationID], [ChangedAt], [OldCheckInAt], [OldCheckOutAt], [NewCheckInAt], [NewCheckOutAt], [OldNetRoomTotal], [NewNetRoomTotal], [Reason]) VALUES
    (6, N'2027-01-06T09:00:00', N'2027-01-23T15:00:00', N'2027-01-25T11:00:00', N'2027-01-25T15:00:00', N'2027-01-27T11:00:00', 640, 640, N'Moved two days');

INSERT dbo.ReservationDateChange ([ReservationID], [ChangedAt], [OldCheckInAt], [OldCheckOutAt], [NewCheckInAt], [NewCheckOutAt], [OldNetRoomTotal], [NewNetRoomTotal], [Reason]) VALUES
    (13, N'2025-12-03T11:00:00', N'2026-01-20T15:00:00', N'2026-01-22T11:00:00', N'2026-01-18T15:00:00', N'2026-01-20T11:00:00', 400, 400, N'Guest moved travel dates'),
    (15, N'2026-01-07T13:00:00', N'2026-01-29T15:00:00', N'2026-02-01T11:00:00', N'2026-02-01T15:00:00', N'2026-02-04T11:00:00', 1620, 1620, N'Guest moved travel dates'),
    (31, N'2026-03-11T12:00:00', N'2026-05-09T15:00:00', N'2026-05-13T11:00:00', N'2026-05-07T15:00:00', N'2026-05-11T11:00:00', 1040, 1040, N'Guest moved travel dates'),
    (37, N'2026-06-07T20:00:00', N'2026-06-16T15:00:00', N'2026-06-20T11:00:00', N'2026-06-19T15:00:00', N'2026-06-23T11:00:00', 1280, 1280, N'Guest moved travel dates'),
    (47, N'2026-06-24T08:00:00', N'2026-09-08T15:00:00', N'2026-09-09T11:00:00', N'2026-09-05T15:00:00', N'2026-09-06T11:00:00', 200, 200, N'Guest moved travel dates'),
    (48, N'2026-09-10T14:00:00', N'2026-09-16T15:00:00', N'2026-09-18T11:00:00', N'2026-09-14T15:00:00', N'2026-09-16T11:00:00', 840, 840, N'Guest moved travel dates'),
    (62, N'2026-11-13T13:00:00', N'2026-11-30T15:00:00', N'2026-12-02T11:00:00', N'2026-12-07T15:00:00', N'2026-12-09T11:00:00', 1017, 1017, N'Guest moved travel dates'),
    (67, N'2026-12-11T20:00:00', N'2027-02-17T15:00:00', N'2027-02-19T11:00:00', N'2027-02-20T15:00:00', N'2027-02-22T11:00:00', 480, 480, N'Guest moved travel dates');

INSERT dbo.RoomCategoryChange ([ReservationRoomID], [ChangedAt], [OldCategoryID], [NewCategoryID], [OldRoomID], [NewRoomID], [OldNetRoomTotal], [NewNetRoomTotal], [Reason]) VALUES
    (61, N'2027-01-05T09:00:00', 1, 2, 203, 202, 440, 640, N'Upgrade');

INSERT dbo.RoomCategoryChange ([ReservationRoomID], [ChangedAt], [OldCategoryID], [NewCategoryID], [OldRoomID], [NewRoomID], [OldNetRoomTotal], [NewNetRoomTotal], [Reason]) VALUES
    (291, N'2026-04-02T14:00:00', 2, 3, NULL, 405, 720, 920, N'Needed more space'),
    (371, N'2026-06-07T01:00:00', 1, 2, NULL, 202, 880, 1280, N'Needed more space'),
    (411, N'2026-06-22T16:00:00', 1, 2, NULL, 102, 600, 900, N'Upgrade requested'),
    (441, N'2026-06-04T00:00:00', 1, 2, NULL, 302, 720, 1020, N'Upgrade requested');

INSERT dbo.Cancellation ([ReservationID], [CancelledAt], [ChargeAmount], [Reason]) VALUES
    (3, N'2027-01-07T15:00:00', 200, N'Sample late cancellation'),
    (4, N'2027-01-09T15:00:00', 0, N'Sample exactly 48 hours');

INSERT dbo.Cancellation ([ReservationID], [CancelledAt], [ChargeAmount], [Reason]) VALUES
    (16, N'2026-02-08T15:00:00', 0, N'Change of plans'),
    (20, N'2026-04-05T09:00:00', 220, N'Late cancellation'),
    (26, N'2026-03-22T04:00:00', 198, N'Late cancellation'),
    (32, N'2026-05-07T15:00:00', 0, N'Change of plans'),
    (34, N'2026-04-28T15:00:00', 0, N'Change of plans'),
    (35, N'2026-05-25T15:00:00', 0, N'Change of plans'),
    (36, N'2026-06-05T21:00:00', 0, N'Change of plans'),
    (43, N'2026-08-02T19:00:00', 220, N'Late cancellation'),
    (46, N'2026-08-19T00:00:00', 640, N'Late cancellation'),
    (54, N'2026-09-28T15:00:00', 0, N'Change of plans'),
    (58, N'2026-11-07T14:00:00', 198, N'Late cancellation');

INSERT dbo.NoShow ([ReservationID], [RecordedAt], [ChargeAmount], [Notes]) VALUES
    (5, N'2027-01-12T22:01:00', 220, N'Half the agreed two-night price');

INSERT dbo.NoShow ([ReservationID], [RecordedAt], [ChargeAmount], [Notes]) VALUES
    (28, N'2026-04-09T22:01:00', 0, N'Guest did not arrive by deadline'),
    (45, N'2026-08-18T22:01:00', 200, N'Guest did not arrive by deadline'),
    (50, N'2026-09-21T22:01:00', 500, N'Guest did not arrive by deadline');

SET IDENTITY_INSERT dbo.Bill ON;
INSERT dbo.Bill ([BillID], [ReservationID], [CreatedAt], [FinalisedAt]) VALUES
    (1, 1, N'2027-01-04T23:00:00', N'2027-01-04T23:00:00'),
    (2, 2, N'2027-01-05T23:00:00', N'2027-01-05T23:00:00'),
    (3, 3, N'2027-01-07T23:00:00', N'2027-01-07T23:00:00'),
    (5, 5, N'2027-01-12T23:00:00', N'2027-01-12T23:00:00');
SET IDENTITY_INSERT dbo.Bill OFF;

SET IDENTITY_INSERT dbo.Bill ON;
INSERT dbo.Bill ([BillID], [ReservationID], [CreatedAt], [FinalisedAt]) VALUES
    (11, 11, N'2026-01-06T10:20:00', N'2026-01-06T10:20:00'),
    (12, 12, N'2026-01-07T11:05:00', N'2026-01-07T11:05:00'),
    (13, 13, N'2026-01-20T10:20:00', N'2026-01-20T10:20:00'),
    (14, 14, N'2026-01-27T10:50:00', N'2026-01-27T10:50:00'),
    (15, 15, N'2026-02-04T10:20:00', N'2026-02-04T10:20:00'),
    (17, 17, N'2026-02-17T10:50:00', N'2026-02-17T10:50:00'),
    (18, 18, N'2026-02-18T09:35:00', N'2026-02-18T09:35:00'),
    (19, 19, N'2026-02-19T09:35:00', N'2026-02-19T09:35:00'),
    (20, 20, N'2026-04-05T09:05:00', N'2026-04-05T09:05:00'),
    (21, 21, N'2026-02-22T10:50:00', N'2026-02-22T10:50:00'),
    (22, 22, N'2026-03-09T10:50:00', N'2026-03-09T10:50:00'),
    (23, 23, N'2026-03-11T10:50:00', N'2026-03-11T10:50:00'),
    (24, 24, N'2026-03-24T11:05:00', N'2026-03-24T11:05:00'),
    (25, 25, N'2026-03-24T11:05:00', N'2026-03-24T11:05:00'),
    (26, 26, N'2026-03-22T04:05:00', N'2026-03-22T04:05:00'),
    (27, 27, N'2026-04-11T10:20:00', N'2026-04-11T10:20:00'),
    (29, 29, N'2026-04-11T09:35:00', N'2026-04-11T09:35:00'),
    (30, 30, N'2026-04-18T10:20:00', N'2026-04-18T10:20:00'),
    (31, 31, N'2026-05-11T11:05:00', N'2026-05-11T11:05:00'),
    (33, 33, N'2026-05-18T11:05:00', N'2026-05-18T11:05:00'),
    (37, 37, N'2026-06-23T11:05:00', N'2026-06-23T11:05:00'),
    (38, 38, N'2026-06-23T10:50:00', N'2026-06-23T10:50:00'),
    (39, 39, N'2026-07-07T11:05:00', N'2026-07-07T11:05:00'),
    (40, 40, N'2026-07-08T09:35:00', N'2026-07-08T09:35:00'),
    (41, 41, N'2026-07-16T11:05:00', N'2026-07-16T11:05:00'),
    (42, 42, N'2026-07-28T11:05:00', N'2026-07-28T11:05:00'),
    (43, 43, N'2026-08-02T19:05:00', N'2026-08-02T19:05:00'),
    (44, 44, N'2026-08-16T10:20:00', N'2026-08-16T10:20:00'),
    (45, 45, N'2026-08-18T23:00:00', N'2026-08-18T23:00:00'),
    (46, 46, N'2026-08-19T00:05:00', N'2026-08-19T00:05:00'),
    (47, 47, N'2026-09-06T10:20:00', N'2026-09-06T10:20:00'),
    (48, 48, N'2026-09-16T11:05:00', N'2026-09-16T11:05:00'),
    (49, 49, N'2026-09-21T11:05:00', N'2026-09-21T11:05:00'),
    (50, 50, N'2026-09-21T23:00:00', N'2026-09-21T23:00:00'),
    (51, 51, N'2026-09-27T10:20:00', N'2026-09-27T10:20:00'),
    (52, 52, N'2026-10-08T11:05:00', N'2026-10-08T11:05:00'),
    (53, 53, N'2026-10-14T11:05:00', N'2026-10-14T11:05:00'),
    (55, 55, N'2026-10-25T10:50:00', N'2026-10-25T10:50:00'),
    (56, 56, N'2026-11-07T10:20:00', N'2026-11-07T10:20:00'),
    (57, 57, N'2026-11-07T10:50:00', N'2026-11-07T10:50:00'),
    (58, 58, N'2026-11-07T14:05:00', N'2026-11-07T14:05:00'),
    (59, 59, N'2026-11-24T09:35:00', N'2026-11-24T09:35:00'),
    (60, 60, N'2026-12-07T10:20:00', N'2026-12-07T10:20:00'),
    (61, 61, N'2026-12-09T10:20:00', N'2026-12-09T10:20:00'),
    (62, 62, N'2026-12-09T11:05:00', N'2026-12-09T11:05:00'),
    (63, 63, N'2026-12-23T10:50:00', N'2026-12-23T10:50:00');
SET IDENTITY_INSERT dbo.Bill OFF;

SET IDENTITY_INSERT dbo.BillLine ON;
INSERT dbo.BillLine ([BillLineID], [BillID], [LineType], [Description], [PostingKey], [Quantity], [UnitAmount], [PostedAt]) VALUES
    (11, 1, N'ROOM', N'ROOM', N'SEED:1', 1, 600, N'2027-01-04T23:00:00'),
    (12, 1, N'SERVICE', N'SERVICE', N'SEED:2', 1, 50, N'2027-01-04T23:00:00'),
    (13, 1, N'SERVICE', N'SERVICE', N'SEED:3', 1, 20, N'2027-01-04T23:00:00'),
    (14, 1, N'DISCOUNT', N'DISCOUNT', N'SEED:4', 1, -20, N'2027-01-04T23:00:00'),
    (21, 2, N'ROOM', N'ROOM', N'SEED:1', 1, 440, N'2027-01-05T23:00:00'),
    (22, 2, N'SERVICE', N'SERVICE', N'SEED:2', 1, 100, N'2027-01-05T23:00:00'),
    (31, 3, N'PENALTY', N'Cancellation charge', N'CANCELLATION:3', 1, 200, N'2027-01-07T23:00:00'),
    (51, 5, N'PENALTY', N'No-show charge', N'NOSHOW:5', 1, 220, N'2027-01-12T23:00:00');
SET IDENTITY_INSERT dbo.BillLine OFF;

SET IDENTITY_INSERT dbo.BillLine ON;
INSERT dbo.BillLine ([BillLineID], [BillID], [LineType], [Description], [PostingKey], [Quantity], [UnitAmount], [PostedAt]) VALUES
    (1101, 11, N'ROOM', N'Room charges', N'SEED:1', 1, 600, N'2026-01-06T10:20:00'),
    (1102, 11, N'SERVICE', N'Service', N'SEED:2', 1, 100, N'2026-01-06T10:20:00'),
    (1201, 12, N'ROOM', N'Room charges', N'SEED:1', 1, 1860, N'2026-01-07T11:05:00'),
    (1202, 12, N'SERVICE', N'Service', N'SEED:2', 1, 110, N'2026-01-07T11:05:00'),
    (1203, 12, N'SERVICE', N'Service', N'SEED:3', 1, 130, N'2026-01-07T11:05:00'),
    (1204, 12, N'EQUIPMENT', N'Extra bed', N'SEED:4', 3, 40, N'2026-01-07T11:05:00'),
    (1301, 13, N'ROOM', N'Room charges', N'SEED:1', 1, 400, N'2026-01-20T10:20:00'),
    (1401, 14, N'ROOM', N'Room charges', N'SEED:1', 1, 520, N'2026-01-27T10:50:00'),
    (1501, 15, N'ROOM', N'Room charges', N'SEED:1', 1, 1620, N'2026-02-04T10:20:00'),
    (1701, 17, N'ROOM', N'Room charges', N'SEED:1', 1, 440, N'2026-02-17T10:50:00'),
    (1801, 18, N'ROOM', N'Room charges', N'SEED:1', 1, 440, N'2026-02-18T09:35:00'),
    (1901, 19, N'ROOM', N'Room charges', N'SEED:1', 1, 440, N'2026-02-19T09:35:00'),
    (1902, 19, N'EQUIPMENT', N'Extra bed', N'SEED:2', 2, 40, N'2026-02-19T09:35:00'),
    (2001, 20, N'PENALTY', N'Cancellation charge', N'CANCELLATION:20', 1, 220, N'2026-04-05T09:05:00'),
    (2101, 21, N'ROOM', N'Room charges', N'SEED:1', 1, 325, N'2026-02-22T10:50:00'),
    (2201, 22, N'ROOM', N'Room charges', N'SEED:1', 1, 600, N'2026-03-09T10:50:00'),
    (2301, 23, N'ROOM', N'Room charges', N'SEED:1', 1, 660, N'2026-03-11T10:50:00'),
    (2302, 23, N'SERVICE', N'Service', N'SEED:2', 1, 100, N'2026-03-11T10:50:00'),
    (2303, 23, N'DISCOUNT', N'10% promotion', N'SEED:3', 1, -66, N'2026-03-11T10:50:00'),
    (2401, 24, N'ROOM', N'Room charges', N'SEED:1', 1, 770, N'2026-03-24T11:05:00'),
    (2501, 25, N'ROOM', N'Room charges', N'SEED:1', 1, 1290, N'2026-03-24T11:05:00'),
    (2502, 25, N'SERVICE', N'Service', N'SEED:2', 2, 20, N'2026-03-24T11:05:00'),
    (2503, 25, N'SERVICE', N'Service', N'SEED:3', 1, 110, N'2026-03-24T11:05:00'),
    (2601, 26, N'PENALTY', N'Cancellation charge', N'CANCELLATION:26', 1, 198, N'2026-03-22T04:05:00'),
    (2701, 27, N'ROOM', N'Room charges', N'SEED:1', 1, 1000, N'2026-04-11T10:20:00'),
    (2702, 27, N'SERVICE', N'Service', N'SEED:2', 1, 120, N'2026-04-11T10:20:00'),
    (2901, 29, N'ROOM', N'Room charges', N'SEED:1', 1, 970, N'2026-04-11T09:35:00'),
    (2902, 29, N'SERVICE', N'Service', N'SEED:2', 2, 130, N'2026-04-11T09:35:00'),
    (3001, 30, N'ROOM', N'Room charges', N'SEED:1', 1, 840, N'2026-04-18T10:20:00'),
    (3101, 31, N'ROOM', N'Room charges', N'SEED:1', 1, 1040, N'2026-05-11T11:05:00'),
    (3102, 31, N'EQUIPMENT', N'Extra bed', N'SEED:2', 4, 40, N'2026-05-11T11:05:00'),
    (3301, 33, N'ROOM', N'Room charges', N'SEED:1', 1, 240, N'2026-05-18T11:05:00'),
    (3701, 37, N'ROOM', N'Room charges', N'SEED:1', 1, 1280, N'2026-06-23T11:05:00'),
    (3702, 37, N'SERVICE', N'Service', N'SEED:2', 1, 100, N'2026-06-23T11:05:00'),
    (3703, 37, N'OTHER', N'Minibar', N'SEED:3', 1, 32, N'2026-06-23T11:05:00'),
    (3801, 38, N'ROOM', N'Room charges', N'SEED:1', 1, 600, N'2026-06-23T10:50:00'),
    (3802, 38, N'SERVICE', N'Service', N'SEED:2', 3, 20, N'2026-06-23T10:50:00'),
    (3803, 38, N'OTHER', N'Minibar', N'SEED:3', 1, 32, N'2026-06-23T10:50:00'),
    (3901, 39, N'ROOM', N'Room charges', N'SEED:1', 1, 1480, N'2026-07-07T11:05:00'),
    (3902, 39, N'SERVICE', N'Service', N'SEED:2', 12, 25, N'2026-07-07T11:05:00'),
    (3903, 39, N'OTHER', N'Minibar', N'SEED:3', 1, 18, N'2026-07-07T11:05:00'),
    (4001, 40, N'ROOM', N'Room charges', N'SEED:1', 1, 800, N'2026-07-08T09:35:00'),
    (4002, 40, N'SERVICE', N'Service', N'SEED:2', 8, 25, N'2026-07-08T09:35:00'),
    (4101, 41, N'ROOM', N'Room charges', N'SEED:1', 1, 1050, N'2026-07-16T11:05:00'),
    (4102, 41, N'SERVICE', N'Service', N'SEED:2', 1, 100, N'2026-07-16T11:05:00'),
    (4201, 42, N'ROOM', N'Room charges', N'SEED:1', 1, 600, N'2026-07-28T11:05:00'),
    (4301, 43, N'PENALTY', N'Cancellation charge', N'CANCELLATION:43', 1, 220, N'2026-08-02T19:05:00'),
    (4401, 44, N'ROOM', N'Room charges', N'SEED:1', 1, 1020, N'2026-08-16T10:20:00'),
    (4402, 44, N'SERVICE', N'Service', N'SEED:2', 1, 100, N'2026-08-16T10:20:00'),
    (4403, 44, N'DISCOUNT', N'10% promotion', N'SEED:3', 1, -102, N'2026-08-16T10:20:00'),
    (4501, 45, N'PENALTY', N'No-show charge', N'NOSHOW:45', 1, 200, N'2026-08-18T23:00:00'),
    (4601, 46, N'PENALTY', N'Cancellation charge', N'CANCELLATION:46', 1, 640, N'2026-08-19T00:05:00'),
    (4701, 47, N'ROOM', N'Room charges', N'SEED:1', 1, 200, N'2026-09-06T10:20:00'),
    (4801, 48, N'ROOM', N'Room charges', N'SEED:1', 1, 840, N'2026-09-16T11:05:00'),
    (4901, 49, N'ROOM', N'Room charges', N'SEED:1', 1, 1080, N'2026-09-21T11:05:00'),
    (5001, 50, N'PENALTY', N'No-show charge', N'NOSHOW:50', 1, 500, N'2026-09-21T23:00:00'),
    (5101, 51, N'ROOM', N'Room charges', N'SEED:1', 1, 800, N'2026-09-27T10:20:00'),
    (5201, 52, N'ROOM', N'Room charges', N'SEED:1', 1, 1280, N'2026-10-08T11:05:00'),
    (5301, 53, N'ROOM', N'Room charges', N'SEED:1', 1, 1170, N'2026-10-14T11:05:00'),
    (5302, 53, N'DISCOUNT', N'10% promotion', N'SEED:2', 1, -117, N'2026-10-14T11:05:00'),
    (5501, 55, N'ROOM', N'Room charges', N'SEED:1', 1, 400, N'2026-10-25T10:50:00'),
    (5502, 55, N'SERVICE', N'Service', N'SEED:2', 4, 25, N'2026-10-25T10:50:00'),
    (5601, 56, N'ROOM', N'Room charges', N'SEED:1', 1, 600, N'2026-11-07T10:20:00'),
    (5602, 56, N'SERVICE', N'Service', N'SEED:2', 1, 120, N'2026-11-07T10:20:00'),
    (5701, 57, N'ROOM', N'Room charges', N'SEED:1', 1, 680, N'2026-11-07T10:50:00'),
    (5702, 57, N'OTHER', N'Minibar', N'SEED:2', 1, 45, N'2026-11-07T10:50:00'),
    (5801, 58, N'PENALTY', N'Cancellation charge', N'CANCELLATION:58', 1, 198, N'2026-11-07T14:05:00'),
    (5901, 59, N'ROOM', N'Room charges', N'SEED:1', 1, 1320, N'2026-11-24T09:35:00'),
    (6001, 60, N'ROOM', N'Room charges', N'SEED:1', 1, 740, N'2026-12-07T10:20:00'),
    (6101, 61, N'ROOM', N'Room charges', N'SEED:1', 1, 400, N'2026-12-09T10:20:00'),
    (6201, 62, N'ROOM', N'Room charges', N'SEED:1', 1, 1130, N'2026-12-09T11:05:00'),
    (6202, 62, N'SERVICE', N'Service', N'SEED:2', 2, 20, N'2026-12-09T11:05:00'),
    (6203, 62, N'DISCOUNT', N'10% promotion', N'SEED:3', 1, -113, N'2026-12-09T11:05:00'),
    (6301, 63, N'ROOM', N'Room charges', N'SEED:1', 1, 576, N'2026-12-23T10:50:00');
SET IDENTITY_INSERT dbo.BillLine OFF;

SET IDENTITY_INSERT dbo.Payment ON;
INSERT dbo.Payment ([PaymentID], [BillID], [TransactionAt], [TransactionType], [Amount], [PaymentMethod], [ReferenceNo], [OriginalPaymentID]) VALUES
    (1, 1, N'2027-01-04T23:00:00', N'PAYMENT', 650, N'CARD', N'DEMO-1', NULL),
    (2, 2, N'2027-01-05T23:00:00', N'PAYMENT', 300, N'CARD', N'DEMO-2', NULL),
    (3, 2, N'2027-01-06T10:00:00', N'REFUND', 50, N'CARD', N'DEMO-3', 2),
    (4, 3, N'2027-01-07T23:00:00', N'PAYMENT', 200, N'CASH', N'DEMO-4', NULL);
SET IDENTITY_INSERT dbo.Payment OFF;

SET IDENTITY_INSERT dbo.Payment ON;
INSERT dbo.Payment ([PaymentID], [BillID], [TransactionAt], [TransactionType], [Amount], [PaymentMethod], [ReferenceNo], [OriginalPaymentID]) VALUES
    (5, 11, N'2026-01-06T10:20:00', N'PAYMENT', 700, N'CARD', N'DEMO-5', NULL),
    (6, 12, N'2026-01-07T11:05:00', N'PAYMENT', 2220, N'CARD', N'DEMO-6', NULL),
    (7, 13, N'2026-01-20T10:20:00', N'PAYMENT', 400, N'E_WALLET', N'DEMO-7', NULL),
    (8, 14, N'2026-01-27T10:50:00', N'PAYMENT', 416, N'BANK_TRANSFER', N'DEMO-8', NULL),
    (9, 15, N'2026-02-04T10:20:00', N'PAYMENT', 1620, N'CARD', N'DEMO-9', NULL),
    (10, 17, N'2026-02-17T10:50:00', N'PAYMENT', 440, N'CASH', N'DEMO-10', NULL),
    (11, 18, N'2026-02-18T09:35:00', N'PAYMENT', 352, N'CARD', N'DEMO-11', NULL),
    (12, 19, N'2026-02-19T09:35:00', N'PAYMENT', 520, N'CARD', N'DEMO-12', NULL),
    (13, 20, N'2026-04-05T09:05:00', N'PAYMENT', 220, N'BANK_TRANSFER', N'DEMO-13', NULL),
    (14, 21, N'2026-02-22T10:50:00', N'PAYMENT', 325, N'CASH', N'DEMO-14', NULL),
    (15, 22, N'2026-03-09T10:50:00', N'PAYMENT', 600, N'CARD', N'DEMO-15', NULL),
    (16, 23, N'2026-03-11T10:50:00', N'PAYMENT', 694, N'CASH', N'DEMO-16', NULL),
    (17, 24, N'2026-03-24T11:05:00', N'PAYMENT', 770, N'E_WALLET', N'DEMO-17', NULL),
    (18, 25, N'2026-03-24T11:05:00', N'PAYMENT', 1440, N'BANK_TRANSFER', N'DEMO-18', NULL),
    (19, 26, N'2026-03-22T04:05:00', N'PAYMENT', 198, N'CASH', N'DEMO-19', NULL),
    (20, 27, N'2026-04-11T10:20:00', N'PAYMENT', 1120, N'BANK_TRANSFER', N'DEMO-20', NULL),
    (21, 29, N'2026-04-11T09:35:00', N'PAYMENT', 1230, N'E_WALLET', N'DEMO-21', NULL),
    (22, 30, N'2026-04-18T10:20:00', N'PAYMENT', 840, N'CASH', N'DEMO-22', NULL),
    (23, 31, N'2026-05-11T11:05:00', N'PAYMENT', 600, N'CARD', N'DEMO-23', NULL),
    (24, 33, N'2026-05-18T11:05:00', N'PAYMENT', 192, N'BANK_TRANSFER', N'DEMO-24', NULL),
    (25, 37, N'2026-06-23T11:05:00', N'PAYMENT', 1412, N'CASH', N'DEMO-25', NULL),
    (26, 38, N'2026-06-23T10:50:00', N'PAYMENT', 692, N'CASH', N'DEMO-26', NULL),
    (27, 39, N'2026-07-07T11:05:00', N'PAYMENT', 1798, N'CARD', N'DEMO-27', NULL),
    (28, 40, N'2026-07-08T09:35:00', N'PAYMENT', 500, N'CARD', N'DEMO-28', NULL),
    (29, 41, N'2026-07-16T11:05:00', N'PAYMENT', 1150, N'BANK_TRANSFER', N'DEMO-29', NULL),
    (30, 42, N'2026-07-28T11:05:00', N'PAYMENT', 600, N'BANK_TRANSFER', N'DEMO-30', NULL),
    (31, 43, N'2026-08-02T19:05:00', N'PAYMENT', 220, N'CASH', N'DEMO-31', NULL),
    (32, 44, N'2026-08-16T10:20:00', N'PAYMENT', 1018, N'E_WALLET', N'DEMO-32', NULL),
    (33, 45, N'2026-08-18T23:00:00', N'PAYMENT', 200, N'E_WALLET', N'DEMO-33', NULL),
    (34, 46, N'2026-08-19T00:05:00', N'PAYMENT', 640, N'CARD', N'DEMO-34', NULL),
    (35, 47, N'2026-09-06T10:20:00', N'PAYMENT', 200, N'CASH', N'DEMO-35', NULL),
    (36, 48, N'2026-09-16T11:05:00', N'PAYMENT', 840, N'CARD', N'DEMO-36', NULL),
    (37, 49, N'2026-09-21T11:05:00', N'PAYMENT', 1080, N'CARD', N'DEMO-37', NULL),
    (38, 50, N'2026-09-21T23:00:00', N'PAYMENT', 500, N'CARD', N'DEMO-38', NULL),
    (39, 51, N'2026-09-27T10:20:00', N'PAYMENT', 800, N'BANK_TRANSFER', N'DEMO-39', NULL),
    (40, 52, N'2026-10-08T11:05:00', N'PAYMENT', 1280, N'CARD', N'DEMO-40', NULL),
    (41, 53, N'2026-10-14T11:05:00', N'PAYMENT', 1053, N'CASH', N'DEMO-41', NULL),
    (42, 55, N'2026-10-25T10:50:00', N'PAYMENT', 500, N'BANK_TRANSFER', N'DEMO-42', NULL),
    (43, 56, N'2026-11-07T10:20:00', N'PAYMENT', 770, N'CARD', N'DEMO-43', NULL),
    (44, 56, N'2026-11-09T10:20:00', N'REFUND', 50, N'CARD', N'DEMO-44', 43),
    (45, 57, N'2026-11-07T10:50:00', N'PAYMENT', 725, N'CARD', N'DEMO-45', NULL),
    (46, 58, N'2026-11-07T14:05:00', N'PAYMENT', 198, N'CARD', N'DEMO-46', NULL),
    (47, 59, N'2026-11-24T09:35:00', N'PAYMENT', 1320, N'E_WALLET', N'DEMO-47', NULL),
    (48, 60, N'2026-12-07T10:20:00', N'PAYMENT', 740, N'CARD', N'DEMO-48', NULL),
    (49, 61, N'2026-12-09T10:20:00', N'PAYMENT', 400, N'CASH', N'DEMO-49', NULL),
    (50, 62, N'2026-12-09T11:05:00', N'PAYMENT', 1107, N'CARD', N'DEMO-50', NULL),
    (51, 62, N'2026-12-11T11:05:00', N'REFUND', 50, N'CARD', N'DEMO-51', 50),
    (52, 63, N'2026-12-23T10:50:00', N'PAYMENT', 288, N'CARD', N'DEMO-52', NULL);
SET IDENTITY_INSERT dbo.Payment OFF;

SET IDENTITY_INSERT dbo.RoomMaintenance ON;
INSERT dbo.RoomMaintenance ([MaintenanceID], [RoomID], [StartAt], [ExpectedEndAt], [ActualEndAt], [Status], [Reason]) VALUES
    (1, 103, N'2027-01-15T08:00:00', N'2027-01-17T17:00:00', NULL, N'IN_PROGRESS', N'Plumbing repair'),
    (2, 204, N'2027-01-24T09:00:00', N'2027-01-28T18:00:00', NULL, N'PLANNED', N'Annual inspection'),
    (3, 105, N'2026-03-09T09:00:00', N'2026-03-13T17:00:00', N'2026-03-14T16:00:00', N'COMPLETED', N'Air-conditioning replacement'),
    (4, 302, N'2026-05-18T09:00:00', N'2026-05-21T17:00:00', N'2026-05-21T16:00:00', N'COMPLETED', N'Bathroom retiling'),
    (5, 406, N'2026-08-03T09:00:00', N'2026-08-09T17:00:00', N'2026-08-08T16:00:00', N'COMPLETED', N'Suite refurbishment'),
    (6, 203, N'2026-10-12T09:00:00', N'2026-10-14T17:00:00', N'2026-10-14T16:00:00', N'COMPLETED', N'Electrical check'),
    (7, 304, N'2026-11-23T09:00:00', N'2026-11-26T17:00:00', N'2026-11-25T16:00:00', N'COMPLETED', N'Carpet replacement'),
    (8, 305, N'2027-02-08T09:00:00', N'2027-02-12T17:00:00', NULL, N'PLANNED', N'Window sealing');
SET IDENTITY_INSERT dbo.RoomMaintenance OFF;

COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

SELECT DB_NAME() AS DatabaseName,
       (SELECT COUNT(*) FROM sys.tables WHERE is_ms_shipped=0) AS UserTables,
       (SELECT COUNT(*) FROM sys.foreign_keys) AS ForeignKeys,
       (SELECT COUNT(*) FROM dbo.Reservation) AS SampleReservations,
       'Shared tables and sample data ready' AS SetupStatus;
