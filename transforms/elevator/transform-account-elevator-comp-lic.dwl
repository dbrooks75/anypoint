%dw 2.0
import padZip from usermodules::Utils
output application/java

// Name, Phone and the Billing address come from the matched company row (vars.company, set by
// MatchCompanyElevatorServiceCo, which now runs before this transform), not comp_lic (user, 2026-10-22).
// No single company match: Name falls back to comp_lic.name (Account Name is required), the rest are null.
var c = vars.company
var hasCompany = c != null
---
{
    RecordTypeId: vars.accountRecordTypeId,
    Name: if (hasCompany and (c.name default "") != "") c.name else vars.row.name,
    BillingStreet: if (hasCompany) (c.add1 default "") ++
                   (if ((c.add2 default "") != "") " " ++ (c.add2 default "") else "") else null,
    BillingCity: if (hasCompany) c.city else null,
    BillingStateCode: if (hasCompany) upper(c.state default "") else null,
    BillingPostalCode: if (hasCompany) padZip(c.zip) else null,
    Phone: if (hasCompany) c.phone else null,
    // Standard field (no __c); from comp_lic, so it's set even without a company match (user, 2026-12-15)
    AccountNumber: vars.row.recnumb,
    Preferred_Method_of_Comm__c: "Mail",
    Conversion_Identifier__c: "R3-Conversion",   // changed from "R1.1 - Conversion" (user, 2026-12-15)
    OwnerId: vars.ownerId
}
