Attribute VB_Name = "ImportSources"
Option Compare Database
Option Explicit

' Loads every source listed in ImportFileList (CSVs and Excel sheets) and writes one ConversionLog row per table.
' Run ImportAllFiles. Setup SQL: import-sources-setup.sql

Public Sub ImportAllFiles()
  Dim rs As DAO.Recordset
  Dim strRunId As String, strPath As String, strFile As String
  Dim strTable As String, strType As String, strSheet As String
  Dim lngTotal As Long, lngBad As Long, lngErr As Long, strErr As String

  On Error GoTo ErrorHandler
  strRunId = Format(Now, "yyyymmdd_hhnnss")
  Set rs = CurrentDb.OpenRecordset( _
      "SELECT SourcePath, FileName, DestTable, SourceType, SheetName FROM ImportFileList WHERE IsActive <> 0", dbOpenSnapshot)

  Do While Not rs.EOF
    strPath = Nz(rs!SourcePath, "")
    If Right(strPath, 1) <> "\" Then strPath = strPath & "\"
    strFile = Nz(rs!FileName, "")
    strTable = Nz(rs!DestTable, "")
    strSheet = Nz(rs!SheetName, "")
    strType = Nz(rs!SourceType, "")
    If strType = "" Then strType = "CSV"

    If strFile <> "" And strTable <> "" Then
      lngTotal = lngTotal + 1
      lngErr = 0

      If InStr(strFile, "*") > 0 Then          ' pattern: use the newest dated file
        On Error Resume Next
        strFile = FindNewestFile(strPath, strFile)
        lngErr = Err.Number: strErr = Err.Description
        On Error GoTo ErrorHandler
      Else
        strFile = strPath & strFile
      End If

      If lngErr <> 0 Then
        WriteLog strRunId, Now, strType, strPath & strFile, strSheet, strTable, Null, Null, "Failed", lngErr, strErr
        lngBad = lngBad + 1
      ElseIf Not ImportSource(strRunId, strType, strFile, strTable, strSheet) Then
        lngBad = lngBad + 1
      End If
    End If
    rs.MoveNext
  Loop
  rs.Close

  If lngBad = 0 Then
    MsgBox "All " & lngTotal & " imports completed successfully.", vbInformation
  Else
    MsgBox lngBad & " of " & lngTotal & " imports failed or had warnings." & vbCrLf & _
           "See ConversionLog, run " & strRunId, vbCritical
  End If
  Exit Sub

ErrorHandler:
  MsgBox "Import stopped: " & Err.Description, vbCritical
End Sub

' One CSV on its own; same call as before, now logged.
Public Sub ImportCSV(ByVal FilePath As String, _
                     ByVal tableName As String, _
                     Optional ByVal strRunId As String = "")

  If strRunId = "" Then strRunId = Format(Now, "yyyymmdd_hhnnss")

  If ImportSource(strRunId, "CSV", FilePath, tableName) Then
    Debug.Print "Import completed: " & FilePath & " -> " & tableName
  Else
    MsgBox "Import failed or had warnings." & vbCrLf & _
           "File: " & FilePath & vbCrLf & _
           "Table: " & tableName & vbCrLf & _
           "See ConversionLog, run " & strRunId, vbCritical
  End If
End Sub

' Empties strTable, imports one source into it and logs the result. True only when there were no errors or warnings.
Public Function ImportSource(strRunId As String, strType As String, strFile As String, _
    strTable As String, Optional strSheet As String = "") As Boolean
  Dim db As DAO.Database, dtStart As Date, lngErrTables As Long
  Dim varDeleted As Variant, varRows As Variant
  Dim strStatus As String, strMsg As String, lngErr As Long

  On Error GoTo Failed
  dtStart = Now
  varDeleted = Null: varRows = Null
  Set db = CurrentDb
  lngErrTables = CountImportErrorTables()

  ' Checked before the delete, so a missing file leaves the table alone
  If Dir(strFile) = "" Then Err.Raise vbObjectError + 10, , "File not found"

  db.Execute "DELETE * FROM [" & strTable & "]", dbFailOnError
  varDeleted = db.RecordsAffected

  Select Case strType
    Case "Excel"
      DoCmd.TransferSpreadsheet acImport, acSpreadsheetTypeExcel12Xml, _
        strTable, strFile, True, strSheet & "$"
    Case "CSV"
      DoCmd.TransferText acImportDelim, , strTable, strFile, True
    Case Else
      Err.Raise vbObjectError + 11, , "Unknown source type: " & strType
  End Select

  varRows = DCount("*", "[" & strTable & "]")
  strStatus = "Success"
  If varRows = 0 Then
    strStatus = "Warning": strMsg = "No rows imported"
  ElseIf CountImportErrorTables() > lngErrTables Then
    strStatus = "Warning": strMsg = "Some values were not imported; see the new ImportErrors table"
  End If

  WriteLog strRunId, dtStart, strType, strFile, strSheet, strTable, varDeleted, varRows, strStatus, 0, strMsg
  ImportSource = (strStatus = "Success")
  Exit Function

Failed:
  lngErr = Err.Number: strMsg = Err.Description
  WriteLog strRunId, dtStart, strType, strFile, strSheet, strTable, varDeleted, varRows, "Failed", lngErr, strMsg
  ImportSource = False
End Function

Public Sub WriteLog(strRunId As String, dtStart As Date, strType As String, strFile As String, _
    strSheet As String, strTable As String, varDeleted As Variant, varRows As Variant, _
    strStatus As String, lngErr As Long, strMsg As String)
  Dim rs As DAO.Recordset
  Set rs = CurrentDb.OpenRecordset("ConversionLog", dbOpenDynaset, dbAppendOnly)
  rs.AddNew
  rs!RunId = strRunId
  rs!StartedAt = dtStart
  rs!FinishedAt = Now
  rs!SourceType = strType
  rs!SourceFile = Left(strFile, 255)
  If strSheet <> "" Then rs!SourceSheet = strSheet
  On Error Resume Next                         ' the file may not exist
  rs!FileModified = FileDateTime(strFile)
  On Error GoTo 0
  rs!TargetTable = strTable
  rs!RowsDeleted = varDeleted
  rs!RowsImported = varRows
  rs!Status = strStatus
  If lngErr <> 0 Then rs!ErrorNumber = lngErr
  If strMsg <> "" Then rs!Message = strMsg
  rs.Update
  rs.Close
End Sub

' Access lists values it couldn't convert in a new "...ImportErrors" table, without raising an error.
Private Function CountImportErrorTables() As Long
  Dim db As DAO.Database, td As DAO.TableDef
  Set db = CurrentDb
  For Each td In db.TableDefs
    If td.Name Like "*ImportErrors*" Then CountImportErrorTables = CountImportErrorTables + 1
  Next
End Function

' Newest file by its yyyymmdd prefix; stops if there are none, or two with the same date.
Public Function FindNewestFile(strPath As String, strPattern As String) As String
  Dim strName As String, strBest As String, blnTie As Boolean
  strName = Dir(strPath & strPattern)
  Do While strName <> ""
    If strName Like "########*" Then
      If strBest = "" Or Left(strName, 8) > Left(strBest, 8) Then
        strBest = strName
        blnTie = False
      ElseIf Left(strName, 8) = Left(strBest, 8) Then
        blnTie = True
      End If
    End If
    strName = Dir()
  Loop
  If strBest = "" Then Err.Raise vbObjectError + 1, , "No file found: " & strPattern
  If blnTie Then Err.Raise vbObjectError + 2, , "Two files have the same date: " & strPattern
  FindNewestFile = strPath & strBest
End Function
