%dw 2.0
import feeAmount, feeDate, stripDecimal from usermodules::Utils
output application/java

// Overtime / Reinspection Payment__c: one per Invoice (spec BHJ 2026.12.18; user, 2026-12-27). Runs in
// AddInvoiceElevatorServiceCoOTReinspect after the InvoiceLine Create, when vars.otReinspectInvoiceId != null.
// The payment-table columns (check_no ... ltr_printed_date) are joined onto both CSVs in Access by invoice number.
// Not set: BusinessLicenseApplication__c (these fees have no BLA), Name (autonumber), OwnerId (no such field).
var item = vars.otReinspectRow
var f = item.fee

fun filled(v) = trim((v default "") as String) != ""
fun ref(v) = stripDecimal(trim((v default "") as String))

// Payment Received Date, blank -> 1/1/1900, same as the Service and Permit payments
var recDate = feeDate(f.PaymentReceivedDate) default |1900-01-01|
---
{
    Invoice__c: vars.otReinspectInvoiceId,
    Amount__c: feeAmount(f.AmountReceived) default 0,
    PaymentDate__c: recDate,
    ReceiptDate__c: recDate,
    Payment_Method__c:
        if (filled(f.check_no)) "Check"
        else if (filled(f.moneyord_no)) "Money Order"
        else if (filled(f.cashrecpt_no)) "Cash"
        else if (filled(f.credit_card)) "Credit Card"
        else null,
    // P, or blank with a Deposit Date -> Completed; anything else -> Pending (user, 2026-12-27)
    Payment_Status__c: if (item.paid) "Completed" else "Pending",
    ReferenceNumber__c:
        if (filled(f.check_no)) ref(f.check_no)
        else if (filled(f.moneyord_no)) ref(f.moneyord_no)
        else if (filled(f.cashrecpt_no)) ref(f.cashrecpt_no)
        else null,
    // Five lines, same as the Service and Permit payments; blank value -> label only
    Notes__c: [
        "Location: " ++ (f.Location default ""),
        "Deposit Voucher: " ++ (f.deposit_voucher default ""),
        "Deposit Date: " ++ (f.deposit_date default ""),
        "Delinquent: " ++ (f.delinquent default ""),
        "Printed Date: " ++ (f.ltr_printed_date default "")
    ] joinBy "\n"
}
