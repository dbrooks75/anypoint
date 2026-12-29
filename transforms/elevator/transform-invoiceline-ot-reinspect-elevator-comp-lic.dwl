%dw 2.0
import stripDecimal, feeAmount from usermodules::Utils
output application/java

// Overtime / Reinspection InvoiceLine__c: one per Invoice (spec BHJ 2026.12.18; user, 2026-12-27). Runs in
// AddInvoiceElevatorServiceCoOTReinspect when vars.otReinspectInvoiceId != null.
//   Overtime     - 125 x overtime_hrs
//   Reinspection - Amount Received x 1
// Not set: Invoice Line Name (autonumber), Amount, Net Amount (formulas), OwnerId (no such field).
var item = vars.otReinspectRow
var f = item.fee
var isOvertime = item.feeType == "Overtime"

fun filled(v) = trim((v default "") as String) != ""
fun ref(v) = stripDecimal(trim((v default "") as String))
---
{
    Invoice__c: vars.otReinspectInvoiceId,
    // Blank overtime_hrs -> 0
    Quantity__c: if (isOvertime) (feeAmount(f.overtime_hrs) default 0) else 1,
    LineType__c: "Base Fee",
    ProrateFactor__c: 100,
    UnitPrice__c: if (isOvertime) 125 else (feeAmount(f.AmountReceived) default 0),
    ReferenceNumber__c:
        if (filled(f.check_no)) ref(f.check_no)
        else if (filled(f.moneyord_no)) ref(f.moneyord_no)
        else if (filled(f.cashrecpt_no)) ref(f.cashrecpt_no)
        else null,
    Notes__c: f.Location
}
