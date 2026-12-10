# Locations and Contacts

**Where stock is held, and who the business buys from and sells to.**

---

## 1. Locations

`dbo.Location` — `Name`, `Notes`, and an optional `ContactId` linking the location to a customer
contact.

- **`Location.Id = 1` is the stock room.** It is the only place purchased stock arrives
  ([StockOrders](StockOrders.md)) and the source of every delivery note and every action-2 move
  ([DeliveryNotes](DeliveryNotes.md), [Activities](Activities.md)). Stored procedures and
  `vw_InventoryBatchMovement` hard-code it. Never delete or renumber it.
- Every other location is a venue — a gallery, shop or fair — where stock is held on sale or
  return and sold from.
- `ContactId` is the venue's *customer*. On the Stock Sale page, choosing a location sets the
  sale's customer to that contact by default.
- `Notes` are shown on the Stock Report through a notes panel per location group
  (`ShowLocationNotes`), e.g. commission terms or contact details.

| Route | Page | Code path |
|---|---|---|
| `/locations` | `Locations.razor` + `LocationEditModal` | `LocationDataService` → `LocationController` → `LocationService` → `LocationRepository` → `dbo.Location_*` |

---

## 2. Contacts

`dbo.Contact` — `Name`, `ContactTypeId`, `Notes`.

| `ContactTypeId` | `ContactTypeEnum` | Appears in |
|---|---|---|
| 1 | `Supplier` | Stock order supplier list; expense contact list |
| 2 | `Customer` | Sale customer list; location contact; income contact list |
| 3 | `CustomerAndSupplier` | **Both** — `Contact_LoadByType` always includes type 3. Events created on the [Event Sales](EventSales.md) page get this type, so their costs (e.g. a pitch fee) can be entered on the Expenses page and show on the Sales Report. |

Contacts are also the only analysis dimension on ledger lines
(`finance.TransactionDetail.ContactId`), so they appear in the Transactions filter, the
nominal ledger and the income & expenditure listing.

| Route | Page | Code path |
|---|---|---|
| `/contacts` | `Contacts.razor` + `ContactEditModal` | `ContactDataService` → `ContactController` (`GET`, `GET GetByType/{contactTypeId}`, `POST`, `PUT`, `DELETE`) → `ContactService` → `ContactRepository` → `dbo.Contact_*` |

`LookupsModel` carries `SupplierList` and `CustomerList`, each built with `GetByType`.

---

## 3. Things to know

- The Contact table was introduced in V1.8.0, when *venues* were renamed *locations*
  (`Scripts/V1.8.0/Migrate Contact Data.sql`). Older code comments and aliases still say "venue"
  (`ShowLocationNotes(string venuName)`).
- Sales confirmed before the finance module went live have no linked ledger line and therefore
  appear as **"No Customer"** in the sales reports — see
  [StockAndSalesReports](StockAndSalesReports.md).
