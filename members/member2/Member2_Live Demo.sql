-- Member 2 | Option 2: Guests and Occupancy
-- Run Member2_04_Optimization.sql once before this demo.
-- Press F5 for all three results, or highlight each EXEC and press F5 in turn
-- after selecting GSHG_Team in SSMS. This demo only reads data.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
IF OBJECT_ID(N'dbo.usp_M2_Option2', N'P') IS NULL
   OR COL_LENGTH(N'dbo.ReservationRoom', N'MaxOccupancy') IS NULL
    THROW 52103, 'Run the updated Member 2 file 04 before this demo.', 1;

-- 1. Find an existing booking.
EXEC dbo.usp_M2_Option2;

-- 2. Show the rooms assigned to booking 12.
EXEC dbo.usp_M2_Option2 @ReservationID = 12;

-- 3. Show guest names, assigned count and capacity for room 102 (2 of 3).
EXEC dbo.usp_M2_Option2 @ReservationID = 12, @RoomNumber = N'102';

-- Optional: highlight one EXEC inside the block and press F5.
/*
-- Same booking, different room (1 of 2).
EXEC dbo.usp_M2_Option2 @ReservationID = 12, @RoomNumber = N'103';

-- Full room (3 of 3).
EXEC dbo.usp_M2_Option2 @ReservationID = 1, @RoomNumber = N'102';
*/
GO
