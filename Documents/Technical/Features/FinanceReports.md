# Finance Reports and the Year-End Pack

**The reports an accountant needs to prepare the annual accounts: what each one computes, the
rules that keep them right, the shared UI, and the PDFs.** The ledger they read is described in
[FinanceLedger](FinanceLedger.md); the two stock-valuation reports in
[StockValuation](StockValuation.md).

---

## 1. Overview

All in [`finance/Stored Procedures/Report_*.sql`](../../../StockManagement.Database/finance/Stored%20Procedures/),
reached through `ReportController` → `IReportService` / `ReportService` → `IReportRepository` /
`ReportRepository`. They are read-only, take a date range, and touch only the ledger tables (plus
`dbo.Contact` for names), except where noted.

| Report | Page route | API (`api/Report/…`) | PDF (`api/Pdf/…`) | DTO | Purpose |
|---|---|---|---|---|---|
| `Report_ProfitAndLoss` | `/profit-and-loss` | `profitandloss` | `profit-and-loss` | `ProfitAndLossDto` | Income / Cost of Sales / Expenses for the period |
| `Report_BalanceSheet` | `/balance-sheet` | `balancesheet` | `balance-sheet` | `BalanceSheetDto` | Position **at** `@ToDate` |
| `Report_TrialBalance` | `/trial-balance` | `trialbalance` | `trial-balance` | `TrialBalanceDto` | Debit / credit / net per account — proof the ledger balances |
| `Report_StockValuation` | `/stock-valuation` | `stockvaluation` | `stock-valuation` | `StockValuationDto` | Closing stock at cost and market value — see [StockValuation](StockValuation.md) |
| `Report_StockReconciliation` | `/stock-reconciliation` | `stockreconciliation` | `stock-reconciliation` | `StockReconciliationDto` | Stock per ledger vs per stock records — see [StockValuation](StockValuation.md) |
| `Report_IncomeExpenditure` | `/income-expenditure` | `incomeexpenditure` | `income-expenditure` | `IncomeExpenditureDto` | Line-by-line income and expenditure, flagging non-cash postings |
| `Report_OwnersAccount` | `/owners-account-report` | `ownersaccount` | `owners-account` | `OwnersAccountDto` | Capital introduced and drawings, categorised |
| `Report_NominalLedger` | `/nominal-ledger` | `nominalledger` | `nominal-ledger` | `NominalLedgerDto` | Every posting by account with opening and running balance |
| `Report_YearEndChecks` | `/year-end-checks` | `yearendchecks` | `year-end-checks` | `YearEndCheckDto` | Cut-off exceptions to review before closing |
| `Report_InventoryValue` | (component on `/inventory`) | `inventoryvalue` | — | `InventoryValueDto` | Current stock value from `QuantityRemaining` |

The DTOs live in `StockManagement.Models/Dto/Finance/` and are returned straight to the client.

---

## 2. Rules that keep the reports right

### Half-open date ranges

Every report declares `DECLARE @ToExclusive DATE = DATEADD(DAY, 1, @ToDate);` and filters
`>= @FromDate AND < @ToExclusive` on `TransactionDetail.Date`.

### The P&L sign rule

`Report_ProfitAndLoss` returns **all amounts positive**, tagged with `SectionId`
(1 = Income, 2 = Cost of Sales, 3 = Expenses). The caller computes:

```
Gross profit = Income − CostOfSales
Net profit   = Income − CostOfSales − Expenses
```

**Never a plain sum of the rows.** The report once returned everything positive and the UI summed
it, reporting *revenue plus expenses* as net profit. The rule is stated in `ProfitAndLossDto`, in
`ProfitAndLossReportBase.NetProfit`, and in `ProfitAndLossDocument` — all three must agree.

### The balance sheet is cumulative

A balance sheet is a **position at a date**, so balances accumulate from the beginning of time to
`@ToDate`. `@FromDate` is used for one thing only: splitting accumulated profit into *retained
earnings brought forward* (before `@FromDate`) and *profit for the period*. Without that split the
sheet does not balance.

Sections: 1 Assets, 2 Liabilities, 3 Long-term Liabilities, 4 Capital. Liabilities and capital are
sign-flipped so they present positive; drawings come through negative. The two computed capital
lines have `AccountId = NULL` and sort last via a synthetic `SortName` of `'zz1'` / `'zz2'`.

### A parameter that is accepted but ignored is worse than none

Both the P&L and balance sheet once took `@FromDate` and silently discarded it. They were rewritten
on 02 Aug 2026. Do not add a parameter a report does not honour.

### Accounting basis

`Report_ProfitAndLoss` and `Report_BalanceSheet` take `@Basis TINYINT` — 1 = accruals,
2 = cash — surfaced as
[`AccountingBasis`](../../../StockManagement.Models/Dto/Finance/AccountingBasis.cs).

Under the **cash basis** stock is expensed when paid for. Every journal that **credits the
Inventory account** (cost of goods sold, shrinkage, damaged, promotional and personal use) is
excluded, and the debits to Inventory — the cash actually paid to suppliers — are expensed
instead. No closing stock is carried on the balance sheet. This is HMRC's default basis for sole
traders from 2024/25.

The exclusion test appears in several reports and always takes this form:

```sql
NOT EXISTS (SELECT 1 FROM finance.TransactionDetail x
            WHERE x.TransactionId = td.TransactionId
              AND x.AccountId = 6 AND x.Direction = -1 AND x.Deleted = 0)
```

### Non-cash flagging

`Report_IncomeExpenditure` returns `IsNonCash` using the same test, so the accountant can see
which lines never involved money. `@SectionId` selects income (account type 3), expenditure (4)
or both. `Report_OwnersAccount` uses the test to categorise each movement on accounts 3 and 4 as
*business cost paid personally*, *sale proceeds received personally*, *stock purchase funded
personally*, or *stock taken for own use (non-cash)*. It is the only record of owner ↔ business
cash flow.

### Year-end checks

`Report_YearEndChecks` is the only ledger report that reaches outside `finance` — it reads
`dbo.StockSale` and `dbo.StockOrder`. It exists because **cost and revenue for the same sale are
dated differently**: cost of goods sold is posted at the sale date, revenue at the payment date,
so a sale near the year end can straddle the boundary. It lists:

- cost in the period, income after the period end;
- income in the period, cost after the period end;
- stock gone (sale confirmed) but never paid for;
- stock paid for but not yet received at the year end.

There is deliberately no check for the BST date corruption: the date columns are `DATE` and cannot
carry the 23:00 time that was its signature. The V2.1.0 migration script reported on and corrected
the affected rows.

### Financial year

[`FinancialYear`](../../../StockManagement.Models/Dto/Finance/FinancialYear.cs) encodes the UK
personal tax year, 6 April to 5 April: `Containing(date)`, `MostRecentlyCompleted(today)` — the
period the accounts are usually being prepared for, and the default every report page opens on —
and `Describe(from)` for the "2025/26" label.

---

## 3. The UI

### `FinanceReportBase`

Every report page inherits
[`FinanceReportBase`](../../../StockManagement/StockManagement.Client/Pages/Finance/FinanceReportBase.cs),
which supplies:

- `FromDate` / `ToDate`, defaulted to `FinancialYear.MostRecentlyCompleted(DateTime.Today)`;
- `Basis` and `BasisLabel`;
- `PeriodLabel` ("6 April 2025 to 5 April 2026") and `PeriodQuery`
  (`fromDate=…&toDate=…`, shared by the page and its PDF link so they always agree);
- `IsLoading` handling and the WebAssembly-only load guard (`JSRuntime is IJSInProcessRuntime`);
- one abstract method, `LoadReportDataAsync()`.

A page is then a dozen lines of C# plus markup:

```csharp
public partial class TrialBalanceReportBase : FinanceReportBase
{
    protected List<TrialBalanceDto> Items = new();

    protected override async Task LoadReportDataAsync()
        => Items = await ReportDataService.GetTrialBalanceReportAsync(FromDate, ToDate);

    protected string PdfUrl => $"api/Pdf/trial-balance?{PeriodQuery}";
}
```

All pages declare `@page`, `@layout MainLayoutClient`, `@rendermode InteractiveWebAssembly`,
`@inherits XxxBase`, and use code-behind partial classes.

### `ReportPeriodFilter`

[`ReportPeriodFilter.razor`](../../../StockManagement/StockManagement.Client/Components/Finance/ReportPeriodFilter.razor)
is the shared header on every report: from/to date pickers (`ShowFromDate="false"` collapses it
to a single "As at" for point-in-time reports), an optional basis selector (`ShowBasis`), a
one-click **"Tax year 2025/26"** button, and the PDF download link. It raises `OnChanged` after
any change so the page reloads.

### Navigation

Everything hangs off the collapsible **Finance Options** section in
[`NavMenu.razor`](../../../StockManagement/StockManagement.Client/Shared/NavMenu.razor): Expenses,
Income, Transactions, Inventory, then each report. Routes are kebab-case.

---

## 4. PDFs

QuestPDF (Community licence, set in the host `Program.cs`).

[`FinanceReportDocument`](../../../StockManagement/StockManagement/PdfDocuments/FinanceReportDocument.cs)
is the abstract base: A4, 30pt margin, a header with business name (`SettingEnum.BusinessName`),
logo, title, period description and optional sub-heading (the basis); a footer with preparation
date, website and *page x of y*. It also exposes the shared cell styles — `HeaderCell`,
`BodyCell`, `TotalCell`, `SectionCell` — and a UK currency helper.

A derived document supplies `Title`, `PeriodDescription`, optionally `SubHeading`, and
`ComposeBody`. Nothing else. Derived documents: `ProfitAndLossDocument`, `BalanceSheetDocument`,
`TrialBalanceDocument`, `StockValuationDocument`, `StockReconciliationDocument`,
`IncomeExpenditureDocument`, `OwnersAccountDocument`, `NominalLedgerDocument`,
`YearEndChecksDocument` — and, outside finance, `StockReportDocument`.

[`PdfController`](../../../StockManagement/StockManagement/ApiControllers/PdfController.cs) has one
endpoint per report, each a one-liner that calls the report service and constructs the document,
plus:

### `api/Pdf/year-end-pack`

Builds all nine finance documents and merges them with `Document.Merge(...)` in the order an
accountant reads them — P&L, balance sheet, trial balance, stock valuation (at `toDate`), stock
reconciliation, income & expenditure, owner's account, nominal ledger, year-end checks — and
returns `Accounts <period>.pdf`. **That single URL is the deliverable of the module.**

---

## 5. Adding a report

1. `finance.Report_Xxx` with `@FromDate DATE, @ToDate DATE`, `@ToExclusive`, filtering on
   `TransactionDetail.Date` and `Deleted = 0`. Add it to the `.sqlproj`.
2. `XxxDto` in `Dto/Finance/`.
3. `IReportRepository` / `ReportRepository` method using `AddDate` for the dates.
4. `IReportService` / `ReportService` pass-through.
5. `ReportController` endpoint (`api/Report/xxx`).
6. `IReportDataService` / `ReportDataService` method; add a throwing stub to
   `ClientReportDataService`.
7. Page inheriting `FinanceReportBase` with `ReportPeriodFilter`; add to the Finance Options menu.
8. `XxxDocument : FinanceReportDocument`, a `PdfController` endpoint, and — if the accountant
   needs it — add it to the year-end pack.
9. Update this document.
