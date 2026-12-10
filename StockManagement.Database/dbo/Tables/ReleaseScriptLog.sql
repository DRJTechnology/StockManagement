-- Records which one-off release scripts (Scripts/Vx.y.z/*.sql) have been applied to this
-- database. Written only by PowerShell/Test-DatabaseUpdates.ps1, which also creates this
-- table itself (same definition) if it is missing, because Pre-stage scripts run before
-- the DACPAC is published.
CREATE TABLE [dbo].[ReleaseScriptLog] (
    [Id]          INT            IDENTITY (1, 1) NOT NULL,
    [Version]     NVARCHAR (20)  NOT NULL,
    [ScriptName]  NVARCHAR (260) NOT NULL,
    [Checksum]    CHAR (64)      NOT NULL,
    [Baselined]   BIT            CONSTRAINT [DF_ReleaseScriptLog_Baselined] DEFAULT ((0)) NOT NULL,
    [AppliedDate] DATETIME       CONSTRAINT [DF_ReleaseScriptLog_AppliedDate] DEFAULT (getdate()) NOT NULL,
    [AppliedBy]   NVARCHAR (128) CONSTRAINT [DF_ReleaseScriptLog_AppliedBy] DEFAULT (suser_sname()) NOT NULL,
    CONSTRAINT [PK_ReleaseScriptLog] PRIMARY KEY CLUSTERED ([Id] ASC),
    CONSTRAINT [UQ_ReleaseScriptLog_Version_ScriptName] UNIQUE NONCLUSTERED ([Version] ASC, [ScriptName] ASC)
);
