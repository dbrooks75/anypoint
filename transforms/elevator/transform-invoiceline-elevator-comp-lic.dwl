%dw 2.0
import feeAmount, stripDecimal from usermodules::Utils
output application/java

// InvoiceLine__c records for one service company invoice, from ESCLicenseFee / ESCLateFee (user, 2026-12-23;
// replaces the payment.csv version, which is in git history). Runs inside the AddInvoiceElevatorServiceCoService
// For Each, after Invoice__c, when vars.invoiceId != null.
//
// vars.invoiceGroup = { invoiceNo, licenseRow, lateRows } (transform-invoice-groups-elevator-comp-lic.dwl).
// Output: { records, srcKeys, warnings }
//   records  - the list for the Create (Records: #[payload.records])
//   srcKeys  - each record's Payment Tab Row, same order, for the log (Set Variable invoiceLineSrc)
//   warnings - delq_pmt rows that got no late fee line, for the log (see below)
//
// One line per fee row (user, 2026-12-16): the license fee row -> Base Fee, each late fee row -> Late Fee.
// delq_pmt special case (user, 2026-12-16): a license row whose Note starts with "delq_pmt" also gets a
// Late Fee line of Amount Received - Amount Billed; a difference that isn't positive is logged, no line.
var g = vars.invoiceGroup
var lic = g.licenseRow

fun tabRow(r) = stripDecimal(trim((r."Payment Tab Row" default "") as String))

// UnitPrice = Amount To Convert (user, 2026-12-23), including a delq_pmt row's Base Fee line (user, 2026-12-24);
// blank -> 0, same as the old design
fun line(r, lineType, price) = {
    Invoice__c: vars.invoiceId,
    Quantity__c: 1,
    LineType__c: lineType,   // "Base Fee" or "Late Fee" (user, 2026-12-23)
    ProrateFactor__c: 100,
    UnitPrice__c: price default 0,
    Notes__c: r.Location     // Location, same as the old design (user, 2026-10-22)
    // OwnerId left out: the field doesn't exist on InvoiceLine__c (user, 2026-10-22)
}

var isDelq = lic != null and (lower(trim((lic.Note default "") as String)) startsWith "delq_pmt")
var delqDiff = if (isDelq) (feeAmount(lic."Amount Received") default 0) - (feeAmount(lic."Amount Billed") default 0) else 0

// [ { rec, key } ] in creation order: license line, its delq_pmt late line, then the late fee rows
var items =
    (if (lic != null) [{ rec: line(lic, "Base Fee", feeAmount(lic."Amount To Convert")), key: tabRow(lic) }] else [])
    ++ (if (isDelq and delqDiff > 0) [{ rec: line(lic, "Late Fee", delqDiff), key: tabRow(lic) }] else [])
    ++ ((g.lateRows default []) map (r) -> { rec: line(r, "Late Fee", feeAmount(r."Amount To Convert")), key: tabRow(r) })
---
{
    records: items map $.rec,
    srcKeys: items map $.key,
    warnings: if (isDelq and delqDiff <= 0)
        [{ key: tabRow(lic), message: "delq_pmt row: Amount Received - Amount Billed = " ++ (delqDiff as String) ++ ", no late fee line" }]
        else []
}
