using System.ComponentModel.DataAnnotations;

namespace StockManagement.Models
{
    /// <summary>
    /// One customer's purchase at an event, created as a stock sale from the Stock Room
    /// that is confirmed and paid in a single step (dbo.StockSale_CreateEventSale).
    /// </summary>
    public class EventSaleEditModel
    {
        [Required]
        public DateTime Date { get; set; }

        [Range(1, int.MaxValue, ErrorMessage = "Select the event (customer).")]
        public int ContactId { get; set; }

        [Range(0, double.MaxValue)]
        public decimal TotalPrice { get; set; }

        [MaxLength(512)]
        public string Description { get; set; } = string.Empty;

        [MinLength(1, ErrorMessage = "Add at least one item.")]
        public List<EventSaleLineModel> Lines { get; set; } = new();
    }

    public class EventSaleLineModel
    {
        [Range(1, int.MaxValue)]
        public int ProductId { get; set; }

        [Range(1, int.MaxValue)]
        public int ProductTypeId { get; set; }

        [Range(1, int.MaxValue)]
        public int Quantity { get; set; }

        [Range(0, double.MaxValue)]
        public decimal UnitPrice { get; set; }
    }
}
