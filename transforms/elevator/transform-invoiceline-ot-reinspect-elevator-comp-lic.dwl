%dw 2.0
import feeAmount from usermodules::Utils
output application/java

// Overtime / Reinspection InvoiceLine__c: one per Invoice (spec BHJ 2026.12.18; user, 2026-12-27). Runs in
// AddInvoiceElevatorServiceCoOTReinspect when vars.otReinspectInvoiceId != null.
//   Overtime     - 125 x overtime_hrs
//   Reinspection - Amount Received x 1
// Not set: Invoice Line Name (autonumber), Amount, Net Amount (formulas), OwnerId (no such field).
// ReferenceNumber__c isn't set: InvoiceLine__c has no such field (test run, 2026-12-29); it's on Payment__c.
var item = vars.otReinspectRow
var f = item.fee
var isOvertime = item.feeType == "Overtime"
---
{
    Invoice__c: vars.otReinspectInvoiceId,
    // Blank overtime_hrs -> 0
    Quantity__c: if (isOvertime) (feeAmount(f.overtime_hrs) default 0) else 1,
    LineType__c: "Base Fee",
    ProrateFactor__c: 100,
    UnitPrice__c: if (isOvertime) 125 else (feeAmount(f.AmountReceived) default 0),
    Notes__c: f.Location
}
