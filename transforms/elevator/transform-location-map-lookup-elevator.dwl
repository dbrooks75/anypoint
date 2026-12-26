%dw 2.0
import stripDecimal from usermodules::Utils
output application/java

// ElevatorLocationMap.csv (query ElevatorLocationMapOutput, column names unchanged) keyed by serial_no, for the
// Permit BLA's site address (user, 2026-12-26). Runs once in the main flow after the File Read:
//   Set Variable locationBySerial = #[payload]
// A serial_no can appear more than once (e.g. Current and Historical); the first row wins for now (user, 2026-12-26).
// Blank serial_no rows are dropped so they never match.
fun key(r) = stripDecimal(trim((r.serial_no default "") as String))
---
((payload filter (r) -> key(r) != "") groupBy (r) -> key(r)) mapObject (rows, k) -> { (k): rows[0] }
