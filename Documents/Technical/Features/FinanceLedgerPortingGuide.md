# Porting the Finance Ledger to Property Portfolio Manager

**What to keep, drop and change when reusing StockManagement's accounts module in Property
Portfolio Manager — a solution that has a property portfolio rather than stock, needs transactions
allocated to individual properties, and is migrating off FreshBooks.**

This is a design guide for another solution, kept here because it is written against this
codebase. Read [FinanceLedger](FinanceLedger.md) and [FinanceReports](FinanceReports.md) first:
this document assumes them.

---

## 1. What ports unchanged

The entire ledger core: the four tables (`AccountType`, `Account`, `Transaction`,
`TransactionDetail`) plus `TransactionType`, `Transaction_Create`, the `Direction` convention, soft
deletes, `@Success` / `@CurrentUserId`, the half-open date ranges, `DATE` columns, `ApiJson`,
`GenericDataService`, `FinanceReportBase`, `ReportPeriodFilter`, `FinanceReportDocument`, the PDF
controller shape and the year-end pack, and the trial balance, nominal ledger, income and
expenditure and owner's account reports.

## 2. What to drop

Everything inventory: `InventoryBatch`, `InventoryBatchActivity`, `InventoryBatchStatus`,
`vw_InventoryBatchMovement`, `Report_InventoryValue`, `Report_StockValuation`,
`Report_StockReconciliation`, the Inventory and Cost of Goods Sold accounts, the stock half of
`Report_YearEndChecks`, and the `AccountId = 6` cash-basis exclusion logic. Also drop the
commented-out `BankAccount` / `BankAccountDetail` files rather than carrying them across.

## 3. Add a real bank account

Property income and expenditure flow through a bank account, so the StockManagement shortcut —
hard-coding the contra side to owner's equity — must go. Change
`Transaction_CreateExpenseIncome` into something like `Transaction_CreatePayment`, taking both the
category account **and** the funding account:

```
@TransactionTypeId  -- Expense = 2, Income = 3
@AccountId          -- the expense or income category
@PaidFromAccountId  -- bank, credit card, or owner's capital where paid personally
```

with `Direction` on the category line as before and the opposite on the funding line. Seed a
`Bank Current Account` as an Asset. Keep Owner's Capital/Investment and Owner's Drawings — a
portfolio owner still introduces funds and takes drawings — but they become one option among
several rather than the only contra.

Once there is a bank account, an accruals ledger becomes worth having: rent **due** (debit Rent
Receivable, credit Rental Income) separate from rent **received** (debit Bank, credit Rent
Receivable). That is two `Transaction_Create` calls, no new machinery.

Keep the source-document pattern: recording a rent receipt or a property expense posts its own
journal from within the same stored procedure that writes the source row.

## 4. Property allocation — the one genuinely new requirement

StockManagement has exactly one analysis dimension on a ledger line: `ContactId`. Property
Portfolio Manager needs a second, and it must be **optional** — a mortgage payment belongs to one
property, an accountancy fee belongs to the portfolio as a whole.

**Put it on the detail line, not the header:**

```sql
ALTER TABLE [finance].[TransactionDetail]
    ADD [PropertyId] INT NULL
        CONSTRAINT [FK_TransactionDetail_Property]
        FOREIGN KEY REFERENCES [dbo].[Property]([Id]);
```

Line-level, because a single invoice can cover several properties, and because the two sides of a
journal are not always allocated the same way (a bank line is portfolio-level even when the
expense line it settles belongs to one property). `NULL` means portfolio-level — do **not** invent
a magic "Portfolio" property row, or every report has to special-case it.

This changes surprisingly little:

- `Transaction_Create` and the payment proc take `@PropertyId INT = NULL` per side and store it.
- `TransactionDetailEditModel` / `Dto` / `ResponseModel` gain `PropertyId` + `PropertyName`, and
  the edit modal gains a property drop-down whose first entry is *"Whole portfolio"*.
- `TransactionFilterModel` gains `PropertyId`, and `TransactionDetail_LoadFiltered` gains the same
  `ISNULL(@PropertyId, 0) = 0 OR td.PropertyId = @PropertyId` pattern already used for
  `@ContactId`.
- Every report proc takes `@PropertyId INT = 0` (0 = whole portfolio) and adds one predicate.
  `ReportPeriodFilter` gains an optional property selector, and `PeriodQuery` gains
  `&propertyId=…` so the PDF link stays in step.

**Decide up front how a property-filtered report treats unallocated lines.** Recommended: a
property-filtered P&L shows only that property's lines and says so in the sub-heading
("Property: 14 Acacia Avenue — excludes unallocated portfolio costs"). Silently apportioning
portfolio overheads across properties is a business decision, not a reporting one; if it is wanted
later, do it as a separate *"P&L by property"* report with an explicit apportionment basis,
leaving the statutory P&L alone.

A **per-property profit and loss** — one column per property plus an unallocated column — is
likely the report the module is really for, and is worth designing in from the start.

A property-filtered **balance sheet** does not balance in general: a mortgage is property-level but
the bank account is not. Either restrict property filtering to the P&L and transaction listings,
or accept and label the imbalance. Restricting it is the honest choice.

## 5. Chart of accounts

Start from the same six account types (they are generic), and seed something like:

| Type | Accounts |
|---|---|
| Asset | Bank Current Account, Rent Receivable, Tenant Deposits Held, Property at Cost |
| Liability | Accounts Payable, Tenant Deposits (liability), Accruals |
| Long-term Liability | Mortgage — *(one per property, or one with `PropertyId` on the lines)* |
| Revenue | Rental Income, Other Property Income |
| Expense | Mortgage Interest, Repairs & Maintenance, Letting Agent Fees, Insurance, Ground Rent & Service Charge, Utilities, Council Tax, Accountancy & Professional, Bank Charges |
| Equity | Owner's Capital/Investment, Owner's Drawings |

Keep the seeded `AccountType` ids **1–6 as they are** — the report queries hard-code them, and
keeping them identical means the report SQL ports with only the property predicate added.

Mortgage interest and capital repayment must be split at posting time: interest is an expense,
capital repayment reduces the mortgage liability. That is one `Transaction_Create` with three
lines, or two calls — either way, plan for the split rather than posting the whole direct debit to
one account.

## 6. Accounting basis

Keep the `@Basis` parameter and `AccountingBasis` enum — cash versus accruals is a live choice for
a UK property business too — but the *implementation* is entirely different. There is no inventory
to exclude. Under the cash basis for property, exclude rent accrued but not received and expenses
accrued but not paid, i.e. lines against the receivable and payable accounts. Decide the exact rule
before writing the SQL; do not port the Inventory test and adapt it.

If a cash basis is not needed on day one, drop `@Basis` entirely rather than shipping a parameter
that is ignored — exactly the defect the 02 Aug 2026 rewrite of the P&L and balance sheet had to
fix for `@FromDate`.

## 7. Year end

Replace `FinancialYear` with whatever the portfolio's accounting period is. If it is a company
with a 31 March year end, the helper gets simpler; if it stays a UK personal tax year for a
sole-trader landlord, it ports as is.

Rewrite `Report_YearEndChecks` around property-specific cut-off risks rather than stock: rent due
but never received at the year end, deposits held without a matching liability, mortgage
statements not reconciled, expenses dated in the wrong period, properties with no transactions at
all in the year.

## 8. Suggested build order

1. Tables + seed data (`AccountType`, `TransactionType`, chart of accounts), with `PropertyId` on
   `TransactionDetail` from the very first migration — retrofitting it later means revisiting
   every report.
2. `Transaction_Create`, the payment proc, update and delete procs.
3. Repository → service → controller → client data service for accounts and transactions;
   register in **both** `Program.cs` files.
4. Accounts, Expenses/Income and Transactions pages with the property selector.
5. `Report_TrialBalance` first — it is the smallest report and it proves the ledger balances.
6. P&L and balance sheet, then the detail listings.
7. `FinanceReportBase` + `ReportPeriodFilter`, then the report pages.
8. `FinanceReportDocument` + one PDF, then the rest, then the year-end pack.

---

## 9. Migrating from FreshBooks

The Property Portfolio Manager accounts are currently kept in FreshBooks. The ledger there is
already double-entry, so this is a ledger-to-ledger migration, not a reconstruction — provided the
right report is exported.

### 9.1 What to export

**The General Ledger export is the one that matters.** It is a list of journal lines and maps
almost 1:1 onto `finance.TransactionDetail`.

`Reports → General Ledger` (under Accounting Reports) → `More Actions → Export for Excel` (CSV).

The default columns are only Date, Transaction Type, Transaction Number, Amount and Balance —
**not enough to reconstruct double entry.** Enable before exporting:

- **Debit** and **Credit** — become `Amount` + `Direction`
- **Related Account** — the other side of each posting; the cross-check that the pairing is right
- **Client**, **Vendor** — become `ContactId`
- **Project** — most likely the property dimension; see §9.2
- **Note**, **Account Type**, **Account Subtype**, **Account Number**, **Currency**

Then also export:

| FreshBooks export | Feeds |
|---|---|
| Chart of Accounts (CSV, includes archived and deleted) | `finance.Account`, `finance.AccountType` |
| General Ledger (CSV, one file per financial year) | `finance.Transaction` + `finance.TransactionDetail` |
| Trial Balance (CSV, per year) | Reconciliation only — never imported |
| Clients, Vendors (CSV, includes archived) | `dbo.Contact` |
| Expenses (CSV) + bulk receipt image download | Receipts; the General Ledger does not carry them |
| Invoices (CSV batch) | Cross-check against the receivable postings |
| Balance Sheet and P&L per year (PDF) | Evidence for the accountant, not import |

The accounting reports (Chart of Accounts, General Ledger, Trial Balance) require a **Plus,
Premium or Select** plan. On Lite they do not exist, and the journals would have to be
reconstructed from the invoice and expense lists — a materially harder job. Confirm the plan
before planning anything else.

FreshBooks also has a REST API (OAuth2) with a General Ledger endpoint. For a one-time migration
the CSV exports are simpler; the API only pays off if the extract will be re-run.

### 9.2 Establish the property dimension first

This decides whether `PropertyId` (§4) can be populated by rule or by hand, and it is the question
to answer before exporting anything.

| How property is recorded in FreshBooks | Consequence |
|---|---|
| **Projects** | Best case. The Project column maps straight to `PropertyId`. |
| **Clients** (one per property or tenant) | Works, but `ContactId` and `PropertyId` are conflated; needs a lookup that splits one FreshBooks client into a contact *and* a property. |
| **Separate account per property** (e.g. "Repairs — 14 Acacia Ave") | Works, but property is baked into the chart of accounts — exactly what `PropertyId` exists to avoid. Collapse them to one category account and lift the property out into `PropertyId`. |
| **Free text in the description or note** | Worst case. Partially machine-extractable; expect manual allocation. |

### 9.3 Mapping onto the schema

```
Debit  > 0  →  Amount = Debit,  Direction =  1
Credit > 0  →  Amount = Credit, Direction = -1
```

Group rows by **Transaction Number + Transaction Type** to rebuild the `finance.Transaction`
header; the rows become the detail lines. Do **not** import the **Balance** column — it is a
running total, and `Report_NominalLedger` recomputes it.

- The FreshBooks General Ledger is **accrual basis**, so it contains receivable postings from
  raised invoices, not just cash movements — an argument for building the accruals ledger from day
  one (§3).
- FreshBooks' equity and retained-earnings accounts will not line up with the seeded chart. Map
  those by hand; do not try to write a rule for them.

### 9.4 How much history

- **Opening balances only** — the Trial Balance at the last completed year end, posted as a single
  opening journal. Far less work and risk; what an accountant would normally do. Loses
  per-property history.
- **Full history** — every year's General Ledger imported. Multi-year per-property performance is
  arguably the point of a portfolio system, but the reconciliation burden is real.
- **Recommended middle path** — opening balances at the last year end plus full detail for the
  current year. Earlier years can be backfilled later, because the import is idempotent (§9.5).

### 9.5 Staging and import design

Land the CSVs verbatim in a `staging` schema, map them, then post through the *same*
`Transaction_Create` the application uses. Never `INSERT` into `finance.TransactionDetail`
directly — the posting proc is where balance is enforced.

```sql
CREATE TABLE [staging].[FreshBooksGeneralLedger] (
    [Id]                      INT IDENTITY (1, 1) NOT NULL,
    [ImportBatchId]           UNIQUEIDENTIFIER NOT NULL,
    [SourceTransactionNumber] NVARCHAR (50)  NOT NULL,
    [SourceTransactionType]   NVARCHAR (100) NOT NULL,
    [Date]                    DATE           NOT NULL,
    [AccountName]             NVARCHAR (255) NOT NULL,
    [AccountNumber]           NVARCHAR (50)  NULL,
    [RelatedAccountName]      NVARCHAR (255) NULL,
    [Description]             NVARCHAR (512) NULL,
    [Note]                    NVARCHAR (4000) NULL,
    [Debit]                   MONEY          NOT NULL CONSTRAINT [DF_FBGL_Debit]  DEFAULT (0),
    [Credit]                  MONEY          NOT NULL CONSTRAINT [DF_FBGL_Credit] DEFAULT (0),
    [Currency]                NVARCHAR (3)   NULL,
    [ClientName]              NVARCHAR (255) NULL,
    [VendorName]              NVARCHAR (255) NULL,
    [ProjectName]             NVARCHAR (255) NULL,
    [ImportedTransactionId]   INT            NULL,   -- set once posted
    CONSTRAINT [PK_FreshBooksGeneralLedger] PRIMARY KEY CLUSTERED ([Id] ASC)
);
```

Plus three hand-maintained mapping tables — `staging.AccountMap`, `staging.PropertyMap`,
`staging.ContactMap` — each holding the FreshBooks name and the target id. Populate them by hand,
review them, and keep them in source control: they *are* the migration decisions.

Add a source key to the ledger so re-import is safe and every posting traces back:

```sql
ALTER TABLE [finance].[Transaction] ADD [SourceReference] NVARCHAR (100) NULL;
CREATE UNIQUE INDEX [UX_Transaction_SourceReference]
    ON [finance].[Transaction] ([SourceReference]) WHERE [SourceReference] IS NOT NULL;
```

This mirrors the link between `StockSaleDetail.TransactionDetailId` and its posting.

`staging.FreshBooksGeneralLedger_Import` then, per source transaction:

1. Skips it if `SourceReference` already exists — that makes the import idempotent.
2. **Refuses to post unless `SUM(Debit) = SUM(Credit)`** for the group, recording a rejection
   rather than posting half a journal.
3. Fails loudly on any unmapped account, contact or property — never silently defaults to a
   suspense account or to `PropertyId = NULL`.
4. Calls `Transaction_Create` and writes the resulting id back to `ImportedTransactionId`.

Rejections go in a `staging.ImportException` table with the batch id and reason, so the run
produces a work list rather than a stack trace.

### 9.6 Reconciliation is the acceptance test

Import is done when, **for every financial year**:

- Total debits equal total credits in `finance.TransactionDetail`.
- `Report_TrialBalance` matches the FreshBooks Trial Balance, account by account.
- `Report_ProfitAndLoss` net profit matches the FreshBooks P&L.
- `Report_BalanceSheet` at the year end matches the FreshBooks Balance Sheet, and balances.
- Every property's allocated total agrees with whatever per-property figures exist today.

Reconcile each year as it is imported, not all at the end.

### 9.7 Cautions

- **Export year by year** — avoids timeouts and gives a natural reconciliation unit.
- **Do not cancel FreshBooks until the import is reconciled and signed off.** Confirm the
  record-retention period on property income with the accountant before letting it lapse.
- **Keep the raw CSVs** exactly as exported, somewhere durable. They cannot be re-exported once the
  subscription ends.
- **Check the Currency column** before assuming everything is GBP.

---

## 10. Traps worth restating

1. **Never sum P&L rows.** `Income − CostOfSales − Expenses`.
2. **Half-open date ranges.** `< DATEADD(DAY, 1, @ToDate)`, never `<=`.
3. **`ApiJson.Options` on every POST/PUT** carrying a date.
4. **The balance sheet is cumulative to `@ToDate`.** `@FromDate` only splits retained earnings.
5. **A parameter that is accepted but ignored is worse than no parameter.**
6. **Account type ids — and any account ids a posting proc references — are schema.** Document any
   you hard-code, or look them up by a stable code column.
7. **Post journals from the source-document stored procedure, in the same SQL transaction.**
8. **A migration that runs without error is not a migration that worked.** Reconcile every year
   against the source system's own trial balance, and never post an unbalanced transaction or
   silently default an unmapped account.
