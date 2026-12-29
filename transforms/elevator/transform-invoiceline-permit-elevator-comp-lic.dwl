%dw 2.0
import feeAmount from usermodules::Utils
output application/java

// Permit InvoiceLine__c: one per Permit Invoice (spec BHJ 2026.12.14). Runs in AddInvoiceElevatorServiceCoPermit
// when vars.permitInvoiceId != null; vars.permitRow is the PaymentSerialElevator row (user, 2026-12-27).
// Not set: Invoice Line Name (autonumber), Amount (formula Quantity__c * UnitPrice__c), Net Amount (formula),
// OwnerId (no such field).
// ReferenceNumber__c isn't set: InvoiceLine__c has no such field (test run, 2026-12-29); it's on Payment__c.
var p = vars.permitRow
---
{
    Invoice__c: vars.permitInvoiceId,
    Quantity__c: 1,
    // Spec says "Registration Fee", but there's no such picklist value yet: "Base Fee" for now, to change later
    // (user, 2026-12-27)
    LineType__c: "Base Fee",
    ProrateFactor__c: 100,
    UnitPrice__c: feeAmount(p.AllocatedAmount) default 0,
    Notes__c: p.Location
}
