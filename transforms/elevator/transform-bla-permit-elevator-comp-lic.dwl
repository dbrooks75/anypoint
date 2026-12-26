%dw 2.0
import stripDecimal, feeDate, feeAmount, padZip from usermodules::Utils
output application/java

// Permit BLA (BusinessLicenseApplication), one per PaymentSerialElevator row with Result = "Found in Elevator"
// (user, 2026-12-26). Runs inside the AddBLAElevatorServiceCoPermit For Each; vars.permitRow is that row
// (PaymentSerialElevator.csv, plain column names from the PaymentSerialElevatorOutput query).
var p = vars.permitRow

// Payment Received Date from ESCPermitFee, matched on PaymentTabRow (user, 2026-12-26)
var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]
var paymentDate = feeDate(feeRow.PaymentReceivedDate)

// Site address = the elevator's converted location (spec BHJ 2026.12.07): ElevatorLocationMap row for this
// SerialNo (vars.locationBySerial, transform-location-map-lookup-elevator.dwl; first match). All null with no match.
var loc = (vars.locationBySerial default {})[stripDecimal(trim((p.SerialNo default "") as String))]
var hasLoc = loc != null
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
    SiteStreet: if (hasLoc) loc.street_address else null,
    SiteCity: if (hasLoc) loc.city else null,
    SiteStateCode: if (hasLoc) upper(loc.state default "") else null,
    SitePostalCode: if (hasLoc) padZip(loc.zip) else null,
    SiteCountryCode: if (hasLoc) "US" else null,
    OwnerId: vars.ownerId
}
