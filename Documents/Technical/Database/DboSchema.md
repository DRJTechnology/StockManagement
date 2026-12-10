# `dbo` Schema

**Stock, trading documents, settings and error logging.** Conventions (soft delete, `@Success`,
`@CurrentUserId`, audit columns) are described in [Overview.md](Overview.md#2-conventions) and are
not repeated per table.

Source: [`StockManagement.Database/dbo/`](../../../StockManagement.Database/dbo/)

---

## 1. Entity relationships

```
ContactType ─< Contact ─< Location ─< DeliveryNote ─< DeliveryNoteDetail ──┐
                  │           │                                             │
                  │           └──< StockSale ─< StockSaleDetail ────────────┤
                  │                    │              │                     │
                  └──< StockOrder ─< StockOrderDetail ┼─────────────────────┤
                           │                │         │                     │
                           │                │         └─▶ finance.TransactionDetail
                           └─▶ finance.Transaction                          │
                                            └─▶ finance.InventoryBatch      │
                                                                            ▼
Action ─< Activity >── Product, ProductType, Location;  optional FK to one detail row above
Setting, ErrorLog, ReleaseScriptLog (stand-alone)
```

`Activity` is the hub: every stock movement is an activity, and each document detail row
(delivery note, sale, order) creates exactly one activity that points back to it.

---

## 2. Reference tables

### `dbo.Product`
The *design* — one row per artwork / skincare item. `Id` (identity), `ProductName NVARCHAR(50)`.

### `dbo.ProductType`
The *format* a product is sold in (original, print, card, …). `ProductTypeName`,
`DefaultCostPrice MONEY NULL`, `DefaultSalePrice MONEY NULL`. The defaults pre-fill unit prices
when paying for a stock order and confirming a sale, and `DefaultSalePrice` is the "market value"
in the stock valuation. Stock is always identified by the pair **(ProductId, ProductTypeId)**.

### `dbo.Location`
Where stock is held. `Name`, `Notes`, `ContactId NULL` → `Contact` (the venue's customer
contact — selecting a location on a sale defaults its customer). **`Id = 1` is the stock room.**

### `dbo.ContactType`
Seeded, `SMALLINT` id: 1 Supplier, 2 Customer, 3 Customer and supplier.

### `dbo.Contact`
Suppliers and customers. `Name NVARCHAR(100)`, `ContactTypeId` → `ContactType`, `Notes`.
`Contact_LoadByType` returns the requested type **plus** type 3.

### `dbo.Action`
Seeded, non-identity. `ActionName`, `Direction SMALLINT`, `AffectStockRoom BIT`. The ids drive all
stock logic:

| Id | Action | Stock effect |
|---|---|---|
| 1 | Add new stock to | + at location (always the stock room in practice) |
| 2 | Move from stock room to | − stock room, + location |
| 3 | Return to stock room from | − location, + stock room |
| 4 | Delete stock | − |
| 5 | Sale from | − |
| 6 | Promotional use | − |
| 7 | Damaged stock | − |
| 8 | Personal use | − |

### `dbo.Setting`
Seeded key/value: `Id INT` (non-identity), `SettingName`, `SettingValue NVARCHAR(255)`. Ids map to
`SettingEnum` (business name, website, bank account name/number/sort code, owner name).

---

## 3. Stock movement

### `dbo.Activity`
One row per stock movement.

| Column | Notes |
|---|---|
| `ActivityDate DATE` | The date the stock moved. **Drives every point-in-time stock figure.** |
| `ActionId` | → `Action` |
| `ProductId`, `ProductTypeId`, `LocationId` | What and where |
| `Quantity INT` | Always positive; sign comes from the action |
| `Notes NVARCHAR(1024)` | Free text |
| `DeliveryNoteDetailId`, `StockSaleDetailId`, `StockOrderDetailId` | At most one is set — the document line that created the activity. All null for manual activities. |

Activities created directly (from the Activities page or the Stock Report) go through
`Activity_Create`, which also moves inventory batches and posts ledger journals. Activities
created by documents are inserted by the document's `*Detail_Create` proc and only affect batches
when the document is confirmed. See [Activities](../Features/Activities.md).

---

## 4. Documents

All three documents are header + detail. Each detail row creates one `Activity` in the same
transaction; header date and location edits are pushed down to those activities.

### `dbo.StockOrder` / `dbo.StockOrderDetail` — buying or producing stock
| Header column | Notes |
|---|---|
| `Date DATE` | Order date; for self-produced stock also the batches' `PurchaseDate` |
| `ContactId NULL` → `Contact` | The supplier. **NULL for self-produced orders**, so every load joins `Contact` with a `LEFT JOIN` and shows `'Self-produced'` |
| `IsSelfProduced BIT` (default 0) | Stock made in-house from already-expensed consumables: no supplier, no payment, nil cost. Fixed once `PaymentRecorded = 1` |
| `TotalCost MONEY NULL` | Set when payment is recorded; 0 for self-produced |
| `PaymentRecorded BIT` | Payment posted to the ledger and batches created (pending). Also set (with no journal) when self-produced stock is added |
| `StockReceiptRecorded BIT` | Stock received — batches activated. Set at the same time as `PaymentRecorded` for self-produced stock |
| `TransactionId NULL` → `finance.Transaction` | The purchase journal; always NULL for self-produced |

Detail: `ProductId`, `ProductTypeId`, `Quantity`, `InitialInventoryBatchId NULL` (the batch created
for the line on payment, or when self-produced stock is added). Detail creates an `Action 1`
activity at location 1.
See [StockOrders](../Features/StockOrders.md).

### `dbo.DeliveryNote` / `dbo.DeliveryNoteDetail` — moving stock to a venue
Header: `Date DATETIME`, `LocationId` (destination), `DeliveryCompleted BIT`. Detail: product,
type, quantity; creates an `Action 2` activity at the destination. Setting `DeliveryCompleted`
moves the batches. See [DeliveryNotes](../Features/DeliveryNotes.md).

### `dbo.StockSale` / `dbo.StockSaleDetail` — selling stock
| Header column | Notes |
|---|---|
| `Date DATE`, `LocationId` (sold from), `ContactId` (customer) | |
| `SaleConfirmed BIT` | Stock consumed from batches, cost of sales posted |
| `PaymentReceived BIT` | Income posted |
| `TotalPrice MONEY NULL` | Set on confirmation |
| `TransactionId NULL` → `finance.Transaction` | The income journal |

Detail: product, type, quantity, `UnitPrice MONEY NULL` (set on confirmation),
`TransactionDetailId NULL` → `finance.TransactionDetail` (the COGS posting for the line). Detail
creates an `Action 5` activity at the sale location. See [StockSales](../Features/StockSales.md).

---

## 5. `dbo.ErrorLog` and `dbo.ReleaseScriptLog`

### `dbo.ErrorLog`

`ErrorDate`, `LogLevel`, `Location` (file:line), `StackTrace`, `ProcedureName`, `ErrorNumber`,
`ErrorSeverity`, `ErrorState`, `ErrorLine`, `ErrorMessage`, `UserId`. Written two ways:

- directly from `CATCH` blocks in stored procedures (the `Procedure*` / `Error*` columns);
- from .NET through `DatabaseLogger` → `ErrorLog_Create` (the `LogLevel` / `Location` /
  `StackTrace` columns).

There is no UI over it; query it directly.

### `dbo.ReleaseScriptLog`

One row per one-off release script (`Scripts/V<x.y.z>/*.sql`) applied to this database:
`Version` (folder name without the `V`), `ScriptName` (file name), `Checksum` (SHA-256 of the file
when applied), `Baselined` (1 = recorded as already applied without being run), `AppliedDate`,
`AppliedBy` (`SUSER_SNAME()`). Unique on `(Version, ScriptName)`.

Written and read **only** by [`PowerShell/Test-DatabaseUpdates.ps1`](../../../PowerShell/Test-DatabaseUpdates.ps1),
with plain SQL — no procedures, repository or UI (a deliberate exception to the
stored-procedure rule: the application never touches it). The script also creates the table itself
if it is missing, with the same definition, because Pre-stage scripts run before the DACPAC is
published. See [Overview.md](Overview.md#4-deployment-and-release-scripts).

---

## 6. Stored procedures

### Reference data (plain CRUD)

| Entity | Procedures | Notes |
|---|---|---|
| Product | `Product_Create`, `_Update`, `_Delete`, `_LoadAll` | |
| ProductType | `ProductType_Create`, `_Update`, `_Delete`, `_LoadAll` | Includes default cost/sale prices |
| Location | `Location_Create`, `_Update`, `_Delete`, `_LoadAll` | Ordered by name |
| Contact | `Contact_Create`, `_Update`, `_Delete`, `_LoadAll`, `_LoadByType` | `_LoadByType` includes type 3 |
| Action | `Action_Create`, `_Update`, `_Delete`, `_LoadAll` | No UI for create/update/delete |
| Setting | `Setting_LoadAll`, `Setting_Update(@Id, @SettingValue)` | No create/delete |
| ErrorLog | `ErrorLog_Create` | Called by `DatabaseLogger` |

### Activities

| Procedure | Behaviour |
|---|---|
| `Activity_Create` | In one transaction: inserts the activity, then by action — **2/3** `finance.InventoryBatch_MoveQuantity` between location 1 and `@LocationId`; **4/7** `InventoryBatch_ReduceQuantity` + journal Dr 10 Inventory Shrinkage / Cr 6 Inventory; **6** reduce + Dr 8 Advertising & Promotion / Cr 6; **8** reduce + Dr 4 Owner's Drawings / Cr 6. Action 1 and 5 only insert the row. Errors roll back, log, and re-raise. |
| `Activity_Update` | Updates the row only. **Does not adjust batches or the ledger.** |
| `Activity_Delete` | Soft-deletes the row only. **Does not reverse batches or the ledger** (which is why `vw_InventoryBatchMovement` ignores `Activity.Deleted`). |
| `Activity_LoadAll` | All activities |
| `Activity_LoadFiltered` | Filters (date, action, product, type, location, quantity — all nullable), paging (`@CurrentPage`, `@PageSize`, `@TotalPages OUTPUT`); returns the linked `DeliveryNoteId` / `StockSaleId` / `StockOrderId` for navigation |

### Stock orders

| Procedure | Behaviour |
|---|---|
| `StockOrder_Create` / `_Update` | Take `@IsSelfProduced`; store `ContactId = NULL` when it is set. `_Update` also re-dates the order's activities, and fails if the flag would change after `PaymentRecorded = 1` |
| `StockOrder_Delete` | Soft-deletes header, details and their activities. Does not touch batches or the ledger. |
| `StockOrder_LoadAll` / `_LoadById` | `LEFT JOIN Contact`; `ContactName` is `'Self-produced'` when there is no supplier. `_LoadById` returns two result sets: header, details |
| `StockOrderDetail_Create` | Inserts the line and an `Action 1` activity at location 1 dated the order date |
| `StockOrderDetail_Update` / `_Delete` | Keep the linked activity in step |
| `StockOrder_CreateStockOrderPayments` | Takes `finance.StockPaymentTableType`. Posts `Transaction_CreateExpenseIncome` (type 2, account 6 Inventory → Dr Inventory / Cr 3 Owner's Capital), stamps `TotalCost`, `TransactionId`, `PaymentRecorded`; per line creates a **Pending** `InventoryBatch` at location 1 at the line's unit price, links it to the line's `Action 1` activity via `InventoryBatchActivity`, and sets `InitialInventoryBatchId`. |
| `StockOrder_ActivateStock` | Sets the order's pending batches to **Active** and `StockReceiptRecorded = 1` |
| `StockOrder_AddSelfProducedStock` | Self-produced orders only (`IsSelfProduced = 1`, not yet added — otherwise it raises). **Posts no journal.** Per line creates an **Active** `InventoryBatch` at location 1 with `UnitCost = 0` and `PurchaseDate` = the order date, links it to the line's `Action 1` activity and sets `InitialInventoryBatchId`; then sets `TotalCost = 0`, `PaymentRecorded = 1`, `StockReceiptRecorded = 1` |

### Delivery notes

| Procedure | Behaviour |
|---|---|
| `DeliveryNote_Create` / `_LoadAll` / `_LoadById` | `_LoadById` returns header + details |
| `DeliveryNote_Update` | Updates header and re-dates/re-locates its activities. On the transition `DeliveryCompleted` 0 → 1, calls `InventoryBatch_MoveQuantity` from location 1 to the note's location for each line. |
| `DeliveryNote_Delete` | Soft-deletes header, details and activities. Does not reverse batch moves. |
| `DeliveryNoteDetail_Create` | Inserts the line and an `Action 2` activity at the note's location |
| `DeliveryNoteDetail_Update` / `_Delete` | Keep the linked activity in step |

### Stock sales

| Procedure | Behaviour |
|---|---|
| `StockSale_Create` / `_Update` / `_LoadAll` / `_LoadById` | `_LoadById` returns header + details |
| `StockSaleDetail_Create` | Inserts the line and an `Action 5` activity at the sale location |
| `StockSaleDetail_Update` / `_Delete` | Keep the linked activity in step |
| `StockSale_ConfirmSale` | Takes `finance.StockSaleConfirmTableType`. Stamps `TotalPrice`, `SaleConfirmed`; per line consumes batches FIFO at the sale location (`InventoryBatch_ReduceQuantity`), posts Dr 9 COGS / Cr 6 Inventory (type 4) dated the sale date, and stores `UnitPrice` and `TransactionDetailId` on the line. Raises if a posting fails. |
| `StockSale_ConfirmPayment` | Posts `Transaction_CreateExpenseIncome` (type 3, **account 110 Sales – Art** → Cr Sales / Dr 4 Owner's Drawings) for `TotalPrice` dated the payment date; stamps `TransactionId`, `PaymentReceived`. |
| `StockSale_CreateEventSale` | [Event Sales](../Features/EventSales.md): in one transaction creates a sale at **location 1 (Stock Room)** with its lines (each with `UnitPrice` and an `Action 5` activity), consumes batches FIFO, posts Dr 9 COGS / Cr 6 Inventory per line, then posts the income (type 3, account 110) for `TotalPrice` — all dated `@Date` — and sets `SaleConfirmed`, `PaymentReceived`, `TransactionId`. Takes `finance.StockSaleConfirmTableType` (`StockSaleDetailId` ignored). Rolls everything back on any error, e.g. not enough stock. |
| `StockSale_ResetSale` | Undoes payment (soft-deletes the income transaction) and/or confirmation (restores batch quantities, soft-deletes COGS journals and `InventoryBatchActivity` rows, zeroes prices). |
| `StockSale_Delete` | Soft-deletes header, details and activities. The UI only allows it on unconfirmed sales. |

### Reports

| Procedure | Parameters | Returns |
|---|---|---|
| `Report_Stock` | `@LocationId` (0 all, −1 totals, 1 stock room, n), `@ProductId`, `@ProductTypeId` (0 = all) | Active and pending quantity by location / type / product, from `finance.InventoryBatch.QuantityRemaining` |
| `Report_Sales` | `@SalesReportType` (1 by location, 2 by customer), `@LocationId` / `@CustomerId` (0 all, −1 totals), product filters, `@FromDate`, `@ToDate` | Quantity, sales value and FIFO cost value per product |
| `Report_SalesInsights` | Same filters, no grouping | One row per sale activity. Its `SaleLines` CTE is **deliberately identical** to `Report_Sales` so the two reconcile — change both together. |

See [StockAndSalesReports](../Features/StockAndSalesReports.md).
