# Shared helpers for Release-StockManagement.ps1 and Test-DatabaseUpdates.ps1.
# Windows PowerShell 5.1 compatible. Keep this file ASCII-only: 5.1 reads BOM-less files as ANSI.

$script:RepoRoot = Split-Path $PSScriptRoot -Parent

function Get-RepoRoot { $script:RepoRoot }

function Get-LogFolder {
    $folder = Join-Path $script:RepoRoot 'deploy-logs'
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Path $folder | Out-Null }
    $folder
}

function Start-ReleaseLog {
    param([string]$Name)
    $folder = Get-LogFolder
    $path = Join-Path $folder ("{0}-{1}.txt" -f $Name, (Get-Date -Format 'yyyy-MM-dd-HHmmss'))
    Start-Transcript -Path $path | Out-Null
    # Keep the latest 10 logs of this kind.
    Get-ChildItem -Path $folder -Filter "$Name-*.txt" |
        Sort-Object LastWriteTime -Descending |
        Select-Object -Skip 10 |
        Remove-Item -Force
    $path
}

function Invoke-Native {
    # Runs a native program and returns its stdout+stderr as strings; exit code in $LASTEXITCODE.
    # Windows PowerShell 5.1 turns stderr lines into errors under 2>&1, which with
    # $ErrorActionPreference = 'Stop' would abort the script on the first warning.
    param([string]$FilePath, [string[]]$Arguments)
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
    }
    finally { $ErrorActionPreference = $saved }
}

function Write-Step {
    param([string]$Text)
    Write-Host ''
    Write-Host "=== $Text ===" -ForegroundColor Cyan
}

function Write-Ok   { param([string]$Text) Write-Host "  [OK]   $Text" -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host "  [WARN] $Text" -ForegroundColor Yellow }
function Write-Info { param([string]$Text) Write-Host "         $Text" }

function Confirm-Choice {
    param([string]$Question)
    do {
        $answer = (Read-Host "$Question (y/n)").Trim().ToLowerInvariant()
    } while ($answer -ne 'y' -and $answer -ne 'n')
    $answer -eq 'y'
}

function Read-Option {
    # Read-Option 'Run it [P]re, P[o]st, ...' @('p','o','a','x') -> returns the chosen letter.
    param([string]$Prompt, [string[]]$Options)
    do {
        $answer = (Read-Host $Prompt).Trim().ToLowerInvariant()
    } while ($Options -notcontains $answer)
    $answer
}

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

function Get-ReleaseConfig {
    param([Parameter(Mandatory)][string]$Environment)

    $path = Join-Path $PSScriptRoot 'release.config.json'
    if (-not (Test-Path $path)) {
        throw "Missing $path. Copy release.config.example.json to release.config.json and fill it in (see Documents/Technical/Release.md)."
    }
    $config = Get-Content $path -Raw | ConvertFrom-Json
    $envConfig = $config.Environments.$Environment
    if ($null -eq $envConfig) { throw "release.config.json has no Environments.$Environment section." }

    $required = 'Host', 'SshUser', 'DeployPath', 'AppServiceName', 'AppUrl', 'SqlServer', 'SqlDatabase', 'SqlUser', 'BackupPath', 'ExpectedBranch'
    $missing = @($required | Where-Object { -not $envConfig.$_ })
    if ($missing.Count -gt 0) {
        throw "release.config.json, Environments.${Environment}: fill in $($missing -join ', ')."
    }
    if (-not $config.Image) { throw 'release.config.json: fill in Image (e.g. ghcr.io/drjtechnology/stockmanagement).' }

    [pscustomobject]@{
        Name           = $Environment
        Image          = $config.Image.ToLowerInvariant()   # ghcr.io requires lower case
        SqlPackagePath = $config.SqlPackagePath
        Host           = $envConfig.Host
        SshUser        = $envConfig.SshUser
        DeployPath     = $envConfig.DeployPath.TrimEnd('/')
        AppServiceName = $envConfig.AppServiceName
        AppUrl         = $envConfig.AppUrl
        SqlServer      = $envConfig.SqlServer
        SqlDatabase    = $envConfig.SqlDatabase
        SqlUser        = $envConfig.SqlUser
        BackupPath     = $envConfig.BackupPath.TrimEnd('/')
        RequireVpn     = [bool]$envConfig.RequireVpn
        ExpectedBranch = $envConfig.ExpectedBranch
    }
}

function Get-AppVersion {
    $path = Join-Path $script:RepoRoot 'StockManagement\StockManagement\appsettings.json'
    $version = (Get-Content $path -Raw | ConvertFrom-Json).Version
    if (-not $version -or $version -notmatch '^\d+\.\d+\.\d+$') {
        throw "Version '$version' in $path is not in x.y.z form."
    }
    $version
}

# ---------------------------------------------------------------------------
# Connectivity
# ---------------------------------------------------------------------------

function Get-SqlEndpoint {
    param($Config)
    $parts = $Config.SqlServer -split ','
    $port = 1433
    if ($parts.Count -gt 1) { $port = [int]$parts[1].Trim() }
    [pscustomobject]@{ Host = $parts[0].Trim(); Port = $port }
}

function Test-TcpPort {
    param([string]$HostName, [int]$Port, [int]$TimeoutMs = 3000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($async)
        $true
    }
    catch { $false }
    finally { $client.Close() }
}

function Assert-Reachable {
    # Checks SSH (optional) and SQL ports; on failure for a VPN-only environment says so.
    param($Config, [switch]$Ssh, [switch]$Sql)
    $targets = @()
    if ($Ssh) { $targets += [pscustomobject]@{ Name = 'SSH'; Host = $Config.Host; Port = 22 } }
    if ($Sql) {
        $ep = Get-SqlEndpoint $Config
        $targets += [pscustomobject]@{ Name = 'SQL Server'; Host = $ep.Host; Port = $ep.Port }
    }
    foreach ($t in $targets) {
        if (Test-TcpPort $t.Host $t.Port) {
            Write-Ok "$($t.Name) reachable at $($t.Host):$($t.Port)"
        }
        else {
            $hint = ''
            if ($Config.RequireVpn) { $hint = " $($Config.Name) is only reachable over the VPN - connect the VPN and try again." }
            throw "$($t.Name) not reachable at $($t.Host):$($t.Port).$hint"
        }
    }
}

function Invoke-Ssh {
    # Runs a single-line bash command on the server. -t gives sudo a terminal to prompt on.
    # Avoid double quotes in $Command: Windows PowerShell 5.1 mangles them when calling native exes.
    param($Config, [string]$Command)
    & ssh -t "$($Config.SshUser)@$($Config.Host)" $Command
    if ($LASTEXITCODE -ne 0) { throw "Remote command failed (exit code $LASTEXITCODE)." }
}

function Test-ServerRegistryLogin {
    # True when the server's root Docker (the deploy runs sudo docker) has a login for $Registry,
    # i.e. /root/.docker/config.json has an auths entry for it. A credential helper still leaves
    # that entry, so grepping for the registry name covers both cases.
    param($Config, [string]$Registry)
    $command = "sudo -v || exit 4; if sudo grep -qs '$Registry' /root/.docker/config.json; then exit 0; else exit 10; fi"
    # Not '& ssh': this function's output is captured by the caller's if (...), and PowerShell would
    # then redirect ssh's stdout, hiding the remote sudo prompt (the release appeared to hang).
    # Start-Process -NoNewWindow gives ssh the console itself. $Command has no double quotes.
    $process = Start-Process -FilePath 'ssh' -NoNewWindow -PassThru `
        -ArgumentList ('-t {0}@{1} "{2}"' -f $Config.SshUser, $Config.Host, $command)
    $null = $process.Handle   # keeps ExitCode readable after the process exits
    $process.WaitForExit()
    Write-Host ''
    switch ($process.ExitCode) {
        0 { return $true }
        10 { return $false }
        4 { throw 'sudo on the server failed (wrong password?).' }
        default { throw "Could not check the server's Docker login (ssh exit code $($process.ExitCode))." }
    }
}

# ---------------------------------------------------------------------------
# SQL
# ---------------------------------------------------------------------------

function Get-SqlCredentialPath {
    param($Config)
    $folder = Join-Path $env:LOCALAPPDATA 'StockManagement'
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Path $folder | Out-Null }
    Join-Path $folder ("sql-{0}.credential.xml" -f $Config.Name)
}

function Get-ReleaseSqlCredential {
    # Prompted once per environment, then cached with Export-Clixml (DPAPI: only this Windows user
    # on this machine can decrypt it). -Reset forgets the cached one.
    param($Config, [switch]$Reset)
    $path = Get-SqlCredentialPath $Config
    if ($Reset -and (Test-Path $path)) { Remove-Item $path -Force }
    if (Test-Path $path) {
        $cred = Import-Clixml $path
        if ($cred.UserName -eq $Config.SqlUser) { return $cred }
    }
    # Prompt in the console: Get-Credential in Windows PowerShell 5.1 opens a GUI dialog that can
    # appear behind other windows, which looks like the script has hung.
    Write-Host ''
    Write-Host "  SQL Server login for $($Config.Name) ($($Config.SqlServer)) - user '$($Config.SqlUser)'" -ForegroundColor Cyan
    $password = Read-Host "  Password for $($Config.SqlUser)" -AsSecureString
    if ($null -eq $password -or $password.Length -eq 0) { throw 'No SQL password supplied.' }
    $cred = New-Object System.Management.Automation.PSCredential ($Config.SqlUser, $password)
    # Only cache a login that works, so a mistyped password is not remembered.
    $conn = New-Object System.Data.SqlClient.SqlConnection (New-SqlConnectionString $Config $cred)
    try { $conn.Open() }
    catch {
        $msg = $_.Exception.GetBaseException().Message
        if ($msg -match 'forcibly closed') { $msg += ' - is SqlServer in release.config.json the SQL Server port? (Something answered, but not SQL Server.)' }
        throw "Could not log in to $($Config.SqlServer) as $($Config.SqlUser): $msg"
    }
    finally { $conn.Dispose() }
    $cred | Export-Clixml $path
    $cred
}

function New-SqlConnectionString {
    param($Config, [System.Management.Automation.PSCredential]$Credential, [string]$Database)
    if (-not $Database) { $Database = $Config.SqlDatabase }
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $Config.SqlServer
    $b['Initial Catalog'] = $Database
    $b['User ID'] = $Credential.UserName
    $b['Password'] = $Credential.GetNetworkCredential().Password
    $b['Encrypt'] = $false
    $b['TrustServerCertificate'] = $true
    $b['Connect Timeout'] = 15
    $b['Application Name'] = 'StockManagement.Release'
    $b.ConnectionString
}

function Get-SqlPackageTargetArgs {
    # Target as separate sqlpackage arguments rather than one connection string: the string builder
    # quotes some values, and Windows PowerShell 5.1 breaks arguments containing double quotes.
    param($Config, [System.Management.Automation.PSCredential]$Credential)
    @(
        "/TargetServerName:$($Config.SqlServer)",
        "/TargetDatabaseName:$($Config.SqlDatabase)",
        "/TargetUser:$($Credential.UserName)",
        "/TargetPassword:$($Credential.GetNetworkCredential().Password)",
        '/TargetEncryptConnection:False',
        '/TargetTrustServerCertificate:True'
    )
}

function Split-SqlBatches {
    param([string]$Sql)
    [regex]::Split($Sql, '(?im)^[ \t]*GO[ \t]*(?:--[^\r\n]*)?\r?$') |
        Where-Object { $_.Trim().Length -gt 0 }
}

function Invoke-SqlText {
    # Runs T-SQL (with GO separators) on one connection. PRINT/RAISERROR info messages are echoed;
    # result sets are shown when -ShowResults, and returned (as DataTables) when -PassThru.
    param([string]$ConnectionString, [string]$Sql, [switch]$ShowResults, [switch]$PassThru)
    $conn = New-Object System.Data.SqlClient.SqlConnection $ConnectionString
    $conn.add_InfoMessage({ param($sender, $e) Write-Host $e.Message })
    $tables = New-Object System.Collections.ArrayList
    try {
        $conn.Open()
        foreach ($batch in (Split-SqlBatches $Sql)) {
            $cmd = $conn.CreateCommand()
            $cmd.CommandText = $batch
            $cmd.CommandTimeout = 0
            $reader = $cmd.ExecuteReader()
            try {
                while (-not $reader.IsClosed) {
                    if ($reader.FieldCount -gt 0) {
                        # Load() moves the reader on to the next result set (or closes it) itself.
                        $dt = New-Object System.Data.DataTable
                        $dt.Load($reader)
                        [void]$tables.Add($dt)
                        if ($ShowResults -and $dt.Rows.Count -gt 0) { $dt | Format-Table -AutoSize | Out-Host }
                    }
                    elseif (-not $reader.NextResult()) { break }
                }
            }
            finally { $reader.Close() }
        }
    }
    finally { $conn.Close() }
    if ($PassThru) { , $tables.ToArray() }
}

function Get-SqlRows {
    param([string]$ConnectionString, [string]$Sql)
    $tables = Invoke-SqlText -ConnectionString $ConnectionString -Sql $Sql -PassThru
    if ($tables.Count -eq 0) { return @() }
    , @($tables[0].Rows)
}

# ---------------------------------------------------------------------------
# Docker / GitHub Packages
# ---------------------------------------------------------------------------

function Assert-DockerReady {
    param([string]$Image)
    Invoke-Native docker @('info', '--format', '{{.ServerVersion}}') | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Docker is not running. Start Docker Desktop and try again.' }
    Write-Ok 'Docker is running'

    $registry = ($Image -split '/')[0]
    $dockerConfig = Join-Path $env:USERPROFILE '.docker\config.json'
    $loggedIn = $false
    if (Test-Path $dockerConfig) {
        $auths = (Get-Content $dockerConfig -Raw | ConvertFrom-Json).auths
        if ($auths -and ($auths.PSObject.Properties.Name -contains $registry)) { $loggedIn = $true }
    }
    if (-not $loggedIn) {
        throw "Not logged in to $registry. Run 'docker login $registry -u <github-user>' with a personal access token that has write:packages (see Documents/Technical/Release.md)."
    }
    Write-Ok "Logged in to $registry"
}

function Test-ImageTagExists {
    param([string]$ImageRef)
    Invoke-Native docker @('manifest', 'inspect', $ImageRef) | Out-Null
    $LASTEXITCODE -eq 0
}

Export-ModuleMember -Function *
