%dw 2.0
import stripDecimal, feeAmount, feeDate from usermodules::Utils
output application/java

// This service company's Overtime and Reinspection fee rows, one item per future Invoice (spec BHJ 2026.12.18:
// one Invoice, InvoiceLine and Payment per record). Runs at the start of AddInvoiceElevatorServiceCoOTReinspect:
//   Set Variable otReinspectRows = #[payload]
// An empty list means no such fees, so the For Each runs zero times.
//
// Sources: ESCOvertime.csv / ESCReinspectionFee.csv (queries ESCOvertimeOutput / ESCReinspectionFeeOutput, plain
// column names), each grouped by RECNUMB in the main flow (vars.escOvertimeByRecnumb /
// vars.escReinspectionByRecnumb, transform-esc-fee-lookup-elevator.dwl).
//
// Each item: { feeType, paid, warning, fee }
//   feeType - "Overtime" or "Reinspection"; sets Billing Type, Quantity and UnitPrice in the later transforms
//   paid    - Paid Status P, or blank with a Deposit Date (user, 2026-12-27); used by the Invoice and Payment
//   warning - text for the log, or null: a paid Overtime row whose Amount Received isn't 125 x overtime_hrs, so
//             its Invoice won't balance (proposed, not confirmed)
//   fee     - the CSV row
// Oldest Invoice Date first, blank dates first, same order as the Service invoices.
var key = stripDecimal(trim((vars.row.recnumb default "") as String))

fun filled(v) = trim((v default "") as String) != ""

fun isPaid(r) = do {
    var status = upper(trim((r.PaidStatus default "") as String))
    ---
    (status == "P") or ((status == "") and filled(r.deposit_date))
}

fun overtimeWarning(r) = do {
    var expected = 125 * (feeAmount(r.overtime_hrs) default 0)
    var received = feeAmount(r.AmountReceived) default 0
    ---
    if (isPaid(r) and (received != expected))
        "Overtime: Amount Received " ++ (received as String) ++ ", expected 125 x overtime_hrs = " ++ (expected as String)
    else null
}

fun sortKey(r) = do {
    var d = feeDate(r.InvoiceDate)
    ---
    if (d == null) "" else d as String {format: "yyyy-MM-dd"}
}

var overtime = ((vars.escOvertimeByRecnumb default {})[key] default []) map (r) ->
    { feeType: "Overtime", paid: isPaid(r), warning: overtimeWarning(r), fee: r }
var reinspection = ((vars.escReinspectionByRecnumb default {})[key] default []) map (r) ->
    { feeType: "Reinspection", paid: isPaid(r), warning: null, fee: r }
---
(overtime ++ reinspection) orderBy (item) -> sortKey(item.fee)
