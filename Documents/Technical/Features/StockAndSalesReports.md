# Stock Report, Sales Report and Sales Insights

**The three operational reports: what stock is where now, what has sold over a period, and an
interactive dashboard over the same sales.** The year-end finance reports are in
[FinanceReports](FinanceReports.md).

All three are served by `ReportController` → `IReportService` / `ReportService` →
`IReportRepository` / `ReportRepository`, and called from the client through
`IReportDataService` / `ReportDataService`. Filters share the `ReportFilter` component
(`Pages/ReportFilter.razor`), configured per page with `ShowReportTypeSelector`,
`ShowCustomerFilter`, `ShowTotalsOption` and `ShowDateRange`.

---

## 1. Stock Report — `/` and `/stock-report`

The home page. Current stock by location → product type → product.

- **Source**: `GET api/Report/stock?locationId&productTypeId&productId` →
  `dbo.Report_Stock` → `List<StockReportItemDto>`.
- **Figures come from `finance.InventoryBatch.QuantityRemaining`**, split into
  **ActiveQuantity** (status 2) and **PendingQuantity** (status 1, paid for but not received —
  shown in brackets). It is a *current* position; it has no date filter.
- **Location filter**: `0` all locations (grouped by location), `-1` **Totals** (all locations
  combined, one group), `1` stock room, or a specific venue. Rows with zero stock are hidden,
  except cards (`ProductTypeId = 2`) in the stock room, which always show.
- Per location group: a **notes** button (shows `Location.Notes`) and a **print** link.
- Clicking a stock line opens `ActivityEditModal` pre-filled with that product/type/location, to
  record a move, return or write-off on the spot ([Activities](Activities.md)); the report
  refreshes afterwards.

### Stock sheet PDF

`GET api/Pdf/stock-report?locationId=n` →
[`StockReportDocument`](../../../StockManagement/StockManagement/PdfDocuments/StockReportDocument.cs):
a tally sheet titled "Stock at <location>" listing every product with a tick box per item (or a
blank line when there are too many), so sales at a fair can be marked on paper and entered later.
It always prints the **whole location**, ignoring the page's product filters, and returns 404 for
the pseudo-locations 0 and −1. It derives from `FinanceReportDocument` for the shared header and
footer.

---

## 2. Sales Report — `/sales-report`

Sales and profit for a period, grouped by location or by customer: quantity, sales value, stock
cost, profit and margin per product, with totals; the individual sales; and, for one customer
(e.g. an event), the expenses recorded against it and the net profit.

- **Sources** — `SalesReport.razor.cs PopulateReport` makes up to three calls in parallel:
  - `GET api/Report/sales?salesReportType&locationId&customerId&productTypeId&productId&fromDate&toDate`
    → `dbo.Report_Sales` → `List<SalesReportItemDto>` — the per-product tables and the summary
    totals.
  - `GET api/Report/salesinsights?…` → `dbo.Report_SalesInsights` — sale lines grouped by
    `StockSaleId` in the browser for **Individual sales** (lines with no sale, i.e. pre-module
    sales, are left out). Sales Insights has no Totals mode, so `-1` is sent as `0`.
  - Only when grouped by customer with **one customer** selected:
    `GET api/Report/contactexpenses?contactId&fromDate&toDate` →
    `finance.Report_ContactExpenses` → `List<ContactExpenseDto>`.
  Each filter change starts a load; a version counter discards results from all but the latest.
- `SalesReportType` 1 = **by location**, 2 = **by customer**. In either mode the location /
  customer filter accepts `0` (all, grouped) or `-1` (**Totals** — one group).
- Dates default to the full range (2000-01-01 to 2099-12-31); set them to run the report for a
  financial year.
- **Filters from the link**: `type`, `locationId`, `customerId`, `from`, `to` (`yyyy-MM-dd`), read
  with `[SupplyParameterFromQuery]` and applied to the backing fields before the first load (so
  the report loads once). `customerId` without `type` implies type 2. The Event Sales page links
  to `/sales-report?type=2&customerId={event}`.

### Profit

- **Gross profit** = sales value − stock cost (FIFO), per row and in total; **margin** = gross
  profit ÷ sales value ("–" when there are no sales).
- **Net profit** (one customer only) = gross profit − expenses posted against that contact in the
  period (`Report_ContactExpenses`: expense-account lines, excluding stock-consuming postings so
  stock cost is not counted twice). With several customers, expenses are not shown, so unrelated
  supplier costs do not muddle the figures.
- To record an event's costs, enter them on the Expenses page with the event as the contact. The
  event must be a **Customer and supplier** (type 3) to appear there; Event Sales creates events
  with that type.

### How the figures are derived — the `SaleLines` CTE

Every row is an **action-5 activity** (`dbo.Activity`, not deleted) whose `ActivityDate` falls in
the range:

| Field | Source |
|---|---|
| Quantity | `Activity.Quantity` |
| SalesValue | `StockSaleDetail.UnitPrice × Activity.Quantity` (0 if no linked sale line) |
| CostValue | `Σ InventoryBatchActivity.Quantity × InventoryBatch.UnitCost` for the activity (FIFO cost actually consumed) |
| Customer | `TransactionDetail.ContactId` via `StockSaleDetail.TransactionDetailId` |

Consequences:

- Sales recorded **before the stock/finance module went live** are activities with no sale line:
  they count as quantity but carry **no value and no customer** ("No Customer").
- An **unconfirmed** sale already has its action-5 activity, so its quantity appears, but with no
  unit price and no cost until it is confirmed.
- The customer comes from the COGS ledger line, so it reflects the customer at confirmation time.
- Sales value is **unit price × quantity per line**, not `StockSale.TotalPrice`. If a sale's total
  was overridden by hand when confirming, the line prices were not rescaled, so the report will not
  match that sale's total. Event sales with a combined price store unit prices to 4 dp, so their
  value can differ from the total by a fraction of a penny.

---

## 3. Sales Insights — `/sales-insights`

An interactive dashboard over the same sale lines.

- **Source**: `GET api/Report/salesinsights?locationId&customerId&productTypeId&productId&fromDate&toDate`
  → `dbo.Report_SalesInsights` → `List<SalesInsightItemDto>`, one row per sale activity with
  date, sale id, location, customer, product type, product, quantity, sales value and cost value.
- **The `SaleLines` CTE is deliberately identical to `Report_Sales`** so the two reports
  reconcile. If one changes, change both.
- The page fetches the whole period **once** at sale-line grain. Every KPI, chart and ranking is a
  LINQ pass over that list in `SalesInsights.razor.cs`, so switching a chart's dimension or
  measure never calls the server; only changing a filter refetches. It opens on a **rolling
  twelve months**.

### What it shows

- **KPIs**: revenue, cost of sales, gross profit, margin %, units sold, number of sales (distinct
  `StockSaleId`), average sale value, average unit price — plus the share of **unvalued units**
  (lines with no price, i.e. pre-finance-module sales), called out so they do not silently drag
  averages and margin down.
- **Trend** over time, granularity chosen from the span (day / week / month / year), for a
  selectable measure.
- **Breakdown** by a selectable dimension.
- **Ranking** (best or worst) by a selectable dimension and measure.

Measures (`InsightMeasure`): Revenue, Units, Gross profit. Dimensions (`InsightDimension`):
Location, Customer, Product type, Product.

### Charts

[`InsightsChart`](../../../StockManagement/StockManagement.Client/Components/InsightsChart.razor)
wraps a `<canvas>` and redraws whenever its `Config` changes, via
`IJavascriptMethodsService.RenderChartAsync` / `DestroyChartAsync` → `window.insightsCharts`
(`wwwroot/js/insights-charts.js`) → Chart.js (`wwwroot/lib/chartjs/chart.umd.js`, loaded in
`App.razor`). Colours are Bootstrap theme colours so the charts match the UI.

---

## 4. Code path summary

| Report | Page | Endpoint | Procedure | DTO |
|---|---|---|---|---|
| Stock | `StockReport.razor` | `api/Report/stock` | `dbo.Report_Stock` | `Dto/Reports/StockReportItemDto` |
| Stock sheet PDF | (link) | `api/Pdf/stock-report` | `dbo.Report_Stock` | `StockReportItemDto` |
| Sales | `SalesReport.razor` | `api/Report/sales`, `api/Report/salesinsights`, `api/Report/contactexpenses` | `dbo.Report_Sales`, `dbo.Report_SalesInsights`, `finance.Report_ContactExpenses` | `Dto/Reports/SalesReportItemDto`, `SalesInsightItemDto`, `ContactExpenseDto` |
| Sales insights | `SalesInsights.razor` | `api/Report/salesinsights` | `dbo.Report_SalesInsights` | `Dto/Reports/SalesInsightItemDto` |

Report dates are passed to SQL as `DbType.Date` (`ReportRepository.AddDate`) and in query strings
as `yyyy-MM-dd`.
