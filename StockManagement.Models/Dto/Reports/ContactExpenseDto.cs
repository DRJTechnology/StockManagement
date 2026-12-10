namespace StockManagement.Models.Dto.Reports
{
    /// <summary>
    /// An expense posted against a contact (e.g. an event's pitch fee), from
    /// finance.Report_ContactExpenses. Stock-consuming postings are excluded.
    /// </summary>
    public class ContactExpenseDto
    {
        public int TransactionDetailId { get; set; }
        public DateTime Date { get; set; }
        public string Reference { get; set; } = string.Empty;
        public string Description { get; set; } = string.Empty;
        public int AccountId { get; set; }
        public string AccountName { get; set; } = string.Empty;

        /// <summary>Positive for an expense, negative for a refund.</summary>
        public decimal Amount { get; set; }
    }
}
