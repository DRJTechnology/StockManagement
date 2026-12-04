# Inventory Batches (FIFO Costing)

**How each unit of stock carries the price it was bought at, so that sales and write-offs are
costed first-in, first-out and the Inventory account can be valued.**

Tables, view and procedure reference: [FinanceSchema](../Database/FinanceSchema.md#2-inventory-tables).
Historic valuation built on top of this: [StockValuation](StockValuation.md).

---

## 1. The model

`finance.InventoryBatch` — one row per parcel of identical stock **at one location at one unit
cost**:

```
ProductId, ProductTypeId, LocationId, UnitCost, PurchaseDate,
InitialQuantity, QuantityRemaining, InventoryBatchStatusId, OriginalInventoryBatchId
```

`finance.InventoryBatchActivity` links each batch to every `dbo.Activity` that changed it, with
the quantity. One activity can touch several batches.

### Lifecycle

```
           record payment                 mark received
(order) ──────────────────▶  Pending  ──────────────────▶  Active  ──── consumed ───▶  Depleted
          one batch per line   (1)        StockOrder_       (2)       to zero          (3)
          at the stock room               ActivateStock
```

- **Pending** — paid for, not yet in hand. Counted as *pending* on the Stock Report and in the
  active + pending inventory total, but **cannot be moved or sold**.
- **Active** — available. Only active batches are picked by FIFO.
- **Depleted** — `QuantityRemaining = 0`.

### FIFO

`InventoryBatch_ReduceQuantity` and `InventoryBatch_MoveQuantity` walk the Active batches for the
product/type at the source location ordered by `PurchaseDate`, then `Id`, consuming each in turn
until the requested quantity is met. If there is not enough, they raise and the caller's
transaction rolls back.

- **Reduce** (sale, delete, damaged, promotional, personal use) decrements batches and returns
  `@CostRemoved = Σ quantity × UnitCost` — the amount the caller posts to the ledger.
- **Move** (delivery, action 2/3) decrements each source batch and creates a **new Active batch
  at the destination** with the same `UnitCost`, `PurchaseDate` and `OriginalInventoryBatchId`.
  Both sides get an `InventoryBatchActivity` row. Total stock and total cost are unchanged; stock
  *by location* moves. Because `PurchaseDate` is carried, FIFO order is preserved across moves.

`OriginalInventoryBatchId` traces a moved batch back to the purchase it came from (it equals `Id`
on the purchased batch).

### `QuantityRemaining` is current only

`QuantityRemaining` is a running total. It answers "what is on hand now" — used by the Stock
Report and `Report_InventoryValue` — but not "what was on hand on 5 April". Historic positions are
rebuilt from the movement history; see [StockValuation](StockValuation.md).

---

## 2. Where batches are created and changed

| Event | Procedure | Batch effect |
|---|---|---|
| Stock order payment recorded | `dbo.StockOrder_CreateStockOrderPayments` | New **Pending** batch per line at location 1, `UnitCost` = line unit price, `PurchaseDate` = payment date; linked to the line's action-1 activity |
| Stock order received | `dbo.StockOrder_ActivateStock` | That order's Pending batches → **Active** |
| Self-produced stock added | `dbo.StockOrder_AddSelfProducedStock` | New **Active** batch per line at location 1, `UnitCost = 0`, `PurchaseDate` = order date; linked to the line's action-1 activity. No journal. |
| Delivery note completed | `dbo.DeliveryNote_Update` | Move per line, stock room → venue |
| Manual move / return | `dbo.Activity_Create` (2, 3) | Move |
| Manual write-off / promo / personal use | `dbo.Activity_Create` (4, 6, 7, 8) | Reduce + journal |
| Sale confirmed | `dbo.StockSale_ConfirmSale` | Reduce at the sale location + COGS journal |
| Sale reset | `dbo.StockSale_ResetSale` | Adds the quantities back to the batches, sets them Active, soft-deletes the batch activity rows and journals |
| Migration | `finance.InventoryBatch_Create` | Used by `Scripts/V2.0.0/2. Populate InventoryBatch Data.sql` to rebuild batches from history |

Soft-deleting an activity, delivery note or stock order does **not** reverse batch effects. Only
`StockSale_ResetSale` reverses anything.

---

## 3. The Inventory page — `/inventory`

`Pages/Finance/InventoryBatchList.razor` (under **Finance Options**).

- Paged, filterable list of batches: status (All / Pending / Active / Depleted — 
  `InventoryBatchStatusEnum`, where 0 = All), product, type, location, purchase date.
  `GET api/InventoryBatch/GetFiltered` → `finance.InventoryBatch_LoadFiltered`.
- **History** for a batch: `GET api/InventoryBatch/GetActivity/{id}` →
  `finance.InventoryBatchActivity_LoadByInventoryBatchId` — each activity with date, action,
  location, notes, and links to the originating stock order or sale.
- The `InventoryValue` component (`Components/Finance/InventoryValue.razor`) shows the current
  active and active + pending value: `GET api/Report/inventoryvalue` →
  `finance.Report_InventoryValue`.

| Layer | Files |
|---|---|
| Client | `IInventoryBatchDataService` / `InventoryBatchDataService` — `GetFilteredAsync`, `GetActivityAsync`, `GetSaleCostAsync` |
| API | `InventoryBatchController` — `GetFiltered`, `GetActivity/{inventoryBatchId}`, `GetSaleCost/{stockSaleId}` |
| Service / repository | `InventoryBatchService`, `InventoryBatchRepository` |
| Models | `InventoryBatchFilterModel`, `InventoryBatchFilteredResponseModel`, `Finance/InventoryBatchResponseModel`, `InventoryBatchDto`, `InventoryBatchActivityDto`, `InventoryValueDto` |

`GetSaleCost` (`finance.InventoryBatch_SaleCost`) is used by the Stock Sale page to show the FIFO
cost of a confirmed sale alongside its price.

---

## 4. Self-produced stock

Stock made by the business from consumables it has already bought — originals, and prints made
with the printer, ink and paper — is added through a **self-produced stock order**
([StockOrders §3](StockOrders.md#3-self-produced-nil-cost-stock)). Its batches are created
**Active** straight away with a `UnitCost` of zero and no journal (the materials were expensed as
they were bought), skipping the Pending state. They therefore contribute nothing to cost of sales
or to stock at cost — FIFO consumes them at £0, so the sale / write-off journal for them is £0 —
but they do have a *market value* in the stock valuation, which surfaces them separately as
nil-cost stock.

Zero-cost batches also exist from the V2.0.0 migration, and from the £0.01 orders converted by the
V2.4.0 release script (which zeroed those batches and every batch moved from them, identified by
`OriginalInventoryBatchId`).
