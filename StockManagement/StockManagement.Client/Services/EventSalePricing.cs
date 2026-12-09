namespace StockManagement.Client.Services
{
    /// <summary>A product line in the Event Sales basket (client-side only; kept in localStorage).</summary>
    public class EventSaleBasketLine
    {
        public string Key { get; set; } = Guid.NewGuid().ToString("N");
        public int ProductId { get; set; }
        public string ProductName { get; set; } = string.Empty;
        public int ProductTypeId { get; set; }
        public string ProductTypeName { get; set; } = string.Empty;
        public int Quantity { get; set; } = 1;

        /// <summary>ProductType.DefaultSalePrice when the line was added; the weight for combined prices.</summary>
        public decimal DefaultUnitPrice { get; set; }

        /// <summary>Price per item. For a line in a combined group this is LineTotal / Quantity (4 dp).</summary>
        public decimal UnitPrice { get; set; }

        /// <summary>The line's share of the sale total, in pence.</summary>
        public decimal LineTotal { get; set; }

        /// <summary>The combined-price group this line belongs to, if any.</summary>
        public string? GroupId { get; set; }

        public void SetUnitPrice(decimal unitPrice)
        {
            UnitPrice = Math.Max(0, unitPrice);
            LineTotal = Math.Round(UnitPrice * Quantity, 2, MidpointRounding.AwayFromZero);
        }
    }

    /// <summary>Several basket lines sold together for one price.</summary>
    public class EventSaleCombinedGroup
    {
        public string Id { get; set; } = Guid.NewGuid().ToString("N");
        public decimal Total { get; set; }
    }

    public static class EventSalePricing
    {
        /// <summary>
        /// Splits <paramref name="total"/> across <paramref name="lines"/> in proportion to
        /// DefaultUnitPrice x Quantity (by quantity if every default price is 0). Each share is
        /// truncated to the penny and the remaining pennies go on the last line, so the line
        /// totals always add up exactly to the total and none is negative.
        /// Sets LineTotal and UnitPrice (LineTotal / Quantity, 4 dp to fit MONEY) on each line.
        /// </summary>
        public static void SplitCombinedPrice(IList<EventSaleBasketLine> lines, decimal total)
        {
            if (lines.Count == 0)
            {
                return;
            }

            total = Math.Round(Math.Max(0, total), 2, MidpointRounding.AwayFromZero);

            var weights = lines.Select(l => l.DefaultUnitPrice * l.Quantity).ToList();
            if (weights.Sum() <= 0)
            {
                weights = lines.Select(l => (decimal)l.Quantity).ToList();
            }
            var weightTotal = weights.Sum();

            decimal allocated = 0;
            for (var i = 0; i < lines.Count; i++)
            {
                decimal share;
                if (i == lines.Count - 1)
                {
                    share = total - allocated;
                }
                else
                {
                    share = weightTotal > 0
                        ? Math.Floor(total * weights[i] / weightTotal * 100m) / 100m
                        : 0;
                    allocated += share;
                }

                lines[i].LineTotal = share;
                lines[i].UnitPrice = lines[i].Quantity > 0
                    ? Math.Round(share / lines[i].Quantity, 4, MidpointRounding.AwayFromZero)
                    : 0;
            }
        }
    }
}
