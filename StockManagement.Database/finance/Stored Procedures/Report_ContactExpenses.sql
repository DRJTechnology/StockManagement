-- =============================================================================
-- Author:      Dave Brown
-- Create date: 10 Dec 2026
-- Description: Expenses posted against one contact in a period - e.g. the
--              pitch fee for an event - so the Sales Report can show the net
--              profit for that customer (sales - stock cost - expenses).
--
--              Lines on expense accounts (AccountTypeId 4) for the contact,
--              excluding postings that consumed stock (any transaction that
--              credits account 6 Inventory: cost of goods sold, write-offs,
--              promotional use). Stock cost is already in the sales figures,
--              so including those would count it twice.
--
--              Amount is positive for an expense, negative for a refund.
-- =============================================================================
CREATE PROCEDURE [finance].[Report_ContactExpenses]
    @ContactId  INT,
    @FromDate   DATE = '2000-01-01',
    @ToDate     DATE = '2099-12-31'
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @ToExclusive DATE = DATEADD(DAY, 1, @ToDate);

    SELECT
        td.Id               AS TransactionDetailId,
        CAST(td.[Date] AS DATE) AS [Date],
        t.Reference,
        td.[Description],
        a.Id                AS AccountId,
        a.[Name]            AS AccountName,
        td.Amount * td.Direction AS Amount
    FROM finance.TransactionDetail td
    INNER JOIN finance.[Transaction] t ON td.TransactionId = t.Id
    INNER JOIN finance.Account a       ON td.AccountId = a.Id
    WHERE td.ContactId = @ContactId
      AND td.Deleted = 0
      AND t.Deleted = 0
      AND a.AccountTypeId = 4 -- Expense
      AND td.[Date] >= @FromDate
      AND td.[Date] <  @ToExclusive
      AND NOT EXISTS (SELECT 1 FROM finance.TransactionDetail x
                      WHERE x.TransactionId = td.TransactionId
                        AND x.AccountId = 6 AND x.Direction = -1 -- credits Inventory
                        AND x.Deleted = 0)
    ORDER BY td.[Date], td.Id;
END
