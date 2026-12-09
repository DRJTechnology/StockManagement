-- =========================================================
-- Author:		Dave Brown
-- Create date: 09 Dec 2026
-- Description:	Create an event sale in one step: a stock
--				sale from the Stock Room (Location 1) with its
--				lines, confirmed (stock removed, cost of sales
--				posted) and paid (income posted) on @Date.
--				The whole sale rolls back on any failure,
--				e.g. not enough stock.
-- =========================================================
CREATE PROCEDURE [dbo].[StockSale_CreateEventSale]
(
	@Success bit output,
	@Id int output,
	@Date date,
	@ContactId int, -- Customer (the event)
	@TotalPrice money,
	@Description nvarchar(512),
	@Lines finance.StockSaleConfirmTableType READONLY, -- StockSaleDetailId is ignored
	@CurrentUserId int
)
AS
BEGIN

	SET NOCOUNT OFF
	DECLARE @Err int

	DECLARE @UpdateDate DATETIME = GetDate(),
			@LocationId INT = 1, -- Stock Room
			@StockSaleDetailId INT,
			@ActivityId INT,
			@CostRemoved MONEY,
			@TransactionDetailId INT,
			@TransactionId INT,
			@IncomeTransactionDetailId INT,
			@TransactionSuccess BIT,
			@ProductId INT,
			@ProductTypeId INT,
			@Quantity INT,
			@UnitPrice MONEY

	BEGIN TRY
		IF NOT EXISTS (SELECT 1 FROM @Lines WHERE Quantity > 0)
			RAISERROR('An event sale needs at least one line.', 16, 1)

		BEGIN TRANSACTION

		INSERT INTO dbo.[StockSale] ([Date], [LocationId], [ContactId], [SaleConfirmed], [PaymentReceived], [TotalPrice], [Deleted], [AmendUserID], [AmendDate])
		VALUES (@Date, @LocationId, @ContactId, 1, 0, @TotalPrice, 0, @CurrentUserId, @UpdateDate)

		SELECT @Id = SCOPE_IDENTITY()

		DECLARE EventSaleCursor CURSOR LOCAL FAST_FORWARD FOR
		SELECT	ProductId, ProductTypeId, Quantity, UnitPrice
		FROM	@Lines
		WHERE	Quantity > 0

		OPEN EventSaleCursor
		FETCH NEXT FROM EventSaleCursor INTO @ProductId, @ProductTypeId, @Quantity, @UnitPrice
		WHILE @@FETCH_STATUS = 0
		BEGIN

			INSERT INTO dbo.[StockSaleDetail] ([StockSaleId], [ProductId], [ProductTypeId], [Quantity], [UnitPrice], [Deleted], [AmendUserID], [AmendDate])
			VALUES (@Id, @ProductId, @ProductTypeId, @Quantity, @UnitPrice, 0, @CurrentUserId, @UpdateDate)

			SELECT @StockSaleDetailId = SCOPE_IDENTITY()

			INSERT INTO dbo.[Activity] ([ActivityDate], [ActionId], [ProductId], [ProductTypeId], [LocationId], [Quantity], [StockSaleDetailId], [Deleted], [AmendUserID], [AmendDate])
			VALUES (@Date, 5 /* Sale from */, @ProductId, @ProductTypeId, @LocationId, @Quantity, @StockSaleDetailId, 0, @CurrentUserId, @UpdateDate)

			SELECT @ActivityId = SCOPE_IDENTITY()

			-- Remove stock (FIFO) from the Stock Room
			EXEC	[finance].[InventoryBatch_ReduceQuantity]
						@ProductId = @ProductId,
						@ProductTypeId = @ProductTypeId,
						@LocationId = @LocationId,
						@Quantity = @Quantity,
						@ActivityId = @ActivityId,
						@CurrentUserId = @CurrentUserId,
						@CostRemoved = @CostRemoved OUTPUT

			-- Cost of goods sold
			EXEC	[finance].[Transaction_Create]
						@Success = @TransactionSuccess OUTPUT,
						@TransactionDetailId = @TransactionDetailId OUTPUT,
						@TransactionTypeId = 4, -- Sale
						@DebitAccountId = 9, -- Cost of Goods Sold
						@CreditAccountId = 6, -- Inventory
						@Date = @Date,
						@Description = N'Sale of stock',
						@Amount = @CostRemoved,
						@ContactId = @ContactId,
						@CurrentUserId = @CurrentUserId

			IF ISNULL(@TransactionSuccess, 0) = 0
				RAISERROR('Cost of sales transaction creation failed.', 16, 1)

			UPDATE	dbo.StockSaleDetail
			SET		TransactionDetailId = @TransactionDetailId
			WHERE	Id = @StockSaleDetailId

			FETCH NEXT FROM EventSaleCursor INTO @ProductId, @ProductTypeId, @Quantity, @UnitPrice
		END
		CLOSE EventSaleCursor
		DEALLOCATE EventSaleCursor

		-- Payment received on the sale date
		EXEC [finance].[Transaction_CreateExpenseIncome]
			@Success = @TransactionSuccess OUTPUT,
			@TransactionDetailId = @IncomeTransactionDetailId OUTPUT,
			@TransactionId = @TransactionId OUTPUT,
			@TransactionTypeId = 3, -- Income
			@AccountId = 110, -- Sales - Art
			@Date = @Date,
			@Description = @Description,
			@Amount = @TotalPrice,
			@ContactId = @ContactId,
			@CurrentUserId = @CurrentUserId

		IF ISNULL(@TransactionSuccess, 0) = 0
			RAISERROR('Income transaction creation failed.', 16, 1)

		UPDATE	dbo.StockSale
		SET		TransactionId = @TransactionId,
				PaymentReceived = 1
		WHERE	Id = @Id

		COMMIT TRANSACTION

		SET @Success = 1
		SET @Err = 0
	END TRY
	BEGIN CATCH
		IF @@TRANCOUNT > 0
			ROLLBACK TRANSACTION

		INSERT INTO dbo.ErrorLog (ErrorDate, ProcedureName, ErrorNumber, ErrorSeverity, ErrorState, ErrorLine, ErrorMessage, UserId)
		VALUES (GETDATE(), ERROR_PROCEDURE(), ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(), ERROR_LINE(), ERROR_MESSAGE(), @CurrentUserId);

		SET @Id = 0
		SET @Success = 0
		SET @Err = ERROR_NUMBER()
	END CATCH

	RETURN @Err
END
