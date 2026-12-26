%dw 2.0
import stripDecimal from usermodules::Utils
output application/java

// PaymentSerialElevator.csv (query PaymentSerialElevatorOutput, plain column names) -> the rows that get a
// Permit BLA, grouped by the company's RECNUMB. Runs once in the main flow after the File Read:
//   Set Variable permitSerialsByRecnumb = #[payload]
// One Permit BLA per row with Result = "Found in Elevator" (user, 2026-12-26); the other rows are dropped here.
// trim + stripDecimal in case a value kept a ".0"; blank RECNUMBs never match.
fun key(r) = stripDecimal(trim((r.RecnumbCompLic default "") as String))
---
(payload filter (r) ->
    trim((r.Result default "") as String) == "Found in Elevator" and key(r) != "")
groupBy (r) -> key(r)
