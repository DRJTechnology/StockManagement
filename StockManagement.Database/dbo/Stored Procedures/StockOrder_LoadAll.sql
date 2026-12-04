-- =========================================================
-- Author:		Dave Brown
-- Create date: 08 Jul 2025
-- Description:	Get Stock Orders
-- =========================================================
CREATE PROCEDURE [dbo].[StockOrder_LoadAll]
AS
BEGIN
	SET NOCOUNT ON
	DECLARE @Err int

	SELECT
		so.[Id],
		so.[Date],
		so.[ContactId],
		ISNULL(c.[Name], 'Self-produced') AS ContactName,
		so.[IsSelfProduced],
		so.TotalCost,
		so.[PaymentRecorded],
		so.[StockReceiptRecorded],
		so.[Deleted],
		so.[AmendUserID],
		so.[AmendDate]
	FROM [StockOrder] so
	LEFT OUTER JOIN [Contact] c ON so.ContactId = c.Id -- NULL for self-produced stock
	WHERE
		so.[Deleted] <> 1
	ORDER BY
		so.[Date] DESC

	SET @Err = @@Error

	RETURN @Err
END