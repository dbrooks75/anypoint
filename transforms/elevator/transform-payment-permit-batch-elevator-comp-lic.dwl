%dw 2.0
import feeAmount, feeDate, stripDecimal from usermodules::Utils
output application/java

// Batch version of transform-payment-permit-elevator-comp-lic.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
fun filled(v) = trim((v default "") as String) != ""
fun ref(v) = stripDecimal(trim((v default "") as String))
---
(vars.permitSent default []) map (item) -> do {
    var p = item.row
    var f = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]

    // Payment Received Date, blank -> 1/1/1900, same as the Service payments
    var recDate = feeDate(f.PaymentReceivedDate) default |1900-01-01|
    ---
    {
        BusinessLicenseApplication__c: item.blaId,
        Invoice__c: item.invoiceId,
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
}
