<#
.SYNOPSIS
    Releases StockManagement to Test or Production.

.DESCRIPTION
    1. Pre-flight: Version from appsettings.json, clean git tree, expected branch, servers reachable
       (Production needs the VPN), Docker running and logged in to GitHub Packages.
    2. Database: Test-DatabaseUpdates.ps1 - reports pending schema changes and release scripts and
       offers to back up and apply them.
    3. Image:
         Test       - builds the image and pushes <Image>:<Version> and <Image>:test to GitHub
                      Packages. Refuses if <Version> already exists there (bump the Version).
         Production - no rebuild: promotes the <Version> image already released to Test by adding
                      the production and latest tags.
         -DeployOnly skips the Test build and push and deploys the <Version> image already there.
    Pre-flight also checks over SSH that the server's root Docker is logged in to the registry
    (it warns and asks, since a public package needs no login).
    4. Deploy: over SSH sets APP_VERSION=<Version> in the server's .env, pulls the image and
       restarts with docker compose, then waits for the site to answer.

    Settings come from PowerShell/release.config.json (see release.config.example.json and
    Documents/Technical/Release.md).

.EXAMPLE
    .\Release-StockManagement.ps1 -Environment Test -CheckOnly
.EXAMPLE
    .\Release-StockManagement.ps1 -Environment Test
.EXAMPLE
    .\Release-StockManagement.ps1 -Environment Test -DeployOnly
.EXAMPLE
    .\Release-StockManagement.ps1 -Environment Production
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Test', 'Production')][string]$Environment,
    # Report what a release would do (database and image) without changing anything.
    [switch]$CheckOnly,
    # Skip the database check entirely (not recommended).
    [switch]$SkipDatabase,
    # Test only: rebuild and overwrite an image version that already exists in GitHub Packages.
    [switch]$Force,
    # Deploy the <Version> image already in GitHub Packages without building or pushing it, e.g. to
    # retry a deploy that failed after the push. Production never builds, so there it changes nothing.
    [switch]$DeployOnly
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseCommon.psm1') -Force -DisableNameChecking

$RepoRoot = Get-RepoRoot
$logPath = Start-ReleaseLog "release-$($Environment.ToLowerInvariant())"
$exitCode = 0

try {
    if ($DeployOnly -and $Force) { throw '-DeployOnly and -Force contradict each other: -Force rebuilds the image, -DeployOnly never builds.' }
    $config = Get-ReleaseConfig $Environment
    $version = Get-AppVersion
    $imageVersion = "$($config.Image):$version"

    Write-Host ''
    Write-Host "StockManagement $version -> $Environment ($($config.Host))$(if ($CheckOnly) { '  [check only]' })" -ForegroundColor White

    # ------------------------------------------------------------------ pre-flight
    Write-Step 'Pre-flight checks'
    Push-Location $RepoRoot
    try {
        $branch = (& git rev-parse --abbrev-ref HEAD).Trim()
        $dirty = @(& git status --porcelain)
        $commit = (& git rev-parse --short HEAD).Trim()
    }
    finally { Pop-Location }

    if ($dirty.Count -gt 0) {
        if ($CheckOnly) { Write-Warn "Working tree has $($dirty.Count) uncommitted change(s)." }
        else { throw "Working tree has $($dirty.Count) uncommitted change(s). Commit or stash them first: the image must match a commit." }
    }
    else { Write-Ok "Working tree clean ($branch @ $commit)" }

    if ($branch -ne $config.ExpectedBranch) {
        Write-Warn "On branch '$branch'; $Environment releases normally come from '$($config.ExpectedBranch)'."
        if (-not $CheckOnly -and -not (Confirm-Choice 'Continue anyway?')) { throw 'Cancelled.' }
    }
    else { Write-Ok "On $branch" }

    Assert-Reachable $config -Ssh
    Assert-DockerReady $config.Image

    # The server pulls the image as root (sudo docker), so root needs its own registry login unless
    # the package is public. Checked now rather than discovered after the build.
    $registry = ($config.Image -split '/')[0]
    Write-Info "Checking the server's Docker login for $registry (SSH and sudo may ask for passwords) ..."
    if (Test-ServerRegistryLogin $config $registry) { Write-Ok "Server Docker logged in to $registry" }
    else {
        Write-Warn "Docker on $($config.Host) is not logged in to $registry, so pulling a private package will fail."
        Write-Info "Fix (token with read:packages): ssh -t $($config.SshUser)@$($config.Host) 'sudo docker login $registry -u <github-user>'"
        Write-Info 'Not needed if the package is public.'
        if (-not $CheckOnly -and -not (Confirm-Choice 'Continue anyway (only if the package is public)?')) { throw 'Cancelled: log the server in to the registry first.' }
    }

    # ------------------------------------------------------------------ database
    $dbOk = $true
    if ($SkipDatabase) {
        Write-Step 'Database'
        Write-Warn 'Database check skipped (-SkipDatabase).'
    }
    else {
        $result = @(& (Join-Path $PSScriptRoot 'Test-DatabaseUpdates.ps1') -Environment $Environment -ReportOnly:$CheckOnly -NoTranscript)
        $dbOk = ($result.Count -gt 0 -and $result[-1] -eq $true)
        if (-not $dbOk -and -not $CheckOnly) {
            throw "The $Environment database is not up to date. Deploying an app that expects a newer schema would break it - release stopped."
        }
    }

    # ------------------------------------------------------------------ image
    Write-Step "Image $imageVersion"
    $exists = Test-ImageTagExists $imageVersion

    if ($Environment -eq 'Test' -and $DeployOnly) {
        if (-not $exists) { throw "$imageVersion is not in GitHub Packages, so there is nothing to deploy. Run without -DeployOnly to build and push it." }
        Write-Ok "$imageVersion found - deploying it as is (-DeployOnly: no build or push)"
    }
    elseif ($Environment -eq 'Test') {
        if ($exists -and -not $Force) {
            throw "$imageVersion already exists in GitHub Packages. Bump ""Version"" in StockManagement/StockManagement/appsettings.json for a new release, use -DeployOnly to deploy the existing image, or -Force to rebuild this version for Test."
        }
        if ($exists) { Write-Warn "$imageVersion exists and will be overwritten (-Force)." }
        else { Write-Ok "$version is a new version" }

        if ($CheckOnly) {
            Write-Info "Would build and push $imageVersion and $($config.Image):test."
        }
        else {
            Push-Location $RepoRoot
            try {
                & docker build `
                    -f StockManagement/StockManagement/Dockerfile `
                    -t $imageVersion -t "$($config.Image):test" `
                    --label "org.opencontainers.image.source=https://github.com/DRJTechnology/StockManagement" `
                    --label "org.opencontainers.image.version=$version" `
                    --label "org.opencontainers.image.revision=$commit" `
                    .
                if ($LASTEXITCODE -ne 0) { throw 'docker build failed.' }
            }
            finally { Pop-Location }

            foreach ($tag in @($imageVersion, "$($config.Image):test")) {
                & docker push $tag
                if ($LASTEXITCODE -ne 0) { throw "docker push $tag failed." }
            }
            Write-Ok "Pushed $imageVersion"
        }
    }
    else {
        if (-not $exists) {
            throw "$imageVersion is not in GitHub Packages. Release $version to Test first; Production only promotes an image that has been through Test."
        }
        Write-Ok "$imageVersion found (released to Test)"
        if ($CheckOnly) {
            Write-Info "Would tag $imageVersion as production and latest."
        }
        else {
            & docker buildx imagetools create -t "$($config.Image):production" -t "$($config.Image):latest" $imageVersion
            if ($LASTEXITCODE -ne 0) { throw 'Tagging the image as production/latest failed.' }
            Write-Ok 'Tagged production and latest'
        }
    }

    if ($CheckOnly) {
        Write-Step 'Check complete'
        if ($dbOk) { Write-Ok 'Database up to date' } else { Write-Warn 'Database needs updating (it will be offered during the release)' }
        Write-Info "Nothing was changed. Run without -CheckOnly to release $version to $Environment."
        exit 0   # finally still runs; a bare return would leave $LASTEXITCODE from docker manifest
    }

    # ------------------------------------------------------------------ deploy
    if ($Environment -eq 'Production' -and -not (Confirm-Choice "Deploy $version to PRODUCTION ($($config.Host)) now?")) {
        throw 'Cancelled before deploying to Production.'
    }

    Write-Step "Deploy to $Environment ($($config.Host):$($config.DeployPath))"
    $expectedImage = $imageVersion
    # One line of bash; single quotes only (see Invoke-Ssh). sudo may prompt for the password.
    $remote = @(
        "set -e",
        "cd $($config.DeployPath)",
        "sudo touch .env",
        "sudo sed -i '/^APP_VERSION=/d' .env",
        "echo APP_VERSION=$version | sudo tee -a .env > /dev/null",
        "if ! sudo docker compose config --images | grep -qx '$expectedImage'; then echo 'docker-compose.yml here does not use image $($config.Image):`${APP_VERSION} - see Documents/Technical/Release.md (one-time server setup).'; exit 3; fi",
        "sudo docker compose pull $($config.AppServiceName)",
        "sudo docker compose up -d",
        "sudo docker image prune -f"
    ) -join '; '
    Invoke-Ssh $config $remote
    Write-Ok 'Containers updated'

    Write-Step "Waiting for $($config.AppUrl)"
    $deadline = (Get-Date).AddSeconds(90)
    $up = $false
    while ((Get-Date) -lt $deadline) {
        try {
            $response = Invoke-WebRequest -Uri $config.AppUrl -UseBasicParsing -TimeoutSec 10 -MaximumRedirection 5
            if ($response.StatusCode -eq 200) { $up = $true; break }
        }
        catch { }
        Start-Sleep -Seconds 5
    }
    if ($up) { Write-Ok "$($config.AppUrl) is responding" }
    else { Write-Warn "$($config.AppUrl) did not answer with 200 within 90 seconds - check 'sudo docker compose logs' on the server." }

    Write-Step 'Released'
    Write-Info "Version:     $version ($commit)"
    Write-Info "Environment: $Environment ($($config.Host))"
    Write-Info "Image:       $imageVersion"
    Write-Info ('Check the page header shows "Client Version: {0}".' -f $version)
}
catch {
    Write-Host ''
    Write-Host "Release failed: $($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
}
finally {
    Stop-Transcript | Out-Null
    Write-Host "Log: $logPath"
}
exit $exitCode
