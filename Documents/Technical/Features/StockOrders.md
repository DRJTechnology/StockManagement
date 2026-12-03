# Stock Orders ("New Stock In")

**Buying stock from a supplier: record what was ordered, record what was paid, then confirm it
arrived. Payment creates the cost batches and the ledger posting; receipt makes the stock
available.**

---

## 1. Lifecycle

```
 Draft ──────────────▶ Payment recorded ──────────────▶ Stock received
 (lines editable)      PaymentRecorded = 1               StockReceiptRecorded = 1
                       • journal posted                  • batches Pending → Active
                       • Pending batches created         • stock can now be moved / sold
```

| State | What the user can do | Database effect |
|---|---|---|
| **Draft** | Edit header (date, supplier), add/edit/delete lines, delete the order | Each line inserts a `StockOrderDetail` and an **action-1 activity at the stock room** dated the order date. Header edits re-date the activities. |
| **Record Payment** | Enter the total paid; the modal apportions it across lines | `dbo.StockOrder_CreateStockOrderPayments` (see §2) |
| **Receive Stock** | Confirm receipt | `dbo.StockOrder_ActivateStock`: the order's **Pending** batches become **Active**; `StockReceiptRecorded = 1` |

Once payment is recorded, the lines, *Add Product* and *Delete* are disabled. *Receive Stock* is
only enabled after payment. There is no undo for either step in the UI.

The two steps are separate because stock is often paid for before it is delivered — the
year-end checks report stock *paid for but not yet received* at the year end
([FinanceReports](FinanceReports.md#year-end-checks)).

---

## 2. Recording payment

`StockOrderRecordPaymentModal` pre-fills each line's unit price from
`ProductType.DefaultCostPrice` and a description of
`"Purchase of stock (<distinct product type names>)"`. The user enters the **total purchase
price** actually paid; `CalculatePricing` apportions it to the lines pro-rata to their default
totals and back-calculates each unit price. *Record Payment* is enabled only when the total is
non-zero and the apportioned lines sum (to 2 dp) to the total.

`POST api/StockOrder/CreateStockOrderPayments` with `StockOrderPaymentsCreateModel`
(`StockOrderId`, `ContactId`, `Cost`, `PaymentDate`, `Description`,
`StockOrderDetailPayments[]`) → `StockOrderService` → `StockOrderRepository`, which converts the
lines to a `finance.StockPaymentTableType` TVP → `dbo.StockOrder_CreateStockOrderPayments`. In
one SQL transaction it:

1. Posts the purchase with `finance.Transaction_CreateExpenseIncome` (type 2 Expense, account
   **6 Inventory**): **Dr Inventory / Cr 3 Owner's Capital**, reference `EXP-yyyymmdd-supplier`,
   dated the payment date. The owner pays suppliers personally, so a stock purchase is capital
   introduced (see [FinanceLedger](FinanceLedger.md#no-bank-account)).
2. Sets `TotalCost`, `TransactionId`, `PaymentRecorded = 1` on the order.
3. For each line: inserts a **Pending** `finance.InventoryBatch` at location 1 with
   `UnitCost` = the apportioned unit price and `PurchaseDate` = payment date; sets its
   `OriginalInventoryBatchId` to itself; links it to the line's action-1 activity through
   `finance.InventoryBatchActivity`; stores `StockOrderDetail.InitialInventoryBatchId`.

Any failure rolls the lot back and logs to `dbo.ErrorLog`.

---

## 3. Screens

| Route | Page | Notes |
|---|---|---|
| `/stock-order-list` | `StockOrderList.razor` | All orders, newest first, with payment/receipt status. Navigation label: **New Stock In**. |
| `/stock-order/{id}` | `StockOrder.razor` (+ `StockOrderDetailEditModal`, `StockOrderRecordPaymentModal`) | `id = 0` creates a new order dated today (browser clock) |

---

## 4. Code path

| Layer | Files |
|---|---|
| Client | `IStockOrderDataService` / `StockOrderDataService` (`GenericDataService` + `CreateStockOrderPayments`, `MarkStockReceived`); `IStockOrderDetailDataService` / `StockOrderDetailDataService` |
| API | `StockOrderController` — `GET`, `GET {id}`, `POST`, `PUT`, `DELETE {id}`, `POST CreateStockOrderPayments`, `POST MarkStockReceived` (body: order id); `StockOrderDetailController` — `POST`, `PUT`, `DELETE {id}` |
| Services / repositories | `StockOrderService`, `StockOrderDetailService`, `StockOrderRepository`, `StockOrderDetailRepository` |
| Procedures | `dbo.StockOrder_Create`, `_Update`, `_Delete`, `_LoadAll`, `_LoadById` (2 result sets), `_CreateStockOrderPayments`, `_ActivateStock`; `dbo.StockOrderDetail_Create`, `_Update`, `_Delete` |
| Models | `StockOrderEditModel`, `StockOrderResponseModel` (with `DetailList`), `StockOrderDetailEditModel`, `StockOrderDetailResponseModel`, `StockOrderPaymentsCreateModel`, `StockOrderDetailPaymentEditModel`, `StockOrderDetailPaymentResponseModel`, `StockOrderDto`, `StockOrderDetailDto` |

---

## 5. Things to know

- `StockOrder_Delete` soft-deletes the order, lines and activities but does **not** reverse a
  posted payment or remove batches. The UI therefore disables *Delete* once payment is recorded.
- Activities for an order exist from the moment a line is added, but no batch exists until payment
  — so an unpaid order's stock is invisible to the Stock Report (which reads batches) while its
  activity appears in the Activities log.
- The supplier list comes from `Contact_LoadByType(Supplier)`, which includes
  customer-and-supplier contacts.
