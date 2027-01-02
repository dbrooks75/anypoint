# Flow Designs

> **Status (2026-10-16)**: the Jewelry, Petroleum and BiWeeklyPayroll one-time conversions are done and in production. Their load, import, delete and cleanup flows (sections 0–12) are retired and kept here for reference only; the one exception is **`JewelryUpdates`** (section 13), which is still in use for maintaining live Jewelry accounts. Active development is **Elevator** (section 14).

## 0. Source Data Pipeline (Client Files → Access → CSV Export)

Upstream of every Mule flow in this file: how the client's raw data becomes the CSVs the flows actually read. Two distinct legs, in and out of Access — don't conflate their formats:

**General shape, across all work units**: client files arrive as pipe-delimited `.unl` (no header row) → opened in Excel, reheadered, saved as `.csv` → imported into Access for analysis/prep → Access queries produce the CSVs the Mule flows actually consume, exported via an Access form button, with the `LoadReadyFlag*.csv` sentinel written last. **Each work unit has its own Access database** (Jewelry, Petroleum, BiWeekly are separate databases, not separate tables in one).

**`ExportCandidates` table + `IsExported` flag** — each work unit's Access database has an `ExportCandidates` table that joins against the other source tables, with an `IsExported` flag used to limit which records get included in a given export run. This is how test runs with a small number of accounts (e.g. the 2-account batch test that surfaced the `AddSentInvoice` bug) get scoped — not a separate test database, just fewer rows flagged for export in the same one.

**Access import settings** — when importing a prepared `.csv` into Access, check **"First Row Contains Field Names"** and set **Text Qualifier = `"`**. Easy to miss/default-wrong on Access's import wizard; get these wrong and either the header row imports as a data row, or quoted fields (e.g. an address containing a comma) split incorrectly.

**Plate/reg number columns must be imported as Text, not Number** — e.g. `reg_plate_no1` (and by extension the rest of the `reg_truck_numbN`/`reg_plate_numbN` slot columns, see Petroleum vehicles section) needs its Access field type set to Text. Left as Number, Access/Excel auto-typing silently strips leading zeros and mangles any non-numeric plate values — a classic Access import gotcha, not specific to this one column.

**More Text-not-Number import fields (Petroleum)**: `bank_no` in `MercARHis`, `check_no` in `MercAR` — same leading-zero/mangling risk as the plate columns above. (`MercARHis` confirms the historical counterpart of `MercAR` is a distinct table, combined via `SourceFileType` — same pattern as `MercStd`/its historical counterpart, see SourceFileType note in section 6.)

### Incoming leg — client files → Access
The client's **initial** data delivery (covering all work units — Jewelry, Petroleum, BiWeekly) was one `.xlsx` file per source table, each with a header row. **Going forward**, incoming files arrive as **`.unl`, pipe-delimited, no header row** instead — same column shape as the originals otherwise. This only affects how these files get imported into Access; it does not touch the Mule-facing CSVs (see outgoing leg below).

Since the `.unl` files have no header row, importing them requires a reheadering step:
1. ~~Open the `.unl` file in Excel (pipe-delimited).~~
2. ~~Add the column names back, matching the original (headered) source file for that table.~~
3. ~~Add a `SourceFileType` column, hardcoded per source file (not derived from any column in the data) — e.g. `"Current"` for `LaborStd`, `"Historical"` for `LaborStdHis`.~~
4. ~~Save as `.xlsx`.~~

Steps 1-4 (manual Excel reheadering) are superseded for LaborStd by the **`ImportSourceData`** Mule flow — see subsection below. It reads the raw pipe-delimited files directly, assigns column names positionally, adds `SourceFileType`, and writes the combined result as `.csv` (not `.xlsx` — CSV avoids the memory overhead of building an xlsx workbook in memory, see note below). This is what section 2 refers to as the `SourceFileType` column distinguishing merged Current/Historical records once these land in the combined `LaborStd`/`LaborAR` Access tables.

**For every other source table** (Petroleum's `MercStd`/`MercAR`, `TrucksReg`/`TrucksHis`, etc. — anything `ImportSourceData` doesn't cover), steps 1-4 still apply manually: reheader in Excel, and **remember to add the `SourceFileType` column by hand** (hardcoded `"Current"`/`"Historical"` per source file) before importing into Access — it's not derived from any column in the data, so it's easy to forget since `ImportSourceData` does this automatically for LaborStd.

5. Import the resulting `.csv` into a **`_raw` staging table** (e.g. `LaborStd_raw`), not the final table directly — the final table (e.g. `LaborStd`) has an AutoNumber (counter) primary key field, which a direct import can't populate/reconcile against.
6. Run an append query to copy rows from the `_raw` staging table into the final table (e.g. `LaborStd_raw` → `LaborStd`), letting Access assign the AutoNumber key as rows are appended.

### Jewelry initial source load — confirmed steps (2026-07-20)
The client's initial-delivery `.xlsx` files (headered, one per table — see "Incoming leg" above) load **directly** into the four Jewelry Access tables, no `_raw` staging table/append query — unlike steps 5-6 above, which apply to the ongoing `.unl`-based incoming leg, not this one-time initial delivery. Each import lets Access auto-assign the AutoNumber `ID` primary key directly on the real table.

Per-table steps: delete the existing table first (if re-running), save the source `.xlsx` as `.csv` (client requires `.csv`, not `.xlsx`, for security reasons), then import via External Data → New Data Source → From File → Text File — Comma delimited, `"` text qualifier, "First Row Contains Field Names" checked, letting Access create the `ID` primary key. After import, add a `SourceFileType` column by hand in Access for every table (`Current` for `LaborStd`/`LaborAR`, `Historical` for `LaborStdHis`/`LaborARHis`) — same manual-add convention as the general process above.

1. **`LaborStd.xlsx`** (`SourceFileType = "Current"`): delete the existing `LaborStd` table → save as `LaborStd.csv` → import → table `LaborStd`.
2. **`his_laborSTD.xlsx`** (`SourceFileType = "Historical"`): change the `zip` column to Text type before saving (leading-zero truncation, same risk as the Text-not-Number fields noted above) → save as `LaborStdHis.csv` → import → table `LaborStdHis`.
3. **`Labor_ar.xlsx`** (`SourceFileType = "Current"`): change `bank_no`, `check_no`, `mo_ord_no` to Text type before saving (same leading-zero/mangling risk) → save as `LaborAr.csv` → import → table `LaborAR`.
4. **`his_labor_ar.xlsx`** (`SourceFileType = "Historical"`): save as `LaborArHis.csv` → import → table `LaborARHis`.

This is the complete table list for Jewelry's initial source load — no other tables.

### `ImportSourceData` flow — automated reheadering (LaborStd)
Reads the two raw pipe-delimited LaborStd files, tags each with the right `SourceFileType`, combines them, and writes one `.csv` — replacing manual steps 1-4 above.

**Why CSV and not xlsx**: the first version of this flow output xlsx and threw `OutOfMemoryError: Java heap space` on a 14MB/200KB input pair — not a data-volume problem, but because the underlying POI library builds the whole xlsx workbook as an in-memory object tree (every cell/row/style as a Java object), which commonly balloons far past the raw file size, easily exceeding Studio's default embedded-runtime heap. DataWeave's CSV writer has no such overhead. Since Access can import `.csv` just as easily as `.xlsx`, there was no reason to keep fighting the xlsx writer.

**Source files** (pipe-delimited, no header row):
| File | SourceFileType |
|---|---|
| `laborstd.txt` | `Current` |
| `his_lab.txt` | `Historical` |

**Column order** — same 30 columns as the `labor_std.csv` Column Reference in section 2 (Index 1-30, `fein` → `batchid`), minus `id` (Access-assigned AutoNumber, not present in the raw file) and minus `SourceFileType` (added by this flow, not present in the raw file).

**Trigger**: `On New or Updated File`, same pattern as `LoadReadyFlag.csv` in section 2 — an Access form button writes a sentinel file once `laborstd.txt`/`his_lab.txt` are both in place, and that arrival starts the flow. Simpler for you to fire from an Access button than an HTTP call.

### On New or Updated File Settings
- Directory: `C:\data\`
- File Name Pattern (Matcher): `SourceDataReadyFlag.csv`
- Min Size: `1` (same reason as `LoadReadyFlag.csv` — `0` only picks up empty files; the flag file needs at least a byte of real content, e.g. a timestamp, not a zero-byte touch file)
- Polling interval: `10` seconds

Since the trigger event's payload is `SourceDataReadyFlag.csv` itself, not the data files, the flow starts with explicit **File Read** operations for both `.txt` files rather than relying on the trigger payload (same reasoning as `LoadReadyFlag.csv` in section 2).

**File paths** — everything in the same `C:\data\` folder the Salesforce load flow already polls. Output is named `LaborStd_raw.csv`, **not** `LaborStd.csv` — that name is already taken by the Salesforce load flow's poller (section 2), and this file has different contents anyway (it's the reheadered import feed for the `LaborStd_raw` staging table, not the finished Access export):
- Read: `C:\data\laborstd.txt`, `C:\data\his_lab.txt`
- Write: `C:\data\LaborStd_raw.csv`

**Flow Structure (Studio build steps):**
```
Flow: ImportSourceData
On New or Updated File (C:\data\, SourceDataReadyFlag.csv)

File Read (Path: C:\data\laborstd.txt)
  → On the Transform Message step's **Input** panel, explicitly define metadata for `payload` as CSV with `header: false`, `separator: "|"` — a `.txt` extension doesn't auto-detect as CSV the way `.csv` does, so without this the payload arrives as a raw String and `map` throws "expects Array, got String" (hit this during testing). Once defined, Studio parses each row into an object with generic keys (`column_0`, `column_1`, ...).
  → Set Variable: sourceFileType = "Current"
  → Transform Message (transform-laborstd-raw-name.dwl — operates on `payload` directly, now a pre-parsed Array; assigns the 30 real column names positionally via `row pluck $`, which reads values in column order regardless of the generic `column_N` keys Studio assigned; appends SourceFileType from vars.sourceFileType)
  → Set Variable: currentRows = payload

File Read (Path: C:\data\his_lab.txt)
  → Set Variable: sourceFileType = "Historical"
  → Transform Message (transform-laborstd-raw-name.dwl — same transform, reused; SourceFileType comes out "Historical" this time since it reads vars.sourceFileType)
  → Set Variable: historicalRows = payload

Transform Message (transform-laborstd-combine-export.dwl — vars.currentRows ++ vars.historicalRows, output application/csv)
File Write (Path: C:\data\LaborStd_raw.csv)

File Move: C:\data\laborstd.txt → C:\data\processed\
File Move: C:\data\his_lab.txt → C:\data\processed\
```
Archived last, same convention and reasoning as `LaborStd.csv`/`LaborAR.csv` in section 2 — if the flow errors out partway, the raw files are still sitting in `C:\data\` for investigation/retry rather than already relocated.

### Combine + Load Process (per work unit)
1. Current and historical datasets for a given table (e.g. `LaborStd` + `HisLaborStd`) are combined and loaded into Access, with `SourceFileType` (`Current` or `Historical`) set per source table as part of the load.

### Jewelry ongoing load/export procedure (Access, confirmed 2026-08-06)
The recurring, day-to-day version of this process (distinct from the one-time "Jewelry initial source load" above, which only covered the client's first delivery) — run from the Jewelry Access database's `Form1`:

1. **Form1 → Import Source Data tab → "Import All Files"** — reads `laborstd.txt`/`his_lab.txt` in (via the `ImportSourceData` Mule flow above), producing `LaborStd`/`LaborAR`, each already containing both Current and Historical rows (`SourceFileType`-tagged).
2. **Delete the `LaborStdExportCandidates` table.**
3. **Run the `LoadLaborStdExportCandidates` query** to re-create `LaborStdExportCandidates` from the freshly-imported data.
4. **Run the `CheckForCurrentHistoricalDupes` query** — checks whether any `jobno` appears in both Current and Historical.
5. **Mark records for export** — set `IsExported` on the rows in `LaborStdExportCandidates` that should go out in this run (see "`ExportCandidates` table + `IsExported` flag" note above — this is how a scoped/test-sized export run gets limited to a subset of accounts).
6. **Form1 → Exports tab → "Export LaborStd and LaborAR."**

### Outgoing leg — Access → Mule flow folder
2. An Access form has one **export button per work unit** (currently only Jewelry exists) that dumps the relevant tables to **CSV** (unchanged format — still comma-delimited with a header row, matching section 2's Reader Configuration) in the folder the Anypoint flow polls. For Jewelry, the button exports `LaborStd.csv`, then `LaborAR.csv`, then the `LoadReadyFlag.csv` sentinel last (order matters — see section 2's Trigger File notes on why the flag file is written only once both data files are fully in place).
3. A separate button on the same form generates `AccountDeletes.csv` (see section 1). The delete flow's Salesforce-side logic is generic across work units — only the Access query that produces the company-name list changes. Currently there's one button/query; **planned improvement**: split into one button + one query per work unit (Jewelry/Petroleum/BiWeekly) rather than one query that has to be edited per run, to make testing each work unit independently easier.

---

## 1. Delete Flow — Remove Records by Company Name

Reads a CSV of company names and deletes all related Salesforce records in the correct order (children before parents).

### Trigger File
`C:\data\AccountDeletes.csv` — one column: `CompanyName`

**TODO (user, 2026-12-29)**: this section is out of date. The flow now deletes by Id: `AccountDeletes.csv` has one column, `AccountId`, not `CompanyName`. Still to do: (1) update the Flow Structure below from Studio (Configuration XML of the first few `RemoveAccounts` steps); (2) check whether anything still sets `vars.companyName`, which the log entries use, or log `accountId` instead; (3) consider a Choice on `#[!isEmpty(vars.accountId)]` that logs and skips blank rows. A file without the `AccountId` column stopped the run on 2026-12-29 (`invalid ID field: null`).

### Flow Structure
```
On New or Updated File (C:\data\, AccountDeletes.csv)
  → Transform Message (parse CSV to Java list)
  → For Each (loop over company names)
      → Set Variable (companyName = #[payload.CompanyName replace "'" with "\\'"])
      → Salesforce Query: SELECT Id FROM Account WHERE Name = ':companyName'
          (Parameters: #[{companyName: vars.companyName}])
      → Set Variable (accountId = payload[0].Id)
      → Salesforce Query: SELECT Id FROM Invoice__c WHERE Account__c = :accountId
          (Parameters: #[{accountId: vars.accountId}])
      → For Each (loop over invoices)
          → Set Variable (invoiceId)
          → Salesforce Query: SELECT Id FROM Payment__c WHERE Invoice__c = :invoiceId
              (Parameters: #[{invoiceId: vars.invoiceId}])
          → Salesforce Delete (Payment__c) → [Delete Result & Log Pattern → logEntries, object: "Payment__c"]
          → Salesforce Query: SELECT Id FROM InvoiceLine__c WHERE Invoice__c = :invoiceId
              (Parameters: #[{invoiceId: vars.invoiceId}])
          → Salesforce Delete (InvoiceLine__c) → [Delete Result & Log Pattern → logEntries, object: "InvoiceLine__c"]
          → Salesforce Delete (Invoice__c) → [Delete Result & Log Pattern → logEntries, object: "Invoice__c"]
      → Salesforce Query: SELECT Id FROM Business_License_Application__c WHERE Account__c = :accountId
          (Parameters: #[{accountId: vars.accountId}])
      → For Each (loop over BLAs — this loop already existed, with its own
          Salesforce Delete (Business_License_Application__c) at the end;
          the two new steps below just get inserted before that delete)
          → Set Variable (blaId)
          → Salesforce Query: SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :blaId
              (Parameters: #[{blaId: vars.blaId}])
          → Salesforce Delete (ContentNote, Ids = extracted ContentDocumentId list — see note below) → [Delete Result & Log Pattern → logEntries, object: "ContentNote"]
          → Salesforce Delete (Business_License_Application__c) (pre-existing step) → [Delete Result & Log Pattern → logEntries, object: "Business_License_Application__c"]
      → Salesforce Query: SELECT Id, AddressId__c FROM PartyAddress__c WHERE PartyId = :accountId
          (Parameters: #[{accountId: vars.accountId}]) → Set Variable: partyAddressIds, addressIds
      → Salesforce Query: SELECT ParentId FROM Address__c WHERE Id IN (:addressIds)
          (Parameters: #[{addressIds: vars.addressIds}]) → Set Variable: locationIds
      → Salesforce Delete (PartyAddress__c, Ids = vars.partyAddressIds) → [Delete Result & Log Pattern → logEntries, object: "PartyAddress__c"]
      → Salesforce Delete (Address__c, Ids = vars.addressIds) → [Delete Result & Log Pattern → logEntries, object: "Address__c"]
      → Salesforce Delete (Location, Ids = vars.locationIds) → [Delete Result & Log Pattern → logEntries, object: "Location"]
      → Salesforce Query: SELECT Id FROM AccountContactRelation WHERE AccountId = ':accountId' AND IsDirect = false
          (Parameters: #[{accountId: vars.accountId}])
          (**corrected 2026-07-29**: `AND IsDirect = false` is required — `IsDirect = true` rows are
          the Contact's actual `AccountId` relationship, and Salesforce throws `INVALID_OPERATION`
          ("A direct relationship can't be deleted...") if you try to delete one directly; only
          reassigning `Contact.AccountId` or deleting the Contact itself removes it. Only the
          `IsDirect = false` rows this restructure explicitly creates for matched contacts are
          deletable this way.)
      → Salesforce Delete (AccountContactRelation) → [Delete Result & Log Pattern → logEntries, object: "AccountContactRelation"]
      → Salesforce Query: SELECT Id FROM Contact WHERE AccountId = ':accountId'
          (Parameters: #[{accountId: vars.accountId}]) → Transform Message: extract Id list → Set Variable: candidateContactIds
      → Set Variable: deletableContactIds = []
      → For Each (Collection: #[vars.candidateContactIds])
          → Set Variable: candidateContactId = #[payload]
          → Salesforce Query: SELECT Id FROM AccountContactRelation WHERE ContactId = ':candidateContactId' AND AccountId != ':accountId'
              (Parameters: #[{candidateContactId: vars.candidateContactId, accountId: vars.accountId}])
              (**corrected 2026-07-29**: checks for relations to a genuinely *different* account,
              rather than "any remaining rows" — since `IsDirect = true` rows are never deleted above,
              a Contact solely owned by *this* account would still show its own direct relationship
              row and wrongly look "still shared" under the old "any remaining rows" check)
          → Choice
              When #[sizeOf(payload default []) == 0]:
                  → Set Variable: deletableContactIds = (vars.deletableContactIds default []) ++ [vars.candidateContactId]
              Otherwise: (2026-07-29 — still linked to another account via AccountContactRelation,
                  don't delete, but log it so it's visible in delete_log.csv)
                  → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                        companyName: vars.companyName, object: "Contact", status: "Skipped - Still Linked",
                        salesforce_id: vars.candidateContactId, error_code: null,
                        error_message: "Contact still linked to another account via AccountContactRelation, not deleted"
                    }]
      → Salesforce Delete (Contact, Ids = vars.deletableContactIds) → [Delete Result & Log Pattern → logEntries, object: "Contact"]
      → Salesforce Delete (Account_Status__c) → [Delete Result & Log Pattern → logEntries, object: "Account_Status__c"]
      → Salesforce Delete (Entity_Identifier__c) → [Delete Result & Log Pattern → logEntries, object: "Entity_Identifier__c"]
  → Choice
      When #[sizeOf(vars.logEntries default []) > 0]:
          → Set Variable: logFilename = #["C:\data\delete_log_" ++ (now() as String {format: 'yyyyMMdd_HHmm'}) ++ ".csv"]
          → File Write: #[vars.logFilename] (overwrite, content — File Write's Content field accepts a full multiline script, so this is written as:
              ```
              %dw 2.0
              output application/csv quoteValues=true
              ---
              vars.logEntries
              ```
              rather than the single-line `as CSV {quoteValues: true}` coercion — same result, different syntax for the writer property (`quoteValues=true` in the `output` directive vs. `{quoteValues: true}` as an inline object literal))
      Otherwise: (skip — nothing was deleted, no log to write)
```

### Delete Order (Important — children must be deleted before parents)
1. Payment__c (child of Invoice__c via Payment__c.Invoice__c)
2. InvoiceLine__c (child of Invoice__c via InvoiceLine__c.Invoice__c)
3. Invoice__c
4. **ContentNote** (new, 2026-07-16, Petroleum; added to BiWeeklyPayroll 2026-08-01 — see note below) — looked up via `ContentDocumentLink.LinkedEntityId = blaId`, not `Account__c` directly. **Correction**: the delete flow already had a `Business_License_Application__c WHERE Account__c = :accountId` query and a per-BLA delete loop before this — the new ContentNote steps just slot into that existing loop (before the existing BLA delete), not a brand-new lookup as originally assumed here.
5. Business_License_Application__c (pre-existing, already handled — not a gap as previously assumed in this doc)
6. **PartyAddress__c** (undocumented until now — already built in Studio) — child of both Account (`PartyId`) and Address__c (`AddressId__c`). Query: `SELECT Id, AddressId__c FROM PartyAddress__c WHERE PartyId = :accountId` → `Set Variable: partyAddressIds` (extracted `Id` list), `Set Variable: addressIds` (extracted `AddressId__c` list). Deleted right before Address__c.
7. Address__c (child of Location via Address__c.ParentId) — `Salesforce Delete (Address__c, Ids = vars.addressIds)`, using the `addressIds` captured in step 6.
8. **Location** (resolved 2026-07-22, previously TODO) — Location has **no field pointing back to Account at all**; the only path is `Address__c.ParentId`, which is only readable *before* Address__c is deleted. So the lookup has to happen right after step 6's query, ahead of the Address__c/PartyAddress__c deletes:
   - Insert **between** step 6's query and the PartyAddress__c/Address__c deletes: `Salesforce Query: SELECT ParentId FROM Address__c WHERE Id IN (:addressIds)` (Parameters: `#[{addressIds: vars.addressIds}]`) → Transform Message: extract `ParentId` list → `Set Variable: locationIds`
   - Then, after Address__c is deleted (step 7): `Salesforce Delete (Location, Ids = vars.locationIds)`
   - Untested so far: this is the first place in the project binding a **list** into a SOQL `IN (...)` clause rather than a single scalar Id — the Key Notes above only cover single-value bind parameters not auto-quoting. Confirm the connector formats a bound List correctly for `IN (...)` before trusting this on a real delete run (test on a BiWeeklyPayroll account first — always exactly 2 Locations/Addresses, a reliable multi-value case).
9. **AccountContactRelation** (new, 2026-07-28) — child of Account (`AccountId`) and Contact (`ContactId`), created by the load flow's lookup-before-create restructure (section 2's `AddContacts`/`AddContactsPetroleum`/`AddContactsBiWeeklyPayroll`, see section 10) whenever a candidate matched an existing Contact instead of creating a new one. Queried via `SELECT Id FROM AccountContactRelation WHERE AccountId = ':accountId' AND IsDirect = false` and deleted — this account's *indirect* relation to that Contact is gone regardless of whether the Contact itself gets deleted next. **`AND IsDirect = false` is required (2026-07-29)** — the `IsDirect = true` row is the Contact's actual `AccountId` relationship and can't be deleted directly (`INVALID_OPERATION: A direct relationship can't be deleted`); only reassigning `Contact.AccountId` or deleting the Contact removes it, which is exactly what step 10 below does when eligible.
10. **Contact, conditionally** (new, 2026-07-28) — this delete flow exists primarily to let the user reset test data while iterating, so unlike everything else in this list, Contact deletion isn't "always delete every child" — a Contact might be legitimately shared across multiple test accounts via `AccountContactRelation` (that's the whole point of the lookup-before-create restructure), and deleting it out from under another account would be wrong. Rule: query `Contact WHERE AccountId = ':accountId'` (this account's *directly*-owned Contacts, not ones only related via `AccountContactRelation`), then for each one, query `AccountContactRelation WHERE ContactId = ':candidateContactId' AND AccountId != ':accountId'` — a hit means this Contact is genuinely tied to some *other* account and must be skipped. Only Contacts with **zero** such rows get deleted. **Corrected 2026-07-29**: originally this checked for *any* remaining `AccountContactRelation` row at all, on the assumption step 9 already cleared this account's own rows — but step 9 can only delete `IsDirect = false` rows (Salesforce blocks deleting the `IsDirect = true` row that represents a Contact's actual `AccountId`, with `INVALID_OPERATION: A direct relationship can't be deleted`), so a Contact solely owned by *this* account would still show its own direct relationship row and never qualify under the old check. Filtering on `AccountId != ':accountId'` instead sidesteps this entirely — it doesn't matter whether step 9 could clear this account's own rows or not. **Skipped Contacts are logged too (2026-07-29)** — `status: "Skipped - Still Linked"`, `salesforce_id` set to the Contact's own Id even though nothing was deleted, so it's visible in `delete_log.csv` rather than silently disappearing from the run's output.
11. Account_Status__c (child of Account via Account_Status__c.Account__c) — added to delete flow
12. Entity_Identifier__c (child of Account) — added to delete flow. Not created by the Mule load flow at all — it's auto-created by a Salesforce trigger (off Account creation, presumably), so it never appeared anywhere in the load design, but still needs cleanup on delete since it's still a real child record of Account
13. (Account deletion TBD)

### Unlink BLA → Business License before deleting (applied in Studio 2026-10-23)
The Business License delete was failing because the BLA still points at it. `BusinessLicenseApplication.LicensePermitNameId` points to the Business License; the load flows set it with an Update after the License is created. The License points back via `Business_License_Application__c`. The user had been deleting these by hand.

The fix is in the per-BLA loop, where the BLA Id is already known, **before the Business License query**:
```
→ Transform Message:
    %dw 2.0
    output application/java
    ---
    { Id: vars.blaId, fieldsToNull: ["LicensePermitNameId"] }
→ Salesforce Update (Type: BusinessLicenseApplication, Records: #[[payload]])
→ (existing) Business License query → gate: non-empty list
    → (existing) Business License transform: payload map (item) -> item.Id
    → (existing) Business License delete
→ (existing) BLA delete
```
**Why before the query:** the Update replaces `payload`. Placed inside the gate, right before the delete, it broke the Business License transform (`payload map (item) -> item.Id`); this was hit in Studio on 2026-10-22. Before the query, it runs for every BLA, which is harmless: clearing an empty field changes nothing.

**Notes:**
- `fieldsToNull` is the SOAP API's way to clear a field. If the connector ever rejects it, use `{ Id: vars.blaId, LicensePermitNameId: null }`.
- If the BLA delete fails, the other direction to clear is the License's `Business_License_Application__c`.

### Delete Result & Log Pattern (added 2026-07-22, apply after every Salesforce Delete above)
Mirrors section 2's Create-side Result & Log Pattern, but Delete's connector response shape was confirmed empirically first rather than assumed — verified in Studio (`Logger: #[payload]` on a real InvoiceLine__c delete) to be:
```json
{"id": null, "items": [{"exception": null, "message": null, "payload": {"success": true, "id": "xxx", "errors": []}, "id": "xxx", "statusCode": null, "successful": true}], "successful": true}
```
Same `items[].exception` envelope as Create, but `id` is directly on each item (no need to dig into `item.payload.id`), and error detail fields (`message`/`statusCode`) appear to exist at both the item level and (presumably) nested inside a populated `exception` object on failure — this sample is a success case, so which one actually populates on failure is still unconfirmed. Written defensively with `default` to cover both:
```
%dw 2.0
output application/java
---
payload.items map (item) -> {
    success: item.exception == null,
    id: item.id,
    errorCode: if (item.exception != null) (item.exception.statusCode default item.statusCode) else null,
    errorMessage: if (item.exception != null) (item.exception.message default item.message) else null
}
```
```
Transform Message: extract results (above)
Set Variable: deleteResult = payload
Set Variable: logEntries = (vars.logEntries default []) ++ ((vars.deleteResult default []) map (r) -> {
    companyName: vars.companyName,
    object: "<ObjectName>",
    status: if (r.success) "Success" else "Failed",
    salesforce_id: r.id,
    error_code: r.errorCode,
    error_message: r.errorMessage
})
```
A single `deleteResult` name is safe to reuse across every delete step (unlike Create's `<thing>Id`/`accountId`/`blaId` variables, which stay alive across many later steps) — it's set, immediately consumed by the very next `logEntries` append, and never referenced again before the next delete overwrites it.
**`default []` on `deleteResult` (2026-12-29)**: without it, Studio flags the append with `Unable to call: ++ with arguments: (Array<Nothing>, Null)`, because it works out that `deleteResult` could be null. It would also fail in a run if it ever were null. Seen on the Invoice Line step; every delete step uses the same line. Variable name changed here from `deleteResults` to match Studio.
**TODO**: trigger one deliberate delete failure (e.g. an already-deleted or nonexistent Id) to confirm whether `message`/`statusCode` populate at `item.exception.statusCode`/`item.exception.message` or directly at `item.statusCode`/`item.message` — the `default` fallback works either way for now, but it's worth nailing down for certain.

`delete_log.csv` column order: `companyName, object, status, salesforce_id, error_code, error_message` — same shape as the load flows' `import_log.csv`, just `companyName`-keyed (the delete flow's natural per-iteration identifier) instead of `jobno`/`licenseno`/`RID`. Timestamped filename (`delete_log_<yyyyMMdd_HHmm>.csv`) uses the same `Set Variable` + File Write Path pattern as the load flows' `import_log.csv` — see the note under "Log payload as JSON" near the end of this doc for why the expression can't go inline in the Path field directly.

**Skip the write entirely if nothing was deleted (added 2026-07-22)**: `#[sizeOf(vars.logEntries default []) > 0]` — same `sizeOf(...) > 0` idiom already used elsewhere in this project (e.g. `transform-account-status.dwl`'s `matchingRows` check). `default []` covers the null case (nothing ever appended), `sizeOf(...) > 0` covers an empty-but-initialized array, so a run that deleted nothing doesn't produce an empty/zero-row CSV.

**Comma-in-value CSV bug, found 2026-07-22**: a real company name with a comma (`"John Doe, Inc."`) split across two columns in the written `delete_log.csv` — `companyName` came out as just `"John Doe"` with `" Inc."` bleeding into the next column — meaning the default `as CSV` writer was not auto-quoting values containing the delimiter. Fixed for `delete_log.csv` by forcing `quoteValues=true` on the writer (full-script form, since Studio's File Write Content field is multiline — see Flow Structure above), which quotes every field regardless of content. **Not yet applied elsewhere** — the three load flows' `import_log.csv` writes (`CleanupJewelry`/`CleanupPetroleum`/`CleanupBiWeeklyPayroll`) use the identical unquoted `vars.logEntries as CSV` pattern, and `error_message` in particular is free-text Salesforce error text that can easily contain a comma, so the same column-shift risk is latent there too. **TODO (cross-work-unit)**: add `{quoteValues: true}` to those three writes as well, next time one of them is touched.

**ContentNote/ContentDocumentLink note (2026-07-16, unconfirmed)**: only `ContentNote` is explicitly deleted above, not `ContentDocumentLink` — deleting a `ContentDocument`/`ContentNote` is expected to cascade-delete its `ContentDocumentLink` rows automatically (standard Salesforce Files behavior), so no separate delete step should be needed for the Link. **Not yet verified against this org** — confirm in testing that the `ContentDocumentLink` row actually disappears once its `ContentNote` is deleted, and add an explicit `ContentDocumentLink` delete step here if it doesn't. Also still open: whether `BusinessLicense`/`Assessment`/`AssessmentQuestionResponse` (children of the BLA, not the Account directly) need their own explicit deletes in this same per-BLA loop, or whether they're master-detail children of the BLA that Salesforce cascade-deletes automatically when the BLA itself is deleted.

### Key Notes
- Use **Set Variable** immediately after each Salesforce Query to save IDs — the payload is overwritten by the next operation
- Salesforce Delete accepts a list of IDs — use Transform Message to extract IDs from query results before passing to Delete
- For Each Collection field can be left empty — defaults to `#[payload]`
- **Mule's `For Each` scope has no built-in per-item variable** — its only configurable fields are Collection, Batch Size, Counter Variable Name, and Root Message Variable Name. The current item just *becomes* `payload` for that iteration. Anywhere this project references `vars.row`, that only works because of an explicit `Set Variable: row = #[payload]` as the very first step inside the loop — add it manually every time, it won't happen on its own. (Bit us once in `AddInvoices` where this step was missing — everything off `vars.row` silently evaluated to null.)
- After Salesforce Create, the ID is at: `#[payload.items[0].payload.id]`
- Salesforce Create Records field: single-object transforms use `#[[payload]]`; list-returning transforms (e.g. Contact) use `#[payload]`
- **Salesforce Query bind parameters are substituted literally — no auto-quoting, no auto-escaping.** Verified empirically: dropping the quotes (`Name = :companyName`) produced `Name = Global Casting USA Inc` on the wire — an unquoted multi-word literal, not a properly quoted string. The connector does not add quotes for String parameters.
  - Keep the quotes in the query template: `Name = ':companyName'`
  - For any bound value that's free text (not a Salesforce Id), escape apostrophes yourself before binding: `#[value replace "'" with "\\'"]` — otherwise a name like `Three A's Polishiing` breaks the string literal and throws an invalid-request-data fault.
  - IDs (`accountId`, `invoiceId`, etc.) never need **escaping** — they're alphanumeric only.
  - **Correction (2026-07-29)**: IDs still need the **quotes** around the bind placeholder, though — confirmed empirically on the new `AccountContactRelation`/`Contact` delete queries (section 1), which failed until written as `AccountId = ':accountId'` rather than `AccountId = :accountId`. This project's existing Id-bound queries (e.g. this section's `Invoice__c WHERE Account__c = :accountId`, `Payment__c WHERE Invoice__c = :invoiceId`) are documented unquoted and were presumably working that way in Studio — **not yet rechecked** whether they actually need quotes too and just haven't been touched/retested since, or whether something specific to the new queries (the `!=` operator, or combining an Id compare with the `IsDirect = false` boolean literal) is what actually triggered this. Default to quoting every bind parameter, Id or not, until this is fully understood.
  - **Escape in place vs. keep a separate variable** — depends on how many times the value is used downstream. In the delete flow, the company name is consumed exactly once (this lookup query) and never referenced again, so it's fine to escape it directly in the same Set Variable that holds it. Contrast with the load flow's `Account.Name`, which feeds the Create payload, the CSV log, etc. — there, escaping in place would corrupt the real data, so any query-bound escaping must go into its own separate variable, never overwriting the source value.

### On New or Updated File Settings
- Directory: `C:\data\`
- File Name Pattern (Matcher): `AccountDeletes.csv`
- Min Size: `1` (do not leave as 0 — it will only pick up empty files)
- Polling interval: `10` seconds

### Transform Message (CSV → Java)
```
%dw 2.0
output application/java
---
payload
```

### Logger (for testing)
Inside the For Each, set Logger message to `#[payload.CompanyName]` to verify CSV is being read correctly.

---

## 2. Combined Load Flow — CSV to Salesforce (labor_std + labor_ar)

### Work Units
The Jewelry work unit has two source files, both exported as CSV from Access:

| File | Description |
|---|---|
| `LaborStd.csv` | Combined current + historical labor records (labor_std and his_labor_std merged) |
| `LaborAR.csv` | Combined current + historical accounts receivable / invoice data (labor_ar and his_labor_ar merged) |

Both files include a `SourceFileType` column (`Current` or `Historical`) to distinguish the merged records.

### Processed File Archiving
After the whole combined flow completes (including the `import_log.csv` write), `LaborStd.csv` and `LaborAR.csv` are moved to `C:\data\processed\` via File Move operations — one per file, at the very end of the flow. Moved last (not right after each File Read) so that if the flow errors out partway through, the source files are still sitting in `C:\data\` for investigation/retry rather than already relocated.

### Trigger File — `LoadReadyFlag.csv`
Rather than triggering on `LaborStd.csv` arrival directly, the flow triggers on a **sentinel file**, `LoadReadyFlag.csv`, created manually only after `LaborStd.csv` and `LaborAR.csv` are both fully in place in `C:\data\`. This avoids two race conditions: the poller picking up a data file mid-copy, and the labor_ar half of this flow running before the labor_std half has finished (they're now one combined flow — see below — but the trigger file still has to reflect "all inputs are ready" before anything starts).

**TODO**: rename to `LoadReadyFlagJewelry.csv` — now that Petroleum has its own trigger file (`LoadReadyFlagPetroleum.csv`, see section 6), Jewelry's should follow the same `LoadReadyFlag<WorkUnit>.csv` convention instead of being the unqualified original name. Update the Access export button and this flow's File Name Pattern together when this happens.

**The flag file cannot be empty.** `Min Size` must stay at `1` (established earlier — `Min Size: 0` causes the poller to only pick up empty files), so `LoadReadyFlag.csv` needs at least a byte of real content (e.g. a timestamp), not a zero-byte touch file.

Since the trigger event's payload is `LoadReadyFlag.csv` itself, not the data files, the flow starts with explicit **File Read** operations for both CSVs rather than relying on the trigger payload.

### On New or Updated File Settings
- Directory: `C:\data\`
- File Name Pattern (Matcher): `LoadReadyFlag.csv`
- Min Size: `1`
- Polling interval: `10` seconds

### Load Order (within labor_std.csv flow)
1. Account
2. Location (1 or 2 — see Mailing/Physical rule below)
3. Address__c (one per Location, ParentId = Location Id)
4. PartyAddress__c (junction — links Account to Address, one per Address)
5. Contact (one per non-null respparty, up to 4)
6. Business License Application
7. Business License
8. Assessment
9. Assessment Question Response

### Sub-Flow Architecture (Studio)
The combined flow is implemented as a main flow calling out to named sub-flows via Flow Reference, rather than one flat flow body:

| Sub-Flow | Responsibility |
|---|---|
| `InitAssessmentQuestionVersion` | Runs once (not per-row) — builds `vars.aqvMap`, the AssessmentQuestionVersion lookup used later by Assessment Question Response (`transform-aqv-lookup.dwl`) |
| `InitAccountRecordType` | **Planned, not actually built in Jewelry** — see note below the sub-flow body |
| `AddAccount` | Salesforce Create Account, Result & Log Pattern; sets `accountId`. If `accountId != null`, also Choice-gated creates one Account_Status__c (filters the pre-parsed `vars.laborArRows` to this row's jobno, takes the oldest `deposit_date` — see section 5) |
| `AddLocationsAndAddresses` | Location(s) → per-location Choice-gated Address__c → PartyAddress__c (see Flow Structure below) |
| `AddContacts` | Per-candidate (0-4) lookup-before-create, added 2026-07-24: for each candidate, Salesforce Query by name (Jewelry has no Email source field — see transform-contact.dwl); 1 match → AccountContactRelation create, no Contact create; 0 matches → Contact create as before; 2+ matches → skip both, log "Skipped - Ambiguous Match". Independent, no gating |
| `AddBusinessLicenseApp` | BLA → Choice-gated Business License / Assessment / Assessment Question Response chain; sets `blaId`, appends to `blaJobnoLog` |
| `AddSentInvoice` | Called **after `AddInvoices` completes**, once per Current-sourced BLA (`blaJobnoLog` filtered on `sourceFileType == "Current"`) — must run last so the Salesforce trigger marks this as the "Active" invoice on the BLA. Creates one Invoice__c (`InvoiceStatus__c: "Sent"`) + InvoiceLine__c per cutover account, no Payment__c (see section 4) |
| `AddInvoices` | Invoice Load — called once, processing `LaborAR.csv` rows via `vars.blaJobnoLog` lookup → Invoice__c → Choice-gated InvoiceLine__c/Payment__c (see section 3) |

`InitAssessmentQuestionVersion` and `InitAccountRecordType` both run once at the start of the flow (before the labor_std `For Each`); the other sub-flows are called per-row (or, for `AddInvoices`, per-file) from within the relevant loop.

### InitAssessmentQuestionVersion (sub-flow body)
```
Salesforce Query: SELECT Id, QuestionText, Name, VersionNumber FROM AssessmentQuestionVersion
                   WHERE Name IN (<Jewelry's 7 question names>) AND Status = 'Active'
                   ORDER BY Name ASC, VersionNumber ASC
Transform Message (transform-aqv-lookup.dwl — reduce over payload keyed by Name; since results
  are ordered by VersionNumber ASC within each Name, each reduce step overwrites the previous
  entry for that Name, so the map ends up holding the highest/latest VersionNumber per question
  — a cheap way to get "latest active version per question" without a subquery)
Set Variable: aqvMap = #[payload]
```

### InitAccountRecordType (sub-flow body — planned, never actually implemented in Jewelry)
**Correction**: this was designed as the fix for a hardcoded `RecordTypeId` breaking after a sandbox refresh, but Jewelry's `AddAccount`/`transform2-account.dwl` still hardcodes the `RecordTypeId` directly today — this sub-flow was never built there. **TODO**: retrofit Jewelry to use this same query-based approach, so it stops breaking on sandbox refresh.
```
Salesforce Query: SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND DeveloperName = 'Business_Account'
Set Variable: accountRecordTypeId = #[payload[0].Id]
```
`DeveloperName` is a fixed constant known at design time (not row data), so it's embedded directly in the query text rather than bound as a parameter — the "never manually quote a bind parameter" rule (see Key Notes in section 1) only applies to values built from row/user data, not literals like this.

**Why this matters**: a hardcoded `RecordTypeId` breaks after a sandbox refresh (refreshes regenerate Salesforce record Ids — see [[project_anypoint_salesforce_connectivity]]). `DeveloperName` stays stable across refreshes, so querying by it once at flow start avoids that breakage. **Petroleum builds this sub-flow for real** (see section 6) since it's being built from scratch anyway — same `Business_Account` DeveloperName as Jewelry's hardcoded value.

### Mailing / Physical Location Rule
**Updated 2026-08-04, refined 2026-08-07**: a Mailing **and** a Physical Location are created for every row, in both Jewelry and Petroleum (`transform-location.dwl`/`transform-location-petroleum.dwl`) — **except** when the only address on file is a PO Box (one of `add1`/`add2` populated, the other blank, and the populated one contains "PO Box") — in that one case, only Mailing is created; there's no real street address to build a Physical Location from. The PO Box rule itself (which `Street` value each Location's Address__c gets) is unchanged and still lives entirely in `transform-address.dwl`'s `street` computation (which each Location's Address__c create reads via `vars.addressType`/`vars.locationName`):
- If `add1` and `add2` are both non-blank **and** one of them contains "PO Box", they are **not combined** — the PO-Box-containing line becomes the **Mailing** address's `Street`, and the other line becomes the **Physical** address's `Street`.
- Otherwise (no PO Box in either line, or only one line populated at all), Mailing and Physical get the **same** `Street` value (both lines concatenated if both populated, otherwise whichever single line is populated) — since there's no PO Box to separate out, the two addresses are identical. This branch no longer includes the single-line-PO-Box case (see below), since Physical isn't created there at all.

**Three-way outcome, as of 2026-08-07**:
1. Both lines populated, one is a PO Box → Mailing + Physical both created, different `Street` values (PO Box line vs. real street line).
2. Both lines populated, neither is a PO Box, **or** only one line populated and it's not a PO Box → Mailing + Physical both created, **same** `Street` value.
3. Only one line populated **and** it's a PO Box → **Mailing only** — no Physical Location, no Physical Address__c/PartyAddress__c, since there's no street address available at all for that row.

Before 2026-08-04, Physical Location was only created for case 1 above (cases 2 and 3 both got Mailing-only). The 2026-08-04 update made Physical unconditional for all three cases; this 2026-08-07 refinement pulled case 3 back out, since a lone PO Box shouldn't produce a Physical Location that's really just a duplicate of the PO Box itself.

**"P.O. Box" variant**: the source data has both `"PO Box"` and `"P.O. Box"` (periods) — a plain `contains "po box"` on the lowercased string misses the latter, since the periods break the substring match. Fix (in both `transform-location.dwl` and `transform-address.dwl`, which duplicate this same PO Box check): strip periods before matching — `(lower(add1) replace "." with "") contains "po box"`.

`Address_Type__c` (picklist on Address__c / PartyAddress__c) only accepts `"Mailing"` / `"Physical"` — **not** `"Physical Location"`. The Location's `Name` field keeps the fuller phrase for readability, but the `addressType` variable driving Address__c/PartyAddress__c creation must be normalized to `"Physical"` (see Flow Structure below — this is a derived value, not a direct copy of `Location.Name`).

Invoice, Invoice Line, and Payment load from `LaborAR.csv` after the labor_std portion of this same flow execution completes — see Flow Structure below.

### Column Reference (labor_std.csv)
Columns now parse directly into named fields via the CSV header (`header: true`) — the "Index" column below is just for reference (original Access export order), not used for positional access anymore.

| Index | Column | Notes |
|---|---|---|
| 0 | id | Access surrogate key |
| 1 | fein | |
| 2 | recnumb | |
| 3 | appnumb | |
| 4 | name | → Account Name |
| 5 | legalcode | |
| 6 | bustype | |
| 7 | zip | → BillingPostalCode |
| 8 | sic | |
| 9 | predacc | |
| 10 | acc | |
| 11 | add1 | → BillingStreet line 1 |
| 12 | add2 | → BillingStreet line 2 |
| 13 | city | → BillingCity |
| 14 | state | → `BillingStateCode` (revised 2026-08-12, was `BillingState` via a `stateNames` lookup — see `transform2-account.dwl`) |
| 15 | change_of_addr | |
| 16 | date_changed | |
| 17 | out_of_business | |
| 18 | company | |
| 19 | respparty1 | → Contact 1 |
| 20 | title1 | → Contact 1 Title |
| 21 | respparty2 | → Contact 2 |
| 22 | title2 | → Contact 2 Title |
| 23 | respparty3 | → Contact 3 |
| 24 | title3 | → Contact 3 Title |
| 25 | respparty4 | → Contact 4 |
| 26 | title4 | → Contact 4 Title |
| 27 | jobno | Text (2026-07-20 — was Number), starts with `"CS-"` for Jewelry |
| 28 | issue_date | Short Text (2026-07-21 — was Date/Time), non-padded `M/d/yyyy` per the `0:00:00`-export-artifact fix — see section 3's Date Format note |
| 29 | tot_pymt | |
| 30 | batchid | |
| 31 | SourceFileType | `Current` or `Historical` |

### Result & Log Pattern (used after every Salesforce Create below)
No explicit `Set Variable: logEntries = []` (or `blaJobnoLog = []`) initialization is needed before first use — every append already does `(vars.logEntries default []) ++ [...]`, and referencing an unset flow variable in DataWeave evaluates to `null`, not an error, so `null default []` resolves to `[]` on the very first append.

Salesforce validation failures (duplicate rule, required field, malformed data) do **not** throw a Mule error — the connector call still "succeeds," and the failure shows up per-record in the response payload. So every Create is followed by an extraction step, not a Try/On Error Continue (that's reserved for genuine pre-Salesforce failures, e.g. a DataWeave date-coercion error — wrap the Transform+Create pair in Try/On Error Continue for those, and treat the caught error the same as a failed extraction below):
```
Transform Message: extract result
  var result = payload.items[0]
  ---
  {
      success: result.exception == null,
      id: if (result.exception == null) result.payload.id else null,
      errorCode: if (result.exception != null) result.exception.statusCode else null,
      errorMessage: if (result.exception != null) result.exception.message else null
  }
Set Variable: <thing>Result = payload
Set Variable: <thing>Id = vars.<thing>Result.id
Set Variable: logEntries = (vars.logEntries default []) ++ [{
    jobno: vars.row.jobno,
    object: "<ObjectName>",
    status: if (vars.<thing>Result.success) "Success" else "Failed",
    salesforce_id: vars.<thing>Id,
    error_code: vars.<thing>Result.errorCode,
    error_message: vars.<thing>Result.errorMessage
}]
```

**List variant** — for transforms that create multiple records in one Create call (Location, Assessment Question Response). Use `Records: #[payload]` (not `#[[payload]]` — the transform output is already a list) on the Create step itself. **Contact no longer fits here as of 2026-07-24** — the `AddContacts`/`AddContactsPetroleum`/`AddContactsBiWeeklyPayroll` sub-flows now create Contacts one at a time inside a per-candidate For Each (lookup-before-create, see those sub-flows' Flow Structure), so each Contact Create uses the single-object variant (`Records: #[[vars.candidate]]`) below instead:
```
Transform Message: extract results
  payload.items map (item) -> {
      success: item.exception == null,
      id: if (item.exception == null) item.payload.id else null,
      errorCode: if (item.exception != null) item.exception.statusCode else null,
      errorMessage: if (item.exception != null) item.exception.message else null
  }
Set Variable: <thing>Results = payload
Set Variable: logEntries = (vars.logEntries default []) ++ ((vars.<thing>Results default []) map (r) -> {
    jobno: vars.row.jobno,
    object: "<ObjectName>",
    status: if (r.success) "Success" else "Failed",
    salesforce_id: r.id,
    error_code: r.errorCode,
    error_message: r.errorMessage
})
```

**`default []` on the results list (2026-12-22)**: Studio's type check flagged `(vars.logEntries default []) ++ (vars.aqrResult map ...)` as an error — "Unable to call `++` with arguments (Array, Array | Null)": a flow variable's type isn't known at design time, so `map` over it may give `Null`, and `++` won't take a `Null`. Wrapping the list in `(… default [])` before `map` fixes it (seen on the Elevator service company AQR and ContentNote log steps).

**Log key columns — `SourceKeyName` + `SourceKeyVal` (new convention, 2026-10-16; Elevator onward)**: for `ElevatorServiceCompanyFlow` and every flow built after it, the log no longer has a `jobno` column. Each entry instead names the source key it used and that key's value:
```
SourceKeyName: "co_license_no",          // literal source column name: "jobno", "co_license_no", "recnumb", ...
SourceKeyVal: vars.row.co_license_no,     // that column's value for this row
```
Column order in the log CSV: `LogSeq, LoggedAt, SourceKeyName, SourceKeyVal, object, status, salesforce_id, error_code, error_message` (`ElevatorServiceCompanyFlow` adds `co_license_no` after `SourceKeyVal`, user 2026-12-23, see `CleanupElevatorServiceCo`; plus the `SandboxName`/`SFUserName`/`WorkUnit` columns appended at File Write). **`LogSeq` + `LoggedAt` (2026-10-17)**: every `logEntries` append also carries `LoggedAt: now() as String {format: "yyyy-MM-dd HH:mm:ss"}` — the time that entry was logged, so each row has its own time. `LogSeq` (1, 2, 3, ...) is **not** stored on the entry; the Cleanup File Write numbers the entries as it writes them (`output application/csv quoteValues=true` script, see `CleanupElevatorServiceCo`), and moves `LogSeq` and `LoggedAt` to the first two columns regardless of where `LoggedAt` sits in each append (`{LogSeq: i + 1, LoggedAt: e.LoggedAt} ++ (e - "LoggedAt") ++ {...}`), so every row has the same column order — the CSV writer takes its columns from the first row. An append that forgets `LoggedAt` still writes, just with a blank time. This makes it explicit which column a given value came from, since flows like Elevator key rows by different columns (`co_license_no`, `recnumb`, ...) rather than one shared `jobno`. Run-level entries not tied to a row (e.g. a caught flow error) use `null` for both. **Jewelry, Petroleum and BiWeeklyPayroll are unchanged** — their existing flows keep `jobno`/`licenseno`/`RID` in the first column, so the templates above still show `jobno`. (The Postgres `import_log` table isn't in use — the JDBC connector was never installed — so the log CSV is the only record; if that table is ever revived, its `jobno` column would need replacing with these two.)

### Dependency Rules (gate downstream Creates with a Choice on the parent's Id)
- **BLA required for**: Business License, Assessment, Assessment Question Response, and (later) Invoice → Invoice Line/Payment. If BLA fails, skip all of these for that row.
- **Location required for**: Address__c, PartyAddress__c — gated per location item (Location is a batch create of 1-2 items; one can fail while the other succeeds).
- **Contacts are independent** — log success/failure per contact; nothing downstream depends on them, no gating.

### Flow Structure (combined — triggered by LoadReadyFlag.csv)
Sub-flow boundaries noted inline — see Sub-Flow Architecture above for what each contains.
```
On New or Updated File (C:\data\, LoadReadyFlag.csv)
  → File Read: C:\data\LaborStd.csv
  → Transform Message (transform1-filter-and-name.dwl — operates directly on payload straight from the Read, no intermediate raw variable; CSV → Java, header: true; filters to rows where jobno starts with "CS-", columns already named from header)
  → Set Variable: laborStdRows = #[payload]
  → File Read: C:\data\LaborAR.csv
  → Transform Message (transform-ar-filter-and-name.dwl — operates directly on payload straight from the Read, no intermediate raw variable, same pattern as LaborStd.csv above; filters to rows where jobno starts with "CS-", sorts by deposit_date ascending)
  → Set Variable: laborArRows = #[payload] (renamed from `arRows`, 2026-08-04 — reused by both AddAccount, per-row filtered by jobno, and AddInvoices, iterated whole — parsing once here instead of twice)
  → Flow Reference: InitAssessmentQuestionVersion (runs once — sets vars.aqvMap)
  → Flow Reference: InitAccountRecordType (runs once — sets vars.accountRecordTypeId)
  → For Each row: (Collection: #[vars.laborStdRows])
      → Set Variable: row = #[payload] (Mule's For Each has no built-in per-item variable — the current item IS payload for that iteration, so this converts it into vars.row for everything downstream to reference)
      → Choice (wraps AddAccount/AddLocationsAndAddresses/AddContacts/AddBusinessLicenseApp below)
          When #[(vars.row.jobno default "") matches /^CS-.+/]: (proceed — see steps below)
          Otherwise: (skip row entirely — invalid jobno)
      → Flow Reference: AddAccount
          → Salesforce Create Account (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Account"]
          → Choice
              When #[vars.accountId != null]:
                  → Transform Message (transform-account-status.dwl — filters the pre-parsed vars.laborArRows to rows matching vars.row.jobno, takes the oldest deposit_date among them; see section 5)
                  → Salesforce Create Account_Status__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Account_Status__c"]
              Otherwise: (skip — Account failed, Account_Status__c not attempted)
      → Choice (**new outer gate, 2026-07-29** — everything below, through the end of
          AddBusinessLicenseApp, used to run unconditionally regardless of whether Account creation
          actually succeeded; Salesforce happily let Location/Address__c/PartyAddress__c/Contact/
          BLA/BusinessLicense/Assessment/AQR all get created with a null AccountId, since none of
          those fields are required. Same fix as Petroleum's equivalent gate, section 6.)
          When #[vars.accountId != null]:
      → Flow Reference: AddLocationsAndAddresses
          → Transform Message: build location array (transform-location.dwl — 1 or 2 items)
          → Set Variable: locationList = payload   (save before Create overwrites it)
          → Salesforce Create Location(s): Records = vars.locationList
          → Transform Message (transform-location-results.dwl — pairs Create response Ids back to type + success/error, by index)
          → Set Variable: locationResults = payload
          → For Each (Collection: #[vars.locationResults]):
              → Set Variable (locationId = #[payload.locationId])
              → Set Variable (addressType = #[payload.addressType])
              → Set Variable: logEntries = (vars.logEntries default []) ++ [{ jobno: vars.row.jobno, object: "Location", status: if (payload.success) "Success" else "Failed", salesforce_id: vars.locationId, error_code: payload.errorCode, error_message: payload.errorMessage }]
              → Choice
                  When #[vars.locationId != null]:
                      → Transform Message (transform-address.dwl) → Salesforce Create Address__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Address__c"; sets addressId]
                      → Choice
                          When #[vars.addressId != null]:
                              → Transform Message (transform-partyaddress.dwl) → Salesforce Create PartyAddress__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "PartyAddress__c"]
                          Otherwise: (skip — Address failed)
                  Otherwise: (skip — Location failed, Address/PartyAddress not attempted)
      → Flow Reference: AddContacts (rewritten 2026-07-24 — per-candidate lookup-before-create,
          see AccountContactRelation requirement; Jewelry has no Email source field, so the
          Salesforce Query below matches on name only, unlike Petroleum/BiWeeklyPayroll's
          email+name match below)
          → Transform Message (transform-contact.dwl — builds list of 0-4 candidate Contacts, nulls for empty respparty already filtered out)
          → Set Variable: contactCandidates = payload
          → Set Variable: contactId = null (reset per-row — otherwise a later row could inherit
              the previous row's value if this row's loop never sets it, e.g. all candidates ambiguous)
          → For Each (Collection: #[vars.contactCandidates])
              → Set Variable: candidate = #[payload]
              → Set Variable: candidateFirstNameEsc = #[(vars.candidate.FirstName default "") replace "'" with "\\'"]
              → Set Variable: candidateLastNameEsc = #[(vars.candidate.LastName default "") replace "'" with "\\'"]
              → Salesforce Query: SELECT Id FROM Contact WHERE FirstName = ':fn' AND LastName = ':ln'
                  (Parameters: #[{fn: vars.candidateFirstNameEsc, ln: vars.candidateLastNameEsc}])
              → Set Variable: contactMatches = payload
              → Choice
                  When #[sizeOf(vars.contactMatches default []) == 1]:
                      → Set Variable: matchedContactId = #[vars.contactMatches[0].Id]
                      → Transform Message (transform-accountcontactrelation.dwl) → Salesforce Create
                        AccountContactRelation (Records: #[[payload]]) → [Result & Log Pattern →
                        logEntries, object: "AccountContactRelation"]
                      → Choice
                          When #[vars.contactId == null]: Set Variable: contactId = vars.matchedContactId
                          Otherwise: (leave contactId as-is — already captured from an earlier candidate)
                  When #[sizeOf(vars.contactMatches default []) > 1]:
                      → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                            jobno: vars.row.jobno, object: "Contact", status: "Skipped - Ambiguous Match",
                            salesforce_id: null, error_code: null,
                            error_message: "Multiple existing Contacts matched on name: " ++
                                (vars.candidate.FirstName default "") ++ " " ++ (vars.candidate.LastName default "")
                                (2026-07-28 — includes the candidate's name in the message; Jewelry has
                                no Email field on candidates at all, see transform-contact.dwl)
                        }]
                        (contactId is left untouched in this branch — same as a failed Create leaving
                        `.id` null below; preserves the existing "first candidate's outcome, whatever
                        it is" semantics for contactId, not "first successful", matching the pre-2026-07-24
                        behavior this replaces)
                  Otherwise: (0 matches — create a new Contact, exactly as before)
                      → Salesforce Create Contact (Records: #[[vars.candidate]])
                      → Transform Message: extract result, Result & Log Pattern → Set Variable: contactResult = payload
                      → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                            jobno: vars.row.jobno, object: "Contact",
                            status: if (vars.contactResult.success) "Success" else "Failed",
                            salesforce_id: vars.contactResult.id, error_code: vars.contactResult.errorCode,
                            error_message: vars.contactResult.errorMessage
                        }]
                      → Choice
                          When #[vars.contactId == null]: Set Variable: contactId = vars.contactResult.id
                          Otherwise: (leave contactId as-is)
            (`vars.contactId` still ends up holding the same thing it always did — the first
            candidate's resolved Id, i.e. the `respparty1`-based one if present, for
            transform-bla.dwl's PrimaryOwnerId — just now sourced from either a match or a create)
      → Transform Message (transform-aqr-questions.dwl — see section 10; resolves the full
          per-question AQR answer list from vars.row/vars.aqvMap alone, doesn't need
          assessmentId/blaId) → Set Variable: aqrQuestions = payload
      → Flow Reference: AddBusinessLicenseApp
          (transform-bla.dwl new fields, 2026-07-17: `PrimaryOwnerId` = `vars.contactId` above;
          `SiteStreet`/`SiteCity`/`SiteStateCode`/`SitePostalCode`/`SiteCountryCode` = the Mailing
          address, same PO-Box-detection logic as `transform-address.dwl` — see Petroleum's
          equivalent fields, section 6, for the field-name discovery story via Workbench)
          → Transform Message (transform-bla.dwl) → Set Variable: blaStatus = #[payload.Status]
            (new 2026-08-12 — captures the BLA's own computed Status, read from the transform's
            output before the Create wraps it in `#[[payload]]`, so `transform-business-license.dwl`
            can gate `Business_License_Application__c` on it below; `transform-bla.dwl` and
            `transform-business-license.dwl` are otherwise standalone files with no shared vars,
            so this is the one value passed between them)
          → Salesforce Create Business License Application (AccountId = accountId, Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "BusinessLicenseApplication"; sets blaId]
          → Choice
              When #[vars.blaId != null]:
                  → Set Variable: blaJobnoLog = (vars.blaJobnoLog default []) ++ [{ jobno: vars.row.jobno, blaId: vars.blaId, accountId: vars.accountId, sourceFileType: vars.row.SourceFileType }]
                  → Choice (**restructured 2026-08-14** — License creation gated on BLA Status;
                    Assessment/AQR moved out from under License's success path so they still run
                    when License is skipped)
                      When #[vars.blaStatus == "Approved"]:
                          → Salesforce Create Business License (linked to blaId, Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "BusinessLicense"; sets businessLicenseId]
                          → Choice
                              When #[vars.businessLicenseId != null]:
                                  → Transform Message (transform-bla-license-update.dwl) → Salesforce
                                    Update Business License Application (Records: #[[payload]]) →
                                    [Result & Log Pattern → logEntries, object: "BusinessLicenseApplication
                                    (LicensePermitNameId)"]
                              Otherwise: (skip — Business License failed, LicensePermitNameId not set)
                      Otherwise: (skip — BLA is Draft, Business License/LicensePermitNameId not attempted)
                  → Salesforce Create Assessment (linked to blaId, Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Assessment"; sets assessmentId]
                  → Transform Message (transform-assessment-question-response.dwl — uses vars.assessmentId, vars.aqvMap; builds list of 7)
                  → Salesforce Create Assessment Question Response (Records: #[payload]) → [List Result & Log Pattern → logEntries, object: "AssessmentQuestionResponse"]
              Otherwise: (skip — BLA failed, BL/Assessment/AQR not attempted)
          Otherwise: (skip row entirely — Account failed, Location/Address/PartyAddress/Contact/
              BLA/BusinessLicense/Assessment/AQR not attempted)
  → File Write: C:\data\bla_jobno_map.csv (overwrite, content = vars.blaJobnoLog as CSV — debug/audit artifact; the labor_ar join below uses vars.blaJobnoLog directly in memory, no read-back needed)

  → Flow Reference: AddInvoices (no input needed — reads vars.laborArRows directly)
      (see "3. Invoice Load" below for what AddInvoices does — For Each row over the given raw CSV, join to vars.blaJobnoLog by jobno, Choice-gated Invoice__c → InvoiceLine__c/Payment__c)

  → Flow Reference: AddSentInvoice (see section 4 — self-contained: filters vars.blaJobnoLog to Current-sourced accounts and loops internally, creating Invoice__c "Sent" + InvoiceLine__c per account, no Payment__c)
      (Runs after AddInvoices completes entirely, so every AR-driven invoice for every BLA already exists — this is what makes each account's Sent invoice the most recently created one, which is what the Salesforce trigger uses to mark it "Active" on the BLA)

  → Set Variable: logFilename = #["C:\data\import_log_" ++ (now() as String {format: 'yyyyMMdd_HHmm'}) ++ ".csv"]
  → File Write: #[vars.logFilename] (overwrite, content = vars.logEntries as CSV — single write covering the whole combined run; column order: jobno, object, status, salesforce_id, error_code, error_message, matching import_log table minus id/logged_at; timestamped filename, 2026-07-16 — see note below)
  → File Move: C:\data\LaborStd.csv → C:\data\processed\
  → File Move: C:\data\LaborAR.csv → C:\data\processed\
```

**Per-row jobno-validity Choice — Studio-only step, not previously documented (found 2026-07-21)**: this Choice existed in Studio with the stale pre-`"CS-"` regex (`/^[1-9]\d*$/`), left over from before `jobno` became Text. Since it never matched the new `"CS-..."` values, every row silently skipped `AddAccount`/`AddLocationsAndAddresses`/`AddContacts`/`AddBusinessLicenseApp`, `blaJobnoLog` never got a single entry, and the `bla_jobno_map.csv` `File Write` (content = `vars.blaJobnoLog as CSV`) failed with `CSV Structure should be either an 'array<Object>' or an 'object' but got null` since the variable was never initialized (see the `null default []` note in the Result & Log Pattern section — that only helps once the first append actually runs). Fixed by updating the condition to `/^CS-.+/`, matching `transform1-filter-and-name.dwl`'s filter. Technically redundant now — `laborStdRows` is already filtered to `"CS-"`-prefixed rows before the `For Each` starts — but kept as a defensive per-row check rather than restructuring the flow. Confirmed working in Studio. **Lesson**: Studio-only Choice/Validation conditions that aren't backed by a `.dwl` file are invisible to a grep across `transforms/` — when a source field's format changes, check Studio GUI conditions too, not just the transform files.

### Reader Configuration (Transform Message)
- Input MIME type: `application/csv`
- `header: true` — the source CSVs' header row already matches the field names used throughout the transforms (`jobno`, `add1`, `respparty1`, etc. — see Column Reference tables below), so rows parse directly into named objects. This means `transform1-filter-and-name.dwl` / `transform-ar-filter-and-name.dwl` no longer need to map positional columns to field names — they just filter invalid rows and clean up `jobno` (see below).
- One exception: the source column is `ID`, not `id` — `transform1-filter-and-name.dwl` renames it (`(row - "ID") ++ { id: row.ID, ... }`) since that's cheaper than changing the file export.

### Key Design Decisions
- **Create not Upsert** — flows are one-time cutover imports; re-runs use the delete flow to clear data first, so no external ID fields are needed
- **BillingStreet** — confirm whether add1 and add2 concatenate into one field or map to separate custom fields

### BLA ↔ jobno Mapping (`vars.blaJobnoLog`)
Invoice data (`LaborAR.csv`) is keyed by jobno but needs the Salesforce BLA Id to link Invoice__c records back to the right Business License Application. Since the labor_std and labor_ar processing are now one combined flow execution (triggered by `LoadReadyFlag.csv`), this is a straightforward in-memory handoff — no file round-trip needed for the join itself:

- Accumulate pairs in a flow variable (`blaJobnoLog`) as each row's BLA is created — **not** a File Write per iteration, which would be far slower (file open/close on every row vs. once for the whole run)
- After the labor_std `For Each` completes, also write the accumulated list to `C:\data\bla_jobno_map.csv` (DataWeave `output application/csv` — includes header row `jobno,blaId,accountId` by default) — kept purely as a debugging/audit artifact, since it's no longer read back by anything
- Append the pair immediately after `blaId` is set (not at the end of the row's processing), so a valid mapping is still captured even if a later step (Assessment, AQR, etc.) fails for that row

The Invoice Load (below) references `vars.blaJobnoLog` directly and joins on jobno.

### TODO
- ~~Delete Account_Status__c in the RemoveAccounts (Delete) flow~~ — done, and Entity_Identifier__c (a trigger-created child of Account, not part of the load flow) added alongside it. See Delete Order in section 1, items 6-7.
- **Implement invoice date ordering in Studio** — designed (see Load Order under section 3: `transform-ar-filter-and-name.dwl`'s `orderBy` on `deposit_date`, oldest first), but not yet built/applied in the actual Studio project.
- **Go back and apply the Result & Log Pattern to the other subflows in Studio** — `AddInvoices` is getting it built-in now; `AddAccount`, `AddLocationsAndAddresses`, `AddContacts`, `AddBusinessLicenseApp` were built earlier and need to be revisited to confirm every Salesforce Create in them actually has the extract-result + `logEntries` append steps wired up, matching what's documented in Flow Structure above (design is correct in the doc — needs verifying against the actual Studio build).
- Build the Invoice Load Flow (see below) using `vars.blaJobnoLog` (in-memory, same flow execution — see Trigger File section above)
- **Interim reconciliation logging (current plan)**: write `import_log.csv` via the Result & Log Pattern (see above), then import into the Postgres `import_log` table using pgAdmin's **Import/Export Data** tool (right-click table → Import, point at the CSV, header: yes, map columns to jobno/object/status/salesforce_id/error_code/error_message, leave id/logged_at unmapped). This works entirely through pgAdmin's existing connection — no Mule Database connector or JDBC driver required, so it's unaffected by the Maven/PKIX blocker below.
- ~~Build a `CleanupJewelry` sub-flow~~ — done (2026-07-20). All three work units now follow the same convention: `CleanupJewelry`/`CleanupPetroleum`/`CleanupBiWeeklyPayroll`.
- PostgreSQL reconciliation logging **directly from the Mule flow** — **blocked**: Maven can't resolve `org.postgresql:postgresql:42.7.3` (`PKIX path building failed` — the sandbox's TLS-intercepting proxy isn't trusted by Java's cacerts). Fix requires importing the corporate root CA into the JDK Studio bundles, which needs admin rights. Checking with IT. Revisit once unblocked — would replace the CSV/pgAdmin-import step above with direct Database Insert per log entry.
  - Add Database connector from Exchange to project
  - Add PostgreSQL JDBC driver to pom.xml (`org.postgresql:postgresql:42.7.3`)
  - Configure global Database Config (PostgreSQL Connection, localhost:5432)
  - Create `import_log` table (see DDL below)

### Business Rules Approach
- Business rules (filtering, field mapping, date formatting, address logic) handled in DataWeave transforms within the Mule flows
- Access/PostgreSQL SQL queries used for data extraction only

---

## 3. Invoice Load — `AddInvoices` sub-flow

Loads Invoice__c / InvoiceLine__c / Payment__c from `LaborAR.csv`, joined to the BLA Id captured during the labor_std portion of the same flow execution (see "2. Combined Load Flow" above — triggered once by `LoadReadyFlag.csv`). Called once via Flow Reference, no input needed — reads `vars.laborArRows`, which is parsed once upfront in the main flow (see Sub-Flow Architecture above and section 2's Flow Structure).

### Grain
Confirmed: **1 row = 1 Invoice__c = 1 InvoiceLine__c = 1 Payment__c.** `jobno` is not unique within `LaborAR.csv` — the same job can have multiple invoices (e.g. job `1996350007` has 4 same-day deposits, see `dev-questions.md` #5) — but that doesn't change the grain, it just means the jobno→blaId/accountId lookup can match multiple rows to the same BLA, which is expected.

### Load Order
Invoices load oldest-first, sorted by `deposit_date` (not the pymt_type-derived date) — added as an `orderBy` at the end of `transform-ar-filter-and-name.dwl`'s filter/map chain: `orderBy (row) -> ... row.deposit_date as Date {format: "M/d/yyyy"} ...`. Rows with a blank `deposit_date` sort to the very front (fallback key `|0001-01-01|`) rather than throwing on the `Date` coercion — worth spot-checking during testing whether any rows actually hit that fallback, since it'd mean bad/missing data rather than a real oldest invoice. The `filter`→`map` chain is wrapped in its own parens before `orderBy` is chained on, same defensive pattern as the `filter`/`map` entanglement gotcha in the DataWeave Reference section.

### pymt_type Discriminator
`pymt_type` selects which set of payment-method fields is populated, and drives multiple downstream field values:

| pymt_type | Meaning | Date field used | Reference # field used | Payment_Method__c |
|---|---|---|---|---|
| `K` | Check | `check_date` | `check_no` | `"Check"` |
| `C` | Cash | `cash_pymt_date` | `cash_recpt_no` | `"Cash"` |
| `M` | Money Order | `mo_ord_date` | `mo_ord_no` | `"Money Order"` |

### Date Format
`LaborAR.csv` date fields (`check_date`, `cash_pymt_date`, `mo_ord_date`, `deposit_date`) come through as `M/d/yyyy` — non-padded month/day (e.g. `1/1/2026`, `10/1/2025`, `1/10/2025`). Root cause: these Access columns were originally typed as Date/Time, which appended a `0:00:00` time component on CSV export (caused a real coercion error: `Text '8/23/2016 0:00:00'` failing against `MM/dd/yyyy`); fixed at the source by retyping the Access columns to Short Text before export, so the time component is gone but the month/day are still non-padded. All date parsing in `transform-invoice.dwl` and `transform-payment.dwl` uses `Date {format: "M/d/yyyy"}` accordingly — don't copy the `MM/dd/yyyy` pattern from the labor_std transforms into new AR-side code, and if a future Access export re-adds Date/Time typing, watch for this same issue resurfacing.

**`labor_std.csv`'s `issue_date` retyped to Short Text too (2026-07-21)** — previously the one exception still typed `MM/dd/yyyy` (padded, Date/Time column). Now retyped to Short Text like the AR fields above, so it hits the same `0:00:00`-artifact fix and comes through non-padded `M/d/yyyy` (e.g. `10/1/2025`) instead. Updated `transform-business-license.dwl` (`issueDateParsed`, `issueDateTime`), `transform-assessment.dwl` (`issueDateTime`), and `transform-partyaddress.dwl` (`Effective_From__c`) from `Date {format: "MM/dd/yyyy"}` to `Date {format: "M/d/yyyy"}` — single-letter `M`/`d` pattern letters parse leniently regardless of padding, so this is safe even if some rows still come in zero-padded. Confirmed working in Studio.

**Output type — `Date`, not `String`.** `DueDate__c`/`InvoiceDate__c`/`PaymentDate__c`/`ReceiptDate__c` are Salesforce **Date** fields, and the connector rejects a `String` even when it's valid ISO format (`"2016-08-23"`) — confirmed via a real error: `value not of required type: 2016-08-23`. Fix: stop at `... as Date {format: "M/d/yyyy"}` and do **not** chain a further `as String {format: "yyyy-MM-dd"}` — leave the value as DataWeave's `Date` type and let the connector serialize it. This is different from the DateTime fields elsewhere in the project (BLA's `AppliedDate`, Assessment's `EffectiveDateTime`), which need a full ISO8601 `String` with a time/timezone component, not a bare `Date`.

**Recurring pattern — Access numeric columns export with a trailing `.00`.** Originally hit on the `jobno` decimal artifact (`transform1-filter-and-name.dwl`/`transform-ar-filter-and-name.dwl` — no longer applicable now that `jobno` is a Text field, see below), hit a second time on `Payment__c.ReferenceNumber__c` (sourced from `cash_recpt_no`/`mo_ord_no`, both Access numeric columns). Fix is the same each time: `(value default "" splitBy ".")[0]` to strip everything after the decimal point. Check any *other* field sourced from a numeric-typed Access column for this before assuming it's clean — it's cheap to apply defensively even where it turns out to be a no-op.

**Hit a third time (2026-07-28) — `zip`, this time losing its *leading* zero, not just gaining a trailing one** (e.g. `"02907"` → `"2907"`), reported against Jewelry's `Address__c.PostalCode`. Same root cause (Access-exported numeric column), same three call sites as every other cross-object field sourced from `vars.row.zip` — fixed in all three at once, each with its own `padZip(z)` copy (matches this project's established "duplicate small helpers per file" convention, same as `stateNames`/`fixFein`):
- `transform-address.dwl` → `PostalCode`
- `transform2-account.dwl` → `BillingPostalCode`
- `transform-bla.dwl` → `SitePostalCode`

`padZip` strips any decimal artifact (`splitBy "."`, same as the pattern above) then zero-pads back to 5 digits if short.

**Applied to Petroleum too (2026-07-28)**: `transform-address.dwl`'s fix already covered Petroleum's `Address__c` automatically (reused as-is, no separate Petroleum file — section 6's "Reused as-is, no Petroleum variant needed" note). Added the same `padZip` copy to `transform-account-petroleum.dwl` (`BillingPostalCode`) and `transform-bla-petroleum.dwl` (`SitePostalCode`), which each read `vars.row.zip` from `MercStd.csv`'s own `zip` column.

**Applied to BiWeeklyPayroll too (2026-07-28)**: same `padZip` copy added to all four places its zip-equivalent columns are used —
- `transform-account-biweeklypayroll.dwl` (`BillingPostalCode` ← `CompanyZip`)
- `transform-address-biweeklypayroll.dwl` (`PostalCode` ← `CompanyZip` or `CorpOfficeZip`, whichever `isCompany` branch applies)
- `transform-bla-biweeklypayroll.dwl` (`SitePostalCode` ← `CompanyZip`)
- `transform-contact-biweeklypayroll.dwl` (`MailingPostalCode` ← `RIagentZip`, the RI agent's mailing address)

`transform-partyaddress-biweeklypayroll.dwl` has no `zip`/`PostalCode` reference at all (checked, same as Jewelry/Petroleum's `PartyAddress__c` transforms) — nothing to fix there. All three work units are now fully covered for this bug.

**`jobno` is now a Text field, not Number (2026-07-20)** — incoming data changed; for Jewelry every `jobno` starts with `"CS-"`, no other filter needed. `transform1-filter-and-name.dwl`/`transform-ar-filter-and-name.dwl` updated: filter is now `(row.jobno default "") matches /^CS-.+/` (was the numeric-positive-integer regex against a `.`-stripped value), and the `.`-stripping map/reassignment of `jobno` was dropped entirely since there's no more decimal-export artifact to clean on a Text column. **Confirmed (2026-07-20)**: `transform-bla.dwl`'s `ApplicationType: if (jobno[-2 to -1] == "01") "New" else "Renewal"` needs no change — the last-2-digit convention is unchanged, just now prefixed with `"CS-"` instead of being a bare number, and slicing the last 2 characters of the string works the same either way.

**`Status` no longer hardcoded to `"Approved"` (2026-07-27)** — `transform-bla.dwl` sets `Business_License_Application__c.Status`. **Update (2026-08-04): now matches Petroleum's rule exactly** (`transform-bla-petroleum.dwl`'s `Status`, see section 6), superseding the original simpler version — `SourceFileType == "Current"` → `"Approved"` if any of that `jobno`'s `vars.laborArRows` rows (`matchingArRows`, filtered by `jobno` instead of Petroleum's `licenseno`) has a `deposit_date` whose year is `2026` (`hasCurrentYearDeposit`, same hardcoded-2026 literal as Petroleum — this is a one-time cutover load), else `"Draft"`; `SourceFileType == "Historical"` → always `"Approved"`. The original version (`if (SourceFileType == "Current") "Draft" else "Approved"`, no AR check) was a deliberate initial simplification, not an oversight — this update brings the two work units back in line.

**Correction (2026-07-22)**: `transform-business-license.dwl`'s `Name: "CS-" ++ jobno` was missed in the 2026-07-20 pass — before this change, `jobno` was a bare number (e.g. `"12345"`) so prepending `"CS-"` produced `"CS-12345"`. Now that `jobno` already comes through with the `"CS-"` prefix from the source data, that line was double-prefixing (`"CS-CS-12345"`). Fixed to `Name: jobno`. Worth grepping for any other `"CS-" ++ jobno`-shaped concatenation if one turns up elsewhere — this was the only instance found.

**`Trade__c` confirmed (2026-08-04)**: `transform-bla.dwl`'s `Business_License_Application__c.Trade__c` = hardcoded `"Industrial Homework (Jewelry Shop) Permit"` — was previously hardcoded `"Labor Standards"` (never documented here, only in the `.dwl` file). Unlike Petroleum's still-open `"TBD"` placeholder (dev question #9) and BiWeeklyPayroll's deliberate `null`, Jewelry's is a confirmed real value now.

**BusinessLicense `Status` updated to match Petroleum's rule (2026-08-04)** — `transform-business-license.dwl`, previously undocumented here (only `transform-bla.dwl`'s BLA-level `Status` was written up). Old rule: `if (SourceFileType == "Current") "Active" else "Inactive"`, no AR check. New rule (confirmed `"Active"`/`"Expired"` vocabulary, matching Petroleum exactly rather than keeping Jewelry's `"Inactive"`): `SourceFileType == "Historical"` → always `"Expired"`; `SourceFileType == "Current"` → `"Active"` if that `jobno` has a `2026` `deposit_date` in `vars.laborArRows`, else `"Expired"`. Own local `matchingArRows`/`hasCurrentYearDeposit` computation inside `transform-business-license.dwl` (same values `transform-bla.dwl` computes, duplicated per-file per this project's "no shared vars across transform files" convention). **`Issue_Date__c`/`PeriodStart`/`PeriodEnd`/`Expiration_Date__c` are unchanged** — Jewelry derives these from the real `issue_date` field (last day of month before issue-month, +1 year), independent of `SourceFileType` and independent of AR data entirely; unlike Petroleum (which only has a year-only `license_issued` column and had to derive its date window from the 2026-deposit check instead), there's nothing for the new payment check to plug into here.

**BusinessLicense `Business_License_Application__c` (the BL's own lookup back to its parent BLA) gated on BLA `Status` (2026-08-12)** — previously unconditionally `vars.blaId`. Now: `vars.blaId` if the BLA is `"Approved"` (not `"Draft"`), else `null`. Requires `vars.blaStatus` (the BLA's own computed `Status`, captured right after `transform-bla.dwl` runs, before its Create step — see Flow Structure above) since `transform-bla.dwl` and `transform-business-license.dwl` are otherwise standalone files with no shared vars. **Applies to Petroleum too** (`transform-business-license-petroleum.dwl`, same `vars.blaStatus` gate) — **not BiWeeklyPayroll**, which wasn't part of this change.

### Field Mapping

**Invoice__c** (`transform-invoice.dwl`)
| Field | Source |
|---|---|
| Account__c | `vars.accountId` (from jobno lookup — see below) |
| BusinessLicenseApplication__c | `vars.blaId` (from jobno lookup) |
| DueDate__c | `deposit_date`, parsed to DataWeave `Date` type |
| InvoiceDate__c | date field per pymt_type table above, parsed to DataWeave `Date` type |
| InvoiceStatus__c | hardcoded `"Paid"` |

**InvoiceLine__c** (`transform-invoiceline.dwl`)
| Field | Source |
|---|---|
| Invoice__c | `vars.invoiceId` |
| Quantity__c | hardcoded `1` |
| LineType__c | hardcoded `"Base Fee"` |
| ProrateFactor__c | hardcoded `100` |
| UnitPrice__c | `pymt_code_amt` (only — `refund_code_amt`/`misc_code_amt` are not currently loaded; confirm with dev team if that data matters) |

~~ReferenceNumber__c~~ — removed from InvoiceLine__c (field no longer exists / no longer required on this object; still present on Payment__c below).

**Payment__c** (`transform-payment.dwl`)
| Field | Source |
|---|---|
| BusinessLicenseApplication__c | `vars.blaId` |
| Invoice__c | `vars.invoiceId` |
| Amount__c | `pymt_code_amt` |
| PaymentDate__c | `deposit_date`, parsed to DataWeave `Date` type (same rule as DueDate__c) |
| Payment_Method__c | per pymt_type table above |
| Payment_Status__c | hardcoded `"Completed"` |
| ReceiptDate__c | `deposit_date`, parsed to DataWeave `Date` type (same as PaymentDate__c) |
| ReferenceNumber__c | reference # field per pymt_type table above, decimal-stripped (`.00` artifact — see Date Format section's numeric-column note) |

### Flow Structure (`AddInvoices` sub-flow body)
No re-parse needed here — `vars.laborArRows` was already computed once upfront (see section 2's Flow Structure), already filtered/cleaned/sorted oldest-first. `AddInvoices` just iterates over it directly:
```
For Each (Collection: #[vars.laborArRows]):
      → Set Variable: row = #[payload] (Mule's For Each has no built-in per-item variable — see note in section 2's Flow Structure)
      → Transform Message (transform-ar-lookup.dwl — finds {jobno, blaId, accountId} from vars.blaJobnoLog by jobno; {} if no match)
      → Set Variable: blaAccountLookup = payload
      → Set Variable: blaId = vars.blaAccountLookup.blaId
      → Set Variable: accountId = vars.blaAccountLookup.accountId
      → Choice
          When #[vars.blaId != null and vars.accountId != null]:
              → Transform Message (transform-invoice.dwl) → Salesforce Create Invoice__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Invoice__c"; sets invoiceId]
              → Choice
                  When #[vars.invoiceId != null]:
                      → Transform Message (transform-invoiceline.dwl) → Salesforce Create InvoiceLine__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "InvoiceLine__c"]
                      → Transform Message (transform-payment.dwl) → Salesforce Create Payment__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Payment__c"]
                  Otherwise: (skip — Invoice failed, InvoiceLine/Payment not attempted)
          Otherwise: (skip — no matching BLA/Account for this jobno; log as failure — see below)
```

Since a missing jobno match isn't a Salesforce Create failure (there's no `item.exception` to extract — the lookup itself came back empty), log it explicitly in the `Otherwise` branch of the outer Choice:
```
Set Variable: logEntries = (vars.logEntries default []) ++ [{
    jobno: vars.row.jobno, object: "Invoice__c", status: "Failed",
    salesforce_id: null, error_code: "NO_BLA_MATCH",
    error_message: "No matching BLA/Account found in blaJobnoLog for this jobno"
}]
```

### Column Reference (LaborAR.csv)
Columns parse directly into named fields via the CSV header (`header: true`) — the "Index" column below is just for reference, not used for positional access anymore.

| Index | Column | Notes |
|---|---|---|
| 0 | jobno | Same data type/format as labor_std.csv (Text, starts with `"CS-"` for Jewelry) — join key to `vars.blaJobnoLog` (in-memory) |
| 1 | appnumb | number |
| 2 | pymt_code | text |
| 3 | pymt_code_amt | number — used for InvoiceLine__c.UnitPrice__c and Payment__c.Amount__c |
| 4 | refund_code | text — not currently loaded |
| 5 | refund_code_amt | number — not currently loaded |
| 6 | misc_code | text — not currently loaded |
| 7 | misc_code_amt | number — not currently loaded |
| 8 | misc_desc | text |
| 9 | pymt_type | text — discriminator: `K`=Check, `C`=Cash, `M`=Money Order (see pymt_type Discriminator table below) |
| 10 | check_date | date |
| 11 | check_no | text |
| 12 | bank_no | number |
| 13 | check_amt | number |
| 14 | bad_check_flag | text |
| 15 | mo_ord_no | number |
| 16 | mo_ord_date | date |
| 17 | mo_ord_amt | number |
| 18 | cash_recpt_no | number |
| 19 | cash_pymt_date | date |
| 20 | cash_amt | number |
| 21 | tot_pymt_amt | number |
| 22 | deposit_voucher | number |
| 23 | deposit_date | date |
| 24 | budget_acc1 | number |
| 25 | budget_acc2 | number |
| 26 | remarks | text |
| 27 | batchid | text |
| 28 | SourceFileType | `Current` or `Historical` |

### Open Questions
- ~~Grain, InvoiceLine__c mapping, Payment__c mapping, Salesforce field API names~~ — resolved, see Grain / pymt_type Discriminator / Field Mapping above.
- Dev question pending (`dev-questions.md` #5): job `1996350007` has 4 same-day deposits — confirmed this doesn't change the 1-row-per-invoice grain, but worth the dev team's sign-off in case same-day deposits should logically be one invoice.
- `refund_code_amt`/`misc_code_amt` aren't loaded — confirm with dev team whether that's acceptable or whether that data needs to land somewhere.
- Join strategy: a plain filter per row (`transform-ar-lookup.dwl`) is fine at this scale (~150 accounts) — no need for `groupBy` optimization.

---

## 4. Sent Invoice (Cutover) — `AddSentInvoice` sub-flow

For every account sourced from the **Current** portion of `LaborStd.csv` (`SourceFileType == "Current"`), the old system will send an invoice right before cutover that has no corresponding payment record in `LaborAR.csv` — so unlike the AR-driven invoices, this one gets Invoice__c + InvoiceLine__c only, no Payment__c, and a different status.

### Ordering constraint
**This must be the last invoice created for each BLA.** A Salesforce trigger marks whichever invoice was most recently created as the "Active" invoice on the BLA — so this sub-flow is deliberately called *after* `AddInvoices` finishes processing the entire `LaborAR.csv` file, not nested inside the labor_std loop where BLAs are created. Calling it earlier would let an AR-driven invoice created later "win" the Active flag instead.

To make this possible, `blaJobnoLog` entries now also capture `sourceFileType` (see section 2's Flow Structure) — after `AddInvoices` completes, the main flow filters `blaJobnoLog` down to `Current` entries and loops over just those, calling `AddSentInvoice` once per account.

**Update (2026-08-04)**: the filter is no longer a plain inline `sourceFileType == "Current"` check — now also skips any account whose `jobno` already has a `2026` `deposit_date` in `vars.laborArRows` (a real AR payment already came in, so the cutover placeholder invoice isn't needed), same "already paid this year" rule Petroleum's `transform-sent-invoice-filter-petroleum.dwl` uses. Moved into its own file, `transform-sent-invoice-filter.dwl`, mirroring Petroleum's dedicated filter transform rather than staying inline, since the logic is no longer a one-line check.

### Field Mapping

**Invoice__c** (`transform-sent-invoice.dwl`) — all hardcoded except the two lookup Ids:
| Field | Source |
|---|---|
| Account__c | `vars.row.accountId` (from the filtered `blaJobnoLog` entry) |
| BusinessLicenseApplication__c | `vars.row.blaId` (from the filtered `blaJobnoLog` entry) |
| DueDate__c | hardcoded `9/30/2026` |
| InvoiceDate__c | hardcoded `8/1/2026` |
| InvoiceStatus__c | hardcoded `"Sent"` |

**InvoiceLine__c** (`transform-sent-invoiceline.dwl`):
| Field | Source |
|---|---|
| Invoice__c | `vars.sentInvoiceId` |
| Quantity__c | hardcoded `1` |
| LineType__c | hardcoded `"Base Fee"` |
| ProrateFactor__c | hardcoded `100` |
| UnitPrice__c | hardcoded `120` |

`Quantity__c`/`LineType__c`/`ProrateFactor__c` are carried over from the AR-side InvoiceLine convention (not separately specified) — confirm with the business if these should differ for the Sent invoice.

No Payment__c is created for this invoice.

### Flow Structure (`AddSentInvoice` sub-flow body)
Self-contained, same pattern as `AddInvoices` — the main flow just calls this once (no input needed; `vars.blaJobnoLog` persists automatically since it's a flow variable), and this sub-flow does its own filtering and looping:
```
Transform Message (transform-sent-invoice-filter.dwl — filters vars.blaJobnoLog to
  Current-sourced entries with no 2026 deposit_date in vars.laborArRows)
Set Variable: currentAccounts = payload
For Each (Collection: #[vars.currentAccounts]):
    Set Variable: row = #[payload] (row = {jobno, blaId, accountId, sourceFileType} — not a labor_std CSV row; no need for separate blaId/accountId Set Variables, transform-sent-invoice.dwl reads vars.row.blaId/vars.row.accountId directly)
    Transform Message (transform-sent-invoice.dwl)
    Salesforce Create Invoice__c (Records: #[[payload]])
    Transform Message: extract result (single-item Result & Log Pattern)
    Set Variable: sentInvoiceResult = payload
    Set Variable: sentInvoiceId = vars.sentInvoiceResult.id
    Set Variable: logEntries append (object: "Invoice__c (Sent)")
    Choice
        When #[vars.sentInvoiceId != null]:
            Transform Message (transform-sent-invoiceline.dwl)
            Salesforce Create InvoiceLine__c (Records: #[[payload]])
            Transform Message: extract result (single-item pattern)
            Set Variable: sentInvoiceLineResult = payload
            Set Variable: logEntries append (object: "InvoiceLine__c (Sent)")
        Otherwise: (skip — Sent invoice failed, InvoiceLine not attempted)
```

Uses `sentInvoiceId`/`sentInvoiceResult` (not `invoiceId`/`invoiceResult`) to avoid any naming collision with `AddInvoices`, even though by the time this runs `AddInvoices` has already finished and those variables are no longer relevant for that row.

---

## 5. Account Status — nested inside `AddAccount`

New object: `Account_Status__c`. One record per account, not per invoice — `Effective_Date__c` is the **oldest** `deposit_date` across all of that account's `LaborAR.csv` rows (an account can have multiple AR rows, e.g. installment payments).

### Design choice: nested in `AddAccount`, not a separate post-`AddInvoices` sub-flow
Originally designed as a separate `AddAccountStatus` sub-flow that ran after `AddInvoices` completed. Revised to instead live directly inside `AddAccount`, gated on `vars.accountId != null`, because `vars.laborArRaw` is read before any inserts (including Account) — so the data's already available at Account-creation time, in the same per-row loop, no separate post-processing pass needed.

Initially this meant re-parsing `laborArRaw` from scratch inside the transform on every single account (O(rows × accounts)) — simple, but wasteful. Revised again: `vars.laborArRows` (filter/clean/sort) is now computed **once, upfront**, right after `LaborAR.csv` is read (see section 2's Flow Structure), before the main labor_std `For Each` even starts. Both `AddAccount` (filtered to one jobno) and `AddInvoices` (iterated whole) now just reuse that one pre-parsed `vars.laborArRows` — no re-parsing anywhere.

### Field Mapping (`transform-account-status.dwl`)
| Field | Source |
|---|---|
| Account__c | `vars.accountId` |
| Effective_Date__c | oldest `deposit_date` among `vars.laborArRows` matching `vars.row.jobno`, parsed to DataWeave `Date` type (same `Date`-not-`String` rule as Invoice__c/Payment__c date fields); `null` if no matching AR rows |
| Status__c | hardcoded `"Active"` for all |

### `transform-account-status.dwl`
```
%dw 2.0
output application/java

var matchingRows = vars.laborArRows filter (row) -> row.jobno == vars.row.jobno

var oldestDepositDate = if (sizeOf(matchingRows) > 0)
    (matchingRows orderBy (row) -> row.deposit_date as Date {format: "M/d/yyyy"})[0].deposit_date
  else null
---
{
    Account__c: vars.accountId,
    Effective_Date__c: if ((oldestDepositDate default "") != "") oldestDepositDate as Date {format: "M/d/yyyy"} else null,
    Status__c: "Active"
}
```

### Flow Structure (nested in `AddAccount`, see section 2's Flow Structure for full context)
```
Salesforce Create Account (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Account"]
Choice
    When #[vars.accountId != null]:
        Transform Message (transform-account-status.dwl)
        Salesforce Create Account_Status__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Account_Status__c"]
    Otherwise: (skip — Account failed, Account_Status__c not attempted)
```

---

## 6. Next Work Unit: Petroleum (In Progress)

Source data is very similar to Jewelry — but the `Petroleum` flow is being **built from scratch** in Studio, not copied from Jewelry's flow file. A raw filesystem copy of `Jewelry.xml` to `Petroleum.xml` was tried first and caused Studio to treat the two as linked (editing a property in one changed the same property in the other — root cause not diagnosed, likely Studio project/global-element caching) — see [[project_anypoint_salesforce_connectivity]]. Slower to build by hand, but avoids that bug. **Naming note**: the client uses "Mercantile" and "Petroleum" interchangeably — source files are prefixed `Merc` (`MercStd`, `MercAR`), but the work unit/Salesforce-facing naming stays "Petroleum" throughout this doc.

### Trigger File — `LoadReadyFlagPetroleum.csv`
Own sentinel file, separate from Jewelry's (see TODO in section 2 to rename Jewelry's to match: `LoadReadyFlagJewelry.csv`) — same reasoning and settings as Jewelry's trigger (section 2): Min Size `1`, created only after `MercStd.csv`/`MercAR.csv` (and the four truck files) are fully in place.

### Work Units
| File | Description |
|---|---|
| `MercStd.csv` | Petroleum equivalent of `LaborStd.csv` |
| `MercAR.csv` | Petroleum equivalent of `LaborAR.csv` |

**No `jobno` field anywhere in Petroleum** — unlike Jewelry, both `MercStd.csv` and `MercAR.csv` are keyed purely by `licenseno`. Confirmed field lists:
- `MercStd.csv`: `licenseno, processed, compname, respparty, add1, add2, city, state, zip, area_code, phone_no, contact_fname, contact_mi, contact_lname, contact_area_code, contact_telephone, email_addr, no_trucks, certificate, inspect_date, reinspect_date, no_insp_truck, no_non_truck, no_show, license_issued, insurance_agent, insurance_company, ins_expire_date, certif_dmv, certif_gu, date_issued, comments, batch_id` — no `jobno`, no `ID`
- `MercAR.csv`: `licenseno, pymt_amt, pymt_type, check_date, check_no, bank_no, check_amt, bad_check_flag, mo_ord_no, mo_ord_date, mo_ord_amt, cash_recpt_no, cash_pymt_date, cash_amt, tot_pymt_amt, deposit_voucher, deposit_date, budget_acc1, budget_acc2` — no `jobno`. Note the field is `tot_pymt_amt`, not `tot_pymt` (fixed in `transform-bla-petroleum.dwl`, which had assumed the Jewelry/`LaborAR.csv` name).

**`MercStd`/`MercAR` date columns hit the same `0:00:00` Access export issue as Jewelry's `LaborAR.csv`** (see section 3's Date Format note) — `deposit_date` (`MercAR`) came through as e.g. `8/23/2016 0:00:00`, failing the `Date {format: "M/d/yyyy"}` coercion with the same "cannot coerce String to Date" error seen on Jewelry. Root cause and fix are identical: the Access column was typed as Date/Time; retype it to **Short Text** before CSV export to drop the time component while keeping the non-padded `M/d/yyyy` string. Confirmed on `MercAR.deposit_date`, `MercStd.date_issued`, and (while testing AQR — it threw the same coercion error via `transform-assessment-question-response-petroleum.dwl`'s `PET Policy Expiration` question) `MercStd.ins_expire_date`, all fixed by retyping to Short Text. `MercAR`'s `check_date`/`mo_ord_date`/`cash_pymt_date` still haven't been individually confirmed — check each before assuming it's clean.

**`SourceFileType` still applies** — these field lists are the native MercStd/MercAR table columns; `SourceFileType` (`Current`/`Historical`) is a column manually appended during export, same pattern as Jewelry's `LaborAR.csv` (not the automated `ImportSourceData` flow, which only covers `LaborStd.csv`) — so `vars.row.SourceFileType` is available on every row read from the final `MercStd.csv`/`MercAR.csv`, same as Jewelry, even though it wasn't in the "native fields" list above.

This ripples through several places that assumed a jobno, mirroring Jewelry too closely at first:
- `transform-filter-and-name-petroleum.dwl` / `transform-ar-filter-and-name-petroleum.dwl` — filter/clean `licenseno` only, no jobno handling, no "ID" rename (fixed, see commit history)
- `transform-location-petroleum.dwl` — `Description` reads "...Address for License No " ++ licenseno (was jobno)
- `transform-bla-petroleum.dwl` — `Description` reads "Legacy License Number: " ++ licenseno (was jobno); `ApplicationType` (New/Renewal) has no equivalent to Jewelry's jobno-last-2-digits trick — hardcoded `"TBD"` placeholder, logged as dev question #11
- **Still open**: Jewelry's `AddInvoices`/`blaJobnoLog` join Invoice__c/Payment__c back to the right BLA via `jobno`. Petroleum has no jobno to join on, so this needs a `blaLicenseLog` (or similar) keyed by `licenseno` instead — not yet designed, flag when building that part of the flow.

### Flow Structure (in progress — built incrementally in Studio, this reflects current state)
```
On New or Updated File (C:\data\, LoadReadyFlagPetroleum.csv)

File Read (Path: C:\data\MercStd.csv)
  → Transform Message (transform-filter-and-name-petroleum.dwl — filters rows with an invalid
    licenseno, strips Access's ".0" decimal suffix off licenseno; no jobno, no "ID" column,
    unlike LaborStd.csv)
  → Set Variable: mercStdRows = #[payload]

File Read (Path: C:\data\MercAR.csv)
  → Transform Message (transform-ar-filter-and-name-petroleum.dwl — same licenseno clean-up,
    sorts by deposit_date ascending)
  → Set Variable: mercArRows = #[payload] (deliberately distinct from Jewelry's vars.laborArRows —
    referenced by transform-bla-petroleum.dwl's AmountPaid lookup and
    transform-account-status-petroleum.dwl)
```
The vehicles file reads + `transform-vehicles-combine.dwl` join (see Vehicles Flow Structure above) feed into `vars.truckRows`, then `InitAssessmentQuestionVersionPetroleum`/`InitAccountRecordTypePetroleum` sub-flows run once (see above), then the main `For Each` over `vars.mercStdRows` starts.

**Account/Contact field mismatches vs. Jewelry** — `MercStd.csv` has a very different shape than `LaborStd.csv` for these two objects, caught after assuming Jewelry's `transform2-account.dwl`/`transform-contact.dwl` fields would carry over:
- **Account** (`transform-account-petroleum.dwl`, new file) — Jewelry's account fields (`fein`, `name`, `company`, `bustype`, `sic`) don't exist on `MercStd`. Petroleum only populates: `RecordTypeId` (`vars.accountRecordTypeId`), `Name` ← `compname`, `DBA_Name__c` ← `respparty`, `BillingStreet`/`BillingCity`/`BillingPostalCode` (same `add1`+`add2`/`city`/`zip` logic as Jewelry). No `Federal_Tax_ID__c`, `Business_Entity_Type__c`, or `SicDesc` — left unset entirely, not even null. **`BillingStateCode` (revised 2026-08-12, supersedes `BillingState`)**: `upper(vars.row.state default "")` — the `stateNames` 2-letter→full-name lookup table was dropped here entirely; Petroleum now sets the state-code field directly, uppercased, instead of resolving to a full state name. **Same-day change applied to all three work units** — Jewelry (`transform2-account.dwl`) and BiWeeklyPayroll (`transform-account-biweeklypayroll.dwl`) both made the identical switch; `stateNames` no longer exists in any Account transform on this project.
- **Contact** (`transform-contact-petroleum.dwl`, new file) — Jewelry's `respparty1`-`respparty4` free-text-with-title pattern doesn't apply; `MercStd` has exactly one already-structured contact: `contact_fname`/`contact_mi`/`contact_lname` (no parsing needed), `contact_area_code`+`contact_telephone` → `Phone` (format assumption: `"area-telephone"`, not yet confirmed), `email_addr` → `Email` (Jewelry's Contact creation never sets one), `Title` hardcoded `"Petroleum"` (not derived, unlike Jewelry's title-parsing). **Only created if `contact_fname` or `contact_lname` is non-blank** — unlike Jewelry's up-to-4 loop, this is a single optional Contact, so the transform returns `[]` (not a list with a mostly-empty record) when both are blank.

**Issue-date equivalent** — Jewelry's `transform-business-license.dwl`/`transform-assessment.dwl`/`transform-partyaddress.dwl` all derive their date fields from `vars.row.issue_date`, which doesn't exist on `MercStd` either. Confirmed: use `date_issued` for all three (same field already used for the "PET Date App Received" AQR question) — new files `transform-business-license-petroleum.dwl`, `transform-assessment-petroleum.dwl`, `transform-partyaddress-petroleum.dwl`, otherwise identical to Jewelry's, `M/d/yyyy` format per the existing MercStd date-format assumption (also now Jewelry's own format since `issue_date` was retyped to Short Text 2026-07-21 — see section 3's Date Format note).

**Account_Status__c** (`transform-account-status-petroleum.dwl`, new file) — same oldest-`deposit_date`-among-matching logic as Jewelry's `transform-account-status.dwl`, just matched by `licenseno` instead of `jobno`, and reading `vars.mercArRows` instead of `vars.laborArRows`.

**Reused as-is, no Petroleum variant needed**: `transform-address.dwl` (Address__c — no jobno/issue_date reference, `add1`/`add2`/`city`/`state`/`zip` all present on `MercStd`), `transform-location-results.dwl` (pure Create-response mapping, no row fields).

**`vars.licenseTypeId`** — referenced by both `transform-bla-petroleum.dwl` and `transform-business-license-petroleum.dwl`. **Stopgap wired into Studio** (both Jewelry and Petroleum): a Salesforce Query + Set Variable added right before the BLA transform to populate it. Dev question #1 stays open regardless — this unblocks testing, but isn't confirmed as the right long-term source/logic.

**`blaLicenseLog`, not `blaJobnoLog`** — Petroleum's equivalent of Jewelry's `blaJobnoLog` is keyed by `licenseno` instead of `jobno`; used later by a licenseno-keyed `AddInvoices` equivalent (not yet built, see earlier note).

**Log entries use `licenseno` under the existing `jobno` column** — rather than changing the `import_log` table/CSV schema, Petroleum's `logEntries` appends keep the same shape as Jewelry's (`jobno, object, status, salesforce_id, error_code, error_message`) and just put `vars.row.licenseno` in the `jobno` slot — a deliberate reuse of the generic "row business key" column, not a mistake.

### Flow Structure — main `For Each` (Petroleum)
```
For Each row: (Collection: #[vars.mercStdRows])
    → Set Variable: row = #[payload]

    → Flow Reference: AddAccountPetroleum
        → Transform Message (transform-account-petroleum.dwl)
        → Salesforce Create Account (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
          object: "Account"; sets accountId] (jobno slot in logEntries = vars.row.licenseno)
        → Choice
            When #[vars.accountId != null]:
                → Transform Message (transform-account-status-petroleum.dwl)
                → Salesforce Create Account_Status__c (Records: #[[payload]]) → [Result & Log
                  Pattern → logEntries, object: "Account_Status__c"]
            Otherwise: (skip)

    → Choice (**new outer gate, applied and confirmed in Studio for all three work units,
        2026-07-29** — everything below, through the end of AddBusinessLicenseAppPetroleum, used to
        run unconditionally regardless of whether Account creation actually succeeded; Salesforce
        happily let Location/Address__c/PartyAddress__c/Contact/BLA/BusinessLicense/Assessment/AQR
        all get created with a null AccountId, since none of those fields are required. Same fix
        applied to Jewelry's equivalent gate (section 2, wrapping `AddLocationsAndAddresses`
        onward) and to BiWeeklyPayroll's main per-row sequencing. Each unit's `Cleanup*` sub-flow
        (import_log.csv write + processed-file archiving) is unaffected — it's called once after
        the whole `For Each` completes, not per-row, so it still always runs regardless of any
        individual row's Account/downstream outcomes.)
        When #[vars.accountId != null]:

    → Flow Reference: AddLocationsAndAddressesPetroleum
        → Transform Message (transform-location-petroleum.dwl — 1 or 2 items)
        → Set Variable: locationList = payload
        → Salesforce Create Location(s): Records = vars.locationList
        → Transform Message (transform-location-results.dwl — reused, unchanged)
        → Set Variable: locationResults = payload
        → For Each (Collection: #[vars.locationResults]):
            → Set Variable (locationId = #[payload.locationId])
            → Set Variable (addressType = #[payload.addressType])
            → Set Variable: logEntries = (vars.logEntries default []) ++ [{ jobno: vars.row.licenseno,
              object: "Location", status: if (payload.success) "Success" else "Failed",
              salesforce_id: vars.locationId, error_code: payload.errorCode, error_message: payload.errorMessage }]
            → Choice
                When #[vars.locationId != null]:
                    → Transform Message (transform-address.dwl — reused, unchanged) → Salesforce
                      Create Address__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                      object: "Address__c"; sets addressId]
                    → Choice
                        When #[vars.addressId != null]:
                            → Transform Message (transform-partyaddress-petroleum.dwl) → Salesforce
                              Create PartyAddress__c (Records: #[[payload]]) → [Result & Log Pattern
                              → logEntries, object: "PartyAddress__c"]
                        Otherwise: (skip — Address failed)
                Otherwise: (skip — Location failed, Address/PartyAddress not attempted)

    → Flow Reference: AddContactsPetroleum (rewritten 2026-07-24 — per-candidate lookup-before-create,
        same restructure as Jewelry's AddContacts above, but matching on Email + name since
        `email_addr` exists in Petroleum's source data)
        → Transform Message (transform-contact-petroleum.dwl — 0 or 1 candidate Contact, see field
          mismatch note above)
        → Set Variable: contactCandidates = payload
        → Set Variable: contactId = null (reset per-row, same reasoning as Jewelry's AddContacts)
        → For Each (Collection: #[vars.contactCandidates])
            → Set Variable: candidate = #[payload]
            → Set Variable: candidateFirstNameEsc = #[(vars.candidate.FirstName default "") replace "'" with "\\'"]
            → Set Variable: candidateLastNameEsc = #[(vars.candidate.LastName default "") replace "'" with "\\'"]
            → Set Variable: candidateEmailEsc = #[(vars.candidate.Email default "") replace "'" with "\\'"]
            → Salesforce Query: SELECT Id FROM Contact WHERE Email = ':em' AND FirstName = ':fn' AND LastName = ':ln'
                (Parameters: #[{em: vars.candidateEmailEsc, fn: vars.candidateFirstNameEsc, ln: vars.candidateLastNameEsc}])
            → Set Variable: contactMatches = payload
            → Choice
                When #[sizeOf(vars.contactMatches default []) == 1]:
                    → Set Variable: matchedContactId = #[vars.contactMatches[0].Id]
                    → Transform Message (transform-accountcontactrelation.dwl) → Salesforce Create
                      AccountContactRelation (Records: #[[payload]]) → [Result & Log Pattern →
                      logEntries, object: "AccountContactRelation"]
                    → Choice
                        When #[vars.contactId == null]: Set Variable: contactId = vars.matchedContactId
                        Otherwise: (leave contactId as-is)
                When #[sizeOf(vars.contactMatches default []) > 1]:
                    → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                          licenseno: vars.row.licenseno, object: "Contact", status: "Skipped - Ambiguous Match",
                          salesforce_id: null, error_code: null,
                          error_message: "Multiple existing Contacts matched on email + name: " ++
                              (vars.candidate.FirstName default "") ++ " " ++ (vars.candidate.LastName default "") ++
                              " <" ++ (vars.candidate.Email default "") ++ ">"
                              (2026-07-28 — includes the candidate's name/email in the message)
                      }]
                Otherwise: (0 matches — create a new Contact, exactly as before)
                    → Salesforce Create Contact (Records: #[[vars.candidate]])
                    → Transform Message: extract result, Result & Log Pattern → Set Variable: contactResult = payload
                    → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                          licenseno: vars.row.licenseno, object: "Contact",
                          status: if (vars.contactResult.success) "Success" else "Failed",
                          salesforce_id: vars.contactResult.id, error_code: vars.contactResult.errorCode,
                          error_message: vars.contactResult.errorMessage
                      }]
                    → Choice
                        When #[vars.contactId == null]: Set Variable: contactId = vars.contactResult.id
                        Otherwise: (leave contactId as-is)
          (`vars.contactId` still ends up holding the created-or-matched Contact's Id for
          transform-bla-petroleum.dwl's PrimaryOwnerId, same as before this restructure. Petroleum
          only ever produces 0 or 1 candidate, so the For Each runs at most once per row.)

    → Transform Message (transform-vehicles-petroleum.dwl) → Set Variable: deliveryVehiclesJson =
        payload (**moved here 2026-07-28** — must run before transform-aqr-questions-petroleum.dwl
        below, which now reads vars.deliveryVehiclesJson for the PET_Delivery_Vehicles question;
        previously ran deeper in this chain, ahead of the old AQR-creation step, which broke once
        that step's logic moved into the new upfront transform below — see section 10)
    → Transform Message (transform-aqr-questions-petroleum.dwl — see section 10; resolves the
        full per-question AQR answer list from vars.row/vars.aqvMap/vars.deliveryVehiclesJson,
        doesn't need assessmentId/blaId) → Set Variable: aqrQuestions = payload
    → Flow Reference: AddBusinessLicenseAppPetroleum
        → Transform Message (transform-bla-petroleum.dwl) → Set Variable: blaStatus =
          #[payload.Status] (new 2026-08-12 — same reasoning as Jewelry's equivalent step,
          section 2: captures BLA's own computed Status so transform-business-license-petroleum.dwl
          can gate Business_License_Application__c on it below)
        → Salesforce Create Business License Application (AccountId = accountId, Records: #[[payload]])
          → [Result & Log Pattern → logEntries, object: "BusinessLicenseApplication"; sets blaId]
        → Choice
            When #[vars.blaId != null]:
                → Set Variable: blaLicenseLog = (vars.blaLicenseLog default []) ++ [{ licenseno:
                  vars.row.licenseno, blaId: vars.blaId, accountId: vars.accountId, sourceFileType:
                  vars.row.SourceFileType }]
                → Choice (**restructured 2026-08-14** — License creation gated on BLA Status;
                  Assessment/AQR/ContentNote moved out from under License's success path so they
                  still run when License is skipped)
                    When #[vars.blaStatus == "Approved"]:
                        → Transform Message (transform-business-license-petroleum.dwl) → Salesforce Create
                          Business License (linked to blaId, Records: #[[payload]]) → [Result & Log Pattern
                          → logEntries, object: "BusinessLicense"; sets businessLicenseId]
                        → Choice
                            When #[vars.businessLicenseId != null]:
                                → Transform Message (transform-bla-license-update.dwl) → Salesforce
                                  Update Business License Application (Records: #[[payload]]) →
                                  [Result & Log Pattern → logEntries, object: "BusinessLicenseApplication
                                  (LicensePermitNameId)"]
                            Otherwise: (skip — Business License failed, LicensePermitNameId not set)
                    Otherwise: (skip — BLA is Draft, Business License/LicensePermitNameId not attempted)
                → Transform Message (transform-assessment-petroleum.dwl) → Salesforce Create Assessment
                  (linked to blaId, Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                  object: "Assessment"; sets assessmentId]
                → Transform Message (transform-assessment-question-response-petroleum.dwl — see
                  section 10; simplified 2026-07-28 to just map vars.aqrQuestions, which now
                  carries the already-resolved PET_Delivery_Vehicles answer — the
                  transform-vehicles-petroleum.dwl/deliveryVehiclesJson step that used to sit here
                  moved earlier, ahead of AddBusinessLicenseAppPetroleum, see this section's Flow
                  Structure above)
                → Salesforce Create Assessment Question Response (Records: #[payload]) → [List Result
                  & Log Pattern → logEntries, object: "AssessmentQuestionResponse"]
                → Transform Message (transform-contentnote-petroleum.dwl) → Salesforce Create
                  ContentNote (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                  object: "ContentNote"; sets contentNoteId]
                → Choice
                    When #[vars.contentNoteId != null]:
                        → Transform Message (transform-contentdocumentlink-petroleum.dwl) →
                          Salesforce Create ContentDocumentLink (Records: #[[payload]]) → [Result
                          & Log Pattern → logEntries, object: "ContentDocumentLink"]
                    Otherwise: (skip — ContentNote failed)
            Otherwise: (skip — BLA failed, BL/Assessment/AQR/ContentNote not attempted)
        Otherwise: (skip row entirely — Account failed, Location/Address/PartyAddress/Contact/
            BLA/BusinessLicense/Assessment/AQR/ContentNote not attempted)
```
**Update (2026-07-14)**: `import_log.csv`/processed-file-archiving now built as a separate **`CleanupPetroleum`** sub-flow, called at the very end of the main flow (after the `For Each`, `AddInvoicesPetroleum`, **and now `AddSentInvoicePetroleum`** — see below — all complete) — kept as its own named sub-flow rather than inline steps at the tail of the main flow body, for the same "one responsibility per sub-flow" reasoning as `AddAccount`/`AddContacts`/etc. Contains: Set Variable `logFilename` (built once, timestamped — see note below), then File Write `#[vars.logFilename]` (`vars.logEntries as CSV`), then File Move `MercStd.csv`/`MercAR.csv`/all 4 truck files → `C:\data\processed\`, done last so a mid-flow error leaves source files in place for retry. ~~**TODO**: Jewelry doesn't have this yet either~~ — done (2026-07-20): Jewelry now has its own `CleanupJewelry` sub-flow, same pattern (`LaborStd.csv`/`LaborAR.csv` archiving).

Right after the main `For Each` completes (same position as Jewelry's `bla_jobno_map.csv` write relative to its `AddInvoices` call), before `Flow Reference: AddInvoicesPetroleum`:
```
File Write: C:\data\bla_license_map.csv (overwrite, content = #[vars.blaLicenseLog as CSV] —
  debug/audit artifact, same as Jewelry's bla_jobno_map.csv; AddInvoicesPetroleum uses
  vars.blaLicenseLog directly in memory, no read-back needed)
```

### AddInvoicesPetroleum sub-flow
Licenseno-keyed equivalent of Jewelry's `AddInvoices` (section 3) — same grain (1 row = 1 Invoice__c = 1 InvoiceLine__c = 1 Payment__c), same `pymt_type` discriminator (`K`/`C`/`M` → Check/Cash/Money Order), called once via Flow Reference after the main `For Each` (and the `bla_license_map.csv` write above) complete, reading `vars.mercArRows` (already parsed/sorted oldest-first by `transform-ar-filter-and-name-petroleum.dwl`).

**Field differences from `LaborAR.csv`** — `MercAR.csv` has `pymt_amt` where `LaborAR.csv` has `pymt_code_amt`, and has no `pymt_code`/`refund_code`/`refund_code_amt`/`misc_code`/`misc_code_amt`/`misc_desc`/`appnumb`/`batchid`/`remarks` at all (see the confirmed `MercAR.csv` field list earlier in this section). Otherwise the fields `AddInvoices` needs (`pymt_type`, `check_date`/`check_no`, `cash_pymt_date`/`cash_recpt_no`, `mo_ord_date`/`mo_ord_no`, `deposit_date`) all exist on `MercAR.csv` unchanged.

- **`transform-invoice-petroleum.dwl`** (new file) — **Correction**: initially reused `transform-invoice.dwl` as-is since no source fields differ, but Petroleum has its own business rule for `InvoiceDate__c`: use the `pymt_type`-driven date (`check_date`/`cash_pymt_date`/`mo_ord_date`) same as Jewelry, but if that date is blank, **fall back to `deposit_date`** instead of leaving it `null`. Jewelry's `transform-invoice.dwl` has no such fallback. `DueDate__c`/`InvoiceStatus__c` logic otherwise unchanged.
- **`transform-invoiceline-petroleum.dwl`** (new file) — same as `transform-invoiceline.dwl` except `UnitPrice__c` reads `vars.row.tot_pymt_amt` instead of `vars.row.pymt_code_amt` — **not** `pymt_amt` (same correction as `Payment__c.Amount__c` above — both use the total payment amount), and defaults to `0` (not `null`) when blank — deliberate Petroleum-specific choice, unlike Jewelry's `null`-on-blank.
- **`transform-payment-petroleum.dwl`** (new file) — same as `transform-payment.dwl` except `Amount__c` reads `vars.row.tot_pymt_amt` instead of `vars.row.pymt_code_amt` — **not** `pymt_amt` (confirmed correction: `Payment__c.Amount__c` is the total payment amount, same field `transform-bla-petroleum.dwl`'s `AmountPaid` lookup already uses) — and, same as `UnitPrice__c` above, defaults to `0` (not `null`) when blank; `PaymentDate__c`/`ReceiptDate__c`/`Payment_Method__c`/`ReferenceNumber__c` logic unchanged. Also populates `Notes__c: "Bank_NO" ++ bankNo` (Petroleum-only field, no Jewelry equivalent) — `bank_no` is a numeric Access column, so it gets the same defensive `splitBy "."` decimal-strip treatment as `check_no`/`cash_recpt_no`/`mo_ord_no`. **Hit and resolved**: adding `Notes__c` initially threw `SALESFORCE:INVALID_INPUT` with an unhelpful masked error (`Unable to find a deserializer for the type common.api.soap.wsdl.QueryResult` — a Mule Salesforce connector quirk that hides the real fault behind a generic deserialization crash). Root cause was the same class of issue as `dev-questions.md` #3 (`Legacy_License_Number__c`): the integration user's profile lacked Edit field-level security on `Payment__c.Notes__c`. Fixed by granting FLS access, same as before — worth checking FLS first (before assuming a field-type/value problem) any time a brand-new custom field throws this specific masked deserializer error on Create.
- **`transform-ar-lookup-petroleum.dwl`** (new file) — `(vars.blaLicenseLog filter (r) -> r.licenseno == vars.row.licenseno)[0] default {}`, licenseno equivalent of `transform-ar-lookup.dwl`'s jobno filter.

Flow Structure (mirrors section 3's `AddInvoices`, licenseno instead of jobno throughout):
```
For Each (Collection: #[vars.mercArRows]):
      → Set Variable: row = #[payload]
      → Transform Message (transform-ar-lookup-petroleum.dwl — finds {licenseno, blaId, accountId}
        from vars.blaLicenseLog by licenseno; {} if no match)
      → Set Variable: blaAccountLookup = payload
      → Set Variable: blaId = vars.blaAccountLookup.blaId
      → Set Variable: accountId = vars.blaAccountLookup.accountId
      → Choice
          When #[vars.blaId != null and vars.accountId != null]:
              → Transform Message (transform-invoice-petroleum.dwl — InvoiceDate__c falls back to
                deposit_date if the pymt_type-driven date is blank, see below) → Salesforce Create
                Invoice__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                object: "Invoice__c", jobno slot = vars.row.licenseno; sets invoiceId]
              → Choice
                  When #[vars.invoiceId != null]:
                      → Transform Message (transform-invoiceline-petroleum.dwl) → Salesforce Create
                        InvoiceLine__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                        object: "InvoiceLine__c"]
                      → Transform Message (transform-payment-petroleum.dwl) → Salesforce Create
                        Payment__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                        object: "Payment__c"]
                  Otherwise: (skip — Invoice failed, InvoiceLine/Payment not attempted)
          Otherwise: (skip — no matching BLA/Account for this licenseno; log explicitly, same
            NO_BLA_MATCH pattern as section 3, jobno slot = vars.row.licenseno)
```

**Reversed (2026-07-16): Petroleum does carry over a Sent Invoice cutover flow after all.** Originally decided this was Jewelry-only and stripped out of the copied flow.

### AddSentInvoicePetroleum sub-flow

Licenseno-keyed equivalent of section 4's `AddSentInvoice`, called after `AddInvoicesPetroleum` completes (same ordering constraint as Jewelry — this must be the last invoice created per BLA so the Salesforce trigger marks it "Active"). Field mapping and structure are otherwise identical to Jewelry's — same hardcoded `DueDate__c: 9/30/2026`, `InvoiceDate__c: 8/1/2026`, `InvoiceStatus__c: "Sent"`, no `Payment__c`, same `UnitPrice__c: 120`/`Quantity__c: 1`/`LineType__c: "Base Fee"`/`ProrateFactor__c: 100` InvoiceLine__c — **one rule difference**:

**Skip the Sent invoice entirely if `MercAR` already shows a 2026 `deposit_date` for that `licenseno`** — same "already paid this year" check `transform-bla-petroleum.dwl`'s Status rule uses (a real AR payment already came in, so the cutover placeholder invoice isn't needed). Unlike Jewelry, where every Current-sourced account unconditionally gets a Sent invoice.

New files:
- **`transform-sent-invoice-filter-petroleum.dwl`** — replaces the plain `sourceFileType == "Current"` filter Jewelry uses inline. Filters `vars.blaLicenseLog` to entries where `sourceFileType == "Current"` **and** no matching `vars.mercArRows` row for that `licenseno` has a `deposit_date` whose year is `2026` (same hardcoded-2026, filter/`sizeOf`-based check as `transform-bla-petroleum.dwl`, wrapped in a local `fun hasCurrentYearDeposit(licenseno)` here since it's applied per log entry rather than once).
  - **Debugging (2026-07-16), resolved**: no Sent invoices were coming out at all. Traced via a Logger dumping `vars.blaLicenseLog` right before this Transform Message step — it came back `null`. Root cause: a Studio-side variable naming typo, unrelated to this file's DataWeave — the Set Variable step(s) referenced `blaLicensenoLog`, not `blaLicenseLog` (the name this transform, `AddInvoicesPetroleum`, and `transform-ar-lookup-petroleum.dwl` all actually use). Not a precedence bug after all; the defensive parens added around `not` (`(entry.sourceFileType == "Current") and (not hasCurrentYearDeposit(entry.licenseno))`) were unnecessary but left in place since they're harmless and match this project's established caution around keyword-operator precedence (see the `contains`/`or` gotcha in the DataWeave Reference section).
- **`transform-sent-invoice-petroleum.dwl`** — identical field mapping to `transform-sent-invoice.dwl` (reads `vars.row.accountId`/`vars.row.blaId` from the filtered `blaLicenseLog` entry, same as Jewelry reads from `blaJobnoLog`).
- **`transform-sent-invoiceline-petroleum.dwl`** — identical to `transform-sent-invoiceline.dwl`.

### Flow Structure (`AddSentInvoicePetroleum` sub-flow body)
Same shape as Jewelry's `AddSentInvoice` (section 4), just the new filter transform in place of the inline `sourceFileType` filter:
```
Transform Message (transform-sent-invoice-filter-petroleum.dwl — filters vars.blaLicenseLog to
  Current-sourced entries with no 2026 deposit_date in vars.mercArRows)
Set Variable: currentLicenses = payload
For Each (Collection: #[vars.currentLicenses]):
    Set Variable: row = #[payload] (row = {licenseno, blaId, accountId, sourceFileType})
    Transform Message (transform-sent-invoice-petroleum.dwl)
    Salesforce Create Invoice__c (Records: #[[payload]])
    Transform Message: extract result (single-item Result & Log Pattern)
    Set Variable: sentInvoiceResult = payload
    Set Variable: sentInvoiceId = vars.sentInvoiceResult.id
    Set Variable: logEntries append (object: "Invoice__c (Sent)", jobno slot = vars.row.licenseno)
    Choice
        When #[vars.sentInvoiceId != null]:
            Transform Message (transform-sent-invoiceline-petroleum.dwl)
            Salesforce Create InvoiceLine__c (Records: #[[payload]])
            Transform Message: extract result (single-item pattern)
            Set Variable: sentInvoiceLineResult = payload
            Set Variable: logEntries append (object: "InvoiceLine__c (Sent)")
        Otherwise: (skip — Sent invoice failed, InvoiceLine not attempted)
```
Called via Flow Reference right after `AddInvoicesPetroleum` (no input needed — `vars.blaLicenseLog`/`vars.mercArRows` persist as flow variables), and **before** `CleanupPetroleum` — update `CleanupPetroleum`'s trigger condition (see below) to wait for this too, not just `AddInvoicesPetroleum`.

**Vehicles** — there's an additional source file listing vehicles, which adds data to a couple of the Assessment Question Responses. Unlike the Jewelry AQR transform (`transform-assessment-question-response.dwl`), which maps a fixed static list of 7 questions, Petroleum's AQR will need to handle **per-vehicle repetition** for whichever questions the vehicle data feeds — similar in shape to how Contacts handle "up to 4" respparty entries (`transform-contact.dwl`), not a fixed-count list.

#### Vehicles source file layout (wide/denormalized)
Four files, all sharing the same column shape — `TrucksReg01`/`TrucksReg02` (Current) and `TrucksHis01`/`TrucksHis02` (Historical), same relationship as `LaborStd`/`HisLaborStd`. The `01`/`02` split exists because the underlying source table was too wide to fit into Access for analysis as a single import, **not** because it's two logical tables — `01` and `02` together are one row per license. **Confirmed**: the split happens in **Excel** (part of the general `.unl` → Excel → Access leg — see section 0), not in Access — `01` gets the columns up through truck slot 39, `02` gets the remaining truck slots plus the trailing non-truck columns (`tot_reg_trucks`, `batch_id`).

Non-repeating columns (present once per row) — confirmed same on `TrucksReg01`/`TrucksHis01`:
| Column | Notes |
|---|---|
| `licenseno` | Join key back to `MercStd`/`MercAR` (same field used in `transform-bla-petroleum.dwl`'s AmountPaid lookup) |
| `inspect_comp_code` | |
| `inspect_comp` | |
| `tot_reg_trucks` | **`TrucksReg02`/`TrucksHis02` only** (not yet confirmed on `TrucksHis02` specifically, but unused downstream either way) |
| `batch_id` | **`TrucksReg02`/`TrucksHis02` only** (same caveat) |

Repeating columns — one set of 5 per truck slot, column names suffixed `N` (**no leading zero** — `truck_make1`, `truck_make2`, ... `truck_make39`/`truck_make40`... not `truck_make01`). **`TrucksReg01`/`02` (Current) and `TrucksHis01`/`02` (Historical) use different names for two of the five columns** — confirmed the hard way after `transform-vehicles-petroleum.dwl` first assumed one name for both:
| Meaning | TrucksReg column | TrucksHis column |
|---|---|---|
| Make | `truck_make` | `truck_make` |
| Year | `year` | `year` |
| Plate/reg number | `reg_truck_numb` | `reg_plate_numb` |
| Equipment number | `equipment_no` | `equipment_no` |
| Tested/sealed | `tested_sealed` | `date_tested` |

Slot numbering is continuous across the two files, not restarting: `N = 1-39` in `TrucksReg01`/`TrucksHis01`, `N = 40-56` in `TrucksReg02`/`TrucksHis02` — so up to **56 truck slots per license**, split 39/17 across the two files. A license with fewer than 56 actual trucks leaves the remaining slot columns blank — the transform needs to filter those out, not create 56 empty vehicle entries per license.

A truck slot `N` is considered populated (included in the output) if any of `truck_makeN`, `yearN`, or the plate column (`reg_truck_numbN`/`reg_plate_numbN` depending on source) is non-blank — `equipment_no` and the tested/sealed column are **not used** anywhere in the Petroleum load and can be ignored. **Correction**: blank slot cells come through from the CSV reader as empty string `""`, not `null` (the column header exists across all 56 slots even when a license has fewer trucks) — `transform-vehicles-petroleum.dwl`'s populated check must test `(value default "") != ""`, not `value != null`; the latter let all 56 slots through as "populated" in testing.

**Raw `.unl` column order (Mule-side reader, in progress, 2026-08-04)**: mirrors this same 39/17 truck-slot split, but read directly from the raw pipe-delimited `.unl` trucks files in Mule (no header row — positional, same `cols`-array/`pluck` rename pattern as `transform-laborstd-raw-name.dwl`) rather than via the manual Excel split producing already-headered `TrucksReg01`/`TrucksReg02`-style CSVs. **Assumed** (not yet confirmed against real data): columns are grouped per truck slot (`truck_make{N}, year{N}, reg_truck_numb{N}, equipment_no{N}, tested_sealed{N}` together, then the next `N`), not grouped by column type across all slots — flag/fix if wrong.

File 1 — `licenseno`, `inspect_comp_code`, `inspect_comp`, then truck slots 1-39 (198 columns):
```
licenseno, inspect_comp_code, inspect_comp, truck_make1, year1, reg_truck_numb1, equipment_no1, tested_sealed1, truck_make2, year2, reg_truck_numb2, equipment_no2, tested_sealed2, truck_make3, year3, reg_truck_numb3, equipment_no3, tested_sealed3, truck_make4, year4, reg_truck_numb4, equipment_no4, tested_sealed4, truck_make5, year5, reg_truck_numb5, equipment_no5, tested_sealed5, truck_make6, year6, reg_truck_numb6, equipment_no6, tested_sealed6, truck_make7, year7, reg_truck_numb7, equipment_no7, tested_sealed7, truck_make8, year8, reg_truck_numb8, equipment_no8, tested_sealed8, truck_make9, year9, reg_truck_numb9, equipment_no9, tested_sealed9, truck_make10, year10, reg_truck_numb10, equipment_no10, tested_sealed10, truck_make11, year11, reg_truck_numb11, equipment_no11, tested_sealed11, truck_make12, year12, reg_truck_numb12, equipment_no12, tested_sealed12, truck_make13, year13, reg_truck_numb13, equipment_no13, tested_sealed13, truck_make14, year14, reg_truck_numb14, equipment_no14, tested_sealed14, truck_make15, year15, reg_truck_numb15, equipment_no15, tested_sealed15, truck_make16, year16, reg_truck_numb16, equipment_no16, tested_sealed16, truck_make17, year17, reg_truck_numb17, equipment_no17, tested_sealed17, truck_make18, year18, reg_truck_numb18, equipment_no18, tested_sealed18, truck_make19, year19, reg_truck_numb19, equipment_no19, tested_sealed19, truck_make20, year20, reg_truck_numb20, equipment_no20, tested_sealed20, truck_make21, year21, reg_truck_numb21, equipment_no21, tested_sealed21, truck_make22, year22, reg_truck_numb22, equipment_no22, tested_sealed22, truck_make23, year23, reg_truck_numb23, equipment_no23, tested_sealed23, truck_make24, year24, reg_truck_numb24, equipment_no24, tested_sealed24, truck_make25, year25, reg_truck_numb25, equipment_no25, tested_sealed25, truck_make26, year26, reg_truck_numb26, equipment_no26, tested_sealed26, truck_make27, year27, reg_truck_numb27, equipment_no27, tested_sealed27, truck_make28, year28, reg_truck_numb28, equipment_no28, tested_sealed28, truck_make29, year29, reg_truck_numb29, equipment_no29, tested_sealed29, truck_make30, year30, reg_truck_numb30, equipment_no30, tested_sealed30, truck_make31, year31, reg_truck_numb31, equipment_no31, tested_sealed31, truck_make32, year32, reg_truck_numb32, equipment_no32, tested_sealed32, truck_make33, year33, reg_truck_numb33, equipment_no33, tested_sealed33, truck_make34, year34, reg_truck_numb34, equipment_no34, tested_sealed34, truck_make35, year35, reg_truck_numb35, equipment_no35, tested_sealed35, truck_make36, year36, reg_truck_numb36, equipment_no36, tested_sealed36, truck_make37, year37, reg_truck_numb37, equipment_no37, tested_sealed37, truck_make38, year38, reg_truck_numb38, equipment_no38, tested_sealed38, truck_make39, year39, reg_truck_numb39, equipment_no39, tested_sealed39
```

File 2 — `licenseno`, then truck slots 40-56, then `tot_reg_trucks`, `batch_id` (88 columns):
```
licenseno, truck_make40, year40, reg_truck_numb40, equipment_no40, tested_sealed40, truck_make41, year41, reg_truck_numb41, equipment_no41, tested_sealed41, truck_make42, year42, reg_truck_numb42, equipment_no42, tested_sealed42, truck_make43, year43, reg_truck_numb43, equipment_no43, tested_sealed43, truck_make44, year44, reg_truck_numb44, equipment_no44, tested_sealed44, truck_make45, year45, reg_truck_numb45, equipment_no45, tested_sealed45, truck_make46, year46, reg_truck_numb46, equipment_no46, tested_sealed46, truck_make47, year47, reg_truck_numb47, equipment_no47, tested_sealed47, truck_make48, year48, reg_truck_numb48, equipment_no48, tested_sealed48, truck_make49, year49, reg_truck_numb49, equipment_no49, tested_sealed49, truck_make50, year50, reg_truck_numb50, equipment_no50, tested_sealed50, truck_make51, year51, reg_truck_numb51, equipment_no51, tested_sealed51, truck_make52, year52, reg_truck_numb52, equipment_no52, tested_sealed52, truck_make53, year53, reg_truck_numb53, equipment_no53, tested_sealed53, truck_make54, year54, reg_truck_numb54, equipment_no54, tested_sealed54, truck_make55, year55, reg_truck_numb55, equipment_no55, tested_sealed55, truck_make56, year56, reg_truck_numb56, equipment_no56, tested_sealed56, tot_reg_trucks, batch_id
```

**Correction (2026-08-04)**: this column order (`reg_truck_numb`/`tested_sealed`, the `TrucksReg`/Current naming) applies to **both** raw source files — confirmed the naming-difference table above (`reg_plate_numb`/`date_tested` for TrucksHis) only applies to the already-Excel-processed `TrucksHis01`/`TrucksHis02` CSVs, not the raw `.unl` source, which uses the same field names regardless of Current/Historical. So `trucks_reg.unl` and `hitrucks.unl` both use the identical `file1Cols`/`file2Cols` (and combined `allCols`) below — only the file names differ.

**Full raw-file column list (`allCols`, 285 columns, positional)** — `file1Cols` (198) followed by `file2Cols` (88) minus its leading duplicate `licenseno` (since `licenseno` only appears once per row in the raw file — see split logic below):
```
licenseno, inspect_comp_code, inspect_comp, truck_make1, year1, reg_truck_numb1, equipment_no1, tested_sealed1, truck_make2, year2, reg_truck_numb2, equipment_no2, tested_sealed2, truck_make3, year3, reg_truck_numb3, equipment_no3, tested_sealed3, truck_make4, year4, reg_truck_numb4, equipment_no4, tested_sealed4, truck_make5, year5, reg_truck_numb5, equipment_no5, tested_sealed5, truck_make6, year6, reg_truck_numb6, equipment_no6, tested_sealed6, truck_make7, year7, reg_truck_numb7, equipment_no7, tested_sealed7, truck_make8, year8, reg_truck_numb8, equipment_no8, tested_sealed8, truck_make9, year9, reg_truck_numb9, equipment_no9, tested_sealed9, truck_make10, year10, reg_truck_numb10, equipment_no10, tested_sealed10, truck_make11, year11, reg_truck_numb11, equipment_no11, tested_sealed11, truck_make12, year12, reg_truck_numb12, equipment_no12, tested_sealed12, truck_make13, year13, reg_truck_numb13, equipment_no13, tested_sealed13, truck_make14, year14, reg_truck_numb14, equipment_no14, tested_sealed14, truck_make15, year15, reg_truck_numb15, equipment_no15, tested_sealed15, truck_make16, year16, reg_truck_numb16, equipment_no16, tested_sealed16, truck_make17, year17, reg_truck_numb17, equipment_no17, tested_sealed17, truck_make18, year18, reg_truck_numb18, equipment_no18, tested_sealed18, truck_make19, year19, reg_truck_numb19, equipment_no19, tested_sealed19, truck_make20, year20, reg_truck_numb20, equipment_no20, tested_sealed20, truck_make21, year21, reg_truck_numb21, equipment_no21, tested_sealed21, truck_make22, year22, reg_truck_numb22, equipment_no22, tested_sealed22, truck_make23, year23, reg_truck_numb23, equipment_no23, tested_sealed23, truck_make24, year24, reg_truck_numb24, equipment_no24, tested_sealed24, truck_make25, year25, reg_truck_numb25, equipment_no25, tested_sealed25, truck_make26, year26, reg_truck_numb26, equipment_no26, tested_sealed26, truck_make27, year27, reg_truck_numb27, equipment_no27, tested_sealed27, truck_make28, year28, reg_truck_numb28, equipment_no28, tested_sealed28, truck_make29, year29, reg_truck_numb29, equipment_no29, tested_sealed29, truck_make30, year30, reg_truck_numb30, equipment_no30, tested_sealed30, truck_make31, year31, reg_truck_numb31, equipment_no31, tested_sealed31, truck_make32, year32, reg_truck_numb32, equipment_no32, tested_sealed32, truck_make33, year33, reg_truck_numb33, equipment_no33, tested_sealed33, truck_make34, year34, reg_truck_numb34, equipment_no34, tested_sealed34, truck_make35, year35, reg_truck_numb35, equipment_no35, tested_sealed35, truck_make36, year36, reg_truck_numb36, equipment_no36, tested_sealed36, truck_make37, year37, reg_truck_numb37, equipment_no37, tested_sealed37, truck_make38, year38, reg_truck_numb38, equipment_no38, tested_sealed38, truck_make39, year39, reg_truck_numb39, equipment_no39, tested_sealed39, truck_make40, year40, reg_truck_numb40, equipment_no40, tested_sealed40, truck_make41, year41, reg_truck_numb41, equipment_no41, tested_sealed41, truck_make42, year42, reg_truck_numb42, equipment_no42, tested_sealed42, truck_make43, year43, reg_truck_numb43, equipment_no43, tested_sealed43, truck_make44, year44, reg_truck_numb44, equipment_no44, tested_sealed44, truck_make45, year45, reg_truck_numb45, equipment_no45, tested_sealed45, truck_make46, year46, reg_truck_numb46, equipment_no46, tested_sealed46, truck_make47, year47, reg_truck_numb47, equipment_no47, tested_sealed47, truck_make48, year48, reg_truck_numb48, equipment_no48, tested_sealed48, truck_make49, year49, reg_truck_numb49, equipment_no49, tested_sealed49, truck_make50, year50, reg_truck_numb50, equipment_no50, tested_sealed50, truck_make51, year51, reg_truck_numb51, equipment_no51, tested_sealed51, truck_make52, year52, reg_truck_numb52, equipment_no52, tested_sealed52, truck_make53, year53, reg_truck_numb53, equipment_no53, tested_sealed53, truck_make54, year54, reg_truck_numb54, equipment_no54, tested_sealed54, truck_make55, year55, reg_truck_numb55, equipment_no55, tested_sealed55, truck_make56, year56, reg_truck_numb56, equipment_no56, tested_sealed56, tot_reg_trucks, batch_id
```

**Split flow (2026-08-04, revised 2026-08-17)** — one read + rename pass building all 285 fields per row, then two independent Transform Message steps each pick their subset of keys via `filterObject` and write their own CSV. `licenseno` is in both `file1Cols` and `file2Cols`, so it survives the filter into both outputs even though the source row only has it once. The read+rename step is now a tracked shared file, **`transform-trucks-raw-name.dwl`** (2026-08-17, reused for both `trucks_reg.unl`/`hitrucks.unl` — no `SourceFileType` parameter needed since neither file carries that column at all, unlike `transform-laborstd-raw-name.dwl`), which also:
- **Trims every field** (`trim(v default "")`, applied to all 285 columns uniformly, right after `pluck` and before the column-name mapping) — added 2026-08-17.
- **Strips the `.0` decimal artifact** from `licenseno` and every `year<N>` column (`needsStrip`/`stripDecimal`, same pattern as `padZip` elsewhere in this project) — added 2026-08-06/07.

The split (`file1Cols`/`file2Cols`) Transform Messages below are **not yet tracked as files** — still only documented here:
```
File Read: trucks_reg.unl (or hitrucks.unl for the Historical side — same flow, different file names)
  → Transform Message (transform-trucks-raw-name.dwl)
  → Set Variable: regTruckRows = payload   (hiTruckRows for the Historical side)

Transform Message (File 1 output):
    %dw 2.0
    output application/csv header=true, quoteValues=true

    var file1Cols = [...198 names above...]
    ---
    vars.regTruckRows map (row) -> row filterObject ((v, k) -> (file1Cols contains (k as String)))
  → File Write: TrucksReg01.csv (TrucksHis01.csv for Historical)

Transform Message (File 2 output):
    %dw 2.0
    output application/csv header=true, quoteValues=true

    var file2Cols = [...88 names above...]
    ---
    vars.regTruckRows map (row) -> row filterObject ((v, k) -> (file2Cols contains (k as String)))
  → File Write: TrucksReg02.csv (TrucksHis02.csv for Historical)
```
Object keys in DataWeave are `Key` values, not plain `String` — the `k as String` cast in the `contains` check is needed for the comparison against the plain-string `file1Cols`/`file2Cols` arrays to work correctly.

**Source files**: `TrucksReg01.csv`, `TrucksReg02.csv`, `TrucksHis01.csv`, `TrucksHis02.csv` — headered CSVs (already-named columns, header: true), sitting in `C:\data\` alongside `MercStd.csv`/`MercAR.csv`. No positional renaming transform needed, unlike raw `laborstd.txt`/`his_lab.txt`.

**Join** — `01`/`02` combined by `licenseno` into one row per license, via `transform-vehicles-combine.dwl` (reused for both the Current pair and the Historical pair, same "one transform, two Set Variable calls" reuse pattern as `transform-laborstd-raw-name.dwl`), then Current + Historical concatenated into `vars.truckRows`:
```
File Read: C:\data\TrucksReg01.csv
  → Set Variable: truckPart1Rows = #[payload]
File Read: C:\data\TrucksReg02.csv
  → Set Variable: truckPart2Rows = #[payload]
Transform Message (transform-vehicles-combine.dwl — joins truckPart1Rows/truckPart2Rows on licenseno)
  → Set Variable: currentTruckRows = #[payload]

File Read: C:\data\TrucksHis01.csv
  → Set Variable: truckPart1Rows = #[payload]
File Read: C:\data\TrucksHis02.csv
  → Set Variable: truckPart2Rows = #[payload]
Transform Message (transform-vehicles-combine.dwl — same transform, reused)
  → Set Variable: historicalTruckRows = #[payload]

Set Variable: truckRows = #[vars.currentTruckRows ++ vars.historicalTruckRows]
```

**InitAssessmentQuestionVersion (Petroleum)** — own sub-flow, not shared with Jewelry's, since it needs a different `Name IN (...)` list (Petroleum's 6 questions vs Jewelry's 7). Same query shape and same `transform-aqv-lookup.dwl` reused (see section 2's version of this sub-flow for why the `ORDER BY ... VersionNumber ASC` + reduce-overwrite pattern gets the latest active version per question):
```
Salesforce Query: SELECT Id, QuestionText, Name, VersionNumber FROM AssessmentQuestionVersion
                   WHERE Name IN ('PET Name on Vehicle Different', 'PET Name on Vehicle',
                   'PET Insurance Company', 'PET Policy Expiration', 'PET Date App Received',
                   'PET_Delivery_Vehicles') AND Status = 'Active'
                   ORDER BY Name ASC, VersionNumber ASC
Transform Message (transform-aqv-lookup.dwl — same transform, reused)
Set Variable: aqvMap = #[payload]
```
**Needs verification in Studio**: confirm these 6 `AssessmentQuestionVersion.Name` values (especially `PET_Delivery_Vehicles`'s underscores) exist and are `Status = 'Active'` before relying on this query.

**InitAccountRecordType (Petroleum)** — built fresh, since Jewelry never actually built this sub-flow (it hardcodes `RecordTypeId` instead — see the correction in section 2). Same `Business_Account` `DeveloperName`, same query as documented in section 2's sub-flow body:
```
Salesforce Query: SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND DeveloperName = 'Business_Account'
Set Variable: accountRecordTypeId = #[payload[0].Id]
```
Placed upfront, alongside the `MercAR.csv` → `vars.mercArRows` read in the main Flow Structure above — parsed once before the main `For Each`, same "parse once, filter per-row inside the transform" pattern Jewelry's `vars.laborArRows` uses (no `SourceFileType` filtering needed here, same as `vars.mercArRows`'s `licenseno`-only matching in `transform-bla-petroleum.dwl`).

#### `PET_Delivery_Vehicles` JSON shape (confirmed)
The AQR field is a long text field — value is a JSON **string** (`write(..., "application/json")`), not a structured field. Confirmed shape is `{rows: [...], columns: [...]}`:

- `rows` — one object per populated truck slot: `{inService, vin, registrationExpiry, state, plateNumber, model, year, make}`. Mapping from source:
  - `make` ← `truck_makeN`, `year` ← `yearN`, `plateNumber` ← `reg_truck_numbN` (TrucksReg) or `reg_plate_numbN` (TrucksHis) — `transform-vehicles-petroleum.dwl` tries both since `vars.truckRows` mixes both sources
  - `vin`, `model` — hardcoded `""` (no source data)
  - `state` — hardcoded `"RI"`
  - `inService` — hardcoded `true` for every truck
  - `registrationExpiry` — **hardcoded placeholder** `"2026-04-09"`, real source unknown — logged as dev question #10
- `columns` — static metadata, identical on every record (field type/name/label for each of the 8 `rows` keys, for whatever UI renders this JSON) — see `transform-vehicles-petroleum.dwl` for the exact literal.

Implemented in `transform-vehicles-petroleum.dwl`, output `vars.deliveryVehiclesJson` (a Transform Message step ahead of the AQR transform), consumed by `transform-assessment-question-response-petroleum.dwl`'s `PET_Delivery_Vehicles` question as `ResponseText`. **Correction**: the transform initially used `output application/json` and returned the `{rows, columns}` object directly, which left `vars.deliveryVehiclesJson` holding a structured Java Map, not a literal string — this passed a non-String into `ResponseText` and threw the same Salesforce-connector `ArrayStoreException` (`arraycopy: element type mismatch ... java.lang.String`) as the `ChoiceValue` Boolean issue above. Fixed by switching to `output application/java` and explicitly serializing with `write({rows: trucks, columns: columns}, "application/json")`, so the variable holds an actual String as the design always specified.

#### Assessment Question Response (AQR) mapping
Like Jewelry, each Account gets a BLA, an Assessment, and a set of AQRs (`transform-assessment-question-response.dwl` pattern). **Difference from Jewelry**: Petroleum's AQRs get real values fed in, where Jewelry currently sends `null` for every response field regardless of question (see `transform-assessment-question-response.dwl` — all of `CurrencyValue`/`DateValue`/`IntegerResponseValue`/`ChoiceValue`/`ResponseText` are hardcoded `null`).

Petroleum's question list (order given, replaces Jewelry's 7-question fixed list — implemented in `transform-assessment-question-response-petroleum.dwl`):
| # | Question | Value |
|---|---|---|
| 1 | PET Name on Vehicle Different | hardcoded `false` (like Jewelry's nulls) — **Correction**: `ChoiceValue` on `AssessmentQuestionResponse` expects a String, not a raw Boolean; sending `false` as a DataWeave Boolean threw a Java `ArrayStoreException` (`arraycopy: element type mismatch ... to the type ... java.lang.String`) from the Salesforce connector's batch-create marshaling. Jewelry never hit this because it always sends `ChoiceValue: null`. Fixed in `transform-assessment-question-response-petroleum.dwl`: `ChoiceValue: if (q.choiceValue != null) q.choiceValue as String else null` |
| 2 | PET Name on Vehicle | `null` for all (like Jewelry) |
| 3 | PET Insurance Company | `MercStd.insurance_company` |
| 4 | PET Policy Expiration | `MercStd.ins_expire_date` |
| 5 | PET Date App Received | `MercStd.date_issued` |
| 6 | PET_Delivery_Vehicles | JSON string built by `transform-vehicles-petroleum.dwl` (see below) |

### Petroleum-specific transforms (new files, Jewelry's originals untouched)
Everything not listed here (`transform-address.dwl`, `transform-location-results.dwl`, `transform-invoice.dwl`, `transform-payment.dwl`, etc.) is unchanged from Jewelry and reused as-is.

- **`transform-account-petroleum.dwl`** — replaces `transform2-account.dwl`; only `RecordTypeId`, `Name` (← `compname`), `DBA_Name__c` (← `respparty`), and the `Billing*` fields are populated — see Account/Contact mismatch note above.
- **`transform-contact-petroleum.dwl`** — replaces `transform-contact.dwl`; single structured contact (`contact_fname`/`contact_mi`/`contact_lname`/`contact_area_code`+`contact_telephone`/`email_addr`), hardcoded `Title: "Petroleum"`, only created when `contact_fname` or `contact_lname` is non-blank — see mismatch note above.
- **`transform-account-status-petroleum.dwl`** — replaces `transform-account-status.dwl`; same oldest-`deposit_date` logic, matched by `licenseno` instead of `jobno`.
- **`transform-location-petroleum.dwl`** — same as `transform-location.dwl`, `Description` literal changed from `"Jewelry "` to `"Petroleum "`, and reads `"...Address for License No " ++ licenseno` instead of `"...Job No " ++ jobno` (MercStd has no jobno — see the no-jobno note above).
- **`transform-partyaddress-petroleum.dwl`** — replaces `transform-partyaddress.dwl`; `Effective_From__c` reads `date_issued` instead of `issue_date` (MercStd has no `issue_date` — see issue-date note above).
- **`transform-bla-petroleum.dwl`** — differs from `transform-bla.dwl` in several fields:
  - `Trade__c` — hardcoded to `"Petroleum"` (confirmed 2026-08-11, resolves dev question #9 — supersedes the earlier `"TBD"` placeholder).
  - `ApplicationType` — **no longer hardcoded** (2026-07-17, revises the 2026-07-15 fix). No jobno to derive New/Renewal from, unlike Jewelry (dev question #11), so instead: `"Renewal"` if `matchingArRows` (the same licenseno-filtered `MercAR` rows `AmountPaid`/`Status` already use) has **1 or more** records, else `"New"`. Value confirmed as `"Renewal"`, matching Jewelry's `transform-bla.dwl` picklist value (`"Renewal"`, not `"Renew"`) — checked against that file per this fix's requirement to stay consistent with Jewelry's existing picklist values.
  - `Description` reads `"Legacy License Number: " ++ licenseno` instead of `"Legacy Job Number: " ++ jobno`.
  - `AmountPaid` — the `tot_pymt_amt` from the `MercAR` (AR) record with the **max** `deposit_date`, matched by `licenseno`. Implemented by filtering `vars.mercArRows` (Petroleum's pre-parsed AR rows, same "parse once upfront" pattern as Jewelry's `vars.laborArRows` — see section 2's Flow Structure and section 5, but deliberately named `mercArRows` to keep it distinct) to `licenseno` matches, then taking the row with the latest `deposit_date` — mirror image of `transform-account-status.dwl`'s oldest-date logic (section 5), just `[-1]` (last, since `orderBy` is ascending) instead of `[0]`. Gated on `Status` (computed just above it, so `AmountPaid`'s `var` was moved after `status`'s) — `0` if `Status == "Draft"`, else the `tot_pymt_amt` rule above unchanged. **Update (2026-08-04)**: `transform-bla.dwl` now uses this identical rule (`jobno`/`vars.laborArRows` instead of `licenseno`/`vars.mercArRows`) — no longer Petroleum-only, superseding the earlier hardcoded-`0` version.
  - `Status` — same shape as Jewelry's `transform-bla.dwl` equivalent as of 2026-08-04 (see section 2's `Status` note, updated same day) — was more involved than Jewelry's until that update. Business rule (2026-07-15): if `vars.row.SourceFileType == "Current"`, then `"Approved"` if any of that `licenseno`'s `MercAR` rows (`matchingArRows`, the same filtered set `AmountPaid` uses) has a `deposit_date` whose year is **2026** (hardcoded literal, not derived from `now()` — this is a one-time cutover load), else `"Draft"`; if `SourceFileType == "Historical"`, always `"Approved"`. This is `Business_License_Application__c.Status`, distinct from `transform-business-license-petroleum.dwl`'s `RegulatoryAuthorization.Status` — see that file's own bullet below for its (now-revised) rule.
  - `Policy_Expiration_Date__c` (new field, 2026-07-15) = `ins_expire_date`, parsed `M/d/yyyy`. **Moved here from `transform-business-license-petroleum.dwl`'s `Insurance_Policy_Expiration_Date__c`** — that field turned out to be a formula field on `BusinessLicense`/RegulatoryAuthorization, not settable via the connector, so the same rule was re-applied to `Business_License_Application__c.Policy_Expiration_Date__c` instead. `ins_expire_date` is the field already confirmed to hit the Access `0:00:00` export issue (see the date-columns note above) — should already be clean if `MercStd.ins_expire_date` was retyped to Short Text as documented there. **Two corrections en route**: (1) unlike this project's other Petroleum date fields (`Issue_Date__c`, `Expiration_Date__c`, `PeriodStart`/`PeriodEnd`), which are all `DateTime` and get the `as DateTime {format: "yyyy-MM-dd'T'HH:mm:ssX"}` treatment, `Policy_Expiration_Date__c` is a plain **`Date`** field — sending a `DateTime`-shaped value threw `value not of required type`. (2) even after switching to a bare `Date {format: "M/d/yyyy"}` parse, the non-padded original format (e.g. `9/7/2025`) carried through and was still rejected — the `Date` coercion retains the parse format's metadata unless explicitly re-formatted. Fixed the same way the `DateTime` fields already do it: reformat through an intermediate zero-padded `String {format: "yyyy-MM-dd"}`, then re-coerce that string back `as Date {format: "yyyy-MM-dd"}` — `(insExpireDate as Date {format: "M/d/yyyy"} as String {format: "yyyy-MM-dd"}) as Date {format: "yyyy-MM-dd"}`.
  - **Correction (2026-07-16)**: `Insurance_Policy_Issue_Date__c` and a BLA-specific `Issue_Date__c` were briefly added here, then moved to `transform-business-license-petroleum.dwl` (BL) — both actually belong on `BusinessLicense`, not `Business_License_Application__c`. See that file's notes below for the final version.
  - `PrimaryOwnerId` (new field, 2026-07-16) = `vars.contactId` — the Id of the Contact created for this Account in `AddContactsPetroleum` (see that sub-flow's Flow Structure above for the new `Set Variable: contactId` step this required — Petroleum Contact creation didn't capture an Id at all before this, unlike other Creates in this project).
  - `SiteAddress` (new field, 2026-07-17, compound **Address**-type field) = the Mailing address. Reuses `transform-address.dwl`'s PO-Box-detection logic (`hasPOBox1`/`hasPOBox2`/`bothPopulated` on `add1`/`add2`) to resolve the street value, always taking the `isMailing == true` branch since there's no per-location `addressType` variable here (this transform runs once per row, not once per Location item).
  - **Correction (2026-07-17)**: first tried a nested object (`SiteAddress: { street, city, state, postalCode, country }`) — threw `SALESFORCE:INVALID_INPUT`. Root cause: a custom **Address**-type field's compound name (`SiteAddress__c`) is **read-only** — Salesforce auto-composes it from separate flat shadow fields suffixed `__s`, not `__c`, which is what actually has to be populated on Create.
  - **Correction #2 — the `__s` suffix assumption was wrong.** Confirmed via Workbench (Info → Standard & Custom Objects → `Business_License_Application__c` → Fields → `SiteStreet` → **Name** column, not **Label**; Object Manager's field detail page didn't show the breakdown at all) that the real API names have **no suffix whatsoever** — `SiteStreet`, `SiteCity`, `SiteState`, `SiteStateCode`, `SitePostalCode`, `SiteCountry`, `SiteCountryCode`. This actually mirrors how Salesforce's own **standard** compound Address fields work (e.g. `MailingStreet`/`MailingCity`/`MailingStateCode` on Contact/Lead — prefix + component name, no suffix at all), not the custom-field `__ComponentName__s` shadow-field pattern assumed in Correction #1 above — that assumption turned out not to apply to this field, and was corrected once the real Workbench describe data was checked.
  - Both the plain-text (`SiteState`/`SiteCountry`) **and** picklist-code (`SiteStateCode`/`SiteCountryCode`) variants exist side by side — confirming State and Country Picklists are enabled org-wide. When both exist, the **Code** fields are the ones to populate (picklist-validated, authoritative); the plain-text fields are derived/read-only from them. Final implementation: `SiteStreet`, `SiteCity`, `SiteStateCode` (`vars.row.state`, already a 2-letter code), `SitePostalCode`, `SiteCountryCode: "US"` (2-letter ISO, not `"United States"` — the free-text form only applies to the non-Code variant).
- **`transform-business-license-petroleum.dwl`** — replaces `transform-business-license.dwl`; `date_issued` instead of `issue_date`, `licenseno` instead of `jobno` throughout (`Name: "PET-" ++ licenseno` — confirmed prefix is `"PET-"`, not Jewelry's `"CS-"`, `Legacy_License_Number__c: licenseno`).
  - **`Status` rule change (2026-07-17), supersedes the original `SourceFileType`-only Active/Inactive rule**: `SourceFileType == "Historical"` → always `"Expired"` (was `"Inactive"`). `SourceFileType == "Current"` → `"Active"` if a `2026` `deposit_date` exists in `MercAR` for this `licenseno` (reuses the same `hasCurrentYearDeposit` var `Expiration_Date__c`/`PeriodEnd` already compute), else `"Expired"` (was always `"Active"` regardless of AR).
  - **`Expiration_Date__c`/`PeriodEnd` rule change (2026-07-15)**: no longer derived from `date_issued` (was: last day of the month before issue-month, +1 year — Jewelry's rule, originally copied over for Petroleum too). Was: 7/31 of the year after `license_issued`, e.g. `license_issued` `2026` → expiration `7/31/2027`.
  - **`Expiration_Date__c`/`PeriodEnd` rule change #2 (2026-07-17), supersedes the above**: now branches on `SourceFileType`, and **no longer depends on `license_issued` at all for Current records**. If `SourceFileType == "Current"`: `7/31/2027` if a `2026` `deposit_date` exists in `MercAR` for this `licenseno` (same `matchingArRows`/2026-year-check pattern already used in `transform-bla-petroleum.dwl`'s Status/ApplicationType logic — duplicated here since each transform file is standalone, no shared variables across files), else `7/31/2026`. If `SourceFileType == "Historical"`: unchanged from rule #1 — `7/31` of `license_issued` + 1 year.
  - **`PeriodStart` rule change (2026-07-15)**: no longer the same value as `Issue_Date__c` (was `date_issued`-derived, matching Jewelry). Now **8/01 of `license_issued`'s own year** (not +1 — confirmed: same year as `license_issued` itself, e.g. `license_issued` `2026` → `PeriodStart` `8/1/2026`), paired with `PeriodEnd`/`Expiration_Date__c` (see that field's own rule above for the current Current/Historical-branched logic), giving a normal Aug-to-Jul one-year license period. **Reconfirmed (2026-07-17)**, no change — still "same value as `Issue_Date__c`" (the two fields mirror each other, `Date` vs `DateTime`).
  - **`PeriodStart`/`Issue_Date__c` year rule change (2026-07-28), supersedes the above for Current-sourced rows**: `Current` no longer derives the year from `license_issued` at all — now **`2026`** if `hasCurrentYearDeposit` (a `2026` `deposit_date` exists in `MercAR` for this `licenseno`, same check `Expiration_Date__c` already uses), else **`2025`**. Mirrors `Expiration_Date__c`'s Current-branch pattern exactly one year earlier each time, so the Aug-to-Jul one-year window still lines up: `hasCurrentYearDeposit` → PeriodStart `8/1/2026`/PeriodEnd `7/31/2027`; no current-year deposit → PeriodStart `8/1/2025`/PeriodEnd `7/31/2026`. **`Historical`-sourced rows are unchanged** — still `license_issued`'s own year. New `periodStartYear` var holds the resolved year (either the hardcoded `2026`/`2025` for Current, or `licenseIssuedYear` for Historical); `periodStartDateTime`/`periodStartDate` now build off it instead of `licenseIssuedYear` directly.
  - **`Issue_Date__c` rule change (2026-07-16, corrected)**: no longer `date_issued`-derived `DateTime` (that was the original Jewelry-copied rule, unchanged until now). Confirmed: `Issue_Date__c` is actually a plain **`Date`** field (not `DateTime`), and its value should equal **`PeriodStart`'s date** — same 8/01-of-`license_issued`'s-own-year rule, just `Date`-typed instead of `DateTime`-typed. Recomputed as its own `periodStartDate` var (built directly with `format: "yyyy-MM-dd"`, no separate zero-pad-reformat round trip needed since the format is controlled at construction time) rather than reusing `periodStartDateTime`, since `PeriodStart` itself must stay `DateTime`. `date_issued` is no longer used for this field at all — see `Insurance_Policy_Issue_Date__c` below for where `date_issued` moved to instead. **Reconfirmed (2026-07-17)**, no change — still "same value as `PeriodStart`".
  - **New fields (2026-07-15/16)**: `Insurance_Company__c` = `insurance_company` (plain passthrough, no parsing). `Insurance_Policy_Issue_Date__c` (2026-07-16) = `date_issued`, parsed as a plain `Date` (same zero-pad-reformat pattern as `Policy_Expiration_Date__c`/`Insurance_Policy_Issue_Date__c` fields elsewhere) — this field, along with the `Issue_Date__c` rule change above, was briefly built on `transform-bla-petroleum.dwl` (BLA) first before being corrected to belong here on BL instead. A matching `Insurance_Policy_Expiration_Date__c` was also attempted here but turned out to be a **formula field** on `BusinessLicense`/RegulatoryAuthorization, not settable via the connector — moved to `transform-bla-petroleum.dwl`'s `Policy_Expiration_Date__c` instead, see that bullet above.
  - **`Insurance_Policy_Issue_Date__c` source changed (2026-07-28), supersedes the above**: no longer `date_issued`-derived. `date_issued` is a full `M/d/yyyy` date, but the correct source is actually `license_issued` — the same year-only column already anchoring `Expiration_Date__c`/`Issue_Date__c`/`PeriodStart`/`PeriodEnd`. Since all four (now five) of these fields share one source column, `Insurance_Policy_Issue_Date__c` just reuses the already-computed `periodStartDate` var (the same August-1-of-`license_issued`'s-year value as `Issue_Date__c`) instead of parsing `date_issued` separately — the `issueDate`/`issueDateParsed` vars were removed as dead code.
  - **`Name` number part is zero-padded to 7 digits** (2026-07-15): `licenseno` `123` → `Name: "PET-0000123"`, not `"PET-123"`. Implemented manually (`"0000000" ++ licenseno` then slice the last 7 chars via `sizeOf`-computed indices) rather than a stdlib pad function like `leftPad`. At the time this was written, the `some` call in `transform-bla-petroleum.dwl`'s Status logic had just failed with an unqualified call and no `import` — later diagnosed (see the ContentNote Base64 note in section 6) as needing an explicit `import * from dw::core::Arrays`/`dw::core::Strings`, not that these modules are unusable. **Revise if touching this again**: `licenseno as String` padded via `import leftPad from dw::core::Strings` would likely work fine now — this manual version isn't required, just untouched since it already works.
- **`transform-assessment-petroleum.dwl`** — replaces `transform-assessment.dwl`; `date_issued` instead of `issue_date`, and `Name: "Universal License Assessment"` instead of Jewelry's `"Business License Assessment"`.
- **`transform-vehicles-combine.dwl`** — joins the `01`/`02` truck file pairs on `licenseno` into one row per license; reused once for the Current pair and once for the Historical pair (see Vehicles Flow Structure above).
- **`transform-contentnote-petroleum.dwl`** (new file, 2026-07-15) — builds `ContentNote` (standard object, no `__c`): `Title: "Petroleum Conversion"`, `Content` = raw HTML string built from `vars.row` (`certificate`, `certif_dmv`, `certif_gu`, `comments`), 4 `<p>` tags — `"Certificate: " ++ certificate`, `"Certificate (DMV): " ++ certif_dmv`, `"Certificate GU: " ++ certif_gu`, `"Comments: " ++ comments`.
  - **No Base64 encoding needed** (confirmed 2026-07-15) — `ContentNote.Content` is a rich-text field; the Salesforce connector encodes it automatically. Manually Base64-encoding the HTML (three attempts: `String`↔`Binary` coercion with `{encoding: "base64"}`, `write(html, "application/base64")`, and finally `dw::core::Binaries::toBase64`) actually produced **double**-encoded Base64 text visibly showing up *inside* the note in Salesforce; sending plain HTML directly rendered correctly. Lesson: don't assume a Content/rich-text field needs manual encoding just because the field name or API docs suggest it — test with the raw value first.
- **`transform-contentdocumentlink-petroleum.dwl`** (new file, 2026-07-15) — builds `ContentDocumentLink`: `ContentDocumentId: vars.contentNoteId` (Id from the just-created ContentNote), `LinkedEntityId: vars.blaId`, `ShareType: "V"`, `Visibility: "InternalUsers"`. Gated on `vars.contentNoteId != null` (Choice, same failed-parent-skip pattern as Business License/Assessment being gated on `blaId`), nested inside `AddBusinessLicenseAppPetroleum` after the AQR step — see Flow Structure above.
- **`transform-vehicles-petroleum.dwl`** — builds the `PET_Delivery_Vehicles` JSON string (see shape above) from `vars.truckRows` filtered to the current `vars.row.licenseno`. Output of a dedicated Transform Message step, stored as `vars.deliveryVehiclesJson`, ahead of the AQR transform — same "compute once, stash in a var" shape as `vars.aqvMap`/`vars.mercArRows`.
- **`transform-assessment-question-response-petroleum.dwl`** — Petroleum's version of `transform-assessment-question-response.dwl`, 6-question list instead of Jewelry's 7, with real values instead of all-null (see AQR mapping above). Date fields assume `M/d/yyyy` format, same unconfirmed assumption as `transform-bla-petroleum.dwl`'s `deposit_date`.
- **`transform-ar-lookup-petroleum.dwl`**, **`transform-invoiceline-petroleum.dwl`**, **`transform-payment-petroleum.dwl`** — `AddInvoicesPetroleum`'s licenseno-keyed equivalents of `transform-ar-lookup.dwl`/`transform-invoiceline.dwl`/`transform-payment.dwl` (see AddInvoicesPetroleum sub-flow above); `transform-invoice.dwl` itself is reused unchanged.

### Open items
- `registrationExpiry` real source/value for `PET_Delivery_Vehicles` — logged as dev question #10.
- `ApplicationType` (New/Renewal) — no jobno to derive it from, logged as dev question #11.
- Whether `MercStd`/`MercAR`'s date columns (`deposit_date`, `ins_expire_date`, `date_issued`) match Jewelry's `LaborAR.csv` format (`M/d/yyyy`, non-padded — see section 3's Date Format note) needs confirming once real data is available; `transform-bla-petroleum.dwl` and `transform-assessment-question-response-petroleum.dwl` currently assume they do. **Update**: `MercAR.deposit_date`, `MercStd.date_issued`, and `MercStd.ins_expire_date` confirmed to hit the same `0:00:00` Access export issue as Jewelry (see date columns note above) — all three fixed by retyping the Access column to Short Text; `MercAR`'s `check_date`/`mo_ord_date`/`cash_pymt_date` still need individual confirmation.
- **Needs verification in Studio**: confirm the CSV reader picks up headers correctly for all 4 truck files (`header: true`) and that `licenseno` comes through as the same type/format across `TrucksReg01`/`02`/`TrucksHis01`/`02` and `MercStd`/`MercAR` for the join/filter to match reliably.
- ~~No jobno anywhere in Petroleum means Jewelry's `AddInvoices`/`blaJobnoLog` join needs a licenseno-keyed equivalent~~ — done. Built and confirmed working in Studio as `AddInvoicesPetroleum` (see sub-flow above, `blaLicenseLog`-keyed).
- Contact `Phone` format (`area_code-telephone`) is an unconfirmed assumption — no existing convention elsewhere in the codebase to match (Jewelry's Contact never sets Phone).
- `vars.licenseTypeId` — dev question #1 still open; a stopgap Query + Set Variable was added in Studio before the BLA transform (both Jewelry and Petroleum) to unblock testing in the meantime.
- **TODO**: merge Historical into Current for `MercStd`/`MercAR` (i.e. `MercStdHis` → `MercStd`, `MercARHis` → `MercAR`), with `SourceFileType` set appropriately per row — the Access-side step that produces the final `SourceFileType`-tagged `MercStd.csv`/`MercAR.csv` Mule actually reads (see SourceFileType note above) hasn't been done yet.

---

## 7. Next Work Unit: BiWeeklyPayroll (Planned)

**Correction**: this section previously assumed BiWeekly would load Invoice__c/InvoiceLine__c/Payment__c like Jewelry/Petroleum, with a single-file simplification to the join logic. **Confirmed otherwise**: BiWeeklyPayroll does **not** load Invoice__c, InvoiceLine__c, or Payment__c at all — those three objects are simply out of scope for this work unit, not simplified. Everything below in this section needs to be redone with that in mind; the "single file, one row per job" simplification reasoning may still be relevant for whatever objects *are* in scope, but the Invoice/Payment-specific parts of the old write-up no longer apply.

Target objects (most of the same set as Jewelry/Petroleum, minus Invoice__c/InvoiceLine__c/Payment__c): Account, Location/Address__c/PartyAddress__c, Contact, Business License Application, Business License, Assessment/Assessment Question Response, Account_Status__c. Source data is **a single input file**.

### Source file — `BiWeeklyPayroll.csv` (confirmed 2026-07-10)
Single file, one row per license application, keyed by `RID` (int) — confirms the one-row-per-job grain, so `Account_Status__c`/BLA dates can read straight off the row with no `laborArRows`-style join.

**Import procedure (confirmed 2026-08-06)** — unlike Jewelry/Petroleum, the source file arrives as a **secured Excel file** that Access can't import directly (the file's protection blocks a direct Excel import). Workaround: open it, **Save As `.csv`**, then in Access use **External Data → Text File** (not the Excel import path) to bring it in. During that import, set **`DateRecd`** to **Short Text**, not the default DateTime type Access would otherwise assign — same reasoning as the already-confirmed `0:00:00` Access export artifact fix (see the "hit the same Access `0:00:00` export artifact" note for `DateRecd`/`DateApproved`/etc. further down this section) — doing it at import time avoids having to retype the column after the fact.

Full column list:
`RID, CompanyName, CompanyAddr, CompanyCity, CompanyState, CompanyZip, CompanyTel, Email, CompanyContact, CompanyContactTitle, CorpOfficeAddr, CorpOfficeCity, CorpOfficeState, CorpOfficeZip, CorpOfficeTel, CompanyNameSecState, RIagentName, RIagentAddr, RIagentCity, RIagentState, RIagentZip, RIagentTel, CompanyFEIN, MethodPaid, PayDay, ClassificationInvolved, SalaryRangeInvolved, WageHrViol, TypAppl, DateRecd, DateApproved, DateDenied, DateExpired, DateRevoked, ReviewedBy, Proof200Missing, ProofHighestBiWeeklyMissing, ConsentColBargMissing, MethodPaidMissing, PayDayMissing, ClassificationMissing, SalaryRangeMissing, CertNoWageHrViolMissing, OtherMissing, OrigSigChk, SuretyBondChk, PayrollRecChk, ConsentColBargChk, PayrollRec200Chk, MethodPaidChk, PayDayChk, ClassificationChk, SalaryRangeChk, CertNoWageHrViolChk, DateRenewed, DateRecd_validation, DateApproved_validation, DateDenied_validation, DateExpired_validation, DateRevoked_validation, DateRenewed_validation, CompanyZip_validation, CorpOfficeZip_validation, RIagentZip_validation, Email_validation, missing_percentages_%`

**Working hypothesis on the checklist columns** (unconfirmed — needs user sign-off before transforms are written): the `*Missing`/`*Chk` columns appear to pair up into a review checklist, one pair per required-document/data item:
- `MethodPaid`/`MethodPaidMissing`/`MethodPaidChk`, `PayDay`/`PayDayMissing`/`PayDayChk`, `ClassificationInvolved`/`ClassificationMissing`/`ClassificationChk`, `SalaryRangeInvolved`/`SalaryRangeMissing`/`SalaryRangeChk` — a raw value plus "is it missing" plus "was it checked by reviewer" for each.
- `WageHrViol`/`CertNoWageHrViolMissing`/`CertNoWageHrViolChk` — same pattern, but the value field's name doesn't match the Missing/Chk suffix (`WageHrViol` vs `CertNoWageHrViol...`), so this pairing is a guess, not confirmed.
- `Proof200Missing`/`PayrollRec200Chk`, `ProofHighestBiWeeklyMissing`/`PayrollRecChk` — possible pairings, also unconfirmed (names don't match as cleanly).
- `ConsentColBargMissing`/`ConsentColBargChk`, `OrigSigChk`, `SuretyBondChk`, `OtherMissing` — checklist-only items with no separate value field.
- If confirmed, this checklist likely maps to Assessment Question Response the same way Petroleum's 6-question list did — but the exact question wording/count is not yet known.

**Other new columns**: `DateRenewed` — a sixth status-shaped date, needs to be added to the Account_Status__c precedence question. **Confirmed (2026-07-12): `*_validation` columns (`DateRecd_validation` … `Email_validation`) and `missing_percentages_%` are QA-only** — Access-side data-quality metadata, not read by any transform, not loaded to Salesforce.

Notable shape differences from Jewelry/Petroleum, not yet mapped to Salesforce objects/fields — **do not guess**, confirm with the user before writing transforms:
- Two addresses per row (`Company*` and `CorpOffice*`) plus a third contact-like block (`RIagentName/Addr/City/State/Zip/Tel` — registered agent) — unclear how many PartyAddress__c/Contact records this produces, unlike Jewelry's up-to-4 respparty pattern or Petroleum's single structured contact.
- `CompanyNameSecState` — likely a Secretary-of-State-registered name distinct from `CompanyName`, meaning unclear.
- `TypAppl` — unlike Petroleum (which had no application-type field at all, hardcoded "TBD"), BiWeeklyPayroll appears to have a real application-type field. Actual values not yet known.
- Five status-shaped dates (`DateRecd, DateApproved, DateDenied, DateExpired, DateRevoked`) plus `ReviewedBy` — this is a materially different BLA/Account_Status__c status model than Jewelry/Petroleum (which only had an issue date), likely driving Approved/Denied/Revoked/Expired states. Precedence/logic between these fields not yet known.
- `MethodPaid, PayDay, ClassificationInvolved, SalaryRangeInvolved, WageHrViol` — unclear whether these are Assessment Question Response answers (like Petroleum's 6-question AQR list) or unused/reference-only fields.
- `Proof200Missing, ProofHighestBiWeeklyMissing` — look like boolean AQR-style questions, but the actual AQR question names/wording they map to aren't known yet.
- `CompanyFEIN` maps cleanly to Account FEIN (Jewelry/Petroleum precedent).

### Account creation rules (confirmed 2026-07-12)
- One Account per source row (`RID`), same as Jewelry/Petroleum's one-per-grain-key pattern.
- **Hardcoded skip**: `RID` 550 and 551 are excluded if present — no Account (or anything else) created for those rows.
- **`DateRecd` null/empty → skip the whole record**, not just Account — log a note but do not import. (Unlike Jewelry/Petroleum, where every row got created regardless of date fields.) **Only the Account-creation skip gets logged** — downstream objects (Contacts, Addresses, BLA, etc.) aren't separately logged as skipped, they just never get created since there's no Account to attach to (same cascade-by-omission pattern as any other row that fails earlier in the `For Each`).
- **`CompanyFEIN` null/empty → still import**, but log a note. FEIN is not a gate, unlike `DateRecd`.
- No other conditional logic on Account creation beyond these three rules.

**Correction (2026-07-12)**: the "invalid `Email` → empty string" rule given alongside the above actually belongs to **Contact**, not Account — Account has no Email field in this mapping. Applies once Contact's field mapping is designed.

**Skip/note logging (confirmed 2026-07-12)**: `DateRecd`-null skips and `CompanyFEIN`-null notes don't fit the existing Result & Log Pattern (section 2), which only fires after a Salesforce Create — instead they're appended to the same `vars.logEntries` array at the filter step, before the `For Each` even starts, so everything still lands in one `import_log.csv`:
- Skip: `{RID: row.RID, object: "Account", status: "Skipped", salesforce_id: null, error_code: null, error_message: "DateRecd missing - record not imported"}`
- Note: `{RID: row.RID, object: "Account", status: "Note", salesforce_id: null, error_code: null, error_message: "CompanyFEIN missing"}` — appended in addition to (not instead of) the normal Success/Failed entry `AddAccount` logs after the real Create call.

Built `transform-filter-and-name-biweeklypayroll.dwl` (new file) implementing the `RID` 550/551 hard skip, the `DateRecd`-null skip+log, and the `CompanyFEIN`-null note — same shape as Petroleum's `transform-filter-and-name-petroleum.dwl` but returns `{rows: [...], logEntries: [...]}` instead of a bare row array, since this is the first work unit that needs to produce log entries before the main `For Each` starts. `RID` is normalized the same way `jobno`/`licenseno` were (strip a trailing `.0` Access-export artifact via `splitBy "."`) before comparing against `"550"`/`"551"` or using it as the row's key.

### Account field mapping (confirmed 2026-07-12)
RecordType: Business Account, populated via a query-based `InitAccountRecordTypeBiWeeklyPayroll` sub-flow (same approach as Petroleum, **not** Jewelry's hardcoded `RecordTypeId`):
```
Salesforce Query: SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND DeveloperName = 'Business_Account'
Set Variable: accountRecordTypeId = #[payload[0].Id]
```
Run once at flow start, same as Petroleum's `InitAccountRecordTypePetroleum` (section 6).

| Salesforce field | Source | Notes |
|---|---|---|
| `RecordTypeId` | `vars.accountRecordTypeId` | From `InitAccountRecordTypeBiWeeklyPayroll`, see above |
| `Name` | `CompanyName` | |
| `Federal_Tax_ID__c` | `CompanyFEIN` | Reuses Jewelry's `fixFein` cleanup (strips dashes, reformats 9-digit to `XX-XXXXXXX`) |
| `DBA_Name__c` | — | Hardcoded `""` (literal empty string) — unlike Jewelry (`company`) and Petroleum (`respparty`), BiWeeklyPayroll has no separate DBA-like field |
| `Business_Entity_Type__c` | — | Hardcoded `"Customer"` — not a lookup like Jewelry's `businessEntityTypes` map (`bustype` → Sole Proprietorship/Corporation/etc.); BiWeeklyPayroll has no equivalent source field |
| `BillingStreet` | `CompanyAddr` | Single field, no add1/add2 concat needed (no separate address-line-2 column in this file) |
| `BillingCity` | `CompanyCity` | |
| `BillingStateCode` | `CompanyState` | `upper(vars.row.CompanyState default "")` (revised 2026-08-12, was `BillingState` via the same `stateNames` 2-letter→full-name lookup table Jewelry/Petroleum originally used, fallback to raw value if not found). All three work units made this same change the same day — `stateNames` no longer exists in any Account transform on this project. |
| `BillingPostalCode` | `CompanyZip` | |
| `Preferred_Method_of_Comm__c` | — | Hardcoded `"Mail"` (2026-07-15) — same for all three units (Jewelry `transform2-account.dwl`, Petroleum `transform-account-petroleum.dwl`, BiWeeklyPayroll `transform-account-biweeklypayroll.dwl`); no source field, new Account field added across all three at once |
| `Conversion_Identifier__c` | — | Hardcoded `"R1-Conversion"` (2026-07-28) — same for all three units, same "no source field, added across all three at once" pattern as `Preferred_Method_of_Comm__c` above |

Built `transform-account-biweeklypayroll.dwl` (new file) implementing this — `fixFein` duplicated in-file, same pattern as Jewelry's/Petroleum's own copies (`transform2-account.dwl`/`transform-account-petroleum.dwl`). `stateNames` was originally duplicated here too, but all three work units dropped it 2026-08-12 in favor of `BillingStateCode: upper(state)` (see above).

Not yet covered here: `RIagent*` block (still open — likely a Contact, not confirmed).

### Location / Address__c field mapping (confirmed 2026-07-12/13; Corporate made optional 2026-08-01; Physical Location added 2026-08-04)
Unlike Jewelry/Petroleum's Mailing/Physical PO-Box-driven split — BiWeeklyPayroll's `CompanyAddr`/`CorpOfficeAddr` are each a single field, no `add1`/`add2` pair to compare, so there's no PO Box to detect — BiWeeklyPayroll creates **up to three** Location/Address__c records per row: "Company" and "Physical Location" (both always created, both sourced from `Company*`, address-identical to each other since there's no second line to split a distinct street from), and "Corporate" (from `CorpOffice*`, skipped entirely if blank, unrelated to the Company/Physical Location pair).

**Location 1 — "Company"** (from `Company*`):
| Field | Value |
|---|---|
| `LocationType` | `"Business Site"` |
| `Name` | `"Company"` |
| `Description` | `"Bi-Weekly address for RID " ++ RID` |

**Address 1** (`ParentId` = Location 1's Id):
| Field | Value |
|---|---|
| `LocationType` | `"Business Site"` |
| `ParentId` | `locationId` |
| `Street` | `CompanyAddr` |
| `City` | `CompanyCity` |
| `StateCode` | `CompanyState` |
| `PostalCode` | `CompanyZip` |
| `Country` | `"United States"` (matches Jewelry/Petroleum's `Country`/`"United States"` pattern — **not** a `CountryCode`/`"US"` field, corrected 2026-07-13) |

**Location 1b — "Physical Location"** (added 2026-08-04, from `Company*`, always created alongside "Company"): same `LocationType`, `Description: "Bi-Weekly address for RID " ++ RID` (identical to Company's — no separate wording distinguishing them, unlike Jewelry/Petroleum's `"Mailing"`/`"Physical Location"` Description text).

**Address 1b** (`ParentId` = Location 1b's Id) — same source columns as Address 1 (`Company*`), since there's no second address line to pull a distinct street from: `Street`←`CompanyAddr`, `City`←`CompanyCity`, `StateCode`←`CompanyState`, `PostalCode`←`CompanyZip`, `Country: "United States"`. Company and Physical Location end up address-identical every time — this mirrors Jewelry/Petroleum's own "no PO Box" case, where Mailing and Physical also end up with the same Street since there's nothing to split.

**Location 2 — "Corporate"** (from `CorpOffice*`, corrected 2026-07-13 — user's first pass said `Name = "Company"` for this one too, confirmed should be `"Corporate"`; **skipped if blank, added 2026-08-01** — `CorpOfficeAddr` is the driving field, same "skip if blank" pattern as BiWeeklyPayroll's Contact section below (`CompanyContact`/`RIagentName`); when blank, neither Location 2 nor its Address/PartyAddress__c rows are created at all — Company is unaffected and always created):
| Field | Value |
|---|---|
| `LocationType` | `"Business Site"` |
| `Name` | `"Corporate"` |
| `Description` | `"Bi-Weekly corporate address for RID " ++ RID` |

**Address 2** (`ParentId` = Location 2's Id):
| Field | Value |
|---|---|
| `LocationType` | `"Business Site"` |
| `ParentId` | `locationId` |
| `Street` | `CorpOfficeAddr` |
| `City` | `CorpOfficeCity` |
| `StateCode` | `CorpOfficeState` |
| `PostalCode` | `CorpOfficeZip` |
| `Country` | `"United States"` |

**`AddressType`/`Address_Type__c` (confirmed 2026-07-13, revised 2026-08-04)**: originally all Locations got the placeholder `"Physical"` ("that may change later," per the user) since `AddressType` wasn't yet distinguishing anything — `Location.Name`/`vars.locationName` alone drove which source columns fed the Address. **Now that a real "Physical Location" exists, `AddressType` is a genuine three-way value**: `"Mailing"` for Company, `"Physical"` for Physical Location, `"Corporate"` for Corporate — **`"Corporate"` is a valid picklist value on this org** (correction — an earlier note in this doc, based on Jewelry/Petroleum's Mailing/Physical-only usage, wrongly assumed it wasn't). Computed **inside each transform** from `vars.locationName` (`transform-address-biweeklypayroll.dwl` and `transform-partyaddress-biweeklypayroll.dwl` each have their own identical local `addressType` var), not read from an externally-set `vars.addressType` — the Studio-side `Set Variable: addressType` step is no longer needed at all, see Flow Structure below.

Built four transforms for this (three original, `transform-address-biweeklypayroll.dwl` revised 2026-08-04):
- `transform-location-biweeklypayroll.dwl` — always returns Company **and** Physical Location (added 2026-08-04); returns Corporate only `if (vars.row.CorpOfficeAddr default "") != ""` (filtered out otherwise, 2026-08-01) — no PO-Box-driven conditional like Jewelry/Petroleum (there's no second address line to detect a PO Box in), `Description` uses `RID` instead of `jobno`/`licenseno`. Downstream (`transform-location-results-biweeklypayroll.dwl`'s `vars.locationList[idx]` indexing, and the per-location `Address__c`/`PartyAddress__c` creates in the Flow Structure below) needed no changes for either addition — both a skipped Corporate Location and a newly-added Physical Location just flow through the existing generic per-item logic.
- `transform-location-results-biweeklypayroll.dwl` — BiWeeklyPayroll equivalent of `transform-location-results.dwl`; returns `locationName` (`Location.Name`, "Company"/"Physical Location"/"Corporate") instead of `addressType`. Unchanged by the 2026-08-04 update — generic per-item mapping, no hardcoded Name list.
- `transform-address-biweeklypayroll.dwl` — **revised 2026-08-04**: branches `Street`/`City`/`StateCode`/`PostalCode` on `vars.locationName == "Corporate"` (→ `CorpOffice*` columns) vs. else (→ `Company*` columns) — inverted from the original `isCompany` check, since two of the three Location names ("Company", "Physical Location") now share the same source columns rather than just one. `AddressType` is a local `addressType` var (`"Mailing"`/`"Corporate"`/else `"Physical"`, computed from `vars.locationName` right in this transform); `Country: "United States"` (confirmed, not `CountryCode`).

**`transform-partyaddress-biweeklypayroll.dwl` confirmed (2026-07-13, `Address_Type__c` revised 2026-08-04) and built**: `Effective_From__c` derives from `DateRecd` (`M/d/yyyy` format, confirmed correct). `Is_Primary__c` is `vars.locationName == "Company"` (Company is primary; Physical Location and Corporate are not — unaffected by the 2026-08-04 Physical Location addition, since the check is exact-match on `"Company"`). `Address_Type__c` uses the same local `addressType` computation as `transform-address-biweeklypayroll.dwl` above, not an externally-set `vars.addressType`. `PartyId`/`AddressId__c` unchanged from the existing pattern.

**Confirmed (2026-07-13): `DateRecd` hit the same Access `0:00:00` export artifact as `MercAR`/`MercStd`'s date columns** (section 6) — fixed the same way, retyping the Access column to Short Text.

**Update (2026-07-14): `DateApproved`, `DateDenied`, `DateExpired`, `DateRevoked`, and `DateRenewed` all retyped to Short Text in Access**, same fix, ahead of testing BLA/BusinessLicense. All six status-shaped date columns (`DateRecd` included) are now confirmed clean of the `0:00:00` export artifact.

### Location/Address/PartyAddress Flow Structure (nested inside `AddLocationsAndAddressesBiWeeklyPayroll`, same shape as Jewelry/Petroleum section 2/6)
```
Flow Reference: AddLocationsAndAddressesBiWeeklyPayroll
  → Transform Message (transform-location-biweeklypayroll.dwl — 2-3 items: "Company" and
      "Physical Location" always, "Corporate" only if CorpOfficeAddr is non-blank)
  → Set Variable: locationList = payload
  → Salesforce Create Location(s): Records = vars.locationList
  → Transform Message (transform-location-results-biweeklypayroll.dwl)
  → Set Variable: locationResults = payload
  → For Each location result: (Collection: #[vars.locationResults])
      → Set Variable: locationId = #[payload.locationId]
      → Set Variable: locationName = #[payload.locationName]
          (no separate addressType Set Variable step, 2026-08-04 — both transforms below compute
          it themselves from vars.locationName, see AddressType note above)
      → Choice
          When #[payload.success]:
              → Transform Message (transform-address-biweeklypayroll.dwl)
              → Salesforce Create Address__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Address__c"]
              → Choice
                  When #[vars.addressId != null]:
                      → Transform Message (transform-partyaddress-biweeklypayroll.dwl)
                      → Salesforce Create PartyAddress__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "PartyAddress__c"]
                  Otherwise: (skip — Address__c failed)
          Otherwise: (skip — Location failed, log already captured by Location's own Result & Log entry)
```

### Contact field mapping (confirmed 2026-07-13/14)
Two independent Contacts per row (not gated on each other), each skipped entirely if its driving field is blank — same "skip if blank" pattern as Petroleum's single optional contact:

**Company contact** (skipped if `CompanyContact` is blank):
| Field | Source | Notes |
|---|---|---|
| `FirstName`/`MiddleName`/`LastName` | `CompanyContact` | Split via `parseName` — reuses Jewelry's `transform-contact.dwl` word-splitting logic (first word → `FirstName`, last word → `LastName`, everything between → `MiddleName`), minus the title-stripping half (Title comes from a real column here, not extracted from the name) |
| `Email` | `Email` | Invalid-format-→-empty-string rule applies here (confirmed 2026-07-13 this belongs to Contact, not Account) — validated against `/^[^\s@]+@[^\s@]+\.[^\s@]+$/`, blanked if it doesn't match |
| `Title` | `CompanyContactTitle` | |
| `AccountId` | `vars.accountId` | |
| `Phone` | `CompanyTel` | Added 2026-07-31, same pattern as the RI contact's `RIagentTel` → `Phone` below — supersedes the earlier 2026-07-13 "Not set" note. No default; blank `CompanyTel` yields empty string |

**RI contact** (skipped if `RIagentName` is blank):
| Field | Source | Notes |
|---|---|---|
| `LastName` | `RIagentName` | **No parsing** — unlike the Company contact, `RIagentName` is often a company name rather than a person's name, so the whole value goes to `LastName` as-is, no `FirstName`/`MiddleName` split |
| `Title` | — | Hardcoded `"RI Agent"` |
| `AccountId` | `vars.accountId` | |
| `Phone` | `RIagentTel` | No default (as of 2026-07-31) — Phone is no longer a required field, so blank `RIagentTel` yields empty string rather than the earlier `"(999) 999-9999"` placeholder |
| `MailingStreet` | `RIagentAddr` | |
| `MailingCity` | `RIagentCity` | |
| `MailingStateCode` | `RIagentState` | |
| `MailingPostalCode` | `RIagentZip` | |
| `MailingCountryCode` | — | Hardcoded `"US"`, same convention as `SiteCountryCode` on BLA |

Built `transform-contact-biweeklypayroll.dwl` implementing both, including the RI agent's mailing address (`RIagentAddr/City/State/Zip` — added 2026-07-23, superseding the earlier "not used" note) via Contact's standard compound Mailing address fields, same `*StateCode`/`*CountryCode` convention as BLA's `Site*` fields.

### Contact Flow Structure (`AddContactsBiWeeklyPayroll`, independent — no downstream gating, same as Jewelry/Petroleum's `AddContacts`)
Rewritten 2026-07-24 — per-candidate lookup-before-create, same restructure as Jewelry/Petroleum
above, matching on Email + name since `Email` exists in BiWeeklyPayroll's source data:
```
Flow Reference: AddContactsBiWeeklyPayroll
  → Transform Message (transform-contact-biweeklypayroll.dwl — 0-2 candidate Contacts)
  → Set Variable: contactCandidates = payload
  → Set Variable: contactId = null (reset per-row, same reasoning as Jewelry's AddContacts)
  → For Each (Collection: #[vars.contactCandidates])
      → Set Variable: candidate = #[payload]
      → Set Variable: candidateFirstNameEsc = #[(vars.candidate.FirstName default "") replace "'" with "\\'"]
      → Set Variable: candidateLastNameEsc = #[(vars.candidate.LastName default "") replace "'" with "\\'"]
      → Set Variable: candidateEmailEsc = #[(vars.candidate.Email default "") replace "'" with "\\'"]
      → Salesforce Query: SELECT Id FROM Contact WHERE Email = ':em' AND FirstName = ':fn' AND LastName = ':ln'
          (Parameters: #[{em: vars.candidateEmailEsc, fn: vars.candidateFirstNameEsc, ln: vars.candidateLastNameEsc}])
          (the RI contact only ever sets `LastName`, no `Email`/`FirstName` — both bind params come
          through as "" via the `default ""` above, which still queries fine. **Correction
          (2026-07-28)**: this was assumed to always fall through to the 0-matches Create branch,
          since it seemed unlikely any real Contact would have both `Email` and `FirstName` blank —
          **wrong**, confirmed in testing: the org has multiple existing Contacts with blank
          `Email`/`FirstName` sharing the same `LastName`, so the RI Agent candidate hit the
          2+-matches "Ambiguous Match" branch below in practice, not the Create branch as assumed.)
      → Set Variable: contactMatches = payload
      → Choice
          When #[sizeOf(vars.contactMatches default []) == 1]:
              → Set Variable: matchedContactId = #[vars.contactMatches[0].Id]
              → Transform Message (transform-accountcontactrelation.dwl) → Salesforce Create
                AccountContactRelation (Records: #[[payload]]) → [Result & Log Pattern →
                logEntries, object: "AccountContactRelation"]
              → Choice
                  When #[vars.contactId == null]: Set Variable: contactId = vars.matchedContactId
                  Otherwise: (leave contactId as-is)
          When #[sizeOf(vars.contactMatches default []) > 1]:
              → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                    RID: vars.row.RID, object: "Contact", status: "Skipped - Ambiguous Match",
                    salesforce_id: null, error_code: null,
                    error_message: "Multiple existing Contacts matched on email + name: " ++
                        (vars.candidate.FirstName default "") ++ " " ++ (vars.candidate.LastName default "") ++
                        " <" ++ (vars.candidate.Email default "") ++ ">"
                        (2026-07-28 — includes the candidate's name/email in the message; this is the
                        branch the RI Agent candidate actually hits, see correction above — its
                        FirstName/Email come through blank via `default ""`, so the message reads
                        e.g. " Smith <>")
                }]
          Otherwise: (0 matches — create a new Contact, exactly as before)
              → Salesforce Create Contact (Records: #[[vars.candidate]])
              → Transform Message: extract result, Result & Log Pattern → Set Variable: contactResult = payload
              → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                    RID: vars.row.RID, object: "Contact",
                    status: if (vars.contactResult.success) "Success" else "Failed",
                    salesforce_id: vars.contactResult.id, error_code: vars.contactResult.errorCode,
                    error_message: vars.contactResult.errorMessage
                }]
              → Choice
                  When #[vars.contactId == null]: Set Variable: contactId = vars.contactResult.id
                  Otherwise: (leave contactId as-is)
    (`vars.contactId` still ends up holding the Company Contact's Id if present — first in
    transform-contact-biweeklypayroll.dwl's list, before the RI Agent — for
    transform-bla-biweeklypayroll.dwl's PrimaryOwnerId, same as before this restructure)
```

### BLA (Business License Application) — confirmed rules so far (2026-07-14)

**`ApplicationType`** (from `TypAppl`):
| `TypAppl` value | `ApplicationType` |
|---|---|
| `"Initial"` | `"New"` |
| `"Re-application"` | `"Renewal"` |
| anything else (including blank) | `"Initial"` |

**`Status`** — unlike Jewelry/Petroleum's hardcoded `"Approved"`, BiWeeklyPayroll derives it from the five status dates:
1. `"Submitted"` if `DateRecd` is non-null **and** `DateApproved`/`DateDenied`/`DateExpired`/`DateRevoked`/`DateRenewed` are **all** null.
2. `"Denied"` if `DateRecd` is non-null, `DateApproved` is null, `DateExpired` is null, **and** `DateDenied` is non-null. (Rule as given doesn't reference `DateRevoked`/`DateRenewed` at all — implemented literally, not inferring additional conditions on those two.)
3. Otherwise: `"Approved"`.

**Also confirmed (2026-07-14)**: `AppliedDate` ← `DateRecd`. `AmountPaid` hardcoded `0` (same as Jewelry, no AR/payment file here). `Trade__c` is `null` for now (placeholder, unlike Petroleum's still-open "TBD" — this one's deliberately null, not pending an answer).

**Also confirmed (2026-07-14)**: BLA `Description` = `"Legacy RID: " ++ RID`. `Legacy_License_Number__c` = `RID`. Business License `Name` = `"BW-" ++ RID` (BiWeeklyPayroll's prefix, alongside Jewelry's `"CS-"` and Petroleum's `"PET-"`).

**Business License date/status logic confirmed (2026-07-14)** — no computed one-year expiration like Jewelry/Petroleum; reads directly off the real status dates instead:
- `Issue_Date__c` = `PeriodStart` = the **later** of `DateApproved`/`DateRenewed` (null-safe: if only one is set, use it; if both null, result is null).
- `PeriodEnd` = the **later** of `DateExpired`/`DateRevoked` (same null-safe logic).
- `Expiration_Date__c` = hardcoded `null` — not derived at all for this unit.
- `Status` = `"Active"` if `DateExpired` is null **or** today's date is before `DateExpired`; otherwise `"Expired"` (**revised 2026-08-11** — was `"Verified"`/`"Inactive"`, same condition just relabeled). Independent of BLA's own `Status` derivation — not reused. This is License (BL) status, distinct from BLA (Application) status — see that field's own note below.

Built `transform-bla-biweeklypayroll.dwl` and `transform-business-license-biweeklypayroll.dwl` implementing all confirmed BLA/BusinessLicense rules. `transform-business-license-biweeklypayroll.dwl` introduces a null-safe `laterDate(a, b)` helper (parses both with `M/d/yyyy`, returns whichever is later, falls back to whichever one is non-null, or `null` if both are) — first use of this pattern on the project, since Jewelry/Petroleum never needed to compare two dates against each other.

**New fields (2026-07-17)**: `PrimaryOwnerId` = `vars.contactId` (the first created Contact's Id — Company Contact if present, before the RI Agent — see `AddContactsBiWeeklyPayroll`'s new `Set Variable: contactId` step above). `SiteStreet`/`SiteCity`/`SiteStateCode`/`SitePostalCode`/`SiteCountryCode` = the Mailing address — **no PO-Box-detection logic needed here**, unlike Jewelry/Petroleum, since BiWeeklyPayroll's `CompanyAddr` is a single field with no add1/add2 split (`CompanyAddr`/`CompanyCity`/`CompanyState`/`CompanyZip` map straight across). Field names confirmed via Workbench for Petroleum (section 6) — same names assumed to apply here since it's the same `Business_License_Application__c` object.

### BLA/BusinessLicense Flow Structure (nested inside `AddBusinessLicenseAppBiWeeklyPayroll`, same shape as Jewelry/Petroleum section 2/6)
In the main per-row sequence, this is preceded by the same `aqrQuestions` step Jewelry/Petroleum
use (section 10) — right after `AddContactsBiWeeklyPayroll` finishes, before this Flow Reference:
```
Transform Message (transform-aqr-questions-biweeklypayroll.dwl — see section 10; resolves the
    full per-question AQR answer list from vars.row/vars.aqvMap alone, doesn't need
    assessmentId/blaId) → Set Variable: aqrQuestions = payload
Flow Reference: AddBusinessLicenseAppBiWeeklyPayroll
  → Transform Message (transform-bla-biweeklypayroll.dwl)
  → Salesforce Create Business License Application (AccountId = accountId, Records: #[[payload]])
      → [Result & Log Pattern → logEntries, object: "BusinessLicenseApplication"; sets blaId]
  → Choice
      When #[vars.blaId != null]:
          → Set Variable: blaRidLog = (vars.blaRidLog default []) ++ [{ RID: vars.row.RID,
              blaId: vars.blaId, accountId: vars.accountId }]
          → Transform Message (transform-business-license-biweeklypayroll.dwl)
          → Salesforce Create Business License (Records: #[[payload]])
              → [Result & Log Pattern → logEntries, object: "BusinessLicense"]
          → Transform Message (transform-contentnote-biweeklypayroll.dwl) → Salesforce Create
            ContentNote (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
            object: "ContentNote"; sets contentNoteId]
          → Choice
              When #[vars.contentNoteId != null]:
                  → Transform Message (transform-contentdocumentlink-biweeklypayroll.dwl) →
                    Salesforce Create ContentDocumentLink (Records: #[[payload]]) → [Result
                    & Log Pattern → logEntries, object: "ContentDocumentLink"]
              Otherwise: (skip — ContentNote failed)
      Otherwise: (skip — BLA failed, Business License/Assessment/AQR/ContentNote not attempted)
```
Note: unlike Jewelry/Petroleum, there's no `AddInvoices`-equivalent needing `blaRidLog` later (Invoice__c/Payment__c out of scope, see the correction at the top of this section) — but the log is still useful for ContentNote/ContentDocumentLink creation (both nested in this same Choice block, same shape as Petroleum's `AddBusinessLicenseAppPetroleum`, section 6) and general audit/debugging, so it's kept.

**Naming note (2026-07-14)**: this variable is called `blaRidLog` (RID-keyed), deliberately distinct from Jewelry's `blaJobnoLog` and Petroleum's `blaLicenseLog` — same "keep each work unit's variable names distinct even when the shape is identical" preference already established between Jewelry and Petroleum.

### Assessment Question Response — question list confirmed (2026-07-14), field mapping still open
13 questions total (vs. Jewelry's 7, Petroleum's 6). The full sentences below are the **question wording** (for readability in this doc only) — **corrected 2026-07-14**: the actual `AssessmentQuestionVersion.Name` value used in `WHERE Name IN (...)` and the transform's `aqvMap` lookup key is the short label in parens, not the full sentence (the user's first pass gave the full sentences as the `Name` values, which was wrong — `Name` is a short label, `QuestionText` is the full sentence, and the SOQL/transform were querying/looking up on the wrong one):

1. Does the company's average payroll exceed 200% of State minimum wage? (`Name`: "Avg Payroll Exceed 200")
2. Did the company have payroll during the entire last calendar year? (`Name`: "Company Payroll")
3. Estimated Biweekly Wages (`Name`: "Estimated Wages")
4. Payment Method (`Name`: "Payment Method")
5. Payment Day (`Name`: "Payment Day")
6. Employee Class (`Name`: "Employee Class")
7. Salary Min (`Name`: "Salary Min")
8. Salary Max (`Name`: "Salary Max")
9. Bond Value (`Name`: "Bond Value")
10. Bond Expiration Date (`Name`: "Bond Expiration Date")
11. Has said company ever had a wage and hour violation? (`Name`: "Pay Violation")
12. Are the involved employees subject to collective bargaining? (`Name`: "Collective Bargaining")
13. Date Application Received (`Name`: "Date App Received")

**Per-question field mapping (confirmed so far, gathered one at a time, 2026-07-14)**:
| # | Question | ResponseType | Value |
|---|---|---|---|
| 1 | Payroll exceeds 200% of min wage? | `Long Text Area` | `ResponseText: if ((PayrollRec200Chk default "") == "Yes") "Yes" else "No"` — confirms `PayrollRec200Chk` feeds this question (not `Proof200Missing`, which was the earlier unconfirmed guess). **Corrected 2026-07-14**: originally recorded as a literal boolean truthy check; confirmed all `*Chk`/Access "Yes/No"-type columns export as `"Yes"`/`"No"` text, so this needed the same explicit string comparison as Q11/Q12, not `if (PayrollRec200Chk)` |
| 2 | Payroll entire last calendar year? | `Long Text Area` | `ResponseText: if ((PayrollRecChk default "") == "Yes") "Yes" else "No"` — confirms `PayrollRecChk` feeds this one, same correction as Q1 |
| 3 | Estimated Biweekly Wages | `Integer` | `IntegerResponseValue: 0` — hardcoded placeholder, **not** sourced from any column |
| 6 | Employee Class | `Text Area` | `ResponseText: null` — hardcoded placeholder, **not** sourced from `ClassificationInvolved` (that was an unconfirmed guess, now known wrong) |

| 4 | Payment Method | `Text Area` | `ChoiceValue: normalizePaymentMethods(MethodPaid)` — source is `MethodPaid`, run through a ported VB helper (see below); note the field populated is `ChoiceValue`, not `ResponseText`, despite the `Text Area` response type — matches the existing pattern where `responseType` is documentation only, not something the transform branches on |

| 5 | Payment Day | `Text Area` | `ResponseText: normalizeDayValue(PayDay)` — source is `PayDay`, run through a ported VB helper (see below) |

| 7 | Salary Min | `Text Area` | `IntegerResponseValue: getBiweeklySalary(SalaryRangeInvolved, "min")` — see helper below |
| 8 | Salary Max | `Text Area` | `IntegerResponseValue: getBiweeklySalary(SalaryRangeInvolved, "max")` — see helper below |

| 9 | Bond Value | `Text Area` | `ResponseText: null` — hardcoded placeholder, matches Q6's pattern (same ResponseType → same field convention) |
| 10 | Bond Expiration Date | `Text Area` | `ResponseText: null` — hardcoded placeholder, same as Q9 |
| 11 | Wage and hour violation? | `Text Area` | `ResponseText: if ((WageHrViol default "") == "Yes") "Yes" else "No"` — `WageHrViol` can be null, treated as `"No"` |
| 12 | Subject to collective bargaining? | `Text Area` | `ResponseText: if ((ConsentColBargChk default "") == "Yes") "Yes" else "No"` — `ConsentColBargChk` can be null; else-branch **inferred** as `"No"` to match every other Yes/No question's pattern (Q1, Q2, Q11) — user only stated the `"Yes"` condition this time, didn't explicitly restate the else, flag if wrong |
| 13 | Date Application Received | `Text Area` | `DateValue: if ((DateRecd default "") != "") DateRecd as Date {format: "M/d/yyyy"} else null` — native Date field (confirmed, not a text field), same pattern as Jewelry/Petroleum's `DateValue` fields — no output-format string needed, Salesforce handles Date serialization. **Corrected 2026-07-14**: real `AssessmentQuestionVersion.Name` is `"Date App Received"`, not `"Date Application Received"` — same short label Jewelry already uses (`transform-assessment-question-response.dwl`), Petroleum's is `"PET Date App Received"`. This was the actual cause of the missing `aqvMap` key, not a Status/Active issue as first suspected — still need to resolve the DataType Date-vs-DateTime conflict below before this is fully confirmed working |

**All 13 questions now mapped.** Built `transform-assessment-question-response-biweeklypayroll.dwl` — bundles all four ported VB helpers (`normalizePaymentMethods`, `normalizeDayValue`, `safeVal`, `getBiweeklySalary`/`convertToBiweekly`) inline, same "duplicate shared helpers per work unit" pattern as `stateNames`/`fixFein` in the Account transforms.

### InitAssessmentQuestionVersionBiWeeklyPayroll (sub-flow body)
Same pattern as `InitAssessmentQuestionVersion`/`InitAssessmentQuestionVersionPetroleum` (section 2/6) — query all 13 question names, reduce to latest version per question:
```
Salesforce Query: SELECT Id, QuestionText, Name, VersionNumber FROM AssessmentQuestionVersion
                   WHERE (
                       Name IN (
                           'Avg Payroll Exceed 200',
                           'Company Payroll',
                           'Estimated Wages',
                           'Payment Method',
                           'Payment Day',
                           'Employee Class',
                           'Salary Min',
                           'Salary Max',
                           'Bond Value',
                           'Bond Expiration Date',
                           'Pay Violation',
                           'Collective Bargaining'
                       )
                       OR (Name = 'Date App Received' AND VersionNumber = 1)
                   ) AND Status = 'Active'
                   ORDER BY Name ASC, VersionNumber ASC
Transform Message (transform-aqv-lookup.dwl — reused as-is from Jewelry/Petroleum, no BiWeeklyPayroll
  variant needed, it's a generic reduce-by-Name with no work-unit-specific logic)
Set Variable: aqvMap = #[payload]
```
**Correction (2026-07-14)**: this query previously used the full question sentences as `Name` values (matching what `transform-assessment-question-response-biweeklypayroll.dwl`'s `questions` array also had in its `name:` field, used as the `aqvMap` lookup key) — both were wrong. Salesforce's `AssessmentQuestionVersion.Name` is the short label shown above; the full sentence is `QuestionText` (already correctly used for the created `AssessmentQuestionResponse.Name` in the transform's output). Fixed both the SOQL and the transform's `name:` keys to use the short labels. No more apostrophe-escaping concern now that "the company's" isn't in a `Name` value — none of the corrected short labels contain an apostrophe.

**Debugging note (2026-07-14)**: testing showed 12 of 13 `aqvMap` keys resolve correctly; `"Date Application Received"` came back missing, causing `Required_Field_Missing [Name, AssessmentQuestionId]` on that one AQR record (null-safe selector on a missing map key silently returns `null`, same failure shape as the Petroleum `vars.laborArRows`/`vars.mercArRows` lesson — surfaces downstream, not at the actual cause). **Root cause found**: the real Salesforce `Name` is `"Date App Received"`, not `"Date Application Received"` — a spec-vs-Salesforce mismatch, not a Status/Active issue. Fixed in the SOQL and the transform's `name:` key.

**Resolved (2026-07-14) — pinned to Version 1**: checking Salesforce revealed 4 `AssessmentQuestionVersion` records for `"Date App Received"` — 2 Archived, 2 Active (`VersionNumber` 1 and 2). Version 1's `DataType` is `Date`, Version 2's is `DateTime`. The generic "latest version wins" reduce (`transform-aqv-lookup.dwl`, ordered by `VersionNumber ASC`, each step overwrites) would always resolve to Version 2 (DateTime), conflicting with the earlier-confirmed plain-Date `DateValue`. **Confirmed: pin to Version 1, keep `DateValue` as Date.** Rather than modifying the shared `transform-aqv-lookup.dwl` (used as-is by Jewelry/Petroleum/BiWeeklyPayroll) with BiWeeklyPayroll-specific logic, the SOQL itself now excludes "Date App Received" from the general `Name IN (...)` list and adds a separate `OR (Name = 'Date App Received' AND VersionNumber = 1)` clause — so only one record ever comes back for that Name, and the generic "latest wins" reduce trivially resolves to it (there's no competing Version 2 in the result set to lose to). First work unit needing to pin a specific AQV version instead of blindly taking the latest.

**Resolved (2026-07-14) — Q1/Q2/Q3 fixed, AQR confirmed working end to end**: root cause was a key mismatch between the `questions` array's `name:` values and the actual `aqvMap` keys (not a Salesforce-side `Name` spelling issue — the query was already correct, as the "13 rows returned" evidence indicated). Once the two were made to match exactly, all 13 AQR records create successfully. **All 13 AQR questions confirmed working in Studio.**

### Assessment field mapping (confirmed 2026-07-14) and Flow Structure
| Field | Value |
|---|---|
| `AccountId` | `vars.accountId` |
| `BusinessLicenseApplication__c` | `vars.blaId` |
| `AssessmentStatus` | `"Completed"` |
| `Name` | `"Universal License Assessment"` — same as Petroleum's (both differ from Jewelry's `"Business License Assessment"`) |
| `EffectiveDateTime` | Later of `DateApproved`/`DateRenewed` (same null-safe `laterDate` helper as `transform-business-license-biweeklypayroll.dwl`, duplicated in this file), converted to a `DateTime` string (`yyyy-MM-dd'T'HH:mm:ssX`), matching Jewelry/Petroleum's `EffectiveDateTime` shape |
| `ExpirationDateTime` | `DateExpired`, converted to a `DateTime` string (same `yyyy-MM-dd'T'HH:mm:ssX` shape as `EffectiveDateTime`) — **new field**, not populated by Jewelry/Petroleum's Assessment transforms at all. **Corrected 2026-07-14**: field name is `ExpirationDateTime`, not `ExpirationDate` (was assumed to be a plain Date field; it's actually a DateTime field like `EffectiveDateTime`) |
| `Type` | `"LicensingAndPermitting"` — same as Jewelry/Petroleum |

Built `transform-assessment-biweeklypayroll.dwl` implementing this.

```
  → Transform Message (transform-assessment-biweeklypayroll.dwl)
  → Salesforce Create Assessment (linked to blaId, Records: #[[payload]])
      → [Result & Log Pattern → logEntries, object: "Assessment"; sets assessmentId]
  → Transform Message (transform-assessment-question-response-biweeklypayroll.dwl — uses vars.assessmentId, vars.aqvMap; builds list of 13)
  → Salesforce Create Assessment Question Response (Records: #[payload]) → [List Result & Log Pattern → logEntries, object: "AssessmentQuestionResponse"]
```
`InitAssessmentQuestionVersionBiWeeklyPayroll` needs to be added to the top-level Flow Structure (before the main `For Each`, alongside `InitAccountRecordTypeBiWeeklyPayroll`) — not yet wired into Studio, along with the rest of this Assessment/AQR chain. This is also where the earlier "checklist columns" hypothesis (`*Missing`/`*Chk` pairs) needs to be resolved, since several of these 13 questions plausibly correspond to those raw/missing/checked column triples — though several confirmed above turned out to be hardcoded placeholders rather than column-sourced, so that hypothesis may not hold for the rest either. Don't assume any question maps to a source column without explicit confirmation.

**`getBiweeklySalary`/`convertToBiweekly` helpers (confirmed 2026-07-14, ported from a third client-provided VB script, `GetBiweeklySalary`/`ConvertToBiweekly`)** — parses a free-text salary range string (e.g. `"$15.00 - $18.50/hour"`, `"40000-45000 annual"`), detects pay period (hourly/biweekly/annual) from keywords, strips descriptor text, splits on `-` into min/max, and converts both ends to a biweekly-equivalent integer. Returns `0` on any validation failure (blank input, bad selector, non-positive parsed numbers) — matches the VB `SafeFail` label's behavior exactly, not an error/exception:
```
fun safeVal(s) = do {
    var trimmed = trim(s default "")
    var m = trimmed scan /^-?[0-9]+(?:\.[0-9]+)?/
    ---
    if (isEmpty(m)) 0 else (m[0][0] as Number)
}

fun convertToBiweekly(value, payType) =
    if (payType == "hourly") value * 80
    else if (payType == "biweekly") value
    else if (payType == "annual") value / 26
    else 0

fun getBiweeklySalary(rangeStr, selector) = do {
    var sel = lower(selector default "")
    var raw = rangeStr default ""
    ---
    if (trim(raw) == "" or (sel != "min" and sel != "max")) 0
    else do {
        var c1 = lower(raw)
        var c2 = c1 replace /\$/ with ""
        var c3 = c2 replace "," with ""
        var c4 = c3 replace "+" with ""
        var c5 = c4 replace " to " with "-"
        var c6 = c5 replace "to" with "-"

        var detectedPayType =
            if (c6 contains "hour") "hourly"
            else if (c6 contains "week" or c6 contains "biweekly") "biweekly"
            else if (c6 contains "year" or c6 contains "annual" or c6 contains "annually") "annual"
            else ""

        var d1 = c6 replace "per hour" with ""
        var d2 = d1 replace "/hour" with ""
        var d3 = d2 replace "hour" with ""
        var d4 = d3 replace "per week" with ""
        var d5 = d4 replace "/week" with ""
        var d6 = d5 replace "week" with ""
        var d7 = d6 replace "biweekly" with ""
        var d8 = d7 replace "per year" with ""
        var d9 = d8 replace "/year" with ""
        var d10 = d9 replace "/ annually" with ""
        var d11 = d10 replace "annually" with ""
        var d12 = d11 replace "annual" with ""
        var d13 = d12 replace "year" with ""
        var cleaned = d13 replace " " with ""
        ---
        if (cleaned == "") 0
        else do {
            var parts = cleaned splitBy "-"
            var minVal = safeVal(parts[0])
            var maxVal = if (sizeOf(parts) > 1) safeVal(parts[1]) else minVal
            ---
            if (minVal <= 0 or maxVal <= 0) 0
            else do {
                var resolvedPayType =
                    if (detectedPayType != "") detectedPayType
                    else if (maxVal <= 300) "hourly"
                    else if (maxVal <= 10000) "biweekly"
                    else "annual"
                var result = if (sel == "min") convertToBiweekly(minVal, resolvedPayType)
                             else convertToBiweekly(maxVal, resolvedPayType)
                ---
                round(result)
            }
        }
    }
}
```
Notes/assumptions made porting this:
- **`safeVal` confirmed 2026-07-14** against the real VB `SafeVal` (4th screenshot): `On Error Resume Next` + `Val(valStr)` after trimming trailing `"."`/`" "` characters — VB's `Val()` does a **leading-numeric-prefix parse** (reads from the start, stops at the first invalid character, returns `0` if nothing valid at the start), not a strict whole-string match. The regex-scan port above (`^-?[0-9]+(?:\.[0-9]+)?`) matches this correctly; the original guess (strict `^...$` full-match) was wrong and has been corrected. The VB trailing-`.`/`" "`-trim loop is effectively subsumed by the leading-prefix regex (a lone trailing `.` with no following digit is never included in the match either way), so it wasn't ported as a separate step.
- VB's `CInt(...)` (rounds to nearest integer, banker's rounding on exact `.5`) ported as DataWeave's `round(...)` (rounds half away from zero) — behaviorally identical except on an exact `.5` tie, considered close enough not to block on.
- The VB source's `"/ annually"` replace has a literal space after the slash (`"/ annually"`, not `"/annually"`) — transcribed verbatim, not a typo I introduced.
- A companion `GetBusinessEntityType` VB function was also visible in the same screenshot (`I`→"Sole Proprietorship", `P`→"General Partnership", `C`→"Corporation For Profit") — confirms this is the same client helper library Jewelry's `businessEntityTypes` map in `transform2-account.dwl` was originally sourced from. Not relevant to BiWeeklyPayroll (its `Business_Entity_Type__c` is hardcoded `"Customer"`, already confirmed) — noted for context only, no action needed.

**Fix (2026-07-14) — `"Unable to resolve reference of: '$'"` error in Studio**: the `c1 replace "$" with ""` step (stripping a leading currency symbol) hit a parse error in Studio's Transform Message component. The repo's copy of the file has plain straight quotes, so this is most likely a copy-paste artifact (e.g. curly/smart quotes introduced when pasting from an email into Studio, making the parser see a bare `$` outside any string). Changed to a regex literal, `replace /\$/ with ""`, which sidesteps the ambiguity — regex literals are less prone to this class of paste issue and are the more idiomatic DataWeave way to match a special character like `$` regardless. **Not yet confirmed fixed in Studio** — verify after re-pasting this line.

**`normalizePaymentMethods` helper (confirmed 2026-07-14, ported from a client-provided VB script, `NormalizePaymentMethods` in a `Helpers` module)** — non-exclusive substring matching against `MethodPaid`, joined with `"; "` when multiple match, defaults to `"Other"` only when the input is non-blank but nothing matched (blank input stays blank, doesn't become `"Other"`):
```
fun normalizePaymentMethods(raw) = do {
    var inputStr = raw default ""
    var lowerStr = lower(inputStr)
    ---
    if (inputStr == "") ""
    else do {
        var parts = [
            if (lowerStr contains "check") "Check" else null,
            if (lowerStr contains "direct deposit") "Direct Deposit" else null,
            if (lowerStr contains "pay card" or lowerStr contains "paycard") "Pay Card" else null,
            if (lowerStr contains "other") "Other" else null
        ] filter (p) -> p != null
        ---
        if (isEmpty(parts)) "Other" else (parts joinBy "; ")
    }
}
```
Note: the VB source checks `"pay card"` and `"pay cards"` as two separate conditions, but `"pay card"` is always a substring of `"pay cards"`, so the second check is redundant — collapsed to a single `"pay card"` check (plus `"paycard"`, the no-space variant) with no behavior change.

**`normalizeDayValue` helper (confirmed 2026-07-14, ported from a second client-provided VB script, `NormalizeDayValue`)** — searches `PayDay` for any day-of-week name (singular or plural, e.g. "Friday"/"Fridays"), case-insensitive, returns the canonical capitalized day name of the **first** match in `Sunday..Saturday` order (matching the VB `For` loop's array order and early exit), or `""` if nothing matches:
```
fun normalizeDayValue(raw) = do {
    var days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    var normalizedInput = lower(trim(raw default ""))
    var matches = days filter (day) -> (normalizedInput contains lower(day)) or (normalizedInput contains (lower(day) ++ "s"))
    ---
    if (isEmpty(matches)) "" else matches[0]
}
```

### ContentNote (decided 2026-08-01 — supersedes the earlier Note-object plan below)
BiWeeklyPayroll loads a **ContentNote** (standard object, same as Petroleum's — see section 6) instead of the plain **Note** object originally planned (2026-07-12) and instead of Invoice__c/InvoiceLine__c/Payment__c (which this unit doesn't touch at all, per the correction above).

- `transform-contentnote-biweeklypayroll.dwl` (new file, 2026-08-01) — builds `ContentNote`: `Title: "Bi-Weekly Conversion"`, `Content` = raw HTML string built from `vars.row.ClassificationInvolved`, one `<p>` tag — `"Classification Involved: " ++ classificationInvolved`. Same "no Base64 encoding needed" behavior applies as Petroleum's `transform-contentnote-petroleum.dwl` (`ContentNote.Content` is a rich-text field, connector encodes it automatically).
- `transform-contentdocumentlink-biweeklypayroll.dwl` (new file, 2026-08-01) — builds `ContentDocumentLink`: `ContentDocumentId: vars.contentNoteId` (Id from the just-created ContentNote), `LinkedEntityId: vars.blaId`, `ShareType: "V"`, `Visibility: "InternalUsers"` — identical shape to Petroleum's `transform-contentdocumentlink-petroleum.dwl`, linked to the BLA (`blaId`), not the Account.
- Gated on `vars.contentNoteId != null` (Choice, same failed-parent-skip pattern as Business License being gated on `blaId`), nested inside `AddBusinessLicenseAppBiWeeklyPayroll` after the Business License create step — see Flow Structure above.
- Not yet built/tested in Studio.

<details>
<summary>Superseded — original Note-object plan (2026-07-12 through 2026-07-14, never implemented)</summary>

BiWeeklyPayroll was originally going to load a **Note** object instead of Invoice__c/InvoiceLine__c/Payment__c. Field mapping/details were never provided — the user was going to supply them after the rest of the flow was designed.

**Update (2026-07-14)**: with the main BiWeeklyPayroll chain and `CleanupBiWeeklyPayroll` both confirmed working, Note was the last piece for this work unit. User started the Note design/build on **Petroleum** first, not BiWeeklyPayroll, which is what became the ContentNote pattern documented in section 6 and now reused above — the plain Note object was dropped in favor of ContentNote before any BiWeeklyPayroll-specific Note field mapping was ever defined.

</details>

### Building in Studio (started 2026-07-12) — from scratch, like Petroleum
Per lesson 7 in [[project_anypoint_salesforce_connectivity]], **do not** raw-copy `Petroleum.xml`/`Jewelry.xml` to start this flow — Studio treats copied flow files as linked. Build `BiWeeklyPayroll.xml` fresh in the Studio GUI instead.

**Trigger File — `LoadReadyFlagBiWeeklyPayroll.csv`**: own sentinel file, same convention as Jewelry/Petroleum (section 2/6) — `Min Size: 1`, created only after `BiWeeklyPayroll.csv` is fully in place in `C:\data\`.

**On New or Updated File Settings**: Directory `C:\data\`, File Name Pattern `LoadReadyFlagBiWeeklyPayroll.csv`, Min Size `1`, polling interval `10` seconds (same as Jewelry/Petroleum).

**Flow Structure so far**:
```
On New or Updated File (C:\data\, LoadReadyFlagBiWeeklyPayroll.csv)
  → File Read: C:\data\BiWeeklyPayroll.csv
  → Transform Message (transform-filter-and-name-biweeklypayroll.dwl — CSV → Java, header: true;
      returns {rows, logEntries})
  → Set Variable: filterResult = #[payload]
  → Set Variable: biWeeklyPayrollRows = #[vars.filterResult.rows]
  → Set Variable: logEntries = #[vars.filterResult.logEntries]   (first write — no `default []` needed
      here since this is the very first place logEntries is set, unlike every append after this)
  → Flow Reference: InitAccountRecordTypeBiWeeklyPayroll (runs once — sets vars.accountRecordTypeId)
  → For Each row: (Collection: #[vars.biWeeklyPayrollRows])
      → Set Variable: row = #[payload]
      → Flow Reference: AddAccount
          → Transform Message (transform-account-biweeklypayroll.dwl)
          → Salesforce Create Account (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
              object: "Account", keyed by vars.row.RID instead of jobno/licenseno]
          → Set Variable: accountId = vars.accountResult.id
          → Choice
              When #[vars.accountId != null]:
                  → Transform Message (transform-account-status-biweeklypayroll.dwl)
                  → Salesforce Create Account_Status__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries, object: "Account_Status__c"]
              Otherwise: (skip — Account failed, Account_Status__c not attempted)
```

**New outer gate, confirmed in Studio, 2026-07-29**: same fix as Jewelry (section 2) and Petroleum (section 6) — `AddLocationsAndAddressesBiWeeklyPayroll`/`AddContactsBiWeeklyPayroll`/`AddBusinessLicenseAppBiWeeklyPayroll` (documented separately below, not as one contiguous trace) now only run `When #[vars.accountId != null]`, instead of unconditionally. `CleanupBiWeeklyPayroll` is unaffected, same as the other two units — it runs once after the whole `For Each` completes, not per-row.

### Account Status (`transform-account-status-biweeklypayroll.dwl`, resolved 2026-07-21)
No `laborArRows`/history-style join needed here (unlike Jewelry/Petroleum) — this work unit has no AR/invoice data at all, and the source file is already one-row-per-job, so `Effective_Date__c` reads straight off the current row instead of filtering/sorting a separate collection.

| Field | Source |
|---|---|
| Account__c | `vars.accountId` |
| Effective_Date__c | `vars.row.DateRecd`, parsed `Date {format: "M/d/yyyy"}` (confirmed Short Text/non-padded, same as the rest of this work unit's status-shaped dates — see section 3's Date Format note); `null` if blank |
| Status__c | hardcoded `"Active"` for all — same as Jewelry/Petroleum, no derivation from `DateDenied`/`DateRevoked`/`DateExpired` |

```
%dw 2.0
output application/java
---
{
    Account__c: vars.accountId,
    Effective_Date__c: if ((vars.row.DateRecd default "") != "") vars.row.DateRecd as Date {format: "M/d/yyyy"} else null,
    Status__c: "Active"
}
```

**`InitAccountRecordTypeBiWeeklyPayroll` sub-flow body** (same query as Petroleum's, see the Account field mapping section above):
```
Salesforce Query: SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND DeveloperName = 'Business_Account'
Set Variable: accountRecordTypeId = #[payload[0].Id]
```

**Confirmed working in Studio (2026-07-13)**: trigger → file read → filter transform → `InitAccountRecordTypeBiWeeklyPayroll` → `For Each` → `AddAccount` (Account create) tested successfully. `AddLocationsAndAddressesBiWeeklyPayroll` (Location → Address__c → PartyAddress__c) also confirmed working in Studio.

**Confirmed working in Studio (2026-07-14)**: `AddContactsBiWeeklyPayroll` (Contact create, 0-2 per row) tested successfully. `AddBusinessLicenseAppBiWeeklyPayroll` (BLA → BusinessLicense) also confirmed working. `InitAssessmentQuestionVersionBiWeeklyPayroll` → Assessment → all 13 AssessmentQuestionResponse questions now confirmed working end to end too, after resolving the `Name`-matching bugs above.

**Main per-row chain now fully confirmed working end to end**: Account → Account_Status__c → Location → Address__c → PartyAddress__c → Contact → BLA → BusinessLicense → Assessment → AQR (all 13 questions).

**Confirmed wired (2026-07-29)** — corrects the "not yet wired" note this superseded: `Account_Status__c` (`Effective_Date__c` ← `DateRecd`, `Status__c` hardcoded `"Active"` — see "Account Status" above) is built as part of `AddAccountBiWeeklyPayroll`, same nested-in-AddAccount shape as Jewelry/Petroleum (section 5's `AddAccount`, section 6's `AddAccountPetroleum`) — all three work units now consistently have `Account_Status__c` creation nested inside their own `AddAccount*` sub-flow, not a separate step. ContentNote (see "ContentNote" above, decided 2026-08-01, supersedes the earlier deferred Note-object plan) is the only other thing left in this work unit.

### Cleanup: `CleanupBiWeeklyPayroll` sub-flow (confirmed working in Studio, 2026-07-14)
Following the same "separate named sub-flow" pattern just established for Petroleum's `CleanupPetroleum` (rather than inline steps at the tail of the main flow body) — called at the very end of the main flow, after the `For Each` completes:

1. **`import_log.csv`, timestamped filename** — Set Variable `logFilename` (built once, see note below), then File Write (overwrite) to `#[vars.logFilename]`, content = `#[vars.logEntries as CSV]`. Column order: `RID, object, status, salesforce_id, error_code, error_message` (same shape as Jewelry's `jobno`-keyed and Petroleum's `licenseno`-keyed versions, just `RID`-keyed) — matches the `import_log` Postgres table minus `id`/`logged_at`, same interim reconciliation approach (pgAdmin Import/Export Data tool) documented in section 2.
2. **`bla_rid_map.csv`** — File Write (overwrite), content = `#[vars.blaRidLog as CSV]` — audit artifact mirroring Jewelry's `bla_jobno_map.csv`/Petroleum's `bla_license_map.csv`, naming matches the `blaRidLog` variable.
3. **Processed file archiving** — File Move `C:\data\BiWeeklyPayroll.csv` → `C:\data\processed\`, done **last** (after both writes above), same reasoning as Jewelry/Petroleum: if the flow errors out partway through, the source file is still in `C:\data\` for investigation/retry rather than already relocated. Only one file to move here (vs. Jewelry/Petroleum's two), since BiWeeklyPayroll has a single source file.

**RESOLVED 2026-07-27** (originally flagged 2026-07-21): every DateTime field built via the `(dateString ++ "T00:00:00Z") as DateTime {...}` pattern anchored at **midnight UTC**, which could display as the **previous calendar day** for any viewer/org timezone behind UTC — Salesforce DateTime fields are stored UTC and rendered in the viewer's timezone. Surfaced by the `AppliedDate: |1900-01-01T00:00:00Z|` placeholder in `transform-bla.dwl`/`transform-bla-petroleum.dwl` showing as `12/31/1899` in the app (an 8-hour-behind timezone rolling midnight UTC back a day) — but the same mechanism applied to every real-date DateTime field built this way too. Fixed by switching every occurrence to anchor at **noon UTC** (`T12:00:00Z`) instead of midnight — safe for any timezone offset within ±12 hours, which covers every US timezone. Scope decided as **all 12 files** (both the dynamic `(dateStr ++ "T00:00:00Z")` construction sites and the two hardcoded `1900-01-01` placeholders), applied across `transform-bla.dwl`, `transform-bla-petroleum.dwl`, `transform-bla-biweeklypayroll.dwl`, `transform-business-license.dwl`, `transform-business-license-petroleum.dwl`, `transform-business-license-biweeklypayroll.dwl`, `transform-assessment.dwl`, `transform-assessment-petroleum.dwl`, `transform-assessment-biweeklypayroll.dwl`, `transform-partyaddress.dwl`, `transform-partyaddress-petroleum.dwl`, `transform-partyaddress-biweeklypayroll.dwl` — 16 occurrences total, all now `T12:00:00Z`.

**TODO (cross-work-unit, not yet implemented, 2026-07-16)**: flush `vars.logEntries` to a file on an unhandled exception, so a mid-run crash doesn't lose whatever log entries had already accumulated. Currently `import_log.csv` is only written once, at the very end, inside each work unit's Cleanup sub-flow (`CleanupPetroleum`/`CleanupBiWeeklyPayroll`, see above) — if the flow throws before reaching that point, everything in `vars.logEntries` up to the failure is lost, even though the Result & Log Pattern already captured it in memory. Proposed approach: add an **On Error Propagate** error handler at each main flow's top level (not per sub-flow — sub-flow errors already propagate up to the caller by default) containing a File Write of `#[vars.logEntries as CSV]` to a **distinct** filename (e.g. `import_log_error.csv`, not `import_log.csv`) so a partial error-path dump is never confused with, or overwritten by, a real completed run's log. On Error Propagate (not On Error Continue) keeps the flow actually failing/visible in Studio/Monitoring — this only adds a "dump what we have on the way out" step. Only helps for genuine unhandled exceptions (DataWeave coercion errors, lost connections, etc.) — the everyday per-record Salesforce validation failure already doesn't throw at all, which is why the Result & Log Pattern logs explicitly after every Create instead of relying on try/catch.

### Open questions
- All the "not yet mapped" items above — need per-field Salesforce mapping decisions before transforms can be written.
- ~~Does Account_Status__c still apply the same way, and what's the precedence across `DateRecd/DateApproved/DateDenied/DateExpired/DateRevoked` for deriving status?~~ — resolved 2026-07-21: `Effective_Date__c` ← `DateRecd` (no AR/history join needed, unlike Jewelry/Petroleum — there's no invoice data in this work unit at all), `Status__c` hardcoded `"Active"`, same as Jewelry/Petroleum. See "Account Status" above.
- ~~Does BiWeeklyPayroll need the Sent Invoice cutover logic (`AddSentInvoice`, section 4)?~~ — moot, confirmed no Invoice/Payment loading at all for this unit.
- ~~Does BiWeeklyPayroll need its own `InitAccountRecordType` sub-flow (query-based, like Petroleum) or will it hardcode `RecordTypeId` like Jewelry currently does?~~ — resolved: query-based `InitAccountRecordTypeBiWeeklyPayroll`, confirmed working in Studio.

---

## 8. Environment Configuration (Salesforce Connector) — Planned, 2026-07-20

**Goal**: switching sandboxes (`ridlt--dp02` ↔ `ridlt--dp04`, etc.) should require editing exactly **one** thing, never a per-flow-file connector config and never any individual Query/Create/Delete/Update operation. Two configs with different names doesn't achieve this — every connector operation's `config-ref` would need repointing, which is exactly the pain being designed away here. The fix is one config **name**, whose field values come from an external properties file that gets swapped instead.

### Step 1 — Consolidate to one true global config per project (prerequisite)
Per the connectivity notes, each flow file (`Jewelry.xml`, `Petroleum.xml`, `RemoveAccounts.xml`, etc.) currently has its **own separately-declared** `Salesforce_Config` element — they only look shared because they share a name. Editing one doesn't update the others (confirmed repeatedly — see connectivity memory items 5–6). Before placeholders help at all, this duplication has to go:
1. Pick one flow file's config as the canonical one (or create a fresh global element in a new `global.xml`/`global-config.xml` file added to the project).
2. In every other flow file, delete that file's own duplicate config element, then re-point every Salesforce connector operation in that file to reference the canonical config (Connector configuration dropdown → select the surviving one).
3. Confirm via Global Elements: with the fix in place, the tab should show **one** `Salesforce_Config` regardless of which flow file tab is active (previously it appeared empty/inconsistent depending on the active file — see connectivity item 6).

This step alone (even without placeholders) already fixes the "have to update the token in 3 places" problem.

### Step 2 — Externalize credentials to a properties file
Once there's one real config, change its fields from literal values to placeholders:
- Username: `${sfdc.username}`
- Password: `${sfdc.password}`
- Security Token: `${sfdc.securityToken}`
- Authorization URL: `${sfdc.url}`

Add a **Configuration Properties** global element (Global Elements → Create → General → Configuration properties) pointing at a properties/YAML file, e.g. `src/main/resources/sandbox.yaml`:
```yaml
sfdc:
  username: "andrew.brooks.vdr@dlt.ri.gov.dp04"
  password: "<current sandbox password>"
  securityToken: "<current token>"
  url: "https://ridlt--dp04.sandbox.my.salesforce.com"
  sandboxName: "dp04"
  userName: "Andrew"
```
Switching environments is now: edit the values in `sandbox.yaml` and save. No XML touched, no connector operation touched, no per-flow-file duplication to chase.

### Step 3 — Tie the `import_log.csv` fields to the same file
The `SandboxName`/`SFUserName` columns added earlier (see `SandboxName`/`SFUserName`/`WorkUnit` columns section below) are currently hardcoded literals in each Cleanup sub-flow's File Write Content expression. Once Step 2 is in place, swap the literals for the same placeholders so one file edit updates credentials *and* log output together:
```
#[(vars.logEntries map (e) -> e ++ {SandboxName: p('sfdc.sandboxName'), SFUserName: p('sfdc.userName'), WorkUnit: "Jewelry"}) as CSV]
```
(`p(...)` is DataWeave's function for reading a Configuration Properties value by key — `WorkUnit` stays a literal since it's per-flow, not per-environment.)

### Notes / open questions
- This only reduces the per-environment change to one file if each work unit (Jewelry/Petroleum/BiWeeklyPayroll/RemoveAccounts) is its own separate Studio project — confirm whether `sandbox.yaml` needs to be duplicated once per project or can be shared. If these are genuinely separate deployable Mule apps (not just separate flow files in one app), each project needs its own copy of the properties file, updated in parallel — still far less error-prone than hunting per-connector-operation configs.
- Not yet applied in Studio — this is a design writeup only, pending confirmation before making the change (Step 1's config deletion/re-pointing is the riskiest part, since deleting the wrong config or missing an operation reference could break a working flow).

---

## 9. Proposed: Jewelry At-Scale Restructure — Per-Account End-to-End + Incremental Log Append (Not yet applied, 2026-07-26)

**Trigger**: running the full Jewelry historical load (~4500 accounts, vs. the ~120-account test batches used so far) surfaced a real risk in the current design — per section 2's Flow Structure, `logEntries` only gets written to `import_log.csv` in a single File Write at the very end of the whole run. An uncaught error partway through (e.g. row 3000 of 4500) kills the flow before that write happens, losing the in-memory log for every account already processed, even though those Salesforce records were actually created and exist.

**Proposal**: restructure so each account's entire chain — Account → Locations/Addresses → Contacts → Business License Application → Business License/Assessment/Assessment Question Response → that account's own Invoices → that account's own Sent Invoice (if Current-sourced) — completes fully within one `For Each` iteration, then append that iteration's `logEntries` to disk before moving to the next account. A crash on account 3000 then only loses account 3000's own not-yet-flushed log entries, not the prior 2999.

### Required restructure: nest `AddInvoices`/`AddSentInvoice` per account
Today (sections 3 and 4), `AddInvoices` and `AddSentInvoice` run as two separate passes *after* the entire labor_std `For Each` completes — `AddInvoices` iterates all of `LaborAR.csv` once (joined to `blaJobnoLog` by jobno), then `AddSentInvoice` runs once more, filtered to `Current`-sourced BLAs. To fold this into each account's own iteration instead:
- Inside the per-account loop, after `AddBusinessLicenseApp` sets `blaId`, filter `vars.laborArRows` (already parsed once upfront — see section 2) down to just this row's `jobno`: `#[vars.laborArRows filter (r) -> r.jobno == vars.row.jobno]`.
- Create that account's Invoice__c/InvoiceLine__c/Payment__c from the filtered rows (same per-row Choice-gated logic as today's `AddInvoices` body, just scoped to one jobno instead of the whole file).
- If `vars.row.SourceFileType == "Current"`, immediately follow with that account's Sent Invoice (today's `AddSentInvoice` body, called once per account instead of once per work unit).

**Confirmed safe, 2026-07-26**: the "must be the last invoice created" trigger (section 4) that marks an invoice Active is scoped **per BLA**, not globally-most-recent-across-all-BLAs — so as long as this account's own Sent Invoice is created after this account's own AR-driven invoices (which nesting guarantees), the trigger still marks the right one Active on that BLA. No cross-account ordering dependency exists, so nesting per account is safe without needing all 4500 accounts' AR invoices to exist first.

### Incremental log append mechanics
- Compute `vars.logFilename` **once, before** the main `For Each` starts — not per account. Recomputing the `now()`-based timestamp inside the loop would start a new file almost every iteration.
- File Write mode: **Append**, not the current Overwrite.
- Header row: written once on the very first append; every subsequent append uses `{header: false}` on the `as CSV` writer, or the file ends up with ~4500 repeated header rows.
- After each successful append, reset `vars.logEntries = []` — otherwise every account's write re-writes every prior account's entries too, and the file grows quadratically with duplicated rows.

### Open questions / not yet applied
- Whether to append after literally every single account, or batch (e.g. every 25-50 accounts) to reduce file open/close overhead across 4500 iterations — full per-account is safer (smaller blast radius on failure) but more I/O; not yet decided.
- This section documents intent only — not yet built in Studio. Sections 2-4's existing documented design (single end-of-run log write, separate post-loop Invoice/SentInvoice passes) remains the last-confirmed-working state until this restructure is implemented and verified.

---

## 10. `Omni_JSON_Data__c` — AQR Answers as JSON on BLA (all work units, 2026-07-27)

**New requirement**: `Business_License_Application__c.Omni_JSON_Data__c` needs a JSON string representation of that BLA's Assessment Question Response answers, shape confirmed from a real Salesforce record:
```json
{"AnswerList": [
    {"value": "No", "dataType": "Text", "answeredIndex": 0, "category": "General", "questionText": "Does the company's average payroll exceed 200% of State minimum wage?", "versionId": "0lFcp0000005uxdEAA"},
    ...
]}
```
`value` varies by `dataType` — plain string/number for `Text`/`Number`, boolean for `Checkbox`, ISO date string for `Date`, and a real JSON array (not a delimited string) for `MultiSelect`.

### Design decisions (2026-07-27)
1. **`dataType` is queried from Salesforce**, not hardcoded per question — `AssessmentQuestionVersion.DataType` is a real field (already confirmed to exist, see section 7's BiWeeklyPayroll Version-1-vs-2 pin note). **Applied in Studio (2026-07-27)**: added to the `SELECT Id, QuestionText, Name, VersionNumber FROM AssessmentQuestionVersion` query in all three `InitAssessmentQuestionVersion*` sub-flows (section 2, section 6, section 7) → `SELECT Id, QuestionText, Name, VersionNumber, DataType FROM AssessmentQuestionVersion`.
2. **`category` is hardcoded `"General"`** — no evidence yet it's a real per-question Salesforce field (unlike `DataType`), just happens to be `"General"` for every answer in the one example seen so far. Treated as an unconfirmed placeholder, same convention as Petroleum's `Trade__c: "TBD"` — revisit if it turns out to vary.
3. **Per-question answer computation is now shared**, not duplicated between the AQR-creation transform and a separate JSON-builder. Each work unit gets a new upfront transform (`transform-aqr-questions.dwl` / `transform-aqr-questions-petroleum.dwl` / `transform-aqr-questions-biweeklypayroll.dwl`) that resolves the full per-question answer list — `{name, answeredIndex, category, questionText, versionId, dataType, value, dateValue, integerValue, choiceValue, responseText}` — once, from `vars.row` + `vars.aqvMap` only. Since this doesn't depend on `vars.assessmentId`/`vars.blaId` (only the existing AQR-creation step's final `Assessment_Question_Response__c.AssessmentId` field does), it's safe to compute **before** `AddBusinessLicenseApp*` runs at all, stored as `vars.aqrQuestions`.
   - `transform-bla*.dwl` reads `vars.aqrQuestions` to build `Omni_JSON_Data__c` (new `omniJsonData` var + `jsonValue()` helper in each file).
   - `transform-assessment-question-response*.dwl` (Jewelry/Petroleum/BiWeeklyPayroll) simplified to just map `vars.aqrQuestions` into AQR create records — the old duplicated `questions` array + `aqvMap[name]` lookup + hand-written `responseType` metadata moved into the new upfront transform. BiWeeklyPayroll's payment-method/day/salary-range normalization helper functions (`normalizePaymentMethods`, `normalizeDayValue`, `safeVal`, `convertToBiweekly`, `getBiweeklySalary`) moved there too.
4. **`value` resolution** — generic priority-order check across the four typed fields (`dateValue` → `integerValue` → `choiceValue` → `responseText`, first non-`null` wins), not hand-authored per question. Safe because each question only ever populates one of the four (confirmed by inspecting all three existing AQR transforms) and DataWeave's `!= null` correctly treats `false`/`0` as present, not absent — so Checkbox answers that are genuinely `false` still resolve correctly instead of falling through as unanswered.
5. **MultiSelect reshaping** — Salesforce's `ChoiceValue` on the AQR record needs the semicolon-joined string form (e.g. BiWeeklyPayroll's `"Check; Direct Deposit"`, from `normalizePaymentMethods`'s `joinBy "; "`), but the JSON needs a real array (`["Check", "Direct Deposit"]`, per the confirmed example shape). Each `transform-bla*.dwl`'s new `jsonValue()` helper splits on `"; "` only when `dataType == "MultiSelect"` — the AQR-creation transform is untouched and keeps the joined-string form. **Unconfirmed**: the `"; "` delimiter assumption, since only BiWeeklyPayroll's `Payment Method` question currently produces a MultiSelect-shaped answer to test against.

### Studio changes (all applied, 2026-07-28)
- ~~Add `DataType` to all three `InitAssessmentQuestionVersion*` SOQL queries.~~ — done, 2026-07-27.
- Insert a new **Transform Message + Set Variable: `aqrQuestions`** step in each work unit's per-row flow, placed after `Set Variable: row = payload` (and after the once-only `InitAssessmentQuestionVersion*` has run) but **before** `AddBusinessLicenseApp*` is called — the three new `transform-aqr-questions*.dwl` files are the transform for that step.
  - ~~Jewelry~~ — done, loaded and tested in Studio, 2026-07-28.
  - ~~Petroleum~~ — done, loaded and tested in Studio, 2026-07-28.
  - ~~BiWeeklyPayroll~~ — done, loaded and tested in Studio, 2026-07-28.
- No other flow reordering needed — `AddBusinessLicenseApp*`'s existing BLA → BusinessLicense/Assessment/AQR chain is otherwise unchanged, just now reading `vars.aqrQuestions` instead of rebuilding it inline at AQR-creation time.

**Confirmed end to end (Jewelry, 2026-07-28)**: updated `transform-bla.dwl`/`transform-assessment-question-response.dwl` Transform Message scripts loaded into Studio, BLA created successfully, `Omni_JSON_Data__c` populated with the expected `AnswerList` JSON.

**Confirmed end to end (Petroleum, 2026-07-28)**: same two-file swap (`transform-bla-petroleum.dwl`/`transform-assessment-question-response-petroleum.dwl`) loaded into Studio and tested working.

BiWeeklyPayroll's equivalent Transform Message updates (`transform-bla-biweeklypayroll.dwl`/`transform-assessment-question-response-biweeklypayroll.dwl`) not yet confirmed loaded.

**Bug found and fixed (Petroleum, 2026-07-28)**: after loading the restructured Transform Messages, trucks stopped appearing in the `PET_Delivery_Vehicles` AQR answer. Root cause: `transform-vehicles-petroleum.dwl`'s `Set Variable: deliveryVehiclesJson` step was still in its pre-restructure location — deep inside `AddBusinessLicenseAppPetroleum`, ahead of the *old* AQR-creation step (section 6's original Flow Structure). Once `transform-aqr-questions-petroleum.dwl` moved earlier (before `AddBusinessLicenseAppPetroleum` runs at all) to read `vars.deliveryVehiclesJson` for that question, the vehicles step hadn't run yet at that point, so the variable was still `null`. **Fixed** by moving the vehicles step to run immediately before `transform-aqr-questions-petroleum.dwl` instead (see section 6's Flow Structure, updated). Confirmed working. **Same risk exists for Jewelry/BiWeeklyPayroll** if either has an upstream "compute once, stash in a var" step that used to run right before the old per-work-unit AQR transform and now needs to run before the new `aqrQuestions` step instead — worth double-checking both, though neither currently has an equivalent (Jewelry's AQR is all-null placeholders, BiWeeklyPayroll's only external input is `vars.row` fields already available at the top of the loop).

---

## 11. `OwnerId` on all Create records (all work units, 2026-08-01/02)
Every pre-create transform's output record now includes `OwnerId: vars.ownerId` as its last field — added to BiWeeklyPayroll first (2026-08-01), then mirrored to Jewelry and Petroleum (2026-08-02). Where `vars.ownerId` itself is set/populated in Studio is not yet documented here.

**Applies to** (all Create-payload transforms across all three work units): Account, Account_Status__c, Assessment, AssessmentQuestionResponse, Business_License_Application__c (BLA), BusinessLicense, Contact (all array items), ContentNote (Petroleum/BiWeeklyPayroll), Invoice__c, InvoiceLine__c, Location (all array items), PartyAddress__c, Payment__c, and the Sent Invoice/InvoiceLine cutover transforms.

**Does not apply to** — confirmed these objects don't have the field:
- `Address__c` (`transform-address.dwl`, `transform-address-biweeklypayroll.dwl`)
- `ContentDocumentLink` (`transform-contentdocumentlink-petroleum.dwl`, `transform-contentdocumentlink-biweeklypayroll.dwl`)

**Open question**: `transform-accountcontactrelation.dwl` (single file shared across all three work units, builds `AccountContactRelation`) was left untouched — not confirmed whether `AccountContactRelation` supports `OwnerId` the same way `Address__c`/`ContentDocumentLink` don't, or whether it was simply missed. Confirm before assuming either way.

Helper/lookup/results-mapping transforms (e.g. `transform-aqr-questions*.dwl`, `transform-*-filter-and-name*.dwl`, `transform-*-lookup*.dwl`, `transform-location-results*.dwl`, `transform-vehicles-combine.dwl`) don't produce Create payloads directly and were left alone.

---

## 12. BLA `LicensePermitNameId` — Update after Business License create (Jewelry and Petroleum only, 2026-08-10)
BLA (`Business_License_Application__c`) needs `LicensePermitNameId` (**standard field, no `__c` suffix** — not a custom field like everything else this project has touched so far) set to the Id of the Business License record created from it, for **Jewelry and Petroleum only — BiWeeklyPayroll is unaffected/unchanged**. Since the License is created *after* the BLA (BLA → BusinessLicense), this can't be set at BLA-create time — it requires a **Salesforce Update** on the already-created BLA once the License's Id is known.

**This is the first Update operation anywhere in this project** — everything before this has been Create or Delete only. The single-item Create Result & Log Pattern's extraction script (`payload.items[0]`, `result.exception`, `result.payload.id`) is assumed to work identically for Update, but this is **not yet empirically confirmed** — same caution this project already applied to Delete, whose response shape turned out to differ slightly from Create's (`id` directly on the item, not nested under `item.payload.id`). Verify Update's actual response shape in Studio (e.g. a `Logger: #[payload]` on a real BLA update) before trusting the extraction script blindly.

**New shared transform**: `transform-bla-license-update.dwl` (one file, reused across Jewelry and Petroleum — the payload is just two Ids, no work-unit-specific logic needed):
```dw
%dw 2.0
output application/java
---
{
    Id: vars.blaId,
    LicensePermitNameId: vars.businessLicenseId
}
```

**Flow change, Jewelry and Petroleum only**: the existing "Salesforce Create Business License" step now also captures its result Id (`sets businessLicenseId`, matching the `; sets <thing>Id` convention already used for `blaId`/`assessmentId`/etc. — previously this step only logged, with no named Id variable). Immediately after, gated on `vars.businessLicenseId != null`:
```
→ Salesforce Create Business License (Records: #[[payload]]) → [Result & Log Pattern →
  logEntries, object: "BusinessLicense"; sets businessLicenseId]
→ Choice
    When #[vars.businessLicenseId != null]:
        → Transform Message (transform-bla-license-update.dwl) → Salesforce Update
          Business License Application (Records: #[[payload]]) → [Result & Log Pattern →
          logEntries, object: "BusinessLicenseApplication (LicensePermitNameId)"]
    Otherwise: (skip — Business License failed, LicensePermitNameId not set)
```
The `logEntries` `object` label is `"BusinessLicenseApplication (LicensePermitNameId)"`, distinct from the original BLA-create log entry's `"BusinessLicenseApplication"`, same disambiguation convention as BiWeeklyPayroll's `"Invoice__c (Sent)"` vs. the AR-driven `"Invoice__c"`.

Placed immediately after Business License creation in both units — before Assessment, though order relative to Assessment/AQR/ContentNote doesn't functionally matter since those depend on `blaId`, not `businessLicenseId`.

**BiWeeklyPayroll explicitly out of scope** — its `AddBusinessLicenseAppBiWeeklyPayroll` Flow Structure (section 7) is unchanged; no `LicensePermitNameId` Update step there.

**Not yet built/tested in Studio.**

---

## 13. `JewelryUpdates` — Post-Load Maintenance Flow (new, 2026-08-24)

**Purpose**: with Jewelry data live in production, delete-and-reload is no longer an acceptable way to fix/backfill already-loaded accounts (unlike earlier in the project, where re-running the full load was the standard fix for any import change). `JewelryUpdates` is a new, separate flow for applying targeted updates to specific already-loaded accounts, designed to support multiple different update types as new needs come up — not just the one (`JewelryUpdatesPaymentNotes`) it launches with.

**Scope mechanism**: unlike the delete/verify flows (sections 1/12-adjacent, jobno-list-in-a-CSV pattern), `JewelryUpdates` reuses the **same `LaborStd.csv`/`LaborAR.csv` file shape** the main load flow already reads — but for a run of this flow, those files are expected to contain **only the rows for the accounts being updated**, pre-scoped externally (e.g. via the same `IsExported`-flag Access mechanism used to scope small test batches, see section 0's `ExportCandidates` note). No jobno filtering happens inside this flow itself.

**Update-type selection**: runtime, not build-time, and dispatched **by name, not by `Choice`** — a separate trigger file, `JewelryUpdatesTrigger.csv`, carries an `updateType` value (single row, one column) that **is the literal name of the sub-flow to call** (e.g. `JewelryUpdatesPaymentNotes`), read once right after `laborArRows` is set. A dynamic `Flow Reference` (`name="#[vars.updateType]"`) invokes it directly — no `Choice`/`When` mapping to keep in sync. Adding a new update type later means adding a new sub-flow named to match whatever value ops will put in the trigger file; nothing in `JewelryUpdates` itself needs to change. Naming convention: prefix every update-type sub-flow `JewelryUpdates<Name>` so the trigger file's value is self-documenting.

**Unknown/misnamed `updateType` risk**: because the flow name is only known at runtime, Mule can't validate it at deploy time — if `vars.updateType` doesn't match any real flow name, the dynamic `Flow Reference` throws at runtime instead of falling through to an `Otherwise` branch. Wrap it in a `Try`/`On Error Continue` (same convention already used elsewhere in this project for genuine pre-Salesforce failures) and log the caught error as `"Skipped - Unknown updateType"` rather than letting the whole run fail. Unlike the per-row `blaId`/`matchingArRows` lookup (which now lives inside each update-type sub-flow's own `For Each` over `vars.laborStdRows` — see `JewelryUpdatesPaymentNotes` below), this is the one piece of dispatch logic that stays in the main flow.

### Trigger — `JewelryUpdatesTrigger.csv`
Same `On New or Updated File` convention as the rest of this project: Directory `C:\data\`, File Name Pattern `JewelryUpdatesTrigger.csv`, Min Size `1`, polling interval `10` seconds. Content matters here (unlike `LoadReadyFlag.csv`'s sentinel-only role) — one row, one column, `updateType`, whose value must be the **exact name of the sub-flow to invoke** (e.g. `JewelryUpdatesPaymentNotes`).

### Flow Structure (`JewelryUpdates`)
```
On New or Updated File (C:\data\, JewelryUpdatesTrigger.csv)
  → Logger: "JewelryUpdates process starting"
  → File Read: C:\data\JewelryUpdatesTrigger.csv
  → Transform Message (parse CSV) → Set Variable: updateType = #[payload[0].updateType]
  → File Read: C:\data\LaborStd.csv
  → Transform Message (transform1-filter-and-name.dwl — reused as-is)
  → Set Variable: laborStdRows = payload
  → File Read: C:\data\LaborAR.csv
  → Transform Message (transform-ar-filter-and-name.dwl — reused as-is)
  → Set Variable: laborArRows = payload
  → Try
      → Flow Reference: #[vars.updateType]   (dynamic — Name field set to this expression, not a literal)
     On Error Continue (Any):
      → Set Variable: logEntries = (vars.logEntries default []) ++ [{
            jobno: null, object: "JewelryUpdates", status: "Skipped - Unknown updateType",
            salesforce_id: null, error_code: null,
            error_message: "updateType: " ++ (vars.updateType default "") ++ " - " ++ (error.description default "")
        }]
  → Choice
      When #[sizeOf(vars.logEntries default []) > 0]:
          → Set Variable: logFilename = #["C:\data\jewelry_updates_log_" ++ (now() as String {format: 'yyyyMMdd_HHmm'}) ++ ".csv"]
          → File Write: #[vars.logFilename] (same quoteValues=true multi-line-script pattern as delete_log.csv)
      Otherwise: (skip — nothing to report)
```
The per-row `blaId`/`accountId`/`matchingArRows` lookup that used to sit here, above the update-type dispatch, has moved **into** `JewelryUpdatesPaymentNotes` (and into any future update-type sub-flow) — see below. The "unknown updateType" case is now a single run-level log entry (`jobno: null`) rather than one per `LaborStd` row, caught by the `Try`/`On Error Continue` around the dynamic `Flow Reference` rather than a `Choice` `Otherwise`.

### `JewelryUpdatesPaymentNotes` sub-flow
Reads `vars.laborStdRows`/`vars.laborArRows` (set by the main flow before dispatch) and owns its own `For Each` over `vars.laborStdRows` — the per-row `jobno` → `BusinessLicense` → `blaId`/`accountId` lookup and `matchingArRows` scoping now live here, not in the main flow. Queries `Payment__c` directly on `BusinessLicenseApplication__c = :blaId` (no `Invoice__c` hop — `Payment__c.BusinessLicenseApplication__c` is already set directly at Create time, see `transform-payment.dwl`), matches each result against `vars.matchingArRows` via the same `pymt_type`/reference-number discriminator logic as the load flow, and updates `Payment__c.Notes__c` on an exact single match.

**Note content, confirmed 2026-08-24** — five `LaborAR.csv` fields: `deposit_voucher`, `deposit_date`, `budget_acc1`, `budget_acc2`, `remarks`.

New transforms:
- **`transform-payment-note-match.dwl`** — resolves the reference-number column from `Payment_Method__c` (`"Check"`→`check_no`, `"Cash"`→`cash_recpt_no`, `"Money Order"`→`mo_ord_no`, same discriminator as section 3's `pymt_type` table), decimal-strips it (`stripDecimal`, same pattern as `padZip` elsewhere), and filters `vars.matchingArRows` to rows matching both that reference number and `deposit_date` (parsed `M/d/yyyy`, compared against `PaymentDate__c`). Returns `{ matchCount, matchedRow }` rather than just a matched-row-or-null — `matchedRow` is only non-null when `matchCount == 1`, but the count itself lets the caller's log distinguish "no match" (0) from "ambiguous" (>1) instead of collapsing both into the same message. **`PaymentDate__c`'s exact type as returned by the Salesforce connector (native `Date` vs. an ISO string needing coercion) is not yet confirmed against a real query response in Studio** — the `as Date` coercion is written defensively but untested.
- **`transform-payment-note-update.dwl`** — builds `{ Id: vars.payment.Id, Notes__c: <five fields, labeled and semicolon-joined> }` for the Update.

```
For Each (Collection: #[vars.laborStdRows])
    → Set Variable: row = payload
    → Set Variable: matchingArRows = #[vars.laborArRows filter (r) -> r.jobno == vars.row.jobno]
    → Set Variable: jobno = #[(vars.row.jobno default "") replace "'" with "\\'"]
    → Salesforce Query: SELECT Id, AccountId, Business_License_Application__c FROM BusinessLicense
        WHERE Name = ':jobno' (Parameters: #[{jobno: vars.jobno}])
    → Choice
        When #[sizeOf(payload default []) > 0]:
            → Set Variable: accountId = #[payload[0].AccountId]
            → Set Variable: blaId = #[payload[0].Business_License_Application__c]
            → Salesforce Query: SELECT Id, Payment_Method__c, ReferenceNumber__c, PaymentDate__c
                FROM Payment__c WHERE BusinessLicenseApplication__c = ':blaId'
                (Parameters: #[{blaId: vars.blaId}])
            → For Each (Collection: #[payload])
                → Set Variable: payment = payload
                → Transform Message (transform-payment-note-match.dwl)
                → Set Variable: matchResult = payload
                → Choice
                    When #[vars.matchResult.matchedRow != null]:
                        → Set Variable: matchedArRow = #[vars.matchResult.matchedRow]
                        → Transform Message (transform-payment-note-update.dwl)
                        → Salesforce Update Payment__c (Records: #[[payload]])
                        → [Result & Log Pattern → logEntries, object: "Payment__c (Notes)"]
                    Otherwise:
                        → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                              jobno: vars.jobno, object: "Payment__c (Notes)", status: "Skipped - No Match",
                              salesforce_id: vars.payment.Id, error_code: null,
                              error_message: "AR row match count: " ++ (vars.matchResult.matchCount as String)
                          }]
        Otherwise:
            → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                  jobno: vars.jobno, object: "BusinessLicense", status: "Not Found",
                  salesforce_id: null, error_code: null,
                  error_message: "No BusinessLicense found with this Name"
              }]
```

**Production-safety notes, before this ever runs against real data**:
1. **Unconditional overwrite** — `Notes__c` is always set from the matched AR row's five fields; Jewelry's `Payment__c` has never populated this field before (unlike Petroleum's, which sets it to bank info), but if any production record already has a manually-entered note, this would clobber it. Worth a `SELECT Id FROM Payment__c WHERE Notes__c != null` check on the target BLAs before running, first time.
2. **Second Update operation on this project** (after section 12's BLA `LicensePermitNameId`) — same caution applies: verify the Update response shape empirically (`Logger: #[payload]`) before trusting the Result & Log Pattern's extraction script.
3. **Ambiguous-match risk** — if two AR rows for the same jobno share the same `pymt_type`, reference number, and `deposit_date`, `matchCount` will be `2`+ and the payment is skipped (logged, not guessed at) rather than risking a wrong note.

**Not yet built/tested in Studio.**

---

## 14. Next Work Unit: Elevator (In Progress) — Import Layer Only So Far

Fourth work unit, after Jewelry/Petroleum/BiWeeklyPayroll. Source data (Rhode Island DLT elevator registration/licensing/inspection/payment records) is structurally similar to Petroleum in shape (Current/Historical `.unl` pairs, positional columns, no header) but considerably larger — **15 raw source tables** instead of 2-4. Scope so far is deliberately narrow: **only the `.unl` → `.csv` import layer** (get raw files into a shape Access can import), not yet the Salesforce object mapping — that's explicitly deferred, see Open Items below.

### Source tables (confirmed 2026-08-24)
15 raw tables collapse into **6 entities**, each combining into one Access table via a `SourceFileType` column, plus one standalone lookup table with no historical counterpart:

| Entity | Current source | Historical source(s) | `SourceFileType` values |
|---|---|---|---|
| `company` (elevator owners — individuals, healthcare facilities, hotels, universities; ~3,700 owners) | `company.unl` | `hi_company.unl`, `hi_company_pr.unl` | `Current` / `Historical` / `Private` |
| `elevator` (uniquely identifies each elevator — install location, inspection dates, certificate number, technical specs) | `elevator.unl` | `his_elev.unl`, `hi_elevator_pr.unl` | `Current` / `Historical` / `Private` |
| `comp_lic` (installer/maintenance companies registered with DLT) | `comp_lic.unl` | `hi_comp_lic.unl` | `Current` / `Historical` |
| `license` (individual mechanic licenses, license type `"M"`) | `license.unl` | `hi_license.unl` | `Current` / `Historical` |
| `payments` (invoices + payments received against them) | `payments.unl` | `hi_payments.unl` | `Current` / `Historical` |
| `violation` (inspection violations, delinquent-renewal tracking) | `violation.unl` | `hist_viol.unl` | `Current` / `Historical` |
| `classification` (elevator classification codes/descriptions — lookup table, 2 columns/10 rows) | `classification.unl` | none | n/a — no `SourceFileType` |

**`company`/`elevator`'s three-way split, confirmed 2026-08-24**: unlike the other four entities' simple Current/Historical pair, these two each have their historical data pre-split by a **"private"** flag into two separate source tables (meaning of "private" itself not yet confirmed/needed for this import-layer scope — deferred, see Open Items). Confirmed the split applies **only to historical data** — `company.unl`/`elevator.unl` (Current) remain single, unsplit source files. Confirmed both `company`'s and `elevator`'s Historical/Private source files share the **exact same column layout** as their Current counterpart (not a different shape), so one shared parse/rename transform per entity covers all three source files, same as the other four entities' two.

**File format**: pipe-delimited `.unl`, no header row, positional columns — confirmed 2026-08-24, same as every other work unit on this project.

### Confirmed column lists (2026-08-24)

**`company`** (14 columns): `recnumb, predacc, acc, name, respparty, add1, add2, city, state, zip, batchid, phone, fax, email`

**`elevator`** (72 columns): `serial_no, recnumb, co_license_no, device_active, building, name, add1, add2, city, last_insp_date, insp_date_due, next_insp_date, insp_by, certif_date, certif_num, safetest_date, classification, unit_no, location, bill_and_issue, bill_and_hold, no_chg_and_issue, no_chg_and_hold, manuf_by, carry_capacity, year_made, mach_type, control_type, car_safety_dev, loc_safety_dev, typ_safety_dev, overspeed_gov, trip_at, car_speed, current_acdc, no_cables, hoist_size, cwt_size, gov_size, form_of_drive, height, pit_depth, no_entrances, landing_gate, guid_rail_matl, interlocks, fire_rated, accessibility, out_of_service, oos_date, viol_letter, letter_date, rule_numbers, safety_test, under_repair, non_use, modernize, certif_held, broken_rope, dormant, batchid, three_year, five_year, safedate, permit_type, reinsp_date, reinsp_by, date_15days, final_date, install_code, alteration_date, permit_date`
— **`oos_date` note**: the raw source label for this column reads like two words ("oos_date date"); confirmed 2026-08-24 this is genuinely one column, persisted here under the simplified name `oos_date`.

**`comp_lic`** (30 columns): `license_category, license_type, license_ai, co_license_no, expire_date, recnumb, name, add1, add2, city, state, zip, date_first_issued, fee, invoice_no, date_paid, next_page, warning_date_1, reason_1, warning_date_2, reason_2, warning_date_3, reason_3, suspend_date, reason_suspend, phone, status, date_entered, comment, batchid`
— confirmed **no** `recnum` field (only `recnumb`) — a real difference from `license` below, not an omission.

**`license`** (33 columns): `license_category, license_type, license_ai, license_no, lic_name, lic_add1, lic_add2, lic_city, lic_state, lic_zip, expire_date, ssno, recnum, recnumb, employed_by, co_license_no, date_first_issued, fee, invoice_no, date_paid, next_page, warning_date_1, reason_1, warning_date_2, reason_2, warning_date_3, reason_3, suspend_date, reason_suspend, status, date_entered, comment, batchid`
— confirmed **both** `recnum` and `recnumb` exist as distinct columns here.

**`payments`** (62 columns): `recnumb, predacc, acc, bill_or_pay, hold_certif, invoice_no, invoice_date, location, insp_date, amt_billed, prev_billed, not_billed, no_charge, other, state_or_insur, certif_begin, certif_end, miscellaneous, s_ins_fee_pas_hyd, s_ins_fee_frt_hyd, s_insp_fee_escal, s_ins_fee_mvgwalk, s_insp_fee_dumb, s_insp_fee_vwcl, s_ins_fee_elevet, recip_convey, s_ins_fee_iwcl, s_ins_fee_matllift, reinsp_elev, reinsp_other, delq_pymt, dup_certif, insp_exam_renew, comp_lic_renew, mech_lic_renew, appr_lic_renew, new_install, fines, misc_bill_amt, i_ins_fee_pas_hyd, i_ins_fee_pas_cab, i_ins_fee_frt_hyd, i_ins_fee_frt_cab, i_insp_fee_escal, i_insp_fee_dumb, i_insp_fee_vwcl, i_ins_fee_elevet, paidp, payrecdate, amtreceived, receivedby, credit_card, check_no, moneyord_no, cashrecpt_no, deposit_voucher, deposit_date, batchid, overtime_hrs, s_ins_fee_strlift, delinquent, ltr_printed_date`

**`violation`** (42 columns): `recnumb, unit_no, batchid, owc_ltr1_date, owc_ltr2_date, owc_ltr3_date, shutdown_ltr_date, first_ltr_date, reas_time_no, first_15day_flg, viol_abtmnt_date, full_compl_date, comments, data_entry_date, updated_last, first_hear_status, first_hear_date, sec_ltr_date, penalty_date, sec_15day_flg, sec_hear_status, sec_hear_date, third_ltr_date, cert_revo_date, third_15day_flg, third_hear_status, third_hear_date, fine_amt_pd, date_fine_pd, viol_status, owc_ltr_printed, day_31_viol, day_46_viol, day_91_viol, viol_shutdown, day_31_owc, day_46_owc, day_91_owc, owc_shutdown, hearing_date, shutdown_date, abate_date`

**`classification`** (2 columns, lookup table, no historical pair): `elev_class, elev_desc`. Confirmed values, 13 rows (not the originally estimated 10): `A`=Wind Turbine, `D`=Dumbwaiter, `E`=Escalator, `F`=Freight, `H`=Personal Hoist, `I`=IPL, `L`=LULA, `M`=Material Lift, `P`=Passenger, `S`=Stairlift, `T`=Private Elevette, `V`=VPL, `W`=MVWK.

### Import transforms built (2026-08-24)
Thirteen new files — one parse/rename + one combine-export per entity for the six Current/Historical(/Private) entities, mirroring the `ImportSourceData`/`transform-laborstd-raw-name.dwl` + `transform-laborstd-combine-export.dwl` pattern already established for Jewelry (extended to a 3-way concat for `company`/`elevator`), plus one single self-contained transform for `classification` (no historical pair, nothing to combine, so no separate combine-export step — reads raw `.unl` and writes the final CSV in one step):

| Entity | Parse/rename transform | Combine-export transform |
|---|---|---|
| `company` | `transform-company-raw-name.dwl` | `transform-company-combine-export.dwl` |
| `elevator` | `transform-elevator-raw-name.dwl` | `transform-elevator-combine-export.dwl` |
| `comp_lic` | `transform-comp-lic-raw-name.dwl` (Current only — see `hi_comp_lic.unl` exception below) + `transform-comp-lic-historical-raw-name.dwl` (Historical only) | `transform-comp-lic-combine-export.dwl` |
| `license` | `transform-elevator-license-raw-name.dwl` (Current only — see `hi_license.unl` exception below) + `transform-elevator-license-historical-raw-name.dwl` (Historical only) | `transform-elevator-license-combine-export.dwl` |
| `payments` | `transform-elevator-payments-raw-name.dwl` | `transform-elevator-payments-combine-export.dwl` |
| `violation` | `transform-violation-raw-name.dwl` | `transform-violation-combine-export.dwl` |
| `classification` | `transform-elevator-classification-raw-name.dwl` (self-contained, writes CSV directly) | n/a |

**Naming note (confirmed 2026-08-24)**: `license`/`payments`/`classification`'s transforms are prefixed `transform-elevator-*` (not the bare `transform-license-*`/`transform-payments-*`/`transform-classification-*` the other three would-otherwise-collide entities suggest) specifically to avoid collision/confusion with this project's existing `license`-adjacent terminology (`vars.licenseTypeId`, BusinessLicense/RegulatoryAuthorization) and the existing singular `transform-payment.dwl`/`transform-payment-petroleum.dwl` (Jewelry/Petroleum's `Payment__c` create transforms) — these Elevator tables are unrelated objects that happen to share a name. User confirmed this naming convention should be kept.

**Each parse/rename transform**:
- Reads the raw pipe-delimited `.unl` (`quoteChar="\u0000"`, disabling quote interpretation — same fix as the truck imports, section 6).
- Trims every field (`trim(v default "")`, applied uniformly before column mapping) — same defensive default established for truck imports, 2026-08-17.
- Maps values positionally onto the confirmed column list via the same `pluck`/`reduce` pattern as `transform-laborstd-raw-name.dwl`/`transform-trucks-raw-name.dwl`.
- Appends `SourceFileType` from `vars.sourceFileType` (set to `"Current"`/`"Historical"`/`"Private"` before each call — same convention as `transform-laborstd-raw-name.dwl`, extended to three values for `company`/`elevator`).

**Each combine-export transform** concatenates the parsed row-sets (2-way for four entities, 3-way for `company`/`elevator`) and writes `output application/csv header=true, quoteValues=true` — note this uses `header=true`/`quoteValues=true` from the start (unlike the original `transform-laborstd-combine-export.dwl`, written before those were established as necessary fixes) since both are now known-needed, not something to retrofit later.

**`hi_elevator_pr.unl` schema exception, confirmed 2026-08-25, fixed 2026-08-26**: unlike `company`'s Historical/Private pair (which share their Current file's exact layout), `elevator`'s Private source file has **70 columns, not 72** — missing `device_active` (originally column 4) and `insp_date_due` (originally column 11) that `elevator.unl`/`his_elev.unl` both have. Gets its own dedicated transform, `transform-elevator-pr-raw-name.dwl` (not a shared `transform-elevator-raw-name.dwl` call), consistent with this project's "one `.dwl` file per distinct schema" convention.

An initial version appended `device_active`/`insp_date_due` as extra keys at the *end* of the row object (mirroring how `SourceFileType` is appended) — this seemed reasonable on the assumption that DataWeave's `application/csv` writer aligns output columns by key **name** across rows, regardless of each row's key insertion order. **That assumption was wrong**: once combined with Current/Historical rows in `transform-elevator-combine-export.dwl`, Private rows' values came out shifted/misaligned in the written CSV. The writer is evidently sensitive to per-row key **order**, not just the key set. Fixed by rewriting `transform-elevator-pr-raw-name.dwl` to build each row object field-by-field, placing `device_active`/`insp_date_due` as `null` at their *original* positions (4 and 11) so every row — Current, Historical, and Private alike — has an identical key order. **General lesson**: when rows with different native schemas are combined into one CSV output in this project, matching key *order* matters, not just key *names* — don't assume the writer will reconcile differing orders.

**`hi_comp_lic.unl` schema exception, confirmed 2026-08-26 — same class of bug**: `comp_lic`'s Historical source file has **29 columns, not 30** — missing `license_ai` (originally column 3). Previously `transform-comp-lic-raw-name.dwl` was shared by both `comp_lic.unl` (Current) and `hi_comp_lic.unl` (Historical); it's now Current-only, and Historical gets its own dedicated `transform-comp-lic-historical-raw-name.dwl`, built field-by-field with `license_ai: null` at its original position (3) — same fix shape as `transform-elevator-pr-raw-name.dwl` above, applying the same corrected key-order lesson.

**`hi_license.unl` schema exception, confirmed 2026-08-26 — same bug again**: `license`'s Historical source file also has **32 columns, not 33** — also missing `license_ai` (originally column 3), same as `hi_comp_lic.unl`. Split the same way: `transform-elevator-license-raw-name.dwl` is now Current-only, and `transform-elevator-license-historical-raw-name.dwl` handles Historical with `license_ai: null` at position 3.

**Checked and confirmed fine, 2026-08-26**: `hi_payments.unl` and `hist_viol.unl` (Historical files for `payments`/`violation`) match their Current counterparts' column counts — no `license_ai`-style gap on those two. So the pattern is specifically a `license_ai` gap on the two tables that have that column (`comp_lic`, `license`), not a general Historical-vs-Current risk across every entity.

**No decimal-artifact stripping applied yet** — unlike the truck imports (`licenseno`/`year<N>` confirmed `.0`-suffixed) or Jewelry/Petroleum's `padZip`/`fixFein`, none of these 15 Elevator tables have been confirmed to hit the Access-exported-numeric-column `.0` artifact on any specific field. Given how many fields here plausibly look Access-numeric (`recnumb`, `invoice_no`, various fee/amount columns), this is flagged as a real risk to watch for once real data is tested — not preemptively coded around, since guessing which fields need it risks corrupting a field that legitimately contains a period (matches this project's established pattern of discovering these issues empirically rather than guessing).

### `ImportSourceDataElevator` — Studio Flow Structure + Audit Logging (designed 2026-08-24, not yet built in Studio)

**Trigger** — proposed `ElevatorSourceDataReadyFlag.csv` (adjust if a different name is wanted), same convention as `SourceDataReadyFlag.csv`/`LoadReadyFlagPetroleum.csv`: Directory `C:\data\`, Min Size `1`, polling interval `10` seconds, created only once all 15 raw `.unl` files are in place.

**File Read parsing — corrected 2026-08-25**: originally each raw-name transform (and `transform-elevator-column-count-check.dwl`) declared its own `input payload application/csv separator="|", quoteChar="\u0000"` directive, matching the truck-import pattern. **This failed in Studio** — the very first real run threw `You called the function 'map' with these arguments: 1: Binary (...) ... But it expects arguments of these types: 1: Array`, meaning `payload` was still raw `Binary` by the time the script tried to `map` over it; the inline `input` directive did not coerce it. Fixed by moving parsing to the **File Read component itself**, matching `ImportSourceDataPetroleum`'s already-proven pattern: on the File Read operation's **MIME Type tab**, set MIME Type `application/csv` with parameters `quote` = (NUL character), `separator` = `|`, `header` = `false`. With parsing happening at the File Read step, `payload` is already a parsed array by the time any Transform Message runs — so **no transform in this flow needs its own `input` directive at all**. All 8 affected `.dwl` files (`transform-company-raw-name.dwl`, `transform-elevator-raw-name.dwl`, `transform-comp-lic-raw-name.dwl`, `transform-elevator-license-raw-name.dwl`, `transform-elevator-payments-raw-name.dwl`, `transform-violation-raw-name.dwl`, `transform-elevator-classification-raw-name.dwl`, `transform-elevator-column-count-check.dwl`) had this directive removed.

**File paths — corrected 2026-08-25**: the raw `.unl` files live under an `Elevator\` subfolder relative to the `FileConfigSourceData` connector's configured working directory (confirmed via the actual File Read component: Path = `Elevator\company.unl`), **not** directly in `C:\data\` as originally documented below — the Flow Structure examples below still show `C:\data\...` paths for the output CSV writes/reads and the audit log, since those haven't been confirmed either way yet; only the `.unl` **source read** paths are confirmed to need the `Elevator\` prefix. Flag/fix if the CSV outputs also belong under that subfolder.

**Two new shared transforms** (reused across every entity/file, not per-entity):
- **`transform-elevator-column-count-check.dwl`** — called directly on the (already File-Read-parsed) payload, *before* the entity's raw-name transform runs. Parameterized via `vars.expectedColCount` (set before each call). Returns `{ totalRows, expectedColCount, mismatchCount, mismatches: [{rowIndex, actualCount}] }` — flags any row whose raw field count doesn't match the confirmed schema, since neither a too-short nor too-long row throws on its own (a short row leaves trailing renamed fields `null`; a long row silently drops the extras).
- **`transform-elevator-drop-blank-rows.dwl`** — runs on the renamed row objects, right after each raw-name transform. A row counts as blank if every field except `SourceFileType` is empty after trim. Returns `{ keptRows, sourceCount, keptCount, droppedCount }`. Confirmed 2026-08-24: blank rows get **dropped**, with the count logged — not silently passed through, and not silently discarded without a trace either.

**Audit log shape** (distinct from the Result & Log Pattern's `logEntries` used everywhere else — this never touches Salesforce, it's purely pre-Access):
```
{ entity, file, check, expected, actual, status: "OK"/"Info"/"Error", message }
```
Written once at the end to `C:\data\elevator_import_audit_<yyyyMMdd_HHmm>.csv` (`quoteValues=true`, same convention as `delete_log.csv`).

**Checks performed per file**: `ColumnCount` (pre-rename), `RowCount` (source count / blank-dropped count / kept count, post-blank-filter). **Checks performed per entity, after all its files are read**: `SourceFileTypeDistribution` (`company`/`elevator` only — logs the per-`SourceFileType` counts and their sum) and `WrittenRowCount` (all entities — after writing the final CSV, **reads it back** and confirms its row count matches the expected combined total; this is a genuinely independent check, not just re-deriving the same arithmetic the write step already did, since it would catch a bug in the combine-export transform itself, e.g. a wrong variable referenced). Each `File Read` is wrapped in `Try`/`On Error Continue` so a missing source file produces a clear `FileRead` audit entry instead of crashing the whole run partway through.

**Column-count check must be wired as a `Set Variable`, not a `Transform Message` — corrected 2026-08-25**: originally documented (and initially built) as a `Transform Message` step calling `transform-elevator-column-count-check.dwl`, immediately followed by `Set Variable: colCheckResult = payload`. **This is wrong and fails in Studio** — a `Transform Message` *replaces* `payload` with its own output; the follow-up `Set Variable` captures that result into `colCheckResult`, but does nothing to restore the original parsed rows. The very next step in the chain (the raw-name transform) then receives the *column-count-check's own result object* as its input instead of the actual file rows, and throws `You called the function 'map' with these arguments: 1: Object (...) ... but it expects Array`. Fixed by making `transform-elevator-column-count-check.dwl`'s content the **Value expression of the `Set Variable: colCheckResult` step directly** (referencing `payload` inline, same as every `logEntries`-append `Set Variable` elsewhere in this project) — a `Set Variable`'s value expression reads `payload` without ever replacing it, so the original parsed rows survive untouched for the raw-name transform right after. The `.dwl` file itself is unchanged and still the source of truth for the check's logic; only *how it gets wired into Studio* changed (paste its content into the `Set Variable`'s expression editor, not add it as a separate Transform Message component).

**One sub-flow per entity, `expectedColCount` derived from a column list — refactored 2026-08-25**: originally each entity's `Try` block(s) set `vars.expectedColCount` to a bare literal (`14`, `72`, `30`, ...). Changed so the column count is never hardcoded anywhere: each entity gets its own sub-flow (e.g. `AddCompanyFiles` — exact names not yet finalized, adjust as built) that, **before its first `Try` block**, defines the full column list as `vars.expectedCols` and derives `vars.expectedColCount = sizeOf(vars.expectedCols)`. Every `Try` block inside that sub-flow then references `vars.expectedColCount`, never a literal number — if the schema ever changes, only the one `expectedCols` list needs updating, not a scattered count. The main flow becomes a simple sequence of `Flow Reference` calls, one per entity, followed by the single end-of-run audit log write (sub-flows called via `Flow Reference` share the caller's `vars` scope, so `auditEntries` keeps accumulating across all seven without any extra wiring):
```
Flow: ImportSourceDataElevator
On New or Updated File (C:\data\, ElevatorSourceDataReadyFlag.csv)
  → Logger: "ImportSourceDataElevator process starting"
  → Flow Reference: AddCompanyFiles
  → Flow Reference: AddElevatorFiles
  → Flow Reference: AddCompLicFiles
  → Flow Reference: AddLicenseFiles
  → Flow Reference: AddPaymentsFiles
  → Flow Reference: AddViolationFiles
  → Flow Reference: AddClassificationFile
  → Set Variable: logFilename = #["C:\data\elevator_import_audit_" ++ (now() as String {format: 'yyyyMMdd_HHmm'}) ++ ".csv"]
  → File Write: #[vars.logFilename] (vars.auditEntries as CSV, quoteValues=true)
```

**Fully worked example — `AddCompanyFiles` sub-flow (`company`, 3-way: Current/Historical/Private)**:
```
Sub-flow: AddCompanyFiles
  → Set Variable: expectedCols = #[[
        "recnumb", "predacc", "acc", "name", "respparty", "add1", "add2", "city", "state", "zip",
        "batchid", "phone", "fax", "email"
    ]]
  → Set Variable: expectedColCount = #[sizeOf(vars.expectedCols)]

  → Try
      File Read (Connector config: FileConfigSourceData; Path: Elevator\company.unl;
          MIME Type tab: MIME Type application/csv, Parameters quote=(NUL), separator=|,
          header=false — this is what actually parses the raw .unl into an array; no
          DataWeave input directive needed on any transform downstream, see note above)
      → Set Variable: colCheckResult (Value = full transform-elevator-column-count-check.dwl
          script, reading payload directly — see "Column-count check must be a Set Variable,
          not a Transform Message" note above; a Transform Message here would replace payload
          with the check's own result object, corrupting the raw-name transform's input right
          after it)
      → Set Variable: auditEntries = (vars.auditEntries default []) ++ [{
            entity: "company", file: "company.unl", check: "ColumnCount",
            expected: vars.expectedColCount, actual: null,
            status: if (vars.colCheckResult.mismatchCount == 0) "OK" else "Error",
            message: if (vars.colCheckResult.mismatchCount == 0)
                "All " ++ (vars.colCheckResult.totalRows as String) ++ " rows have "
                    ++ (vars.expectedColCount as String) ++ " columns"
              else (vars.colCheckResult.mismatchCount as String) ++ " of "
                ++ (vars.colCheckResult.totalRows as String) ++ " rows have wrong column count"
        }]
      → Set Variable: sourceFileType = "Current"
      → Transform Message (transform-company-raw-name.dwl)
      → Transform Message (transform-elevator-drop-blank-rows.dwl)
      → Set Variable: blankCheckResult = payload
      → Set Variable: auditEntries = (vars.auditEntries default []) ++ [{
            entity: "company", file: "company.unl", check: "RowCount", expected: null,
            actual: vars.blankCheckResult.keptCount, status: "Info",
            message: "Source rows: " ++ (vars.blankCheckResult.sourceCount as String)
                ++ ", Blank rows dropped: " ++ (vars.blankCheckResult.droppedCount as String)
                ++ ", Kept: " ++ (vars.blankCheckResult.keptCount as String)
        }]
      → Set Variable: currentCompanyRows = #[vars.blankCheckResult.keptRows]
    On Error Continue
      → Set Variable: auditEntries = (vars.auditEntries default []) ++ [{
            entity: "company", file: "company.unl", check: "FileRead", expected: null, actual: null,
            status: "Error", message: "File read failed: " ++ error.description
        }]
      → Set Variable: currentCompanyRows = []

  → Try (same shape as above, reusing the same vars.expectedColCount) — File Read: hi_company.unl,
      sourceFileType = "Historical" → historicalCompanyRows
  → Try (same shape as above, reusing the same vars.expectedColCount) — File Read: hi_company_pr.unl,
      sourceFileType = "Private" → privateCompanyRows

  → Set Variable: auditEntries = (vars.auditEntries default []) ++ [{
        entity: "company", file: "ALL", check: "SourceFileTypeDistribution",
        expected: null, actual: null, status: "Info",
        message: "Current: " ++ (sizeOf(vars.currentCompanyRows) as String)
            ++ ", Historical: " ++ (sizeOf(vars.historicalCompanyRows) as String)
            ++ ", Private: " ++ (sizeOf(vars.privateCompanyRows) as String)
            ++ ", Combined total: " ++ ((sizeOf(vars.currentCompanyRows) + sizeOf(vars.historicalCompanyRows)
                + sizeOf(vars.privateCompanyRows)) as String)
    }]

  → Transform Message (transform-company-combine-export.dwl)
  → File Write (Path: C:\data\company.csv)
  → File Read (Path: C:\data\company.csv)
  → Transform Message (parse CSV, header:true — read back what was actually written)
  → Set Variable: auditEntries = (vars.auditEntries default []) ++ [{
        entity: "company", file: "company.csv", check: "WrittenRowCount",
        expected: sizeOf(vars.currentCompanyRows) + sizeOf(vars.historicalCompanyRows) + sizeOf(vars.privateCompanyRows),
        actual: sizeOf(payload),
        status: if (sizeOf(payload) == (sizeOf(vars.currentCompanyRows) + sizeOf(vars.historicalCompanyRows)
            + sizeOf(vars.privateCompanyRows))) "OK" else "Error",
        message: "Confirms company.csv row count matches the combined source total"
    }]
```

**Fully worked example — `AddCompLicFiles` sub-flow (`comp_lic`, 2-way: Current/Historical)** — identical shape, just two `Try` blocks instead of three and no `SourceFileTypeDistribution` check (that's only meaningful for the two 3-way entities):
```
Sub-flow: AddCompLicFiles
  → Set Variable: expectedCols = #[[
        "license_category", "license_type", "license_ai", "co_license_no", "expire_date", "recnumb",
        "name", "add1", "add2", "city", "state", "zip",
        "date_first_issued", "fee", "invoice_no", "date_paid", "next_page", "warning_date_1",
        "reason_1", "warning_date_2", "reason_2", "warning_date_3", "reason_3", "suspend_date",
        "reason_suspend", "phone", "status", "date_entered", "comment", "batchid"
    ]]
  → Set Variable: expectedColCount = #[sizeOf(vars.expectedCols)]

  → Try — File Read: comp_lic.unl, sourceFileType = "Current",
      transform-comp-lic-raw-name.dwl → currentCompLicRows (same ColumnCount/RowCount/FileRead
      audit steps as company's Current block above, reusing vars.expectedColCount)
  → Try — File Read: hi_comp_lic.unl, sourceFileType = "Historical",
      transform-comp-lic-historical-raw-name.dwl → historicalCompLicRows
  → Transform Message (transform-comp-lic-combine-export.dwl)
  → File Write: C:\data\comp_lic.csv
  → File Read: C:\data\comp_lic.csv → parse → WrittenRowCount check (expected =
      sizeOf(currentCompLicRows) + sizeOf(historicalCompLicRows))
```

**`hi_comp_lic.unl` (Historical) is the one exception to "same transform, different `sourceFileType`" here too**: its `Try` block calls `transform-comp-lic-historical-raw-name.dwl`, not `transform-comp-lic-raw-name.dwl`, and its column-count check needs its own 29-column `expectedCols`/`expectedColCount` (no `license_ai`) rather than reusing the Current block's 30-column one — see the `hi_comp_lic.unl` schema exception note above.

**Remaining entities — same two sub-flow shapes, different files/columns/variable names.** Column lists are exactly as given in "Confirmed column lists" above — just wrap each in its own sub-flow's `Set Variable: expectedCols` the same way as `company`/`comp_lic` above, no counts hardcoded anywhere:

| Entity | Sub-flow name | Shape | Source files | Row-variable names |
|---|---|---|---|---|
| `elevator` | `AddElevatorFiles` | 3-way (same as `company`) | `elevator.unl` / `his_elev.unl` / `hi_elevator_pr.unl` | `currentElevatorRows` / `historicalElevatorRows` / `privateElevatorRows` |
| `license` | `AddLicenseFiles` | 2-way (same as `comp_lic`) — **Historical `Try` uses `transform-elevator-license-historical-raw-name.dwl` + its own 32-col `expectedCols`, not the Current transform**, per the `hi_license.unl` exception above | `license.unl` / `hi_license.unl` | `currentLicenseRows` / `historicalLicenseRows` |
| `payments` | `AddPaymentsFiles` | 2-way | `payments.unl` / `hi_payments.unl` | `currentPaymentsRows` / `historicalPaymentsRows` |
| `violation` | `AddViolationFiles` | 2-way | `violation.unl` / `hist_viol.unl` | `currentViolationRows` / `historicalViolationRows` |

Sub-flow names above are suggestions matching this project's `Add<Entity>*` convention — adjust to whatever's actually built.

**`AddElevatorFiles`'s Private `Try` block is the one exception to the "same transform, different `sourceFileType`" pattern**: its Current/Historical branches call `transform-elevator-raw-name.dwl` (72-column `vars.expectedCols`), but its Private branch must call `transform-elevator-pr-raw-name.dwl` instead, with its own 70-column `vars.expectedCols` (no `device_active`/`insp_date_due`) for the column-count check — see the `hi_elevator_pr.unl` schema exception note above for why a shared transform doesn't work here.

**`AddClassificationFile` sub-flow (`classification`)** — simplest case, single file, no `Try`-block repetition/`SourceFileType`/blank-row-drop needed at all (its transform, `transform-elevator-classification-raw-name.dwl`, goes straight from raw `.unl` to final CSV in one step, per its own design above):
```
Sub-flow: AddClassificationFile
  → Set Variable: expectedCols = #[["elev_class", "elev_desc"]]
  → Set Variable: expectedColCount = #[sizeOf(vars.expectedCols)]

  → Try
      File Read: classification.unl
      → Set Variable: colCheckResult (Value = transform-elevator-column-count-check.dwl script,
          reusing vars.expectedColCount — Set Variable, not Transform Message, same reasoning as company above)
      → [ColumnCount audit entry]
      → Transform Message (transform-elevator-classification-raw-name.dwl)
      → File Write: C:\data\classification.csv
    On Error Continue → [FileRead audit entry]
  → File Read: C:\data\classification.csv → parse → WrittenRowCount check (expected = the
      ColumnCount check's totalRows, since classification.unl has no per-file blank-row-drop step)
```
Note: since `transform-elevator-classification-raw-name.dwl` doesn't append `SourceFileType` and writes CSV directly (no separate combine step), there's no blank-row-drop pass documented here yet — worth deciding whether `classification`'s 13 known rows warrant that same defensive check, or whether it's safe to skip given the lookup table's small, well-known size.

**End of flow**: `File Write: C:\data\elevator_import_audit_<yyyyMMdd_HHmm>.csv` (`vars.auditEntries as CSV`, `quoteValues=true`), unconditional (unlike the delete/verify flows' "skip if nothing to report" — every run of this flow produces meaningful counts worth recording, not just errors).

### Salesforce Object Mapping — Account (started 2026-10-06)

Scope reopened by the user, who is now building the Elevator load flow object by object, starting with Account. Source table is **`comp_lic`**, not `company` — a deliberate choice: `comp_lic` is the installer/maintenance companies registered with DLT (the license-holding entities), parallel to how Account is the license-holder in Jewelry/Petroleum/BiWeeklyPayroll, not the elevator owner. `company` (the building/elevator owner table) is not used for Account. Worth confirming this reading is intended before BLA is designed, since `company` may turn out to be a different object entirely (e.g. a related/owner record) rather than unused.

**Grain**: one Account per `comp_lic` row — same "one row, one Account" pattern as every other work unit. `comp_lic`'s `SourceFileType` (`Current`/`Historical`) carries onto the row same as elsewhere, but nothing downstream uses it yet (no Account Status or status-derivation rule defined for Elevator so far).

**Field Mapping** (`transform-account-elevator-comp-lic.dwl` — renamed from `transform-account-elevators.dwl`: singular work-unit name plus the Account source, since Elevator will have one Account transform per source, see "Account Load Flow" below):
| Salesforce field | Source | Notes |
|---|---|---|
| `RecordTypeId` | `vars.accountRecordTypeId` | From `InitAccountRecordTypeElevator`, see below — **query-based, not hardcoded**: the target record type ("Business Account") is a fixed constant, but its Id is resolved by `DeveloperName` at flow start so it survives a sandbox refresh. Same approach as Petroleum/BiWeeklyPayroll; Jewelry's literal hardcoded Id is a known defect on that work unit, not a pattern to repeat. |
| `Name` | `company.name` (from `comp_lic` until 2026-10-22) | Falls back to `comp_lic.name` when there's no single company match or the company name is blank — Account Name is required |
| `BillingStreet` | `company.add1` + `company.add2` (from `comp_lic` until 2026-10-22) | Same concatenation as every other work unit's `BillingStreet`: `add2` appended with a leading space when non-blank, no PO-Box split (that logic lives on `Address__c`/`Location`, not Account, and hasn't been designed for Elevator yet). |
| `BillingCity` | `company.city` | |
| `BillingStateCode` | `company.state`, upper-cased | `upper(vars.company.state default "")` — matches the `BillingStateCode` convention all three other units converged on 2026-08-12 (no `stateNames` lookup). |
| `BillingPostalCode` | `company.zip`, decimal-stripped and zero-padded | `padZip`, same defensive helper duplicated in every other work unit's Account transform — applied here even though `comp_lic.zip`'s Access-numeric-column risk hasn't been individually confirmed against real data (same "apply defensively, confirm empirically later" posture as the rest of this project). |
| `Phone` | `company.phone` (from `comp_lic` until 2026-10-22); null with no company match | Passed straight through, no formatting. **New** — no other work unit's Account sets `Phone` (Jewelry/Petroleum/BiWeeklyPayroll have no company-level phone source column on their equivalent file; BiWeeklyPayroll's `CompanyTel` goes to the Company **Contact**, not Account). `comp_lic.phone` is a single column, unlike the two-part `area_code`+`telephone` pattern seen on some Contact phone fields elsewhere — nothing to concatenate here. |
| `AccountNumber` | `comp_lic.recnumb` | Standard field, no `__c` (user, 2026-12-15). Taken from `comp_lic`, so it's set even with no company match. Passed straight through. `recnumb` alone can repeat across Current and Historical rows (the company match uses `recnumb` + `SourceFileType`); fine here since `AccountNumber` isn't unique in Salesforce. |
| `Preferred_Method_of_Comm__c` | — | Hardcoded `"Mail"` — same as all three other work units. |
| `Conversion_Identifier__c` | — | Hardcoded **`"R3-Conversion"`** (user, 2026-12-15; was `"R1.1 - Conversion"`). Deliberately different from the `"R1-Conversion"` that Jewelry/Petroleum/BiWeeklyPayroll use. |
| `OwnerId` | — | `vars.ownerId`, same as every other pre-create transform project-wide. |

`DBA_Name__c`, `Business_Entity_Type__c`, `Federal_Tax_ID__c`, `SicDesc` are not populated — `comp_lic` has no equivalent source columns (same "leave unset, not null" treatment Petroleum gives its own absent Account fields).

**`InitAccountRecordTypeElevator` sub-flow** (Studio-only, no `.dwl` file — same shape as Petroleum's/BiWeeklyPayroll's):
```
Salesforce Query: SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND DeveloperName = 'Business_Account'
Set Variable: accountRecordTypeId = #[payload[0].Id]
```
Run once at flow start, same `Business_Account` `DeveloperName` as the other three units (confirmed stable across refreshes already, no reason to expect Elevator differs).

**Not yet designed**: ~~the per-row `Set Variable: row = payload` / main `For Each` wiring~~ (designed 2026-10-14, see "Account Load Flow" below), any row-filter equivalent to Jewelry's `jobno`-prefix check or Petroleum's `licenseno`-validity check (comp_lic's `status` column may be relevant — not yet discussed), and what business-key field (`co_license_no`? `recnumb`?) will eventually key a Jewelry/Petroleum-style register once BLA is designed — deliberately not decided yet, since the cross-table join-key question is still open (see Open items below) and Account itself doesn't need one. **Not yet built/tested in Studio.**

### Account Load Flow — `ElevatorServiceCompanyFlow` (designed 2026-10-14, restructured 2026-10-15)

**Folder layout (from the user, 2026-12-14)**: project files live in the laptop's Documents folder. Data going from Access to Salesforce uses its `Output Data` subfolder, written `<Output Data>` here, with one subfolder per area (`BiWeeklyPayroll`, `Jewelry`, etc.). Elevator has two, one per flow:

| Folder | Holds |
|---|---|
| `<Output Data>\ElevatorServiceCompany\`, `<Output Data>\ElevatorDevice\` | That flow's source CSVs (trigger file assumed here too) |
| `...\Logs\` under each | Import logs |
| `...\Processed\` under each | Source CSVs moved by Cleanup |

Both flows can use the name `company.csv` because each has its own folder. Older sections still show `C:\data\`.

Elevator will create Accounts from **more than one source table** — the first set from `comp_lic` (installer/maintenance companies, mapping above); elevator owners (`company`) later, design not finalized. **One Mule flow file per Account source**: this one is `ElevatorServiceCompanyFlow`, and each later source gets its own flow file. (Supersedes the 2026-10-14 design of one main flow dispatching to per-type sub-flows by a trigger-file value — dropped since the other account types' design isn't settled.) Like the other work units, the main flow reads its source tables itself — `CompLic.csv` now, more tables later as downstream objects are added — and runs the per-row `For Each`.

**Trigger — `LoadReadyFlagCompLic.csv`**: sentinel only (content not read), same convention as `LoadReadyFlagPetroleum.csv`: Directory `<Output Data>\ElevatorServiceCompany\`, Min Size `1`, polling interval `10` seconds.

**TODO (user, 2026-12-31): quotes in the source CSVs, not fixed in Studio yet.** Access writes a quote inside a value as two quotes (`""`), but Mule's CSV reader expects a backslash by default, so those rows give `Malformed CSV input` warnings and the value is cut off at its first inner quote (`5/8" rope` loads as `5/8`), while the record still logs Success. Tested locally on DataWeave 2.9, 2026-12-31: the setting below reads them correctly, and normal quoted values are unaffected. On each of the flow's 10 File Reads, MIME Type tab, choose `application/csv` and add the parameters `header` = `true` and `escape` = `"`. In the Configuration XML it should read `outputMimeType='application/csv; header=true; escape="\""'` (not yet tried in Studio). Accounts loaded before the fix may have shortened values; remove and reload them.
- [ ] `CompLic.csv`
- [ ] `company.csv`
- [ ] `ESCLicenseFee.csv`
- [ ] `ESCLateFee.csv`
- [ ] `PaymentSerialElevator.csv`
- [ ] `ESCPermitFee.csv`
- [ ] `ElevatorLocationMap.csv`
- [ ] `elevator.csv`
- [ ] `ESCOvertime.csv`
- [ ] `ESCReinspectionFee.csv`
- [ ] Rerun: no `Malformed CSV input` warnings in the console, and a value with a quote in it loads correctly

**Flow Structure**:
```
Flow: ElevatorServiceCompanyFlow
On New or Updated File (<Output Data>\ElevatorServiceCompany\, LoadReadyFlagCompLic.csv)
  → Logger: "ElevatorServiceCompanyFlow process starting"
  → Flow Reference: InitAccountRecordTypeElevator   (sets vars.accountRecordTypeId, see Account mapping above)
  → Flow Reference: InitOwnerIdElevator   (sets vars.ownerId, see below)
  → Flow Reference: InitLicenseTypeElevatorServiceCo   (sets vars.licenseTypeId, see BLA below)
  → Flow Reference: InitLicenseTypeVerticalDevice   (sets vars.licenseTypeIdVerticalDevice, see Permit BLAs below; added 2026-12-26)
  → Flow Reference: InitAssessmentQuestionVersionElevator   (sets vars.aqvMap, see AQR below)
  → File Read: <Output Data>\ElevatorServiceCompany\CompLic.csv (MIME Type tab: application/csv, header = true; separator/quote left
    at defaults — the combine-export writes a normal comma-delimited, quoted CSV with a header row, unlike
    the raw .unl reads; path must match AddCompLicFiles' File Write, see Open items re: Elevator\ subfolder)
  → Set Variable: compLicRows = #[output application/java --- payload]
    (NOT plain #[payload] — confirmed in Studio 2026-10-16: the File Read's payload is still CSV-typed, and For Each
    over it ran once with the whole list as a single item, so vars.row came out as [ {...}, ... ] and
    vars.row.status as a list. Converting to a Java list here makes For Each iterate row by row. Other
    work units never hit this because a Transform Message with output application/java sits between
    their File Read and Set Variable.)
  → File Read: <Output Data>\ElevatorServiceCompany\company.csv (same connector/MIME settings as CompLic.csv; path must match
    AddCompanyFiles' File Write)
  → Transform Message (transform-company-lookup-elevator.dwl)   (groups company rows by recnumb + SourceFileType)
  → Set Variable: companyByKey = #[payload]
  (payment.csv File Read and its paymentsByKey lookup removed 2026-12-22: nothing in this flow uses it, see Payments below)
  → File Read: <Output Data>\ElevatorServiceCompany\ESCLicenseFee.csv (same connector/MIME settings as CompLic.csv; added 2026-12-21, not built)
  → Transform Message (transform-esc-fee-lookup-elevator.dwl)   (groups the rows by RECNUMB)
  → Set Variable: escLicenseByRecnumb = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\ESCLateFee.csv (same settings; added 2026-12-21, not built)
  → Transform Message (transform-esc-fee-lookup-elevator.dwl)   (same transform, reused)
  → Set Variable: escLateByRecnumb = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\PaymentSerialElevator.csv (same settings; added 2026-12-26, in Studio 2026-12-26, not run)
  → Transform Message (transform-payment-serial-lookup-elevator.dwl)   (Result = "Found in Elevator" rows, grouped by RecnumbCompLic)
  → Set Variable: permitSerialsByRecnumb = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\ESCPermitFee.csv (same settings; added 2026-12-26, in Studio 2026-12-26, not run)
  → Transform Message (transform-permit-fee-lookup-elevator.dwl)   (grouped by PaymentTabRow)
  → Set Variable: escPermitFeeByTabRow = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\ElevatorLocationMap.csv (same settings; added 2026-12-26, in Studio 2026-12-26, not run)
  → Transform Message (transform-location-map-lookup-elevator.dwl)   (one row per serial_no, first match)
  → Set Variable: locationBySerial = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\elevator.csv (same settings; added 2026-12-26, not built)
  → Transform Message (transform-elevator-lookup-elevator.dwl)   (one row per serial_no, first match)
  → Set Variable: elevatorBySerial = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\ESCOvertime.csv (same settings; added 2026-12-27)
  → Transform Message (transform-esc-fee-lookup-elevator.dwl)   (reused, grouped by RECNUMB)
  → Set Variable: escOvertimeByRecnumb = #[payload]
  → File Read: <Output Data>\ElevatorServiceCompany\ESCReinspectionFee.csv (same settings; added 2026-12-27)
  → Transform Message (transform-esc-fee-lookup-elevator.dwl)   (reused, grouped by RECNUMB)
  → Set Variable: escReinspectionByRecnumb = #[payload]
  → For Each (Collection: #[vars.compLicRows])
      → Set Variable: row = payload
      → Set Variable: accountId = #[null]   (reset per row so a failed Create can't inherit the previous row's Id)
      → Set Variable: contactId = #[null]   (same reason; the Permit BLA's PrimaryOwnerId reads it. Added to the design 2026-12-30, Studio not confirmed)
      → Choice
          When #[(vars.row.status default "") == "A"]:
              → Flow Reference: MatchCompanyElevatorServiceCo   (sets vars.company, or logs the skip — see below;
                moved ahead of the Account 2026-10-22 so the Account's Billing address can come from it)
              → Flow Reference: AddAccountElevatorServiceCo
                  → Transform Message (transform-account-elevator-comp-lic.dwl)
                  → Salesforce Create Account (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                    object: "Account"; sets accountId] (SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no)
                  → Choice
                      When #[vars.accountId != null]:
                          → Transform Message (transform-account-status-elevator-comp-lic.dwl)
                          → Salesforce Create Account_Status__c (Records: #[[payload]]) → [Result & Log
                            Pattern → logEntries, object: "Account_Status__c"]
                      Otherwise: (skip — Account failed, Account_Status__c not attempted)
              → Choice (outer gate — same convention as section 6)
                  When #[vars.accountId != null]:
                      → Choice
                          When #[vars.company != null]:
                              → Flow Reference: AddLocationsAndAddressesElevatorServiceCo   (see below)
                              → Flow Reference: AddContactElevatorServiceCo   (see Contact below)
                          Otherwise: (skip — no single company match; already logged)
                      → Flow Reference: AddBLAElevatorServiceCoService   (see BLA below; Business License, Assessment, AQR nested in it)
                      → Choice
                          When #[vars.blaId != null]:
                              → Flow Reference: AddInvoiceElevatorServiceCoService   (see Invoices below)
                          Otherwise: (skip — BLA failed, Invoices not attempted)
                      → Flow Reference: AddBLAElevatorServiceCoPermit   (see Permit BLAs below; added 2026-12-26,
                        in Studio, not run — runs whether or not the Service BLA succeeded)
                      → Flow Reference: AddInvoiceElevatorServiceCoOTReinspect   (see OT and Reinspect below; added 2026-12-27, in Studio 2026-12-28, not run)
                  Otherwise: (skip — Account failed)
          Otherwise:
              → Set Variable: logEntries = (vars.logEntries default []) ++ [{
                    SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no,
                    object: "Account", status: "Skipped - Status Not A",
                    salesforce_id: null, error_code: null,
                    error_message: "comp_lic status: " ++ (vars.row.status default "")
                }]
  → Flow Reference: CleanupElevatorServiceCo
Error Handling (flow-level, on ElevatorServiceCompanyFlow itself):
  On Error Continue (Type: ANY)
    → Set Variable: logEntries = (vars.logEntries default []) ++ [{
          SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no default null,
          object: "ElevatorServiceCompanyFlow", status: "Failed - Flow Stopped", salesforce_id: null,
          error_code: (error.errorType.namespace default "") ++ ":" ++ (error.errorType.identifier default ""),
          error_message: error.description default ""
      }]
    → Logger (Level: ERROR): #["ElevatorServiceCompanyFlow stopped: " ++ (error.description default "")]
    → Set Variable: flowStopped = #[true]   (Cleanup skips the file moves)
    → Flow Reference: CleanupElevatorServiceCo
```

**Writing the log when the flow stops (2026-10-17, confirmed working in Studio)** — any error that isn't caught further in (a bad date in a transform, a missing `company.csv`, a Salesforce connection failure) jumps straight to the flow's error handler, skipping `CleanupElevatorServiceCo`, so without this the log entries gathered so far were lost. Flow variables survive into the error handler, so it appends one `"Failed - Flow Stopped"` entry (the row being processed when it stopped, plus the Mule error type and description) and then calls the same Cleanup sub-flow to write the log. The log then shows exactly which records were created before the stop — needed before any rerun, since a rerun would create duplicates of those. `SourceKeyVal` is `null` if the flow stopped before the `For Each` started. **`On Error Continue`, not `On Error Propagate`**: with Propagate the trigger file is treated as failed, and the File connector may pick the same `LoadReadyFlagCompLic.csv` up again on the next poll and re-run the whole load (duplicates); Continue ends the run cleanly after the log is written, and the `ERROR`-level Logger keeps the failure visible in the console. **Convention for all new flows**: same handler shape, calling that flow's own Cleanup sub-flow.

**Account Status (`transform-account-status-elevator-comp-lic.dwl`, 2026-10-16, confirmed working in Studio)** — nested in `AddAccountElevatorServiceCo`, gated on `vars.accountId != null`, same as the other three work units (section 5). Like BiWeeklyPayroll, the effective date reads straight off the current row; no AR-history join.

| Field | Source |
|---|---|
| `Account__c` | `vars.accountId` |
| `Effective_Date__c` | `comp_lic.date_first_issued`, parsed `Date {format: "M/d/yyyy"}` (confirmed format, 2026-10-16); `null` if blank |
| `Status__c` | hardcoded `"Active"` — only `status = "A"` rows reach Account creation, so every Account_Status__c here is Active |
| `OwnerId` | `vars.ownerId` |

**Location / Address__c / PartyAddress__c (designed 2026-10-16, confirmed working in Studio 2026-10-17)** — `AddLocationsAndAddressesElevatorServiceCo`, same Location → Address__c → PartyAddress__c chain and Mailing/Physical rule as the retired work units (section 2's "Mailing / Physical Location Rule": Mailing always; Physical too unless the only address line is a PO Box; when both lines are populated and one is a PO Box, the PO Box line goes to Mailing and the other to Physical). The difference: **the address does not come from `comp_lic`** — it comes from the row's matching **`company.csv`** row.

**Company match**: `comp_lic.recnumb` + `SourceFileType` against `company.recnumb` + `SourceFileType` — the same pair the Access export joins on, per the user (2026-10-16). `recnumb` is decimal-stripped on both sides (`recnumbKey` in `Utils.dwl`). `company.csv` is grouped by that key once, before the `For Each` (`transform-company-lookup-elevator.dwl` → `vars.companyByKey`), so each row is a key lookup, not a scan. A key should hold exactly one company row:
- **1 match** → Location/Address/PartyAddress built from it.
- **0 matches** (or blank `recnumb`) → skipped, logged `"Skipped - No company match"`. The Account and Account Status are still created.
- **2+ matches** → skipped, logged `"Skipped - Multiple company matches"` (shouldn't happen given the export's join, so it's flagged rather than guessed at).

| Object | Field | Source |
|---|---|---|
| Location | `LocationType` | `"Business Site"` |
| | `Name` | `"Mailing"` / `"Physical Location"` |
| | `Description` | Mailing: `"Elevator Mailing Address for Company License " ++ co_license_no`; Physical: `"Company License Physical Location Address for Company License " ++ co_license_no` (user-specified wording, 2026-10-17) |
| | `OwnerId` | `vars.ownerId` |
| Address__c | `AddressType` | `vars.addressType` (`"Mailing"`/`"Physical"`, from `transform-location-results.dwl`, reused) |
| | `ParentId` | `vars.locationId` |
| | `Street` | `company.add1`/`add2` via `streetFor` (Utils) — PO Box rule above |
| | `City` | `company.city` |
| | `StateCode` | `company.state`, upper-cased (same as Account's `BillingStateCode`) |
| | `PostalCode` | `padZip(company.zip)` |
| | `Country` | `"United States"` |
| PartyAddress__c | `PartyId__c` | `vars.accountId` — **`PartyId__c`, not `PartyId`** as in the retired units' PartyAddress transforms; found in Studio 2026-10-17 |
| | `AddressId__c` | `vars.addressId` |
| | `Effective_From__c` | `comp_lic.date_first_issued` (`M/d/yyyy`), as a noon-UTC DateTime — same conversion as Petroleum's; `null` if blank |
| | `Address_Type__c` | `vars.addressType` |
| | `Is_Primary__c` | `true` for Mailing |
| | `OwnerId` | `vars.ownerId` |

Transforms: `transform-location-elevator-comp-lic.dwl`, `transform-address-elevator-comp-lic.dwl`, `transform-partyaddress-elevator-comp-lic.dwl` (new); `transform-location-results.dwl` (common, reused unchanged). The PO Box/street rules moved into `Utils.dwl` (`isPOBox`, `poBoxOnly`, `streetFor`) rather than being duplicated across the Location and Address transforms as before.

```
Sub-flow: MatchCompanyElevatorServiceCo   (restructured 2026-10-18 — company match moved out of the Locations sub-flow)
→ Set Variable: company = #[null]   (reset per row)
→ Set Variable: companyMatches =
    #[%dw 2.0
      import recnumbKey from usermodules::Utils
      ---
      vars.companyByKey[recnumbKey(vars.row.recnumb, vars.row.SourceFileType)] default []]
→ Choice
    When #[sizeOf(vars.companyMatches) == 1]:
        → Set Variable: company = #[vars.companyMatches[0]]
    When #[sizeOf(vars.companyMatches) == 0]:
        → Set Variable: logEntries = ... ++ [{ SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no,
            object: "Company Match", status: "Skipped - No company match", salesforce_id: null, error_code: null,
            error_message: "recnumb: " ++ (vars.row.recnumb default "") ++ ", SourceFileType: " ++ (vars.row.SourceFileType default "") }]
    Otherwise:
        → Set Variable: logEntries = ... (same, status: "Skipped - Multiple company matches",
            error_message also includes sizeOf(vars.companyMatches) as String)

Sub-flow: AddLocationsAndAddressesElevatorServiceCo   (only called when vars.company is set)
    → Transform Message (transform-location-elevator-comp-lic.dwl — 1 or 2 items)
    → Set Variable: locationList = payload
    → Salesforce Create Location (Records: #[vars.locationList])
    → Transform Message (transform-location-results.dwl — reused)
    → Set Variable: locationResults = payload
    → For Each (Collection: #[vars.locationResults])
        → Set Variable: locationId = #[payload.locationId]
        → Set Variable: addressType = #[payload.addressType]
        → Set Variable: addressId = #[null]
        → Set Variable: logEntries = (vars.logEntries default []) ++ [{ SourceKeyName: "co_license_no",
            SourceKeyVal: vars.row.co_license_no, object: "Location", status: if (payload.success) "Success" else "Failed",
            salesforce_id: vars.locationId, error_code: payload.errorCode, error_message: payload.errorMessage }]
        → Choice
            When #[vars.locationId != null]:
                → Transform Message (transform-address-elevator-comp-lic.dwl)
                → Salesforce Create Address__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
                  object: "Address__c"; sets addressId]
                → Choice
                    When #[vars.addressId != null]:
                        → Transform Message (transform-partyaddress-elevator-comp-lic.dwl)
                        → Salesforce Create PartyAddress__c (Records: #[[payload]]) → [Result & Log Pattern
                          → logEntries, object: "PartyAddress__c"]
                    Otherwise: (skip — Address failed)
            Otherwise: (skip — Location failed)
```
**Account `Name`, `Phone` and `Billing*` address now come from the matched company row** (user, 2026-10-22), not `comp_lic` (Name falls back to `comp_lic.name` without a match). Billing: same `add1` + `add2` concatenation, `upper(state)`, `padZip(zip)`, read from `vars.company`; all null when there was no single company match (the Account is still created). `MatchCompanyElevatorServiceCo` was moved ahead of `AddAccountElevatorServiceCo` for this.

**Contact (designed 2026-10-18)** — `AddContactElevatorServiceCo`, called from the main flow right after `AddLocationsAndAddressesElevatorServiceCo`, as a sibling — the same layout as the retired units' `AddLocationsAndAddresses*` / `AddContacts*`. Both run only when `MatchCompanyElevatorServiceCo` found exactly one company row, and both read `vars.company`; the no-match / multiple-match skips are logged once, as `object: "Company Match"`, and mean neither Location nor Contact was created. Contacts are created **only for company rows that match a comp_lic row by recnumb** (+ SourceFileType) — the flow iterates comp_lic, never company, so unmatched company rows produce nothing (user, 2026-10-18). One new Contact per match — **no lookup for an existing Contact** and no AccountContactRelation (user, 2026-10-18), unlike Petroleum's lookup-before-create. No mailing address on the Contact.

| Field | Source |
|---|---|
| `FirstName` / `MiddleName` / `LastName` | `company.respparty`, written FIRST LAST, split by `parseName` (Utils): first word, words between, last word. A single word goes to `LastName`, since Salesforce requires `LastName` |
| `AccountId` | `vars.accountId` |
| `Title` | hardcoded `"Elevator Service"` |
| `Phone` | `company.phone` |
| `Fax` | `company.fax` |
| `Email` | `company.email` via `cleanEmail` (Utils) — `null` unless it looks like an email address |
| `OwnerId` | `vars.ownerId` |
| `TitleType` | **left out for now (open)**: Salesforce returns an invalid-field error for `TitleType` on Contact in dp04. Most likely the integration user has no field-level access to it. Jewelry's Contact set `TitleType: "Other"` |

Transform: `transform-contact-elevator-comp-lic.dwl`. `parseName` and `cleanEmail` were added to `Utils.dwl` (both existed as copies in the retired units).

```
Sub-flow: AddContactElevatorServiceCo
→ Choice
    When #[trim(vars.company.respparty default "") != ""]:
        → Transform Message (transform-contact-elevator-comp-lic.dwl)
        → Salesforce Create Contact (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
          object: "Contact"; sets contactId]
    Otherwise:
        → Set Variable: logEntries = ... ++ [{ LoggedAt, SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no,
            object: "Contact", status: "Skipped - No respparty", salesforce_id: null, error_code: null,
            error_message: "company recnumb: " ++ (vars.company.recnumb default "") }]
```
**Confirmed working in Studio (2026-10-19)**, apart from `TitleType` (see open item below). The Create's Records must be `#[[payload]]`. With `#[payload]` it fails with "Cannot coerce Object ... to Array".

**Open — `TitleType` field permission**: setting `TitleType` on the Contact gets an invalid-field error from Salesforce. The field has been taken out of the transform until permissions on it are granted for the user the flow logs in as. Once that's done, add it back with the agreed value (Jewelry used `"Other"`) and retest.

**Business License Application (designed 2026-10-19, confirmed 2026-10-20)** — `AddBLAElevatorServiceCoService`, called from the main flow after the company-match Choice, gated only on `vars.accountId != null` (it doesn't need a company match; the Site address is just left blank without one). Business License, Assessment and AQR come next, one object at a time, after the BLA is confirmed (user, 2026-10-19).

**Payments**: `payment.csv` (the import layer's payments entity — singular file name) is read once in the main flow and grouped by `recnumb` + `SourceFileType` (`recnumbKey`, the same key as the company match; user, 2026-10-20) → `vars.paymentsByKey`. **Removed from the flow (user, 2026-12-22)**: its File Read, the `paymentsByKey` lookup and its Cleanup File Move are gone, and `transform-payment-lookup-elevator.dwl` and `transform-invoice-payments-elevator-comp-lic.dwl` are deleted (in git history). The import layer still writes `payment.csv`; this flow just doesn't read it. **No longer used by the BLA (user, 2026-12-22)**: `ESCLicenseFee` replaces it for every BLA payment rule (`Status`, `ApplicationType`, `AmountPaid`, `PaymentDate`) and the AQR date-question choice; it was already replaced for the invoices. Nothing in the service company flow reads `vars.paymentsByKey` any more. The text below describes the old payment.csv rules, kept for history; the BLA table now gives the ESCLicenseFee rules. **Every matched row counts as a payment for now** (user, 2026-10-20 — may be refined later). The date-based rules (2026 check, latest payment) only look at rows with a `deposit_date`.

| Field | Source |
|---|---|
| `AccountId` | `vars.accountId` |
| `Status` | `SourceFileType` Historical → `"Approved"`; Current → `"Approved"` if any of the company's `ESCLicenseFee` rows has a 2026 `Payment Received Date`, else `"Draft"` (user, 2026-12-22; was payment.csv `deposit_date`) |
| `ApplicationType` | **Changed (user, 2026-12-22)**: `"Renewal"` when any of the company's `ESCLicenseFee` rows (matched on `RECNUMB`, `vars.escLicenseByRecnumb`) has a `Payment Received Date` in 2026 **and** `License Fee Type` = `Renewal` (trimmed, any case); otherwise `"New"`, including no fee rows. `escApplicationType` in `Utils.dwl`. (Was: any matched `payment.csv` row → Renewal.) |
| `ApplicationCategory` | `"Basic"` (standard field, no `__c`) |
| `Category` | `"License"` |
| `AppliedDate` | placeholder `|1900-01-01T12:00:00Z|` for now (user, 2026-10-20) — the field is required; real source is an open question below |
| Approved Date | `null` (left out of the transform, same result) |
| `LicenseTypeId` | `vars.licenseTypeId`, from `InitLicenseTypeElevatorServiceCo` |
| Fee Payment Required | `true` |
| `AmountPaid` | `0` when Status is Draft (same as Petroleum; user, 2026-10-20); otherwise `Amount Received` of the `ESCLicenseFee` row with the latest `Payment Received Date` (user, 2026-12-22; `$` and `,` stripped, `feeAmount` in `Utils.dwl`); `null` with no dated payment |
| `PaymentDate` (Date/Time) | latest `ESCLicenseFee` `Payment Received Date` (user, 2026-12-22), as noon UTC (`noonUtc`); `null` when Status is Draft. Was `PaymentDaterec`, which failed with `No such column` in the 2026-12-28 test |
| `Payment_Received_Date__c` (Date) | **not set** for now (user, 2026-12-28): its description says a Salesforce Flow sets it when the invoice is fully paid |
| `Trade__c` | `"Elevator"` |
| `LicensePermitNameId` | not set at create — Updated to the Business License's Id once the BL is built, same as Jewelry/Petroleum (section 12; user, 2026-10-20) |
| `Description` | `"Legacy co_license_no: " ++ co_license_no` |
| `SiteStreet`/`SiteCity`/`SiteStateCode`/`SitePostalCode`/`SiteCountryCode` | the Mailing address from the matched company row (`streetFor(..., "Mailing")`, `padZip`, `"US"`); all `null` with no company match |
| `PrimaryOwnerId` | `vars.contactId`, the Contact created for this company (user, 2026-12-30); null when it has none |
| `OwnerId` | `vars.ownerId` |

Transform: `transform-bla-elevator-comp-lic.dwl`. New Utils helper `parseDate` (M/d/yyyy string → Date, blank → null).

```
Sub-flow: InitLicenseTypeElevatorServiceCo
→ Salesforce Query: SELECT Id FROM RegulatoryAuthorizationType
      WHERE Name = 'Elevator Service Company Application' AND Application_Type__c = 'Renewal'
→ Set Variable: licenseTypeId = #[payload[0].Id]

Sub-flow: AddBLAElevatorServiceCoService
→ Set Variable: blaId = #[null]
→ Set Variable: businessLicenseId = #[null]
→ Transform Message (transform-aqr-questions-elevator-comp-lic.dwl)   (the six answers, see AQR / Omni JSON below)
→ Set Variable: aqrQuestions = #[payload]
→ Transform Message (transform-bla-elevator-comp-lic.dwl)   (reads vars.aqrQuestions for Omni_JSON_Data__c)
→ Salesforce Create BusinessLicenseApplication (Records: #[[payload]]) → [Result & Log Pattern →
  logEntries, object: "BusinessLicenseApplication"; sets blaId]
→ Choice
    When #[vars.blaId != null]:
        → Transform Message (transform-business-license-elevator-comp-lic.dwl)
        → Salesforce Create BusinessLicense (Records: #[[payload]]) → [Result & Log Pattern →
          logEntries, object: "BusinessLicense"; sets businessLicenseId]
        → Choice
            When #[vars.businessLicenseId != null]:
                → Transform Message (transform-bla-license-update.dwl — shared, unchanged)
                → Salesforce Update BusinessLicenseApplication (Records: #[[payload]]) → [Result & Log
                  Pattern → logEntries, object: "BusinessLicenseApplication (LicensePermitNameId)"]
            Otherwise: (skip — Business License failed, LicensePermitNameId not set)
        → Set Variable: assessmentId = #[null]
        → Transform Message (transform-assessment-elevator-comp-lic.dwl)
        → Salesforce Create Assessment (Records: #[[payload]]) → [Result & Log Pattern →
          logEntries, object: "Assessment"; sets assessmentId]
        → Choice
            When #[vars.assessmentId != null]:
                → Transform Message (transform-aqr-elevator-comp-lic.dwl — list of 6, mapped from vars.aqrQuestions)
                → Salesforce Create AssessmentQuestionResponse (Records: #[payload] — already a list)
                  → [List Result & Log Pattern → logEntries, object: "AssessmentQuestionResponse"]
            Otherwise: (skip — Assessment failed)
        → Set Variable: contentNoteId = #[null]
        → Transform Message (transform-contentnote-elevator-comp-lic.dwl)
        → Salesforce Create ContentNote (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
          object: "ContentNote"; sets contentNoteId]
        → Choice
            When #[vars.contentNoteId != null]:
                → Transform Message (transform-contentdocumentlink-elevator-comp-lic.dwl)
                → Salesforce Create ContentDocumentLink (Records: #[[payload]]) → [Result & Log Pattern →
                  logEntries, object: "ContentDocumentLink"]
            Otherwise: (skip — ContentNote failed)
    Otherwise: (skip — BLA failed, Business License/Assessment/ContentNote not attempted)
```

**Business License (designed and confirmed 2026-10-20)** — nested in `AddBLAElevatorServiceCoService`, gated only on the BLA create succeeding: **every BLA gets a Business License, Draft included** (user, 2026-10-20 — unlike Petroleum, which skipped Draft). Then `LicensePermitNameId` on the BLA is Updated to the Business License's Id, same as Jewelry/Petroleum (section 12).

| Field | Source |
|---|---|
| `AccountId` | `vars.accountId` |
| `Business_License_Application__c` | `vars.blaId` |
| `Name` | `"ELEVCOMPLI-"` + `co_license_no` zero-padded to 7 digits, e.g. `ELEVCOMPLI-0000027` (user, 2026-10-22; replaces plain `co_license_no`; confirmed working). Uses the new Utils helper `zeroPad`. No longer the same as `License_Number__c`, which still shows `Legacy_License_Number__c` |
| `Legacy_License_Number__c` | `co_license_no` |
| `RegulatoryAuthorizationTypeId` | `vars.licenseTypeId` (same as the BLA) |
| `Issue_Date__c` (Date) / `PeriodStart` (DateTime) | `expire_date` minus one year (08/01/2026 → 8/1/2025) |
| `Expiration_Date__c` / `PeriodEnd` (DateTime) | `expire_date` minus one day (08/01/2026 → 7/31/2026) |
| `Status` | `"Active"` when `comp_lic.status = "A"` — every row that gets this far |
| `ESC_License_SubType__c` | (API name from the user, 2026-12-30; picklist values not yet checked) From `license_type`: `1` Full License, `2` Handicap, `3` Material Handling, `4` Material Handling + Handicap, `AI` Authorized Inspector; a trailing `C` (e.g. `3C`) is stripped for now |
| `OwnerId` | `vars.ownerId` |

`expire_date` looks like `08/01/2026` in the source; `parseDate`'s `M/d/yyyy` pattern reads the leading zeros. DateTimes use the new Utils helper `noonUtc` (Date → noon-UTC DateTime). Transform: `transform-business-license-elevator-comp-lic.dwl`.

**Assessment (designed and confirmed 2026-10-21)** — same `blaId != null` branch, after the Business License; runs whether or not the Business License succeeded (same as Petroleum).

| Field | Source |
|---|---|
| `AccountId` | `vars.accountId` |
| `BusinessLicenseApplication__c` | `vars.blaId` |
| `AssessmentStatus` | `"Completed"` |
| `Name` | `"Universal License Assessment"` |
| `Type` | `"LicensingAndPermitting"` |
| `EffectiveDateTime` | `comp_lic.date_first_issued`, noon UTC (user, 2026-10-21) |
| `OwnerId` | `vars.ownerId` |

Transform: `transform-assessment-elevator-comp-lic.dwl`. **Confirmed working in Studio (2026-10-21).**

**Assessment Question Responses (designed and confirmed 2026-10-21)** — after the Assessment, gated on `assessmentId != null`; one Create for all six (list). Questions from Workbench (dp04, 2026-10-21), active versions only:

| Question (Name) | DataType | Answer |
|---|---|---|
| ESC Equipment Types | Multiselect (v2) | empty |
| ESC Equipment Type Other | Text | empty — not in the user's original list of 5; included empty (open question) |
| ESC Other RI Licenses Held | TextArea | empty |
| ESC Employee License | TextArea | empty |
| ESC Owner Experience | TextArea (v3) | empty |
| ESC Date App Received | Date | `date_first_issued` |

**Two questions are both named "ESC Date App Received"** (same Name, version 1, question text): DeveloperNames `ESC_Date_App_Received` (`0lFcp00000061MPEAY`) and `ESC_Date_Renewal_App_Received` (`0lFcp00000062LhEAI`). The BLA's `ApplicationType` picks one: New → `ESC_Date_App_Received`, Renewal → `ESC_Date_Renewal_App_Received` (user, 2026-10-21). So the AQV lookup is keyed by DeveloperName as well as Name (`transform-aqv-lookup-elevator.dwl`; the shared `transform-aqv-lookup.dwl` is untouched).

```
Sub-flow: InitAssessmentQuestionVersionElevator
→ Salesforce Query:
    SELECT Id, Name, QuestionText, DataType, VersionNumber, AssessmentQuestion.DeveloperName
    FROM AssessmentQuestionVersion
    WHERE AssessmentQuestion.DeveloperName LIKE 'ESC_%' AND Status = 'Active'
    ORDER BY AssessmentQuestion.DeveloperName, VersionNumber
→ Transform Message (transform-aqv-lookup-elevator.dwl)
→ Set Variable: aqvMap = #[payload]
```
AQR fields: `AssessmentId` = `vars.assessmentId`, `AssessmentQuestionId` = the version's `Id`, `Name` = its `QuestionText`, `DateValue`, `ResponseText`, `OwnerId`. Transform: `transform-aqr-elevator-comp-lic.dwl`. **Confirmed working in Studio (2026-10-21).** First run failed on the date AQR ("required fields missing: Name, AssessmentQuestionId") because the Studio lookup was still the shared Name-only `transform-aqv-lookup.dwl`; switching to `transform-aqv-lookup-elevator.dwl` fixed it. The query does return `AssessmentQuestion.DeveloperName` as a nested object (`{Id: null, type: "AssessmentQuestion", DeveloperName: ...}`).

**Open questions (AQR)**:
- **ESC Equipment Type Other** — is it needed, and what's its source? Included empty for now (user, 2026-10-21).
- **Answer sources** — Equipment Types, Other RI Licenses Held, Employee License and Owner Experience are empty for now (user, 2026-10-21).

**BLA `Omni_JSON_Data__c` (added and confirmed working in Studio 2026-10-22)** — same `AnswerList` JSON as the other work units (section 10). The answers are now worked out once, in a new first step of `AddBLAElevatorServiceCoService` (`transform-aqr-questions-elevator-comp-lic.dwl` → `vars.aqrQuestions`), before the BLA transform; the BLA transform writes them into `Omni_JSON_Data__c`, and `transform-aqr-elevator-comp-lic.dwl` just maps the same list into the AQR creates.
- All six questions are in the JSON, empty ones with `value: null`; the date answer is an ISO date string (`"2015-03-01"`).
- `dataType` comes from the AQV query's `DataType`; `category` is `"General"`, same placeholder as the other units.
- **Date question choice moved**: it runs before the BLA exists, so it can't read the BLA's `ApplicationType` any more. It uses the same rule directly — Renewal (`ESC_Date_Renewal_App_Received`) when `escApplicationType` returns Renewal (the ESCLicenseFee rule above, user 2026-12-22; was any matched payment.csv row), else New (`ESC_Date_App_Received`). The `Set Variable: blaApplicationType` step is no longer needed and can be deleted in Studio.
- No MultiSelect reshaping (the other units' `jsonValue` split on `"; "`): ESC Equipment Types is the only Multiselect question and it's empty. Add it if that question ever gets an answer.

**ContentNote / ContentDocumentLink (designed and confirmed working in Studio 2026-10-22)** — last in `AddBLAElevatorServiceCoService`'s `blaId != null` branch, after the AQRs; same shape as Petroleum/BiWeeklyPayroll (sections 6, 7). From the mapping spec (BHJ 2026.10.15): one note per BLA, each source field stored as its label, a colon and a space, then the source value if any.

| ContentNote field | Source |
|---|---|
| `Title` | `"Service Provider Conversion"` (spec, BHJ 2026.07.07) |
| `Content` | one `<p>label: value</p>` per `comp_lic` column, in this order: `warning_date_1`, `reason_1`, `warning_date_2`, `reason_2`, `warning_date_3`, `reason_3`, `suspend_date`, `reason_suspend`, `comment`. Label = the column name; blank value → label only. Plain HTML, no Base64 |
| `OwnerId` | `vars.ownerId` |

ContentDocumentLink: `ContentDocumentId` = `vars.contentNoteId`, `LinkedEntityId` = `vars.blaId`, `ShareType` `"V"`, `Visibility` `"InternalUsers"`. Transforms: `transform-contentnote-elevator-comp-lic.dwl`, `transform-contentdocumentlink-elevator-comp-lic.dwl`.

> **Superseded (2026-12-16/21)**: the service company invoices now come from `ESCLicenseFee`/`ESCLateFee` (see "Service Company Invoices" below). This `payment.csv` invoice design is no longer used and `transform-invoice-payments-elevator-comp-lic.dwl` is deleted (2026-12-22); kept here for history. `payment.csv` is no longer read by this flow at all (see Payments above).

**Invoices (designed 2026-10-21, confirmed working in Studio 2026-10-22)** — Invoice__c only for now; InvoiceLine__c and Payment__c are added after the Invoice is confirmed (user, 2026-10-21). New sub-flow `AddInvoiceElevatorServiceCoService`, called from the main flow's per-row loop right after `AddBLAElevatorServiceCoService`, gated on `vars.blaId != null` (moved out of the BLA sub-flow, user 2026-10-21, so that sub-flow stays BLA/License/Assessment only). `blaId` is reset to null at the start of `AddBLAElevatorServiceCoService`, so a failed BLA can't pass the previous row's Id to the gate. Each account's invoices are still created right after its own BLA, rather than in a separate pass after the main loop like Jewelry/Petroleum.

- **Which rows**: this row's matched `payment.csv` rows (`vars.paymentsByKey`, recnumb + SourceFileType), **minus any row where any column contains "permit", case-insensitive** (user, 2026-10-21). The filter is only on the invoice list; the BLA's Status/ApplicationType/AmountPaid still count every matched row.
- **Order**: oldest first by `payrecdate` (user, 2026-10-21). A blank `payrecdate` defaults to 1/1/1900 (user, 2026-10-21), so those rows sort first.
- **Grain**: one Invoice__c per remaining payment row.

```
Sub-flow: AddInvoiceElevatorServiceCoService
→ Transform Message (transform-invoice-payments-elevator-comp-lic.dwl)   (filtered, sorted list for this row)
→ Set Variable: invoicePayments = #[payload]
→ For Each (Collection: #[vars.invoicePayments])
    → Set Variable: paymentRow = #[payload]   (NOT row — vars.row is still the comp_lic row)
    → Set Variable: invoiceId = #[null]
    → Transform Message (transform-invoice-elevator-comp-lic.dwl)
    → Salesforce Create Invoice__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
      object: "Invoice__c"; sets invoiceId] (SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no)
    → Choice
        When #[vars.invoiceId != null]:
            → Transform Message (transform-invoiceline-elevator-comp-lic.dwl)
            → Salesforce Create InvoiceLine__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
              object: "InvoiceLine__c"]
            → Transform Message (transform-payment-elevator-comp-lic.dwl)
            → Salesforce Create Payment__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
              object: "Payment__c"]
        Otherwise: (skip — Invoice failed, InvoiceLine/Payment not attempted)
```

**InvoiceLine__c (designed 2026-10-21, confirmed working in Studio 2026-10-22)** — `transform-invoiceline-elevator-comp-lic.dwl`

| Field | Source |
|---|---|
| `Invoice__c` | `vars.invoiceId` |
| `Quantity__c` | `1` |
| `LineType__c` | `"Base Fee"` |
| `ProrateFactor__c` | `100` |
| `UnitPrice__c` | `amt_billed` (user, 2026-10-22); blank → `0`, same as Petroleum |
| `Notes__c` | `location` (user, 2026-10-22) |

No `OwnerId`: the field doesn't exist on InvoiceLine__c (user, 2026-10-22). Sending a list-valued field to the Create gives the SOAP error "Unable to find a deserializer for the type common.api.soap.wsdl.QueryResult". (`vars.ownerId` was also a list until `InitOwnerIdElevator` was switched to `payload[0].Id`, user 2026-10-22.)

**Payment__c (designed and confirmed working in Studio 2026-10-22)** — `transform-payment-elevator-comp-lic.dwl`, after the InvoiceLine in the same `invoiceId != null` branch.

| Field | Source |
|---|---|
| `BusinessLicenseApplication__c` | `vars.blaId` |
| `Invoice__c` | `vars.invoiceId` |
| `Amount__c` | `amtreceived`; blank → `0` (draft) |
| `PaymentDate__c` | `payrecdate`; blank → 1/1/1900 (draft) |
| `ReceiptDate__c` | `payrecdate`; blank → 1/1/1900 (user, 2026-10-22) |
| `Payment_Method__c` | first filled of `check_no` → Check, `moneyord_no` → Money Order, `cashrecpt_no` → Cash, `credit_card` → Credit Card (draft) |
| `Payment_Status__c` | same rule as `InvoiceStatus__c`: `bill_or_pay` `P` → `"Completed"`; `bill_or_pay` blank and `deposit_date` filled → `"Completed"`; `B` or anything else → `"Pending"` (user, 2026-10-22) |
| `ReferenceNumber__c` | that check / money order / cash receipt number, decimal-stripped; none for credit card (draft) |
| `Notes__c` | five lines (user, 2026-10-22): `Location: <location>`, `Deposit Voucher: <deposit_voucher>`, `Deposit Date: <deposit_date>`, `Delinquent: <delinquent>`, `Printed Date: <ltr_printed_date>`; values as in the CSV, blank → label only. Confirmed working (2026-10-22) |

No `OwnerId` on Payment__c either (user, 2026-10-22). Jewelry and Petroleum did set `OwnerId` on both InvoiceLine__c and Payment__c and those loads worked, so the field apparently existed then (probably the earlier dp02 sandbox) and is gone in dp04 — most likely both are now master-detail children of Invoice__c, which takes away their own owner.

B rows still get a Payment__c, with status Pending (user, 2026-10-22).

| Invoice__c field | Source |
|---|---|
| `Account__c` | `vars.accountId` |
| `BusinessLicenseApplication__c` | `vars.blaId` |
| `DueDate__c` | `deposit_date` (Date) — same as Jewelry/Petroleum, draft |
| `InvoiceDate__c` | `invoice_date` (Date) — draft |
| `InvoiceStatus__c` | `bill_or_pay` `P` → `"Paid"`; `bill_or_pay` blank and `deposit_date` filled → `"Paid"`; `B` or anything else → `"Sent"` (user, 2026-10-22) |
| `Legacy_Invoice_Number__c` | `invoice_no`, decimal-stripped (user, 2026-10-22) |
| `OwnerId` | `vars.ownerId` |

**Open questions (Invoices)**:
- **Date sources** — `invoice_date` for InvoiceDate and `deposit_date` for DueDate are drafts; `payrecdate` is the other candidate.
- **Cutover "Sent" invoice** for Current accounts (section 4 pattern) — needed? If so it must be created after these, last per BLA.
- **`payrecdate` format** — assumed `M/d/yyyy`, same as `deposit_date`.

**Open questions (Business License)**:
- **What the `C` suffix on `license_type` means** (e.g. `3C`) — stripped for now (user, 2026-10-20).
- **`ESC_License_SubType__c`** — now set (2026-12-30). Still to check: its picklist values match the ones the transform sends.

**Confirmed working in Studio (2026-10-20)**, including the `LicensePermitNameId` Update on the BLA.
**Open questions (BLA)**:
- **Should `B` rows be excluded?** `bill_or_pay` answered (user, 2026-10-20): `B` = billed, not paid; `P` = billed and paid. Every matched row still counts as a payment for now, so a `B`-only license comes out Renewal, and a `B` row with a 2026 `deposit_date` would make it Approved. Filtering to `P` rows would only count actual payments. `comp_lic_renew` (the company-license renewal fee column) is another possible filter.
- **API name not yet checked** for Fee Payment Required — transform guesses `Fee_Payment_Required__c`. (`ApplicationCategory` confirmed by the user, 2026-10-20; the payment date field is `PaymentDate`, user, 2026-12-28.)
- **`AppliedDate` source** — the mapping says `null`, but Salesforce requires `AppliedDate` on BusinessLicenseApplication (user, 2026-10-20), so a null will fail the create. What should it come from? Candidates in `comp_lic`: `date_first_issued`, `date_entered`; or a placeholder like Petroleum's `|1900-01-01T12:00:00Z|`. It's a DateTime, so a real date would use the noon-UTC pattern (`T12:00:00Z`).
- **Payment Received Date** — answered (user, 2026-12-28): the field is `Payment_Received_Date__c`, set by a Salesforce Flow when the invoice is fully paid, so the transforms don't set it for now.

**Confirmed working in Studio (2026-10-20)**, including `InitLicenseTypeElevatorServiceCo` and the payment lookup. `ApplicationCategory` is a standard field (no `__c`).

**`InitOwnerIdElevator` sub-flow** (Studio-only, built by the user 2026-10-16) — resolves `vars.ownerId` by user name, so it survives a sandbox refresh the same way the record type lookup does:
```
Salesforce Query: SELECT Id FROM User WHERE Name = 'DLT Licensing System'
Set Variable: ownerId = #[payload[0].Id]
```
Use `payload[0].Id`, not `payload.Id`: the query returns a list, and `.Id` on a list gives back a list of Ids (`["005..."]`), which would fail as an `OwnerId` value. Defined once in this flow file; later Elevator flow files `Flow Reference` it rather than redefining it.

**Status gate (confirmed 2026-10-16)**: `comp_lic.status` has two values, `A` (Active) and `I` (Inactive). An Account is created only for Active rows (`status = "A"`), regardless of `SourceFileType` (Current or Historical). Inactive rows, and any row with an unexpected or blank status, are skipped and logged as `"Skipped - Status Not A"`, with the actual status value in `error_message` so the skip reasons can be tallied from the log. The comparison is exact and case-sensitive. That's safe because the import layer already trims every field, but if real data turns up a lowercase `a`, switch the test to `upper(...)`.

**`CleanupElevatorServiceCo` sub-flow** — same shape as `CleanupPetroleum`, minus file archiving:
```
→ Set Variable: logFilename = #["<Output Data>\ElevatorServiceCompany\Logs\import_log_elevator_complic_" ++ (now() as String {format: 'yyyyMMdd_HHmm'}) ++ ".csv"]
→ File Write: #[vars.logFilename], content (full script in the Content field, same as delete_log.csv):
    %dw 2.0
    output application/csv quoteValues=true
    ---
    (vars.logEntries default []) map (e, i) ->
        {LogSeq: i + 1, LoggedAt: e.LoggedAt,
         SourceKeyName: e.SourceKeyName, SourceKeyVal: e.SourceKeyVal,
         co_license_no: e.co_license_no default
             (if (e.SourceKeyName == "co_license_no") e.SourceKeyVal else null)} ++
        (e - "LoggedAt" - "SourceKeyName" - "SourceKeyVal" - "co_license_no") ++
        {SandboxName: "dp04", SFUserName: "Andrew", WorkUnit: "Elevator - CompLic"}
  (**`co_license_no` column (user, 2026-12-23)**: InvoiceLine__c and Payment__c entries use `Payment Tab Row`
  as their source key and carry `co_license_no` as an extra field. The CSV writer takes its columns from the
  first row, so the column is put on every row here, in a fixed spot after `SourceKeyVal`: entries keyed by
  `co_license_no` get it copied from `SourceKeyVal`, and entries with neither get blank. The other appends
  don't need changing.)
  (**Not `... as CSV`** — that fails in Studio with "unknown class CSV" (confirmed 2026-10-17); `as` only
  converts to DataWeave types like String/Number, not to a file format. The `output application/csv`
  line is what makes the result CSV text. Some older sections of this doc still show `as CSV` — treat
  those as shorthand, not working syntax.)
```
**Source files are moved to `Processed\` (decided 2026-10-19, replaces the earlier "not moved" note)**: each flow file owns its CSVs, and they won't be reused across Elevator flow files. `CleanupElevatorServiceCo` ends with:
```
→ Choice
    When #[not (vars.flowStopped default false)]:
        → File Move: <Output Data>\ElevatorServiceCompany\CompLic.csv → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true)
        → File Move: <Output Data>\ElevatorServiceCompany\company.csv  → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true)
        → File Move: <Output Data>\ElevatorServiceCompany\ESCLicenseFee.csv → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-21)
        → File Move: <Output Data>\ElevatorServiceCompany\ESCLateFee.csv    → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-21)
        → File Move: <Output Data>\ElevatorServiceCompany\PaymentSerialElevator.csv → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-26)
        → File Move: <Output Data>\ElevatorServiceCompany\ESCPermitFee.csv  → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-26)
        → File Move: <Output Data>\ElevatorServiceCompany\ElevatorLocationMap.csv → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-26)
        → File Move: <Output Data>\ElevatorServiceCompany\elevator.csv     → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-26)
        → File Move: <Output Data>\ElevatorServiceCompany\ESCOvertime.csv → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-27)
        → File Move: <Output Data>\ElevatorServiceCompany\ESCReinspectionFee.csv → <Output Data>\ElevatorServiceCompany\Processed\   (Overwrite: true; added 2026-12-27)
    Otherwise: (flow stopped on an error — leave the files in <Output Data>\ElevatorServiceCompany\ for investigation/rerun)
```
The flow error handler calls this same Cleanup, so it first sets `flowStopped = true`; otherwise a failed run would move the files away like a completed one. Every new source file this flow reads gets its own File Move here.

**Shared sub-flow names across flow files**: Mule flow/sub-flow names are app-wide, not per file. `InitAccountRecordTypeElevator` is defined once (in this flow file); a later Elevator flow file should `Flow Reference` it, not define its own copy (duplicate names fail at deploy). Per-source sub-flows carry the source in their name (`AddAccountElevatorServiceCo`, `CleanupElevatorServiceCo`) so they can't collide.

**Open for this flow**:
- **Contact `TitleType` permissions** — invalid-field error from Salesforce; need field access granted before it can be set (see Contact above).
- **Contact `TitleType` value** — the picklist (label Seniority Level) has no `"Other"` value in dp04, which is what Jewelry used. Which value to use, or whether `"Other"` gets added, is open (`dev-questions.md` #13).
- **Log key** — `co_license_no` is used as the log's `SourceKeyName`/`SourceKeyVal` as a provisional choice (the license-number column, closest to Petroleum's `licenseno`); not the same as deciding the business key for downstream objects, which is still open (see Open items).
- **Not yet built/tested in Studio.**

### Service Company sources imported from Excel (from the Access VBA, 2026-12-28)

Seven of the Access tables behind `ElevatorServiceCompanyFlow`'s CSVs are imported from three Excel workbooks in `Documents\Source Data\Elevator\`, by `ImportFeeSheets` in the Access database's `Helpers` module (one `ImportOneSheet strFile, table, sheet` call each). **The as-of date is the `yyyymmdd` prefix of the file name, so it will be different at cutover (user, 2026-12-28)** and the names in the macro need updating.

| Workbook (current name) | Sheet | Access table |
|---|---|---|
| `20261112 Elevator_Service_Payment_Classification.xlsx` | `1 ESC License Fee` | `ESCLicenseFee` |
| | `2 ESC Late Fee` | `ESCLateFee` |
| | `3 ESC 1pct Permit Fee` | `ESCPermitFee` |
| | `4 ESC Reinspection Fee` | `ESCReinspectionFee` |
| | `5 ESC Overtime` | `ESCOvertime` |
| `20261202_Permit_Payment_Serial_Elevator_Check v2.xlsx` | `Payment_Serial_Elevator` | `PaymentSerialElevator` |
| `20261216_Elevator_Distinct_Locations.xlsx` | `Elevator_Location_Map` | `ElevatorLocationMap` |

`ImportOneSheet` empties the table (`DELETE * FROM`), then appends the sheet with `DoCmd.TransferSpreadsheet` (field names in the first row). `On Error Resume Next` covers only the DELETE: if the delete fails (e.g. the table is open), no message shows and the import adds to the old rows, duplicating them. A missing workbook does stop with an error, but only after the table has been emptied.

**Replacement with logging (written 2026-12-28, not run)**: `access/ImportSources.bas` and `access/import-sources-setup.sql`. `ImportAllFiles` loads every source in `ImportFileList`, CSV or Excel (new `SourceType` / `SheetName` columns; a `*` in `FileName` picks the newest `yyyymmdd` file), and writes one `ConversionLog` row per table (run, file, sheet, rows deleted / imported, status, error). Replaces `ImportFeeSheets` and `ImportOneSheet`; a failed delete is now logged as an error, and a missing file leaves the table untouched.

The other sources (`comp_lic`, `company`, `elevator`, `payment`) come from the `.unl` files through the import layer. **Cutover check**: `PaymentSerialElevator` and `ESCPermitFee` come from different workbooks but are joined on `Payment Tab Row`; if that is a row position (assumed from the name), both workbooks must be built from the same payments extract or permits will pick up the wrong fee row.

### Service Company Invoices — new source `ESCLicenseFee` (started 2026-12-16)

**Service review items (user, 2026-12-30)** — from an earlier test load in dp04; same rules as the Permit review items table below.

| # | Item | Status | Owner | Notes |
|---|---|---|---|---|
| 1 | Business License ESC License SubType is null | Transform changed 2026-12-30; Studio not updated | Drew | `ESC_License_SubType__c` is set from `comp_lic.license_type` in `transform-business-license-elevator-comp-lic.dwl`. Still to check: the picklist values match |
| 2 | BLA Primary Owner | Transform changed 2026-12-30; Studio not updated | Drew | `PrimaryOwnerId` = `vars.contactId`, as for Jewelry |
| 3 | Invoice INV-001222 (2012-13) has a balance of -264 | Transform changed 2026-12-30; Studio not updated | Drew | The license fee row and late fee row are the same payment (same `Payment Tab Row`), and both carry the full 264 in `Amount Received`. Each got its own Payment (528) against lines of 240 + 24. Affects all 8 invoices that have both rows. Now one Payment per `Payment Tab Row` |

The service company BLA's Invoices, InvoiceLines and Payments will come from this new Access table in place of `payment.csv` (user, 2026-12-16). Each service company may also get one or more Permit BLAs, with their own Invoices, InvoiceLines and Payments, in `AddBLAElevatorServiceCoPermit` / `AddInvoiceElevatorServiceCoPermit` (user, 2026-12-22; not yet designed). Everything in this section is the Service set.

**All columns changed to Short Text (user, 2026-12-16)** in both `ESCLicenseFee` and `ESCLateFee`. The type columns in the two tables below show the original types and no longer apply. That removes the risk of `.00` suffixes and Date/Time export formats; the exported values are whatever text the table holds.

**Table definition (confirmed from Design View, 2026-12-16)**, 19 fields, no `SourceFileType` column:

| # | Field | Type | # | Field | Type |
|---|---|---|---|---|---|
| 1 | Payment Tab Row | Number | 11 | Payment Received Date | Short Text |
| 2 | RECNUMB | Number | 12 | License Fee Type | Short Text |
| 3 | Company Name | Short Text | 13 | Type Basis | Short Text |
| 4 | Co License No | Number | 14 | Fee Year (Invoice) | Number |
| 5 | Invoice No | Number | 15 | Expected Amount | Number |
| 6 | Invoice Date | Short Text | 16 | Amount To Convert | Number |
| 7 | Location | Short Text | 17 | Variance (Convert ? Expected) | Short Text |
| 8 | Amount Billed | Number | 18 | Note | Short Text |
| 9 | Amount Received | Number | | | |
| 10 | Paid Status | Short Text | | | |

Field 17's name has a character that showed as `?` in the capture (probably a dash or minus sign); check it in the exported CSV header.

**Second source — `ESCLateFee` (confirmed from Design View, 2026-12-16)**: also for the service company BLA's invoices and payments (user). 20 fields, no `SourceFileType` column:

| # | Field | Type | # | Field | Type |
|---|---|---|---|---|---|
| 1 | Payment Tab Row | Number (Long Integer) | 11 | Payment Received Date | Short Text |
| 2 | RECNUMB | Number | 12 | Late Fee Source | Short Text |
| 3 | Company Name | Short Text | 13 | Original Invoice No | Short Text |
| 4 | Co License No | Number | 14 | Original Invoice Found? | Short Text |
| 5 | Invoice No | Number | 15 | Original Invoice Date | Short Text |
| 6 | Invoice Date | **Date/Time** | 16 | Original Invoice Location | Short Text |
| 7 | Location | Short Text | 17 | Expected Late Fee | Number |
| 8 | Amount Billed | Number | 18 | Amount To Convert | Number |
| 9 | Amount Received | Number | 19 | Variance | Short Text |
| 10 | Paid Status | Short Text | 20 | Note | Short Text |

Fields 1–11 match `ESCLicenseFee`'s.

**Late fees (user, 2026-12-16)**: a late fee goes on the same Invoice as the license fee when they match by invoice number. A company can have late fees with no license fee; then an Invoice is created with only the late fee lines and their payments. **Match column (user, 2026-12-16)**: `ESCLateFee.Invoice No` = `ESCLicenseFee.Invoice No` (not `Original Invoice No`). Unmatched late fees are grouped one Invoice per distinct `Invoice No` (assumed, follows from the match column; not yet confirmed).

**Invoice structure (user, 2026-12-16)**: an `Invoice No` appears on at most one `ESCLicenseFee` row per company, so each Invoice has at most one license fee line, plus any matching late fee lines. **Every row (license fee or late fee) gets its own InvoiceLine**, and there is **one Payment per `Payment Tab Row`** (changed 2026-12-30, was one per row; see Service review item 3), paid or not. Payment `Payment_Status__c`: `Paid Status` `P` → `"Completed"`, `O` → `"Sent"` (user, 2026-12-16). Invoice `InvoiceStatus__c` follows its Payments (user, 2026-12-16): `"Paid"` when every line's `Paid Status` is `P`, otherwise `"Sent"` (same two values the current Invoice transform uses). **Special case, delinquent payment with no late fee row (user, 2026-12-16)**: when `Note` = `delq_pmt flag set; no late fee on this invoice` (seen in `ESCLicenseFee`), the amount billed is 240 but the amount paid is 264, and there's no matching `ESCLateFee` row. Create **one Invoice, one Payment of 264, and two InvoiceLines: 240 (license fee) and 24 (late fee)**. **Decided (user, 2026-12-16)**: the rule applies when `Note` **starts with `delq_pmt`**; the late fee line = `Amount Received` − `Amount Billed` (24 in the 240/264 case). A row whose difference isn't positive is logged, not given a late fee line.

**Invoice__c mapping (in progress, user 2026-12-16)** — `transform-invoice-elevator-comp-lic.dwl`, rewritten for the new sources (the `payment.csv` version is in git history). Invoice-level values come from the license fee row, or the first late fee row for a late-fee-only invoice. Input `vars.invoiceGroup` = `{ invoiceNo, licenseRow, lateRows }` (see Grouping below).

| Field | Value |
|---|---|
| `Account__c` | `vars.accountId` |
| `BusinessLicenseApplication__c` | `vars.blaId` |
| `DueDate__c` | `Invoice Date` (as below) + 30 days; blank `Invoice Date` → `Payment Received Date` |
| `InvoiceDate__c` | `Invoice Date`: the license fee row's first; if it's blank (or there's no license row), the first late fee row's that has one (user, 2026-12-16). Null when all are blank |
| `InvoiceStatus__c` | `"Paid"` when `Paid Status` = `P` on every row of the invoice (license fee and late fees), otherwise `"Sent"` (user, 2026-12-16) |
| `Legacy_Invoice_Number__c` | `Invoice No` (trimmed, decimal-stripped); blank → null (user, 2026-12-16) |
| `OwnerId` | `vars.ownerId` (user, 2026-12-16) |

**Match key (user, 2026-12-16)**: fee rows match the service company on **`RECNUMB` only**. The fee tables have no `SourceFileType`, so if the same `recnumb` is on both a Current and a Historical `comp_lic` row, both Accounts' BLAs would get the same invoices; check whether that happens in the data.

**CSV files (user, 2026-12-21)**: `ESCLicenseFee` is exported to `<Output Data>\ElevatorServiceCompany\ESCLicenseFee.csv` and `ESCLateFee` to `<Output Data>\ElevatorServiceCompany\ESCLateFee.csv`, with a header row of the Access field names unchanged (spaces included). Both are read in the main flow before the `For Each` and moved to `Processed\` by `CleanupElevatorServiceCo` (see the flow structure and Cleanup above).

**Grouping (drafted 2026-12-16, not built)**:
- `transform-esc-fee-lookup-elevator.dwl`, run once per fee table after its File Read in the main flow → `vars.escLicenseByRecnumb`, `vars.escLateByRecnumb` (rows grouped by `RECNUMB`).
- `transform-invoice-groups-elevator-comp-lic.dwl`, per company → the list of `{ invoiceNo, licenseRow, lateRows }` that `AddInvoiceElevatorServiceCoService` For Eaches over (loop variable `invoiceGroup`), already in creation order.

**`AddInvoiceElevatorServiceCoService` sub-flow, new version (2026-12-21, not built)** — replaces the `payment.csv` version (superseded section above). Same call site and gate as before: from the main flow's per-row loop, right after `AddBLAElevatorServiceCoService`, when `vars.blaId != null`. The old InvoiceLine__c/Payment__c steps were taken out (user removed that Choice in Studio, 2026-12-22), since their transforms read `vars.paymentRow` (payment.csv columns). The new Choice below replaces them (structure and logging decided 2026-12-23; mapping decided 2026-12-23, see the tables after the log step; transforms rewritten, not tested).
```
Sub-flow: AddInvoiceElevatorServiceCoService
→ Transform Message (transform-invoice-groups-elevator-comp-lic.dwl)   (this company's invoices, oldest first)
→ Set Variable: invoiceGroups = #[payload]
→ For Each (Collection: #[vars.invoiceGroups])
    → Set Variable: invoiceGroup = #[payload]   (NOT row — vars.row is still the comp_lic row)
    → Set Variable: invoiceId = #[null]
    → Transform Message (transform-invoice-elevator-comp-lic.dwl)
    → Salesforce Create Invoice__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
      object: "Invoice__c"; sets invoiceId] (SourceKeyName: "co_license_no", SourceKeyVal: vars.row.co_license_no)
    → Choice
        When #[vars.invoiceId != null]:
            → Transform Message (transform-invoiceline-elevator-comp-lic.dwl)   ({ records, srcKeys }: one line
              per fee row, plus the delq_pmt late line)
            → Set Variable: invoiceLineSrc = #[payload.srcKeys]
            → Set Variable: logEntries = (vars.logEntries default []) ++ ((payload.warnings default []) map (w) -> {
                  LoggedAt: now() as String {format: "yyyy-MM-dd HH:mm:ss"},
                  SourceKeyName: "Payment Tab Row", SourceKeyVal: w.key, co_license_no: vars.row.co_license_no,
                  object: "InvoiceLine__c", status: "Warning - delq_pmt No Late Fee", salesforce_id: null,
                  error_code: null, error_message: w.message })   (usually adds nothing)
            → Salesforce Create InvoiceLine__c (Records: #[payload.records]) → [List log pattern → logEntries,
              object: "InvoiceLine__c"; results in invoiceLineResults; per-record key below]
            → Transform Message (transform-payment-elevator-comp-lic.dwl)   ({ records, srcKeys }: one Payment
              per Payment Tab Row)
            → Set Variable: paymentsSrc = #[payload.srcKeys]
            → Salesforce Create Payment__c (Records: #[payload.records]) → [List log pattern → logEntries,
              object: "Payment__c"; results in paymentResults; per-record key below]
        Otherwise: (skip — Invoice failed, InvoiceLine/Payment not attempted)
```
**InvoiceLine/Payment: one Create per list, logged per record (user, 2026-12-23)**. Salesforce returns one result per record, in the order sent, so each line and payment gets its own log entry. Records in a list don't roll back together: one failing doesn't stop the others. The source key is the fee row's **`Payment Tab Row`**, with `co_license_no` added as its own column (user, 2026-12-23). Each transform outputs `{ records, srcKeys }`: `records` is the list for the Create, and `srcKeys` is the matching list of each record's `Payment Tab Row`, in the same order (a Salesforce Create rejects unknown fields, so the key can't ride on the record itself). The log step pairs result `i` with `srcKeys[i]`. The delq_pmt late line shares its license row's `Payment Tab Row`; it's told apart by being the second InvoiceLine entry with that key. Log step (InvoiceLine shown; Payment is the same with `paymentResults`, `paymentsSrc` and `"Payment__c"`):
```
Set Variable: logEntries = (vars.logEntries default []) ++ ((vars.invoiceLineResults default []) map (r, i) -> {
    LoggedAt: now() as String {format: "yyyy-MM-dd HH:mm:ss"},
    SourceKeyName: "Payment Tab Row",
    SourceKeyVal: vars.invoiceLineSrc[i],
    co_license_no: vars.row.co_license_no,
    object: "InvoiceLine__c",
    status: if (r.success) "Success" else "Failed",
    salesforce_id: r.id,
    error_code: r.errorCode,
    error_message: r.errorMessage
})
```

**InvoiceLine__c (user, 2026-12-23; not tested)** — `transform-invoiceline-elevator-comp-lic.dwl`, rewritten for the fee tables (the payment.csv version is in git history). Lines in order: the license fee row, its delq_pmt late line if any, then the late fee rows.

| Field | Source |
|---|---|
| `Invoice__c` | `vars.invoiceId` |
| `Quantity__c` | `1` |
| `LineType__c` | `"Base Fee"` for the license fee row, `"Late Fee"` for late fee rows and the delq_pmt late line (user, 2026-12-23) |
| `ProrateFactor__c` | `100` |
| `UnitPrice__c` | `Amount To Convert` (user, 2026-12-23); blank → `0`. Also for a delq_pmt row's Base Fee line (confirmed, user 2026-12-24). delq_pmt late line: `Amount Received` − `Amount Billed` |
| `Notes__c` | `Location` |

**Payment__c (user, 2026-12-23; not tested)** — `transform-payment-elevator-comp-lic.dwl`, rewritten the same way. One per `Payment Tab Row` (2026-12-30), so a license fee and late fee row from the same payment share one; a delq_pmt row gets one Payment of the full `Amount Received`.

| Field | Source |
|---|---|
| `BusinessLicenseApplication__c` | `vars.blaId` |
| `Invoice__c` | `vars.invoiceId` |
| `Amount__c` | `Amount Received`; blank → `0` |
| `PaymentDate__c` / `ReceiptDate__c` | `Payment Received Date`; blank → 1/1/1900 (user, 2026-12-23) |
| `Payment_Status__c` | `Paid Status` `P` → `"Completed"`, `O` → `"Sent"` (user, 2026-12-16); anything else → `"Sent"` (assumed) |
| `Payment_Method__c` / `ReferenceNumber__c` | same rules as the old design: first filled of `check_no` → Check, `moneyord_no` → Money Order, `cashrecpt_no` → Cash, `credit_card` → Credit Card; reference = that number, decimal-stripped |
| `Notes__c` | five lines as before: `Location`, `Deposit Voucher`, `Deposit Date`, `Delinquent`, `Printed Date` |

**Payment table columns added to both fee CSVs (user, 2026-12-23, not yet done)**: the payment method and notes fields are in the `payment` table, so the user will join it onto `ESCLicenseFee` and `ESCLateFee` in Access by invoice number and add `check_no`, `moneyord_no`, `cashrecpt_no`, `credit_card`, `deposit_voucher`, `deposit_date`, `delinquent`, `ltr_printed_date` (names assumed to match payment.csv). Until then they read as blank. If one invoice number matches more than one payment row, the join repeats the fee row, so check for that.

A company with no fee rows gets an empty list, so the For Each runs zero times and no Invoice is created; nothing is logged for that case.

**Order (user, 2026-12-16)**: a company's Invoices are created in `Invoice Date` order, oldest first. The grouping transform sorts the groups by the same `Invoice Date` rule as `InvoiceDate__c`; a blank `Invoice Date` sorts by `Payment Received Date` instead, and a group with both blank sorts first (same 1/1/1900 default as the old invoices) — the blank-date handling is assumed, not yet confirmed.

`FeeBreakdown__c` (long text, JSON of the fees): on hold until the user confirms the JSON shape (2026-12-16). More fields to follow from the user. Date format in the fee tables isn't confirmed since they became Short Text, so the transform accepts `M/d/yyyy` or `yyyy-MM-dd` and drops any time part. InvoiceLine/Payment mapping: waiting on details from the user.

**Export scope (user, 2026-12-20)**: the Access table `CompLicExportCandidates` scopes which service companies are exported, same pattern as the other work units' `ExportCandidates` tables (section 0). Columns: `recnumb`, `name`, `SourceFileType`, `status`, `IsExported`, `IsComplete` (user, 2026-12-20/21). `status` is assumed to be `comp_lic.status`, not confirmed; the flow creates an Account only for `status = "A"` and logs the rest as `Skipped - Status Not A`.
- `IsExported`: `1` = include the record in the export, `0` = don't.
- `IsComplete`: starts at `0`; set by hand after each batch to `1` if it succeeded, or another value (e.g. `2`, `3`) for an issue to come back to.
- `ESCLicenseFee` (about 700 rows) and `ESCLateFee` (under 30 rows) are **not** filtered by `IsExported` for now; both are exported in full every run. The flow looks fees up by `RECNUMB` per `comp_lic` row, so rows for companies outside the batch are ignored.

**Open (both tables)**: InvoiceLine__c / Payment__c mapping. `payment.csv` is no longer read (user, 2026-12-21): the BLA's Status, ApplicationType, AmountPaid and PaymentDate now come from `ESCLicenseFee`. Field names have spaces, so DataWeave reads them quoted, e.g. `row."Invoice No"`.

### Service Company Permit BLAs — `AddBLAElevatorServiceCoPermit` / `AddInvoiceElevatorServiceCoPermit` (started 2026-12-24)

**Permit review items (user, 2026-12-30)** — from reviewing the test-loaded accounts in dp04. When one closes, update the field mapping below and set its status here; notes that need no change stay, marked "No change".

| # | Item | Status | Owner | Notes |
|---|---|---|---|---|
| 1 | BLA Applicant (`Applicant__c` in the notes; API name to confirm) | Waiting | Bobby (check with team) | Shows the user who runs the load. The transform doesn't set it, so it may be a Salesforce default |
| 2 | BLA `AppliedDate` | Waiting | Bobby (check with RI) | Can it default to a field instead of 1900-01-01? It affects Days Aged. The Service BLA has the same placeholder |
| 3 | BLA Vertical Device (API name to confirm) | Blocked: devices not loaded yet | Drew | Optional field, set by serial number. Needs the device load first, then a serial number → device Id lookup |
| 4 | Payments with no serial number | Open: rules needed | Drew | Their BLAs and related records must be converted too, just without the Vertical Device. Today `transform-payment-serial-lookup-elevator.dwl` drops every row whose `Result` isn't "Found in Elevator". To decide: which other `Result` values to convert, and the Business License `Name` / `Legacy_License_Number__c` without a serial. Site address, license dates and device answers would be blank |
| 5 | BLA Primary Owner | Transforms changed 2026-12-30; Studio not updated | Drew | `PrimaryOwnerId` = `vars.contactId`, as for Jewelry, in both Permit versions. Needs the `contactId` reset per company. The Service BLA gets it too (Service review item 2) |
| 6 | Business License Issue / Expiration Date are null | Investigate | Drew | Already mapped from `elevator.last_insp_date`, so either that date is blank or the lookup missed. If a serial repeats in `elevator.csv`, the first row is used even when its date is blank. Next: check one affected serial in Access |

The Permit set of BLAs, Invoices, InvoiceLines and Payments (see Service vs Permit in the Naming note below). **New sources (user, 2026-12-24)**: `elevator.csv`, `PaymentSerialElevator.csv` and `ESCPermitFee.csv`, all read by `ElevatorServiceCompanyFlow` (each gets a Cleanup File Move).

- **`elevator.csv`**: the same `elevator_Raw` export as the device flow (72 columns plus `SourceFileType`, all Short Text; column list in the import layer section). Re-checked from Design View 2026-12-24, unchanged.
- **`PaymentSerialElevator.csv`**: Access table `PaymentSerialElevator` (user's casing, 2026-12-24). Definition from Design View (2026-12-24), 19 fields. **All columns changed to Short Text (user, 2026-12-24)**; the types below are the originals and no longer apply:

| # | Field | Type | # | Field | Type |
|---|---|---|---|---|---|
| 1 | Payment Tab Row | Number | 11 | Serial No | Number |
| 2 | Payment_Lic Row | Number | 12 | Serial Source | Short Text |
| 3 | RECNUMB (Comp_Lic) | Number | 13 | Serials On Payment | Number |
| 4 | Company Name | Short Text | 14 | Allocated Amount | Number |
| 5 | Co License No | Number | 15 | Serial in Elevator? | Short Text |
| 6 | Invoice No | Number | 16 | Elevator Records (COUNTIF) | Number |
| 7 | Invoice Date | Date/Time | 17 | Elevator RECNUMB | Short Text |
| 8 | Location | Short Text | 18 | Elevator Co License No | Short Text |
| 9 | Amount Billed | Number | 19 | Result | Short Text |
| 10 | new_install | Number | | | |

  **Exported through the query `PaymentSerialElevatorOutput` (user, 2026-12-24)**, which renames the columns to plain names; the CSV is still `PaymentSerialElevator.csv`. CSV header, in order (`table field` → CSV column):

| Table field | CSV column | Table field | CSV column |
|---|---|---|---|
| Payment Tab Row | `PaymentTabRow` | Serial No | `SerialNo` |
| Payment_Lic Row | `PaymentLicRow` | Serial Source | `SerialSource` |
| RECNUMB (Comp_Lic) | `RecnumbCompLic` | Serials On Payment | `SerialsOnPayment` |
| Company Name | `CompanyName` | Allocated Amount | `AllocatedAmount` |
| Co License No | `CoLicenseNo` | Serial in Elevator? | `SerialInElevator` |
| Invoice No | `InvoiceNo` | Elevator Records (COUNTIF) | `ElevatorRecords` |
| Invoice Date | `InvoiceDate` | Elevator RECNUMB | `ElevatorRecnumb` |
| Location | `Location` | Elevator Co License No | `ElevatorCoLicenseNo` |
| Amount Billed | `AmountBilled` | Result | `Result` |
| new_install | `new_install` | | |

  DataWeave reads these unquoted, e.g. `row.RecnumbCompLic`. (`ESCLicenseFee`/`ESCLateFee` keep their spaced names; `ESCPermitFee` is renamed the same way, see below.)
- **`ESCPermitFee.csv`**: Access table `ESCPermitFee`. Definition from Design View (2026-12-24), 11 fields, all Short Text, no `SourceFileType`: `Payment Tab Row`, `RECNUMB`, `Company Name`, `Co License No`, `Invoice No`, `Invoice Date`, `Location`, `Amount Billed`, `Amount Received`, `Paid Status`, `Payment Received Date` — the same fields and order as fields 1–11 of `ESCLicenseFee`/`ESCLateFee`, so `feeDate`/`feeAmount` and the Service invoice grouping rules can be reused. No `License Fee Type`, `Note` or `Amount To Convert`. **Exported through the query `ESCPermitFeeOutput` (user, 2026-12-24)**, which renames the columns; the CSV is still `ESCPermitFee.csv`. CSV header, in order: `PaymentTabRow, RECNUMB, CompanyName, CoLicenseNo, InvoiceNo, InvoiceDate, Location, AmountBilled, AmountReceived, PaidStatus, PaymentReceivedDate` (`RECNUMB` and `Location` unchanged). So the Permit transforms use these names, not the spaced names the Service fee transforms use (e.g. `row.PaymentReceivedDate`, not `row."Payment Received Date"`).

**Permit BLA (user, 2026-12-26; built in Studio 2026-12-26 with InitLicenseTypeVerticalDevice, the three File Reads and Cleanup moves, and the site address; not yet run)** — **one Permit BLA per `PaymentSerialElevator` row with `Result` = `"Found in Elevator"`**, matched to the service company on `RecnumbCompLic` = `comp_lic.recnumb`. Its payment date comes from the `ESCPermitFee` row with the same `PaymentTabRow`.

```
Sub-flow: InitLicenseTypeVerticalDevice   (called right after InitLicenseTypeElevatorServiceCo)
→ Salesforce Query: SELECT Id, Name FROM RegulatoryAuthorizationType
      WHERE Name = 'Install/Modernize Vertical Device Permit' AND Application_Type__c = 'New'
→ Set Variable: licenseTypeIdVerticalDevice = #[payload[0].Id]

Sub-flow: InitAssessmentQuestionVersionVerticalDevice   (called after InitAssessmentQuestionVersionElevator; added 2026-12-27, in Studio 2026-12-27, not run)
→ Salesforce Query:
    SELECT Id, Name, QuestionText, DataType, VersionNumber, AssessmentQuestion.DeveloperName
    FROM AssessmentQuestionVersion
    WHERE Name LIKE 'VDEV%' AND Status = 'Active'
    ORDER BY Name, VersionNumber
→ Transform Message (transform-aqv-lookup-elevator.dwl — reused; keyed by Name and DeveloperName, latest version wins)
→ Set Variable: aqvMapVerticalDevice = #[payload]

Sub-flow: AddBLAElevatorServiceCoPermit   (from the main flow's accountId gate, after the Service BLA and invoices)
→ Transform Message (transform-permit-rows-elevator-comp-lic.dwl)   (this company's permit rows; may be empty)
→ Set Variable: permitRows = #[payload]
→ For Each (Collection: #[vars.permitRows])
    → Set Variable: permitRow = #[payload]   (NOT row — vars.row is still the comp_lic row)
    → Set Variable: permitBlaId = #[null]
    → Transform Message (transform-aqr-questions-permit-elevator-comp-lic.dwl)   (the 18 VDEV answers)
    → Set Variable: permitAqrQuestions = #[payload]
    → Transform Message (transform-bla-permit-elevator-comp-lic.dwl)   (reads vars.permitAqrQuestions for Omni_JSON_Data__c)
    → Salesforce Create BusinessLicenseApplication (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
      object: "BusinessLicenseApplication (Permit)"; sets permitBlaId]
      (SourceKeyName: "SerialNo", SourceKeyVal: vars.permitRow.SerialNo, co_license_no: vars.row.co_license_no)
    → Choice
        When #[vars.permitBlaId != null]:
            → Set Variable: permitBusinessLicenseId = #[null]
            → Transform Message (transform-business-license-permit-elevator-comp-lic.dwl)
            → Salesforce Create BusinessLicense (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
              object: "BusinessLicense (Permit)"; sets permitBusinessLicenseId; same SerialNo key]
            → Choice
                When #[vars.permitBusinessLicenseId != null]:
                    → Transform Message (transform-bla-permit-license-update-elevator.dwl)
                    → Salesforce Update BusinessLicenseApplication (Records: #[[payload]]) → [Result & Log
                      Pattern → logEntries, object: "BusinessLicenseApplication (Permit LicensePermitNameId)"]
                Otherwise: (skip — Business License failed, LicensePermitNameId not set)
            → Set Variable: permitAssessmentId = #[null]
            → Transform Message (transform-assessment-permit-elevator-comp-lic.dwl)
            → Salesforce Create Assessment (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
              object: "Assessment (Permit)"; sets permitAssessmentId; same SerialNo key]
            → Choice
                When #[vars.permitAssessmentId != null]:
                    → Transform Message (transform-aqr-permit-elevator-comp-lic.dwl — list of 18, mapped from vars.permitAqrQuestions)
                    → Salesforce Create AssessmentQuestionResponse (Records: #[payload]) → [List log pattern →
                      logEntries, object: "AssessmentQuestionResponse (Permit)"; SerialNo key]
                Otherwise: (skip — Permit Assessment failed)
            → Flow Reference: AddInvoiceElevatorServiceCoPermit   (no Permit ContentNote)
        Otherwise: (skip — Permit BLA failed)
```

```
Sub-flow: AddInvoiceElevatorServiceCoPermit   (per Permit BLA; one Invoice, since each permit row is one serial)
→ Set Variable: permitInvoiceId = #[null]
→ Transform Message (transform-invoice-permit-elevator-comp-lic.dwl)
→ Salesforce Create Invoice__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
  object: "Invoice (Permit)"; sets permitInvoiceId; SerialNo key, co_license_no: vars.row.co_license_no]
→ Choice
    When #[vars.permitInvoiceId != null]:
        → Transform Message (transform-invoiceline-permit-elevator-comp-lic.dwl)   (one line)
        → Salesforce Create InvoiceLine__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
          object: "InvoiceLine (Permit)"; SerialNo key]
        → Transform Message (transform-payment-permit-elevator-comp-lic.dwl)   (one payment)
        → Salesforce Create Payment__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
          object: "Payment (Permit)"; SerialNo key]
    Otherwise: (skip — Permit Invoice failed)
```
**Batch version (user, 2026-12-29; not built in Studio)** — `AddBLAElevatorServiceCoPermitBatch` replaces `AddBLAElevatorServiceCoPermit` and `AddInvoiceElevatorServiceCoPermit` above. One company had 538 permits at 8 Salesforce calls each (about 4,300); in batches of 50 it's 12 calls per batch, about 132. Same mappings: a local test on made-up rows (DataWeave 2.9, 2026-12-29) gave the same records as the one-at-a-time transforms. The old sub-flows stay until this one is tested; only the main flow's Flow Reference changes.

`vars.permitItems` = the batch's permits, `{ row, serialNo, questions, blaId, licenseId, assessmentId, invoiceId }`. `vars.permitSent` = the items in the next call. Every transform and log step reads `permitSent`, so record *i*, result *i* and item *i* always line up.
```
Sub-flow: AddBLAElevatorServiceCoPermitBatch   (in its own file, ElevatorServiceCompanyPermitBatch.xml; uses the existing Salesforce_Config)
→ Transform Message (transform-permit-rows-elevator-comp-lic.dwl)   (existing)
→ Set Variable: permitRows = #[payload]
→ For Each (Collection: #[vars.permitRows], Batch Size: 50)
    → Transform Message (transform-permit-items-batch-elevator-comp-lic.dwl)
    → Set Variable: permitSent = #[payload]
    → Transform Message (transform-bla-permit-batch-elevator-comp-lic.dwl)
    → Salesforce Create BusinessLicenseApplication (Records: #[payload]) → [Batch steps: "BLA (permit)", field "blaId"]
    → Set Variable: permitItems = #[(vars.permitItems default []) filter ($.blaId != null)]   (failed BLAs drop out here)
    → Choice
        When #[!isEmpty(vars.permitItems)]:
            → Set Variable: permitSent = #[vars.permitItems]
            → Transform Message (transform-business-license-permit-batch-elevator-comp-lic.dwl)
            → Salesforce Create BusinessLicense (Records: #[payload]) → [Batch steps: "Business License (permit)", field "licenseId"]
            → Set Variable: permitSent = #[(vars.permitItems default []) filter ($.licenseId != null)]
            → Choice
                When #[!isEmpty(vars.permitSent)]:
                    → Transform Message (transform-bla-permit-license-update-batch-elevator.dwl)
                    → Salesforce Update BusinessLicenseApplication (Records: #[payload])
                      → [Batch steps 1 and 2 only: "Business License App Update Permit LicensePermitNameId"]
            → Set Variable: permitSent = #[vars.permitItems]
            → Transform Message (transform-assessment-permit-batch-elevator-comp-lic.dwl)
            → Salesforce Create Assessment (Records: #[payload]) → [Batch steps: "Assessment (Permit)", field "assessmentId"]
            → Set Variable: permitSent = #[(vars.permitItems default []) filter ($.assessmentId != null)]
            → Transform Message (transform-aqr-permit-batch-elevator-comp-lic.dwl)   (list of { serialNo, record })
            → For Each (Collection: #[payload], Batch Size: 200)   (runs zero times on an empty list)
                → Set Variable: permitSent = #[payload]
                → Salesforce Create AssessmentQuestionResponse (Records: #[payload map $.record])
                  → [Batch steps 1 and 2 only: "Assessment Question Response (Permit)"]
            → Set Variable: permitSent = #[vars.permitItems]
            → Transform Message (transform-invoice-permit-batch-elevator-comp-lic.dwl)
            → Salesforce Create Invoice__c (Records: #[payload]) → [Batch steps: "Invoice (Permit)", field "invoiceId"]
            → Set Variable: permitSent = #[(vars.permitItems default []) filter ($.invoiceId != null)]
            → Choice
                When #[!isEmpty(vars.permitSent)]:
                    → Transform Message (transform-invoiceline-permit-batch-elevator-comp-lic.dwl)
                    → Salesforce Create InvoiceLine__c (Records: #[payload]) → [Batch steps 1 and 2 only: "InvoiceLine (Permit)"]
                    → Transform Message (transform-payment-permit-batch-elevator-comp-lic.dwl)
                    → Salesforce Create Payment__c (Records: #[payload]) → [Batch steps 1 and 2 only: "Payment (Permit)"]
```
**Batch steps** (after each Create/Update; helpers in `usermodules/Batch.dwl`):
```
1. Set Variable: permitResults = #[%dw 2.0
   import batchResults from usermodules::Batch
   output application/java
   ---
   batchResults(payload)]
2. Set Variable: logEntries = #[%dw 2.0
   import batchLog from usermodules::Batch
   output application/java
   ---
   (vars.logEntries default []) ++ batchLog(vars.permitSent, vars.permitResults, "<object name>", vars.row.co_license_no)]
3. Set Variable: permitItems = #[%dw 2.0
   import withIds from usermodules::Batch
   output application/java
   ---
   withIds(vars.permitSent, vars.permitResults, "<field>")]
```
If a Salesforce trigger hits a limit, the error is on the records in that batch: lower the Batch Size (25, then 10).

`permitBlaId` rather than `blaId`, so the Permit loop can't change the Service BLA's Id. Log key `SerialNo` because one `PaymentTabRow` can be split across several serials (several rows), so it isn't unique here (proposed, not confirmed).

| Field | Source |
|---|---|
| `AccountId` | `vars.accountId` |
| `Status` | `"Approved"` |
| `ApplicationType` | `"New"` |
| `ApplicationCategory` | `"Basic"` |
| `Category` | `"License"` |
| `AppliedDate` | placeholder `|1900-01-01T12:00:00Z|`, same as the Service BLA (assumed: the field is required) |
| `LicenseTypeId` | `vars.licenseTypeIdVerticalDevice` (`InitLicenseTypeVerticalDevice`) |
| `Fee_Payment_Required__c` | `true` |
| `AmountPaid` | `AllocatedAmount` (`feeAmount`) |
| `PaymentDate` (Date/Time) | `ESCPermitFee.PaymentReceivedDate` of the row with the same `PaymentTabRow` (`feeDate`), as noon UTC (`noonUtc`); null with no match. `Payment_Received_Date__c` is not set, as on the Service BLA (user, 2026-12-28) |
| `Trade__c` | `"Elevator"` |
| `Omni_JSON_Data__c` | AnswerList JSON from `vars.permitAqrQuestions`, same shape as the Service BLA (user, 2026-12-27) |
| `SiteStreet`/`SiteCity`/`SiteStateCode`/`SitePostalCode`/`SiteCountryCode` | the elevator's converted location (spec BHJ 2026.12.07): the `ElevatorLocationMap` row whose `serial_no` = `SerialNo` (first match, user 2026-12-26) → `street_address`, `city`, `upper(state)`, `padZip(zip)`, `"US"`; all null with no match |
| `PrimaryOwnerId` | `vars.contactId`, the Contact created for this company (user, 2026-12-30); null when it has none (no single `company` match, no `respparty`, or the Create failed) |
| `OwnerId` | `vars.ownerId` |

No `Description` for now (user, 2026-12-26).

Transforms: `transform-payment-serial-lookup-elevator.dwl`, `transform-permit-fee-lookup-elevator.dwl` and `transform-location-map-lookup-elevator.dwl` (main flow, once each), `transform-permit-rows-elevator-comp-lic.dwl` and `transform-bla-permit-elevator-comp-lic.dwl` (per company / per permit row). The Permit BLA's site address comes from `ElevatorLocationMap.csv`; `elevator.csv` is read only for the Permit Business License's dates. The payment date stays joined on `PaymentTabRow` (user, 2026-12-26), though the spec says Invoice number.

**Permit BLAs also get (user, 2026-12-26)** a Business License, an Assessment with AQRs, and Invoices / InvoiceLines / Payments (`AddInvoiceElevatorServiceCoPermit`), all keyed off `permitBlaId`. No ContentNote for Permit (user, 2026-12-27).

**Permit Invoice (spec BHJ 2026.12.04; user, 2026-12-27; in Studio 2026-12-28, not run)** — `transform-invoice-permit-elevator-comp-lic.dwl`, one per Permit BLA (one per `PaymentSerialElevator` row). API names reused from the Service invoice. Not set: Balance Due (formula), Total Amount and Payments Received (roll-ups), Name (autonumber), Fee Breakdown (skipped, same as Service).

| Field | Source |
|---|---|
| `Account__c` | `vars.accountId` |
| `BusinessLicenseApplication__c` | `vars.permitBlaId` |
| `Billing_Type__c` | `"Permit Fee (1%)"` (user, 2026-12-27) |
| `DueDate__c` | `InvoiceDate` (`feeDate`), no offset (spec; user, 2026-12-27) |
| `InvoiceDate__c` | `InvoiceDate` (`feeDate`) |
| `InvoiceStatus__c` | `ESCPermitFee.PaidStatus` of the row with the same `PaymentTabRow`: `P` → `"Paid"`, anything else → `"Sent"` (user, 2026-12-27) |
| `Legacy_Invoice_Number__c` | `InvoiceNo`, decimal-stripped; blank → null |
| `OwnerId` | `vars.ownerId` |

**Permit InvoiceLine (spec BHJ 2026.12.14; user, 2026-12-27; in Studio 2026-12-28, not run)** — `transform-invoiceline-permit-elevator-comp-lic.dwl`, one per Permit Invoice. Not set: Invoice Line Name (autonumber), Amount (Salesforce formula `Quantity__c * UnitPrice__c`), Net Amount (formula), OwnerId (no such field).

| Field | Source |
|---|---|
| `Invoice__c` | `vars.permitInvoiceId` |
| `Quantity__c` | `1` |
| `LineType__c` | `"Base Fee"` for now: the spec says Registration Fee, which isn't a picklist value yet (user, 2026-12-27; to change later) |
| `ProrateFactor__c` | `100` |
| `UnitPrice__c` | `AllocatedAmount` (`feeAmount`; blank → 0) |
| ~~`ReferenceNumber__c`~~ | **not set**: InvoiceLine__c has no such field (`No such column` in the 2026-12-29 test). It's on Payment__c |
| `Notes__c` | `Location` |

**Permit Payment (spec; user, 2026-12-27; in Studio 2026-12-28, not run)** — `transform-payment-permit-elevator-comp-lic.dwl`, one per Permit Invoice. `f` below is the `ESCPermitFee` row with the same `PaymentTabRow`. Not set: Name (autonumber), OwnerId (no such field).

| Field | Source |
|---|---|
| `BusinessLicenseApplication__c` | `vars.permitBlaId` |
| `Invoice__c` | `vars.permitInvoiceId` |
| `Amount__c` | `AllocatedAmount` (`feeAmount`; blank → 0) |
| `PaymentDate__c`, `ReceiptDate__c` | `f.PaymentReceivedDate` (`feeDate`; blank → 1900-01-01, as Service) |
| `Payment_Method__c` | first filled of `f.check_no` → Check, `moneyord_no` → Money Order, `cashrecpt_no` → Cash, `credit_card` → Credit Card; else null |
| `Payment_Status__c` | `f.PaidStatus` `P` → `"Completed"`, anything else → `"Pending"` (user, 2026-12-27; Service uses Sent) |
| `ReferenceNumber__c` | the one of `check_no` / `moneyord_no` / `cashrecpt_no` that isn't empty (decimal-stripped), null when all three are (user, 2026-12-27), from the `ESCPermitFee` row with the same `PaymentTabRow` |
| `Notes__c` | five lines: Location (`Location`), Deposit Voucher, Deposit Date, Delinquent, Printed Date (`f.deposit_voucher`, `deposit_date`, `delinquent`, `ltr_printed_date`) |

**Access (to do)**: join the payment table onto `ESCPermitFeeOutput` by invoice number, adding `check_no`, `moneyord_no`, `cashrecpt_no`, `credit_card`, `deposit_voucher`, `deposit_date`, `delinquent`, `ltr_printed_date`. Until then those read as blank.

**Permit Business License (spec BHJ 2026.11.30; user, 2026-12-26; not built)** — `transform-business-license-permit-elevator-comp-lic.dwl`, one per Permit BLA. API names reused from the Service Business License. Skipped (spec: nothing for conversion to set): Earliest Trigger Date, Insurance Policy Expiration Date, License Number, Trade, Verification Status.

| Field | Source |
|---|---|
| `AccountId` | `vars.accountId` |
| `Business_License_Application__c` | `vars.permitBlaId` |
| `Name` | `"ESCPERMIT-"` + `SerialNo` zero-padded to 7 digits (`zeroPad`; user, 2026-12-26) |
| `Legacy_License_Number__c` | `SerialNo` |
| `RegulatoryAuthorizationTypeId` | `vars.licenseTypeIdVerticalDevice` (user, 2026-12-26; the spec's `'Elevator Service Company License'` not used) |
| `Issue_Date__c` (Date) / `Expiration_Date__c` (DateTime) | `elevator.last_insp_date` as is (user, 2026-12-26), from the `elevator.csv` row with `serial_no` = `SerialNo` (first match) |
| `PeriodStart` (DateTime) | `last_insp_date` minus one year (spec) |
| `PeriodEnd` (DateTime) | `last_insp_date` minus one day (spec) |
| `Status` | `"Active"` |
| `OwnerId` | `vars.ownerId` |

Dates read with `feeDate` (M/d/yyyy or yyyy-MM-dd); blank or no elevator match → all four null. Then the Permit BLA's `LicensePermitNameId` is Updated to the Business License (`transform-bla-permit-license-update-elevator.dwl`, Permit variables so the Service ones aren't touched). `elevator.csv` is read in this flow for `last_insp_date` (user, 2026-12-26): File Read, `transform-elevator-lookup-elevator.dwl` → `vars.elevatorBySerial`, Cleanup File Move.

**Permit Assessment (spec BHJ 2026.11.30; user, 2026-12-26; in Studio 2026-12-27, run not confirmed)** — `transform-assessment-permit-elevator-comp-lic.dwl`, one per Permit BLA, in the `permitBlaId != null` branch after the Business License (runs whether or not the Business License succeeded, same as Service).

| Field | Source |
|---|---|
| `AccountId` | `vars.accountId` |
| `BusinessLicenseApplication__c` | `vars.permitBlaId` |
| `AssessmentStatus` | `"Completed"` |
| `Name` | `"Universal License Assessment"` |
| `Type` | `"LicensingAndPermitting"` |
| `Comments` (standard, no `__c`) | two lines, `hoist_size: <value>` and `gov_size: <value>`, from the `elevator.csv` row for `SerialNo` (user, 2026-12-26; more fields may be added). No other work unit sets Assessment `Comments`. **TODO (2026-12-29): commented out for now**: the create fails with `INVALID_FIELD_FOR_INSERT_UPDATE` on `Comments`, although the field exists in dp04 and the Mule user's profile is System Administrator. The user is asking the Salesforce admin; whatever fixes it is also needed in production at cutover |
| `OwnerId` | `vars.ownerId` |

`EffectiveDateTime` is left out: not in the Permit spec (Service uses `date_first_issued`); open.

**Permit AQRs (spec BHJ 2026.11.30 / 2026.12.14; in design 2026-12-27)** — one AQR per VDEV question, linked to the Permit Assessment. Active `VDEV` questions in dp04 (Workbench, 2026-12-27: `SELECT ... FROM AssessmentQuestionVersion WHERE Name LIKE 'VDEV%' AND Status = 'Active'`), 18 rows:

| Name | QuestionText | DataType | Spec item / proposed answer |
|---|---|---|---|
| VDEV Equipment Type | Equipment Type being Installed or Modernized | Select (Dumbwaiter, Elevator, Escalator, Inclined Stairlift, Inclined Platform Lift, LULA, Material Lift, Moving Walk, Vertical Platform Lift, VRC, Other) | not in spec |
| VDEV Number of Landings | VDEV Number of Landings | TextArea | not in spec (spec puts Number of Landings under Hoistway Data) |
| VDEV General Data | General Data | TextArea | not in spec |
| VDEV Remarks | Remarks | TextArea | Remarks (spec says Checkbox); no source |
| VDEV Date App Received | Date Application Received | Date | DateValue = ESCPermitFee `PaymentReceivedDate` |
| VDEV Serial Number | Mfg. Serial Number | Text | Mfg. Serial Number; no source in spec |
| VDEV Device Type Other | Device Type Other | Text | not in spec |
| VDEV Manufacturer | Name of Manufacturer | Text | Name of Manufacturer; no source in spec |
| VDEV Contract | Contract | TextArea | Contract; no source |
| VDEV Device Type | Device Type | Select (Dumbwaiter, Escalator, Freight, Inclined Platform Lift, Inclined Stairlift, LULA, Material Lift, Moving Walk, Passenger, Vertical Platform Lift, VRC, Other) | `mach_type` |
| VDEV Elv Num | Elevator Number | Integer | not mapped (spec) |
| VDEV Hoistway Data | Hoistway Data | TextArea | Number of Landings: `no_entrances`; Depth of Pit: `pit_depth` |
| VDEV Machine Room Data | Machine Room Data | TextArea | Location of Machine Room: `accessibility` |
| VDEV Car Platform Data | Car Platform Data | TextArea | Capacity: `carry_capacity`; Contract Speed: `car_speed`; Total Car Travel (Feet): `height`; Type of Car Gate or Door: `landing_gate` |
| VDEV Safety Equipment Data | Safety Equipment Data | TextArea | Type of Safety Device: `typ_safety_dev`; Location: `loc_safety_dev`; Governor Tripping Speed: `overspeed_gov`; Governor Switch Trips at: `trip_at` |
| VDEV Drive Machine Data | Drive Machine Data | TextArea | Type: `mach_type`; Form of Drive: `form_of_drive` (spec: form_of_device); Voltage - AC or DC: `current_acdc` |
| VDEV Hydraulic Machine Data | Hydraulic Machine Data | TextArea | none |
| VDEV Location Type | Facility Usage | Radio (Commercial, Private Residence) | Facility Usage; no source |

Names are unique, so the questions are looked up by Name. **All 18 get an AQR; every question the spec doesn't map is left blank (user, 2026-12-27)** — so `VDEV Number of Landings` stays blank (`no_entrances` goes in Hoistway Data, per the spec), Manufacturer and Serial Number stay blank, and Drive Machine Data has no ropes lines. Multi-field answers are one `Label: value` line per field. No ResponseType / ResponseValue, same as the Service AQRs. Answers built by `transform-aqr-questions-permit-elevator-comp-lic.dwl` before the Permit BLA (`vars.permitAqrQuestions`, also feeds the BLA's `Omni_JSON_Data__c`, user 2026-12-27); AQRs by `transform-aqr-permit-elevator-comp-lic.dwl` (in Studio 2026-12-28, not run). Open: `mach_type` values vs the Device Type picklist (raw value sent for now).

**`ElevatorLocationMap.csv` (user, 2026-12-26)**: Access table `ElevatorLocationMap`, exported through the query `ElevatorLocationMapOutput` with no columns renamed. 19 fields, all Short Text: `serial_no, recnumb, source_file_type, source_row, building, add1_raw, add2_raw, city_raw, street_address, city, state, zip, zip_inferred, state_assumed, device_ref, sub_location_notes, location_id, review_flags, full_address`. A cross-reference from elevator serial number to its distinct location (`location_id`) with that location's cleaned address, built by the Elevator Device logic (likely what the device flow lists as `Elevator_Distinct_Locations`). A `serial_no` may repeat; the first row is used for now.

**Open**: Permit Assessment `EffectiveDateTime`; `LineType__c` "Registration Fee" picklist value; log key. **Company-match gate (open, 2026-12-26)**: in Studio, `AddBLAElevatorServiceCoService` and the Service invoice Choice sit inside the `vars.company != null` branch (after Locations and Contacts), not after it as the main flow structure above shows; the `AddBLAElevatorServiceCoPermit` reference is after the company Choice, inside the `accountId` gate. So a company with no match currently gets Permit BLAs but no Service BLA. To decide: whether Permit should also require a company match (e.g. if its site address comes from the company row), and which of Studio or this doc is correct for the Service BLA.

### Service Company OT and Reinspect invoices (spec BHJ 2026.12.18; user, 2026-12-27; in Studio 2026-12-28, not run)

The spreadsheet's **4 ESC Reinspection Fee** and **5 ESC Overtime** tabs: one Invoice, one InvoiceLine and one Payment **per record**, tied to the Account (`RECNUMB` = `comp_lic.recnumb`, so `vars.accountId` inside the per-company loop) but **not to a BLA or BL**. The payment-table columns (`check_no`, `moneyord_no`, `cashrecpt_no`, `credit_card`, `deposit_voucher`, `deposit_date`, `delinquent`, `ltr_printed_date`) come from a join with the payment table by invoice number, in Access, as for the other fee CSVs. Hidden spreadsheet rows in these sections are ignored (user, 2026-12-27).

**Sources (2026-12-27)**: Access queries `ESCOvertimeOutput` and `ESCReinspectionFeeOutput` → `ESCOvertime.csv` and `ESCReinspectionFee.csv`, with renamed columns (`PaymentTabRow`, `RECNUMB`, `CompanyName`, `CoLicenseNo`, `InvoiceNo`, `InvoiceDate`, `Location`, `AmountBilled`, `AmountReceived`, `PaidStatus`, `PaymentReceivedDate`; Overtime also `overtime_hrs`, `misc_bill_amt`, `OvertimeTrigger`) plus the eight payment columns. `payment.invoice_no` has no duplicates (user ran the check, 2026-12-27). `misc_bill_amt` and `OvertimeTrigger` aren't mapped. Each CSV is read in the main flow before the For Each, grouped by `RECNUMB` with `transform-esc-fee-lookup-elevator.dwl` → `vars.escOvertimeByRecnumb` / `vars.escReinspectionByRecnumb`, and moved to `Processed\` in Cleanup.

Transforms: `transform-ot-reinspect-rows-elevator-comp-lic.dwl`, `transform-invoice-ot-reinspect-elevator-comp-lic.dwl`, `transform-invoiceline-ot-reinspect-elevator-comp-lic.dwl`, `transform-payment-ot-reinspect-elevator-comp-lic.dwl`.

```
Sub-flow: AddInvoiceElevatorServiceCoOTReinspect   (main flow, inside the accountId != null gate, after AddBLAElevatorServiceCoPermit)
→ Transform Message (transform-ot-reinspect-rows-elevator-comp-lic.dwl)   (this company's rows, oldest first; may be empty)
→ Set Variable: otReinspectRows = #[payload]
→ For Each (Collection: #[vars.otReinspectRows])
    → Set Variable: otReinspectRow = #[payload]   (NOT row — vars.row is still the comp_lic row)
    → Set Variable: otReinspectInvoiceId = #[null]
    → Transform Message (transform-invoice-ot-reinspect-elevator-comp-lic.dwl)
    → Salesforce Create Invoice__c (Records: #[[payload]]) → [Result & Log Pattern → logEntries,
      object: "Invoice (" ++ feeType ++ ")"; sets otReinspectInvoiceId]
      (SourceKeyName: "PaymentTabRow", SourceKeyVal: vars.otReinspectRow.fee.PaymentTabRow, co_license_no: vars.row.co_license_no)
    → Choice
        When #[vars.otReinspectInvoiceId != null]:
            → Transform Message (transform-invoiceline-ot-reinspect-elevator-comp-lic.dwl)
            → Salesforce Create InvoiceLine__c (Records: #[[payload]]) → [Result & Log Pattern, object: "InvoiceLine (<feeType>)"; same key]
            → Set Variable: logEntries   (adds "Warning - Overtime Amount" when otReinspectRow.warning != null)
            → Transform Message (transform-payment-ot-reinspect-elevator-comp-lic.dwl)
            → Salesforce Create Payment__c (Records: #[[payload]]) → [Result & Log Pattern, object: "Payment (<feeType>)"; same key]
        Otherwise: (skip — Invoice failed)
```

**Invoice**

| Field | Source |
|---|---|
| `Account__c` | `vars.accountId` |
| `BusinessLicenseApplication__c` | not set (no BLA for these) |
| `Billing_Type__c` | Reinspection tab → `"Reinspection Fee"`, Overtime tab → `"Overtime"` (exact picklist values not confirmed) |
| `DueDate__c`, `InvoiceDate__c` | `invoice_date` |
| `InvoiceStatus__c` | Paid Status `P` → `"Paid"`; blank with a Deposit Date → `"Paid"`; anything else → `"Sent"` (as the Permit invoice; user, 2026-12-27) |
| `Legacy_Invoice_Number__c` | `invoice_no` |
| `OwnerId` | `vars.ownerId` |

Not set: Balance Due (formula), Fee Breakdown (no samples), Name (autonumber), Payments Received / Total Amount (roll-ups).

**InvoiceLine**

| Field | Source |
|---|---|
| `Invoice__c` | the OT/Reinspect invoice Id |
| `LineType__c` | `"Base Fee"` |
| `ProrateFactor__c` | `100` |
| `UnitPrice__c` | Reinspection: Amount Received; Overtime: `125` |
| `Quantity__c` | Reinspection: `1`; Overtime: `overtime_hrs` |
| ~~`ReferenceNumber__c`~~ | **not set**: InvoiceLine__c has no such field (`No such column` in the 2026-12-29 test). It's on Payment__c |
| `Notes__c` | `location` |

Not set: Invoice Line Name (autonumber), Amount / Net Amount (formulas). Overtime: if Amount Received isn't 125 × `overtime_hrs` the invoice won't balance; `Warning - Overtime Amount` is logged for paid rows (proposed, not confirmed; leave out its Set Variable to drop it). Reinspection: an unpaid row with no Amount Received gets a $0 line (spec as written; open whether to use Amount Billed).

**Payment**

| Field | Source |
|---|---|
| `Invoice__c` | the OT/Reinspect invoice Id |
| `BusinessLicenseApplication__c` | not set |
| `Amount__c` | Amount Received (`feeAmount`) |
| `PaymentDate__c`, `ReceiptDate__c` | Payment Received Date |
| `Payment_Method__c`, `ReferenceNumber__c`, `Notes__c` | as the Service / Permit payments |
| `Payment_Status__c` | Paid Status `P` → `"Completed"`; blank with a Deposit Date → `"Completed"`; anything else → `"Pending"` (as the Permit payments; user, 2026-12-27) |

Not set: Name (autonumber).

### Elevator Devices Load Flow — `ElevatorDeviceFlow` (started 2026-12-14)

Next Elevator flow file after `ElevatorServiceCompanyFlow` (formerly `ElevatorFlowCompLic`, renamed 2026-12-14). As with the other flows, each Access table is exported to CSV for Anypoint to read.

**Source tables:**

| Source | Status |
|---|---|
| `company` | Access table `company_raw`, exported to `company.csv`. Definition confirmed 2026-12-14: the 14 import columns in the same order plus `SourceFileType`, all Short Text |
| `elevator` | Access table `elevator_Raw`, exported to `elevator.csv`. Definition confirmed 2026-12-15: the 72 import columns in the same order plus `SourceFileType`, all Short Text |
| `Elevator_Distinct_Locations` | New Access table, not yet defined |
| `Annual_Fee_Payments_by_Serial` | New Access table, from the `Payments_by_Serial` sheet of `*Annual_Fee_Payments_by_Serial*.xlsx` (v4 read 2027-01-01: 62,950 rows, 25 columns). All Short Text (user, 2027-01-01). Setup SQL in `access/import-sources-setup.sql`. Columns below |
| Company Elevator CompLic Analysis | New spreadsheet, not yet defined |

**`Annual_Fee_Payments_by_Serial` columns, in order**: `serial_no`, `recnumb`, `key` (`serial_no|recnumb`), `invoice_no`, `invoice_date`, `Year`, `insp_date`, `building`, `classification`, `Fee tier`, `Annual fee`, `Years billed`, `Late fee`, `Allocated amount`, `Invoice amt_billed`, `Invoice amt_received`, `Paid portion`, `Match method`, `Status`, `location (comment)`, `Device type`, `Tier check`, `Rate basis`, `Date check`, `Units basis`.
- One row per elevator per invoice. The two `Invoice amt_` columns are whole-invoice amounts, repeated on each of its rows; `Allocated amount` is this elevator's share of the amount billed (late fee included), `Paid portion` its share of the amount received.
- No `SourceFileType`: rows match an elevator on `serial_no` + `recnumb`.
- Each import logs 19 type conversion errors, all on `Year`: a formula that returns empty text when `invoice_date` is blank. Harmless, the flow doesn't use `Year`. `ConversionLog` shows `Warning` for this source because of them.
- Those 19 rows (16 invoices, all `LATE FEE (linked)`, $20 billed and received) have **no invoice date**, and `payment.invoice_date` is blank too. Each has one `payment` row with a `payrecdate` (Nov 1997 to Sep 1998).
- On 15 invoices `Allocated amount` adds up to 1 to 3 cents more or less than `Invoice amt_billed` (e.g. 916736: 3 × 6.67 = 20.01 for 20). Every other invoice adds up exactly.
- `Status` values (2027-01-02), 62,950 rows in all, so the whole sheet imported:

| `Status` | Rows | Allocated |
|---|---|---|
| `RECONCILED` | 43,021 | 4,980,500.02 |
| `RECONCILED (inferred)` | 17,677 | 1,882,580.00 |
| `RECONCILED (tier overri…` (cut off on screen) | 1,558 | 133,272.03 |
| `LATE FEE (linked)` | 694 | 10,768.05 |

  Proposed: load all four (pending Bobby's OK on the inferred rows, where the elevator was worked out from the fee rather than named on the invoice).

**Naming (2026-12-14)**: `ElevatorServiceCompanyFlow` sub-flows end in `ElevatorServiceCo` (renamed from the `…CompLic` suffix; `ElevatorMatchCompanyCompLic` became `MatchCompanyElevatorServiceCo`, and `AddInvoicesElevatorCompLic` became the singular `AddInvoiceElevatorServiceCo` to match Studio). `ElevatorDeviceFlow` sub-flows end in `ElevatorDevice` (e.g. `CleanupElevatorDevice`). **Service vs Permit (user, 2026-12-22)**: service companies get two sets of BLAs, each with its own Invoices, InvoiceLines and Payments. The existing BLA and Invoice design is the **Service** set, its sub-flows renamed `AddBLAElevatorServiceCoService` and `AddInvoiceElevatorServiceCoService`; the **Permit** set will be `AddBLAElevatorServiceCoPermit` and `AddInvoiceElevatorServiceCoPermit` (not yet designed). Transform file names are unchanged. Transform file names and the `LoadReadyFlagCompLic.csv` trigger keep their names.

**Trigger**: `LoadReadyFlagElevatorDevice.csv` (sentinel file, like `LoadReadyFlagCompLic.csv`).

**Folders**: source CSVs in `<Output Data>\ElevatorDevice\`, logs in its `Logs\`, processed files in its `Processed\` (see the folder layout under `ElevatorServiceCompanyFlow`).

**Export scope (user, 2026-12-20)**: the Access table `CompanyExportCandidates` scopes this flow's exports. It is separate from `CompLicExportCandidates`, which is for `ElevatorServiceCompanyFlow`; see "Export scope" in that flow's invoice section for the columns and the `IsExported`/`IsComplete` values. Same columns except **no `status` column** (user, 2026-12-21): `recnumb`, `name`, `SourceFileType`, `IsExported`, `IsComplete`.

Hidden rows on the "Elevator Device" tab are ignored (user, 2026-12-31).

**Account (spec BHJ 2026.12.02 / 12.07, "Elevator Device" tab, read 2026-12-31; not designed or built yet)**

Rules:
- One Account per `company` row (Current, Historical and Private `SourceFileType`), and **only when its `recnumb` has at least one row in `elevator`**. About 4,300 companies are in scope (Tab 1, "Companies With Elevators", of the Company Elevator CompLic Analysis workbook; reference only).
- Spec: `recnumb` should be unique. If it isn't, write to RECON. When the same `recnumb` is on a Current and a Historical row, convert the Current one and write the Historical one to RECON. **The data doesn't fit this rule**: see "Matching elevators to companies" below.
- One Contact per Account as well (own section to follow).

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `RecordTypeId` | `SourceFileType` | Current / Historical → Business Account (`Business_Account`, as in the Service flow); otherwise (Private) → Individual (`DeveloperName` to confirm) |
| `Name` | `company.name` | |
| `AccountNumber` | `company.recnumb` | "Legacy Account Number" in the spec; same field as the Service flow |
| `BillingStreet` | `company.add1` + `add2` | Concatenate when `add2` has a value, as in the Service flow |
| `BillingCity` | `company.city` | |
| `BillingStateCode` | `company.state` | Upper-cased, as in the Service flow |
| `BillingPostalCode` | `company.zip` | `padZip`, as in the Service flow |
| `Phone` | `company.phone` | Some rows have no area code |
| `Fax` | `company.fax` | New: the Service flow's Account doesn't set it. Standard field name assumed |
| `Preferred_Method_of_Comm__c`, `Conversion_Identifier__c`, `OwnerId` | `"Mail"`, `"R3-Conversion"`, `vars.ownerId` | Not in the spec rows read; assumed the same as the Service flow |

Not set (spec): Federal Tax ID, DBA Name, Business Entity Type, NAICS Code, Sic Desc.

Open for Account:
- Is Individual a Person Account? Those take a first and last name instead of `Name`, and come with their own Contact.
- Bobby to confirm: the matching rule, the shared numbers, the elevators with no company, and Account reuse (all below).
- What RECON is: a file or table of its own, or log entries with a "Skipped" status.
- Where the "has an elevator" and duplicate checks run: the Access export, or this flow.

**Matching elevators to companies (Access queries, 2026-12-31 and 2027-01-01)**: `recnumb` alone doesn't identify an owner, and `recnumb` + `SourceFileType` alone misses many.

- **Shared numbers**: 38 `recnumb` values that have elevators are on both a Current and a Historical `company` row with different names. In the 31 seen, nearly all are clearly different owners (e.g. 9200323: BAYSIDE YMCA / RUSSELL DACOSTA RESIDENCE). The spec's RECON rule would leave out the Historical owners.
- **No company row with the same `recnumb` + `SourceFileType`**: 877 `recnumb`/`SourceFileType` pairs in `elevator`. Where those elevators' `recnumb` is found instead:

| `elevator` file | `company` file | Elevator rows |
|---|---|---|
| Historical | Current | 879 |
| Private | Current | 373 |
| Historical | Private | 16 |
| Historical | none | 33 |

An elevator whose number is in two other files would be counted twice. Every Current elevator has a Current company.

Proposed rule (pending Bobby's OK):
1. Match on `recnumb` + `SourceFileType`.
2. If there's no match and exactly one `company` row has that `recnumb`, use it. A wrong owner can't be detected here, since numbers are sometimes shared.
3. Otherwise, write it to RECON.

"Has an elevator" in the Account rule means at least one elevator matches the company row by this rule.

Questions for Bobby:
- Can an elevator use the company with the same number in another file (step 2)?
- When a number has different owners in Current and Historical, can both be converted?
- What should happen to the 33 elevators with no company?

**Companies in both flows**: `recnumb` alone suggested five active `comp_lic` companies, but by the rule above only these own elevators:

| `recnumb` | `co_license_no` | Company | Elevators |
|---|---|---|---|
| 8588 | 66 | BRAND/SAFWAY SERVICES LLC (`comp_lic`: SAFWAY SERVICES, LLC) | 2 Current |
| 8990834 | 62 | HOME HEALTHSMITH LLC | 1 Private, only through step 2 |

The other three (9201526, 9200469, 9200349) share their number with a Historical homeowner, who owns the elevators.

Proposed rule (pending Bobby's OK): **reuse the Account, for Current `company` rows only**.
- Look up existing Accounts by `AccountNumber` **once, before the main For Each**. Historical and Private rows never use the lookup, and doing it up front keeps it from finding a Historical Account this run just created with the same number.
- If found, use its Id and skip the Account, Account Status, company Locations, Addresses and Party Addresses, and Contact. The Service flow already created them.
- Still create the elevator Locations, Vertical Device objects, Invoices, InvoiceLines and Payments.
- Run `ElevatorServiceCompanyFlow` first at cutover. If the device flow ran first, the Service flow would need the same check.

**Account Status (spec BHJ 2026.12.02 / 12.07, read 2026-12-31; not built yet)** — one `Account_Status__c` per Account created.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `Account__c` | the new Account's Id | |
| `Effective_Date__c` | the load date | No usable source field; the spec says conversion date or date created. The Service flow uses `date_first_issued` |
| `Status__c` | `SourceFileType` | Current and Private → `"Active"`; Historical → `"Inactive"`. The Service flow always sends `"Active"`, so check `"Inactive"` is a valid picklist value |
| `OwnerId` | `vars.ownerId` | Not in the spec rows; same as the Service flow |

End Date stays null. Account Status Name (`AS-{000000}`) isn't set: assumed to be an auto-number, as in the Service flow.

**Location (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — from `company.add1` / `add2`, one or two per Account.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `LocationType` | `"Business Site"` | |
| `Name` | `"Mailing"` / `"Physical Location"` | |
| `Description` | Mailing: `"Elevator Mailing Address for Company License NN"`; Physical: `"Company License Physical Location Address for Company License NN"` | The spec says NN = `co_license_no`, but lists `recnumb` as the source, and `company` has no `co_license_no` (open, below) |
| `OwnerId` | `vars.ownerId` | Not in the spec rows; same as the Service flow |

Location Level: the spec says default to 1. The Service flow doesn't set it; assumed the same here.

Which Locations to create, from the spec's comments:

| `add1` / `add2` | Spec | Service flow today |
|---|---|---|
| Neither has a PO Box | Mailing only, both lines joined | Mailing **and** Physical, same address |
| One line filled, and it's a PO Box | Mailing only | Mailing only |
| Both filled, one is a PO Box | Mailing (PO Box line) and Physical (other line) | the same |

Open for Account Status and Location:
- When neither line has a PO Box, follow the spec (Mailing only) or the Service flow (Mailing and Physical, the rule since 2026-08-04)?
- NN in the Description: use `recnumb`? "Company License" would then be the wrong wording.

**Address (spec BHJ 2026.12.02 / 12.07, read 2026-12-31; not built yet)** — one per Location, same object and fields as the Service flow (`transform-address-elevator-comp-lic.dwl`). The spec's comment repeats the PO Box rules in the Location table above, so its open question applies here too.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `LocationType` | `"Business Site"` | The spec's Location Type row says Mailing / Physical Location; as in the Service flow, that goes in `AddressType` |
| `AddressType` | `"Mailing"` / `"Physical"` | The picklist doesn't accept `"Physical Location"` |
| `ParentId` | the Location's Id | |
| `Street` | `company.add1` + `add2` | `streetFor`: both lines joined when neither is a PO Box, otherwise the PO Box line for Mailing and the other line for Physical |
| `City` | `company.city` | |
| `StateCode` | `company.state` | Upper-cased, as in the Service flow |
| `PostalCode` | `company.zip` | `padZip`, as in the Service flow |
| `Country` | `"United States"` | The spec says default Country Code to US; this is how the Service flow sets it |

The spec's "join by RECNUMB, write to RECON if not possible" doesn't apply: `company` is this flow's main source, so there's nothing to join.

**Party Address (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — one per Address, same fields as the Service flow (`transform-partyaddress-elevator-comp-lic.dwl`).

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `PartyId__c` | the Account's Id | |
| `AddressId__c` | the Address's Id | |
| `Address_Type__c` | `"Mailing"` / `"Physical"` | The spec says Physical Location; the picklist only accepts `"Physical"` |
| `Effective_From__c` | open | The spec says `company.date_first_issued`, but `company` has no such column (it's on `comp_lic`). Load date suggested, as for Account Status |
| `Is_Primary__c` | true for Mailing | Not in the spec; same as the Service flow |
| `OwnerId` | `vars.ownerId` | Not in the spec rows; same as the Service flow |

Effective To stays null; Name is an auto-number.

**Contact (spec BHJ 2026.12.02 / 12.07, read 2026-12-31; not built yet)** — one per Account, from `company.respparty`, as in the Service flow (`transform-contact-elevator-comp-lic.dwl`) except for `Title`.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `FirstName` / `MiddleName` / `LastName` | `company.respparty` | `parseName` (written FIRST LAST in the Service data; check it holds for these rows) |
| `Email` | `company.email` | `cleanEmail` |
| `Phone` / `Fax` | `company.phone` / `company.fax` | |
| `Title` | `"Elevator Device Owner"` | The Service flow uses `"Elevator Service"` |
| `TitleType` | `"Other"` | Left out of the Service flow: invalid-field error in dp04. Setting field-level security fixed the same kind of error for `ESC_License_SubType__c` (2026-12-30), so try that |
| `AccountId` | the Account's Id | |
| Is Primary | Yes | Not set in the Service flow; API name to confirm |
| `OwnerId` | `vars.ownerId` | Not in the spec rows; same as the Service flow |

Open for Party Address and Contact:
- `Effective_From__c`: load date, or leave blank?
- A blank `respparty`: skip the Contact and log it, as in the Service flow?
- The API name of Is Primary on Contact.
- Private companies: if Individual is a Person Account, it already has its own Contact, so this one may not be needed.

**Location (Vertical) and Address (Vertical) (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — where the elevators physically are. One Location and one Address per **distinct** elevator address, not per company or per elevator.

Source: the **Location** tab of the `Elevator_Distinct_Locations` workbook, a report built from `elevator.add1`, `add2` and `city` (`city` holds city, state and zip). It must be rebuilt for each mock load and for cutover. Only the workbook's `Elevator_Location_Map` sheet (serial number → `location_id`) is imported into Access today; the Location tab is new.

| Object | Salesforce field | Source | Spec rule / notes |
|---|---|---|---|
| Location | `LocationType` | open | The rule describes the source (one Location and Address per record in the Location tab) but gives no value |
| | `Name` | `full_address` | |
| | `ParentLocationId` | lookup on `city` | The pre-loaded Location with Location Type = `City` and Name = the source city. Query them once at flow start and look up by name |
| | `Description` | `"Elevator Device Address for Location NN"` | NN = `location_id` |
| Address | `LocationType` | `"Site"` | The company Addresses use `"Business Site"` |
| | `ParentId` | the Location's Id | |
| | `Street` | `street_address` | Already one cleaned column, so nothing to concatenate |
| | `City` / `StateCode` / `PostalCode` | `city` / `state` / `zip` | |
| | `Country` | `"United States"` | The spec says default Country Code to US; set as in the Service flow |

Location Level: the spec says default to 1; not set, as for the company Locations. The Address rows' "source is Company, join by RECNUMB, write to RECON" looks copied from the company section and doesn't apply.

Design notes:
- An address can be shared by several companies, so these are loaded once, on their own, not inside the per-company loop. Keep each new Location's Id by `location_id` for the devices to use.
- `RemoveAccounts` works per Account, so it won't necessarily delete these. A rerun would create duplicates unless existing ones are looked up or removed first.

Open for Location / Address (Vertical):
- The Location's `LocationType` value: not in the spec. `"Site"` suggested, as for its Address.
- `AddressType` for these Addresses: not in the spec. `"Physical"` suggested.
- A city with no matching City Location (misspelled or blank): suggest creating the Location without a parent and logging a warning.
- The Location tab's column names.

**Party Address (Vertical) (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — links an elevator address to its owner's Account. The spec says one for each distinct address.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `AddressId__c` | the elevator Address's Id | |
| `PartyId__c` | the owner Account's Id | |
| `Address_Type__c` | `"Physical"` | |
| `Effective_From__c` | the load date | "Conversion date for now" |
| `Is_Primary__c` | `true` | |
| `OwnerId` | `vars.ownerId` | Not in the spec rows; same as the Service flow |

Effective To stays null; Name is an auto-number.

**Vertical Device (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — one per `elevator` row. It must have an owner Account and a distinct Location; if either is missing, write to RECON. The service company is optional. The field names below are the spec's, not confirmed API names.

| Spec field | Source | Spec rule / notes |
|---|---|---|
| State ID | `serial_no` | The record's Name field |
| Certificate_Expiration_Date | `last_insp_date` | Plus 12 months |
| Certificate_Issue_Date | `certif_date` | Null if blank |
| Certificate_Mail_To | `"Owner Address"` | |
| Contract_Speed_fpm | `car_speed` | |
| Current_Owner | `recnumb` | Lookup to the owner Account (from `company`) |
| Current_Service_Company | `co_license_no` | Optional lookup to the service company's Account (from `comp_lic`). The number isn't on that Account; find it through its Business License (`Legacy_License_Number__c` → `AccountId`) |
| Device_Status | `device_active` | `Y` → `"Active"`, anything else → `"Expired"` |
| Device_Type | `classification` | See the next table |
| Due_Date_Cable_5_year_Load_Test | `safedate` | Plus 5 years, when `five_year` = `X`; otherwise null |
| Due_Date_Hydraulic_3_Year_Load_Test | `safedate` | Plus 3 years, when `three_year` = `X`; otherwise null |
| Elevator_Number | `unit_no` | |
| Installation_Code__c | constant | Lookup to the Device Installation Code record named `ASME A17.1-2016`. Query once at flow start. The source `install_code` column isn't used |
| Last_Cable_5_Year_Load_Test_Date | `safedate` | When `five_year` = `X`; otherwise null |
| Last_Hydraulic_3_Year_Load_Test_Date | `safedate` | When `three_year` = `X`; otherwise null |
| Last_Inspection_Date | `last_insp_date` | |
| Legacy_Record_Number | `serial_no` | |
| Location_Type | `SourceFileType` | Lookup to Location Type: Current / Historical → `Commercial`, Private → `Private Residence`. Query once at flow start |
| Location | `location_id` | The elevator Location loaded from the distinct locations. `ElevatorLocationMap` gives the `location_id` for each `serial_no` |
| Manufacturer | `manuf_by` | |
| Maximum_Capacity_lbs | `carry_capacity` | Integer |
| Notes | `building`, `location`, `mach_type`, `year_made` | One line each: `Legacy building / position: `, `Legacy location note: `, `Legacy machine type: `, `Original Install Year: ` |

| `classification` | Device_Type | `classification` | Device_Type |
|---|---|---|---|
| A (WTE) | Other | L | Lula |
| P | Passenger | T (Private Elevette) | VRC |
| F | Freight | S (Stairlift) | Inclined Stairlift |
| V (VWCL) | Vertical Platform Lift | I (IPL) | Inclined Platform Lift |
| D | Dumbwaiter | M | Material Lift |
| E | Escalator | W (MVWK) | Moving Walk |

The spec's author guessed A and T and will confirm them with RI.

Load order: `ElevatorServiceCompanyFlow` first (the service companies' Accounts and licenses), then the elevator Locations, then companies, then devices. The Permit BLA's Vertical Device lookup (Permit review item 3) can only be filled after the devices exist, so it needs an update step at the end.

Open for Party Address (Vertical) and Vertical Device:
- One Party Address per distinct address, or one per address and owner? With one, a second company at the same address isn't linked to it.
- `Is_Primary__c` is also true on the company's Mailing Party Address, so an Account would have more than one primary.
- `classification` values not in the spec's list, such as `H` (Personal Hoist), and blanks.
- The same `serial_no` on more than one row (Current / Historical / Private): one device per row, or one per serial number?
- API names of the Vertical Device object and fields, and its picklist values (`Lula` or `LULA`).
- Is Location_Type a lookup, as the spec says, or a picklist? And the lookup object behind Installation_Code__c.
- `car_speed`, `carry_capacity` and `unit_no` are Short Text in Access: what to do with values that aren't plain numbers (suggest null, with a log warning).

**Vertical Device Certificate (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — one per Vertical Device. Spec field names, not confirmed API names.

| Spec field | Source | Spec rule / notes |
|---|---|---|
| Vertical_Device | the device's Id | |
| Issue_Date | `certif_date` | Null if blank |
| Expiration_Date | open | The spec lists `insp_date_due` as the source, but the rule is "add one year to source Issue Date. In MM/YY" |
| Status | `certif_date` | Has a value → `"Active"`, blank → `"Expired"`; also "look at active flag" (`device_active`), with no rule given |

Name is an auto-number.

**Vertical Device Service Company (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — links a device to its service company. Created only when the elevator's `co_license_no` matches a `comp_lic` row. Spec field names, not confirmed API names.

| Spec field | Source | Spec rule / notes |
|---|---|---|
| Service_Company | `co_license_no` | The service company's Account, the same lookup as the device's Current_Service_Company |
| Vertical_Device | the device's Id | |
| Effective_Date | the load date | |

End_Date stays null; Name is an auto-number (`VDSC-NNNN`).

Open for Certificate and Service Company:
- Certificate Expiration_Date: `certif_date` plus one year, or `insp_date_due`? The device's own Certificate_Expiration_Date uses a third rule (`last_insp_date` plus 12 months), so the two could disagree.
- Certificate Status: by the rule as written, any certificate with a date is Active, however old it is, even on an inactive device. How should `device_active` count?
- A blank `certif_date`: create an Expired certificate with no dates, or none at all?
- `ElevatorServiceCompanyFlow` only creates Accounts for `comp_lic` rows with status `A`, so a device whose service company is inactive matches `comp_lic` but has no Account to link to. Suggest leaving the link out and logging it.

**Vertical Device Owner (spec BHJ 2026.12.07, read 2026-12-31; not built yet)** — one per Vertical Device, joining the device, its owner's Account and Contact, and its Location. Spec field names, not confirmed API names.

| Spec field | Source | Spec rule / notes |
|---|---|---|
| Vertical_Device | the device's Id | |
| Owner | the owner Account's Id | From `company`, by `recnumb` |
| Attn_Contact | the owner's Contact Id | From `company.respparty`; null when no Contact was created |
| Effective_Date | the load date | |
| Location | the elevator Location's Id | `ElevatorLocationMap`: `serial_no` → `location_id` |
| Notes | `"Converted from legacy record NNNNNN"` | NNNNNN = `serial_no` |

End_Date stays null.

**Device Invoice (spec BHJ 2026.12.18, read 2026-12-31; not built yet)** — the annual inspection fees. The spec's text is in red. Source: the `Payments_by_Serial` tab of the `Annual_Fee_Payments_by_Serial` workbook, joined to `payment` by invoice number for some fields. **One Invoice and one Payment per invoice number, with one InvoiceLine per elevator** on it, since a payment can cover several elevators (spec example: invoice 958205 covers two devices → one Payment, one Invoice, two InvoiceLines, each with its serial number in the notes).

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `Account__c` | `RECNUMB` | The owner Account created from `company` with that `recnumb` |
| `BusinessLicenseApplication__c` | — | Not set: no BLA for these |
| `Billing_Type__c` | `"Annual Inspection Fee"` | **Not in the dp04 picklist**, which is restricted (open, below) |
| `DueDate__c` | `invoice_date`; blank → `payrecdate` | From the join with `payment` by invoice number. The Service flow adds 30 days. The fallback is proposed (16 invoices) |
| `InvoiceDate__c` | `invoice_date`; blank → `payrecdate` | Same proposed fallback |
| `InvoiceStatus__c` | `Paid Status` | `B` → `"Sent"`, `P` → `"Paid"`, `O` → `"Overdue"`; blank with a deposit date → `"Paid"`. The Service flow sends `"Sent"` for `O` |
| `Legacy_Invoice_Number__c` | `invoice_no` | |
| `OwnerId` | `vars.ownerId` | Not in the spec rows; same as the Service flow |

Not set: Balance Due (formula), Total Amount (roll-up of the lines), Name (auto-number), Fee Breakdown (the spec has no sample yet; left out of the other flows too). Payments Received: the spec maps `Amount Received`, but it was a roll-up in the Service flow, so not set.

Open for Device Invoice:
- `Billing_Type__c`: dp04 has Civil Penalty, Device Renewal, Reinspection Fee, Overtime and Permit Fee (1%) (seen 2026-12-29). Use Device Renewal, or have Annual Inspection Fee added? It can't be left blank: without a BLA, the validation rule requires a Billing Type.
- `InvoiceStatus__c`: is `"Overdue"` a valid value? And what to use when both `Paid Status` and the deposit date are blank (the end of row 230's rule was cut off).
- An invoice number whose rows have more than one `RECNUMB`: which Account gets the Invoice?

**Device Payment (spec BHJ 2026.12.02 / 12.07, read 2026-12-31; not built yet)** — one per Invoice. Everything but the amount comes only from `payment` (Current and Historical), by invoice number.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `BusinessLicenseApplication__c` | — | Not set: these invoices have no BLA. The spec's row only describes the one-Payment-per-invoice rule |
| `Invoice__c` | the Invoice's Id | |
| `Amount__c` | `amtreceived` | The spec lists both `amt_billed` and `amtreceived`; the Service flow uses the amount received (end of the rule was cut off) |
| `PaymentDate__c` / `ReceiptDate__c` | `payrecdate` | The spec calls it Payment Received Date for the Receipt Date. Blank → 1/1/1900 in the Service flow |
| `Payment_Method__c` | `check_no`, `moneyord_no` | Filled `check_no` → `"Check"`, `moneyord_no` → `"Money Order"`. The spec says only these two are used; the Service rule also handles `cashrecpt_no` and `credit_card`, so reuse it |
| `Payment_Status__c` | `Paid Status` | `P` → `"Completed"`, `O` → `"Sent"`, as in the Service flow. The spec says `"Paid"` for `P` |
| `ReferenceNumber__c` | `check_no` / `moneyord_no` / `cashrecpt_no` | The number for the method above; none for a credit card |
| `Notes__c` | `location`, `deposit_voucher`, `deposit_date`, `delinquent`, `ltr_printed_date`, `not_billed` | One `Label: value` line each: Location, Deposit Voucher, Deposit Date, Delinquent, Printed Date, Not Billed. The first five match the Service flow; **Not Billed is new** |

Name is an auto-number.

Open for Device Payment:
- `Paid Status` `B` (billed) or blank: create a Payment? The spec covers only `P` and `O`. The Service flow creates one for every row, with status `"Sent"`.
- An invoice number on more than one `payment` row (for example Current and Historical): which one supplies the values?

**Device InvoiceLine (spec BHJ 2026.09.14 / 10.15 / 12.07, read 2026-12-31; not built yet)** — one per `Payments_by_Serial` row, so one per elevator on the invoice.

| Salesforce field | Source | Spec rule / notes |
|---|---|---|
| `Invoice__c` | the Id of the Invoice with that `invoice_no` | |
| `Quantity__c` | `1` | |
| `LineType__c` | `"Base Fee"` | |
| `ProrateFactor__c` | `100` | |
| `UnitPrice__c` | `Allocated amount` | **Differs from the spec's Unit Price row**, which says `payment.amt_billed`. That is the whole invoice's amount, so an invoice with two elevators would be billed twice over. The spec's Amount row does use `Allocated amount` |
| `Notes__c` | `"Invoice line payment for Invoice <invoice_no> and Serial Number <serial_no>"` | |

Not set: Name (auto-number), Net Amount (formula), Amount (assumed calculated from the unit price, as in the Service flow), Reference Number (`ReferenceNumber__c` doesn't exist on InvoiceLine in dp04; it's on the Payment).

Open for Device InvoiceLine:
- Confirm `UnitPrice__c` = `Allocated amount`.
- Rounding (proposed): the last line of each invoice gets `Invoice amt_billed` minus the other lines, so the total always equals the amount billed.
- Answered (2027-01-01): `Allocated amount` is a share of the amount **billed** (invoice 961209: billed 384, received 0, allocated 72, paid portion 0), so unpaid invoices keep their balance due.
- `Allocated amount` includes the late fee (e.g. invoice 961345: 120 + 144 = 264). One line for the total, or a separate late fee line as in the Service flow?

InvoiceLine is the last object in the part of the tab read so far (through row 275).

**Open**: columns of the three new sources, CSV file names, Salesforce objects and field mapping, log key (`serial_no` proposed), row filter. Each source read gets a File Move in this flow's Cleanup.

### Open items
- **Whether output CSV writes/reads and the audit log also belong under the `Elevator\` subfolder** — only the `.unl` source reads are confirmed to need that path prefix (`FileConfigSourceData` connector, Path = `Elevator\company.unl`); the Flow Structure examples above still show bare `C:\data\...` for `company.csv`/`comp_lic.csv`/etc. and the audit log, unconfirmed either way.
- **What "private" means** for the `company`/`elevator` split — not yet needed for the import layer, deferred.
- **Cross-table relationships/join keys** — explicitly deferred by the user (2026-08-24): `recnumb` appears on `elevator`/`payments`/`comp_lic`/`license`/`violation`, `license` additionally has a distinct `recnum` field, and `co_license_no` appears on both `elevator` and `license` — whether these represent one consistent join key or multiple different relationships (e.g. elevator→owner via `recnumb` vs. elevator/license→installer-company via `co_license_no`) is unresolved. Don't assume a join structure without asking. Now also relevant to Account's eventual business-key choice, not just cross-table joins generally.
- Salesforce object mapping — **in progress, started 2026-10-06**. Account is designed (see above), sourced from `comp_lic`. Everything else (Location/Address/PartyAddress, Contact, BLA/BusinessLicense/Assessment, and whatever `company`/`elevator`/`license`/`payments`/`violation` map to, if anything) is still undesigned — the source data's breadth means this will likely need new/different Salesforce objects beyond the BLA/BusinessLicense/Assessment pattern the other three work units share, nothing assumed yet beyond Account.
- Decimal-artifact risk (see above) — untested against real data.
- **Not yet built/tested in Studio at all** — this is `.dwl` transform files + this doc section only so far.

### DDL
```sql
CREATE TABLE import_log (
    id            SERIAL PRIMARY KEY,
    logged_at     TIMESTAMP DEFAULT NOW(),
    jobno         VARCHAR(20),
    object        VARCHAR(50),
    status        VARCHAR(10),
    salesforce_id VARCHAR(18),
    error_code    VARCHAR(100),
    error_message TEXT
);
```

---

## DataWeave Reference

### Shared helper module — `Utils.dwl` (2026-10-16)
Helper functions used by more than one transform live in one DataWeave module instead of being copied into each transform. Repo: `transforms/usermodules/Utils.dwl`; Studio: `src/main/resources/usermodules/Utils.dwl` (one copy serves every flow file in the app). Import under the transform's `%dw 2.0` line — `import * from usermodules::Utils` or `import padZip, properCase from usermodules::Utils`. The same import works in an inline Set Variable/Logger expression as long as it has a header: `#[%dw 2.0 import properCase from usermodules::Utils --- properCase(vars.row.name)]`.

Contents: `stripDecimal`, `padZip` (both identical to the copies elsewhere in the repo), `isPOBox`/`poBoxOnly`/`streetFor` (the Mailing/Physical address rules, added 2026-10-16), `recnumbKey` (Elevator's company-match key), `parseName`/`cleanEmail` (Contacts, added 2026-10-18), `parseDate` (M/d/yyyy string → Date, blank → null; added 2026-10-19 for the BLA), `noonUtc` (Date → noon-UTC DateTime; added 2026-10-20 for the Business License), `zeroPad(v, width)` (decimal-strip then left-pad with zeros; added 2026-10-22 for the Business License Name), `feeDate`/`feeAmount`/`escApplicationType` (ESCLicenseFee/ESCLateFee dates, amounts and the service company BLA's ApplicationType; added 2026-12-22), and `properCase` (upper-case → proper case with an always-upper word list, small words lower-cased mid-string, O'/Mc/hyphen handling, digit-bearing words left alone — see the file's comments for examples). Used so far by `transform-account-elevator-comp-lic.dwl` (`padZip`). The retired Jewelry/Petroleum/BiWeeklyPayroll transforms keep their own copies and won't be switched over; `JewelryUpdates`' `transform-payment-note-match.dwl` also keeps its own `stripDecimal`. **`properCase` is not used anywhere yet** — whether Elevator converts case (and on which fields) is undecided. **Confirmed working in Studio (2026-10-17)** via the Location and Address transforms; `properCase` itself still untested.

### Gotcha: chained `filter`/`map` can get entangled — wrap `filter` in explicit parens
Chaining `X filter (row) -> BOOL_EXPR map (row) -> BODY` without wrapping the `filter` call in its own parentheses can, in some cases, cause DataWeave to evaluate the `filter` lambda's `matches`/boolean expression *as part of* the `map` callback's evaluation instead of treating `filter` as a fully-resolved prior step — surfacing as a confusing runtime error like `You called the function 'map' with these arguments: 1: Boolean (true) 2: Function (...)`. The error's stack trace is the tell: it shows `matches` called *from inside* `map`, not before it.

Observed trigger: this showed up once `map`'s body started with a parenthesized expression (`(row - "ID") ++ {...}`) instead of a plain object literal (`{...}`) — the object-literal form apparently gives the parser an unambiguous "new expression" signal that the parenthesized form doesn't.

Fix — always wrap the `filter` call in explicit parens when chaining into `map`:
```
(X filter (row) -> BOOL_EXPR)
  map (row) -> BODY
```
Applied in `transform1-filter-and-name.dwl` and `transform-ar-filter-and-name.dwl`.

### Gotcha: `contains` binds looser than `or`/`and` — wrap each `contains` in explicit parens when chaining
`A contains B or C contains D` does **not** parse as `(A contains B) or (C contains D)` — `contains` has lower precedence than `or`, so it actually parses as `A contains (B or (C contains D))`, which tries to evaluate `B or (C contains D)` where `B` is a plain String, throwing `Cannot coerce String ('...') to Boolean` (the error points at the string literal, not the `contains` keyword, which is a bit misleading at first).

Fix — wrap every `contains` expression in its own parens before combining with `or`/`and`:
```
(A contains B) or (C contains D)
```
Found and fixed in `transform-assessment-question-response-biweeklypayroll.dwl` (2026-07-14) — `normalizePaymentMethods`'s `"pay card"`/`"paycard"` check and `getBiweeklySalary`'s pay-period keyword detection (`"week"`/`"biweekly"`, `"year"`/`"annual"`/`"annually"`) both hit this; `normalizeDayValue`'s day-matching `filter` was already written with the parens and didn't need fixing. Same category of DataWeave operator-precedence surprise as the `filter`/`map` gotcha above — worth checking for this pattern (`contains ... or/and ... contains`) in any future ported/translated logic, since it's easy to write unconsciously when porting from a language (like VB) where `Or`/`And` bind differently.

### Timestamped `import_log` filename (all three work units, 2026-07-16)
`import_log.csv`'s File Write **Path** field (a fixed literal before now) now embeds the write time, so successive runs don't overwrite each other's log. **Correction**: putting the expression directly inline in the Path field (`C:\data\import_log_#[now() as String {format: "yyyyMMdd_HHmm"}].csv`) threw "illegal file path" — the double quotes around the format string collide with the Path field's own attribute-string quoting under the hood. **Working fix**: compute the filename in a separate `Set Variable` first, then reference that variable in the Path field:
```
Set Variable: logFilename = #["C:\data\import_log_" ++ (now() as String {format: 'yyyyMMdd_HHmm'}) ++ ".csv"]
File Write Path: #[vars.logFilename]
```
Note the single quotes around `yyyyMMdd_HHmm` inside the Set Variable expression (double quotes there would hit the same collision, just one level removed — single quotes are equally valid DataWeave string delimiters and sidestep it). `HH` (24-hour), not `hh` (12-hour) — `hh` alone has no AM/PM component, so 2pm and 2am would both render `0200`, ambiguous for a log timestamp. Applied to Jewelry's inline `import_log.csv` write (section 2), `CleanupPetroleum`, and `CleanupBiWeeklyPayroll` — same pattern, same reasoning, all three. Studio configuration only (Set Variable + File Write Path), not a `.dwl` transform file.

### `SandboxName`/`SFUserName`/`WorkUnit` columns on `import_log.csv` (all three work units, 2026-07-20)
Added to identify which sandbox/user/work unit a given log file came from, now that testing moves between sandboxes (`ridlt--dp02` → `ridlt--dp04`, see connectivity notes) and all three work units share the same `import_log.csv` naming convention. Appended at the File Write step itself (not threaded through `vars.logEntries` at append time), so it's a one-line change to the existing Content field rather than touching every `Result & Log Pattern` append across the flow. `SandboxName`/`SFUserName` are the same literal across all three flows; `WorkUnit` differs per flow:

```
# CleanupJewelry
#[(vars.logEntries map (e) -> e ++ {SandboxName: "dp04", SFUserName: "Andrew", WorkUnit: "Jewelry"}) as CSV]

# CleanupPetroleum
#[(vars.logEntries map (e) -> e ++ {SandboxName: "dp04", SFUserName: "Andrew", WorkUnit: "Petroleum"}) as CSV]

# CleanupBiWeeklyPayroll
#[(vars.logEntries map (e) -> e ++ {SandboxName: "dp04", SFUserName: "Andrew", WorkUnit: "BiWeeklyPayroll"}) as CSV]
```

Column order becomes `..., error_message, SandboxName, SFUserName, WorkUnit` (appended at the end, after the existing Jewelry/Petroleum/BiWeeklyPayroll columns). Values are hardcoded literals for now, not read from the connector config or flow name — update `SandboxName`/`SFUserName` by hand in each Cleanup File Write's Content field when the sandbox/user changes. Applies to Jewelry's `CleanupJewelry` sub-flow, `CleanupPetroleum`, and `CleanupBiWeeklyPayroll` — same three locations as the timestamped-filename fix above.

### Log payload as JSON
```
#[output application/json --- payload]
```

### Log Salesforce Create response (exclude stackTrace)
```
#[output application/json --- 
    payload.items map (item) -> {
        (item - "exception"),
        (exception: {
            message: item.exception.message,
            successful: item.exception.successful,
            statusCode: item.exception.statusCode
        }) if (item.exception != null)
    }
]
```

### Access a field from current payload
```
#[payload.CompanyName]
```

### Reference a stored variable
```
#[vars.accountId]
```
