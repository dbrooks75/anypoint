Attribute VB_Name = "ImportLogs"
Option Compare Binary
Option Explicit

' Loads every CSV in the log folder into one table, then exports that table to one worksheet.
' Run ExportAllLogs, or call it from a form button. The table is rebuilt each time.
' Log columns differ between flows and versions, so the table gets every column found in any file.

Private Const LOG_FOLDER As String = _
  "C:\Users\andrew.3196434\OneDrive - Infosys Limited\Documents\Output Data\ElevatorServiceCompany\Logs\"
Private Const LOG_PATTERN As String = "*.csv"
Private Const LOG_TABLE As String = "ImportLogAll"      ' also the worksheet name

Public Sub ExportAllLogs()
  Dim db As DAO.Database, rs As DAO.Recordset
  Dim colNames As Collection, colFiles As Collection, dictCols As Object
  Dim varName As Variant, varFile As Variant, varCol As Variant
  Dim colRows As Collection, strError As String, strProblems As String
  Dim strName As String, strSql As String, strOut As String
  Dim lngRows As Long, lngUneven As Long

  On Error GoTo ErrorHandler
  DoCmd.Hourglass True

  Set colNames = New Collection
  strName = Dir(LOG_FOLDER & LOG_PATTERN)
  Do While strName <> ""
    colNames.Add strName
    strName = Dir()
  Loop
  If colNames.Count = 0 Then
    DoCmd.Hourglass False
    MsgBox "No log files found in" & vbCrLf & LOG_FOLDER, vbExclamation
    Exit Sub
  End If

  ' Read every file first, to find all the columns. A file that can't be read is listed, not fatal.
  Set colFiles = New Collection
  Set dictCols = CreateObject("Scripting.Dictionary")
  dictCols.CompareMode = vbTextCompare
  For Each varName In colNames
    Set colRows = New Collection
    strError = ReadLog(LOG_FOLDER & varName, colRows)
    If strError <> "" Then strProblems = strProblems & vbCrLf & varName & ": " & strError
    If colRows.Count > 0 Then
      For Each varCol In colRows(1)
        strName = ColumnName(varCol)
        If Not dictCols.Exists(strName) Then dictCols.Add strName, True
      Next varCol
      colFiles.Add Array(CStr(varName), colRows)
    End If
  Next varName
  If colFiles.Count = 0 Then Err.Raise vbObjectError + 20, , "None of the log files had any rows." & strProblems

  ' Rebuild the table
  Set db = CurrentDb
  DoCmd.Close acTable, LOG_TABLE, acSaveNo
  If TableExists(LOG_TABLE) Then db.Execute "DROP TABLE [" & LOG_TABLE & "]", dbFailOnError
  strSql = "CREATE TABLE [" & LOG_TABLE & "] (RowNo AUTOINCREMENT CONSTRAINT PK_" & LOG_TABLE & _
           " PRIMARY KEY, LogFile TEXT(255)"
  For Each varCol In dictCols.Keys
    strSql = strSql & ", [" & varCol & "] " & IIf(LCase(varCol) = "logseq", "LONG", "MEMO")
  Next varCol
  db.Execute strSql & ")", dbFailOnError
  db.TableDefs.Refresh

  Set rs = db.OpenRecordset(LOG_TABLE, dbOpenDynaset, dbAppendOnly)
  For Each varFile In colFiles
    AddRows rs, CStr(varFile(0)), varFile(1), lngRows, lngUneven
  Next varFile
  rs.Close
  Set rs = Nothing

  strOut = LOG_FOLDER & "AllLogs_" & Format(Now, "yyyymmdd_hhnnss") & ".xlsx"
  DoCmd.TransferSpreadsheet acExport, acSpreadsheetTypeExcel12Xml, LOG_TABLE, strOut, True
  Application.RefreshDatabaseWindow
  DoCmd.Hourglass False

  strName = lngRows & " rows from " & colFiles.Count & " of " & colNames.Count & " files exported to" & _
            vbCrLf & strOut
  If lngUneven > 0 Then strName = strName & vbCrLf & vbCrLf & lngUneven & _
      " rows didn't have the same number of columns as their header; check them in " & LOG_TABLE & "."
  If strProblems <> "" Then strName = strName & vbCrLf & vbCrLf & "Problems:" & Left(strProblems, 600)
  MsgBox strName, IIf(lngUneven > 0 Or strProblems <> "", vbExclamation, vbInformation)
  Exit Sub

ErrorHandler:
  strError = "Error " & Err.Number & ": " & Err.Description
  DoCmd.Hourglass False
  MsgBox "The logs were not exported." & vbCrLf & strError, vbCritical
End Sub

' Adds one file's rows (after its header) to the table.
Private Sub AddRows(rs As DAO.Recordset, strFile As String, colRows As Variant, _
    ByRef lngRows As Long, ByRef lngUneven As Long)
  Dim astrCols() As String, varRow As Variant, varValue As Variant
  Dim lngCols As Long, i As Long, blnHeader As Boolean, strLast As String

  lngCols = colRows(1).Count
  ReDim astrCols(1 To lngCols)
  For Each varValue In colRows(1)
    i = i + 1
    astrCols(i) = ColumnName(varValue)
  Next varValue

  blnHeader = True
  For Each varRow In colRows
    If blnHeader Then
      blnHeader = False
    Else
      rs.AddNew
      rs!LogFile = strFile
      i = 0: strLast = ""
      For Each varValue In varRow
        i = i + 1
        If i >= lngCols Then                 ' anything past the last column is kept in it
          strLast = strLast & IIf(i > lngCols, ",", "") & varValue
        Else
          SetField rs, astrCols(i), CStr(varValue)
        End If
      Next varValue
      SetField rs, astrCols(lngCols), strLast
      rs.Update
      lngRows = lngRows + 1
      If i <> lngCols Then lngUneven = lngUneven + 1
    End If
  Next varRow
End Sub

Private Sub SetField(rs As DAO.Recordset, strCol As String, strValue As String)
  If strValue = "" Then Exit Sub
  If LCase(strCol) = "logseq" Then
    If IsNumeric(strValue) Then rs.Fields(strCol).Value = CLng(strValue)
  Else
    rs.Fields(strCol).Value = strValue
  End If
End Sub

' Reads and parses one file into colRows. Returns the problem, or "" when there was none.
Private Function ReadLog(strPath As String, colRows As Collection) As String
  Dim stm As Object, strText As String
  On Error GoTo Failed
  Set stm = CreateObject("ADODB.Stream")
  stm.Type = 2                               ' text
  stm.Charset = "utf-8"
  stm.Open
  stm.LoadFromFile strPath
  strText = stm.ReadText
  stm.Close
  ReadLog = ParseCsv(strText, colRows)
  If ReadLog = "" And colRows.Count = 0 Then ReadLog = "empty file"
  Exit Function
Failed:
  ReadLog = Err.Description
End Function

' Splits CSV text into rows, each a Collection of values. Quoted values may hold commas, line breaks and
' quotes written as "" or \" (Mule writes \").
Private Function ParseCsv(strText As String, colRows As Collection) As String
  Dim colRow As Collection, strValue As String, strChar As String
  Dim lngPos As Long, lngStart As Long, lngQuote As Long, lngLen As Long

  lngLen = Len(strText)
  lngPos = 1
  Set colRow = New Collection

  Do While lngPos <= lngLen
    strValue = ""
    If Mid$(strText, lngPos, 1) = """" Then
      lngPos = lngPos + 1
      Do
        lngQuote = InStr(lngPos, strText, """")
        If lngQuote = 0 Then
          ParseCsv = "a quoted value is never closed, so the end of the file may be wrong"
          strValue = strValue & Mid$(strText, lngPos)
          lngPos = lngLen + 1
          Exit Do
        ElseIf lngQuote > lngPos And Mid$(strText, lngQuote - 1, 1) = "\" Then
          strValue = strValue & Mid$(strText, lngPos, lngQuote - lngPos - 1) & """"
          lngPos = lngQuote + 1
        ElseIf Mid$(strText, lngQuote + 1, 1) = """" Then
          strValue = strValue & Mid$(strText, lngPos, lngQuote - lngPos) & """"
          lngPos = lngQuote + 2
        Else
          strValue = strValue & Mid$(strText, lngPos, lngQuote - lngPos)
          lngPos = lngQuote + 1
          Exit Do
        End If
      Loop
    End If

    ' Unquoted text, up to the next comma or line end
    lngStart = lngPos
    strChar = Mid$(strText, lngPos, 1)
    Do While strChar <> "" And strChar <> "," And strChar <> vbCr And strChar <> vbLf
      lngPos = lngPos + 1
      strChar = Mid$(strText, lngPos, 1)
    Loop
    colRow.Add strValue & Mid$(strText, lngStart, lngPos - lngStart)

    If strChar = "," Then
      lngPos = lngPos + 1
      If lngPos > lngLen Then colRow.Add ""  ' the file ends with a comma
    Else
      If strChar = vbCr And Mid$(strText, lngPos + 1, 1) = vbLf Then lngPos = lngPos + 1
      lngPos = lngPos + 1
      AddRow colRows, colRow
      Set colRow = New Collection
    End If
  Loop
  If colRow.Count > 0 Then AddRow colRows, colRow
End Function

' Skips blank lines
Private Sub AddRow(colRows As Collection, colRow As Collection)
  If colRow.Count = 1 Then
    If Trim(colRow(1)) = "" Then Exit Sub
  End If
  colRows.Add colRow
End Sub

' A header as a valid Access field name that can't clash with the two columns added here
Private Function ColumnName(ByVal varHeader As Variant) As String
  Dim strName As String, varBad As Variant
  strName = Trim(Replace(varHeader, ChrW(65279), ""))
  For Each varBad In Array(".", "!", "`", "[", "]", """", vbCr, vbLf)
    strName = Replace(strName, varBad, "_")
  Next varBad
  If strName = "" Then strName = "Blank"
  If LCase(strName) = "rowno" Or LCase(strName) = "logfile" Then strName = strName & "_log"
  ColumnName = Left(strName, 60)
End Function

Private Function TableExists(strTable As String) As Boolean
  Dim td As DAO.TableDef
  For Each td In CurrentDb.TableDefs
    If LCase(td.Name) = LCase(strTable) Then TableExists = True
  Next td
End Function
