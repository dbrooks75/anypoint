%dw 2.0
import stripDecimal, feeAmount from usermodules::Utils
output application/java

// Permit InvoiceLine__c: one per Permit Invoice (spec BHJ 2026.12.14). Runs in AddInvoiceElevatorServiceCoPermit
// when vars.permitInvoiceId != null; vars.permitRow is the PaymentSerialElevator row (user, 2026-12-27).
// Not set: Invoice Line Name (autonumber), Amount (formula Quantity__c * UnitPrice__c), Net Amount (formula),
// OwnerId (no such field).
var p = vars.permitRow

// ReferenceNumber__c comes from the payment table, joined by invoice number (user, 2026-12-27). Assumes that join
// is done in Access onto ESCPermitFee.csv (as for the Service fee CSVs), adding check_no, moneyord_no and
// cashrecpt_no; the row is found on PaymentTabRow, same lookup as the Permit BLA and Invoice.
var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]
fun filled(v) = trim((v default "") as String) != ""
fun ref(v) = stripDecimal(trim((v default "") as String))
---
{
    Invoice__c: vars.permitInvoiceId,
    Quantity__c: 1,
    // Spec says "Registration Fee", but there's no such picklist value yet: "Base Fee" for now, to change later
    // (user, 2026-12-27)
    LineType__c: "Base Fee",
    ProrateFactor__c: 100,
    UnitPrice__c: feeAmount(p.AllocatedAmount) default 0,
    // The one of check_no / moneyord_no / cashrecpt_no that isn't empty; null when all three are (user, 2026-12-27)
    ReferenceNumber__c:
        if (filled(feeRow.check_no)) ref(feeRow.check_no)
        else if (filled(feeRow.moneyord_no)) ref(feeRow.moneyord_no)
        else if (filled(feeRow.cashrecpt_no)) ref(feeRow.cashrecpt_no)
        else null,
    Notes__c: p.Location
}
