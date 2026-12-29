%dw 2.0
import feeAmount from usermodules::Utils
output application/java

// Batch version of transform-invoiceline-permit-elevator-comp-lic.dwl (2026-12-29): same field mapping, one record per item in
// vars.permitSent. Keep the two in step until the one-at-a-time version is retired.
---
(vars.permitSent default []) map (item) -> do {
    var p = item.row
    ---
    {
        Invoice__c: item.invoiceId,
        Quantity__c: 1,
        // Spec says "Registration Fee", but there's no such picklist value yet: "Base Fee" for now, to change later
        // (user, 2026-12-27)
        LineType__c: "Base Fee",
        ProrateFactor__c: 100,
        UnitPrice__c: feeAmount(p.AllocatedAmount) default 0,
        Notes__c: p.Location
    }
}
