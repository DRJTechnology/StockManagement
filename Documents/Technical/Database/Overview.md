# Database Overview

**The SQL Server database project: how it is organised, the conventions every object follows, the
ids the code depends on, and how schema and data changes reach production.**

Schema detail is split by schema:

- [DboSchema.md](DboSchema.md) — stock, trading documents, settings, error log
- [FinanceSchema.md](FinanceSchema.md) — general ledger, inventory batches, reports
- [AuthSchema.md](AuthSchema.md) — ASP.NET Core Identity

---

## 1. The project

[`StockManagement.Database/StockManagement.Database.sqlproj`](../../../StockManagement.Database/StockManagement.Database.sqlproj)
is a SQL Server Database Project (SSDT, `Sql160DatabaseSchemaProvider` = SQL Server 2022). It is
the single source of truth for the schema. It builds a DACPAC, which is published to the target
database by schema compare. There are **no EF Core migrations**.

```
StockManagement.Database/
├── Security/              auth.sql, finance.sql (CREATE SCHEMA), user/role scripts (commented out)
├── dbo/Tables, dbo/Stored Procedures
├── finance/Tables, finance/Stored Procedures, finance/Views, finance/User Defined Types
├── auth/Tables, auth/Stored Procedures
└── Scripts/               One-off release scripts (V1.8.0 … V2.4.0) and ad-hoc queries
```

Every object file must be listed in the `.sqlproj` as `<Build Include="…" />` or it will not be in
the DACPAC. Release scripts are `<None Include>` / folders only — they are never deployed
automatically.

### Schemas

| Schema | Owns |
|---|---|
| `dbo` | Products, product types, locations, contacts, actions, activities, stock orders, delivery notes, stock sales, settings, error log, stock & sales reports |
| `finance` | Chart of accounts, transactions (double entry), inventory batches (FIFO cost), finance and stock-valuation reports |
| `auth` | Identity users, roles, claims, logins, tokens |

`dbo` and `finance` reference each other: `dbo.StockSale.TransactionId` →
`finance.Transaction`, `finance.InventoryBatch.ProductId` → `dbo.Product`, and so on. They are two
namespaces over one model, not two databases.

---

## 2. Conventions

### Naming

- Tables: singular PascalCase (`StockSaleDetail`). Master/detail pairs are `Xxx` / `XxxDetail`.
- Procedures: `<schema>.<Entity>_<Action>` — `_Create`, `_Update`, `_Delete`, `_LoadAll`,
  `_LoadById`, `_LoadFiltered`, `_LoadByType`, plus business verbs (`StockSale_ConfirmSale`,
  `StockOrder_ActivateStock`). Reports are `Report_<Name>`. The `auth` procs omit the underscore
  (`UserLoadById`).
- Constraints: `PK_<Table>`, `FK_<Table>_<Referenced>`, `DF_<Table>_<Column>`.

### Standard procedure shape

```sql
CREATE PROCEDURE [dbo].[Entity_Create]
(
    @Success bit output,       -- every mutating proc
    @Id int output,            -- creates
    @...,                      -- columns
    @Deleted bit,
    @CurrentUserId int         -- every mutating proc; stamped into the audit columns
)
AS
BEGIN
    SET NOCOUNT OFF
    ...
    SET @Success = 1
    RETURN @Err
END
```

Multi-statement procs wrap their work in `BEGIN TRY … BEGIN TRANSACTION … COMMIT` and, in the
`CATCH`, roll back, insert a row into `dbo.ErrorLog` (`ERROR_PROCEDURE()`, `ERROR_NUMBER()`,
`ERROR_LINE()`, `ERROR_MESSAGE()`, `@CurrentUserId`) and set `@Success = 0`. Some re-raise the
error with `RAISERROR` so the caller's transaction also rolls back.

The repository treats `@Success = 0` as failure and throws `UnauthorizedAccessException`.

### `@CurrentUserId`

Used for audit only. **No procedure filters or authorises by it.** All signed-in users see and can
change all data.

### Soft delete

`Deleted BIT NOT NULL DEFAULT 0` on every table. `_Delete` procs set it; loads filter
`Deleted = 0` (or `<> 1`). Header deletes cascade the flag by hand to their detail rows and to the
`dbo.Activity` rows the details created (`StockSale_Delete`, `StockOrder_Delete`,
`DeliveryNote_Delete`). A soft delete never reverses stock or ledger effects — see the feature
documents for which flows do.

### Audit columns

| Schema | Columns |
|---|---|
| `dbo` | `AmendUserID INT`, `AmendDate DATETIME` |
| `finance` | `CreateUserId`, `CreateDate`, `AmendUserId`, `AmendDate` |

### Dates

Business dates are `DATE`: `dbo.Activity.ActivityDate`, `dbo.StockSale.Date`, `dbo.StockOrder.Date`,
`finance.Transaction.Date`, `finance.TransactionDetail.Date`, `finance.InventoryBatch.PurchaseDate`,
`finance.Invoice.InvoiceDate/DueDate`. Audit columns and `dbo.DeliveryNote.Date` are `DATETIME`.
Many proc parameters are still declared `datetime`; SQL Server truncates on insert into a `DATE`
column.

Report ranges are half-open: `>= @FromDate AND < DATEADD(DAY, 1, @ToDate)`. Finance report procs
declare `DECLARE @ToExclusive DATE = DATEADD(DAY, 1, @ToDate);` at the top and use it.
`Report_Sales` / `Report_SalesInsights` use `<= @ToDate`, which is equivalent because
`ActivityDate` is a `DATE`.

### Money

`MONEY` throughout (`finance.Invoice.Amount` is the exception at `DECIMAL(18,2)`). Ledger amounts
are always stored positive with a separate `Direction` (see
[FinanceSchema.md](FinanceSchema.md#financetransactiondetail--journal-lines)).

### Cursors

Row-by-row work (FIFO batch consumption, confirming each sale line, creating a batch per order
line) uses `CURSOR LOCAL FAST_FORWARD` loops inside the enclosing transaction. Volumes are small;
clarity was preferred over set-based rewrites.

---

## 3. Hard-coded ids

These values are referenced by literal in stored procedures and/or C# enums. They are seeded, not
identity-generated, and must exist with exactly these ids.

### Lookup tables

| Table | Id → meaning | Referenced by |
|---|---|---|
| `dbo.Action` | 1 Add new stock to · 2 Move from stock room to · 3 Return to stock room from · 4 Delete stock · 5 Sale from · 6 Promotional use · 7 Damaged stock · 8 Personal use | `ActionEnum` (1–7 only; **8 is missing from the enum**), `Activity_Create`, `*Detail_Create`, `vw_InventoryBatchMovement` |
| `dbo.ContactType` | 1 Supplier · 2 Customer · 3 Customer and supplier | `ContactTypeEnum`, `Contact_LoadByType`; Event Sales creates events as 3 |
| `dbo.Setting` | 1 BusinessName · 2 BusinessWebsite · 3 BankAccountName · 4 BankAccountNumber · 5 BankAccountSortCode · 6 OwnerName | `SettingEnum`, `GlobalSettingsService`, PDFs |
| `finance.AccountType` | 1 Asset · 2 Liability · 3 Revenue · 4 Expense · 5 Equity · 6 Long-term Liability | Every `Report_*` proc (incl. `Report_ContactExpenses`: type 4); `Expenses` / `Income` pages |
| `finance.TransactionType` | 1 Journal · 2 Expense · 3 Income · 4 Sale | `TransactionTypeEnum` (`Sales = 4`), posting procs, references |
| `finance.InventoryBatchStatus` | 1 Pending · 2 Active · 3 Depleted | `InventoryBatchStatusEnum` (adds 0 = All for filtering), batch procs |

### Rows in user-maintained tables

| Row | Meaning | Referenced by |
|---|---|---|
| `dbo.Location.Id = 1` | **The stock room** — where purchased stock arrives and from which deliveries go out | `StockOrderDetail_Create`, `StockOrder_CreateStockOrderPayments`, `Activity_Create`, `DeliveryNote_Update`, `StockSale_CreateEventSale`, `vw_InventoryBatchMovement`, `Report_Stock`; `LocationIds.StockRoom` (client) |
| `dbo.ProductType.Id = 2` | Cards — shown with zero quantity in the stock room on the Stock Report | `Report_Stock` |
| `finance.Account.Id = 3` | Owner's Capital/Investment (Equity) | `Transaction_CreateExpenseIncome` (contra for expenses), `TransactionDetail_LoadFiltered` (`@AccountId = -1`), owner's account report |
| `finance.Account.Id = 4` | Owner's Drawings (Equity) | `Transaction_CreateExpenseIncome` (contra for income), `Activity_Create` (personal use), stock reconciliation |
| `finance.Account.Id = 6` | Inventory (Asset) | Stock purchases, COGS, write-offs, cash-basis exclusion test, `Report_ContactExpenses` exclusion, stock reconciliation |
| `finance.Account.Id = 7` | Inventory Rounding Differences (Expense) | Seeded; for FIFO rounding |
| `finance.Account.Id = 8` | Advertising & Promotion (Expense) | `Activity_Create` (promotional use) |
| `finance.Account.Id = 9` | Cost of Goods Sold (Expense) | `StockSale_ConfirmSale`, `StockSale_CreateEventSale`, P&L Cost of Sales section |
| `finance.Account.Id = 10` | Inventory Shrinkage (Expense) | `Activity_Create` (delete / damaged) |
| `finance.Account.Id = 110` | Sales – Art (Revenue) | `StockSale_ConfirmPayment`, `StockSale_CreateEventSale` — **every sale payment is credited here** |

The seed for the finance lookups and the initial chart of accounts is
`Scripts/V2.0.0/1. PopulateFinanceTables.sql` (accounts 1–10 and 110–116, using
`IDENTITY_INSERT`). The `dbo` lookups (`Action`, `ContactType`, `Setting`, the stock room
location) predate the database project and have **no seed script in the repository** — a new
empty database needs them inserted by hand before the application works.

---

## 4. Deployment and release scripts

[`PowerShell/Test-DatabaseUpdates.ps1`](../../../PowerShell/Test-DatabaseUpdates.ps1) does this
for Test or Production, and [`Release-StockManagement.ps1`](../../../PowerShell/Release-StockManagement.ps1)
runs it before every release (see [Release.md](../Release.md)):

1. Build the `.sqlproj` → DACPAC (MSBuild from Visual Studio; it is an old-style SSDT project).
2. Report: schema drift (`sqlpackage /Action:DeployReport` against the target) and release
   scripts not yet recorded in [`dbo.ReleaseScriptLog`](DboSchema.md#dboreleasescriptlog).
3. If anything is pending and you agree: back up the database (`COPY_ONLY`, to `BackupPath`
   inside the SQL Server container) → run **Pre** scripts → publish the DACPAC
   (`BlockOnPossibleDataLoss=true`) → run **Post** scripts → re-check.
4. Deploy the application image.

Every applied script is recorded with its SHA-256; a logged script whose file later changes is
reported but **never re-run**. A database without `dbo.ReleaseScriptLog` is refused until it is
baselined once with `-Baseline -BaselineVersion <x.y.z>`, which records every script up to that
version as applied without running it.

### Release-script headers

Every script in `Scripts/V<x.y.z>/` must say when it runs, in a comment within its first 40 lines:

```sql
-- Release-Stage: Pre        -- before the DACPAC: renames, data the new schema needs migrated first
-- Release-Stage: Post       -- after the DACPAC: seeding and data fixes that need the new schema
-- Release-Mode: Manual      -- optional: run by hand (e.g. it has a dry-run switch); the tool
--                              pauses for you, then records it when you confirm
```

A script without a stage makes the tool ask (Pre / Post / mark as applied / abort). Scripts run in
version-folder order, then file-name order, so keep the numeric prefixes (`1. …`, `2. …`).

| Folder | Script | What it did |
|---|---|---|
| `V1.8.0` | `Migrate Contact Data.sql` | Pre-release: renamed *Venue* to *Location* (`VenueId` → `LocationId` on `Activity` and `StockSale`, new `dbo.Location` table) and migrated contact data |
| `V2.0.0` | `0. PreSchemaUpdate.sql` | Pre-release: created `StockOrder` / `StockOrderDetail` / `StockSale` / `StockSaleDetail`, rebuilt `Activity` with the detail-row foreign keys, dropped `DeliveryNote.DirectSale` |
| | `1. PopulateFinanceTables.sql` | Seeded `TransactionType`, `AccountType`, `InventoryBatchStatus`, the chart of accounts, and `Action` 8 |
| | `2. Populate InventoryBatch Data.sql` | Rebuilt `InventoryBatch` / `InventoryBatchActivity` from historic `Activity` rows |
| | `3. Populate Transactions.sql` | Back-filled the historic expenses and income (from the owner's spreadsheet) through `Transaction_CreateExpenseIncome` |
| `V2.0.3` | `0. Rename column.sql` | `StockSaleDetail.TransactionId` → `TransactionDetailId` |
| `V2.0.7` | `Data Updates V2.0.7.sql` | Added `dbo.Setting` 6 (owner's name) |
| `V2.1.0` | `1. Fix BST dates and convert to DATE.sql` | Moved BST-shifted dates forward a day and narrowed date columns to `DATE`. **Run once, before** the V2.1.0 DACPAC. |
| `V2.4.0` | `1. Convert penny stock orders to self-produced.sql` | **Run once, after** the V2.4.0 DACPAC (needs `StockOrder.IsSelfProduced`). Converts every paid stock order with `TotalCost = 0.01` (the old workaround for self-produced stock) to a self-produced order: clears the supplier, soft-deletes the £0.01 purchase journal, sets `UnitCost = 0` on its batches and every batch moved from them, and re-costs the sale / write-off journals that consumed them. Sale journals are found through `StockSaleDetail.TransactionDetailId`; write-off, promotional and personal-use journals have no link and are matched on date, description, accounts and amount — any it cannot match uniquely are listed and left for manual correction. Dry run by default (`@DryRun = 1` rolls back); prints the stock reconciliation before and after. |

`Scripts/Report-sql.sql` is an ad-hoc query file, not a release script.

When a change needs data fixed rather than just schema changed, add a new `Scripts/V<version>/`
folder with numbered scripts, a `-- Release-Stage:` header (and `-- Release-Mode: Manual` if it
must not run unattended), a comment saying why, and list it in the table above. Scripts must be
safe to run against a database where the version's DACPAC has (Post) or has not (Pre) been
published, and should not contain `USE` or `sqlcmd` `:` commands — the tool runs them over a plain
connection, splitting on `GO`.

---

## 5. Security

`Security/auth.sql` and `Security/finance.sql` create the two non-`dbo` schemas. The
`stockmanagement-user` login/user and role membership scripts are present but commented out; the
container stack connects as `sa` (see `docker-compose.yml`). Production credentials are supplied
through the `ConnectionStrings__DefaultConnection` environment variable on the server.
