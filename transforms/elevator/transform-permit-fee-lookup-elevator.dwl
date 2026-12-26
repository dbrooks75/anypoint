%dw 2.0
import stripDecimal from usermodules::Utils
output application/java

// ESCPermitFee.csv (query ESCPermitFeeOutput, plain column names) keyed by PaymentTabRow, for the Permit BLA's
// payment date (PaymentSerialElevator.PaymentTabRow -> this row). Runs once in the main flow after the File Read:
//   Set Variable escPermitFeeByTabRow = #[payload]
// Each value is a list of rows; the Permit BLA uses the first.
fun key(r) = stripDecimal(trim((r.PaymentTabRow default "") as String))
---
(payload filter (r) -> key(r) != "") groupBy (r) -> key(r)
