# The Finance Ledger

**How double-entry bookkeeping, the chart of accounts, and expense and income entry are
implemented.** The reports built on this ledger are in [FinanceReports](FinanceReports.md); the
inventory valuation that feeds it is in [InventoryBatches](InventoryBatches.md) and
[StockValuation](StockValuation.md); porting the design elsewhere is in
[FinanceLedgerPortingGuide](FinanceLedgerPortingGuide.md). Table and procedure reference:
[FinanceSchema](../Database/FinanceSchema.md).

---

## 1. What the module does

It is a small, self-contained general ledger:

- A **chart of accounts** the user maintains (`finance.Account`), classified by **account type**
  (Asset, Liability, Revenue, Expense, Equity, Long-term Liability).
- Every financial event is a **transaction** with two or more **balanced detail lines**
  (`finance.Transaction` → `finance.TransactionDetail`). Debits and credits always net to zero.
- Some transactions the user enters directly (an expense, an item of income). Others are posted
  **automatically by other stored procedures** when a source document is confirmed (a stock
  purchase, a sale, a stock write-off).
- A set of **reports** reads only the ledger, each with an on-screen page and a QuestPDF document,
  all merged into a single year-end pack for the accountant.

Everything sits in the `finance` SQL schema and in `Finance/` sub-namespaces in each project. The
stock-specific parts (`InventoryBatch*`, `Report_StockValuation`, `Report_StockReconciliation`,
`Report_InventoryValue`) also live in `finance` but are not part of the ledger core — they are the
inventory valuation that feeds it.

---

## 2. The data model in brief

| Table | Role |
|---|---|
| `finance.AccountType` | Six seeded types, ids 1–6, **hard-coded in the reports**. `CreditDebit` = natural sign. |
| `finance.Account` | Chart of accounts. `Active = 0` hides from entry drop-downs, keeps history. |
| `finance.TransactionType` | 1 Journal, 2 Expense, 3 Income, 4 Sale |
| `finance.Transaction` | Header: type, `Date` (DATE), `Reference` (`PREFIX-yyyymmdd-contactid`) |
| `finance.TransactionDetail` | Lines: account, `Date` (DATE), description, `Amount` (always positive), **`Direction` (1 debit, −1 credit)**, optional `ContactId` |

**`Direction` is the whole of double entry.** Every derived figure is a form of
`SUM(Amount * Direction)` — see the expression table in
[FinanceSchema](../Database/FinanceSchema.md#financetransactiondetail--journal-lines). `Date` is duplicated on
header and line; the lines are what every report filters on.

### Seeded accounts the code depends on

| Id | Account | Type | Used for |
|---|---|---|---|
| 3 | Owner's Capital/Investment | Equity | Contra for every user-entered expense and every stock purchase |
| 4 | Owner's Drawings | Equity | Contra for every user-entered income and every sale receipt; stock taken for personal use |
| 6 | Inventory | Asset | Stock purchases (Dr), cost released by sales and write-offs (Cr) |
| 8 | Advertising & Promotion | Expense | Stock used for promotion |
| 9 | Cost of Goods Sold | Expense | Cost released by a confirmed sale |
| 10 | Inventory Shrinkage | Expense | Stock deleted or damaged |
| 110 | Sales – Art | Revenue | Every stock-sale receipt |

The remaining seeded accounts (1 Accounts Payable, 2 Accounts Receivable, 5 Other Income,
7 Inventory Rounding Differences, 111 Sales – Skincare, 112–116 expense categories) and any the
user adds are used only through the entry pages.

### No bank account

There is **no bank account and no cash book**. The business has no separate bank account: costs
are paid personally and sale proceeds are banked personally, so **the contra side of every
expense or item of income is the owner's equity, not cash**. An expense paid personally *is*
capital introduced; income received personally *is* a drawing. `finance.BankAccount` and
`finance.BankAccountDetail` exist only as commented-out files — an abandoned design.

There is also no period close. Nothing locks a prior year; retained earnings are recomputed from
the whole history every time the balance sheet runs.

---

## 3. How transactions get created

Three routes.

### 3.1 `Transaction_CreateExpenseIncome` — expense or income against owner's equity

Takes **one** account plus a type, and writes both sides:

| Type | Chosen account | Direction | Contra account (hard-coded) |
|---|---|---|---|
| Expense (2) | the expense (or Inventory) account | debit | **3 Owner's Capital/Investment** (credit) |
| Income (3) | the income account | credit | **4 Owner's Drawings** (debit) |

The user picks a category and an amount; the counterparty is implied. Used by the Expenses,
Income and Owner's Account pages, and by `StockOrder_CreateStockOrderPayments` (Expense to
Inventory) and `StockSale_ConfirmPayment` (Income to 110).

`Transaction_UpdateExpenseIncome` mirrors it: it locates the paired line by
`TransactionId + AccountId = associated account`, updates both, and re-derives the associated
account from the transaction type rather than trusting what is stored.

`Transaction_DeleteByDetailId` soft-deletes the header and **every** line under it, given any one
line id.

### 3.2 `Transaction_Create` — a general two-sided journal

Takes `@DebitAccountId` and `@CreditAccountId` explicitly and writes the header plus two lines
(reference prefix `JNL` / `EXP` / `INC` / `SAL` by type).

### 3.3 Source documents post their own journals, in SQL

`Transaction_Create` is **never called from C#**. It is called from other stored procedures at the
moment a business event is recorded, inside the same SQL transaction:

| Source | Journal |
|---|---|
| [`StockSale_ConfirmSale`](../../../StockManagement.Database/dbo/Stored%20Procedures/StockSale_ConfirmSale.sql) | Dr 9 COGS / Cr 6 Inventory for the FIFO cost released by each line. The `TransactionDetailId` is written back onto `StockSaleDetail`, so source row and posting are linked both ways. |
| [`Activity_Create`](../../../StockManagement.Database/dbo/Stored%20Procedures/Activity_Create.sql) | Deleted or damaged → Dr 10 Inventory Shrinkage; promotional use → Dr 8 Advertising & Promotion; personal use → Dr 4 Owner's Drawings; each Cr 6 Inventory |

If the posting fails, the proc raises and the whole business transaction rolls back. **The ledger
cannot drift out of step with the source document.** Keep this pattern for any new posting.

---

## 4. Conventions the module follows

- **Naming**: `finance.<Entity>_<Action>`.
- **`@Success BIT OUTPUT`** on mutating procs (except `Account_Delete`); `@Id` /
  `@TransactionDetailId` output on creates. The repository throws `UnauthorizedAccessException`
  when `@Success = 0`.
- **`@CurrentUserId`** on every mutating proc — recorded in the audit columns.
- **Soft delete** everywhere; every read filters `Deleted = 0`.
- **Audit columns** `CreateUserId / CreateDate / AmendUserId / AmendDate` (`DATETIME`); business
  dates are `DATE`.

### Dates — the rule that cost 42 corrupted receipts

Transaction dates are **calendar dates, not instants**:

- Stored as `DATE` (`finance.Transaction.Date`, `finance.TransactionDetail.Date`).
- Passed to Dapper as `DbType.Date` via `ReportRepository.AddDate`, so no stray time component can
  reach a comparison.
- Serialised by the client through
  [`ApiJson.Options`](../../../StockManagement/StockManagement.Client/Services/ApiJson.cs) on
  **every** `PostAsJsonAsync` / `PutAsJsonAsync`. Blazor WASM runs in browser-local time; without
  this, midnight on 31 March serialises as `2026-03-31T00:00:00+01:00` during British Summer Time,
  the UTC container converts it to 23:00 on the 30th, and the transaction lands in the wrong day —
  and, at a year end, the wrong year. It was invisible all winter, when the offset is zero.
- Query-string dates go as `yyyy-MM-dd`.

**Report ranges are half-open**: `>= @FromDate AND < DATEADD(DAY, 1, @ToDate)`. Never
`<= DATEADD(DAY, 1, @ToDate)` — that pulls in the day after the period end.

---

## 5. The layer stack

```
Blazor page (WASM)                       Client/Pages/Finance/
  → IXxxDataService (HTTP)               Client/Services/Finance/
  → XxxController (api/[controller])     ApiControllers/Finance/
  → IXxxService (AutoMapper)             StockManagement.Services/Finanace/   ← typo is in the real path
  → IXxxRepository (Dapper)              StockManagement.Repositories/Finance/
  → finance.Xxx_* stored procedure
```

The repository-interface namespace is `StockManagement.Repositories.Interfaces.Finanace` — same
typo. Don't reproduce it in new code.

| Layer | Files |
|---|---|
| Database | `finance/Tables/{Account,AccountType,Transaction,TransactionDetail,TransactionType}.sql`; `finance/Stored Procedures/{Account_*,AccountType_LoadAll,Transaction_*,TransactionDetail_*,TransactionType_LoadAll}.sql` |
| Models — DTO | `Dto/Finance/{AccountDto,AccountTypeDto,TransactionDetailDto,TransactionTypeDto}.cs` |
| Models — API | `Finance/{AccountEditModel,AccountResponseModel,AccountTypeEditModel,AccountTypeResponseModel,TransactionDetailEditModel,TransactionDetailResponseModel,TransactionFilterModel,TransactionFilteredResponseModel}.cs` |
| Repositories | `Finance/{AccountRepository,AccountTypeRepository,TransactionRepository}.cs` |
| Services | `Finanace/{AccountService,AccountTypeService,TransactionService}.cs` |
| API | `ApiControllers/Finance/{AccountController,AccountTypeController,TransactionController}.cs` |
| Client services | `Client/Services/Finance/{AccountDataService,AccountTypeDataService,TransactionDataService}.cs` |
| Prerender stubs | `ClientDataServices/Finance/Client*DataService.cs` (all throw `NotImplementedException`) |
| Pages | `Client/Pages/Finance/{Accounts,Expenses,Income,Transactions,OwnersAccount}.razor` (+ `.razor.cs`) |
| Components | `Client/Components/Finance/{AccountEditModal,TransactionDetailEditModal}.razor` |

`AccountDataService` subclasses `GenericDataService` with `ApiControllerName = "Account"` and adds
`GetAllAsync(includeInactive)` / `GetByTypeAsync`. `TransactionDataService` does **not** subclass
it — its operations (`CreateExpenseIncomeAsync`, `UpdateExpenseIncomeAsync`,
`DeleteByDetailIdAsync`, `GetFilteredAsync`, `GetTotalAmountFilteredAsync`,
`GetDetailByAccountTypeAsync`, `GetDetailByAccountAsync`) are not plain CRUD — so it builds its own URLs, formatting dates as
`yyyy-MM-dd` and posting bodies with `ApiJson.Options`.

> `TransactionController` is missing the `[Authorize]` attribute that every other controller has.

---

## 6. Screens

| Route | Page | What it does |
|---|---|---|
| `/accounts` | `Accounts.razor` + `AccountEditModal` | Chart of accounts: list (optionally including inactive), add, edit, deactivate, delete. Under **Settings Options**. |
| `/expenses` | `Expenses.razor` + `TransactionDetailEditModal` | Lines on Expense accounts (`AccountTypeId = 4`); add/edit/delete creates or changes an Expense transaction against account 3 |
| `/income` | `Income.razor` + `TransactionDetailEditModal` | Same screen for Revenue accounts (`AccountTypeId = 3`) and Income transactions against account 4 |
| `/transactions` | `Transactions.razor` | Filtered, paged view of every ledger line (`TransactionFilterModel`: dates, account, contact, transaction type, page, page size) |
| `/owners-account` | `OwnersAccount.razor` | The **owner's spreadsheet** — nav label "*<OwnerName>*'s Spreadsheet" (from `dbo.Setting` 6). Lists every line on accounts 3 and 4 together (`AccountId = -1`) with a running total from `GetTotalAmountFiltered`, and lets the owner add an expense or income directly. It replaces the spreadsheet the owner kept before the module existed. |
| `/inventory` | `InventoryBatchList.razor` | See [InventoryBatches](InventoryBatches.md) |

`Expenses` and `Income` are the same screen with a different account-type constant and transaction
type: list + Bootstrap modal, the standard CRUD pattern.

`TransactionDetail_LoadFiltered` treats **`@AccountId = -1` as "both owner equity accounts (3 and
4)"** — the *Capital & Drawings* option, and the basis of the owner's spreadsheet.

---

## 7. Traps

1. **Account type ids and the account ids in §2 are schema.** Reports and posting procs hard-code
   them.
2. **Post journals from the source-document stored procedure, in the same SQL transaction** —
   never from C#.
3. **`ApiJson.Options` on every POST/PUT** carrying a date.
4. **Half-open date ranges**, `< DATEADD(DAY, 1, @ToDate)`.
5. Soft-deleting an activity, stock order or delivery note never reverses its ledger posting; only
   `StockSale_ResetSale` and `Transaction_DeleteByDetailId` remove postings.
