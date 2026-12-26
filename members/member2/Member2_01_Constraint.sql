-- Member 2 | Guests and Room Occupancy | SQL Server 2022
-- Run after 01_build, 02_room_availability and 03_verify in SSMS.
-- Member 2 step 1 of 5. Run in numeric order. Step 02 creates the view used by 03 and 05.
USE [GSHG_Team];
GO
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- Constraint: reject empty or space-only first names even though the column is NOT NULL.
IF OBJECT_ID(N'dbo.CK_M2_GuestFirstName', N'C') IS NULL
    ALTER TABLE dbo.Guest WITH CHECK ADD CONSTRAINT CK_M2_GuestFirstName
        CHECK (LEN(TRIM(FirstName)) > 0);

GO
