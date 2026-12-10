# Stock Sales

**Recording what a venue (or the owner directly) has sold: the sale lines, confirming the sale —
which consumes stock and posts cost of sales — and recording payment, which posts the income.
Either step can be reset.**

---

## 1. Lifecycle

```
 Draft ─────────▶ Sale confirmed ─────────────────▶ Payment received
 (lines editable) SaleConfirmed = 1                  PaymentReceived = 1
                  • batches consumed FIFO at venue   • income posted
                  • COGS posted per line
                  • unit prices + TotalPrice stored
        ◀──────────────────── Reset ────────────────────────┘
```

| Step | Trigger | Database effect |
|---|---|---|
| **Draft** | Create header (date, location, customer); add lines | Each line inserts a `StockSaleDetail` and an **action-5 activity** ("Sale from") at the sale location dated the sale date. No stock moves. |
| **Confirm Sale** | `StockSaleConfirmSaleModal` | `dbo.StockSale_ConfirmSale` (§2) |
| **Record Payment** | `StockSaleRecordPaymentModal` | `dbo.StockSale_ConfirmPayment` (§3) |
| **Reset** | Confirm dialog | `dbo.StockSale_ResetSale` (§4) |

Sales made on the [Event Sales](EventSales.md) page skip Draft: `dbo.StockSale_CreateEventSale`
creates the sale from the Stock Room already confirmed and paid (payment dated the sale date).
They are otherwise ordinary sales and can be Reset here.

UI rules: lines and *Add Product* are locked once confirmed; *Delete* is only enabled while
unconfirmed; *Record Payment* needs a confirmed, unpaid sale; *Reset* appears when the sale is
confirmed or paid. Changing the location defaults the customer to that location's `ContactId`.

---

## 2. Confirming a sale

`ConfirmSale` builds a `StockSaleConfirmationModel` with each line's unit price pre-filled from
`ProductType.DefaultSalePrice`; the user adjusts prices in the modal, which recalculates the
total. `POST api/StockSale/ConfirmStockSale` → `StockSaleRepository` (lines as a
`finance.StockSaleConfirmTableType` TVP) → `dbo.StockSale_ConfirmSale`, which in one transaction:

1. Stores `TotalPrice` and `SaleConfirmed = 1`.
2. For each line: finds the line's action-5 activity; calls
   `finance.InventoryBatch_ReduceQuantity` at the **sale location** (FIFO over Active batches),
   which returns the cost removed; posts **Dr 9 Cost of Goods Sold / Cr 6 Inventory** with
   `finance.Transaction_Create` (type 4 Sale, reference `SAL-…`) **dated the sale date**; stores
   the line's `UnitPrice` and the posting's `TransactionDetailId` on the line.
3. Raises and rolls back if any posting fails or any line lacks stock at that location.

The stock must already be at the venue (via a completed delivery note or an action-2 move); a
sale cannot draw from the stock room unless the sale's location *is* the stock room.

After confirmation the page shows **Stock Cost** (`GET api/InventoryBatch/GetSaleCost/{id}` →
`finance.InventoryBatch_SaleCost`) beside **Sale Price**.

## 3. Recording payment

`RecordPayment` pre-fills today's date and a description such as
`"Sale to <customer> of 3 x Card, 1 x Print"`. `POST api/StockSale/ConfirmStockSalePayment` with
`StockSaleConfirmPaymentModel` → `dbo.StockSale_ConfirmPayment`, which posts
`finance.Transaction_CreateExpenseIncome` (type 3 Income) for `TotalPrice`, **dated the payment
date**: **Cr 110 Sales – Art / Dr 4 Owner's Drawings** (proceeds are banked personally, see
[FinanceLedger](FinanceLedger.md#no-bank-account)). It stores `TransactionId` and
`PaymentReceived = 1`.

The revenue account is **hard-coded to 110**. Every stock sale is booked as art sales regardless
of product type; skincare (account 111) is only ever recorded through the Income page.

### Cost and revenue are dated differently

Cost of sales is posted at the **sale date**, revenue at the **payment date**. A sale near the year
end can therefore have its cost in one year and its income in the next. `Report_YearEndChecks`
lists those so the accountant can adjust ([FinanceReports](FinanceReports.md#year-end-checks)).

## 4. Resetting a sale

`POST api/StockSale/ResetStockSale` (body: sale id) → `dbo.StockSale_ResetSale`, in one
transaction:

- **If paid**: soft-deletes the income transaction and its lines; clears `TransactionId` and
  `PaymentReceived`.
- **If confirmed**: adds each consumed quantity back to the batches it came from (setting them
  Active), soft-deletes the COGS transactions and their lines, soft-deletes the sale's
  `InventoryBatchActivity` rows, zeroes line `UnitPrice` and `TransactionDetailId`, and clears
  `TotalPrice` and `SaleConfirmed`.

The sale returns to Draft and can be edited and confirmed again. This is the **only** flow in the
system that reverses stock and ledger effects.

---

## 5. The invoice PDF

*Print Invoice* opens `GET api/Pdf/invoice/{id}`.
[`InvoiceDocument`](../../../StockManagement/StockManagement/PdfDocuments/InvoiceDocument.cs)
renders the business header and logo, the customer, the lines with unit prices and totals, and
payment details (bank account name, number and sort code from `dbo.Setting`). It is built from
`dbo.StockSale`; the `finance.Invoice` table is not used.

---

## 6. Screens and code path

| Route | Page |
|---|---|
| `/stock-sale-list` | `StockSaleList.razor` — all sales, newest first, with confirmed/paid status. Navigation label: **Sales**. |
| `/stock-sale/{id}` | `StockSale.razor` + `StockSaleDetailEditModal`, `StockSaleConfirmSaleModal`, `StockSaleRecordPaymentModal` |
| `/event-sale` | `EventSale.razor` — quick, phone-first selling at an event; see [EventSales](EventSales.md) |

| Layer | Files |
|---|---|
| Client | `IStockSaleDataService` / `StockSaleDataService` (`GenericDataService` + `ConfirmStockSale`, `ConfirmStockSalePayment`, `ResetStockSale`, `CreateEventSaleAsync`); `IStockSaleDetailDataService` / `StockSaleDetailDataService` |
| API | `StockSaleController` — `GET`, `GET {id}`, `POST`, `PUT`, `DELETE {id}`, `POST ConfirmStockSale`, `POST ConfirmStockSalePayment`, `POST ResetStockSale`, `POST CreateEventSale`; `StockSaleDetailController`; `PdfController.GetStockSalePdf` |
| Services / repositories | `StockSaleService`, `StockSaleDetailService`, `StockSaleRepository`, `StockSaleDetailRepository` |
| Procedures | `dbo.StockSale_Create`, `_Update`, `_Delete`, `_LoadAll`, `_LoadById`, `_ConfirmSale`, `_ConfirmPayment`, `_ResetSale`, `_CreateEventSale`; `dbo.StockSaleDetail_Create`, `_Update`, `_Delete`; `finance.InventoryBatch_ReduceQuantity`, `_SaleCost`; `finance.Transaction_Create`, `_CreateExpenseIncome` |
| Models | `StockSaleEditModel`, `StockSaleResponseModel`, `StockSaleDetailEditModel`, `StockSaleDetailResponseModel`, `StockSaleConfirmationModel`, `StockSaleConfirmPaymentModel` (in `StockSaleConfirmPayment.cs`), `StockSaleDto`, `StockSaleDetailDto` |

---

## 7. Things to know

- `StockSaleDetail.TransactionDetailId` links each sale line to its COGS posting, and
  `StockSale.TransactionId` links the sale to its income transaction — source document and ledger
  are linked both ways.
- The sales reports find a sale's **customer through that ledger link**
  (`StockSaleDetail → TransactionDetail.ContactId`), not `StockSale.ContactId`. Sales recorded
  before the finance module went live have no link, so they report as "No Customer" with no
  value.
- The delete confirmation text on this page says "this entire Delivery Note" — copied from the
  delivery note page.
