using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Components;
using Microsoft.JSInterop;
using StockManagement.Client.Interfaces;
using StockManagement.Models;
using StockManagement.Models.Dto.Reports;
using System.Globalization;

[Authorize]
public partial class SalesReportBase : ComponentBase
{
    [Inject]
    protected IReportDataService ReportDataService { get; set; } = default!;

    [Inject]
    protected ILookupsDataService LookupsService { get; set; } = default!;

    [Inject]
    protected NavigationManager Navigation { get; set; } = default!;

    [Inject]
    public IJSRuntime JSRuntime { get; set; } = default!;

    // Filters that can be set from a link, e.g. from the Event Sales page:
    // /sales-report?type=2&customerId=12&from=2026-12-01&to=2026-12-31
    [SupplyParameterFromQuery(Name = "type")] public int? QueryReportType { get; set; }
    [SupplyParameterFromQuery(Name = "locationId")] public int? QueryLocationId { get; set; }
    [SupplyParameterFromQuery(Name = "customerId")] public int? QueryCustomerId { get; set; }
    [SupplyParameterFromQuery(Name = "from")] public string? QueryFrom { get; set; }
    [SupplyParameterFromQuery(Name = "to")] public string? QueryTo { get; set; }

    public LookupsModel Lookups { get; private set; } = new LookupsModel();

    protected bool IsLoading = true;
    private int _salesReportType = 1;
    private int _locationId;
    private int _customerId;
    private int _productTypeId;
    private int _productId;
    private int _loadVersion;
    protected bool ShowNotesPanel { get; set; } = false;
    protected string SelectedLocationNotes { get; set; } = string.Empty;
    protected string SelectedLocationTitle { get; set; } = string.Empty;
    protected bool ShowSales { get; set; } = false;

    protected int SalesReportType
    {
        get => _salesReportType;
        set
        {
            if (_salesReportType != value)
            {
                _salesReportType = value;
                _ = PopulateReport();
            }
        }
    }

    protected int LocationId
    {
        get => _locationId;
        set
        {
            if (_locationId != value)
            {
                _locationId = value;
                _ = PopulateReport();
            }
        }
    }

    protected int CustomerId
    {
        get => _customerId;
        set
        {
            if (_customerId != value)
            {
                _customerId = value;
                _ = PopulateReport();
            }
        }
    }

    protected int ProductTypeId
    {
        get => _productTypeId;
        set
        {
            if (_productTypeId != value)
            {
                _productTypeId = value;
                _ = PopulateReport();
            }
        }
    }

    protected int ProductId
    {
        get => _productId;
        set
        {
            if (_productId != value)
            {
                _productId = value;
                _ = PopulateReport();
            }
        }
    }

    private DateTime _fromDate = new DateTime(2000, 1, 1);
    private DateTime _toDate = new DateTime(2099, 12, 31);

    /// <summary>
    /// Defaults to all dates so the report behaves as it always has. Narrow it
    /// to a financial year when preparing accounts.
    /// </summary>
    protected DateTime FromDate
    {
        get => _fromDate;
        set
        {
            if (_fromDate != value)
            {
                _fromDate = value;
                _ = PopulateReport();
            }
        }
    }

    protected DateTime ToDate
    {
        get => _toDate;
        set
        {
            if (_toDate != value)
            {
                _toDate = value;
                _ = PopulateReport();
            }
        }
    }

    protected List<SalesReportItemDto> SalesReportItems = new();
    protected Dictionary<string, Dictionary<string, List<SalesReportItemDto>>> GroupedSalesReport = new();

    /// <summary>One row per stock sale in the period, from the Sales Insights data (same sale lines).</summary>
    protected List<SaleSummary> Sales = new();

    /// <summary>Expenses posted against the customer; only loaded when one customer is selected.</summary>
    protected List<ContactExpenseDto> Expenses = new();

    /// <summary>Expenses and net profit only make sense for a single customer (e.g. one event).</summary>
    protected bool SingleCustomer => SalesReportType == 2 && CustomerId > 0;

    protected string SingleCustomerName =>
        Lookups.CustomerList?.FirstOrDefault(c => c.Id == CustomerId)?.Name ?? string.Empty;

    protected int TotalQuantity => SalesReportItems.Sum(i => i.TotalSales);
    protected decimal TotalSalesValue => SalesReportItems.Sum(i => i.SalesValue);
    protected decimal TotalCostValue => SalesReportItems.Sum(i => i.CostValue);
    protected decimal GrossProfit => TotalSalesValue - TotalCostValue;
    protected decimal TotalExpenses => Expenses.Sum(e => e.Amount);
    protected decimal NetProfit => GrossProfit - TotalExpenses;

    protected static string Margin(decimal sales, decimal cost) =>
        sales == 0 ? "–" : ((sales - cost) / sales).ToString("P0");

    protected override async Task OnInitializedAsync()
    {
        if (JSRuntime is IJSInProcessRuntime)
        {
            ApplyQueryFilters();
            await LoadLookups();
            await PopulateReport();
        }
    }

    /// <summary>Sets the backing fields directly so the report loads once, with the linked filters.</summary>
    private void ApplyQueryFilters()
    {
        if (QueryReportType is 1 or 2)
        {
            _salesReportType = QueryReportType.Value;
        }
        if (QueryLocationId.HasValue)
        {
            _locationId = QueryLocationId.Value;
        }
        if (QueryCustomerId.HasValue)
        {
            _customerId = QueryCustomerId.Value;
            if (QueryReportType is null)
            {
                _salesReportType = 2;
            }
        }
        if (TryParseIsoDate(QueryFrom, out var from))
        {
            _fromDate = from;
        }
        if (TryParseIsoDate(QueryTo, out var to))
        {
            _toDate = to;
        }
    }

    private static bool TryParseIsoDate(string? value, out DateTime date) =>
        DateTime.TryParseExact(value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out date);

    protected async Task PopulateReport()
    {
        // Each filter change starts a load; only the latest one may update the page.
        var version = ++_loadVersion;
        IsLoading = true;

        var reportTask = ReportDataService.GetSalesReportAsync(SalesReportType, LocationId, CustomerId, ProductTypeId, ProductId, FromDate, ToDate);

        // Sales Insights has no Totals (-1) mode: Totals means "all" for the sale list.
        var insightLocationId = SalesReportType == 1 && LocationId > 0 ? LocationId : 0;
        var insightCustomerId = SalesReportType == 2 && CustomerId > 0 ? CustomerId : 0;
        var linesTask = ReportDataService.GetSalesInsightsAsync(insightLocationId, insightCustomerId, ProductTypeId, ProductId, FromDate, ToDate);

        var expensesTask = SingleCustomer
            ? ReportDataService.GetContactExpensesAsync(CustomerId, FromDate, ToDate)
            : Task.FromResult(new List<ContactExpenseDto>());

        var reportItems = await reportTask;
        var lines = await linesTask;
        var expenses = await expensesTask;

        if (version != _loadVersion)
        {
            return;
        }

        SalesReportItems = reportItems ?? new();
        Expenses = expenses ?? new();
        Sales = (lines ?? new())
            .Where(l => l.StockSaleId.HasValue)
            .GroupBy(l => l.StockSaleId!.Value)
            .Select(g => new SaleSummary
            {
                StockSaleId = g.Key,
                SaleDate = g.Min(l => l.SaleDate),
                CustomerName = g.First().CustomerName,
                LocationName = g.First().LocationName,
                Quantity = g.Sum(l => l.Quantity),
                SalesValue = g.Sum(l => l.SalesValue),
                CostValue = g.Sum(l => l.CostValue),
            })
            .OrderByDescending(s => s.SaleDate)
            .ThenByDescending(s => s.StockSaleId)
            .ToList();

        // Group by Customer when the report is run by customer, otherwise by Location.
        Func<SalesReportItemDto, string> groupSelector = SalesReportType == 2
            ? item => item.CustomerName
            : item => item.LocationName;

        GroupedSalesReport = SalesReportItems
            .GroupBy(groupSelector)
            .ToDictionary(
                locationGroup => locationGroup.Key,
                locationGroup => locationGroup
                    .GroupBy(item => item.ProductTypeName)
                    .ToDictionary(
                        productTypeGroup => productTypeGroup.Key,
                        productTypeGroup => productTypeGroup.ToList()
                    )
            );
        IsLoading = false;
        StateHasChanged();
    }

    private async Task LoadLookups()
    {
        var lookupsList = await LookupsService.GetAllAsync();
        Lookups = lookupsList.FirstOrDefault() ?? new LookupsModel();
    }

    protected void ToggleSales() => ShowSales = !ShowSales;

    protected void OpenSale(int stockSaleId) => Navigation.NavigateTo($"/stock-sale/{stockSaleId}");

    protected void ShowLocationNotes(string venuName)
    {
        ShowNotesPanel = true;
        var selectedLocation = Lookups.LocationList
            .FirstOrDefault(v => v.Name.Equals(venuName, StringComparison.OrdinalIgnoreCase));
        SelectedLocationNotes = string.IsNullOrEmpty(selectedLocation?.Notes) ? "NO NOTES" : selectedLocation.Notes;
        SelectedLocationTitle = selectedLocation?.Name ?? venuName;
    }
    protected void CloseNotesPanel()
    {
        ShowNotesPanel = false;
    }

    protected class SaleSummary
    {
        public int StockSaleId { get; set; }
        public DateTime SaleDate { get; set; }
        public string CustomerName { get; set; } = string.Empty;
        public string LocationName { get; set; } = string.Empty;
        public int Quantity { get; set; }
        public decimal SalesValue { get; set; }
        public decimal CostValue { get; set; }
        public decimal Profit => SalesValue - CostValue;
    }
}
