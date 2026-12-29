%dw 2.0
import stripDecimal, feeDate from usermodules::Utils
output application/java

// Starts a batch of permits: payload = up to 50 PaymentSerialElevator rows (the For Each's Batch Size) -> one item
// per row, { row, serialNo, questions }. Later steps add blaId, licenseId, assessmentId and invoiceId (withIds in
// usermodules/Batch.dwl). questions = the 18 VDEV answers, same mapping as
// transform-aqr-questions-permit-elevator-comp-lic.dwl; keep the two in step until that one is retired.
fun v(x) = trim((x default "") as String)
// One "Label: value" line per field; blank value -> label only (same style as the ContentNote)
fun lines(pairs) = (pairs map (pr) -> pr[0] ++ ": " ++ v(pr[1])) joinBy "\n"

// All 18 active VDEV questions (Workbench, dp04, 2026-12-27)
var names = [
    "VDEV Equipment Type", "VDEV Number of Landings", "VDEV General Data", "VDEV Remarks",
    "VDEV Date App Received", "VDEV Serial Number", "VDEV Device Type Other", "VDEV Manufacturer",
    "VDEV Contract", "VDEV Device Type", "VDEV Elv Num", "VDEV Hoistway Data", "VDEV Machine Room Data",
    "VDEV Car Platform Data", "VDEV Safety Equipment Data", "VDEV Drive Machine Data",
    "VDEV Hydraulic Machine Data", "VDEV Location Type"
]

fun questionsFor(row) = do {
    var p = row
    var serialNo = stripDecimal(trim((p.SerialNo default "") as String))
    var elev = (vars.elevatorBySerial default {})[serialNo]
    var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]

    // No elevator match -> the elevator-based answers are blank too
    fun ifElev(text) = if (elev != null) text else null

    var answers = {
        "VDEV Device Type": ifElev(v(elev.mach_type)),   // Select; raw mach_type (picklist match not confirmed)
        "VDEV Hoistway Data": ifElev(lines([
            ["Number of Landings", elev.no_entrances],
            ["Depth of Pit", elev.pit_depth]])),
        "VDEV Machine Room Data": ifElev(lines([
            ["Location of Machine Room", elev.accessibility]])),
        "VDEV Car Platform Data": ifElev(lines([
            ["Capacity", elev.carry_capacity],
            ["Contract Speed", elev.car_speed],
            ["Total Car Travel (Feet)", elev.height],
            ["Type of Car Gate or Door", elev.landing_gate]])),
        "VDEV Safety Equipment Data": ifElev(lines([
            ["Type of Safety Device", elev.typ_safety_dev],
            ["Location", elev.loc_safety_dev],
            ["Governor Tripping Speed", elev.overspeed_gov],
            ["Governor Switch Trips at", elev.trip_at]])),
        // spec says form_of_device; the elevator column is form_of_drive
        "VDEV Drive Machine Data": ifElev(lines([
            ["Type", elev.mach_type],
            ["Form of Drive", elev.form_of_drive],
            ["Voltage - AC or DC", elev.current_acdc]]))
    }
    ---
    names map ((n, idx) -> do {
        var aqv = (vars.aqvMapVerticalDevice default {})[n]
        var text = answers[n]
        // Date Application Received = the permit's Payment Received Date (ESCPermitFee, PaymentTabRow)
        var dateValue = if (n == "VDEV Date App Received") feeDate(feeRow.PaymentReceivedDate) else null
        var responseText = if (text == null or text == "") null else text
        ---
        {
            answeredIndex: idx,
            category: "General",
            questionText: aqv.QuestionText,
            versionId: aqv.Id,
            dataType: aqv.DataType,
            value: if (dateValue != null) dateValue else responseText,
            dateValue: dateValue,
            responseText: responseText
        }
    })
}
---
(payload default []) map (row) -> {
    row: row,
    serialNo: stripDecimal(trim((row.SerialNo default "") as String)),
    questions: questionsFor(row)
}
