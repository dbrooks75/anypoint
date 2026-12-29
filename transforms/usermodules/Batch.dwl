%dw 2.0

// Helpers for creating records in lists (up to 200 per Salesforce call) and matching the results back to their
// source rows. Salesforce returns one result per record, in the order sent, so result i belongs to item i.
// In Studio: src/main/resources/usermodules/Batch.dwl. First used by AddBLAElevatorServiceCoPermitBatch (2026-12-29).

// Raw Salesforce Create/Update response -> one { success, id, errorCode, errorMessage } per record sent
fun batchResults(response) = (response.items default []) map (item) -> {
    success: item.exception == null,
    id: if (item.exception == null) item.payload.id else null,
    errorCode: if (item.exception != null) item.exception.statusCode else null,
    errorMessage: if (item.exception != null) item.exception.message else null
}

// Adds each record's new Id to its item, under the given field name; null when that record failed
fun withIds(items, results, field: String) = (items default []) map (item, i) ->
    item ++ { (field): (results default [])[i].id }

// One log entry per item sent. Each item needs a serialNo. An item with no result is logged as Failed.
fun batchLog(items, results, objectName: String, coLicenseNo) = (items default []) map (item, i) -> do {
    var r = (results default [])[i]
    ---
    {
        LoggedAt: now() as String {format: "yyyy-MM-dd HH:mm:ss"},
        SourceKeyName: "SerialNo",
        SourceKeyVal: item.serialNo,
        co_license_no: coLicenseNo,
        object: objectName,
        status: if (r.success == true) "Success" else "Failed",
        salesforce_id: r.id,
        error_code: r.errorCode,
        error_message: if (r == null) "No result returned for this record" else r.errorMessage
    }
}
