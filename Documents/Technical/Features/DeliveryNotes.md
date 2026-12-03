# Delivery Notes

**Moving stock from the stock room to a venue, with a printable delivery note for the venue to
sign.**

---

## 1. Lifecycle

```
 Draft ───────────────────────────▶ Completed
 (header + lines editable)          DeliveryCompleted = 1
                                    • batches moved stock room → venue (FIFO)
```

| State | Database effect |
|---|---|
| **Draft** | Each line inserts a `DeliveryNoteDetail` and an **action-2 activity** ("Move from stock room to") at the destination location, dated the note date. Header edits re-date and re-locate those activities. **No stock moves yet.** |
| **Complete Delivery** | The page sets `DeliveryCompleted = true` and saves the header. `dbo.DeliveryNote_Update` detects the 0 → 1 transition and, for every line, calls `finance.InventoryBatch_MoveQuantity` from location 1 to the note's location, linking the movement to the line's activity. If any line has insufficient **Active** stock in the stock room the whole update rolls back. |

After completion the header (date, location), *Save*, *Add Product* and *Delete* are disabled.

> The per-line **Edit / Delete buttons are not disabled** on a completed note. Deleting a line
> after completion soft-deletes the line and its activity but does **not** move the stock back —
> to return stock, record an action-3 activity instead ([Activities](Activities.md)).

---

## 2. The PDF

*Print Delivery Note* opens `GET api/Pdf/delivery-note/{id}` in a new tab.
[`DeliveryNoteDocument`](../../../StockManagement/StockManagement/PdfDocuments/DeliveryNoteDocument.cs)
renders the business header and logo (from `dbo.Setting`), the destination location, the date,
and the lines (product type, product, quantity). It is available as soon as the note has lines,
before or after completion.

---

## 3. Screens

| Route | Page |
|---|---|
| `/delivery-note-list` | `DeliveryNoteList.razor` — all notes, newest first, with completion status |
| `/delivery-note/{id}` | `DeliveryNote.razor` + `DeliveryNoteDetailEditModal` — `id = 0` creates a new note |

---

## 4. Code path

| Layer | Files |
|---|---|
| Client | `IDeliveryNoteDataService` / `DeliveryNoteDataService`; `IDeliveryNoteDetailDataService` / `DeliveryNoteDetailDataService` |
| API | `DeliveryNoteController` — `GET`, `GET {id}`, `POST`, `PUT`, `DELETE {id}`; `DeliveryNoteDetailController` — `POST`, `PUT`, `DELETE {id}`; `PdfController.GetDeliveryNotePdf` |
| Services / repositories | `DeliveryNoteService`, `DeliveryNoteDetailService`, `DeliveryNoteRepository` (`QueryMultipleAsync` for header + lines), `DeliveryNoteDetailRepository` |
| Procedures | `dbo.DeliveryNote_Create`, `_Update`, `_Delete`, `_LoadAll`, `_LoadById`; `dbo.DeliveryNoteDetail_Create`, `_Update`, `_Delete`; `finance.InventoryBatch_MoveQuantity` |
| Models | `DeliveryNoteEditModel`, `DeliveryNoteResponseModel`, `DeliveryNoteDetailEditModel`, `DeliveryNoteDetailResponseModel`, `DeliveryNoteDto`, `DeliveryNoteDetailDto` |

---

## 5. Things to know

- `dbo.DeliveryNote.Date` is `DATETIME`, unlike the other document dates, but the activities it
  writes are `DATE`.
- Deleting a note (only possible before completion in the UI) soft-deletes the header, lines and
  activities; it never reverses a move.
- Stock moved to a venue stays in batches at that venue's location until it is sold
  ([StockSales](StockSales.md)) or returned (action 3).
