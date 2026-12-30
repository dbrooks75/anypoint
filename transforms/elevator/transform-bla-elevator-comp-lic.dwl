%dw 2.0
import stripDecimal, streetFor, padZip, feeDate, feeAmount, noonUtc, escApplicationType from usermodules::Utils
output application/java

var coLicenseNo = vars.row.co_license_no default ""
var hasCompany = vars.company != null

// All payment rules come from ESCLicenseFee, not payment.csv (user, 2026-12-22). This company's license fee
// rows (vars.escLicenseByRecnumb, transform-esc-fee-lookup-elevator.dwl), matched on RECNUMB only: the fee
// table has no SourceFileType. A row counts as a payment when it has a Payment Received Date.
var feeRows = (vars.escLicenseByRecnumb default {})[stripDecimal(trim((vars.row.recnumb default "") as String))] default []

// ApplicationType: Renewal for a 2026 payment with License Fee Type Renewal, else New (escApplicationType in Utils.dwl)
var applicationType = escApplicationType(vars.row.recnumb, vars.escLicenseByRecnumb)

// Payments with a Payment Received Date, for the date-based rules (latest payment, 2026 check)
var datedPayments = feeRows filter (r) -> feeDate(r."Payment Received Date") != null

var latestPayment = if (sizeOf(datedPayments) > 0)
        (datedPayments orderBy (r) -> feeDate(r."Payment Received Date"))[-1]
    else null

var has2026Payment = sizeOf(datedPayments filter (r) ->
    (feeDate(r."Payment Received Date") as String {format: "yyyy"}) == "2026") > 0

// Historical -> Approved; Current -> Approved only with a 2026 payment, else Draft
var status =
    if ((vars.row.SourceFileType default "") == "Historical") "Approved"
    else if (has2026Payment) "Approved"
    else "Draft"

// PaymentDate: latest Payment Received Date, null when Draft
var paymentDate = if (status == "Draft" or latestPayment == null) null else feeDate(latestPayment."Payment Received Date")

// Omni_JSON_Data__c: AnswerList JSON built from vars.aqrQuestions (transform-aqr-questions-elevator-comp-lic.dwl,
// computed before this transform), same shape as the other work units (flow-designs.md section 10).
// Dates are written as ISO strings ("2015-03-01"); empty answers are included with a null value.
var omniJsonData = write(
    { AnswerList: vars.aqrQuestions map (q) -> {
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
    Status: status,
    ApplicationType: applicationType,
    ApplicationCategory: "Basic",
    Category: "License",
    // Placeholder (same as Petroleum): AppliedDate is required, real source still an open question
    AppliedDate: |1900-01-01T12:00:00Z|,
    // Approved Date: null, so left out (same result as setting it to null)
    LicenseTypeId: vars.licenseTypeId,
    Fee_Payment_Required__c: true,
    // 0 when Draft (same as Petroleum); otherwise Amount Received of the latest payment
    AmountPaid: if (status == "Draft") 0
                else if (latestPayment != null) feeAmount(latestPayment."Amount Received")
                else null,
    // Standard Date/Time field, sent as noon UTC so the calendar day holds in US timezones (user, 2026-12-28)
    PaymentDate: noonUtc(paymentDate),
    // Payment_Received_Date__c not set: a Salesforce Flow sets it when the invoice is fully paid (user, 2026-12-28)
    Trade__c: "Elevator",
    Omni_JSON_Data__c: omniJsonData,
    // LicensePermitNameId (lookup to the Business License) is set by an Update after the Business
    // License is created, same as Jewelry/Petroleum (section 12) — not at BLA create
    Description: "Legacy co_license_no: " ++ coLicenseNo,
    // Site address = the Mailing address, from the matched company row (same as the Mailing Address__c)
    // (all null when there was no single company match)
    SiteStreet: if (hasCompany) streetFor(vars.company.add1, vars.company.add2, "Mailing") else null,
    SiteCity: if (hasCompany) vars.company.city else null,
    SiteStateCode: if (hasCompany) upper(vars.company.state default "") else null,
    SitePostalCode: if (hasCompany) padZip(vars.company.zip) else null,
    SiteCountryCode: if (hasCompany) "US" else null,
    // The Contact created for this company, as for Jewelry (user, 2026-12-30); null when it has none
    PrimaryOwnerId: vars.contactId,
    OwnerId: vars.ownerId
}
