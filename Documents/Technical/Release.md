# Release

**How a version gets from this repository to the Test and Production servers: the database
check, the image in GitHub Packages, and the deploy.**

Everything runs from a Windows PC in Windows PowerShell 5.1. There is no CI.

| File | Purpose |
|---|---|
| [`PowerShell/Release-StockManagement.ps1`](../../PowerShell/Release-StockManagement.ps1) | The release: pre-flight → database → image → deploy |
| [`PowerShell/Test-DatabaseUpdates.ps1`](../../PowerShell/Test-DatabaseUpdates.ps1) | Database check / apply / baseline; also runnable on its own |
| [`PowerShell/ReleaseCommon.psm1`](../../PowerShell/ReleaseCommon.psm1) | Shared helpers: config, version, SSH, SQL (System.Data.SqlClient), Docker |
| [`PowerShell/release.config.example.json`](../../PowerShell/release.config.example.json) | Template for the local, git-ignored `release.config.json` |
| [`Deploy/docker-compose.server.yml`](../../Deploy/docker-compose.server.yml) | Reference compose file for the servers |
| `deploy-logs/` (git-ignored) | Transcripts, DeployReport XML and generated schema scripts |

---

## 1. Environments

| | Test | Production |
|---|---|---|
| Host | `192.168.1.91` (LAN) | `hetzner01`, `10.8.0.1` — **VPN only** |
| Compose folder | `/opt/stockmanagement` | `/srv/docker/web/stockcontrol` |
| Image tags pushed | `:<Version>`, `:test` | `:production`, `:latest` (added to the existing `:<Version>`) |
| Expected branch | `development` | `master` |

All host, user, path, URL and SQL settings live in `PowerShell/release.config.json`; the scripts
hard-code none of them. `RequireVpn: true` only changes the error message when a host is
unreachable.

---

## 2. One-time setup

### On the PC

1. Copy `PowerShell/release.config.example.json` to `PowerShell/release.config.json` and fill in
   every empty value (Production `SshUser`, `AppUrl`, `SqlServer`; check the Test ports).
   `SqlServer` is `host,port` as seen from the PC; `BackupPath` is a folder **inside the SQL Server
   container** (the `BACKUP DATABASE` runs there).
2. Tools: Docker Desktop; Visual Studio with SSDT (builds the `.sqlproj` — found with `vswhere`);
   `sqlpackage` (`dotnet tool install -g microsoft.sqlpackage`, or set `SqlPackagePath`). SQL is run
   through .NET's `System.Data.SqlClient`, so no SqlServer PowerShell module is needed.
3. GitHub Packages: create a personal access token (classic) with `write:packages`, then
   `docker login ghcr.io -u <github-user>` and paste the token as the password.
4. SSH keys to both servers are recommended (`ssh-keygen`, then append the public key to
   `~/.ssh/authorized_keys` on each server); otherwise SSH asks for the password. `sudo` may also
   prompt — the script uses `ssh -t` so it can.
5. The SQL password is asked for in the console (for the `SqlUser` in the config) once per
   environment, checked by logging in, and only then cached with `Export-Clixml` (encrypted with
   DPAPI for the current Windows user) in `%LOCALAPPDATA%\StockManagement\`. `-ResetCredential` on
   `Test-DatabaseUpdates.ps1` forgets it.

### On each server

1. `docker login ghcr.io -u <github-user>` (as the user that runs `sudo docker`, i.e. root:
   `sudo docker login ghcr.io`) with a token that has `read:packages`. Not needed if the package
   is made public.
2. In the compose file, change the app service to
   `image: ghcr.io/drjtechnology/stockmanagement:${APP_VERSION:-latest}` and remove any `build:`
   section. The service name must match `AppServiceName` in the config. Keep the server's own
   ports, volumes and connection string — compare with `Deploy/docker-compose.server.yml`.
   The release refuses to deploy until `docker compose config --images` shows that image.

### On each database

Baseline the release-script log once, naming the last version whose scripts have already been
run on that database:

```powershell
.\Test-DatabaseUpdates.ps1 -Environment Test -Baseline -BaselineVersion 2.4.0
```

Until then the check refuses to apply anything, so historic scripts can never be re-run.

---

## 3. Releasing

1. Bump `"Version"` in `StockManagement/StockManagement/appsettings.json` and merge to the branch.
2. `.\Release-StockManagement.ps1 -Environment Test -CheckOnly` — reports database and image
   state; changes nothing.
3. `.\Release-StockManagement.ps1 -Environment Test`
4. Test it, merge `development` → `master`, connect the VPN, then
   `.\Release-StockManagement.ps1 -Environment Production`.

What the release script does:

1. **Pre-flight** — reads the version; the git tree must be clean; warns (and asks) if not on the
   expected branch; checks SSH reachability; checks Docker is running and logged in to `ghcr.io`.
   Then, over SSH (`Test-ServerRegistryLogin`), checks the **server's** root Docker has a login for
   `ghcr.io` (an `auths` entry in `/root/.docker/config.json`). If not, it prints the `docker login`
   command and asks whether to continue — say yes only if the package is public. This costs one SSH
   and one `sudo` password prompt without SSH keys.
2. **Database** — runs `Test-DatabaseUpdates.ps1` (see
   [Database/Overview.md](Database/Overview.md#4-deployment-and-release-scripts)). If updates are
   pending it shows them and offers to back up and apply; if the database is still not up to date
   the release stops. `-SkipDatabase` bypasses this.
3. **Image**
   - *Test*: stops if `:<Version>` already exists in GitHub Packages (bump the version;
     `-DeployOnly` deploys the existing image; `-Force` rebuilds it for Test). Otherwise `docker build` with OCI labels for source, version and commit
     (the source label links the package to the repository), then pushes `:<Version>` and `:test`.
   - *Production*: no build. `:<Version>` must already exist (released to Test); adds `:production`
     and `:latest` with `docker buildx imagetools create`.
4. **Deploy** — Production asks for a final yes. Over SSH: replace `APP_VERSION=` in the compose
   folder's `.env`, check the compose file resolves to the new image, `docker compose pull
   <AppServiceName>`, `docker compose up -d`, `docker image prune -f`.
5. **Health** — polls `AppUrl` for a 200 for up to 90 seconds. Then check the header shows
   "Client Version: x.y.z".

**Retrying a failed deploy**: if the image was pushed but the deploy failed (e.g. the server
could not pull it), fix the cause and run `.\Release-StockManagement.ps1 -Environment Test
-DeployOnly`. It checks `:<Version>` exists, skips the build and push, and deploys it. It cannot
be combined with `-Force`. Production never builds, so it changes nothing there.

Rolling back: set `APP_VERSION` in the server's `.env` to the previous version and run
`sudo docker compose up -d`. Database changes are not rolled back — restore the backup the check
took (`<BackupPath>/<db>-<env>-v<version>-<timestamp>.bak`) if needed.

---

## 4. Things to know

- **Windows PowerShell 5.1**: keep the scripts ASCII (5.1 reads BOM-less files as ANSI) and avoid
  double quotes in commands sent over SSH (5.1 mangles them when calling native programs).
- **Interactive SSH from a function whose result is used** (`if (Test-ServerRegistryLogin ...)`)
  must not use `& ssh`: PowerShell captures the function's output, so it redirects ssh's stdout
  and the remote `sudo` prompt never appears — the release looks hung. `Test-ServerRegistryLogin`
  runs ssh with `Start-Process -NoNewWindow` instead, which gives it the console. `Invoke-Ssh` is
  safe because it is only called as a statement.
- `Test-DatabaseUpdates.ps1` returns `$true`/`$false`; the release script uses the last value of
  its output, so anything else it writes must go to the host (`Write-Host`, `Out-Host`).
- Manual scripts (`-- Release-Mode: Manual`, e.g. V2.4.0, which dry-runs by default) are never run
  by the tool: it pauses, you run the script yourself, and it records it when you answer `a`.
- The DACPAC publish uses `BlockOnPossibleDataLoss=true`; a column drop or narrowing fails the
  publish. Write a Pre script that migrates the data first.
- `docker manifest inspect` decides whether a version exists; an auth problem with `ghcr.io` looks
  like "does not exist" — check `docker login` if Production says the version is missing.
