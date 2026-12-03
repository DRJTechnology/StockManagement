# `auth` Schema

**ASP.NET Core Identity storage, accessed through stored procedures by custom user and role
stores.** How sign-in works end to end is in
[SettingsAndAuthentication](../Features/SettingsAndAuthentication.md).

Source: [`StockManagement.Database/auth/`](../../../StockManagement.Database/auth/)

---

## 1. Tables

The tables are the standard Identity shape, moved into the `auth` schema, with **`INT` identity
keys** instead of string GUIDs and two extra user columns.

| Table | Key | Notes |
|---|---|---|
| `auth.AspNetUsers` | `Id INT IDENTITY` | Standard Identity columns plus **`FirstName`, `LastName`** (`NVARCHAR(128)`). The `Id` is what every `@CurrentUserId` / `AmendUserID` in `dbo` and `finance` refers to (no foreign key is declared). |
| `auth.AspNetRoles` | `Id INT IDENTITY` | `Name`, `NormalizedName`, `ConcurrencyStamp` |
| `auth.AspNetUserRoles` | (`UserId`, `RoleId`) | |
| `auth.AspNetUserLogins` | (`LoginProvider`, `ProviderKey`) | External logins |
| `auth.AspNetUserClaims` | `Id` | Not used by the stores |
| `auth.AspNetRoleClaims` | `Id` | Not used by the stores |
| `auth.AspNetUserTokens` | (`UserId`, `LoginProvider`, `Name`) | Not used by the stores |

There are no audit or `Deleted` columns here; `UserDelete` is a real delete.

---

## 2. Stored procedures

Naming in this schema has **no underscore** (`UserLoadById`, not `User_LoadById`) and no
`@Success` / `@CurrentUserId` parameters.

| Procedure | Called by (`UserRepository` / `RoleRepository`) |
|---|---|
| `UserCreate` (`@Id OUTPUT`, all user columns) | `UserStore.CreateAsync` |
| `UserUpdate` | `UserStore.UpdateAsync` |
| `UserDelete(@UserId)` | `UserStore.DeleteAsync` |
| `UserLoadById`, `UserLoadByUserName`, `UserLoadByEmail` | `FindByIdAsync`, `FindByNameAsync`, `FindByEmailAsync` |
| `UserLoadByLoginProvider(@LoginProvider, @ProviderKey)` | `FindByLoginAsync` |
| `UserLoginLoadByUserId`, `UserLoginProviderCreate` | `GetLoginsAsync`, `AddLoginAsync` |
| `UserIsInRole(@Result OUTPUT, @UserId, @RoleName)` | `IsInRoleAsync` |
| `RoleCreate`, `RoleUpdate`, `RoleLoadById`, `RoleLoadByName`, `RoleLoadByUserId` | `RoleStore`, `GetRolesAsync` |

The user/role lookups take the **normalized** name or email.

---

## 3. What is not implemented

`UserStore` and `RoleStore` throw `NotImplementedException` for:

- `AddToRoleAsync`, `RemoveFromRoleAsync`, `GetUsersInRoleAsync` — role membership is managed
  directly in `auth.AspNetUserRoles`;
- `RemoveLoginAsync`;
- the authenticator-key and recovery-code stores (`SetAuthenticatorKeyAsync`,
  `GetAuthenticatorKeyAsync`, `ReplaceCodesAsync`, `RedeemCodeAsync`, `CountCodesAsync`) — so the
  two-factor pages under *Manage* will fail;
- `RoleStore.DeleteAsync`.

No part of the application currently checks roles. Before using any of these, add the procedure
and implement the store method.
