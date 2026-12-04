-- Release-Stage: Post
-- Release-Mode: Manual
-- ============================================================================
-- V2.4.0 - Convert £0.01 stock orders to self-produced (nil-cost) stock
-- ============================================================================
-- Run this ONCE against the production database, AFTER deploying the V2.4.0
-- DACPAC (it needs the new dbo.StockOrder.IsSelfProduced column and the
-- nullable ContactId).
--
-- BACK UP THE DATABASE FIRST.
--
-- It runs as a DRY RUN by default: everything is done, reported, and rolled
-- back. Review the output - especially the "unmatched" list - then set
-- @DryRun = 0 and run it again to commit.
--
-- Background
-- ----------
-- Until V2.4.0 a stock order could only be added to stock by recording a
-- non-zero payment. Self-produced stock (prints made from printer, ink and
-- paper that were expensed when bought) was therefore entered as a £0.01
-- order. That left:
--   * a £0.01 purchase journal per order (Dr 6 Inventory / Cr 3 Owner's Capital)
--   * batches carrying a fraction-of-a-penny UnitCost (0.01 / quantity), and
--     copies of them wherever the stock was moved
--   * fraction-of-a-penny amounts in every sale (COGS) and write-off /
--     promotional / personal-use journal that consumed those batches.
--
-- This script makes those orders exactly what V2.4.0 records for new
-- self-produced stock:
--   1. every paid order with TotalCost = 0.01 is flagged IsSelfProduced = 1,
--      its supplier cleared, TotalCost 0 and TransactionId NULL
--   2. its £0.01 purchase journal is soft-deleted
--   3. every batch descended from it (OriginalInventoryBatchId) gets UnitCost 0
--   4. every journal that consumed those batches is re-costed:
--        - sales (action 5): exact link StockSaleDetail.TransactionDetailId
--        - write-off / promo / personal use (4, 6, 7, 8): Activity_Create stores
--          no link, so the journal is matched on date, description, accounts
--          and the old amount. An activity with no match or more than one is
--          LISTED AND LEFT ALONE for manual review.
--      The new amount is Σ quantity × UnitCost over all of the activity's
--      batch rows, so an activity that also consumed purchased stock keeps
--      that part of its cost.
--
-- The stock reconciliation (ledger vs. stock records, full history) is
-- printed before and after. The difference must not get worse.
--
-- Re-running is safe: once converted, an order's TotalCost is 0, so it is not
-- selected again.
-- ============================================================================
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @DryRun BIT = 1;            -- <<< set to 0 to commit
DECLARE @CurrentUserId INT = 1;     -- audit user for the AmendUserId columns
DECLARE @Now DATETIME = GETDATE();

IF OBJECT_ID('tempdb..#ReconBefore') IS NOT NULL DROP TABLE #ReconBefore;
IF OBJECT_ID('tempdb..#ReconAfter')  IS NOT NULL DROP TABLE #ReconAfter;
IF OBJECT_ID('tempdb..#Orders')      IS NOT NULL DROP TABLE #Orders;
IF OBJECT_ID('tempdb..#Batches')     IS NOT NULL DROP TABLE #Batches;
IF OBJECT_ID('tempdb..#Reductions')  IS NOT NULL DROP TABLE #Reductions;
IF OBJECT_ID('tempdb..#Journals')    IS NOT NULL DROP TABLE #Journals;

CREATE TABLE #ReconBefore (SortOrder INT, [Description] NVARCHAR(100), Amount MONEY, IsTotal BIT);
CREATE TABLE #ReconAfter  (SortOrder INT, [Description] NVARCHAR(100), Amount MONEY, IsTotal BIT);

INSERT INTO #ReconBefore
EXEC finance.Report_StockReconciliation @FromDate = '2000-01-01', @ToDate = '2099-12-31';

BEGIN TRANSACTION;

-- ---------------------------------------------------------------------------
-- 1. The orders
-- ---------------------------------------------------------------------------
SELECT  so.Id AS StockOrderId, so.[Date], so.ContactId, so.TransactionId
INTO    #Orders
FROM    dbo.StockOrder so
WHERE   so.Deleted = 0
  AND   so.PaymentRecorded = 1
  AND   so.TotalCost = 0.01;

-- ---------------------------------------------------------------------------
-- 2. Every batch descended from those orders' lines (including moved copies)
-- ---------------------------------------------------------------------------
SELECT  ib.Id AS InventoryBatchId, ib.UnitCost AS OldUnitCost
INTO    #Batches
FROM    finance.InventoryBatch ib
WHERE   ib.OriginalInventoryBatchId IN
        (SELECT sod.InitialInventoryBatchId
         FROM   dbo.StockOrderDetail sod
         INNER JOIN #Orders o ON sod.StockOrderId = o.StockOrderId
         WHERE  sod.InitialInventoryBatchId IS NOT NULL);

-- ---------------------------------------------------------------------------
-- 3. Reductions (sale, delete, promo, damaged, personal use) that consumed
--    any of those batches, with their cost before and after
-- ---------------------------------------------------------------------------
SELECT  a.Id AS ActivityId, a.ActionId, a.ActivityDate, a.StockSaleDetailId,
        SUM(CAST(iba.Quantity * ib.UnitCost AS MONEY)) AS OldCost,
        SUM(CAST(iba.Quantity * CASE WHEN b.InventoryBatchId IS NULL THEN ib.UnitCost ELSE 0 END AS MONEY)) AS NewCost,
        CAST(NULL AS INT) AS TransactionId,
        CAST(0 AS INT) AS Matches
INTO    #Reductions
FROM    dbo.Activity a
INNER JOIN finance.InventoryBatchActivity iba ON iba.ActivityId = a.Id AND iba.Deleted = 0
INNER JOIN finance.InventoryBatch ib ON iba.InventoryBatchId = ib.Id
LEFT  JOIN #Batches b ON b.InventoryBatchId = ib.Id
WHERE   a.ActionId IN (4, 5, 6, 7, 8)
  AND   a.Id IN (SELECT iba2.ActivityId
                 FROM finance.InventoryBatchActivity iba2
                 INNER JOIN #Batches b2 ON iba2.InventoryBatchId = b2.InventoryBatchId
                 WHERE iba2.Deleted = 0)
GROUP BY a.Id, a.ActionId, a.ActivityDate, a.StockSaleDetailId;

-- 3a. Sales: exact link
UPDATE  r
SET     TransactionId = td.TransactionId,
        Matches = 1
FROM    #Reductions r
INNER JOIN dbo.StockSaleDetail ssd ON r.StockSaleDetailId = ssd.Id
INNER JOIN finance.TransactionDetail td ON ssd.TransactionDetailId = td.Id
INNER JOIN finance.[Transaction] t ON td.TransactionId = t.Id AND t.Deleted = 0
WHERE   r.ActionId = 5;

-- 3b. Manual write-offs etc.: match on the journal Activity_Create would have posted
;WITH Expected AS (
    SELECT r.ActivityId, r.ActivityDate, r.OldCost,
           CASE r.ActionId WHEN 4 THEN 10 WHEN 6 THEN 8 WHEN 7 THEN 10 WHEN 8 THEN 4 END AS DebitAccountId,
           CASE r.ActionId WHEN 4 THEN N'Deleted stock'
                           WHEN 6 THEN N'Stock for promotional use'
                           WHEN 7 THEN N'Damaged stock'
                           WHEN 8 THEN N'Stock for owner''s personal use' END AS [Description]
    FROM #Reductions r
    WHERE r.ActionId IN (4, 6, 7, 8)
),
Candidates AS (
    SELECT e.ActivityId, dr.TransactionId
    FROM Expected e
    INNER JOIN finance.TransactionDetail dr
            ON dr.AccountId = e.DebitAccountId AND dr.Direction = 1 AND dr.Deleted = 0
           AND dr.[Date] = e.ActivityDate AND dr.Amount = e.OldCost
           AND dr.[Description] = e.[Description]
    INNER JOIN finance.TransactionDetail cr
            ON cr.TransactionId = dr.TransactionId AND cr.AccountId = 6
           AND cr.Direction = -1 AND cr.Deleted = 0 AND cr.Amount = e.OldCost
    INNER JOIN finance.[Transaction] t ON t.Id = dr.TransactionId AND t.Deleted = 0
)
UPDATE  r
SET     Matches = c.Cnt,
        TransactionId = CASE WHEN c.Cnt = 1 THEN c.TransactionId END
FROM    #Reductions r
INNER JOIN (SELECT ActivityId, COUNT(*) AS Cnt, MIN(TransactionId) AS TransactionId
            FROM Candidates GROUP BY ActivityId) c ON c.ActivityId = r.ActivityId;

-- A journal claimed by more than one activity is ambiguous too
UPDATE  r
SET     Matches = 2, TransactionId = NULL
FROM    #Reductions r
WHERE   r.TransactionId IN (SELECT TransactionId FROM #Reductions
                            WHERE TransactionId IS NOT NULL
                            GROUP BY TransactionId HAVING COUNT(*) > 1)
  AND   r.ActionId <> 5;

-- ---------------------------------------------------------------------------
-- 4. Re-cost the matched journals (both lines carry the same amount)
-- ---------------------------------------------------------------------------
UPDATE  td
SET     Amount = r.NewCost,
        AmendUserId = @CurrentUserId,
        AmendDate = @Now
FROM    finance.TransactionDetail td
INNER JOIN #Reductions r ON td.TransactionId = r.TransactionId
WHERE   r.Matches = 1
  AND   td.Deleted = 0
  AND   td.Amount <> r.NewCost;

DECLARE @JournalsRecosted INT = @@ROWCOUNT;

-- ---------------------------------------------------------------------------
-- 5. Soft-delete the £0.01 purchase journals
-- ---------------------------------------------------------------------------
UPDATE  td
SET     Deleted = 1, AmendUserId = @CurrentUserId, AmendDate = @Now
FROM    finance.TransactionDetail td
INNER JOIN #Orders o ON td.TransactionId = o.TransactionId
WHERE   td.Deleted = 0;

DECLARE @PurchaseLinesDeleted INT = @@ROWCOUNT;

UPDATE  t
SET     Deleted = 1, AmendUserId = @CurrentUserId, AmendDate = @Now
FROM    finance.[Transaction] t
INNER JOIN #Orders o ON t.Id = o.TransactionId
WHERE   t.Deleted = 0;

-- ---------------------------------------------------------------------------
-- 6. Zero the batch costs and convert the ordersC:\DRJ_Development\GitHub\DRJTechnology\StockManagement\StockManagement.Database\StockManagement.Database.refactorlog
-- ---------------------------------------------------------------------------
UPDATE  ib
SET     UnitCost = 0, AmendUserId = @CurrentUserId, AmendDate = @Now
FROM    finance.InventoryBatch ib
INNER JOIN #Batches b ON ib.Id = b.InventoryBatchId;

DECLARE @BatchesZeroed INT = @@ROWCOUNT;

UPDATE  so
SET     IsSelfProduced = 1,
        ContactId = NULL,
        TotalCost = 0,
        TransactionId = NULL,
        AmendUserID = @CurrentUserId,
        AmendDate = @Now
FROM    dbo.StockOrder so
INNER JOIN #Orders o ON so.Id = o.StockOrderId;

DECLARE @OrdersConverted INT = @@ROWCOUNT;

-- ---------------------------------------------------------------------------
-- 7. Report
-- ---------------------------------------------------------------------------
INSERT INTO #ReconAfter
EXEC finance.Report_StockReconciliation @FromDate = '2000-01-01', @ToDate = '2099-12-31';

DECLARE @ReductionsFound INT = (SELECT COUNT(*) FROM #Reductions);
DECLARE @ReductionsUnmatched INT = (SELECT COUNT(*) FROM #Reductions WHERE Matches <> 1);

PRINT 'Orders converted:            ' + CAST(@OrdersConverted AS VARCHAR(10));
PRINT 'Purchase journal lines del.: ' + CAST(@PurchaseLinesDeleted AS VARCHAR(10));
PRINT 'Batches zeroed:              ' + CAST(@BatchesZeroed AS VARCHAR(10));
PRINT 'Reductions found:            ' + CAST(@ReductionsFound AS VARCHAR(10));
PRINT 'Journal lines re-costed:     ' + CAST(@JournalsRecosted AS VARCHAR(10));
PRINT 'Reductions NOT matched:      ' + CAST(@ReductionsUnmatched AS VARCHAR(10));

SELECT 'Orders converted' AS Result, o.StockOrderId, o.[Date], c.[Name] AS FormerSupplier, o.TransactionId AS DeletedTransactionId
FROM #Orders o LEFT JOIN dbo.Contact c ON o.ContactId = c.Id
ORDER BY o.[Date];

SELECT 'UNMATCHED - review by hand' AS Result, r.ActivityId, r.ActionId, r.ActivityDate,
       r.OldCost, r.NewCost, r.Matches AS CandidateJournals
FROM #Reductions r
WHERE r.Matches <> 1
ORDER BY r.ActivityDate;

SELECT 'Stock reconciliation (all history)' AS Result, b.[Description],
       b.Amount AS Before, a.Amount AS After
FROM #ReconBefore b
INNER JOIN #ReconAfter a ON a.SortOrder = b.SortOrder
ORDER BY b.SortOrder;

IF @DryRun = 1
BEGIN
    ROLLBACK TRANSACTION;
    PRINT 'DRY RUN - all changes rolled back. Set @DryRun = 0 to commit.';
END
ELSE
BEGIN
    COMMIT TRANSACTION;
    PRINT 'Committed.';
END
