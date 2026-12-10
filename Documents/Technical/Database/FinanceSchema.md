# `finance` Schema

**The general ledger (chart of accounts, double-entry transactions), FIFO inventory batches, and
every finance and stock-valuation report.** Conventions are in
[Overview.md](Overview.md#2-conventions).

Source: [`StockManagement.Database/finance/`](../../../StockManagement.Database/finance/)

The schema holds two things that are related but separate:

- **The ledger core** — `AccountType`, `Account`, `TransactionType`, `Transaction`,
  `TransactionDetail`, and the `Report_*` procedures that read them. Generic double-entry
  bookkeeping.
- **Inventory valuation** — `InventoryBatch`, `InventoryBatchActivity`, `InventoryBatchStatus`,
  `vw_InventoryBatchMovement`, `Report_InventoryValue`, `Report_StockValuation`,
  `Report_StockReconciliation`. Stock-specific; it feeds the ledger's Inventory account.

How the ledger is used is covered in [FinanceLedger](../Features/FinanceLedger.md) and
[FinanceReports](../Features/FinanceReports.md); the batches in
[InventoryBatches](../Features/InventoryBatches.md) and
[StockValuation](../Features/StockValuation.md).

---

## 1. Ledger tables

### `finance.AccountType`
Seeded, `SMALLINT` id, **not** identity. Reports hard-code the ids.

| Id | Type | CreditDebit |
|---|---|---|
| 1 | Asset | 1 |
| 2 | Liability | −1 |
| 3 | Revenue | −1 |
| 4 | Expense | 1 |
| 5 | Equity | −1 |
| 6 | Long-term Liability | −1 |

`CreditDebit` is the sign that turns a raw balance into the account's natural presentation (+ for
debit-natured, − for credit-natured). Only `TransactionDetail_LoadTotalFiltered` uses it; the
year-end reports flip signs explicitly in each query.

### `finance.Account`
The chart of accounts. `Id` (identity), `AccountTypeId`, `Name NVARCHAR(255)`, `Notes`, `Active`,
`Deleted`, full audit. `Active = 0` hides an account from entry drop-downs without losing history.
Accounts 3, 4, 6, 7, 8, 9, 10 and 110 are referenced by literal id — see
[Overview.md](Overview.md#3-hard-coded-ids).

### `finance.TransactionType`
Seeded: 1 Journal, 2 Expense, 3 Income, 4 Sale.

### `finance.Transaction` — journal header
`Id`, `TransactionTypeId`, `Date DATE`, `Reference NVARCHAR(256)`, `Deleted`, audit.
`Reference` is generated in SQL as `PREFIX-yyyymmdd-contactid` — `JNL`, `EXP`, `INC` or `SAL`,
e.g. `EXP-20260331-14`.

### `finance.TransactionDetail` — journal lines

| Column | Notes |
|---|---|
| `TransactionId` | → `Transaction` |
| `AccountId` | → `Account` |
| `Date DATE` | Duplicated from the header. **Every report filters on the line date.** |
| `Description NVARCHAR(512)` | |
| `Amount MONEY` | **Always positive** |
| `Direction SMALLINT` | **`1` = debit, `-1` = credit** |
| `ContactId NULL` | → `dbo.Contact` — the only analysis dimension on a line |

`Direction` is the whole of double entry. Every derived figure is a form of
`SUM(Amount * Direction)`:

| Want | Expression |
|---|---|
| Net movement, debit-positive | `SUM(td.Amount * td.Direction)` |
| A credit balance (revenue, equity) as a positive number | `SUM(td.Amount * td.Direction * -1)` |
| Effect on profit | `SUM(td.Amount * td.Direction * -1)` — revenue credits add, expense debits subtract |
| Debit column of a trial balance | `SUM(CASE WHEN Direction = 1 THEN Amount ELSE 0 END)` |

Every transaction's lines net to zero. Nothing in the schema enforces that — the posting procedures
always write balanced pairs.

### Not live

- `finance.BankAccount`, `finance.BankAccountDetail` and the `finance.StatementTableType` type
  are **commented-out files** — an abandoned bank-statement import design. The business has no
  separate bank account (see [FinanceLedger](../Features/FinanceLedger.md#no-bank-account)).
- `finance.Invoice` / `finance.InvoiceDetail` exist in the schema but nothing reads or writes them.
  The sale invoice PDF is built from `dbo.StockSale`.

There is no period close. Retained earnings are recomputed from full history each time the balance
sheet runs.

---

## 2. Inventory tables

### `finance.InventoryBatchStatus`
Seeded: 1 Pending (paid for, not yet received), 2 Active, 3 Depleted.

### `finance.InventoryBatch`
One row per parcel of stock **at one location at one unit cost**.

| Column | Notes |
|---|---|
| `InventoryBatchStatusId` | Only **Active** batches can be moved or consumed |
| `ProductId`, `ProductTypeId`, `LocationId` | |
| `InitialQuantity`, `QuantityRemaining` | `QuantityRemaining` is a **running** figure — current only, no history |
| `UnitCost MONEY` | Purchase cost, carried unchanged through moves |
| `PurchaseDate DATE` | FIFO order key; carried unchanged through moves |
| `OriginalInventoryBatchId` | The batch as originally purchased. Equal to `Id` on a purchased batch; a batch split off by a move points at its origin. |

### `finance.InventoryBatchActivity`
Links a batch to the `dbo.Activity` that changed it: `InventoryBatchId`, `ActivityId`,
`Quantity` (always positive). One activity can touch several batches (FIFO across batches, or the
two sides of a move).

### `finance.vw_InventoryBatchMovement`
Turns every `InventoryBatchActivity` row into a signed quantity dated by `Activity.ActivityDate`:

| `ActionId` | Sign |
|---|---|
| 1 Add new stock | + |
| 2 Move stock room → location | − on the stock room batch (`LocationId = 1`), + on the destination batch |
| 3 Return location → stock room | + on the stock room batch, − on the other |
| 4–8 | − |

Filters `InventoryBatchActivity.Deleted = 0` and `InventoryBatch.Deleted = 0` but **deliberately
not `Activity.Deleted`** — `Activity_Delete` does not reverse the stock movement, so the batch
activity rows remain authoritative. Summing `SignedQty` across all dates reproduces
`QuantityRemaining` for every batch. See [StockValuation](../Features/StockValuation.md).

---

## 3. Table types

| Type | Columns | Used by |
|---|---|---|
| `finance.StockPaymentTableType` | `UnitPrice`, `StockOrderDetailId`, `ProductId`, `ProductTypeId`, `Quantity` | `dbo.StockOrder_CreateStockOrderPayments` |
| `finance.StockSaleConfirmTableType` | `UnitPrice`, `StockSaleDetailId`, `ProductId`, `ProductTypeId`, `Quantity` | `dbo.StockSale_ConfirmSale`, `dbo.StockSale_CreateEventSale` (ignores `StockSaleDetailId`) |

---

## 4. Stored procedures

### Accounts

| Procedure | Notes |
|---|---|
| `AccountType_LoadAll` | |
| `Account_Create` / `Account_Update` | `@Success`, `@Id` output |
| `Account_Delete(@Id, @CurrentUserId)` | Soft delete. No `@Success` parameter. |
| `Account_LoadAll(@ActiveOnly)` / `Account_LoadById` / `Account_LoadByType(@AccountTypeId, @ActiveOnly = 1)` | |

### Posting

| Procedure | Writes | Called from |
|---|---|---|
| `Transaction_Create` | Header + two lines: `@DebitAccountId` (Direction 1), `@CreditAccountId` (−1). Returns `@TransactionDetailId` of the debit line. | **Only other procs** — `Activity_Create`, `StockSale_ConfirmSale`. Never from C#. |
| `Transaction_CreateExpenseIncome` | Header + the chosen account line + a contra line on a **hard-coded** equity account: Expense (2) → Dr account / Cr **3 Owner's Capital**; Income (3) → Cr account / Dr **4 Owner's Drawings**. Returns `@TransactionDetailId` (the account line) and `@TransactionId`. | `TransactionController` (Expenses, Income, owner's spreadsheet), `StockOrder_CreateStockOrderPayments`, `StockSale_ConfirmPayment` |
| `Transaction_UpdateExpenseIncome` | Updates both lines; finds the paired line by `TransactionId + AccountId = associated account`, re-deriving the associated account from the type | `TransactionController` |
| `Transaction_DeleteByDetailId` | Soft-deletes the header and **every** line, given any one line id | `TransactionController` |

### Ledger queries

| Procedure | Notes |
|---|---|
| `TransactionDetail_Load` | Date range, account, type |
| `TransactionDetail_LoadByAccount` / `_LoadByAccountType` | Expenses / Income pages |
| `TransactionDetail_LoadFiltered` | Dates, account, contact, type, paging. **`@AccountId = -1` means accounts 3 and 4 together** (*Capital & Drawings*). Returns Debit/Credit columns. |
| `TransactionDetail_LoadTotalFiltered` | Same filters, `@TotalAmount OUTPUT` signed by `AccountType.CreditDebit` |
| `TransactionType_LoadAll` | |

### Inventory batches

| Procedure | Notes |
|---|---|
| `InventoryBatch_Create` | Creates a batch and its first `InventoryBatchActivity`. Used by migration scripts; the live purchase path inserts batches inside `StockOrder_CreateStockOrderPayments`. |
| `InventoryBatch_MoveQuantity` | FIFO (`PurchaseDate`, `Id`) over **Active** batches at `@FromLocationId`; for each batch consumed, decrements it, inserts a new Active batch at `@ToLocationId` with the same `UnitCost`, `PurchaseDate` and `OriginalInventoryBatchId`, and writes an `InventoryBatchActivity` row on **both**. Raises *"Not enough stock to fulfil the move request"* if short. |
| `InventoryBatch_ReduceQuantity` | FIFO over Active batches at `@LocationId`; decrements, marks fully-used batches Depleted, writes `InventoryBatchActivity`, returns `@CostRemoved = Σ qty × UnitCost`. Raises *"Not enough stock to fulfil request"* if short. |
| `InventoryBatch_SaleCost(@StockSaleId, @SaleCost OUTPUT)` | FIFO cost of a confirmed sale |
| `InventoryBatch_LoadFiltered` | Status (0 = all), product, type, location, purchase date, paging |
| `InventoryBatchActivity_LoadByInventoryBatchId` | Batch history with action, location, notes, and linked order/sale ids |

### Reports

All read-only. Ledger reports take `@FromDate DATE`, `@ToDate DATE` and use a half-open range via
`@ToExclusive`.

| Procedure | Extra parameters | Purpose |
|---|---|---|
| `Report_TrialBalance` | | Debit / credit / net per account for the period |
| `Report_ProfitAndLoss` | `@Basis` (1 accruals, 2 cash) | Income / Cost of Sales / Expenses — **all amounts positive**, `SectionId` 1/2/3 |
| `Report_BalanceSheet` | `@Basis` | Position **at** `@ToDate` (cumulative); `@FromDate` only splits retained earnings b/f from profit for the period |
| `Report_NominalLedger` | `@AccountId` (0 all) | Every posting by account with opening and running balance |
| `Report_IncomeExpenditure` | `@SectionId` (0 both, 1 income, 2 expenditure) | Line-by-line, with `IsNonCash` |
| `Report_ContactExpenses` | `@ContactId`; dates default to all | Expense-account lines (`AccountTypeId` 4) posted against one contact, e.g. an event's pitch fee, **excluding any transaction that credits account 6 Inventory** (COGS, write-offs, promotional use — stock cost is already in the sales figures). `Amount` = `Amount × Direction`, so refunds are negative. Used by the Sales Report for net profit. |
| `Report_OwnersAccount` | | Capital introduced and drawings, categorised |
| `Report_YearEndChecks` | | Cut-off exceptions; reads `dbo.StockSale` / `dbo.StockOrder` |
| `Report_InventoryValue` | `@TotalActiveValue`, `@TotalValue` OUTPUT | Current value from `QuantityRemaining` (active; active + pending) |
| `Report_StockValuation` | `@AsAtDate`, `@LocationId`, `@ProductTypeId`, `@ProductId` (0 all) | Historic quantity, cost (FIFO) and market value from `vw_InventoryBatchMovement` |
| `Report_StockReconciliation` | | Closing stock per ledger vs per stock records |

The cash-basis exclusion test — used by the P&L, balance sheet, income & expenditure and owner's
account reports — always takes this form:

```sql
NOT EXISTS (SELECT 1 FROM finance.TransactionDetail x
            WHERE x.TransactionId = td.TransactionId
              AND x.AccountId = 6 AND x.Direction = -1 AND x.Deleted = 0)
```

i.e. "this journal does not credit Inventory". Report semantics are documented in
[FinanceReports](../Features/FinanceReports.md).
