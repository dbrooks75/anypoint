%dw 2.0
import stripDecimal, feeDate, feeAmount from usermodules::Utils
output application/java

// Permit BLA (BusinessLicenseApplication), one per PaymentSerialElevator row with Result = "Found in Elevator"
// (user, 2026-12-26). Runs inside the AddBLAElevatorServiceCoPermit For Each; vars.permitRow is that row
// (PaymentSerialElevator.csv, plain column names from the PaymentSerialElevatorOutput query).
var p = vars.permitRow

// Payment Received Date from ESCPermitFee, matched on PaymentTabRow (user, 2026-12-26)
var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]
var paymentDate = feeDate(feeRow.PaymentReceivedDate)
---
{
    AccountId: vars.accountId,
    Status: "Approved",
    ApplicationType: "New",
    ApplicationCategory: "Basic",
    Category: "License",
    // Placeholder, same as the Service BLA: AppliedDate is required (assumed, not confirmed for Permit)
    AppliedDate: |1900-01-01T12:00:00Z|,
    // 'Install/Modernize Vertical Device Permit', Application_Type__c 'New' (InitLicenseTypeVerticalDevice)
    LicenseTypeId: vars.licenseTypeIdVerticalDevice,
    Fee_Payment_Required__c: true,
    AmountPaid: feeAmount(p.AllocatedAmount),
    PaymentDaterec: paymentDate,
    Payment_Received_Date__c: paymentDate,
    Trade__c: "Elevator",
    // No Description for now (user, 2026-12-26)
    // SiteStreet / SiteCity / SiteStateCode / SitePostalCode / SiteCountryCode: not yet defined (user, 2026-12-26)
    OwnerId: vars.ownerId
}
