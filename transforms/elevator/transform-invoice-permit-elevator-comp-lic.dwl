%dw 2.0
import stripDecimal, feeDate from usermodules::Utils
output application/java

// Permit Invoice__c: one per Permit BLA, i.e. one per PaymentSerialElevator row (spec BHJ 2026.12.04: one
// Invoice per source record by Serial Number). Runs inside the AddBLAElevatorServiceCoPermit For Each, after the
// Permit BLA is created; vars.permitRow is the PaymentSerialElevator row (user, 2026-12-27).
// Not set: Balance Due, Total Amount, Payments Received (formula / roll-ups), Name (autonumber),
// Fee Breakdown (skipped, same as the Service invoice).
var p = vars.permitRow

// Paid Status from ESCPermitFee, matched on PaymentTabRow, same lookup as the Permit BLA (user, 2026-12-27)
var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]
var paidStatus = upper(trim((feeRow.PaidStatus default "") as String))

var invoiceDate = feeDate(p.InvoiceDate)
var invoiceNo = stripDecimal(trim((p.InvoiceNo default "") as String)) default ""
---
{
    Account__c: vars.accountId,
    BusinessLicenseApplication__c: vars.permitBlaId,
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
