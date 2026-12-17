%dw 2.0
import stripDecimal, parseDate from usermodules::Utils
output application/java

// This service company's invoices, one entry per invoice number, in the order to create them (user, 2026-12-16):
//   { invoiceNo, licenseRow, lateRows }
// - Fee rows match the company on RECNUMB (vars.escLicenseByRecnumb / vars.escLateByRecnumb, from
//   transform-esc-fee-lookup-elevator.dwl).
// - Each ESCLicenseFee row is one invoice (an Invoice No is on at most one license row per company);
//   ESCLateFee rows with the same Invoice No go on it.
// - Late fee rows with no license row for their Invoice No: one late-fee-only invoice per Invoice No
//   (licenseRow = null).
// - Sorted by Invoice Date, oldest first; blank Invoice Date -> Payment Received Date; both blank sort
//   first (1/1/1900), same default as the old invoices.
var recnumb = stripDecimal(trim((vars.row.recnumb default "") as String))
var licenseRows = vars.escLicenseByRecnumb[recnumb] default []
var lateRows = vars.escLateByRecnumb[recnumb] default []

fun invNo(r) = stripDecimal(trim((r."Invoice No" default "") as String))

// Same date handling as transform-invoice-elevator-comp-lic.dwl: M/d/yyyy or yyyy-MM-dd, time part ignored
fun feeDate(s) = do {
    var t = trim((s default "") as String)
    var d = if (t == "") "" else (t splitBy " ")[0]
    ---
    if (d == "") null
    else if (d contains "-") d as Date {format: "yyyy-MM-dd"}
    else parseDate(d)
}
// Same Invoice Date rule as InvoiceDate__c: license fee row first, then the late fee rows
fun sortDate(g) =
    feeDate(g.licenseRow."Invoice Date")
    default ((g.lateRows default []) map feeDate($."Invoice Date") filter ($ != null))[0]
    default feeDate((g.licenseRow default g.lateRows[0])."Payment Received Date")
    default |1900-01-01|

var licenseNos = licenseRows map invNo($)
var lateByNo = lateRows groupBy (r) -> invNo(r)

var withLicense = licenseRows map (l) -> {
    invoiceNo: invNo(l),
    licenseRow: l,
    lateRows: lateByNo[invNo(l)] default []
}
var lateOnly = (keysOf(lateByNo) filter (k) -> not (licenseNos contains (k as String))) map (k) -> {
    invoiceNo: k as String,
    licenseRow: null,
    lateRows: lateByNo[k]
}
---
(withLicense ++ lateOnly) orderBy (g) -> sortDate(g)
