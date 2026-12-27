%dw 2.0
import stripDecimal, feeDate from usermodules::Utils
output application/java

// Overtime / Reinspection Invoice__c: one per fee row (spec BHJ 2026.12.18; user, 2026-12-27). Runs in the
// AddInvoiceElevatorServiceCoOTReinspect For Each; vars.otReinspectRow is one item from
// transform-ot-reinspect-rows-elevator-comp-lic.dwl.
// Tied to the Account only: BusinessLicenseApplication__c is not set (these fees have no BLA).
// Not set: Balance Due (formula), Total Amount, Payments Received (roll-ups), Name (autonumber), Fee Breakdown.
var item = vars.otReinspectRow
var f = item.fee

var invoiceDate = feeDate(f.InvoiceDate)
var invoiceNo = stripDecimal(trim((f.InvoiceNo default "") as String)) default ""
---
{
    Account__c: vars.accountId,
    // Exact picklist values not confirmed
    Billing_Type__c: if (item.feeType == "Overtime") "Overtime" else "Reinspection Fee",
    DueDate__c: invoiceDate,
    InvoiceDate__c: invoiceDate,
    // P, or blank with a Deposit Date -> Paid; anything else -> Sent (user, 2026-12-27)
    InvoiceStatus__c: if (item.paid) "Paid" else "Sent",
    Legacy_Invoice_Number__c: if (invoiceNo != "") invoiceNo else null,
    OwnerId: vars.ownerId
}
