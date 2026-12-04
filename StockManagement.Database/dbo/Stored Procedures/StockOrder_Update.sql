-- =========================================================
-- Author:		Dave Brown
-- Create date: 02 Jul 2025
-- Description:	Update Stock Order
-- =========================================================
-- 03 Dec 2026 - Dave Brown - IsSelfProduced added; it cannot change once
--                            payment (or nil-cost stock) has been recorded
-- =========================================================
CREATE PROCEDURE [dbo].[StockOrder_Update]
(
	@Success bit output,
	@Id int,
	@Date datetime,
	@ContactId int = NULL,
	@IsSelfProduced bit = 0,
	@Deleted bit,
	@CurrentUserId int
)
AS
BEGIN

	SET NOCOUNT OFF
	DECLARE @Err int
	SET @Success = 0

	DECLARE @UpdateDate			DATETIME
	SET @UpdateDate = GetDate()

	BEGIN TRY
		BEGIN TRANSACTION

		-- The self-produced flag decides how the stock is costed, so it is
		-- fixed once the order has been paid for / added to stock
		IF EXISTS (SELECT 1 FROM [StockOrder]
				   WHERE [Id] = @Id
					 AND [PaymentRecorded] = 1
					 AND [IsSelfProduced] <> @IsSelfProduced)
		BEGIN
			RAISERROR('The self-produced flag cannot be changed after the stock has been paid for or added.', 16, 1)
		END

		-- Self-produced stock has no supplier
		IF @IsSelfProduced = 1
			SET @ContactId = NULL

		-- Update the stock order
		UPDATE [StockOrder]
		SET
			[Date] = @Date,
			[ContactId] = @ContactId,
			[IsSelfProduced] = @IsSelfProduced,
			[Deleted] = @Deleted,
			[AmendUserID] = @CurrentUserId,
			[AmendDate] = @UpdateDate
		WHERE	[Id] = @Id
			AND [Deleted] = 0


		-- Update affected activity records
		UPDATE a
		SET
			[ActivityDate] = @Date,
			--[LocationId] = location will be stock room
			[AmendUserID] = @CurrentUserId,
			[AmendDate] = @UpdateDate
		FROM [Activity] a
		INNER JOIN [StockOrderDetail] srd ON a.StockOrderDetailId = srd.Id
		WHERE	a.Deleted = 0
			AND srd.StockOrderId = @Id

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