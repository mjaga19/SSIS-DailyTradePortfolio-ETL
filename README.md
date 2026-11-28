# Daily Trade Portfolio Statement ETL (MSSQL & SSIS)

![SQL Server](https://img.shields.io/badge/SQL%20Server-2019%2B-CC2927?style=flat-square&logo=microsoftsqlserver&logoColor=white)
![SSIS](https://img.shields.io/badge/ETL-SSIS%20%2F%20SSISDB-0078D4?style=flat-square&logo=microsoft&logoColor=white)
![T-SQL](https://img.shields.io/badge/Language-T--SQL-blue?style=flat-square)
![Automation](https://img.shields.io/badge/Scheduler-SQL%20Server%20Agent-4B5563?style=flat-square)

An automated end-to-end financial data engineering pipeline built with **SQL Server (T-SQL)**, **SQL Server Integration Services (SSIS)**, **Database Mail**, and **SQL Server Agent**. Every morning after market clearing, the pipeline extracts settled `T-1` trades across **Equities**, **Fixed Income**, **FX**, and **Derivatives** from an OLTP ledger (`TradeTransactionalDB`), aggregates account-level positions and realized P&L into a reporting warehouse (`PortfolioReportingDB`), enforces partition-level idempotency for rerun safety, tracks batch and task-level error telemetry, and dispatches formatted HTML status notifications.

> 📄 **Complete End-to-End Walkthrough (PDF):** [View Full Architecture, SSISDB Deployment, SQL Verification & Email Proof (`DailyTradePortfolioETL_Doc.pdf`)](./docs/DailyTradePortfolioETL_Doc.pdf)

---

## Database Schema & Data Lineage

![Database Schema & Data Lineage](./images/database_diagram.png)

---

## SSIS Package & Task Flows (`Load_DailyPortfolioStatement.dtsx`)

### 1. Control Flow (Orchestration Task Flow)

The Control Flow executes five sequential tasks connected via green `Success` precedence constraints, driven by dynamic package variables (`User::ReportDate = DATEADD("dd", -1, GETDATE())`, `User::AuditID`, `User::RowsExtracted`, `User::RowsLoaded`, and `User::EmailRecipients`):

1. **`SQL - Start Audit Log` (Execute SQL Task):** Calls `dbo.usp_ManageAuditLog @Status = 'RUNNING'`, inserting an active batch record into `dbo.ETL_AuditLog` and returning the generated key into `User::AuditID`.
2. **`SQL - Clean Target Partition` (Execute SQL Task):** Calls `dbo.usp_PrepareDailyStatement` to delete existing rows for `User::ReportDate` in `dbo.DailyPortfolioStatement`, guaranteeing rerun-safe idempotency.
3. **`DFT - Extract & Load Portfolio Statement` (Data Flow Task):** Executes the in-memory extraction, aggregation, audit metadata enrichment, and bulk load pipeline.
4. **`SQL - Complete Audit Log` (Execute SQL Task):** Calls `dbo.usp_ManageAuditLog @Status = 'SUCCESS'`, stamping `EndTime`, `RowsExtracted`, and `RowsLoaded` onto the active `AuditID` record.
5. **`SQL - Notify Report Server & Ops` (Execute SQL Task):** Calls `dbo.usp_SendETLNotification` to dispatch an HTML `[READY]` summary email via `msdb.dbo.sp_send_dbmail`.

#### Control Flow Design
![SSIS Control Flow Design](./images/01_control_flow.png)

---

### 2. Data Flow (`DFT - Extract & Load Portfolio Statement`)

Inside the Data Flow Task, daily trades stream through five connected components in memory without staging files on disk:

1. **`SRC - Aggregated Daily Trades` (OLE DB Source):** Pushes down `WHERE TradeDate = ? AND TradeStatus = 'SETTLED'` filtering (excluding `PENDING`, `CANCELLED`, and `T-2` trades) and groups intraday fills by `(TradeDate, AccountID, TickerSymbol, AssetClass)` to compute `TotalBuyQty`, `TotalSellQty`, `NetQuantity`, `AvgExecutionPrice`, `GrossTradeVolume`, `TotalCommission`, and `NetRealizedPnL`.
2. **`CNT - Rows Extracted` (Row Count):** Captures the aggregated source row count into `User::RowsExtracted`.
3. **`DER - Add Audit Metadata` (Derived Column):** Appends `ETL_AuditID` (`@[User::AuditID]`) and `LoadedDate` (`GETDATE()`) to every buffer row for batch lineage.
4. **`CNT - Rows Loaded` (Row Count):** Captures the final row count prior to insertion into `User::RowsLoaded`.
5. **`DST - DailyPortfolioStatement` (OLE DB Destination):** Bulk-inserts the aggregated statement rows into `PortfolioReportingDB.dbo.DailyPortfolioStatement` using `Table or view - fast load` with `Table lock` and `Check constraints` enabled.

#### Data Flow Execution & Buffer Row Verification
![SSIS Data Flow Execution](./images/02_data_flow_execution.png)

---

### 3. Centralized `OnError` Event Handler Flow

Rather than attaching failure precedence arrows to individual tasks, a root-level `OnError` Event Handler catches failures across any Control Flow or Data Flow component:

1. **`SQL - Log Error to Database` (Execute SQL Task):** Calls `dbo.usp_LogPackageError` to record `AuditID`, `PackageName`, `SourceName`, `ErrorCode`, and `ErrorDescription` into `dbo.ETL_ErrorLog` and mark the parent `dbo.ETL_AuditLog` record as `'FAILED'`.
2. **`SQL - Send Failure Alert Email` (Execute SQL Task):** Calls `dbo.usp_SendETLNotification` with `'FAILED'` to dispatch an HTML `[ALERT - FAILED]` email, guarded by the expression precedence constraint `@[System::SourceName] == @[System::PackageName]` so cascading component errors send only **one** alert per failed run.

#### 
![SSIS Data Flow Execution](./images/06_database_mail_alert.png)

---

## Key Engineering Highlights

* **Multi-Asset Financial Precision:** Consolidates intraday executions across **Equities**, **Fixed Income**, **FX**, and **Derivatives** using `DECIMAL(18,4)` for quantities and `DECIMAL(18,6)` for execution prices so sub-pip FX rates (e.g., `1.085000`) retain full accuracy.
* **Push-Down SQL Filtering & Grouping:** Filters `TradeDate = ?` (`T-1`) and `TradeStatus = 'SETTLED'` directly in SQL Server using a covering index (`IX_TradeTransactions_TradeDate`) before streaming aggregated rows into SSIS memory.
* **Rerun-Safe Partition Idempotency:** Clears only the target `@ReportDate` slice via `dbo.usp_PrepareDailyStatement` prior to `Fast Load` bulk insertion so manual reruns or late-settling trades never duplicate portfolio balances.
* **Production `SSISDB` & SQL Server Agent Deployment:** Deployed to the Integration Services Catalog (`SSISDB`) and scheduled to run daily at `06:00 AM` post-clearing.

---

