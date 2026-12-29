%dw 2.0
output application/java

// Batch version of transform-aqr-permit-elevator-comp-lic.dwl (2026-12-29): the 18 answers for every item in
// vars.permitSent, as one flat list of { serialNo, record }. A For Each with Batch Size 200 sends them, since a
// Salesforce Create takes at most 200 records. Keep the mapping in step with the one-at-a-time version.
---
flatten((vars.permitSent default []) map (item) ->
    (item.questions default []) map (q) -> {
        serialNo: item.serialNo,
        record: {
            AssessmentId: item.assessmentId,
            AssessmentQuestionId: q.versionId,
            Name: q.questionText,
            DateValue: q.dateValue,
            ResponseText: q.responseText,
            OwnerId: vars.ownerId
        }
    })
