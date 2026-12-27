%dw 2.0
output application/java

// Permit Assessment Question Responses: one AQR per VDEV question (18), all linked to vars.permitAssessmentId.
// The answers come from vars.permitAqrQuestions (transform-aqr-questions-permit-elevator-comp-lic.dwl), shared
// with the Permit BLA's Omni_JSON_Data__c. Same shape as the Service AQRs: no ResponseType / ResponseValue.
---
(vars.permitAqrQuestions default []) map (q) -> {
    AssessmentId: vars.permitAssessmentId,
    AssessmentQuestionId: q.versionId,
    Name: q.questionText,
    DateValue: q.dateValue,
    ResponseText: q.responseText,
    OwnerId: vars.ownerId
}
