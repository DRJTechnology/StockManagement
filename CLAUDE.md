# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

StockManagement is a .NET 9 Blazor Web App (interactive WebAssembly render mode) for inventory, sales, and small-business finance/accounting. It uses a layered architecture over a SQL Server database that is driven **entirely through stored procedures** (no EF Core / ORM for domain data — Identity is the only EF exception, and even that uses custom stores).

## Clarify requirements before changing anything

**After every request to change or add something, ask whatever questions you need to understand
the requirements fully — before creating a branch or editing any file.** Read the relevant code and
documentation first, so the questions are about real gaps rather than things the repository already
answers.

Ask about anything that would change what you build, for example:

- scope — which screens, reports, entities or users are affected, and what is explicitly out of scope
- behaviour — expected results, edge cases, validation and error handling
- data — new or changed columns, existing rows that need migrating, effect on finance reports or
  stock valuation
- UI — where it appears, layout, wording, and whether it follows an existing screen
- whether it is a feature or a fix (this decides the branch prefix — see *Branching*)

Ask all the questions together, not one at a time, and wait for the answers. If the request is
already completely clear, say so in one line and carry on. Don't ask about things you can work out
from the code or that have an obvious conventional answer.

## Build, Run, Test

All commands run from the repository root.

```bash
dotnet build StockManagement.sln
```

Run the app (host project — serves both the API and the Blazor client):

```bash
dotnet run --project StockManagement/StockManagement/StockManagement.csproj
```

Run the full stack (app + SQL Server 2022) via Docker Compose — app on `:8001`, SQL on `:8002`:

```bash
docker compose up -d
```

There is **no test project** in the solution. Do not assume a test runner exists.

The database is a SQL Server Database Project (`.sqlproj`). Schema and stored procedures live under `StockManagement.Database/` and are published/deployed as a DACPAC, not via migrations.

## Branching

`development` is the integration branch; `master` is the release branch. Work is never done
directly on `development`.

**When starting a new feature or fix and the current branch is `development`, first create a new
branch from `development` and switch to it** — before editing any file:

```bash
git switch development
git pull
git switch -c features/<short-kebab-case-name>   # new feature
git switch -c fix/<short-kebab-case-name>        # bug fix
```

Prefix the branch with its kind — `features/` for a new feature, `fix/` for a bug fix — and name
the rest after the work, in kebab-case (e.g. `features/insights-page`,
`fix/sale-date-timezone`). One branch per feature or fix. If you are already on a feature or fix
branch, keep working there.

Feature branches are merged into `development` by pull request; `development` is then merged into
`master` by pull request for release. Open feature PRs against `development`, not `master`.

## Deployment

Releases are run by hand from a PC with PowerShell, not CI. `.github/workflows/` is empty.
`PowerShell/Release-StockManagement.ps1 -Environment Test|Production` checks the target database
(`Test-DatabaseUpdates.ps1`: DACPAC drift + release scripts not in `dbo.ReleaseScriptLog`) and
offers to apply updates, builds and pushes the image to GitHub Packages
(`ghcr.io/drjtechnology/stockmanagement:<Version>`), and has the server pull it and restart. Test is
`192.168.1.91`; Production is `10.8.0.1` and needs the VPN. Production never rebuilds: it promotes
the image already released to Test. Details: `Documents/Technical/Release.md`.

**Every release must bump the application version** (see *Application version* below), before
building the image. The release script refuses to push a version that already exists in GitHub
Packages. Every new release script needs a `-- Release-Stage: Pre|Post` header (see
`Documents/Technical/Database/Overview.md`).

## Application version

The application version is the top-level `"Version"` key in
[`StockManagement/StockManagement/appsettings.json`](StockManagement/StockManagement/appsettings.json)
— an `x.y.z` semantic version, bumped **by hand** as part of each release. It is read as
`Configuration["Version"]` by `MainLayout.razor` and `MainLayoutClient.razor` and shown in the
header bar as "Client Version: x.y.z"; it is the only way to tell which build is actually running.

It is deliberately **not** derived from `AssemblyVersion`: the `.csproj` files carry no `<Version>`,
so `appsettings.json` is the only source of truth. Don't add a `<Version>` to a project file or
compute the version at build time. Release scripts go in a `StockManagement.Database/Scripts/V<x.y.z>/`
folder named after the version they ship in.

**At the end of every change, confirm the new application version with the user.** State the
current version, propose the next one — patch (`z`) for a fix, minor (`y`) for a feature, major
(`x`) for a breaking change — and ask the user to confirm it before bumping `"Version"`. If the
branch already bumped it, say so and ask whether that version still fits.

## Documentation

Technical documentation lives in `Documents/Technical/` at the repository root. Markdown,
PascalCase filenames. **Start with [`Documents/Technical/Architecture.md`](Documents/Technical/Architecture.md)**
— it describes the architecture and code structure and links every other document.

```
Documents/Technical/
├── Architecture.md          Projects, request flow, DI, conventions, error handling, PDFs, build/deploy
├── Database/                One document per schema
│   ├── Overview.md          Database project, conventions, hard-coded ids, release scripts
│   ├── DboSchema.md         dbo tables + procedures
│   ├── FinanceSchema.md     finance tables, view, table types + procedures
│   └── AuthSchema.md        auth (Identity) tables + procedures
└── Features/                One document per feature area: concepts, lifecycle, screens,
                             code path (page → data service → controller → service →
                             repository → procedure), and things to know
```

### Keeping the documentation current — required on every change

The documentation is part of the change, not a follow-up. **Before finishing any task that changes
behaviour, schema, structure or conventions, update the affected documents in the same change.**

| If you change… | Update… |
|---|---|
| A table, column, view, table type or stored procedure | The schema document in `Database/` (`DboSchema.md`, `FinanceSchema.md` or `AuthSchema.md`) **and** the feature document(s) that describe its behaviour |
| A hard-coded id, seeded lookup, or add a release script under `StockManagement.Database/Scripts/` | `Database/Overview.md` (hard-coded ids table / release scripts table) |
| A page, route, controller endpoint, data service, model or business rule | The relevant `Features/*.md` |
| Project layout, DI registration patterns, cross-cutting services, conventions, build or deployment | `Architecture.md` |
| Something that makes an existing statement in the docs untrue | That statement, wherever it is (search `Documents/Technical/` for the name you changed) |

A **new feature area** gets a new `Features/<Name>.md` following the shape of the existing ones,
and a row in the *Documentation map* at the end of `Architecture.md`.

Write for a developer (or Claude) about to change the code: file paths, the request flow, the
procedures called, the ids and rules the code depends on, and the traps. Describe what the code
does now; don't leave history or TODO notes in place of facts. If the code and the docs disagree
and you are not changing that code, fix the docs and mention it.

### Adding a document to the solution

Every document must also be listed in `StockManagement.sln` so it appears in Visual Studio's
Solution Explorer. The solution folders mirror the physical folders:

```
Documents   {962C731E-842A-4A54-AA8B-6D3B861193DE}
└── Technical   {3AE184C1-A971-4CD2-950A-0634CE0B11C3}   Architecture.md
    ├── Database    {C0C2C33A-9382-4448-BE2D-9148973BE655}
    └── Features    {4B8604CB-CE09-41D0-A0E5-19E3765FEC6D}
```

Add one line per document inside the matching folder's `ProjectSection(SolutionItems)` block, e.g.
in the `Features` block:

```
		Documents\Technical\Features\NewFeature.md = Documents\Technical\Features\NewFeature.md
```

Do not create new solution folders for existing physical folders; nesting is declared in
`GlobalSection(NestedProjects)`. Solution folders take no `ProjectConfigurationPlatforms` entries.
Keep the file's CRLF line endings. Delete a document's line when you delete the document.

Use relative links inside documents (`../../StockManagement.Database/...` from `Architecture.md`,
`../../../StockManagement.Database/...` from `Database/` and `Features/`) so they resolve both in
the editor and on GitHub.

## Architecture

### Project layout & dependency direction

```
StockManagement.Client (Blazor WASM)  ──HTTP──▶  StockManagement (host: API + server render)
                                                        │
        Services.Interfaces ◀── Services ──▶ Repositories ◀── Repositories.Interfaces
                                                        │
                                                 Models (DTOs + Models, shared by all)
                                                        │
                                              StockManagement.Database (stored procs)
```

- **StockManagement.Models** — shared by every project. Contains two distinct model families:
  - `*Dto` (in `Dto/`) — database-shape objects passed between Repositories and Services only.
  - `*EditModel` / `*ResponseModel` — API/UI contracts. `EditModel` = inbound (create/update), `ResponseModel` = outbound (read). These are what controllers and the Blazor client exchange.
- **StockManagement.Repositories** — one class per aggregate, calls stored procedures via **Dapper**. Constructor-injected `IDbConnection` (a `SqlConnection` registered as **transient**).
- **StockManagement.Services** — thin orchestration layer; maps `EditModel ⇄ Dto` via **AutoMapper** and delegates to repositories.
- **StockManagement/StockManagement** — the ASP.NET Core host. Contains `ApiControllers/` (REST endpoints), Blazor server components, Identity, and cross-cutting services.
- **StockManagement.Client** — Blazor WebAssembly. Pages call typed **client data services** that wrap `HttpClient` against the host's `api/*` controllers.

### Request flow (follow this pattern for any new feature)

Blazor Page → **Client** `IXxxDataService` (HTTP) → `XxxController` (`api/[controller]`) → `IXxxService` (AutoMapper map) → `IXxxRepository` (Dapper) → `dbo.Xxx_*` stored procedure.

A single feature "vertical slice" therefore touches ~8 files across projects plus a stored procedure. Add DI registrations in **two** `Program.cs` files (see below).

### Two Program.cs files / two DI containers

- `StockManagement/StockManagement/Program.cs` — server container. Registers **services, repositories, AND server-side `ClientDataServices`** for prerendering.
- `StockManagement/StockManagement.Client/Program.cs` — WASM container. Registers the **real HTTP-backed client data services**.

New services/repositories must be registered in the server `Program.cs`; new client data services must be registered in **both** (server registration enables prerendering, client registration runs in the browser).

### Client data service duality (important gotcha)

There are two implementations of each `IXxxDataService`:
- `StockManagement.Client/Services/XxxDataService.cs` — the real WASM implementation, subclasses `GenericDataService<TEditModel, TResponseModel>` and just sets `ApiControllerName`. This is what actually runs in the browser.
- `StockManagement/StockManagement/ClientDataServices/ClientXxxDataService.cs` — server-side counterpart used during prerender. **Many of these throw `NotImplementedException`** (e.g. `ClientProductDataService`). This is intentional for WASM-only pages; do not "fix" them without understanding whether the page prerenders.

`GenericDataService` centralizes CRUD-over-HTTP, unwraps the `ApiResponse` envelope, and reports failures through `ErrorNotificationService`.

### Dates

Transaction, sale and stock-order dates are **calendar dates, not instants**, and
are stored as `DATE`: `finance.Transaction.Date`, `finance.TransactionDetail.Date`,
`dbo.StockSale.Date`, `dbo.StockOrder.Date`, `finance.InventoryBatch.PurchaseDate`.
`CreateDate` / `AmendDate` remain `DATETIME` — those are genuine audit timestamps.

The client sends dates via `ApiJson.Options` (`StockManagement.Client/Services/ApiJson.cs`),
which serialises `DateTime` with **no timezone offset**. Use it for every
`PostAsJsonAsync` / `PutAsJsonAsync`. Without it, Blazor WASM sends browser-local
time, the UTC container converts it back, and dates entered during British Summer
Time are stored a day early — a bug that silently corrupted 42 sale receipts and
was invisible all winter. Query-string dates go as `yyyy-MM-dd`.

Report date ranges are half-open in SQL: `>= @FromDate AND < DATEADD(DAY, 1, @ToDate)`.
Never `<= DATEADD(DAY, 1, @ToDate)` — that pulls in the day after the period end.

### Finance reports

The year-end reports live in `finance/Stored Procedures/Report_*.sql` and are
surfaced through `ReportController` → `IReportService` → `IReportRepository`.
`Report_ProfitAndLoss` and `Report_BalanceSheet` take an `@Basis` parameter
(1 = accruals, 2 = cash); on the cash basis, stock is expensed when paid for and
every journal that credits the Inventory account is excluded.

`Report_ProfitAndLoss` returns **all amounts positive**, grouped into Income /
Cost of Sales / Expenses. Net profit is `Income - CostOfSales - Expenses`, never
a plain sum of the rows.

Point-in-time stock valuation is rebuilt from `finance.vw_InventoryBatchMovement`,
which reconstructs each batch's quantity from its movement history. That view
deliberately does **not** filter on `Activity.Deleted`: `Activity_Delete` only
soft-deletes the activity row and does not reverse the stock movement, so the
`InventoryBatchActivity` rows remain authoritative.

PDF reports derive from `PdfDocuments/FinanceReportDocument.cs`, which supplies
the shared header, footer and cell styles. `api/Pdf/year-end-pack` merges all of
them into a single document.

### Stored-procedure conventions

- Naming: `dbo.<Entity>_<Action>` — e.g. `Product_Create`, `Product_LoadAll`, `Product_Update`, `Product_Delete`, `Activity_LoadFiltered`.
- Repositories pass an `@Success` (bool) and, for creates, an `@Id` **output parameter**. On `@Success = false` the repository throws `UnauthorizedAccessException`.
- Every mutating proc takes `@CurrentUserId` and stamps it into the audit columns. It is **audit only** — no proc filters or authorises by it; every signed-in user sees all data. Controllers resolve the user via `IdentityUserAccessor.GetRequiredUserAsync(HttpContext)` and pass `appUser.Id` down.
- Finance objects live in the `finance` schema and their own `Finance/` sub-namespaces across every project; core stock objects use `dbo`.

### Cross-cutting details

- **Auth**: ASP.NET Core Identity with **custom `UserStore` / `RoleStore` / `CustomUserClaimsPrincipalFactory`** (in `StockManagement/StockManagement/UserManagement/`) backed by the same stored-procedure DB, not EF's default stores. Controllers are `[Authorize]` by default.
- **Culture**: locked to `en-GB` in both `Program.cs` files — dates and currency are UK format. Preserve this when formatting/parsing.
- **Logging**: a custom `DatabaseLoggerProvider` writes logs to the DB (fire-and-forget). `ILogger.LogError` in controllers persists to the error log.
- **PDFs**: generated with **QuestPDF** (Community license, set in host `Program.cs`); documents live in `StockManagement/StockManagement/PdfDocuments/` and are served via `PdfController`.
- **API response envelope**: mutating controller actions return `ApiResponse { Success, CreatedId, ErrorMessage }` (in `Models/InternalObjects/`). Reads return the `ResponseModel` directly.

### Blazor page conventions

- Pages live in `StockManagement.Client/Pages/` and use **code-behind** partial classes: `Xxx.razor` + `Xxx.razor.cs`, often with a `XxxBase` class via `@inherits`.
- Pages declare `@rendermode InteractiveWebAssembly` and `@layout MainLayoutClient`.
- Editing is done through Bootstrap modal components (e.g. `ProductEditModal.razor`); list + modal is the standard CRUD screen pattern.
