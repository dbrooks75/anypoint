%dw 2.0
output application/java

// Batch version of transform-bla-permit-license-update-elevator.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
---
(vars.permitSent default []) map (item) -> {
    Id: item.blaId,
    LicensePermitNameId: item.licenseId
}
