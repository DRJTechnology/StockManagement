using StockManagement.Client.Interfaces;
using StockManagement.Models;
using StockManagement.Models.Finance;
using StockManagement.Models.InternalObjects;
using System.Net.Http.Json;

namespace StockManagement.Client.Services
{
    public class StockOrderDataService : GenericDataService<StockOrderEditModel, StockOrderResponseModel>, IStockOrderDataService
    {
        public StockOrderDataService(HttpClient httpClient, ErrorNotificationService errorService)
            : base(httpClient, errorService)
        {
            ApiControllerName = "StockOrder";
        }

        public async Task<bool> CreateStockOrderPayments(StockOrderPaymentsCreateModel stockOrderDetailPayments)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<StockOrderPaymentsCreateModel>($"api/{ApiControllerName}/CreateStockOrderPayments", stockOrderDetailPayments, ApiJson.Options);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to stock order payments.");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();

                return returnValue.Success;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }

        public async Task<bool> MarkStockReceived(int stockOrderId)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<int>($"api/{ApiControllerName}/MarkStockReceived", stockOrderId);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to mark stock as received.");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();

                return returnValue.Success;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }

        public async Task<bool> AddSelfProducedStock(int stockOrderId)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<int>($"api/{ApiControllerName}/AddSelfProducedStock", stockOrderId);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to add self-produced stock.");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();
                if (returnValue == null || !returnValue.Success)
                {
                    throw new Exception(returnValue?.ErrorMessage ?? "Failed to add self-produced stock.");
                }

                return true;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }
    }
}
