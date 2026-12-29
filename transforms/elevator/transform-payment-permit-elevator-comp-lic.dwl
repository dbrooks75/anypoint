%dw 2.0
import feeAmount, feeDate, stripDecimal from usermodules::Utils
output application/java

// Permit Payment__c: one per Permit Invoice (spec PAYMENT (Permit), BHJ 2026.09.11-2026.12.04; user, 2026-12-27).
// Runs in AddInvoiceElevatorServiceCoPermit after the InvoiceLine Create, when vars.permitInvoiceId != null.
// vars.permitRow is the PaymentSerialElevator row; the ESCPermitFee row with the same PaymentTabRow supplies the
// payment date, Paid Status and the payment-table columns.
//
// check_no, moneyord_no, cashrecpt_no, credit_card, deposit_voucher, deposit_date, delinquent and
// ltr_printed_date come from the payment table, joined onto ESCPermitFee.csv in Access by invoice number (user,
// 2026-12-27; same columns as the Service fee CSVs). Until they're added they read as blank: no Payment_Method__c /
// ReferenceNumber__c, and labels only in Notes__c.
// Not set: Name (autonumber), OwnerId (no such field on Payment__c).
var p = vars.permitRow
var f = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]

fun filled(v) = trim((v default "") as String) != ""
fun ref(v) = stripDecimal(trim((v default "") as String))

// Payment Received Date, blank -> 1/1/1900, same as the Service payments
var recDate = feeDate(f.PaymentReceivedDate) default |1900-01-01|
---
{
    BusinessLicenseApplication__c: vars.permitBlaId,
    Invoice__c: vars.permitInvoiceId,
    // Allocated Amount (spec): the serial's share of the payment
    Amount__c: feeAmount(p.AllocatedAmount) default 0,
    PaymentDate__c: recDate,
    ReceiptDate__c: recDate,
    Payment_Method__c:
        if (filled(f.check_no)) "Check"
        else if (filled(f.moneyord_no)) "Money Order"
        else if (filled(f.cashrecpt_no)) "Cash"
        else if (filled(f.credit_card)) "Credit Card"
        else null,
    // P -> Completed, anything else -> Pending (spec; user, 2026-12-27). Service uses Sent instead.
    Payment_Status__c: if (upper(trim((f.PaidStatus default "") as String)) == "P") "Completed" else "Pending",
    ReferenceNumber__c:
        if (filled(f.check_no)) ref(f.check_no)
        else if (filled(f.moneyord_no)) ref(f.moneyord_no)
        else if (filled(f.cashrecpt_no)) ref(f.cashrecpt_no)
        else null,
    // Five lines, same as the Service payments; blank value -> label only
    Notes__c: [
        "Location: " ++ (p.Location default ""),
        "Deposit Voucher: " ++ (f.deposit_voucher default ""),
        "Deposit Date: " ++ (f.deposit_date default ""),
        "Delinquent: " ++ (f.delinquent default ""),
        "Printed Date: " ++ (f.ltr_printed_date default "")
    ] joinBy "\n"
}
