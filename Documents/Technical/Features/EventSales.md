# Event Sales

**A phone-first page for selling at an event (Christmas fair, exhibition, workshop): the user sets
the event once, then for each customer picks products, adjusts prices (including one combined
price for several items) and completes the sale in one tap. Each customer's purchase becomes an
ordinary [stock sale](StockSales.md) from the Stock Room, already confirmed and paid.**

---

## 1. Concepts

- **The event is a customer.** The event is recorded as the sale's `ContactId` — a customer
  contact such as "Christmas Fair 2026". The page can create one inline via `POST api/Contact`,
  as **Customer and supplier** (`ContactTypeId = 3`) so the event's costs (e.g. a pitch fee) can
  be entered against it on the Expenses page, which lists supplier contacts only. Events created
  earlier as plain Customers can be switched to type 3 on the Contacts page.
- **Each event should be its own customer** (e.g. include the year in the name). The report link
  covers all dates for the customer, so reusing one customer for every year's fair would merge
  them.
- **Stock always comes from the Stock Room** (`dbo.Location.Id = 1`). The stock taken to the
  event is not moved to a venue first; it is sold straight out of the Stock Room.
- **One stock sale per customer.** Completing a basket creates one `dbo.StockSale` with one
  `StockSaleDetail` per basket line, with `SaleConfirmed = 1` and `PaymentReceived = 1`. The
  payment is dated the sale date. It then behaves exactly like any other confirmed, paid sale:
  it is listed on `/stock-sale-list`, appears in the sales reports, and can be Reset and edited on
  `/stock-sale/{id}`.

## 2. The screen — `/event-sale`

[`EventSale.razor`](../../../StockManagement/StockManagement.Client/Pages/EventSale.razor) +
`EventSale.razor.cs` (`EventSaleBase`) + `EventSale.razor.css`. Navigation label: **Event Sales**.
Laid out for a phone (max width 640px, large tap targets, sticky bottom bar).

1. **Event** (collapsible card): sale date (default today; a "not today" badge warns when it is
   not) and event/customer, chosen from `Contact_LoadByType` customers or added with
   *+ New event / customer*. An existing customer with the same name (case-insensitive) is reused
   rather than duplicated.
2. **Product types**: one button per product type. Choosing a type calls
   `GET api/Report/stock?locationId=1&productTypeId={id}&productId=0` (`Report_Stock`) and lists the
   products of that type with Active stock in the Stock Room, with a search box. Each row shows
   how many are left after what is already in the basket; tapping adds 1 (or adds 1 to the
   existing line). Products are listed from stock because `dbo.Product` has no product type.
3. **Basket**: per line − / quantity / +, unit price (pre-filled with
   `ProductType.DefaultSalePrice`, editable) and remove. + is disabled when the Stock Room has no
   more.
4. **Combined price** (§3).
5. **Checkout** shows a customer-facing summary (items, combined groups and a large total — sale
   price only, never cost). *Paid £x – complete sale* saves it.
6. **Sales at this event**: count and running total of the sales for the same date and customer
   (filtered client-side from `GET api/StockSale`). Tapping one opens `/stock-sale/{id}`.
   **Sales & profit for this event** opens the
   [Sales Report](StockAndSalesReports.md#2-sales-report--sales-report) at
   `/sales-report?type=2&customerId={event}` — all dates for that customer, showing sales, stock
   cost, gross profit, the event's expenses and net profit, and the individual sales.

### Remembered on the phone

Event date, customer, basket and combined groups are saved to `localStorage`
(key `stockManagement.eventSale`) on every change and restored on load, so a reload or a later
visit the same day carries on. State saved on an earlier day is discarded.

## 3. Combined price

To sell several items for one price (e.g. 5 different cards for £10): add them individually, tap
*Combined price*, tick the lines (or *Select all*), enter the price and *Apply*.

`EventSalePricing.SplitCombinedPrice`
([`EventSalePricing.cs`](../../../StockManagement/StockManagement.Client/Services/EventSalePricing.cs))
splits the price across the ticked lines **in proportion to `DefaultSalePrice × Quantity`**
(by quantity if every default price is 0). Each share is truncated to the penny and the leftover
pennies go on the last line, so the line totals always add up exactly to the combined price and
none is negative. Each line's `UnitPrice` = its share ÷ quantity, to 4 dp (`MONEY`).

The lines are then shown as a group with a *Combined £x* badge. Changing the quantity of, or
removing, a line in a group — or *Undo combined price* — breaks up the whole group and resets
its lines to their default prices, so a combined total can never drift silently. A basket can
hold several groups; a line belongs to at most one. Only the resulting unit prices are sent to the
server.

## 4. Saving — code path

`EventSale.razor.cs CompleteSale` → `IStockSaleDataService.CreateEventSaleAsync`
(`POST api/StockSale/CreateEventSale`, body `EventSaleEditModel`, sent with `ApiJson.Options`) →
`StockSaleController.CreateEventSale` → `IStockSaleService.CreateEventSaleAsync` →
`StockSaleRepository.CreateEventSaleAsync` (lines as a `finance.StockSaleConfirmTableType` TVP,
`StockSaleDetailId` = 0) → **`dbo.StockSale_CreateEventSale`**, which in one transaction:

1. Inserts the `StockSale` at location 1 with `TotalPrice` and `SaleConfirmed = 1`.
2. Per line: inserts the `StockSaleDetail` with its `UnitPrice`, the action-5 ("Sale from")
   `Activity`, consumes batches FIFO with `finance.InventoryBatch_ReduceQuantity` at location 1,
   posts **Dr 9 COGS / Cr 6 Inventory** (type 4) for the cost removed, and stores the
   `TransactionDetailId`.
3. Posts the income with `finance.Transaction_CreateExpenseIncome` (type 3, **Cr 110 Sales – Art /
   Dr 4 Owner's Drawings**) for `TotalPrice`, dated the sale date, and stores `TransactionId` and
   `PaymentReceived = 1`.
4. On any error (e.g. not enough stock) rolls the whole sale back, logs to `dbo.ErrorLog` and
   returns `@Success = 0`; the controller replies with an error message and the page keeps the
   basket so it can be corrected and retried.

The description on the income transaction uses the same wording as *Record Payment*:
`"Sale to <event> of 3 x Card, 1 x Print"`.

| Layer | Files |
|---|---|
| Page | `Pages/EventSale.razor`, `.razor.cs`, `.razor.css`; `Shared/NavMenu.razor` |
| Client | `IStockSaleDataService.CreateEventSaleAsync` / `StockSaleDataService`; `EventSalePricing` (basket line, group, price split); `LocationIds.StockRoom`; `ClientStockSaleDataService` stub on the server |
| API | `StockSaleController` — `POST CreateEventSale` |
| Services / repositories | `StockSaleService.CreateEventSaleAsync`, `StockSaleRepository.CreateEventSaleAsync` |
| Procedures | `dbo.StockSale_CreateEventSale`; also `dbo.Report_Stock`, `dbo.StockSale_LoadAll`, `dbo.Contact_LoadByType`, `dbo.Contact_Create` |
| Models | `EventSaleEditModel`, `EventSaleLineModel` |

## 5. Things to know

- **Stock Room only.** The location is hard-coded in the procedure (`@LocationId = 1`) and in
  `LocationIds.StockRoom` on the client.
- **Revenue is always account 110**, as for every stock sale.
- **Fixing a mistake**: open the sale from *Sales at this event* (or the Sales list) and *Reset*
  it — `StockSale_ResetSale` reverses everything `StockSale_CreateEventSale` posted — then edit or
  delete it on the normal sale page.
- The stock shown on the page is a snapshot taken when a product type is first opened; it is
  refreshed after each completed sale. The procedure re-checks stock, so selling the last item on
  two phones at once fails safely on the second.
- The page is WebAssembly-only: on prerender it does nothing, and the server's
  `ClientStockSaleDataService.CreateEventSaleAsync` throws `NotImplementedException`.
