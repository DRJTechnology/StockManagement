<#
.SYNOPSIS
    Checks whether a StockManagement database needs updating, and optionally applies the updates.

.DESCRIPTION
    Two kinds of update are checked:
      * Schema drift  - differences between the DACPAC built from StockManagement.Database and the
                        target database (sqlpackage DeployReport).
      * Release scripts - StockManagement.Database/Scripts/Vx.y.z/*.sql not yet recorded in
                        dbo.ReleaseScriptLog.

    When updates are pending (and -ReportOnly is not set) it offers to apply them, in order:
    backup -> Pre scripts -> publish DACPAC -> Post scripts -> re-check.

    Release scripts declare when they run with a header comment:
        -- Release-Stage: Pre        (before the DACPAC is published)
        -- Release-Stage: Post       (after the DACPAC is published)
        -- Release-Mode: Manual      (optional: you run it by hand, e.g. it has a dry-run switch;
                                      the tool pauses, then records it once you confirm)

    Returns $true when the database is (now) up to date, $false otherwise.

.EXAMPLE
    .\Test-DatabaseUpdates.ps1 -Environment Test -ReportOnly
.EXAMPLE
    .\Test-DatabaseUpdates.ps1 -Environment Production
.EXAMPLE
    # One-off per database: record every script up to and including 2.4.0 as already applied.
    .\Test-DatabaseUpdates.ps1 -Environment Test -Baseline -BaselineVersion 2.4.0
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Test', 'Production')][string]$Environment,
    [switch]$ReportOnly,
    [switch]$Baseline,
    [string]$BaselineVersion,
    [switch]$ResetCredential,
    [switch]$NoTranscript
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseCommon.psm1') -Force -DisableNameChecking

$RepoRoot = Get-RepoRoot
$DatabaseProject = Join-Path $RepoRoot 'StockManagement.Database\StockManagement.Database.sqlproj'
$ScriptsFolder = Join-Path $RepoRoot 'StockManagement.Database\Scripts'

# Same definition as StockManagement.Database/dbo/Tables/ReleaseScriptLog.sql. Created here too
# because Pre scripts run (and are logged) before the DACPAC is published.
$EnsureLogTableSql = @'
IF OBJECT_ID(N'dbo.ReleaseScriptLog', N'U') IS NULL
BEGIN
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
    PRINT 'Created dbo.ReleaseScriptLog';
END
'@

# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------

function Get-MsBuildPath {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) {
        throw 'Visual Studio not found (vswhere.exe missing). The SSDT .sqlproj needs Visual Studio with the "Data storage and processing" workload to build.'
    }
    $msbuild = & $vswhere -latest -prerelease -products * -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\MSBuild.exe' | Select-Object -First 1
    if (-not $msbuild) { throw 'MSBuild not found via vswhere.' }
    $msbuild
}

function Get-SqlPackagePath {
    param($Config)
    $candidates = @()
    if ($Config.SqlPackagePath) { $candidates += $Config.SqlPackagePath }
    $cmd = Get-Command sqlpackage -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $candidates += (Join-Path $env:USERPROFILE '.dotnet\tools\sqlpackage.exe'), 'C:\sqlpackage\sqlpackage.exe'
    foreach ($c in $candidates) { if ($c -and (Test-Path $c)) { return $c } }
    throw "sqlpackage not found. Install it with 'dotnet tool install -g microsoft.sqlpackage', or set SqlPackagePath in release.config.json."
}

function Build-Dacpac {
    $msbuild = Get-MsBuildPath
    Write-Info "Building $(Split-Path $DatabaseProject -Leaf) ..."
    $output = Invoke-Native $msbuild @($DatabaseProject, '/p:Configuration=Release', '/nologo', '/verbosity:minimal')
    if ($LASTEXITCODE -ne 0) {
        $output | Out-Host
        throw 'DACPAC build failed.'
    }
    $dacpac = Join-Path (Split-Path $DatabaseProject -Parent) 'bin\Release\StockManagement.Database.dacpac'
    if (-not (Test-Path $dacpac)) { throw "Build succeeded but $dacpac was not produced." }
    Write-Ok "DACPAC built: $dacpac"
    $dacpac
}

# ---------------------------------------------------------------------------
# Schema drift
# ---------------------------------------------------------------------------

function Get-SchemaDrift {
    param([string]$SqlPackage, [string]$Dacpac, [string[]]$TargetArgs, [string]$FilePrefix)
    $reportPath = "$FilePrefix-deployreport.xml"
    $scriptPath = "$FilePrefix-schema.sql"

    $out = Invoke-Native $SqlPackage (@('/Action:DeployReport', "/SourceFile:$Dacpac") + $TargetArgs + @("/OutputPath:$reportPath", '/OverwriteFiles:true'))
    if ($LASTEXITCODE -ne 0) { $out | Out-Host; throw 'sqlpackage DeployReport failed.' }

    $operations = @()
    $alerts = @()
    [xml]$report = Get-Content $reportPath -Raw
    if ($report.DeploymentReport.Operations) {
        foreach ($op in $report.DeploymentReport.Operations.Operation) {
            foreach ($item in $op.Item) {
                $operations += [pscustomobject]@{ Operation = $op.Name; Type = $item.Type; Object = $item.Value }
            }
        }
    }
    if ($report.DeploymentReport.Alerts) {
        foreach ($alert in $report.DeploymentReport.Alerts.Alert) {
            foreach ($issue in $alert.Issue) {
                $alerts += [pscustomobject]@{ Alert = $alert.Name; Detail = $issue.Value }
            }
        }
    }

    if ($operations.Count -gt 0) {
        # Keep the exact script sqlpackage would run, for review.
        $out = Invoke-Native $SqlPackage (@('/Action:Script', "/SourceFile:$Dacpac") + $TargetArgs + @("/OutputPath:$scriptPath", '/OverwriteFiles:true'))
        if ($LASTEXITCODE -ne 0) { $out | Out-Host; Write-Warn 'Could not generate the deployment script (report is still valid).'; $scriptPath = $null }
    }
    else { $scriptPath = $null }

    [pscustomobject]@{ Operations = $operations; Alerts = $alerts; ReportPath = $reportPath; ScriptPath = $scriptPath }
}

function Publish-Dacpac {
    param([string]$SqlPackage, [string]$Dacpac, [string[]]$TargetArgs)
    Invoke-Native $SqlPackage (@('/Action:Publish', "/SourceFile:$Dacpac") + $TargetArgs + @('/p:BlockOnPossibleDataLoss=true')) | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'sqlpackage Publish failed (if it reported possible data loss, a Pre script is needed to migrate that data first).' }
}

# ---------------------------------------------------------------------------
# Release scripts
# ---------------------------------------------------------------------------

function Get-ReleaseScripts {
    $folders = Get-ChildItem $ScriptsFolder -Directory |
        Where-Object { $_.Name -match '^V\d+\.\d+\.\d+$' } |
        Sort-Object { [version]$_.Name.Substring(1) }
    foreach ($folder in $folders) {
        foreach ($file in (Get-ChildItem $folder.FullName -Filter '*.sql' -File | Sort-Object Name)) {
            $head = Get-Content $file.FullName -TotalCount 40 -Encoding UTF8
            $stage = $null
            $manual = $false
            foreach ($line in $head) {
                if ($line -match '^\s*--\s*Release-Stage:\s*(Pre|Post)\b') { $stage = (Get-Culture).TextInfo.ToTitleCase($Matches[1].ToLowerInvariant()) }
                if ($line -match '^\s*--\s*Release-Mode:\s*Manual\b') { $manual = $true }
            }
            [pscustomobject]@{
                Version  = $folder.Name.Substring(1)
                Name     = $file.Name
                Path     = $file.FullName
                Stage    = $stage
                Manual   = $manual
                Checksum = (Get-FileHash $file.FullName -Algorithm SHA256).Hash
            }
        }
    }
}

function Get-AppliedScripts {
    # Returns $null when the tracking table does not exist yet.
    param([string]$ConnectionString)
    $exists = Get-SqlRows $ConnectionString "SELECT CASE WHEN OBJECT_ID(N'dbo.ReleaseScriptLog', N'U') IS NULL THEN 0 ELSE 1 END AS TableExists"
    if ($exists[0].TableExists -eq 0) { return $null }
    $rows = Get-SqlRows $ConnectionString 'SELECT Version, ScriptName, Checksum FROM dbo.ReleaseScriptLog'
    $map = @{}
    foreach ($r in $rows) { $map["$($r.Version)|$($r.ScriptName)"] = $r.Checksum.Trim() }
    , $map
}

function Add-ReleaseScriptLog {
    param([string]$ConnectionString, $Script, [switch]$Baselined)
    $conn = New-Object System.Data.SqlClient.SqlConnection $ConnectionString
    try {
        $conn.Open()
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = 'INSERT INTO dbo.ReleaseScriptLog (Version, ScriptName, Checksum, Baselined) VALUES (@Version, @ScriptName, @Checksum, @Baselined)'
        [void]$cmd.Parameters.AddWithValue('@Version', $Script.Version)
        [void]$cmd.Parameters.AddWithValue('@ScriptName', $Script.Name)
        [void]$cmd.Parameters.AddWithValue('@Checksum', $Script.Checksum)
        [void]$cmd.Parameters.AddWithValue('@Baselined', [bool]$Baselined)
        [void]$cmd.ExecuteNonQuery()
    }
    finally { $conn.Close() }
}

function Invoke-ReleaseScript {
    param([string]$ConnectionString, $Script)
    $label = "V$($Script.Version)\$($Script.Name)"
    if ($Script.Manual) {
        Write-Host ''
        Write-Warn "$label is a MANUAL script. Run it yourself now (e.g. in SSMS against $($Config.SqlServer) / $($Config.SqlDatabase)):"
        Write-Info $Script.Path
        $choice = Read-Option '  [a] it has been applied - record it   [s] stop here' @('a', 's')
        if ($choice -eq 's') { throw "Stopped at manual script $label." }
        Add-ReleaseScriptLog $ConnectionString $Script
        Write-Ok "Recorded $label"
        return
    }
    Write-Info "Running $label ..."
    $sql = Get-Content $Script.Path -Raw -Encoding UTF8
    Invoke-SqlText -ConnectionString $ConnectionString -Sql $sql -ShowResults
    Add-ReleaseScriptLog $ConnectionString $Script
    Write-Ok "Applied and recorded $label"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$logPath = $null
$backupDone = $false
if (-not $NoTranscript) { $logPath = Start-ReleaseLog "dbcheck-$($Environment.ToLowerInvariant())" }

try {
    $Config = Get-ReleaseConfig $Environment
    $version = Get-AppVersion
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $filePrefix = Join-Path (Get-LogFolder) ("{0}-{1}" -f $Environment.ToLowerInvariant(), $stamp)

    Write-Step "Database check: $Environment ($($Config.SqlServer) / $($Config.SqlDatabase))"
    Assert-Reachable $Config -Sql
    $cred = Get-ReleaseSqlCredential $Config -Reset:$ResetCredential
    $cs = New-SqlConnectionString $Config $cred
    $info = Get-SqlRows $cs 'SELECT DB_NAME() AS DatabaseName, CAST(SERVERPROPERTY(''ProductVersion'') AS NVARCHAR(50)) AS ProductVersion'
    Write-Ok "Connected to $($info[0].DatabaseName) (SQL Server $($info[0].ProductVersion))"

    $scripts = @(Get-ReleaseScripts)

    # -------------------------------------------------------------- baseline
    if ($Baseline) {
        if ($BaselineVersion -notmatch '^\d+\.\d+\.\d+$') { throw '-Baseline needs -BaselineVersion x.y.z (the last version whose scripts are already applied to this database).' }
        Invoke-SqlText $cs $EnsureLogTableSql
        $applied = Get-AppliedScripts $cs
        $toMark = @($scripts | Where-Object { [version]$_.Version -le [version]$BaselineVersion -and -not $applied.ContainsKey("$($_.Version)|$($_.Name)") })
        if ($toMark.Count -eq 0) { Write-Ok 'Nothing to baseline.'; return $true }
        Write-Step "Scripts to record as already applied on $Environment"
        $toMark | ForEach-Object { Write-Info "V$($_.Version)\$($_.Name)" }
        if (-not (Confirm-Choice "Record these $($toMark.Count) script(s) as applied WITHOUT running them?")) { return $false }
        foreach ($s in $toMark) { Add-ReleaseScriptLog $cs $s -Baselined }
        Write-Ok "Baselined $($toMark.Count) script(s)."
        return $true
    }

    # -------------------------------------------------------------- release scripts
    Write-Step 'Release scripts'
    $applied = Get-AppliedScripts $cs
    if ($null -eq $applied) {
        Write-Warn 'dbo.ReleaseScriptLog does not exist on this database, so nothing is recorded as applied.'
        Write-Info 'Baseline it once, giving the last version whose scripts have already been run here:'
        Write-Info "  .\Test-DatabaseUpdates.ps1 -Environment $Environment -Baseline -BaselineVersion <x.y.z>"
        return $false
    }
    $pending = @($scripts | Where-Object { -not $applied.ContainsKey("$($_.Version)|$($_.Name)") })
    foreach ($s in $scripts) {
        $key = "$($s.Version)|$($s.Name)"
        if ($applied.ContainsKey($key) -and $applied[$key] -ne $s.Checksum) {
            Write-Warn "V$($s.Version)\$($s.Name) has changed since it was applied (checksum differs). It is NOT re-run."
        }
    }
    if ($pending.Count -eq 0) { Write-Ok 'All release scripts applied.' }
    else {
        foreach ($s in $pending) {
            $stage = if ($s.Stage) { $s.Stage } else { 'no Release-Stage header' }
            $mode = if ($s.Manual) { ', manual' } else { '' }
            Write-Warn ("Pending: V{0}\{1}  ({2}{3})" -f $s.Version, $s.Name, $stage, $mode)
        }
    }

    # -------------------------------------------------------------- schema drift
    Write-Step 'Schema (DACPAC vs database)'
    $sqlPackage = Get-SqlPackagePath $Config
    $dacpac = Build-Dacpac
    $targetArgs = Get-SqlPackageTargetArgs $Config $cred
    $drift = Get-SchemaDrift $sqlPackage $dacpac $targetArgs $filePrefix
    if ($drift.Operations.Count -eq 0) { Write-Ok 'Schema matches the DACPAC.' }
    else {
        Write-Warn "$($drift.Operations.Count) schema change(s) to publish:"
        if ($drift.Operations.Count -le 30) { $drift.Operations | Format-Table -AutoSize | Out-Host }
        else {
            $drift.Operations | Group-Object Operation, Type | Sort-Object Name |
                Select-Object Count, @{ n = 'Operation, Type'; e = { $_.Name } } | Format-Table -AutoSize | Out-Host
            Write-Info "Full list: $($drift.ReportPath)"
        }
        if ($drift.ScriptPath) { Write-Info "Deployment script for review: $($drift.ScriptPath)" }
    }
    foreach ($a in $drift.Alerts) { Write-Warn "$($a.Alert): $($a.Detail)" }

    if ($pending.Count -eq 0 -and $drift.Operations.Count -eq 0) {
        Write-Ok "$Environment database is up to date."
        return $true
    }
    if ($ReportOnly) {
        Write-Warn "$Environment database needs updating (report only - nothing changed)."
        return $false
    }

    # -------------------------------------------------------------- plan the apply
    foreach ($s in ($pending | Where-Object { -not $_.Stage })) {
        Write-Warn "V$($s.Version)\$($s.Name) has no '-- Release-Stage: Pre|Post' header."
        $choice = Read-Option '  Run it [p]re-DACPAC, p[o]st-DACPAC, [m]ark as already applied, or [x] abort' @('p', 'o', 'm', 'x')
        switch ($choice) {
            'p' { $s.Stage = 'Pre' }
            'o' { $s.Stage = 'Post' }
            'm' { $s.Stage = 'Mark' }
            'x' { return $false }
        }
    }
    $pre = @($pending | Where-Object { $_.Stage -eq 'Pre' })
    $post = @($pending | Where-Object { $_.Stage -eq 'Post' })
    $mark = @($pending | Where-Object { $_.Stage -eq 'Mark' })
    $publish = ($drift.Operations.Count -gt 0 -or $pre.Count -gt 0)

    $backupFile = '{0}/{1}-{2}-v{3}-{4}.bak' -f $Config.BackupPath, $Config.SqlDatabase, $Environment.ToLowerInvariant(), $version, $stamp
    Write-Step "Update plan for $Environment"
    Write-Info "1. Back up $($Config.SqlDatabase) to $backupFile (on the SQL Server host)"
    $n = 2
    foreach ($s in $mark) { Write-Info "$n. Record V$($s.Version)\$($s.Name) as applied (not run)"; $n++ }
    foreach ($s in $pre)  { Write-Info ("{0}. Pre:  V{1}\{2}{3}" -f $n, $s.Version, $s.Name, $(if ($s.Manual) { '  (manual)' } else { '' })); $n++ }
    if ($publish) { Write-Info "$n. Publish the DACPAC"; $n++ }
    foreach ($s in $post) { Write-Info ("{0}. Post: V{1}\{2}{3}" -f $n, $s.Version, $s.Name, $(if ($s.Manual) { '  (manual)' } else { '' })); $n++ }
    if (-not (Confirm-Choice "Apply these updates to $Environment now?")) {
        Write-Warn 'Database not updated.'
        return $false
    }

    # -------------------------------------------------------------- apply
    Write-Step 'Backup'
    $backupSql = "BACKUP DATABASE [{0}] TO DISK = N'{1}' WITH COPY_ONLY, INIT, STATS = 25" -f $Config.SqlDatabase.Replace(']', ']]'), $backupFile.Replace("'", "''")
    Invoke-SqlText $cs $backupSql
    $backupDone = $true
    Write-Ok "Backup written to $backupFile"

    Invoke-SqlText $cs $EnsureLogTableSql
    foreach ($s in $mark) { Add-ReleaseScriptLog $cs $s; Write-Ok "Recorded V$($s.Version)\$($s.Name)" }

    if ($pre.Count -gt 0) { Write-Step 'Pre-DACPAC scripts'; foreach ($s in $pre) { Invoke-ReleaseScript $cs $s } }
    if ($publish) {
        Write-Step 'Publish DACPAC'
        Publish-Dacpac $sqlPackage $dacpac $targetArgs
        Write-Ok 'DACPAC published.'
    }
    if ($post.Count -gt 0) { Write-Step 'Post-DACPAC scripts'; foreach ($s in $post) { Invoke-ReleaseScript $cs $s } }

    Write-Step 'Re-check'
    $after = Get-SchemaDrift $sqlPackage $dacpac $targetArgs "$filePrefix-after"
    if ($after.Operations.Count -gt 0) {
        Write-Warn "Schema still differs from the DACPAC after publishing ($($after.Operations.Count) change(s)) - see $($after.ReportPath)."
        return $false
    }
    Write-Ok "$Environment database is up to date."
    return $true
}
catch {
    Write-Host ''
    Write-Host "Database update failed: $($_.Exception.Message)" -ForegroundColor Red
    if ($backupDone) { Write-Host "A backup was taken before any change: $backupFile" -ForegroundColor Yellow }
    return $false
}
finally {
    if ($logPath) { Stop-Transcript | Out-Null; Write-Host "Log: $logPath" }
}
