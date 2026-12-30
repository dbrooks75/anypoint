%dw 2.0
import stripDecimal, feeDate, feeAmount, noonUtc, padZip from usermodules::Utils
output application/java

// Batch version of transform-bla-permit-elevator-comp-lic.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
---
(vars.permitSent default []) map (item) -> do {
    var p = item.row

    // Payment Received Date from ESCPermitFee, matched on PaymentTabRow (user, 2026-12-26)
    var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]
    var paymentDate = feeDate(feeRow.PaymentReceivedDate)

    // Site address = the elevator's converted location (spec BHJ 2026.12.07): ElevatorLocationMap row for this
    // SerialNo (vars.locationBySerial, transform-location-map-lookup-elevator.dwl; first match). All null with no match.
    var loc = (vars.locationBySerial default {})[stripDecimal(trim((p.SerialNo default "") as String))]
    var hasLoc = loc != null

    // Omni_JSON_Data__c: AnswerList JSON built from item.questions (computed before this transform),
    // same shape as the Service BLA (user, 2026-12-27). Dates as ISO strings; empty answers included as null.
    var omniJsonData = write(
        { AnswerList: (item.questions default []) map (q) -> {
            value: q.value,
            dataType: q.dataType,
            answeredIndex: q.answeredIndex,
            category: q.category,
            questionText: q.questionText,
            versionId: q.versionId
        }},
        "application/json"
    )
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
        // Standard Date/Time field, sent as noon UTC so the calendar day holds in US timezones (user, 2026-12-28)
        PaymentDate: noonUtc(paymentDate),
        // Payment_Received_Date__c not set: a Salesforce Flow sets it when the invoice is fully paid (user, 2026-12-28)
        Trade__c: "Elevator",
        Omni_JSON_Data__c: omniJsonData,
        // No Description for now (user, 2026-12-26)
        SiteStreet: if (hasLoc) loc.street_address else null,
        SiteCity: if (hasLoc) loc.city else null,
        SiteStateCode: if (hasLoc) upper(loc.state default "") else null,
        SitePostalCode: if (hasLoc) padZip(loc.zip) else null,
        SiteCountryCode: if (hasLoc) "US" else null,
        // The Contact created for this company, as for Jewelry (user, 2026-12-30); null when it has none
        PrimaryOwnerId: vars.contactId,
        OwnerId: vars.ownerId
    }
}
