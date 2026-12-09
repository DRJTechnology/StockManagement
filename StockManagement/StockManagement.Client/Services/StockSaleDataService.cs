using StockManagement.Client.Interfaces;
using StockManagement.Models;
using StockManagement.Models.InternalObjects;
using System.Net.Http.Json;

namespace StockManagement.Client.Services
{
    public class StockSaleDataService : GenericDataService<StockSaleEditModel, StockSaleResponseModel>, IStockSaleDataService
    {
        public StockSaleDataService(HttpClient httpClient, ErrorNotificationService errorService)
            : base(httpClient, errorService)
        {
            ApiControllerName = "StockSale";
        }
        public async Task<bool> ConfirmStockSale(StockSaleConfirmationModel stockSaleConfirmation)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<StockSaleConfirmationModel>($"api/{ApiControllerName}/ConfirmStockSale", stockSaleConfirmation, ApiJson.Options);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to confirm stock sale: HTTP {response?.StatusCode}");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();
                
                if (returnValue != null && !returnValue.Success)
                {
                    var errorMessage = !string.IsNullOrEmpty(returnValue.ErrorMessage) 
                        ? returnValue.ErrorMessage 
                        : "Failed to confirm stock sale";
                    throw new Exception(errorMessage);
                }

                return returnValue?.Success ?? false;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }

        public async Task<bool> ConfirmStockSalePayment(StockSaleConfirmPaymentModel stockSaleConfirmPaymentModel)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<StockSaleConfirmPaymentModel>($"api/{ApiControllerName}/ConfirmStockSalePayment", stockSaleConfirmPaymentModel, ApiJson.Options);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to confirm stock sale payment: HTTP {response?.StatusCode}");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();
                
                if (returnValue != null && !returnValue.Success)
                {
                    var errorMessage = !string.IsNullOrEmpty(returnValue.ErrorMessage) 
                        ? returnValue.ErrorMessage 
                        : "Failed to confirm stock sale payment";
                    throw new Exception(errorMessage);
                }

                return returnValue?.Success ?? false;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }

        public async Task<int> CreateEventSaleAsync(EventSaleEditModel eventSale)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<EventSaleEditModel>($"api/{ApiControllerName}/CreateEventSale", eventSale, ApiJson.Options);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to save event sale: HTTP {response?.StatusCode}");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();

                if (returnValue == null || !returnValue.Success)
                {
                    var errorMessage = !string.IsNullOrEmpty(returnValue?.ErrorMessage)
                        ? returnValue.ErrorMessage
                        : "Failed to save event sale";
                    throw new Exception(errorMessage);
                }

                return returnValue.CreatedId;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }

        public async Task<bool> ResetAsync(int stockSaleId)
        {
            try
            {
                var response = await httpClient.PostAsJsonAsync<int>($"api/{ApiControllerName}/ResetStockSale", stockSaleId);
                if (response == null || !response.IsSuccessStatusCode)
                {
                    throw new Exception($"Failed to reset stock sale: HTTP {response?.StatusCode}");
                }

                var returnValue = await response.Content.ReadFromJsonAsync<ApiResponse>();
                
                if (returnValue != null && !returnValue.Success)
                {
                    var errorMessage = !string.IsNullOrEmpty(returnValue.ErrorMessage) 
                        ? returnValue.ErrorMessage 
                        : "Failed to reset stock sale";
                    throw new Exception(errorMessage);
                }

                return returnValue?.Success ?? false;
            }
            catch (Exception ex)
            {
                await ErrorService.NotifyErrorAsync(ex.Message);
                throw;
            }
        }
    }
}
