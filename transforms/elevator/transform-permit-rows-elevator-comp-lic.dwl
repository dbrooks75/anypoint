%dw 2.0
import stripDecimal from usermodules::Utils
output application/java

// This service company's Permit BLA rows: its PaymentSerialElevator rows with Result = "Found in Elevator"
// (already filtered by transform-payment-serial-lookup-elevator.dwl), matched on RECNUMB. An empty list means
// no Permit BLAs, so the For Each in AddBLAElevatorServiceCoPermit runs zero times.
---
(vars.permitSerialsByRecnumb default {})[stripDecimal(trim((vars.row.recnumb default "") as String))] default []
