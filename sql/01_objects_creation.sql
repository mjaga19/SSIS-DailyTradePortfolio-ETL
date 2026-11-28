/* ============================================================================
   SCRIPT 01: DATABASE & OBJECTS CREATION
   PROJECT:   Daily Trade Portfolio Statement ETL (MSSQL & SSIS)
   CONTENTS:
     1. Source Database & Table: TradeTransactionalDB.dbo.TradeTransactions
     2. Destination Database & Tables: PortfolioReportingDB
        - dbo.DailyPortfolioStatement
        - dbo.ETL_AuditLog
        - dbo.ETL_ErrorLog
     3. Covering & Reporting Indexes
     4. Modular Stored Procedures (Audit Lifecycle, Idempotency, Error Logging, DB Mail)
   ============================================================================ */

-- ============================================================================
-- 1. SOURCE DATABASE & TRANSACTIONAL TABLE (TradeTransactionalDB)
-- ============================================================================
IF DB_ID('TradeTransactionalDB') IS NULL
BEGIN
    CREATE DATABASE TradeTransactionalDB;
END
GO

USE TradeTransactionalDB;
GO

IF OBJECT_ID('dbo.TradeTransactions', 'U') IS NOT NULL
    DROP TABLE dbo.TradeTransactions;
GO

CREATE TABLE dbo.TradeTransactions (
    TradeID           BIGINT IDENTITY(1,1) PRIMARY KEY,
    AccountID         VARCHAR(20)    NOT NULL,
    TickerSymbol      VARCHAR(15)    NOT NULL,
    AssetClass        VARCHAR(30)    NOT NULL, -- Equity, Fixed Income, FX, Derivatives
    TradeSide         VARCHAR(4)     NOT NULL CHECK (TradeSide IN ('BUY', 'SELL')),
    Quantity          DECIMAL(18,4)  NOT NULL,
    ExecutionPrice    DECIMAL(18,6)  NOT NULL,
    Commission        DECIMAL(18,2)  NOT NULL DEFAULT 0.00,
    RealizedPnL       DECIMAL(18,2)  NOT NULL DEFAULT 0.00,
    TradeDate         DATE           NOT NULL,
    SettlementDate    DATE           NOT NULL,
    TradeStatus       VARCHAR(15)    NOT NULL DEFAULT 'SETTLED', -- SETTLED, PENDING, CANCELLED
    CreatedDate       DATETIME2      NOT NULL DEFAULT SYSDATETIME()
);
GO

CREATE NONCLUSTERED INDEX IX_TradeTransactions_TradeDate
ON dbo.TradeTransactions (TradeDate, TradeStatus)
INCLUDE (AccountID, TickerSymbol, AssetClass, TradeSide, Quantity, ExecutionPrice, Commission, RealizedPnL);
GO


-- ============================================================================
-- 2. DESTINATION REPORTING & LOGGING DATABASE (PortfolioReportingDB)
-- ============================================================================
IF DB_ID('PortfolioReportingDB') IS NULL
BEGIN
    CREATE DATABASE PortfolioReportingDB;
END
GO

USE PortfolioReportingDB;
GO

-- 2.1 Destination Report Server Table
IF OBJECT_ID('dbo.DailyPortfolioStatement', 'U') IS NOT NULL
    DROP TABLE dbo.DailyPortfolioStatement;
GO

CREATE TABLE dbo.DailyPortfolioStatement (
    StatementID       BIGINT IDENTITY(1,1) PRIMARY KEY,
    ReportDate        DATE           NOT NULL,
    AccountID         VARCHAR(20)    NOT NULL,
    TickerSymbol      VARCHAR(15)    NOT NULL,
    AssetClass        VARCHAR(30)    NOT NULL,
    TotalBuyQty       DECIMAL(18,4)  NOT NULL,
    TotalSellQty      DECIMAL(18,4)  NOT NULL,
    NetQuantity       DECIMAL(18,4)  NOT NULL,
    AvgExecutionPrice DECIMAL(18,6)  NOT NULL,
    GrossTradeVolume  DECIMAL(18,2)  NOT NULL,
    TotalCommission   DECIMAL(18,2)  NOT NULL,
    NetRealizedPnL    DECIMAL(18,2)  NOT NULL,
    ETL_AuditID       INT            NOT NULL,
    LoadedDate        DATETIME2      NOT NULL DEFAULT SYSDATETIME()
);
GO

CREATE NONCLUSTERED INDEX IX_DailyPortfolioStatement_ReportDate
ON dbo.DailyPortfolioStatement (ReportDate, AccountID);
GO

-- 2.2 Execution Audit Log Table
IF OBJECT_ID('dbo.ETL_AuditLog', 'U') IS NOT NULL
    DROP TABLE dbo.ETL_AuditLog;
GO

CREATE TABLE dbo.ETL_AuditLog (
    AuditID           INT IDENTITY(1,1) PRIMARY KEY,
    PackageName       VARCHAR(100)   NOT NULL,
    ReportDate        DATE           NOT NULL,
    StartTime         DATETIME2      NOT NULL DEFAULT SYSDATETIME(),
    EndTime           DATETIME2      NULL,
    RowsExtracted     INT            NULL,
    RowsLoaded        INT            NULL,
    ExecutionStatus   VARCHAR(20)    NOT NULL -- 'RUNNING', 'SUCCESS', 'FAILED'
);
GO

-- 2.3 Task-Level Error Log Table
IF OBJECT_ID('dbo.ETL_ErrorLog', 'U') IS NOT NULL
    DROP TABLE dbo.ETL_ErrorLog;
GO

CREATE TABLE dbo.ETL_ErrorLog (
    ErrorLogID        INT IDENTITY(1,1) PRIMARY KEY,
    AuditID           INT            NULL,
    PackageName       VARCHAR(100)   NOT NULL,
    TaskName          VARCHAR(150)   NOT NULL,
    ErrorCode         INT            NOT NULL,
    ErrorDescription  NVARCHAR(MAX)  NOT NULL,
    ErrorTime         DATETIME2      NOT NULL DEFAULT SYSDATETIME()
);
GO


-- ============================================================================
-- 3. STORED PROCEDURES (Audit Lifecycle, Idempotency, Error Logging & DB Mail)
-- ============================================================================
USE PortfolioReportingDB;
GO

-- 3.1 Manage Audit Log Lifecycle (Start 'RUNNING' & Complete 'SUCCESS' / 'FAILED')
CREATE OR ALTER PROCEDURE dbo.usp_ManageAuditLog
    @Status        VARCHAR(20),            -- 'RUNNING' (Start), 'SUCCESS' (Complete), or 'FAILED'
    @PackageName   VARCHAR(100) = NULL,
    @ReportDate    DATE         = NULL,
    @RowsExtracted INT          = NULL,
    @RowsLoaded    INT          = NULL,
    @AuditID       INT          = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. Start of ETL Batch: Create RUNNING audit row and return new AuditID
    IF @Status = 'RUNNING'
    BEGIN
        INSERT INTO dbo.ETL_AuditLog (PackageName, ReportDate, StartTime, ExecutionStatus)
        VALUES (
            ISNULL(@PackageName, 'UnknownPackage'),
            ISNULL(@ReportDate, CAST(DATEADD(DAY, -1, GETDATE()) AS DATE)),
            SYSDATETIME(),
            'RUNNING'
        );

        SET @AuditID = SCOPE_IDENTITY();
    END

    -- 2. End of ETL Batch: Stamp EndTime, row counts, and final status
    ELSE IF @Status IN ('SUCCESS', 'FAILED')
    BEGIN
        UPDATE dbo.ETL_AuditLog
        SET EndTime         = SYSDATETIME(),
            RowsExtracted   = ISNULL(@RowsExtracted, RowsExtracted),
            RowsLoaded      = ISNULL(@RowsLoaded, RowsLoaded),
            ExecutionStatus = @Status
        WHERE AuditID = @AuditID;
    END
END;
GO

-- 3.2 Ensure Idempotency (Clear existing rows for ReportDate before reload)
CREATE OR ALTER PROCEDURE dbo.usp_PrepareDailyStatement
    @ReportDate DATE
AS
BEGIN
    SET NOCOUNT ON;

    DELETE FROM dbo.DailyPortfolioStatement
    WHERE ReportDate = @ReportDate;
END;
GO

-- 3.3 Log Package Errors
CREATE OR ALTER PROCEDURE dbo.usp_LogPackageError
    @AuditID          INT,
    @PackageName      VARCHAR(100),
    @TaskName         VARCHAR(150),
    @ErrorCode        INT,
    @ErrorDescription NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.ETL_ErrorLog (AuditID, PackageName, TaskName, ErrorCode, ErrorDescription)
    VALUES (@AuditID, @PackageName, @TaskName, @ErrorCode, @ErrorDescription);

    IF @AuditID IS NOT NULL
    BEGIN
        UPDATE dbo.ETL_AuditLog
        SET EndTime         = SYSDATETIME(),
            ExecutionStatus = 'FAILED'
        WHERE AuditID = @AuditID;
    END
END;
GO

-- 3.4 Email Communication (Success & Failure Alerts via Database Mail)
CREATE OR ALTER PROCEDURE dbo.usp_SendETLNotification
    @AuditID      INT,
    @Status       VARCHAR(20), -- 'SUCCESS' or 'FAILED'
    @Recipients   VARCHAR(500) = 'report-ops@yourdomain.com;portfolio-desk@yourdomain.com'
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Subject    NVARCHAR(255);
    DECLARE @Body       NVARCHAR(MAX);
    DECLARE @ReportDate VARCHAR(10);
    DECLARE @RowsLoaded VARCHAR(20);
    DECLARE @Duration   VARCHAR(20);
    DECLARE @ErrorMsg   NVARCHAR(MAX);

    SELECT
        @ReportDate = CONVERT(VARCHAR(10), ReportDate, 120),
        @RowsLoaded = CAST(ISNULL(RowsLoaded, 0) AS VARCHAR(20)),
        @Duration   = CAST(DATEDIFF(SECOND, StartTime, ISNULL(EndTime, SYSDATETIME())) AS VARCHAR(20)) + ' sec'
    FROM dbo.ETL_AuditLog
    WHERE AuditID = @AuditID;

    IF @Status = 'SUCCESS'
    BEGIN
        SET @Subject = N'[READY] Daily Trade Portfolio Statement - ' + @ReportDate;
        SET @Body = N'
            <h3>Daily Trade Portfolio Statement Load Completed</h3>
            <p>The daily portfolio data has been loaded to the Report Server database and is ready for report generation.</p>
            <table border="1" cellpadding="6" cellspacing="0" style="border-collapse:collapse; font-family:Arial, sans-serif;">
                <tr><td><b>Audit ID</b></td><td>' + CAST(@AuditID AS VARCHAR(10)) + N'</td></tr>
                <tr><td><b>Statement Date</b></td><td>' + @ReportDate + N'</td></tr>
                <tr><td><b>Records Loaded</b></td><td>' + @RowsLoaded + N'</td></tr>
                <tr><td><b>Execution Time</b></td><td>' + @Duration + N'</td></tr>
                <tr><td><b>Status</b></td><td style="color:green;"><b>SUCCESS</b></td></tr>
            </table>';
    END
    ELSE
    BEGIN
        SELECT TOP 1 @ErrorMsg = ErrorDescription
        FROM dbo.ETL_ErrorLog
        WHERE AuditID = @AuditID
        ORDER BY ErrorLogID DESC;

        SET @Subject = N'[ALERT - FAILED] Daily Trade Portfolio Statement ETL - ' + ISNULL(@ReportDate, 'N/A');
        SET @Body = N'
            <h3 style="color:red;">Daily Trade Portfolio ETL Failed</h3>
            <p>Data download to the Report Server failed. Daily statements are <b>NOT</b> ready.</p>
            <table border="1" cellpadding="6" cellspacing="0" style="border-collapse:collapse; font-family:Arial, sans-serif;">
                <tr><td><b>Audit ID</b></td><td>' + CAST(ISNULL(@AuditID, 0) AS VARCHAR(10)) + N'</td></tr>
                <tr><td><b>Statement Date</b></td><td>' + ISNULL(@ReportDate, 'N/A') + N'</td></tr>
                <tr><td><b>Status</b></td><td style="color:red;"><b>FAILED</b></td></tr>
                <tr><td><b>Error Details</b></td><td>' + ISNULL(@ErrorMsg, 'Check dbo.ETL_ErrorLog for details.') + N'</td></tr>
            </table>';
    END

    EXEC msdb.dbo.sp_send_dbmail
        @profile_name = 'Default_SMTP_Profile', -- Replace with configured Database Mail profile
        @recipients   = @Recipients,
        @subject      = @Subject,
        @body         = @Body,
        @body_format  = 'HTML';
END;
GO
