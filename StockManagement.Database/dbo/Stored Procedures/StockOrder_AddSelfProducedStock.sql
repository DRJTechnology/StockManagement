-- =========================================================
-- Author:		Dave Brown
-- Create date: 03 Dec 2026
-- Description:	Add self-produced (nil-cost) stock to the stock room.
--				Stock made in-house from consumables that were expensed
--				when bought (e.g. prints from printer, ink and paper)
--				carries no purchase cost, so no journal is posted and
--				each line becomes an Active batch at UnitCost 0.
--				There is no separate receipt step: the stock is in hand.
-- =========================================================
CREATE PROCEDURE [dbo].[StockOrder_AddSelfProducedStock]
(
	@Success bit output,
	@StockOrderId int,
	@CurrentUserId int
)
AS
BEGIN

	SET NOCOUNT OFF
	DECLARE @Err int

	DECLARE @UpdateDate DATETIME,
			@StockDate DATE
	SET		@UpdateDate = GetDate()

	BEGIN TRY
		BEGIN TRANSACTION

		SELECT	@StockDate = [Date]
		FROM	dbo.StockOrder
		WHERE	Id = @StockOrderId
			AND Deleted = 0
			AND IsSelfProduced = 1
			AND PaymentRecorded = 0
			AND StockReceiptRecorded = 0

		IF @StockDate IS NULL
		BEGIN
			RAISERROR('Stock order is not an open self-produced order.', 16, 1)
		END

		DECLARE @Quantity INT,
				@StockOrderDetailId INT,
				@InventoryBatchId INT

		DECLARE StockDetailCursor CURSOR LOCAL FAST_FORWARD FOR
		SELECT	Id, Quantity
		FROM	dbo.StockOrderDetail
		WHERE	StockOrderId = @StockOrderId
			AND Deleted = 0

		OPEN StockDetailCursor
		FETCH NEXT FROM StockDetailCursor INTO @StockOrderDetailId, @Quantity
		WHILE @@FETCH_STATUS = 0
		BEGIN

			-- PurchaseDate drives FIFO ordering and the point-in-time stock
			-- valuation, so it is the date the stock was produced (the order date).
			INSERT INTO finance.InventoryBatch (InventoryBatchStatusId, ProductId, ProductTypeId, LocationId, InitialQuantity, QuantityRemaining, UnitCost, PurchaseDate, Deleted, CreateUserId, CreateDate, AmendUserId, AmendDate)
			SELECT	2 /* active */, ProductId, ProductTypeId, 1 /* stockroom */, Quantity, Quantity, 0 /* nil cost */, @StockDate, 0, @CurrentUserId, @UpdateDate, @CurrentUserId, @UpdateDate
			FROM	dbo.StockOrderDetail
			WHERE	Id = @StockOrderDetailId

			SET @InventoryBatchId = SCOPE_IDENTITY()

			UPDATE	finance.InventoryBatch
			SET		OriginalInventoryBatchId = @InventoryBatchId
			WHERE	Id = @InventoryBatchId

			-- Link the batch to the line's "Add new stock" activity
			INSERT INTO finance.InventoryBatchActivity (InventoryBatchId, ActivityId, Quantity, Deleted, CreateUserId, CreateDate, AmendUserId, AmendDate)
			SELECT @InventoryBatchId, Id, @Quantity, 0, @CurrentUserId, @UpdateDate, @CurrentUserId, @UpdateDate
			FROM dbo.Activity
			WHERE	ActionId = 1 -- Add new stock to
				AND StockOrderDetailId = @StockOrderDetailId
				AND Deleted = 0

			UPDATE	dbo.StockOrderDetail
			SET		InitialInventoryBatchId = @InventoryBatchId,
					AmendUserID = @CurrentUserId,
					AmendDate = @UpdateDate
			WHERE	Id = @StockOrderDetailId

			FETCH NEXT FROM StockDetailCursor INTO @StockOrderDetailId, @Quantity
		END
		CLOSE StockDetailCursor
		DEALLOCATE StockDetailCursor

		-- Both flags are set so every "locked once paid / received" rule
		-- applies to self-produced orders unchanged
		UPDATE	dbo.StockOrder
		SET		TotalCost = 0,
				PaymentRecorded = 1,
				StockReceiptRecorded = 1,
				AmendUserID = @CurrentUserId,
				AmendDate = @UpdateDate
		WHERE	Id = @StockOrderId

		COMMIT TRANSACTION

		SET @Success = 1
		SET @Err = 0
	END TRY
	BEGIN CATCH
		IF @@TRANCOUNT > 0
			ROLLBACK TRANSACTION

		INSERT INTO dbo.ErrorLog
		(ErrorDate,	ProcedureName, ErrorNumber, ErrorSeverity, ErrorState, ErrorLine, ErrorMessage, UserId)
		VALUES (GETDATE(), ERROR_PROCEDURE(), ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(), ERROR_LINE(), ERROR_MESSAGE(), @CurrentUserId);

		SET @Success = 0
		SET @Err = ERROR_NUMBER()
	END CATCH

	RETURN @Err
END
