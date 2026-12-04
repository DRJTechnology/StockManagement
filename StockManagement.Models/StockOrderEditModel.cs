using System.ComponentModel.DataAnnotations;

namespace StockManagement.Models
{
    public class StockOrderEditModel : IValidatableObject
    {
        public int Id { get; set; }

        [Required(ErrorMessage = "Date is required.")]
        public DateTime Date { get; set; }

        /// <summary>
        /// The supplier. Null for self-produced stock, which has no supplier.
        /// </summary>
        public int? ContactId { get; set; }

        /// <summary>
        /// Stock made in-house from consumables that were expensed when bought
        /// (e.g. prints). It is added to stock at nil cost with no payment step.
        /// </summary>
        public bool IsSelfProduced { get; set; }

        public bool Deleted { get; set; }

        public IEnumerable<ValidationResult> Validate(ValidationContext validationContext)
        {
            if (!IsSelfProduced && (ContactId ?? 0) <= 0)
            {
                yield return new ValidationResult("Supplier must be selected.", new[] { nameof(ContactId) });
            }
        }
    }
}
