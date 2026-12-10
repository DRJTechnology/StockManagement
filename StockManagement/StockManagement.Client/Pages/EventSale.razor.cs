using Microsoft.AspNetCore.Components;
using Microsoft.JSInterop;
using StockManagement.Client.Interfaces;
using StockManagement.Client.Services;
using StockManagement.Models;
using StockManagement.Models.Dto.Reports;
using StockManagement.Models.Enums;
using System.Text.Json;

/// <summary>
/// Phone-first page for selling at an event: each customer's basket becomes one stock sale
/// from the Stock Room, confirmed and paid in one step (dbo.StockSale_CreateEventSale).
/// </summary>
public partial class EventSaleBase : ComponentBase
{
    private const string StorageKey = "stockManagement.eventSale";

    [Inject] protected IStockSaleDataService StockSaleService { get; set; } = default!;
    [Inject] protected ILookupsDataService LookupsService { get; set; } = default!;
    [Inject] protected IContactDataService ContactService { get; set; } = default!;
    [Inject] protected IReportDataService ReportService { get; set; } = default!;
    [Inject] protected IJavascriptMethodsService JavascriptMethodsService { get; set; } = default!;
    [Inject] protected IJSRuntime JSRuntime { get; set; } = default!;
    [Inject] protected NavigationManager Navigation { get; set; } = default!;

    protected bool IsLoading { get; set; } = true;
    protected bool IsSaving { get; set; }
    protected string ErrorMessage { get; set; } = string.Empty;
    protected string SuccessMessage { get; set; } = string.Empty;

    protected LookupsModel Lookups { get; set; } = new();
    protected List<ContactResponseModel> Customers { get; set; } = new();

    // Event settings
    protected DateTime Today { get; set; } = DateTime.Today;
    protected DateTime EventDate { get; set; } = DateTime.Today;
    protected int EventContactId { get; set; }
    protected bool ShowEventSettings { get; set; } = true;
    protected bool ShowNewCustomer { get; set; }
    protected string NewCustomerName { get; set; } = string.Empty;
    protected bool EventReady => EventContactId > 0;
    protected string EventContactName => Customers.FirstOrDefault(c => c.Id == EventContactId)?.Name ?? string.Empty;

    // Picking
    protected int SelectedProductTypeId { get; set; }
    protected string SearchText { get; set; } = string.Empty;
    protected bool IsLoadingStock { get; set; }
    private readonly Dictionary<int, List<StockReportItemDto>> stockByType = new();

    // Basket
    protected List<EventSaleBasketLine> Basket { get; set; } = new();
    protected List<EventSaleCombinedGroup> Groups { get; set; } = new();
    protected bool CombineMode { get; set; }
    protected HashSet<string> SelectedKeys { get; set; } = new();
    protected decimal? CombinedPriceInput { get; set; }
    protected bool ShowSummary { get; set; }

    // Event sales so far
    protected List<StockSaleResponseModel> EventSales { get; set; } = new();
    protected bool ShowEventSales { get; set; }

    protected int BasketItemCount => Basket.Sum(l => l.Quantity);
    protected decimal BasketTotal => Basket.Sum(l => l.LineTotal);
    protected decimal EventSalesTotal => EventSales.Sum(s => s.TotalPrice);

    protected override async Task OnInitializedAsync()
    {
        if (JSRuntime is not IJSInProcessRuntime)
        {
            return; // prerender: the page only runs in the browser
        }

        try
        {
            Today = (await JavascriptMethodsService.GetLocalDateTimeAsync()).Date;
            EventDate = Today;
            Lookups = (await LookupsService.GetAllAsync()).FirstOrDefault() ?? new LookupsModel();
            await LoadCustomers();
            await RestoreState();
            if (EventReady)
            {
                ShowEventSettings = false;
                await LoadEventSales();
            }
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
        finally
        {
            IsLoading = false;
        }
    }

    #region Event settings

    private async Task LoadCustomers()
    {
        Customers = (await ContactService.GetByTypeAsync((int)ContactTypeEnum.Customer))?
            .OrderBy(c => c.Name).ToList() ?? new();
    }

    protected async Task OnEventDateChanged(ChangeEventArgs e)
    {
        if (DateTime.TryParse(e.Value?.ToString(), out var date))
        {
            EventDate = date.Date;
            await SaveState();
            await LoadEventSales();
        }
    }

    protected async Task OnEventContactChanged(ChangeEventArgs e)
    {
        EventContactId = int.TryParse(e.Value?.ToString(), out var id) ? id : 0;
        await SaveState();
        await LoadEventSales();
    }

    protected async Task AddNewCustomer()
    {
        var name = NewCustomerName.Trim();
        if (string.IsNullOrEmpty(name))
        {
            return;
        }

        try
        {
            ErrorMessage = string.Empty;
            var existing = Customers.FirstOrDefault(c => string.Equals(c.Name, name, StringComparison.OrdinalIgnoreCase));
            if (existing != null)
            {
                EventContactId = existing.Id;
            }
            else
            {
                EventContactId = await ContactService.CreateAsync(new ContactEditModel
                {
                    Name = name,
                    // Customer and supplier, so the event's costs (e.g. a pitch fee) can be
                    // booked against it on the Expenses page and show on the Sales Report.
                    ContactTypeId = (int)ContactTypeEnum.CustomerAndSupplier,
                    Notes = $"Event created from Event Sales on {EventDate:dd MMM yyyy}",
                });
                await LoadCustomers();
            }
            NewCustomerName = string.Empty;
            ShowNewCustomer = false;
            await SaveState();
            await LoadEventSales();
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
    }

    protected void ToggleEventSettings() => ShowEventSettings = !ShowEventSettings;

    protected void StartSelling()
    {
        if (EventReady)
        {
            ShowEventSettings = false;
        }
    }

    #endregion

    #region Picking

    protected async Task SelectProductType(int productTypeId)
    {
        SelectedProductTypeId = SelectedProductTypeId == productTypeId ? 0 : productTypeId;
        SearchText = string.Empty;
        if (SelectedProductTypeId > 0)
        {
            await EnsureStockLoaded(SelectedProductTypeId);
        }
    }

    private async Task EnsureStockLoaded(int productTypeId)
    {
        if (stockByType.ContainsKey(productTypeId))
        {
            return;
        }

        IsLoadingStock = true;
        try
        {
            var rows = await ReportService.GetStockReportAsync(LocationIds.StockRoom, productTypeId, 0);
            stockByType[productTypeId] = rows?
                .Where(r => r.LocationId == LocationIds.StockRoom && r.ProductTypeId == productTypeId && r.ActiveQuantity > 0)
                .OrderBy(r => r.ProductName)
                .ToList() ?? new();
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
        finally
        {
            IsLoadingStock = false;
        }
    }

    protected IEnumerable<StockReportItemDto> VisibleProducts
    {
        get
        {
            if (SelectedProductTypeId == 0 || !stockByType.TryGetValue(SelectedProductTypeId, out var rows))
            {
                return Enumerable.Empty<StockReportItemDto>();
            }
            var search = SearchText.Trim();
            return string.IsNullOrEmpty(search)
                ? rows
                : rows.Where(r => r.ProductName.Contains(search, StringComparison.OrdinalIgnoreCase));
        }
    }

    protected int InBasket(int productId, int productTypeId) =>
        Basket.Where(l => l.ProductId == productId && l.ProductTypeId == productTypeId).Sum(l => l.Quantity);

    protected int StockAvailable(int productId, int productTypeId)
    {
        if (!stockByType.TryGetValue(productTypeId, out var rows))
        {
            return int.MaxValue; // not loaded yet; the server checks stock when the sale is saved
        }
        return rows.FirstOrDefault(r => r.ProductId == productId)?.ActiveQuantity ?? 0;
    }

    protected int Remaining(int productId, int productTypeId)
    {
        var available = StockAvailable(productId, productTypeId);
        return available == int.MaxValue ? int.MaxValue : available - InBasket(productId, productTypeId);
    }

    protected async Task AddProduct(StockReportItemDto item)
    {
        if (Remaining(item.ProductId, item.ProductTypeId) <= 0)
        {
            return;
        }

        SuccessMessage = string.Empty;
        // Tapping again adds to the line, unless that line is in a combined group.
        var line = Basket.FirstOrDefault(l => l.ProductId == item.ProductId && l.ProductTypeId == item.ProductTypeId && l.GroupId == null);
        if (line != null)
        {
            line.Quantity++;
            line.SetUnitPrice(line.UnitPrice);
        }
        else
        {
            var defaultPrice = Math.Round(Lookups.ProductTypeList.FirstOrDefault(pt => pt.Id == item.ProductTypeId)?.DefaultSalePrice ?? 0, 2);
            line = new EventSaleBasketLine
            {
                ProductId = item.ProductId,
                ProductName = item.ProductName,
                ProductTypeId = item.ProductTypeId,
                ProductTypeName = item.ProductTypeName,
                Quantity = 1,
                DefaultUnitPrice = defaultPrice,
            };
            line.SetUnitPrice(defaultPrice);
            Basket.Add(line);
        }
        await SaveState();
    }

    #endregion

    #region Basket

    protected async Task ChangeQuantity(EventSaleBasketLine line, int delta)
    {
        if (delta > 0)
        {
            await EnsureStockLoaded(line.ProductTypeId);
            if (Remaining(line.ProductId, line.ProductTypeId) <= 0)
            {
                return;
            }
        }

        var newQuantity = line.Quantity + delta;
        if (newQuantity <= 0)
        {
            await RemoveLine(line);
            return;
        }

        UngroupLine(line);
        line.Quantity = newQuantity;
        line.SetUnitPrice(line.UnitPrice);
        await SaveState();
    }

    protected async Task OnUnitPriceChanged(EventSaleBasketLine line, ChangeEventArgs e)
    {
        if (line.GroupId != null)
        {
            return;
        }
        if (decimal.TryParse(e.Value?.ToString(), out var price))
        {
            line.SetUnitPrice(Math.Round(price, 2, MidpointRounding.AwayFromZero));
            await SaveState();
        }
    }

    protected async Task RemoveLine(EventSaleBasketLine line)
    {
        UngroupLine(line);
        Basket.Remove(line);
        SelectedKeys.Remove(line.Key);
        await SaveState();
    }

    /// <summary>Breaks up the line's combined group (if any) and puts its lines back to their default prices.</summary>
    private void UngroupLine(EventSaleBasketLine line)
    {
        if (line.GroupId != null)
        {
            UndoGroupCore(line.GroupId);
        }
    }

    private void UndoGroupCore(string groupId)
    {
        foreach (var l in Basket.Where(l => l.GroupId == groupId))
        {
            l.GroupId = null;
            l.SetUnitPrice(l.DefaultUnitPrice);
        }
        Groups.RemoveAll(g => g.Id == groupId);
    }

    protected async Task UndoGroup(string groupId)
    {
        UndoGroupCore(groupId);
        await SaveState();
    }

    protected async Task ClearBasket()
    {
        Basket.Clear();
        Groups.Clear();
        SelectedKeys.Clear();
        CombineMode = false;
        ShowSummary = false;
        await SaveState();
    }

    protected IEnumerable<EventSaleBasketLine> UngroupedLines => Basket.Where(l => l.GroupId == null);
    protected IEnumerable<EventSaleBasketLine> GroupLines(string groupId) => Basket.Where(l => l.GroupId == groupId);

    #endregion

    #region Combined price

    protected void ToggleCombineMode()
    {
        CombineMode = !CombineMode;
        SelectedKeys.Clear();
        CombinedPriceInput = null;
    }

    protected void ToggleSelected(EventSaleBasketLine line)
    {
        if (!SelectedKeys.Remove(line.Key))
        {
            SelectedKeys.Add(line.Key);
        }
    }

    protected bool AllUngroupedSelected => UngroupedLines.Any() && UngroupedLines.All(l => SelectedKeys.Contains(l.Key));

    protected void ToggleSelectAll()
    {
        if (AllUngroupedSelected)
        {
            SelectedKeys.Clear();
        }
        else
        {
            SelectedKeys = UngroupedLines.Select(l => l.Key).ToHashSet();
        }
    }

    protected List<EventSaleBasketLine> SelectedLines => Basket.Where(l => l.GroupId == null && SelectedKeys.Contains(l.Key)).ToList();
    protected int SelectedItemCount => SelectedLines.Sum(l => l.Quantity);
    protected decimal SelectedNormalPrice => SelectedLines.Sum(l => Math.Round(l.DefaultUnitPrice * l.Quantity, 2));

    protected async Task ApplyCombinedPrice()
    {
        var lines = SelectedLines;
        if (lines.Count < 2 || CombinedPriceInput is null || CombinedPriceInput < 0)
        {
            return;
        }

        var group = new EventSaleCombinedGroup { Total = Math.Round(CombinedPriceInput.Value, 2, MidpointRounding.AwayFromZero) };
        EventSalePricing.SplitCombinedPrice(lines, group.Total);
        lines.ForEach(l => l.GroupId = group.Id);
        Groups.Add(group);

        SelectedKeys.Clear();
        CombinedPriceInput = null;
        CombineMode = false;
        await SaveState();
    }

    #endregion

    #region Complete sale

    protected void OpenSummary()
    {
        if (Basket.Count > 0 && EventReady)
        {
            SuccessMessage = string.Empty;
            CombineMode = false;
            ShowSummary = true;
        }
    }

    protected void CloseSummary() => ShowSummary = false;

    protected async Task CompleteSale()
    {
        if (IsSaving || Basket.Count == 0 || !EventReady)
        {
            return;
        }

        IsSaving = true;
        ErrorMessage = string.Empty;
        try
        {
            var total = BasketTotal;
            var sale = new EventSaleEditModel
            {
                Date = EventDate.Date,
                ContactId = EventContactId,
                TotalPrice = total,
                Description = DescribeSale(),
                Lines = Basket.Select(l => new EventSaleLineModel
                {
                    ProductId = l.ProductId,
                    ProductTypeId = l.ProductTypeId,
                    Quantity = l.Quantity,
                    UnitPrice = l.UnitPrice,
                }).ToList(),
            };

            await StockSaleService.CreateEventSaleAsync(sale);

            SuccessMessage = $"Sale of {BasketItemCount} item{(BasketItemCount == 1 ? "" : "s")} for {total:C} saved.";
            stockByType.Clear();
            await ClearBasket();
            if (SelectedProductTypeId > 0)
            {
                await EnsureStockLoaded(SelectedProductTypeId);
            }
            await LoadEventSales();
        }
        catch (Exception ex)
        {
            // GenericDataService has already shown the error; keep the basket so the sale can be retried.
            ErrorMessage = ex.Message;
            ShowSummary = false;
            stockByType.Clear();
            if (SelectedProductTypeId > 0)
            {
                await EnsureStockLoaded(SelectedProductTypeId);
            }
        }
        finally
        {
            IsSaving = false;
        }
    }

    /// <summary>Same wording as the Record Payment description on the Stock Sale page.</summary>
    private string DescribeSale()
    {
        var parts = Basket
            .GroupBy(l => l.ProductTypeName)
            .Select(g => $"{g.Sum(l => l.Quantity)} x {g.Key}");
        var description = $"Sale to {EventContactName} of {string.Join(", ", parts)}";
        return description.Length > 512 ? description[..512] : description;
    }

    private async Task LoadEventSales()
    {
        if (!EventReady)
        {
            EventSales = new();
            return;
        }

        try
        {
            EventSales = (await StockSaleService.GetAllAsync())
                .Where(s => s.ContactId == EventContactId && s.Date.Date == EventDate.Date)
                .OrderByDescending(s => s.Id)
                .ToList();
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
        }
    }

    protected void ToggleEventSales() => ShowEventSales = !ShowEventSales;

    protected void OpenSale(int id) => Navigation.NavigateTo($"/stock-sale/{id}");

    /// <summary>Sales Report by customer for this event, all dates (each event is its own customer).</summary>
    protected string SalesReportLink => $"/sales-report?type=2&customerId={EventContactId}";

    #endregion

    #region Local storage

    private class SavedState
    {
        public DateTime SavedOn { get; set; }
        public DateTime EventDate { get; set; }
        public int ContactId { get; set; }
        public List<EventSaleBasketLine> Basket { get; set; } = new();
        public List<EventSaleCombinedGroup> Groups { get; set; } = new();
    }

    private async Task SaveState()
    {
        try
        {
            var state = new SavedState
            {
                SavedOn = Today,
                EventDate = EventDate,
                ContactId = EventContactId,
                Basket = Basket,
                Groups = Groups,
            };
            await JSRuntime.InvokeVoidAsync("localStorage.setItem", StorageKey, JsonSerializer.Serialize(state));
        }
        catch
        {
            // Remembering the event is a convenience; never block a sale on it.
        }
    }

    /// <summary>Restores the event and basket saved earlier today; anything saved on another day is discarded.</summary>
    private async Task RestoreState()
    {
        try
        {
            var json = await JSRuntime.InvokeAsync<string?>("localStorage.getItem", StorageKey);
            if (string.IsNullOrEmpty(json))
            {
                return;
            }

            var state = JsonSerializer.Deserialize<SavedState>(json);
            if (state == null || state.SavedOn.Date != Today)
            {
                await JSRuntime.InvokeVoidAsync("localStorage.removeItem", StorageKey);
                return;
            }

            EventDate = state.EventDate.Date;
            EventContactId = Customers.Any(c => c.Id == state.ContactId) ? state.ContactId : 0;
            Basket = state.Basket ?? new();
            Groups = state.Groups ?? new();
            // Drop group ids that lost their group, so no line is stuck in a phantom group.
            foreach (var line in Basket.Where(l => l.GroupId != null && !Groups.Any(g => g.Id == l.GroupId)))
            {
                line.GroupId = null;
                line.SetUnitPrice(line.DefaultUnitPrice);
            }
        }
        catch
        {
            // Corrupt or old-format state: start afresh.
        }
    }

    #endregion

    protected void ClearMessages()
    {
        ErrorMessage = string.Empty;
        SuccessMessage = string.Empty;
    }
}
