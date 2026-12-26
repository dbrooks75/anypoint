%dw 2.0
output application/java

// Sets the Permit BLA's LicensePermitNameId to its Business License (spec row "License Permit Name ID":
// one Business License per BLA, set this field to it), same as transform-bla-license-update.dwl but with the
// Permit variables, so the Service blaId/businessLicenseId are left alone.
---
{
    Id: vars.permitBlaId,
    LicensePermitNameId: vars.permitBusinessLicenseId
}
