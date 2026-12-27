%dw 2.0
import stripDecimal, feeDate from usermodules::Utils
output application/java

// The Permit application's answers, one per active VDEV question (18; user, 2026-12-27). Computed once per
// permit row at the start of the AddBLAElevatorServiceCoPermit For Each (before the Permit BLA transform) and
// stored as vars.permitAqrQuestions. Feeds both the Permit BLA's Omni_JSON_Data__c (user, 2026-12-27) and the
// Permit AQR creates (transform-aqr-permit-elevator-comp-lic.dwl), same approach as the Service set
// (transform-aqr-questions-elevator-comp-lic.dwl). Questions resolved by Name through vars.aqvMapVerticalDevice
// (InitAssessmentQuestionVersionVerticalDevice + transform-aqv-lookup-elevator.dwl). Answers per the spec
// (BHJ 2026.11.30 / 2026.12.14); every question the spec doesn't map is left blank (user, 2026-12-27).
var p = vars.permitRow
var serialNo = stripDecimal(trim((p.SerialNo default "") as String))
var elev = (vars.elevatorBySerial default {})[serialNo]
var feeRow = ((vars.escPermitFeeByTabRow default {})[stripDecimal(trim((p.PaymentTabRow default "") as String))] default [])[0]

fun v(x) = trim((x default "") as String)
// One "Label: value" line per field; blank value -> label only (same style as the ContentNote)
fun lines(pairs) = (pairs map (pr) -> pr[0] ++ ": " ++ v(pr[1])) joinBy "\n"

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

// All 18 active VDEV questions (Workbench, dp04, 2026-12-27)
var names = [
    "VDEV Equipment Type", "VDEV Number of Landings", "VDEV General Data", "VDEV Remarks",
    "VDEV Date App Received", "VDEV Serial Number", "VDEV Device Type Other", "VDEV Manufacturer",
    "VDEV Contract", "VDEV Device Type", "VDEV Elv Num", "VDEV Hoistway Data", "VDEV Machine Room Data",
    "VDEV Car Platform Data", "VDEV Safety Equipment Data", "VDEV Drive Machine Data",
    "VDEV Hydraulic Machine Data", "VDEV Location Type"
]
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
