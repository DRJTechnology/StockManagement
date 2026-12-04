Release scripts - full guide: Documents\Technical\Release.md

Allow scripts for this PowerShell session only:

	Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass

First time on this PC: copy release.config.example.json to release.config.json and fill it in.

Check what a release would do (changes nothing):

	.\Release-StockManagement.ps1 -Environment Test -CheckOnly

Release (bump "Version" in StockManagement\StockManagement\appsettings.json first):

	.\Release-StockManagement.ps1 -Environment Test
	.\Release-StockManagement.ps1 -Environment Production      (connect the VPN first)

Retry a deploy whose image was already pushed (no rebuild):

	.\Release-StockManagement.ps1 -Environment Test -DeployOnly

Database only:

	.\Test-DatabaseUpdates.ps1 -Environment Test -ReportOnly
	.\Test-DatabaseUpdates.ps1 -Environment Test
	.\Test-DatabaseUpdates.ps1 -Environment Test -Baseline -BaselineVersion 2.4.0   (once per database)

Logs are written to deploy-logs\ at the repository root.
