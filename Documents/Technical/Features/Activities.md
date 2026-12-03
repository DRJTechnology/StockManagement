# Activities (Stock Movements)

**Every change to stock — arriving, moving, selling, being written off — is an activity. This is
the log, and the screen for recording movements that are not part of a document.**

---

## 1. Concepts

`dbo.Activity` holds one row per movement: date, **action**, product, product type, location,
quantity (always positive), notes, and at most one link to the document line that created it.

| Id | Action | Effect | Created by |
|---|---|---|---|
| 1 | Add new stock to | + | Stock order line (`StockOrderDetail_Create`) |
| 2 | Move from stock room to | stock room → location | Delivery note line, or manually |
| 3 | Return to stock room from | location → stock room | Manually |
| 4 | Delete stock | − (written off) | Manually |
| 5 | Sale from | − | Stock sale line (`StockSaleDetail_Create`) |
| 6 | Promotional use | − | Manually |
| 7 | Damaged stock | − | Manually |
| 8 | Personal use | − (owner takes stock) | Manually |

`ActionEnum` in C# covers 1–7; **8 (`PersonalUse`) is missing from the enum** although the
database, `Activity_Create` and the reports all handle it. Add it if C# ever needs to refer to it.

### Document activities vs manual activities

- **Document activities** (actions 1, 2 from a delivery note, 5) are inserted by the document's
  `*Detail_Create` proc with a link back to the line. Editing the document header re-dates and
  re-locates them; editing or deleting a line updates or soft-deletes its activity. They **do not
  move stock by themselves** — batches move only when the document is confirmed (order paid and
  received, delivery completed, sale confirmed).
- **Manual activities** are created through `Activity_Create`, which moves the batches and posts
  any ledger journal **immediately**, in the same SQL transaction:

| Action | Batches | Journal (amount = FIFO cost removed) |
|---|---|---|
| 2 Move to location | `InventoryBatch_MoveQuantity` stock room → location | — |
| 3 Return to stock room | `InventoryBatch_MoveQuantity` location → stock room | — |
| 4 Delete stock | `InventoryBatch_ReduceQuantity` | Dr 10 Inventory Shrinkage / Cr 6 Inventory, type Journal, "Deleted stock" |
| 6 Promotional use | `InventoryBatch_ReduceQuantity` | Dr 8 Advertising & Promotion / Cr 6 Inventory, **type Income (3)**, "Stock for promotional use" |
| 7 Damaged stock | `InventoryBatch_ReduceQuantity` | Dr 10 Inventory Shrinkage / Cr 6 Inventory, type Journal, "Damaged stock" |
| 8 Personal use | `InventoryBatch_ReduceQuantity` | Dr 4 Owner's Drawings / Cr 6 Inventory, type Journal |

If there is not enough **Active** stock at the source location the batch proc raises, the whole
activity rolls back, and the error is logged and returned to the page.

Two quirks in `Activity_Create` worth knowing before changing it: promotional use posts with
`TransactionTypeId = 3` (Income) rather than 1 (Journal), so its reference is `INC-…`; and actions
6, 7 and 8 pass `@CurrentUserId = 1` to `InventoryBatch_ReduceQuantity`, so the batch audit
columns show user 1 rather than the actual user.

---

## 2. Screens

### Activities — `/activities`

`Pages/Activities.razor` + `ActivityEditModal`.

- Filterable, paged list (date, action, product, type, location, quantity) via
  `GET api/Activity/GetFiltered` → `dbo.Activity_LoadFiltered`. Uses the shared `Pagination`
  component.
- Rows created by a document show a link icon to the stock sale, stock order or delivery note
  (`OpenStockSale` / `OpenStockOrder` / `OpenDeliveryNote`).
- **Add only.** The modal offers every action except 1 and 5 (those only come from documents).
  The Edit and Delete buttons are commented out in the markup, deliberately: `Activity_Update` and
  `Activity_Delete` change the activity row but **not** the batches or the ledger, so editing a
  manual activity after the fact would leave stock and accounts inconsistent. The API endpoints
  (`PUT`, `DELETE api/Activity`) still exist.

### Stock Report quick action

The Stock Report (`/stock-report`) lets the user click a stock line and record an activity for that
product/type/location directly (`ShowActivityForm`), using the same `ActivityEditModal` and
`IActivityDataService.CreateAsync`. See [StockAndSalesReports](StockAndSalesReports.md).

---

## 3. Code path

| Layer | Files |
|---|---|
| Client | `IActivityDataService` / `ActivityDataService` (`GenericDataService` + `GetFilteredAsync`) |
| API | `ActivityController` — `GET`, `GET GetFiltered`, `POST`, `PUT`, `DELETE {id}` |
| Service / repository | `ActivityService`, `ActivityRepository` |
| Procedures | `dbo.Activity_Create`, `_Update`, `_Delete`, `_LoadAll`, `_LoadFiltered`; `finance.InventoryBatch_MoveQuantity`, `_ReduceQuantity`; `finance.Transaction_Create` |
| Models | `ActivityEditModel`, `ActivityResponseModel`, `ActivityFilterModel`, `ActivityFilteredResponseModel`, `ActivityDto`, `ActionDto` |

---

## 4. Why `ActivityDate` matters

`Activity.ActivityDate` (a `DATE`) is the date stock is deemed to have moved. Point-in-time stock
valuation is rebuilt entirely from it ([StockValuation](StockValuation.md)), and sales reports
filter on it. Back-dating an activity changes historic stock positions, including ones already
reported to the accountant.
