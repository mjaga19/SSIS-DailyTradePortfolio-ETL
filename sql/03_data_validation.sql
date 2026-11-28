/* ============================================================================
   SCRIPT 03: DATA VALIDATION, RECONCILIATION & ERROR SIMULATION
   PROJECT:   Daily Trade Portfolio Statement ETL (MSSQL & SSIS)
   CONTENTS:
     1. Pre-Run Source Ledger Audit (Verify 21 Total Rows & 17 Eligible T-1 Rows)
     2. Post-Run Execution Telemetry & Destination Verification
     3. Source-to-Target Financial Reconciliation (Zero-Variance Check)
     4. Duplicate / Idempotency Integrity Check
     5. Negative Test: Arithmetic Overflow Simulation for OnError Alerting
   ============================================================================ */

-- ============================================================================
-- 1. PRE-RUN SOURCE AUDIT (TradeTransactionalDB)
-- ============================================================================
USE TradeTransactionalDB;
GO

-- 1.1 Inspect breakdown of raw trades by TradeDate and TradeStatus
SELECT
    TradeDate,
    TradeStatus,
    COUNT(*) AS RawTradeCount,
    SUM(Quantity * ExecutionPrice) AS RawNotionalVolume
FROM dbo.TradeTransactions
GROUP BY TradeDate, TradeStatus
ORDER BY TradeDate DESC, TradeStatus;
GO


-- ============================================================================
-- 2. POST-RUN DESTINATION & AUDIT VERIFICATION (PortfolioReportingDB)
-- ============================================================================
USE PortfolioReportingDB;
GO

-- 2.1 Verify latest batch telemetry (Expected: ExecutionStatus = 'SUCCESS', RowsExtracted = 8, RowsLoaded = 8)
SELECT TOP 5
    AuditID,
    PackageName,
    ReportDate,
    StartTime,
    EndTime,
    DATEDIFF(MILLISECOND, StartTime, EndTime) AS DurationMs,
    RowsExtracted,
    RowsLoaded,
    ExecutionStatus
FROM dbo.ETL_AuditLog
ORDER BY AuditID DESC;

-- 2.2 Inspect loaded DailyPortfolioStatement rows for latest AuditID
SELECT *
FROM dbo.DailyPortfolioStatement
WHERE ETL_AuditID = (SELECT MAX(AuditID) FROM dbo.ETL_AuditLog WHERE ExecutionStatus = 'SUCCESS')
ORDER BY AccountID, TickerSymbol;

-- 2.3 Check for any logged package errors
SELECT *
FROM dbo.ETL_ErrorLog
ORDER BY ErrorLogID DESC;
GO


-- ============================================================================
-- 3. SOURCE-TO-TARGET FINANCIAL RECONCILIATION (ZERO-VARIANCE CHECK)
-- ============================================================================
DECLARE @TargetDate DATE = CAST(DATEADD(DAY, -1, GETDATE()) AS DATE);

WITH SourceSummary AS (
    SELECT
        TradeDate AS ReportDate,
        COUNT(DISTINCT CONCAT(AccountID, '|', TickerSymbol, '|', AssetClass)) AS ExpectedRows,
        SUM(CASE WHEN TradeSide = 'BUY'  THEN Quantity ELSE 0 END) AS SrcBuyQty,
        SUM(CASE WHEN TradeSide = 'SELL' THEN Quantity ELSE 0 END) AS SrcSellQty,
        CAST(SUM(Quantity * ExecutionPrice) AS DECIMAL(18,2))      AS SrcGrossVolume,
        CAST(SUM(Commission) AS DECIMAL(18,2))                     AS SrcCommission,
        CAST(SUM(RealizedPnL) AS DECIMAL(18,2))                    AS SrcRealizedPnL
    FROM TradeTransactionalDB.dbo.TradeTransactions
    WHERE TradeDate = @TargetDate
      AND TradeStatus = 'SETTLED'
    GROUP BY TradeDate
),
TargetSummary AS (
    SELECT
        ReportDate,
        COUNT(*)               AS LoadedRows,
        SUM(TotalBuyQty)       AS TgtBuyQty,
        SUM(TotalSellQty)      AS TgtSellQty,
        SUM(GrossTradeVolume)  AS TgtGrossVolume,
        SUM(TotalCommission)   AS TgtCommission,
        SUM(NetRealizedPnL)    AS TgtRealizedPnL
    FROM PortfolioReportingDB.dbo.DailyPortfolioStatement
    WHERE ReportDate = @TargetDate
    GROUP BY ReportDate
)
SELECT
    s.ReportDate,
    s.ExpectedRows,
    t.LoadedRows,
    (t.LoadedRows - s.ExpectedRows)        AS RowCountVariance,
    (s.SrcBuyQty - t.TgtBuyQty)            AS BuyQtyVariance,
    (s.SrcSellQty - t.TgtSellQty)          AS SellQtyVariance,
    (s.SrcGrossVolume - t.TgtGrossVolume)  AS VolumeVariance,
    (s.SrcCommission - t.TgtCommission)    AS CommissionVariance,
    (s.SrcRealizedPnL - t.TgtRealizedPnL)  AS PnLVariance,
    CASE
        WHEN s.ExpectedRows   = t.LoadedRows
         AND s.SrcBuyQty      = t.TgtBuyQty
         AND s.SrcSellQty     = t.TgtSellQty
         AND s.SrcGrossVolume = t.TgtGrossVolume
         AND s.SrcCommission  = t.TgtCommission
         AND s.SrcRealizedPnL = t.TgtRealizedPnL
        THEN 'PASS - 100% RECONCILED'
        ELSE 'FAIL - VARIANCE DETECTED'
    END AS ReconciliationResult
FROM SourceSummary s
LEFT JOIN TargetSummary t
    ON s.ReportDate = t.ReportDate;
GO


-- ============================================================================
-- 4. IDEMPOTENCY / DUPLICATE GRAIN CHECK
-- ============================================================================
SELECT
    ReportDate,
    AccountID,
    TickerSymbol,
    AssetClass,
    COUNT(*) AS DuplicateCount
FROM PortfolioReportingDB.dbo.DailyPortfolioStatement
GROUP BY ReportDate, AccountID, TickerSymbol, AssetClass
HAVING COUNT(*) > 1;
GO


-- ============================================================================
-- 5. NEGATIVE TEST: SIMULATE FAILURE TO VERIFY ONERROR HANDLER & EMAIL ALERT
-- ============================================================================
/*
-- Step A: Insert a trade whose GrossTradeVolume overflows DECIMAL(18,2)
USE TradeTransactionalDB;
GO

INSERT INTO dbo.TradeTransactions (
    AccountID, TickerSymbol, AssetClass, TradeSide,
    Quantity, ExecutionPrice, Commission, RealizedPnL,
    TradeDate, SettlementDate, TradeStatus
)
VALUES (
    'ACC-9999', 'BRK.A', 'Equity', 'BUY',
    999999999999.0000, 700000.000000, 10.00, 0.00,
    CAST(DATEADD(DAY, -1, GETDATE()) AS DATE),
    CAST(GETDATE() AS DATE),
    'SETTLED'
);
GO

-- Step B: Execute Load_DailyPortfolioStatement.dtsx in SSIS.
--         Confirm ETL_AuditLog = 'FAILED', ETL_ErrorLog captures the overflow,
--         and [ALERT - FAILED] HTML email is dispatched via Database Mail.

-- Step C: Clean up test row and rerun SSIS package to restore clean state
DELETE FROM TradeTransactionalDB.dbo.TradeTransactions WHERE AccountID = 'ACC-9999';
GO
*/
