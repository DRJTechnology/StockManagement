using AutoMapper;
using StockManagement.Models;
using StockManagement.Models.Dto;
using StockManagement.Repositories.Interfaces;
using StockManagement.Services.Interfaces;

namespace StockManagement.Services
{
    public class StockSaleService(IMapper mapper, IStockSaleRepository stockSaleRepository) : IStockSaleService
    {
        public async Task<bool> ConfirmStockSaleAsync(int currentUserId, StockSaleConfirmationModel stockSaleConfirmation)
        {
            return await stockSaleRepository.ConfirmStockSaleAsync(currentUserId, stockSaleConfirmation);
        }

        public async Task<bool> ConfirmStockSalePaymentAsync(int currentUserId, StockSaleConfirmPaymentModel stockSaleConfirmPaymentModel)
        {
            return await stockSaleRepository.ConfirmStockSalePaymentAsync(currentUserId, stockSaleConfirmPaymentModel);
        }

        public async Task<int> CreateAsync(int currentUserId, StockSaleEditModel stockSale)
        {
            var dto = mapper.Map<StockSaleDto>(stockSale);
            return await stockSaleRepository.CreateAsync(currentUserId, dto);
        }

        public async Task<int> CreateEventSaleAsync(int currentUserId, EventSaleEditModel eventSale)
        {
            return await stockSaleRepository.CreateEventSaleAsync(currentUserId, eventSale);
        }

        public async Task<bool> DeleteAsync(int currentUserId, int stockSaleId)
        {
            return await stockSaleRepository.DeleteAsync(currentUserId, stockSaleId);
        }

        public async Task<List<StockSaleResponseModel>> GetAllAsync()
        {
            var stockSales = await stockSaleRepository.GetAllAsync();
            return mapper.Map<List<StockSaleResponseModel>>(stockSales);
        }

        public async Task<StockSaleResponseModel> GetByIdAsync(int stockSaleId)
        {
            var stockSale = await stockSaleRepository.GetByIdAsync(stockSaleId);
            return mapper.Map<StockSaleResponseModel>(stockSale);
        }

        public async Task<bool> ResetStockSaleAsync(int currentUserId, int stockSaleId)
        {
            return await stockSaleRepository.ResetStockSaleAsync(currentUserId, stockSaleId);
        }

        public async Task<bool> UpdateAsync(int currentUserId, StockSaleEditModel stockSale)
        {
            var dto = mapper.Map<StockSaleDto>(stockSale);
            return await stockSaleRepository.UpdateAsync(currentUserId, dto);
        }
    }
}
