-- Release-Stage: Post
-- Add new setting
INSERT INTO dbo.setting (Id, SettingName, SettingValue, Deleted, AmendUserID, AmendDate)
VALUES (6, 'Ownder''s name', 'Jo', 0, 0, GETDATE())
