Attribute VB_Name = "AccountDeletes"
Option Compare Binary
Option Explicit

' Writes AccountDeletes.csv (one column, AccountId) for the RemoveAccounts flow, from a list of Salesforce
' Account Ids. The flow starts when the file appears, so this asks for confirmation first.
' Call it from the form button: WriteAccountDeletes Nz(Me.txtAccountIds, "")

' Must be the folder the RemoveAccounts flow watches
Private Const DELETE_FOLDER As String = "C:\data\"
Private Const DELETE_FILE As String = "AccountDeletes.csv"

Public Function WriteAccountDeletes(ByVal strInput As String) As Boolean
  Dim dictIds As Object, varPart As Variant, varId As Variant
  Dim strId As String, strBad As String, strList As String, strMsg As String
  Dim strFile As String, strTemp As String
  Dim intFile As Integer, lngShown As Long

  On Error GoTo ErrorHandler
  Set dictIds = CreateObject("Scripting.Dictionary")

  ' One Id per line; commas, semicolons, tabs and spaces also separate
  strInput = Replace(strInput, vbCr, vbLf)
  strInput = Replace(strInput, ",", vbLf)
  strInput = Replace(strInput, ";", vbLf)
  strInput = Replace(strInput, vbTab, vbLf)
  strInput = Replace(strInput, " ", vbLf)
  strInput = Replace(strInput, ChrW(160), vbLf)   ' non-breaking space, from web pages
  strInput = Replace(strInput, """", "")

  For Each varPart In Split(strInput, vbLf)
    strId = Trim(varPart)
    If strId <> "" And LCase(strId) <> "accountid" Then   ' ignore a pasted header
      If IsAccountId(strId) Then
        ' The first 15 characters identify the record, so 15 and 18 character forms count as one
        If Not dictIds.Exists(Left(strId, 15)) Then dictIds.Add Left(strId, 15), strId
      Else
        strBad = strBad & vbCrLf & strId
      End If
    End If
  Next varPart

  If strBad <> "" Then
    MsgBox "These are not Account Ids (15 or 18 letters and numbers, starting with 001):" & vbCrLf & _
           Left(strBad, 600) & vbCrLf & vbCrLf & "No file was written.", vbExclamation
    Exit Function
  End If
  If dictIds.Count = 0 Then
    MsgBox "Enter at least one Account Id.", vbExclamation
    Exit Function
  End If

  For Each varId In dictIds.Items
    lngShown = lngShown + 1
    If lngShown <= 15 Then strList = strList & vbCrLf & varId
  Next varId
  If lngShown > 15 Then strList = strList & vbCrLf & "... and " & (lngShown - 15) & " more"

  strFile = DELETE_FOLDER & DELETE_FILE
  strMsg = "Delete " & dictIds.Count & " account(s) and their related records from Salesforce?" & vbCrLf & strList & _
           vbCrLf & vbCrLf & "If RemoveAccounts is running, it starts as soon as the file is written."
  If Dir(strFile) <> "" Then
    strMsg = strMsg & vbCrLf & vbCrLf & "An earlier " & DELETE_FILE & " is still there and will be replaced."
  End If
  If MsgBox(strMsg, vbYesNo + vbExclamation + vbDefaultButton2, "Remove accounts") <> vbYes Then Exit Function

  ' Write under another name, then rename, so the flow never reads a half-written file
  strTemp = strFile & ".tmp"
  intFile = FreeFile
  Open strTemp For Output As #intFile
  Print #intFile, "AccountId"
  For Each varId In dictIds.Items
    Print #intFile, varId
  Next varId
  Close #intFile
  intFile = 0

  If Dir(strFile) <> "" Then Kill strFile
  Name strTemp As strFile

  WriteAccountDeletes = True
  MsgBox dictIds.Count & " account Id(s) written to " & strFile, vbInformation
  Exit Function

ErrorHandler:
  strMsg = "Error " & Err.Number & ": " & Err.Description
  If intFile <> 0 Then Close #intFile
  MsgBox DELETE_FILE & " was not written." & vbCrLf & strMsg, vbCritical
End Function

' True for 15 or 18 letters and numbers starting with 001, the prefix for Account
Private Function IsAccountId(ByVal strId As String) As Boolean
  If Len(strId) <> 15 And Len(strId) <> 18 Then Exit Function
  If Left(strId, 3) <> "001" Then Exit Function
  IsAccountId = Not (strId Like "*[!0-9A-Za-z]*")
End Function
