# Settings and Authentication

**The business settings that brand the UI and the PDFs, and how users sign in.**

---

## 1. Business settings

`dbo.Setting` is a fixed key/value list. Ids are seeded and mirrored by `SettingEnum`:

| Id | `SettingEnum` | Used by |
|---|---|---|
| 1 | `BusinessName` | Navigation brand text; every PDF header |
| 2 | `BusinessWebsite` | PDF footers |
| 3 | `BankAccountName` | Invoice PDF payment details |
| 4 | `BankAccountNumber` | Invoice PDF payment details |
| 5 | `BankAccountSortCode` | Invoice PDF payment details |
| 6 | `OwnerName` | Navigation label "*<Owner>*'s Spreadsheet" ([FinanceLedger](FinanceLedger.md#6-screens)) |

Settings can only be **edited** — there is no create or delete. A new setting needs a seeded row
(`INSERT` in a release script, as `Scripts/V2.0.7` did for id 6), a `SettingEnum` member, and
handling in `GlobalSettingsService`.

### Screen

`/settings` — `Settings.razor` + `SettingEditModal` (under **Settings Options**):
`SettingDataService` → `SettingController` (`GET`, `PUT`) → `SettingService` → `SettingRepository`
→ `dbo.Setting_LoadAll`, `dbo.Setting_Update(@Id, @SettingValue)`.

### `GlobalSettingsService` (client)

[`GlobalSettingsService`](../../../StockManagement/StockManagement.Client/Services/GlobalSettingsService.cs)
exposes the settings as properties. The first property access triggers a single asynchronous load
of all settings; callers that need the values immediately `await EnsureLoadedAsync()` first
(as `NavMenu` does). The values are cached for the life of the WebAssembly session, so a change
made on the Settings page shows in the menu after a reload.

Server-side, PDFs read settings directly through `ISettingService.GetAllAsync()`. The logo is the
static file `wwwroot/images/logo.jpg`, not a setting.

---

## 2. Authentication

ASP.NET Core Identity, cookie-based, with **custom stores over stored procedures** — no EF Core
`DbContext` at runtime.

### Registration (host `Program.cs`)

```csharp
builder.Services.AddIdentityCore<ApplicationUser>(o => o.SignIn.RequireConfirmedAccount = true)
    .AddUserStore<UserStore>()
    .AddRoles<ApplicationRole>()
    .AddRoleStore<RoleStore>()
    .AddClaimsPrincipalFactory<CustomUserClaimsPrincipalFactory>()
    .AddSignInManager()
    .AddDefaultTokenProviders();
builder.Services.AddSingleton<IEmailSender<ApplicationUser>, IdentityNoOpEmailSender>();
```

- `ApplicationUser` / `ApplicationRole` / `ApplicationUserLoginInfo` live in
  `StockManagement.Models/Dto/Profile/`; keys are `int`. `ApplicationUser` adds `FirstName`,
  `LastName` and `FullName`.
- [`UserStore`](../../../StockManagement/StockManagement/UserManagement/UserStore.cs) and
  [`RoleStore`](../../../StockManagement/StockManagement/UserManagement/RoleStore.cs) delegate to
  `IUserService` / `IRoleService` → `UserRepository` / `RoleRepository` → the `auth.*`
  procedures. Several store methods throw `NotImplementedException` (role membership changes,
  two-factor authenticator and recovery codes, removing external logins) — see
  [AuthSchema](../Database/AuthSchema.md#3-what-is-not-implemented).
- [`CustomUserClaimsPrincipalFactory`](../../../StockManagement/StockManagement/UserManagement/CustomUserClaimsPrincipalFactory.cs)
  adds `FullNameClaimType` and `FirstNameClaimType` claims.
- **Email is a no-op** (`IdentityNoOpEmailSender`). With `RequireConfirmedAccount = true`, a newly
  registered account must be confirmed through the link shown on the *Register confirmation* page
  (the template's no-op-sender behaviour) or by setting `EmailConfirmed` in the database.

### Pages

The Identity UI is the standard Blazor template, server-rendered, under
`StockManagement/StockManagement/Components/Account/` (Login, Register, Manage, …) with
`MainLayout` / `NavMenuServer`. Endpoints such as `Account/Logout` are mapped by
`MapAdditionalIdentityEndpoints()`.

### Authorization

- Authentication state flows to the WebAssembly client with
  `AddAuthenticationStateSerialization()` (server) / `AddAuthenticationStateDeserialization()`
  (client).
- `Routes.razor` uses `AuthorizeRouteView`; an unauthenticated user is sent to
  `Account/Login?returnUrl=…` by `RedirectToLogin`.
- API controllers are `[Authorize]` (except `TransactionController` — see
  [Architecture](../Architecture.md#52-controllers)).
- `NavMenu` shows Register / Login when signed out, and the full menu plus *Manage* and *Logout*
  when signed in.
- **There are no roles or per-user permissions in use.** Every signed-in user can see and change
  everything. `@CurrentUserId` is passed to every mutating stored procedure but only stamped into
  audit columns.

### The current user on the server

| Need | Use |
|---|---|
| The `ApplicationUser` in a controller | `IdentityUserAccessor.GetRequiredUserAsync(HttpContext)` — redirects to `Account/InvalidUser` if the user cannot be loaded |
| Just the id, outside a controller | `IUserContextAccessor.GetCurrentUserId()` — reads the `NameIdentifier` claim; used by `DatabaseLogger` |
