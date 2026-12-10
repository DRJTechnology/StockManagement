# Architecture and Code Structure

**How StockManagement is put together: the projects, how a request travels through them, and the
conventions every feature follows.**

This is the entry point to the technical documentation. Start here, then go to the
[Database](Database/Overview.md) or [Features](#documentation-map) documents for detail.

---

## 1. What the system is

StockManagement is a single-tenant web application for a small, owner-run business that makes and
sells art (originals, prints, cards) through a stock room and a number of third-party venues
(galleries, shops). It covers:

- **Stock** — products, product types, locations, and every movement of stock between them
  (*activities*), with FIFO cost tracking per batch.
- **Trading documents** — stock orders (purchases from suppliers), delivery notes (stock room →
  venue), and stock sales (sales from a venue to a customer).
- **Reporting** — stock levels, sales by location or customer, and an interactive sales insights
  dashboard.
- **Finance** — a small double-entry general ledger, expense and income entry, and a full set of
  year-end reports for the accountant, each available on screen and as a PDF.

There is one business per database. Every signed-in user sees the same data.

---

## 2. Technology

| Concern | Technology |
|---|---|
| Runtime | .NET 9 |
| UI | Blazor Web App, **Interactive WebAssembly** render mode, Bootstrap 5 + Bootstrap Icons |
| Charts | Chart.js (`wwwroot/lib/chartjs`), driven by `js/insights-charts.js` via JS interop |
| API | ASP.NET Core controllers (`api/[controller]`) in the host project |
| Data access | **Dapper** over `Microsoft.Data.SqlClient`, stored procedures only |
| Mapping | **AutoMapper** 14 (`StockManagement.Models/Automapper/MappingProfile.cs`) |
| Auth | ASP.NET Core Identity with custom stores over stored procedures (no EF Core at runtime) |
| PDFs | **QuestPDF** (Community licence) |
| Database | SQL Server 2022, SQL Server Database Project (`.sqlproj` → DACPAC) |
| Hosting | Docker (Linux container), deployed by PowerShell to a home server |

---

## 3. Solution layout

```
StockManagement.sln
├── StockManagement/
│   ├── StockManagement/                  Host: ASP.NET Core + Blazor server + API + Identity + PDFs
│   └── StockManagement.Client/           Blazor WebAssembly: pages, components, HTTP data services
├── StockManagement.Models/               DTOs, Edit/Response models, enums, AutoMapper profile
├── StockManagement.Services.Interfaces/  IXxxService
├── StockManagement.Services/             XxxService  (AutoMapper EditModel ⇄ Dto, orchestration)
├── StockManagement.Repositories.Interfaces/ IXxxRepository
├── StockManagement.Repositories/         XxxRepository (Dapper → stored procedures)
├── StockManagement.Database/             SQL Server Database Project (tables, procs, views, scripts)
├── Documents/                            Documentation (this folder)
├── PowerShell/                           Deployment script
└── docker-compose*.yml / .dcproj         Local container stack
```

### Dependency direction

```
StockManagement.Client (WASM) ──HTTP──▶ StockManagement (host)
       │                                   │
       └──────── Models ◀──────────────────┤
                                           ▼
                   Services.Interfaces ◀── Services ──▶ Repositories.Interfaces ◀── Repositories
                                                                                          │
                                                                                          ▼
                                                                         SQL Server (stored procedures)
```

- **Models** is referenced by everything, including the WebAssembly client. It must stay free of
  server-only dependencies.
- **Client** references only **Models**. It never sees services, repositories or the database.
- **Host** references every project and is the only composition root for the server side.

### Namespaces

Projects use their own name as the root namespace. Finance code lives in `Finance` sub-folders and
sub-namespaces in each project, with one inherited typo: the service and repository *interface*
namespace is `StockManagement.Repositories.Interfaces.Finanace` and the services folder is
`StockManagement.Services/Finanace/`. It is in the real paths and namespaces; do not reproduce it
in new code, and do not rename it casually (it touches every finance file).

---

## 4. The model families

`StockManagement.Models` holds two distinct families. Keeping them apart is what lets the database
shape and the API shape change independently.

| Family | Location | Used between | Purpose |
|---|---|---|---|
| `XxxDto` | `Dto/`, `Dto/Finance/`, `Dto/Reports/`, `Dto/Profile/` | Repository ⇄ Service | Mirrors a stored-procedure result set or parameter list. Most derive from `BaseDto` (`Id`, `Deleted`, `CreateDate`, `AmendUserId`, `AmendDate`). |
| `XxxEditModel` | root, `Finance/` | Client → API (inbound) | Create / update payloads, with DataAnnotations validation used by Blazor `EditForm`. |
| `XxxResponseModel` | root, `Finance/` | API → Client (outbound) | Read payloads, usually carrying display names joined in by the proc. |
| `XxxFilterModel` / `XxxFilteredResponseModel` | root, `Finance/` | Client ⇄ API | Paged list queries (`CurrentPage`, `PageSize`, `TotalPages`). |
| `ApiResponse` | `InternalObjects/` | API → Client | Envelope for every mutating call: `Success`, `CreatedId`, `ExistingId`, `ErrorMessage`. |
| Enums | `Enums/` | Everywhere | Mirror seeded lookup ids: `ActionEnum`, `ContactTypeEnum`, `InventoryBatchStatusEnum`, `SettingEnum`, `TransactionTypeEnum`. |

Report DTOs (`Dto/Reports`, most of `Dto/Finance`) are returned straight to the client — reports
have no separate response model.

`MappingProfile` contains every `CreateMap`. A new Dto/model pair needs a mapping added there or
AutoMapper will throw at runtime, not at build time.

---

## 5. Request flow — the vertical slice

Every feature follows the same path. A new feature normally touches ~8 C# files plus SQL.

```
Blazor page (StockManagement.Client/Pages/Xxx.razor + .razor.cs)
  → IXxxDataService                 StockManagement.Client/Interfaces/, Services/XxxDataService.cs
       HTTP (HttpClient "WebAPI", ApiJson.Options for bodies)
  → XxxController                   StockManagement/ApiControllers/  — [Authorize], api/[controller]
  → IXxxService / XxxService        StockManagement.Services/          — AutoMapper EditModel ⇄ Dto
  → IXxxRepository / XxxRepository  StockManagement.Repositories/      — Dapper, CommandType.StoredProcedure
  → dbo.Xxx_* / finance.Xxx_*       StockManagement.Database/          — all business rules live here
```

### 5.1 Client data services

`GenericDataService<TEditModel, TResponseModel>`
([GenericDataService.cs](../../StockManagement/StockManagement.Client/Services/GenericDataService.cs))
gives `GetAllAsync`, `GetByIdAsync`, `CreateAsync`, `UpdateAsync`, `DeleteAsync` against
`api/{ApiControllerName}`. A plain CRUD data service is a subclass that sets `ApiControllerName`
and nothing else (see `ProductDataService`). It:

- posts and puts with `ApiJson.Options` (see §7.1);
- unwraps `ApiResponse` and throws if `Success` is false;
- reports every failure through `ErrorNotificationService.NotifyErrorAsync` and then rethrows.

Data services with non-CRUD operations (stock order payments, sale confirmation, transactions,
reports) add their own methods and build their own URLs; they must follow the same rules.

### 5.2 Controllers

Controllers use primary constructors, are `[Authorize]`, and follow a fixed shape:

- **Reads** return the model directly (`Ok(items)`), or `BadRequest()` on exception.
- **Writes** return `ApiResponse`. They resolve the user with
  `IdentityUserAccessor.GetRequiredUserAsync(HttpContext)` and pass `appUser.Id` down as
  `currentUserId`. Exceptions are logged with `logger.LogError` (which persists to
  `dbo.ErrorLog`, §8) and returned as `Success = false` with the exception message.

> **Exception:** `Finance/TransactionController` has **no `[Authorize]` attribute**. Its write
> actions still call `GetRequiredUserAsync`, but its read actions are reachable anonymously. Add
> the attribute when next touching that file.

### 5.3 Services

Thin. They map with AutoMapper and delegate. Business logic does **not** live in services — it
lives in the stored procedures, inside SQL transactions, so that stock, documents and ledger can
never drift apart. `LookupsService` is the one aggregating service: it composes actions, products,
product types, locations, suppliers and customers into one `LookupsModel` for drop-downs.

### 5.4 Repositories

One per aggregate. Each method builds a `DynamicParameters`, calls `ExecuteAsync` /
`QueryAsync` / `QueryMultipleAsync` with `CommandType.StoredProcedure`, then:

- reads the `@Success BIT OUTPUT` and throws `UnauthorizedAccessException` if it is false
  (the exception type is historical — it signals "the proc reported failure", not an auth problem);
- reads `@Id` (or `@TransactionDetailId`) output for creates;
- for master/detail loads (`StockSale_LoadById`, `StockOrder_LoadById`, `DeliveryNote_LoadById`)
  reads two result sets with `QueryMultipleAsync`;
- passes table-valued parameters (`finance.StockPaymentTableType`,
  `finance.StockSaleConfirmTableType`) with `AsTableValuedParameter`;
- passes report dates as `DbType.Date` via `ReportRepository.AddDate`.

The connection is registered as `AddTransient<IDbConnection>(… new SqlConnection(…))` in the host
`Program.cs` — a new connection per resolution, opened and closed by Dapper per call. Nothing spans
a .NET-side transaction; atomicity is the stored procedure's job.

---

## 6. Hosting model and the two DI containers

The app is a Blazor Web App. The host serves the API, the Identity pages (server-rendered Razor
components under `Components/Account/`), and the WebAssembly client. Application pages are all
`@rendermode InteractiveWebAssembly` with `@layout MainLayoutClient`.

| Container | File | Registers |
|---|---|---|
| Server | [`StockManagement/StockManagement/Program.cs`](../../StockManagement/StockManagement/Program.cs) | Identity, services, repositories, AutoMapper, `DatabaseLoggerProvider`, controllers, **and** a server-side `ClientXxxDataService` for every client data service interface |
| WebAssembly | [`StockManagement/StockManagement.Client/Program.cs`](../../StockManagement/StockManagement.Client/Program.cs) | The real HTTP data services, `GlobalSettingsService`, `ErrorNotificationService`, `HttpClient` named `WebAPI` with the host base address |

### Prerender stubs

Pages are prerendered on the server before WebAssembly takes over, so every interface a page
injects must resolve on the server too. The server registrations in `ClientDataServices/` are
**stubs: every method throws `NotImplementedException`** — all twenty of them. This is
deliberate. Pages guard their loading with:

```csharp
if (JSRuntime is IJSInProcessRuntime)   // true only in the browser
{
    await LoadData();
}
```

so the stub is resolved but never called. When adding a page: register the real service in the
client `Program.cs`, register a stub in the server `Program.cs`, and guard the load.

### Layouts

- `MainLayoutClient` (client) — sidebar `NavMenu`, `ErrorDisplay` (subscribes to
  `ErrorNotificationService`), and "Client Version: x.y.z" read from configuration `Version`.
- `MainLayout` (host) — used by the server-rendered Identity pages, with `NavMenuServer`.
- `Routes.razor` uses `AuthorizeRouteView`; unauthenticated users get `RedirectToLogin`, which
  force-loads `Account/Login?returnUrl=…`.

### Navigation

[`NavMenu.razor`](../../StockManagement/StockManagement.Client/Shared/NavMenu.razor) has three
groups: top-level stock screens (Stock Report, Sales Report, Sales Insights, Sales, Delivery Notes,
New Stock In, Activities, *Owner's Spreadsheet*), a collapsible **Finance Options** group, and a
collapsible **Settings Options** group. The brand text and the owner's-spreadsheet label come from
`GlobalSettingsService` (business name, owner name). Routes are kebab-case; `/` is the Stock Report.

---

## 7. Cross-cutting conventions

### 7.1 Dates

Transaction, sale, stock-order and batch purchase dates are **calendar dates, not instants**:
`DATE` in SQL (`finance.Transaction.Date`, `finance.TransactionDetail.Date`, `dbo.StockSale.Date`,
`dbo.StockOrder.Date`, `dbo.Activity.ActivityDate`, `finance.InventoryBatch.PurchaseDate`).
`CreateDate` / `AmendDate` are `DATETIME` audit timestamps. (`dbo.DeliveryNote.Date` is still
`DATETIME`.)

- **Every** `PostAsJsonAsync` / `PutAsJsonAsync` uses
  [`ApiJson.Options`](../../StockManagement/StockManagement.Client/Services/ApiJson.cs), which
  writes `DateTime` as `yyyy-MM-ddTHH:mm:ss` with no offset and reads it back as
  `DateTimeKind.Unspecified`. Without it, Blazor WASM sends browser-local time; during British
  Summer Time the UTC container shifts midnight back to 23:00 the previous day. That bug silently
  stored 42 sale receipts a day early and was invisible all winter. Script
  `Scripts/V2.1.0/1. Fix BST dates and convert to DATE.sql` repaired the data.
- Query-string dates are formatted `yyyy-MM-dd`.
- Report date ranges in SQL are half-open: `>= @FromDate AND < DATEADD(DAY, 1, @ToDate)`. Never
  `<= DATEADD(DAY, 1, @ToDate)`.
- New records default their date from `IJavascriptMethodsService.GetLocalDateTimeAsync()` (the
  browser's clock) or `DateTime.Today`.

### 7.2 Culture

Both `Program.cs` files set `DefaultThreadCurrentCulture` / `UICulture` to **en-GB**. The client
loads all globalization data (`BlazorWebAssemblyLoadAllGlobalizationData`). Dates display UK
style and currency as £. Preserve this when formatting or parsing.

### 7.3 Soft delete and audit

Nothing is ever physically deleted. `*_Delete` procs set `Deleted = 1`; every load filters it out.
`dbo` tables carry `AmendUserID` / `AmendDate`; `finance` tables carry the full
`CreateUserId / CreateDate / AmendUserId / AmendDate` set.

### 7.4 `@CurrentUserId` is audit, not authorization

Every mutating proc takes `@CurrentUserId` and stamps it into the audit columns. **No stored
procedure checks it** — there is no per-user or per-role data scoping anywhere. Authorization is
"signed in or not", enforced by `[Authorize]` on the controllers and `AuthorizeView` /
`AuthorizeRouteView` in the UI.

### 7.5 Seeded ids are part of the schema

Several lookup tables use non-identity, seeded ids that C# enums and stored procedures hard-code:
actions, contact types, settings, account types, transaction types, inventory batch statuses, the
stock room location (`Location.Id = 1`) and a handful of ledger accounts (3, 4, 6, 8, 9, 10, 110).
See [Database/Overview.md](Database/Overview.md#3-hard-coded-ids) for the full list. Changing any of
them is a schema change.

---

## 8. Error handling and logging

| Where | Mechanism |
|---|---|
| Stored procedures | `BEGIN TRY / CATCH`, `ROLLBACK`, insert into `dbo.ErrorLog` (proc name, number, line, message, user), `@Success = 0`. Some re-raise with `RAISERROR`. |
| Repositories | Throw `UnauthorizedAccessException` when `@Success` is false; SQL exceptions propagate. |
| Controllers | `logger.LogError(ex, …)` and return `ApiResponse { Success = false, ErrorMessage }` or `BadRequest()`. |
| Server logging | `DatabaseLoggerProvider` / `DatabaseLogger` ([Services/](../../StockManagement/StockManagement/Services/)) — logs **Error and above** to `dbo.ErrorLog` via `IErrorLogService` → `dbo.ErrorLog_Create`, fire-and-forget on a background task with its own DI scope. The user id comes from `UserContextAccessor` (the `NameIdentifier` claim). |
| Client | `GenericDataService` → `ErrorNotificationService.OnError` → `ErrorDisplay` component in the layout. Pages also hold their own `ErrorMessage` for inline display. |

---

## 9. PDFs

All PDFs are generated server-side with QuestPDF and served from
[`PdfController`](../../StockManagement/StockManagement/ApiControllers/PdfController.cs)
(`api/Pdf/...`). Documents live in `StockManagement/StockManagement/PdfDocuments/`. Business name,
website and bank details come from `dbo.Setting`; the logo is `wwwroot/images/logo.jpg`. The
client opens a PDF by navigating a new tab to the URL (`JS.InvokeVoidAsync("open", url, "_blank")`)
or by a plain link — the auth cookie travels with it.

| Endpoint | Document | Feature doc |
|---|---|---|
| `invoice/{id}` | `InvoiceDocument` | [StockSales](Features/StockSales.md) |
| `delivery-note/{id}` | `DeliveryNoteDocument` | [DeliveryNotes](Features/DeliveryNotes.md) |
| `stock-report?locationId=` | `StockReportDocument` | [StockAndSalesReports](Features/StockAndSalesReports.md) |
| `profit-and-loss`, `balance-sheet`, `trial-balance`, `stock-valuation`, `stock-reconciliation`, `nominal-ledger`, `income-expenditure`, `owners-account`, `year-end-checks`, `year-end-pack` | `FinanceReportDocument` subclasses | [FinanceReports](Features/FinanceReports.md) |

---

## 10. Build, run and deploy

```bash
dotnet build StockManagement.sln
dotnet run --project StockManagement/StockManagement/StockManagement.csproj
docker compose up -d        # app on :8001, SQL Server 2022 on :8002
```

There is **no test project**.

- **Configuration**: `appsettings.json` holds `ConnectionStrings:DefaultConnection` (LocalDB by
  default; overridden by environment variable in Docker) and `Version`.
- **Container**: [`Dockerfile`](../../StockManagement/StockManagement/Dockerfile) — multi-stage
  build on `mcr.microsoft.com/dotnet/sdk:9.0`, runs on `aspnet:9.0`, exposes port 80.
- **Database**: published from the `.sqlproj` as a DACPAC (schema compare / publish). One-off data
  scripts under `StockManagement.Database/Scripts/Vx.y.z/` are run by hand around a release — see
  [Database/Overview.md](Database/Overview.md#4-deployment-and-release-scripts).
- **Release**: [`PowerShell/Release-StockManagement.ps1`](../../PowerShell/Release-StockManagement.ps1)
  `-Environment Test|Production` checks/applies database updates, builds the image locally and
  pushes it to GitHub Packages (`ghcr.io/drjtechnology/stockmanagement:<Version>`; Production
  re-tags the image already released to Test rather than rebuilding), then sets `APP_VERSION` in
  the server's `.env` and runs `docker compose pull` + `up -d` over SSH, logging to `deploy-logs/`.
  There is no CI. See [Release.md](Release.md).
- **Every release bumps `"Version"`** in `StockManagement/StockManagement/appsettings.json`; it is
  the only indicator of which build is running.

---

## 11. Adding a feature — checklist

1. **SQL**: table(s) in `dbo/` or `finance/`, procs `Entity_Create / _Update / _Delete / _LoadAll`
   with `@Success OUTPUT`, `@Id OUTPUT`, `@CurrentUserId`, soft delete. Add every file to the
   `.sqlproj` (`<Build Include=…>`).
2. **Models**: `XxxDto` (derive `BaseDto`), `XxxEditModel`, `XxxResponseModel`; add maps to
   `MappingProfile`.
3. **Repository**: interface + Dapper implementation.
4. **Service**: interface + implementation.
5. **Controller**: `[Authorize]`, `api/[controller]`, `ApiResponse` for writes.
6. **Client**: `IXxxDataService` + `XxxDataService : GenericDataService<…>`.
7. **Prerender stub**: `ClientXxxDataService` in the host `ClientDataServices/`.
8. **DI**: service + repository + stub in the server `Program.cs`; real data service in the client
   `Program.cs`.
9. **Page**: `Xxx.razor` + `Xxx.razor.cs` (`XxxBase`), `@rendermode InteractiveWebAssembly`,
   `@layout MainLayoutClient`, guarded load, list + Bootstrap modal editor; add to `NavMenu`.
10. **Documentation**: update the relevant files in `Documents/Technical/` (see `CLAUDE.md`).

---

## Documentation map

| Document | Covers |
|---|---|
| [Release.md](Release.md) | Releasing to Test and Production: database checks, GitHub Packages image, server setup |
| [Database/Overview.md](Database/Overview.md) | Database project, schemas, conventions, hard-coded ids, deployment and release scripts |
| [Database/DboSchema.md](Database/DboSchema.md) | `dbo`: stock, documents, settings, logging — tables and procedures |
| [Database/FinanceSchema.md](Database/FinanceSchema.md) | `finance`: ledger, inventory batches, view, table types, reports — tables and procedures |
| [Database/AuthSchema.md](Database/AuthSchema.md) | `auth`: Identity tables and procedures |
| [Features/ProductsAndProductTypes.md](Features/ProductsAndProductTypes.md) | Products, product types, default prices |
| [Features/LocationsAndContacts.md](Features/LocationsAndContacts.md) | Locations (incl. the stock room), contacts, suppliers/customers |
| [Features/Activities.md](Features/Activities.md) | Stock movements, actions, the activity log |
| [Features/InventoryBatches.md](Features/InventoryBatches.md) | FIFO cost batches, moves and reductions, the Inventory page |
| [Features/StockOrders.md](Features/StockOrders.md) | Buying stock: order → payment → receipt |
| [Features/DeliveryNotes.md](Features/DeliveryNotes.md) | Moving stock to a venue, delivery note PDF |
| [Features/StockSales.md](Features/StockSales.md) | Selling stock: sale → confirm → payment → reset, invoice PDF |
| [Features/EventSales.md](Features/EventSales.md) | Phone-first selling at an event from the Stock Room; combined prices |
| [Features/StockAndSalesReports.md](Features/StockAndSalesReports.md) | Stock Report, Sales Report (sales, profit, event expenses), Sales Insights |
| [Features/FinanceLedger.md](Features/FinanceLedger.md) | Chart of accounts, double entry, expenses/income, transactions, owner's spreadsheet |
| [Features/FinanceReports.md](Features/FinanceReports.md) | Year-end reports, report pages, PDF documents, year-end pack |
| [Features/StockValuation.md](Features/StockValuation.md) | Point-in-time stock valuation and stock reconciliation |
| [Features/SettingsAndAuthentication.md](Features/SettingsAndAuthentication.md) | Business settings, Identity, users and roles |
| [Features/FinanceLedgerPortingGuide.md](Features/FinanceLedgerPortingGuide.md) | Porting the ledger to Property Portfolio Manager, FreshBooks migration |
