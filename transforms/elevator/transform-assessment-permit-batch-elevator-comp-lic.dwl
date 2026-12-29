%dw 2.0
import stripDecimal from usermodules::Utils
output application/java

// Batch version of transform-assessment-permit-elevator-comp-lic.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
---
(vars.permitSent default []) map (item) -> do {
    var serialNo = stripDecimal(trim((item.row.SerialNo default "") as String))
    var elev = (vars.elevatorBySerial default {})[serialNo]

    // Comments: hoist_size and gov_size from the elevator row (user, 2026-12-26; more fields may follow),
    // one "label: value" line each, value blank when the source is blank or there's no elevator match.
    var comments = [
        "hoist_size: " ++ ((elev.hoist_size default "") as String),
        "gov_size: " ++ ((elev.gov_size default "") as String)
    ] joinBy "\n"
    ---
    {
        AccountId: vars.accountId,
        BusinessLicenseApplication__c: item.blaId,
        AssessmentStatus: "Completed",
        Name: "Universal License Assessment",
        Type: "LicensingAndPermitting",
        // Off for now (user, 2026-12-29): the create fails with INVALID_FIELD_FOR_INSERT_UPDATE on Comments, although the
        // field exists in dp04. Waiting on the Salesforce admin; uncomment when it's writable.
        // Comments: comments,
        // EffectiveDateTime: not in the Permit spec; left out until the user decides (Service uses date_first_issued)
        OwnerId: vars.ownerId
    }
}
