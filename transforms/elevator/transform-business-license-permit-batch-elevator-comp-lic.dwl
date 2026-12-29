%dw 2.0
import stripDecimal, feeDate, noonUtc, zeroPad from usermodules::Utils
output application/java

// Batch version of transform-business-license-permit-elevator-comp-lic.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
---
(vars.permitSent default []) map (item) -> do {
    var serialNo = stripDecimal(trim((item.row.SerialNo default "") as String))

    // Dates from the elevator row with this serial number (vars.elevatorBySerial, first match):
    //   Issue_Date__c / Expiration_Date__c = last_insp_date as is (user, 2026-12-26)
    //   PeriodStart = last_insp_date minus one year; PeriodEnd = last_insp_date minus one day (spec)
    // feeDate accepts M/d/yyyy or yyyy-MM-dd and ignores a time part. Blank or no match -> all null.
    var lastInsp = feeDate((vars.elevatorBySerial default {})[serialNo].last_insp_date)
    ---
    {
        AccountId: vars.accountId,
        Business_License_Application__c: item.blaId,
        // "ESCPERMIT-" + serial number zero-padded to 7 digits (user, 2026-12-26); longer serials are unchanged
        Name: "ESCPERMIT-" ++ zeroPad(serialNo, 7),
        Legacy_License_Number__c: serialNo,
        RegulatoryAuthorizationTypeId: vars.licenseTypeIdVerticalDevice,   // user, 2026-12-26
        Issue_Date__c: lastInsp,
        Expiration_Date__c: noonUtc(lastInsp),
        PeriodStart: noonUtc(if (lastInsp != null) lastInsp - |P1Y| else null),
        PeriodEnd: noonUtc(if (lastInsp != null) lastInsp - |P1D| else null),
        // All payment data are set, so Active (spec)
        Status: "Active",
        OwnerId: vars.ownerId
    }
}
