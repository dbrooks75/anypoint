%dw 2.0
import parseDate from usermodules::Utils
output application/java

// Invoice__c for the service company BLA, from ESCLicenseFee / ESCLateFee (user, 2026-12-16; replaces the
// payment.csv version, which is in git history). In progress: more fields to follow from the user.
//
// vars.invoiceGroup is one invoice number's rows for this company (set inside the AddInvoiceElevatorServiceCoService
// For Each over transform-invoice-groups-elevator-comp-lic.dwl): { invoiceNo, licenseRow, lateRows }. licenseRow is the
// ESCLicenseFee row (null for a late-fee-only invoice); lateRows are the matching ESCLateFee rows.
// The invoice-level values come from the license fee row, or the first late fee row when there isn't one.
var g = vars.invoiceGroup
var src = g.licenseRow default g.lateRows[0]

// Date text from the fee tables. Their columns were changed to Short Text, so the exact format is not
// confirmed yet: accept M/d/yyyy or yyyy-MM-dd, ignoring any time part after a space.
fun feeDate(s) = do {
    var t = trim((s default "") as String)
    var d = if (t == "") "" else (t splitBy " ")[0]
    ---
    if (d == "") null
    else if (d contains "-") d as Date {format: "yyyy-MM-dd"}
    else parseDate(d)
}

// Invoice Date: the license fee row's first, else the first late fee row's that has one (user, 2026-12-16)
var invoiceDate = feeDate(g.licenseRow."Invoice Date")
    default ((g.lateRows default []) map feeDate($."Invoice Date") filter ($ != null))[0]
var receivedDate = feeDate(src."Payment Received Date")

// Every row on this invoice (license fee row, if any, plus late fee rows)
var allRows = (if (g.licenseRow != null) [g.licenseRow] else []) ++ (g.lateRows default [])
// Paid when every row's Paid Status is P, otherwise Sent (user, 2026-12-16). Counts the rows that aren't P
// with filter/sizeOf rather than `every`, which failed to resolve in Studio before (see
// transform-elevator-drop-blank-rows.dwl)
var allPaid = sizeOf(allRows filter (r) -> upper(trim((r."Paid Status" default "") as String)) != "P") == 0
---
{
    Account__c: vars.accountId,
    BusinessLicenseApplication__c: vars.blaId,
    // Invoice Date + 30 days; blank Invoice Date -> Payment Received Date (user, 2026-12-16)
    DueDate__c: if (invoiceDate != null) invoiceDate + |P30D| else receivedDate,
    // Invoice Date, license fee row first, then late fee rows (user, 2026-12-16); null when all are blank
    InvoiceDate__c: invoiceDate,
    InvoiceStatus__c: if (allPaid) "Paid" else "Sent",
    // Invoice No (user, 2026-12-16); already trimmed and decimal-stripped by the grouping transform; blank -> null
    Legacy_Invoice_Number__c: if ((g.invoiceNo default "") != "") g.invoiceNo else null,
    OwnerId: vars.ownerId
    // more fields to follow (user, 2026-12-16)
}
