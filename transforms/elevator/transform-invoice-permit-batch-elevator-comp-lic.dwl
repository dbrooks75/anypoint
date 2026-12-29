%dw 2.0
import stripDecimal, feeDate from usermodules::Utils
output application/java

// Batch version of transform-invoice-permit-elevator-comp-lic.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
---
(vars.permitSent default []) map (item) -> do {
    var p = item.row

    // Paid Status from ESCPermitFee, matched on PaymentTabRow, same lookup as the Permit BLA (user, 2026-12-27)
    var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]
    var paidStatus = upper(trim((feeRow.PaidStatus default "") as String))

    var invoiceDate = feeDate(p.InvoiceDate)
    var invoiceNo = stripDecimal(trim((p.InvoiceNo default "") as String)) default ""
    ---
    {
        Account__c: vars.accountId,
        BusinessLicenseApplication__c: item.blaId,
        // Permit Fee (1%) picklist value (user, 2026-12-27)
        Billing_Type__c: "Permit Fee (1%)",
        // Due Date = Invoice Date (spec: nothing in the payment table; user, 2026-12-27)
        DueDate__c: invoiceDate,
        InvoiceDate__c: invoiceDate,
        // P -> Paid, anything else (B) -> Sent (spec; user, 2026-12-27)
        InvoiceStatus__c: if (paidStatus == "P") "Paid" else "Sent",
        Legacy_Invoice_Number__c: if (invoiceNo != "") invoiceNo else null,
        OwnerId: vars.ownerId
    }
}
