%dw 2.0
import feeAmount, feeDate, stripDecimal from usermodules::Utils
output application/java

// Payment__c records for one service company invoice, from ESCLicenseFee / ESCLateFee (user, 2026-12-23;
// replaces the payment.csv version, which is in git history). Runs after the InvoiceLine Create, in the same
// vars.invoiceId != null branch.
//
// vars.invoiceGroup = { invoiceNo, licenseRow, lateRows } (transform-invoice-groups-elevator-comp-lic.dwl).
// Output: { records, srcKeys }
//   records - the list for the Create (Records: #[payload.records])
//   srcKeys - each record's Payment Tab Row, same order, for the log (Set Variable paymentSrc)
//
// One Payment per Payment Tab Row, paid or not (2026-12-30; was one per fee row). A license fee row and a late
// fee row with the same Payment Tab Row are one real payment, and both carry its full Amount Received (264 for
// 240 + 24), so a Payment for each doubled the amount paid. The first row (license fee) is kept. A delq_pmt license row still gets one Payment,
// of the full Amount Received (264 in the 240/264 case).
//
// check_no, moneyord_no, cashrecpt_no, credit_card, deposit_voucher, deposit_date, delinquent and
// ltr_printed_date come from payment.csv's table, joined onto both fee tables in Access by invoice number
// (user, 2026-12-23; column names assumed the same as in payment.csv). Until they're added they read as
// blank: no Payment_Method__c / ReferenceNumber__c, and labels only in Notes__c.
var g = vars.invoiceGroup
fun filled(v) = trim((v default "") as String) != ""
fun tabRow(r) = stripDecimal(trim((r."Payment Tab Row" default "") as String))

var allRows = (if (g.licenseRow != null) [g.licenseRow] else []) ++ (g.lateRows default [])
// Rows with a blank Payment Tab Row can't be compared, so each keeps its own Payment
var rows = allRows distinctBy (r, i) -> if (tabRow(r) == "") "blank" ++ (i as String) else tabRow(r)

fun payment(p) = do {
    // Payment Received Date, blank -> 1/1/1900 (user, 2026-12-23)
    var recDate = feeDate(p."Payment Received Date") default |1900-01-01|
    // Paid Status P -> Completed, O -> Sent (user, 2026-12-16); anything else -> Sent (assumed)
    var status = if (upper(trim((p."Paid Status" default "") as String)) == "P") "Completed" else "Sent"
    ---
    {
        BusinessLicenseApplication__c: vars.blaId,
        Invoice__c: vars.invoiceId,
        Amount__c: feeAmount(p."Amount Received") default 0,
        PaymentDate__c: recDate,
        ReceiptDate__c: recDate,
        // Same rules as the old payment.csv design: first filled reference column wins
        Payment_Method__c:
            if (filled(p.check_no)) "Check"
            else if (filled(p.moneyord_no)) "Money Order"
            else if (filled(p.cashrecpt_no)) "Cash"
            else if (filled(p.credit_card)) "Credit Card"
            else null,
        Payment_Status__c: status,
        ReferenceNumber__c:
            if (filled(p.check_no)) stripDecimal(trim(p.check_no as String))
            else if (filled(p.moneyord_no)) stripDecimal(trim(p.moneyord_no as String))
            else if (filled(p.cashrecpt_no)) stripDecimal(trim(p.cashrecpt_no as String))
            else null,
        // Five lines, as in the old design (user, 2026-10-22); blank value -> label only
        Notes__c: [
            "Location: " ++ (p.Location default ""),
            "Deposit Voucher: " ++ (p.deposit_voucher default ""),
            "Deposit Date: " ++ (p.deposit_date default ""),
            "Delinquent: " ++ (p.delinquent default ""),
            "Printed Date: " ++ (p.ltr_printed_date default "")
        ] joinBy "\n"
        // OwnerId left out: the field doesn't exist on Payment__c in dp04 (user, 2026-10-22)
    }
}
---
{
    records: rows map payment($),
    srcKeys: rows map tabRow($)
}
