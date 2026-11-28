/* ============================================================================
   SCRIPT 02: SAMPLE DATA PREPARATION & ETL SOURCE EXTRACTION QUERY
   PROJECT:   Daily Trade Portfolio Statement ETL (MSSQL & SSIS)
   CONTENTS:
     1. Seed 21 Multi-Asset Trade Rows in TradeTransactionalDB.dbo.TradeTransactions
        - 17 SETTLED T-1 rows (aggregates into 8 destination portfolio rows)
        - 4 Control rows (PENDING, CANCELLED on T-1, and 2 SETTLED rows on T-2)
     2. SSIS OLE DB Source Parameterized Aggregation Query (Reference)
   ============================================================================ */

USE TradeTransactionalDB;
GO

TRUNCATE TABLE dbo.TradeTransactions;
GO

DECLARE @ReportDate DATE = CAST(DATEADD(DAY, -1, GETDATE()) AS DATE); -- T-1 (Target ETL Run Date)
DECLARE @PriorDate  DATE = CAST(DATEADD(DAY, -2, GETDATE()) AS DATE); -- T-2 (Historical Control Date)

INSERT INTO dbo.TradeTransactions (
    AccountID, TickerSymbol, AssetClass, TradeSide,
    Quantity, ExecutionPrice, Commission, RealizedPnL,
    TradeDate, SettlementDate, TradeStatus
)
VALUES
    -- =========================================================================
    -- T-1 SETTLED TRADES (17 raw rows -> aggregates into 8 statement rows)
    -- =========================================================================
    -- 1-3. ACC-1001 | AAPL (Multiple BUYs + partial SELL)
    ('ACC-1001', 'AAPL',    'Equity',       'BUY',    100.0000,   225.000000, 10.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1001', 'AAPL',    'Equity',       'BUY',     50.0000,   228.000000,  5.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1001', 'AAPL',    'Equity',       'SELL',    60.0000,   231.000000,  6.00,  300.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- 4-5 & 21. ACC-1001 | MSFT (Intraday round-trip: 100 BUY vs. 100 SELL)
    ('ACC-1001', 'MSFT',    'Equity',       'SELL',    80.0000,   420.000000, 12.00,  540.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1001', 'MSFT',    'Equity',       'SELL',    20.0000,   424.000000,  4.00,  160.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- 6. ACC-1001 | NVDA (Single long equity position)
    ('ACC-1001', 'NVDA',    'Equity',       'BUY',    200.0000,   135.500000, 15.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- 7-8. ACC-1002 | US10Y (Fixed Income buy + partial close)
    ('ACC-1002', 'US10Y',   'Fixed Income', 'BUY',    500.0000,    98.500000, 25.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1002', 'US10Y',   'Fixed Income', 'SELL',   200.0000,    99.500000, 10.00,  200.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- 9-10. ACC-1002 | US02Y (Fixed Income accumulation)
    ('ACC-1002', 'US02Y',   'Fixed Income', 'BUY',   1000.0000,    99.800000, 30.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1002', 'US02Y',   'Fixed Income', 'BUY',    500.0000,    99.600000, 15.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- 11-12. ACC-1003 | EUR/USD (Flat intraday FX round-trip with realized loss)
    ('ACC-1003', 'EUR/USD', 'FX',           'BUY',  10000.0000,     1.085000,  5.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1003', 'EUR/USD', 'FX',           'SELL', 10000.0000,     1.082000,  5.00,  -30.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- 13-14. ACC-1003 | USD/JPY (FX net long with partial profit take)
    ('ACC-1003', 'USD/JPY', 'FX',           'BUY',  20000.0000,   154.200000,  8.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1003', 'USD/JPY', 'FX',           'SELL',  5000.0000,   154.800000,  4.00,   19.38, @ReportDate, @ReportDate, 'SETTLED'),

    -- 15-16. ACC-1004 | ESZ6 (Index futures contracts)
    ('ACC-1004', 'ESZ6',    'Derivatives',  'BUY',     10.0000,  5950.000000, 25.00,    0.00, @ReportDate, @ReportDate, 'SETTLED'),
    ('ACC-1004', 'ESZ6',    'Derivatives',  'SELL',     4.0000,  5965.000000, 10.00, 3000.00, @ReportDate, @ReportDate, 'SETTLED'),

    -- =========================================================================
    -- CONTROL ROWS (4 raw rows -> excluded by SSIS WHERE filter)
    -- =========================================================================
    -- 17-18. Non-settled rows on T-1
    ('ACC-1001', 'AMZN',    'Equity',       'BUY',     50.0000,   205.000000,  5.00,    0.00, @ReportDate, @ReportDate, 'PENDING'),
    ('ACC-1002', 'TSLA',    'Equity',       'SELL',    30.0000,   250.000000,  0.00,    0.00, @ReportDate, @ReportDate, 'CANCELLED'),

    -- 19-20. Settled rows from T-2 (Prior date)
    ('ACC-1001', 'AAPL',    'Equity',       'BUY',    120.0000,   220.000000, 12.00,    0.00, @PriorDate,  @PriorDate,  'SETTLED'),
    ('ACC-1004', 'NQZ6',    'Derivatives',  'SELL',     2.0000, 20850.000000,  8.00,  450.00, @PriorDate,  @PriorDate,  'SETTLED'),

    -- 21. ACC-1001 | MSFT BUY leg (completes 100 BUY vs. 100 SELL intraday round-trip)
    ('ACC-1001', 'MSFT',    'Equity',       'BUY',    100.0000,   413.800000, 15.00,    0.00, @ReportDate, @ReportDate, 'SETTLED');
GO


-- ============================================================================
-- REFERENCE: SSIS OLE DB SOURCE AGGREGATION QUERY (DFT - Extract & Load)
-- Map Parameter 0 (?) to SSIS Variable @[User::ReportDate]
-- ============================================================================
/*
SELECT
    TradeDate AS ReportDate,
    AccountID,
    TickerSymbol,
    AssetClass,
    SUM(CASE WHEN TradeSide = 'BUY'  THEN Quantity ELSE 0 END) AS TotalBuyQty,
    SUM(CASE WHEN TradeSide = 'SELL' THEN Quantity ELSE 0 END) AS TotalSellQty,
    SUM(CASE WHEN TradeSide = 'BUY'  THEN Quantity ELSE -Quantity END) AS NetQuantity,
    CAST(AVG(ExecutionPrice) AS DECIMAL(18,6)) AS AvgExecutionPrice,
    CAST(SUM(Quantity * ExecutionPrice) AS DECIMAL(18,2)) AS GrossTradeVolume,
    CAST(SUM(Commission) AS DECIMAL(18,2)) AS TotalCommission,
    CAST(SUM(RealizedPnL) AS DECIMAL(18,2)) AS NetRealizedPnL
FROM dbo.TradeTransactions
WHERE TradeDate = ?
  AND TradeStatus = 'SETTLED'
GROUP BY TradeDate, AccountID, TickerSymbol, AssetClass;
*/
