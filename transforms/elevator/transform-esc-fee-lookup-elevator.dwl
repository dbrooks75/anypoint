%dw 2.0
import stripDecimal from usermodules::Utils
output application/java

// Groups one fee table's rows by RECNUMB (user, 2026-12-16: fee rows match the service company on
// RECNUMB only; the fee tables have no SourceFileType). Used twice in the main flow, once per table:
//   payload = ESCLicenseFee rows -> Set Variable escLicenseByRecnumb = #[payload]
//   payload = ESCLateFee rows    -> Set Variable escLateByRecnumb    = #[payload]
// trim + stripDecimal in case a value kept a ".0" from before the columns became Short Text.
// Blank RECNUMBs are dropped so they never match.
fun key(r) = stripDecimal(trim((r."RECNUMB" default "") as String))
---
(payload filter (r) -> key(r) != "") groupBy (r) -> key(r)
