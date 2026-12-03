# Products and Product Types

**The two reference lists that together identify every item of stock.**

---

## 1. Concepts

- A **product** is a design — an individual artwork or item (`dbo.Product`).
- A **product type** is the format it is sold in — original, print, card, etc.
  (`dbo.ProductType`) — with an optional **default cost price** and **default sale price**.

Stock is always held, moved, bought and sold as the pair **(ProductId, ProductTypeId)**. The same
product can exist as several types (an original and its prints), each with its own quantities and
batches.

### Where the default prices are used

| Price | Used by |
|---|---|
| `DefaultCostPrice` | Pre-fills each line's unit price when recording payment for a stock order ([StockOrders](StockOrders.md)); the user can override it |
| `DefaultSalePrice` | Pre-fills each line's unit price when confirming a sale ([StockSales](StockSales.md)); and is the *market value* in the stock valuation ([StockValuation](StockValuation.md)) — read as it is **today**, not historically |

`ProductTypeId = 2` (cards) is special-cased by `Report_Stock`, which shows cards in the stock
room even at zero quantity.

---

## 2. Screens

| Route | Page | Pattern |
|---|---|---|
| `/products` | `Pages/Products.razor` + `ProductEditModal` | List + modal, create/edit/delete |
| `/producttypes` | `Pages/ProductTypes.razor` + `ProductTypeEditModal` | List + modal, includes the two default prices |

Both are under **Settings Options** in the navigation menu.

---

## 3. Code path

| Layer | Products | Product types |
|---|---|---|
| Client service | `ProductDataService` (`GenericDataService`, `"Product"`) | `ProductTypeDataService` (`"ProductType"`) |
| Controller | `ProductController` — `GET`, `POST`, `PUT`, `DELETE {id}` | `ProductTypeController` — same |
| Service | `ProductService` | `ProductTypeService` |
| Repository | `ProductRepository` | `ProductTypeRepository` |
| Procedures | `dbo.Product_Create / _Update / _Delete / _LoadAll` | `dbo.ProductType_Create / _Update / _Delete / _LoadAll` |
| Models | `ProductEditModel`, `ProductResponseModel`, `ProductDto` | `ProductTypeEditModel`, `ProductTypeResponseModel`, `ProductTypeDto` |

Both lists are also delivered in `LookupsModel` (`GET api/Lookups`), which almost every other page
loads once for its drop-downs.

---

## 4. Things to know

- Deleting is a soft delete. A deleted product or type disappears from drop-downs and reports
  that join on `Deleted = 0`, but its history (activities, batches, ledger postings) remains.
- There is no uniqueness constraint on names.
- `ProductName` and `ProductTypeName` are `NVARCHAR(50)`.
