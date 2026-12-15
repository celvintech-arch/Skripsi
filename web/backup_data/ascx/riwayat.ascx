<%@ Control Language="VB" ClassName="backup_data_riwayat_control" %>

<%-- 
=============================================================================================
MODUL RIWAYAT, ANTREAN & REKONSILIASI PROSES (riwayat.ascx)
Menyajikan:
1. Antrean Berjalan (Active Queue): Status pemrosesan data real-time dengan live progress bar
2. Riwayat Selesai (Audit History): Log arsip seluruh proses yang telah selesai beserta filter
3. Rekonsiliasi per Periode: Audit keselarasan jumlah mahasiswa per TA & aksi perbaikan (Sync/Restore)
=============================================================================================
--%>
<!-- #INCLUDE file="con_backup.ascx" -->
<!-- #INCLUDE file="table_helpers.ascx" -->

<script runat="server">
    Private Const HistoryPageSize As Integer = 10

    Private Property HistoryPageIndex As Long
        Get
            Return If(ViewState("HistoryPageIndex") Is Nothing, 0L, Convert.ToInt64(ViewState("HistoryPageIndex")))
        End Get
        Set(value As Long)
            ViewState("HistoryPageIndex") = Math.Max(0L, value)
        End Set
    End Property

    Protected Property CurrentSection As String
        Get
            If ViewState("CurrentSection") IsNot Nothing Then
                Return Convert.ToString(ViewState("CurrentSection"))
            End If
            Return "history"
        End Get
        Set(value As String)
            ViewState("CurrentSection") = value
        End Set
    End Property

    Protected ActiveJobCount As Integer = 0
    Protected MismatchPeriodsCount As Integer = 0
    Protected ContentVerifyActive As Boolean = False
    Protected LatestVerifyAgeSeconds As Integer = 0
    Protected LatestVerifyJob As DataRow = Nothing
    Protected SelectedInspectTa As String = ""
    Protected InspectTableSummary As DataTable = Nothing
    Protected InspectDiffRows As DataTable = Nothing

    Protected Sub Page_Load(sender As Object, e As EventArgs)
        RequireBackupStaff()
        Response.Cache.SetCacheability(HttpCacheability.NoCache)
        Response.Cache.SetNoStore()
        Response.Cache.SetExpires(DateTime.UtcNow.AddYears(-1))

        If Request.QueryString("ajax_verify_status") = "1" Then
            WriteContentVerificationStatusJson()
            Exit Sub
        End If

        ' Selalu muat antrean aktif dan inventaris agar badge tab selalu akurat
        LoadActiveJobs()
        LoadInventorySummary()

        ' Tentukan tab aktif jika bukan postback
        If Not IsPostBack Then
            Dim sec = Request.QueryString("section")
            If Not String.IsNullOrWhiteSpace(sec) Then
                CurrentSection = ResolveSectionName(sec.Trim().ToLowerInvariant())
            ElseIf Not String.IsNullOrWhiteSpace(Request.QueryString("ref")) Then
                CurrentSection = "active"
            ElseIf ActiveJobCount > 0 Then
                CurrentSection = "active"
            Else
                CurrentSection = "history"
            End If
        End If

        ' Jika request berasal dari background AJAX polling untuk pembaruan antrean aktif, selesaikan lebih awal
        If Request.QueryString("ajax_poll") = "1" Then
            Exit Sub
        End If

        If Not IsPostBack Then
            If CurrentSection = "reconciliation" Then
                Session.Remove("BackupSyncReturnSection")
            End If
            ApplyHistoryFilterFromQuery()
            LoadHistory()
            CheckRedirectNotifications()
        End If
    End Sub

    Private Sub CheckRedirectNotifications()
        If Request.QueryString("sync_completed") = "1" AndAlso Not ContentVerifyActive Then
            litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Sinkronisasi Selesai.</strong> Status periode di bawah telah diperbarui berdasarkan pemeriksaan terbaru.</div>"
            Return
        End If
        Dim refParam = Request.QueryString("ref")
        If String.IsNullOrWhiteSpace(refParam) Then Return

        Select Case refParam.Trim().ToLowerInvariant()
            Case "backup"
                litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Backup Berhasil Ditambahkan ke Antrean!</strong> Antrean baru telah dibuat. Agent backup sedang memproses data di latar belakang. Pantau progresnya di bawah ini.</div>"
            Case "restore"
                litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Pemulihan Berhasil Ditambahkan ke Antrean!</strong> Permintaan pemulihan telah dicatat dan sedang diproses oleh agent ke Database Aktif.</div>"
            Case "export"
                litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Ekspor Database Berhasil Dibuat!</strong> Agen sedang menyiapkan dump backup fisik .BAK.</div>"
        End Select
    End Sub

    ' =========================================================================================
    ' 1. ANTREAN PROSES BERJALAN (ACTIVE QUEUE)
    ' =========================================================================================
    Private Sub LoadActiveJobs()
        Dim active As New DataTable()
        Try
            Dim sql = "SELECT JobId, OperationType, Status, ProcessedStudents, TotalStudents, CreatedAt, ProgressMessage, CutoffThAkdk, StudentNim, RestoreThAkdkList FROM dbo.BackupTransferJob WHERE Status IN ('WAITING','CLAIMED','TRANSFERRING') ORDER BY CreatedAt ASC"
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand(sql, cn)
                    Using ad As New SqlDataAdapter(cmd)
                        ad.Fill(active)
                    End Using
                End Using
            End Using

            If active.Columns.Count > 0 Then
                active.Columns.Add("OperationLabel", GetType(String))
                active.Columns.Add("StatusLabel", GetType(String))
                active.Columns.Add("ProgressLabel", GetType(String))
                active.Columns.Add("ProgressPercent", GetType(Integer))
                active.Columns.Add("OperationBadgeClass", GetType(String))
                active.Columns.Add("StatusBadgeClass", GetType(String))
                For Each row As DataRow In active.Rows
                    Dim op = row("OperationType").ToString().Trim().ToUpperInvariant()
                    Dim st = row("Status").ToString().Trim().ToUpperInvariant()
                    row("OperationLabel") = OperationText(op)
                    row("StatusLabel") = JobStatusText(st)
                    Dim total = If(row.IsNull("TotalStudents"), 0, Convert.ToInt32(row("TotalStudents")))
                    Dim processed = If(row.IsNull("ProcessedStudents"), 0, Convert.ToInt32(row("ProcessedStudents")))
                    row("ProgressLabel") = processed.ToString("N0") & "/" & If(total > 0, total.ToString("N0"), "-")

                    Dim percent As Integer = 0
                    If total > 0 Then
                        percent = Math.Min(100, Math.Max(0, CInt(Math.Round((processed / CDbl(total)) * 100))))
                    ElseIf st = "TRANSFERRING" Then
                        percent = 15
                    ElseIf st = "CLAIMED" Then
                        percent = 5
                    End If
                    row("ProgressPercent") = percent

                    Select Case op
                        Case "BACKUP": row("OperationBadgeClass") = "label-success"
                        Case "RESTORE": row("OperationBadgeClass") = "label-info"
                        Case "EXPORT": row("OperationBadgeClass") = "label-warning"
                        Case Else: row("OperationBadgeClass") = "label-default"
                    End Select

                    Select Case st
                        Case "TRANSFERRING": row("StatusBadgeClass") = "label-primary"
                        Case "CLAIMED": row("StatusBadgeClass") = "label-info"
                        Case "WAITING": row("StatusBadgeClass") = "label-warning"
                        Case Else: row("StatusBadgeClass") = "label-default"
                    End Select
                Next
            End If
            ActiveJobCount = active.Rows.Count
            gvActiveDashboard.DataSource = active
            gvActiveDashboard.DataBind()
        Catch ex As Exception
            ActiveJobCount = 0
        End Try
    End Sub

    Private Function JobStatusText(value As String) As String
        Select Case value.Trim().ToUpperInvariant()
            Case "WAITING": Return "Menunggu"
            Case "CLAIMED": Return "Diproses"
            Case "TRANSFERRING": Return "Berjalan"
            Case "SUCCESS": Return "Berhasil"
            Case "FAILED": Return "Gagal"
            Case Else: Return value
        End Select
    End Function

    Protected Function GetOperationIcon(ByVal val As Object) As String
        If val Is Nothing Then Return "fa-tasks"
        Select Case val.ToString().Trim().ToUpperInvariant()
            Case "BACKUP": Return "fa-arrow-circle-down"
            Case "RESTORE": Return "fa-arrow-circle-up"
            Case "EXPORT": Return "fa-file-archive-o"
            Case Else: Return "fa-tasks"
        End Select
    End Function

    Protected Function GetStatusIcon(ByVal val As Object) As String
        If val Is Nothing Then Return "fa-info-circle"
        Select Case val.ToString().Trim().ToUpperInvariant()
            Case "TRANSFERRING": Return "fa-refresh fa-spin"
            Case "CLAIMED": Return "fa-cog fa-spin"
            Case "WAITING": Return "fa-hourglass-half"
            Case Else: Return "fa-info-circle"
        End Select
    End Function

    Protected Function GetProgressBarClass(ByVal val As Object) As String
        If val Is Nothing Then Return "progress-bar-info"
        Select Case val.ToString().Trim().ToUpperInvariant()
            Case "TRANSFERRING": Return "progress-bar-success"
            Case "CLAIMED": Return "progress-bar-info"
            Case "WAITING": Return "progress-bar-warning"
            Case Else: Return "progress-bar-primary"
        End Select
    End Function

    ' =========================================================================================
    ' 2. RIWAYAT PROSES SELESAI (AUDIT HISTORY)
    ' =========================================================================================
    Private Sub ApplyHistoryFilterFromQuery()
        Dim operation = If(Request.QueryString("operation"), "").Trim().ToUpperInvariant()
        Dim status = If(Request.QueryString("status"), "").Trim().ToUpperInvariant()
        If ddlHistoryOperation.Items.FindByValue(operation) IsNot Nothing Then ddlHistoryOperation.SelectedValue = operation
        If ddlHistoryStatus.Items.FindByValue(status) IsNot Nothing Then ddlHistoryStatus.SelectedValue = status
    End Sub

    Protected Sub btnApplyHistoryFilter_Click(sender As Object, e As EventArgs)
        CurrentSection = "history"
        HistoryPageIndex = 0
        LoadHistory()
    End Sub

    Private Function HistoryWhereSql() As String
        Dim filters As New System.Collections.Generic.List(Of String)()
        filters.Add("j.Status NOT IN ('WAITING','CLAIMED','TRANSFERRING')")
        If ddlHistoryOperation.SelectedValue <> "" Then filters.Add("j.OperationType=@OperationType")
        Select Case ddlHistoryStatus.SelectedValue
            Case "SUCCESS": filters.Add("j.Status='SUCCESS'")
            Case "FAILED": filters.Add("j.Status='FAILED' AND ISNULL(j.ErrorMessage,'') NOT LIKE '[[]CANCELLED]%'")
            Case "CANCELLED": filters.Add("j.Status='FAILED' AND ISNULL(j.ErrorMessage,'') LIKE '[[]CANCELLED]%'")
        End Select
        Return " WHERE " & String.Join(" AND ", filters.ToArray())
    End Function

    Private Sub LoadHistory()
        Dim data As New DataTable()
        Try
            litHistoryMessage.Text = ""
            cnsr.Open()
            Dim totalRows As Long
            
            Using countCommand As New SqlCommand("SELECT COUNT_BIG(*) FROM dbo.BackupTransferJob j" & HistoryWhereSql(), cnsr)
                AddHistoryParameters(countCommand)
                totalRows = Convert.ToInt64(countCommand.ExecuteScalar())
            End Using
            
            Dim lastPage = If(totalRows = 0, 0L, (totalRows - 1) \ HistoryPageSize)
            HistoryPageIndex = Math.Min(HistoryPageIndex, lastPage)
            ViewState("HistoryLastPage") = lastPage
            
            Dim historySql = "SELECT j.JobId,j.OperationType,j.TriggerSource,j.CutoffThAkdk,j.StudentNim,j.RestoreThAkdkList,j.SelectedTables,j.Status,j.ProcessedStudents,j.CreatedAt,j.CompletedAt,j.ProgressMessage,j.ResultMessage,j.ErrorMessage,j.TotalStudents,(SELECT COUNT(*) FROM dbo.BackupTransferJobStudent s WHERE s.JobId=j.JobId) TrackedStudents FROM dbo.BackupTransferJob j" & HistoryWhereSql() & " ORDER BY j.CreatedAt DESC,j.JobId DESC OFFSET @Offset ROWS FETCH NEXT @PageSize ROWS ONLY"
            Using cmd As New SqlCommand(historySql, cnsr)
                AddHistoryParameters(cmd)
                cmd.Parameters.Add("@Offset", SqlDbType.BigInt).Value = HistoryPageIndex * HistoryPageSize
                cmd.Parameters.Add("@PageSize", SqlDbType.Int).Value = HistoryPageSize
                Using ad As New SqlDataAdapter(cmd) : ad.Fill(data) : End Using
            End Using
            pnlHistoryPager.Visible = (lastPage > 0)
            lblHistoryPage.Text = (HistoryPageIndex + 1).ToString("N0") & " / " & (lastPage + 1).ToString("N0")
            lblHistoryPage.ToolTip = totalRows.ToString("N0") & " proses"
            btnHistoryFirst.Enabled = (HistoryPageIndex > 0) : btnHistoryPrevious.Enabled = (HistoryPageIndex > 0)
            btnHistoryNext.Enabled = (HistoryPageIndex < lastPage) : btnHistoryLast.Enabled = (HistoryPageIndex < lastPage)
            Dim inventoryByYear = LoadInventoryPeriodsByYear()
            data.Columns.Add("OperationLabel", GetType(String))
            data.Columns.Add("DetailLabel", GetType(String))
            For Each row As DataRow In data.Rows
                Dim operation = row("OperationType").ToString().Trim().ToUpperInvariant()
                Dim status = row("Status").ToString().Trim().ToUpperInvariant()
                row("OperationLabel") = GetOperationTargetLabel(row, operation, inventoryByYear)
                Dim progress = If(row.IsNull("ProgressMessage"), "", row("ProgressMessage").ToString())
                Dim result = If(row.IsNull("ResultMessage"), "", row("ResultMessage").ToString())
                Dim failure = If(row.IsNull("ErrorMessage"), "", row("ErrorMessage").ToString())
                Dim detail = If(status = "SUCCESS", result, If(status = "FAILED", failure, progress))
                Dim processed = Convert.ToInt32(row("ProcessedStudents"))
                row("DetailLabel") = CleanProgressDetail(detail, operation, status, processed)
            Next
            gvProcessHistory.DataSource = data
            gvProcessHistory.DataBind()
        Catch ex As Exception
            pnlHistoryPager.Visible = False
            litHistoryMessage.Text = "<div class='alert alert-danger'><strong>Gagal memuat riwayat.</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
        Finally
            tutupsr()
        End Try
    End Sub

    Private Function LoadInventoryPeriodsByYear() As System.Collections.Generic.Dictionary(Of String, System.Collections.Generic.HashSet(Of String))
        Dim result As New System.Collections.Generic.Dictionary(Of String, System.Collections.Generic.HashSet(Of String))(StringComparer.OrdinalIgnoreCase)
        Using cmd As New SqlCommand("SELECT DISTINCT RTRIM(p.ThAkdk) ThAkdk FROM dbo.BackupAgentPeriodInventory p JOIN dbo.BackupAgentNode a ON a.AgentId=p.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1", cnsr)
            If cnsr.State = ConnectionState.Closed Then cnsr.Open()
            Using rd = cmd.ExecuteReader()
                While rd.Read()
                    Dim ta = rd("ThAkdk").ToString().Trim()
                    If ta.Length >= 4 Then
                        Dim year = ta.Substring(0, 4)
                        If Not result.ContainsKey(year) Then result(year) = New System.Collections.Generic.HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
                        result(year).Add(ta)
                    End If
                End While
            End Using
        End Using
        Return result
    End Function

    Private Function CleanProgressDetail(detail As String, operation As String, status As String, processed As Integer) As String
        Dim cleaned = System.Text.RegularExpressions.Regex.Replace(BackupFriendlyText(detail), "^\[TOTAL:\d+\]\s*", "")
        cleaned = System.Text.RegularExpressions.Regex.Replace(cleaned, "(?i)\bMenunggu\s+laptop(?:\s+backup)?\b", "Menunggu Database Backup")
        If status = "SUCCESS" AndAlso operation = "BACKUP" Then
            Return processed.ToString("N0") & " Data Mahasiswa Berhasil Dibackup"
        End If
        If status = "SUCCESS" AndAlso operation = "RESTORE" Then
            Dim restoredMessage = processed.ToString("N0") & " Data Mahasiswa Berhasil Dipulihkan"
            Dim skippedMatch = System.Text.RegularExpressions.Regex.Match(cleaned, "(?<count>\d+)\s+Data Mahasiswa Dilewati Karena Seluruh Baris Sudah Tersedia", System.Text.RegularExpressions.RegexOptions.IgnoreCase)
            If skippedMatch.Success Then
                Dim skipped As Integer
                If Integer.TryParse(skippedMatch.Groups("count").Value, skipped) AndAlso skipped > 0 Then Return restoredMessage & vbLf & skipped.ToString("N0") & " Data Mahasiswa Dilewati Karena Seluruh Baris Sudah Tersedia"
            End If
            Return restoredMessage
        End If
        If operation = "BACKUP" AndAlso (cleaned.StartsWith("Menyalin batch backup", StringComparison.OrdinalIgnoreCase) OrElse cleaned.StartsWith("Mengonfirmasi batch backup", StringComparison.OrdinalIgnoreCase) OrElse cleaned.StartsWith("Proses Backup", StringComparison.OrdinalIgnoreCase)) Then
            Return "Proses Backup"
        End If
        If operation = "RESTORE" AndAlso (cleaned.StartsWith("Menyiapkan pemulihan", StringComparison.OrdinalIgnoreCase) OrElse cleaned.StartsWith("Mengirim batch pemulihan", StringComparison.OrdinalIgnoreCase) OrElse cleaned.StartsWith("Menyelesaikan pemulihan", StringComparison.OrdinalIgnoreCase) OrElse cleaned.StartsWith("Proses Pemulihan", StringComparison.OrdinalIgnoreCase)) Then
            Return "Proses Pemulihan"
        End If
        Return If(String.IsNullOrWhiteSpace(cleaned), "-", cleaned)
    End Function

    Private Sub AddHistoryParameters(cmd As SqlCommand)
        If ddlHistoryOperation.SelectedValue <> "" Then cmd.Parameters.Add("@OperationType", SqlDbType.VarChar, 10).Value = ddlHistoryOperation.SelectedValue
    End Sub

    Protected Sub HistoryPage_Command(sender As Object, e As CommandEventArgs)
        CurrentSection = "history"
        Dim lastPage = If(ViewState("HistoryLastPage") Is Nothing, 0L, Convert.ToInt64(ViewState("HistoryLastPage")))
        Select Case Convert.ToString(e.CommandArgument)
            Case "first": HistoryPageIndex = 0
            Case "previous": HistoryPageIndex -= 1
            Case "next": HistoryPageIndex = Math.Min(lastPage, HistoryPageIndex + 1)
            Case "last": HistoryPageIndex = lastPage
            Case Else: Return
        End Select
        LoadHistory()
    End Sub

    Private Function GetTargetLabel(row As DataRow, operation As String, inventoryByYear As System.Collections.Generic.Dictionary(Of String, System.Collections.Generic.HashSet(Of String))) As String
        If operation = "BACKUP" Then
            If Not row.IsNull("StudentNim") AndAlso Not String.IsNullOrWhiteSpace(row("StudentNim").ToString()) Then Return "NIM: " & row("StudentNim").ToString().Trim()
            If Not row.IsNull("RestoreThAkdkList") Then
                Dim backupTarget = row("RestoreThAkdkList").ToString().Trim()
                If backupTarget.StartsWith("SINGLE:", StringComparison.OrdinalIgnoreCase) Then Return "TA " & backupTarget.Substring(7)
                If backupTarget.StartsWith("RANGE:", StringComparison.OrdinalIgnoreCase) Then Return "TA " & backupTarget.Substring(6).Replace("-", " sampai ")
                If backupTarget.StartsWith("UP_TO:", StringComparison.OrdinalIgnoreCase) Then Return "TA " & backupTarget.Substring(6) & " dan sebelumnya"
                If backupTarget.StartsWith("LIST:", StringComparison.OrdinalIgnoreCase) Then
                    Dim listItems As New System.Collections.Generic.List(Of String)()
                    For Each part As String In backupTarget.Substring(5).Split(","c)
                        Dim cleanPart As String = part.Trim()
                        If cleanPart <> "" AndAlso Not listItems.Contains(cleanPart) Then listItems.Add(cleanPart)
                    Next
                    If listItems.Count > 0 Then Return "TA: " & String.Join(", ", listItems.ToArray())
                End If
            End If
            Return If(row.IsNull("CutoffThAkdk"), "-", "TA " & row("CutoffThAkdk").ToString().Trim() & " dan sebelumnya")
        End If
        If operation = "EXPORT" Then Return "Database Backup"
        If Not row.IsNull("StudentNim") AndAlso Not String.IsNullOrWhiteSpace(row("StudentNim").ToString()) Then Return "NIM: " & row("StudentNim").ToString().Trim()
        If row.IsNull("RestoreThAkdkList") Then Return "-"
        Dim raw = row("RestoreThAkdkList").ToString(), selected As New System.Collections.Generic.HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each value As String In raw.Split(","c)
            Dim ta = value.Trim()
            If ta <> "" Then selected.Add(ta)
        Next
        If selected.Count = 0 Then Return "-"
        Dim allInventory As New System.Collections.Generic.HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each periods As System.Collections.Generic.HashSet(Of String) In inventoryByYear.Values
            allInventory.UnionWith(periods)
        Next
        If allInventory.Count > 0 AndAlso selected.SetEquals(allInventory) Then Return "Semua Tahun"
        Dim selectedYears As New System.Collections.Generic.HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        For Each ta As String In selected
            If ta.Length >= 4 Then selectedYears.Add(ta.Substring(0, 4))
        Next
        If selected.Count > 0 Then
            Dim year As String = "", sameYear As Boolean = True
            For Each ta As String In selected
                If ta.Length < 4 Then sameYear = False : Exit For
                If year = "" Then
                    year = ta.Substring(0, 4)
                ElseIf ta.Substring(0, 4) <> year Then
                    sameYear = False : Exit For
                End If
            Next
            If sameYear AndAlso inventoryByYear.ContainsKey(year) AndAlso selected.SetEquals(inventoryByYear(year)) Then Return year
        End If
        Dim values(selected.Count - 1) As String : selected.CopyTo(values) : Array.Sort(values, StringComparer.OrdinalIgnoreCase)
        If selectedYears.Count > 1 Then
            Dim years(selectedYears.Count - 1) As String : selectedYears.CopyTo(years) : Array.Sort(years, StringComparer.OrdinalIgnoreCase)
            Return years(0) & "-" & years(years.Length - 1) & " (" & selected.Count.ToString() & " TA)"
        End If
        Return "TA: " & String.Join(", ", values)
    End Function

    Private Function GetOperationTargetLabel(row As DataRow, operation As String, inventoryByYear As System.Collections.Generic.Dictionary(Of String, System.Collections.Generic.HashSet(Of String))) As String
        Dim scheduled = Not row.IsNull("TriggerSource") AndAlso (row("TriggerSource").ToString().Trim().Equals("SCHEDULE", StringComparison.OrdinalIgnoreCase) OrElse row("TriggerSource").ToString().Trim().Equals("SCHEDULED", StringComparison.OrdinalIgnoreCase))
        If operation = "EXPORT" Then Return "Ekspor Database Backup"
        If operation = "BACKUP" AndAlso scheduled AndAlso Not row.IsNull("CutoffThAkdk") Then
            Dim scheduledTa = row("CutoffThAkdk").ToString().Trim()
            If scheduledTa.Length >= 4 Then Return "Backup Terjadwal Tahun " & scheduledTa.Substring(0, 4)
        End If
        Dim title As String
        If operation = "BACKUP" Then
            title = "Backup" & If(scheduled, " Terjadwal", "")
        ElseIf operation = "RESTORE" Then
            title = "Pemulihan" & If(scheduled, " Terjadwal", "")
        Else
            title = operation
        End If
        Dim target = GetTargetLabel(row, operation, inventoryByYear).Trim()
        If target = "" OrElse target = "-" OrElse target.Equals("Database Backup", StringComparison.OrdinalIgnoreCase) Then Return title
        If target.StartsWith("NIM:", StringComparison.OrdinalIgnoreCase) Then target = "NIM " & target.Substring(4).Trim()
        If target.StartsWith("TA: ", StringComparison.OrdinalIgnoreCase) Then
            target = "Tahun Akademik " & target.Substring(4).Trim()
        ElseIf target.StartsWith("TA ", StringComparison.OrdinalIgnoreCase) Then
            target = "Tahun Akademik " & target.Substring(3).Trim()
        ElseIf System.Text.RegularExpressions.Regex.IsMatch(target, "^\d{4}$") Then
            target = "Tahun " & target
        ElseIf System.Text.RegularExpressions.Regex.IsMatch(target, "^\d{4}[^\d]+\d{4}") Then
            target = "Tahun " & target
        End If
        Return title & " " & target
    End Function

    Protected Function GetHistoryOperationBadge(opObj As Object) As String
        Dim op = If(opObj Is Nothing, "", opObj.ToString().Trim().ToUpperInvariant())
        Select Case op
            Case "BACKUP": Return "<span class='label label-success' style='font-size: 10px; padding: 3px 7px; border-radius: 4px; display: inline-flex; align-items: center; gap: 4px;'><i class='fa fa-database'></i> Backup</span>"
            Case "RESTORE": Return "<span class='label label-info' style='font-size: 10px; padding: 3px 7px; border-radius: 4px; display: inline-flex; align-items: center; gap: 4px;'><i class='fa fa-undo'></i> Pemulihan</span>"
            Case "EXPORT": Return "<span class='label label-default' style='font-size: 10px; padding: 3px 7px; border-radius: 4px; background-color: #475569; color: #fff; display: inline-flex; align-items: center; gap: 4px;'><i class='fa fa-file-archive-o'></i> Ekspor</span>"
            Case Else: Return "<span class='label label-default' style='font-size: 10px; padding: 3px 7px;'>" & Server.HtmlEncode(op) & "</span>"
        End Select
    End Function

    Protected Function GetOperationCleanTarget(labelObj As Object, opObj As Object) As String
        Dim label = If(labelObj Is Nothing, "", labelObj.ToString().Trim())
        Dim op = If(opObj Is Nothing, "", opObj.ToString().Trim().ToUpperInvariant())
        If op = "BACKUP" Then
            If label.StartsWith("Backup ", StringComparison.OrdinalIgnoreCase) Then label = label.Substring(7).Trim()
        ElseIf op = "RESTORE" Then
            If label.StartsWith("Pemulihan ", StringComparison.OrdinalIgnoreCase) Then label = label.Substring(10).Trim()
        ElseIf op = "EXPORT" Then
            If label.StartsWith("Ekspor ", StringComparison.OrdinalIgnoreCase) Then label = label.Substring(7).Trim()
        End If
        Return If(String.IsNullOrWhiteSpace(label), "-", label)
    End Function

    Protected Function GetHistoryStatusBadge(statusObj As Object, errorObj As Object) As String
        Dim status = If(statusObj Is Nothing, "", statusObj.ToString().Trim().ToUpperInvariant())
        Dim errorMessage = If(errorObj Is Nothing, "", errorObj.ToString().Trim())
        Dim isCancelled = status = "FAILED" AndAlso errorMessage.StartsWith("[CANCELLED]", StringComparison.OrdinalIgnoreCase)
        If isCancelled Then
            Return "<span class='label label-default' style='font-size: 11px; padding: 4px 8px; background-color: #64748b; color: #ffffff;'><i class='fa fa-ban'></i> Dibatalkan</span>"
        End If
        Select Case status
            Case "SUCCESS": Return "<span class='label label-success' style='font-size: 11px; padding: 4px 8px;'><i class='fa fa-check'></i> Berhasil</span>"
            Case "FAILED": Return "<span class='label label-danger' style='font-size: 11px; padding: 4px 8px;'><i class='fa fa-times'></i> Gagal</span>"
            Case "TRANSFERRING": Return "<span class='label label-primary' style='font-size: 11px; padding: 4px 8px;'><i class='fa fa-refresh fa-spin'></i> Berjalan</span>"
            Case "CLAIMED": Return "<span class='label label-info' style='font-size: 11px; padding: 4px 8px;'><i class='fa fa-cog fa-spin'></i> Diproses</span>"
            Case "WAITING": Return "<span class='label label-warning' style='font-size: 11px; padding: 4px 8px;'><i class='fa fa-clock-o'></i> Menunggu</span>"
            Case Else: Return "<span class='label label-default' style='font-size: 11px; padding: 4px 8px;'>" & Server.HtmlEncode(status) & "</span>"
        End Select
    End Function

    Protected Function FormatHistoryTables(raw As Object) As String
        Dim val = If(raw Is Nothing, "", raw.ToString().Trim())
        If String.IsNullOrWhiteSpace(val) Then Return "<span class='text-muted'>-</span>"
        Dim html As New System.Text.StringBuilder()
        For Each tbl In val.Split(","c)
            Select Case tbl.Trim().ToLowerInvariant()
                Case "tbio01": html.Append("<span class='label label-default' style='font-size: 10px; padding: 2px 6px; background: #f8fafc; color: #334155; border: 1px solid #cbd5e1; margin-right: 4px; margin-bottom: 2px; display: inline-block; font-weight: 500;'>Biodata</span>")
                Case "treg": html.Append("<span class='label label-default' style='font-size: 10px; padding: 2px 6px; background: #f8fafc; color: #334155; border: 1px solid #cbd5e1; margin-right: 4px; margin-bottom: 2px; display: inline-block; font-weight: 500;'>Registrasi</span>")
                Case "tkrs06": html.Append("<span class='label label-default' style='font-size: 10px; padding: 2px 6px; background: #f8fafc; color: #334155; border: 1px solid #cbd5e1; margin-right: 4px; margin-bottom: 2px; display: inline-block; font-weight: 500;'>KRS</span>")
                Case "t_absensi14": html.Append("<span class='label label-default' style='font-size: 10px; padding: 2px 6px; background: #f8fafc; color: #334155; border: 1px solid #cbd5e1; margin-right: 4px; margin-bottom: 2px; display: inline-block; font-weight: 500;'>Absensi</span>")
            End Select
        Next
        Return If(html.Length > 0, html.ToString(), "<span class='text-muted'>-</span>")
    End Function

    Protected Function FormatHistoryProgress(opObj As Object, processedObj As Object, totalObj As Object) As String
        Dim op = If(opObj Is Nothing, "", opObj.ToString().Trim().ToUpperInvariant())
        If op = "EXPORT" Then Return "<span class='text-muted' style='font-size: 14px;'>-</span>"
        
        Dim processed As Integer = If(processedObj IsNot Nothing AndAlso Not Convert.IsDBNull(processedObj), Convert.ToInt32(processedObj), 0)
        Dim total As Integer = If(totalObj IsNot Nothing AndAlso Not Convert.IsDBNull(totalObj), Convert.ToInt32(totalObj), -1)
        
        Dim totalText = If(total >= 0, total.ToString("N0"), processed.ToString("N0"))
        Return "<div class='text-center' style='white-space: nowrap;'><span style='font-weight: 700; color: #0f172a; font-size: 13px;'>" & processed.ToString("N0") & "</span><span style='color: #64748b; font-size: 12px;'> / " & totalText & "</span></div>"
    End Function

    Protected Function FormatHistoryDetail(detailObj As Object, statusObj As Object, opObj As Object) As String
        Dim detail = If(detailObj Is Nothing, "", detailObj.ToString())
        Dim status = If(statusObj Is Nothing, "", statusObj.ToString().Trim().ToUpperInvariant())
        Dim op = If(opObj Is Nothing, "", opObj.ToString().Trim().ToUpperInvariant())
        
        If op = "EXPORT" AndAlso (status = "SUCCESS" OrElse detail.Contains("RESTORE VERIFYONLY")) Then
            Dim fileMatch = System.Text.RegularExpressions.Regex.Match(detail, "File lokal:\s*(?<file>[^|]+)", System.Text.RegularExpressions.RegexOptions.IgnoreCase)
            Dim sizeMatch = System.Text.RegularExpressions.Regex.Match(detail, "Ukuran:\s*(?<size>[^|]+)", System.Text.RegularExpressions.RegexOptions.IgnoreCase)
            
            Dim fileName = If(fileMatch.Success, fileMatch.Groups("file").Value.Trim(), "")
            Dim sizeText = If(sizeMatch.Success, sizeMatch.Groups("size").Value.Trim(), "")
            
            Dim shortName = fileName
            If fileName.Length > 48 Then
                shortName = fileName.Substring(0, 24) & "..." & fileName.Substring(fileName.Length - 12)
            End If
            
            Dim html As New System.Text.StringBuilder()
            html.Append("<div style='line-height: 1.4;'>")
            html.Append("<div class='text-success' style='font-weight: 600; font-size: 12px;'><i class='fa fa-check-circle' style='margin-right: 4px;'></i>File .BAK Berhasil Diekspor & Terverifikasi</div>")
            
            If shortName <> "" OrElse sizeText <> "" Then
                html.Append("<div class='text-muted small' style='margin-top: 3px; display: flex; align-items: center; gap: 6px; flex-wrap: wrap;'>")
                If shortName <> "" Then
                    html.Append("<span style='font-family: Consolas, monospace; font-size: 11px;' title='" & Server.HtmlEncode(fileName) & "'><i class='fa fa-file-archive-o text-muted'></i> " & Server.HtmlEncode(shortName) & "</span>")
                End If
                If sizeText <> "" Then
                    html.Append("<span class='badge' style='background: #f1f5f9; color: #334155; border: 1px solid #cbd5e1; font-size: 10px; padding: 2px 6px; font-weight: 600;'><i class='fa fa-database'></i> " & Server.HtmlEncode(sizeText) & "</span>")
                End If
                html.Append("</div>")
            End If
            html.Append("</div>")
            Return html.ToString()
        End If
        
        If status = "SUCCESS" Then
            Return "<span class='text-success' style='font-weight: 500; font-size: 12px;'><i class='fa fa-check-circle' style='margin-right: 4px;'></i>" & Server.HtmlEncode(detail) & "</span>"
        ElseIf status = "FAILED" Then
            Return "<span class='text-danger' style='font-weight: 500; font-size: 12px;'><i class='fa fa-exclamation-triangle' style='margin-right: 4px;'></i>" & Server.HtmlEncode(detail) & "</span>"
        End If
        Return "<span class='text-muted' style='font-size: 12px;'>" & Server.HtmlEncode(detail) & "</span>"
    End Function

    ' =========================================================================================
    ' 3. REKONSILIASI PER PERIODE
    ' =========================================================================================
    Private Function GetInventorySummary() As DataTable
        Return GetInventorySummaryData()
    End Function

    Private Sub LoadInventorySummary()
        Dim data = GetInventorySummary()
        MismatchPeriodsCount = 0
        For Each row As DataRow In data.Rows
            Dim vStatus As String = If(IsDBNull(row("VerificationStatus")), "UNVERIFIED", row("VerificationStatus").ToString().Trim().ToUpperInvariant())
            Dim cStatus As String = If(data.Columns.Contains("ContentStatus") AndAlso Not IsDBNull(row("ContentStatus")), row("ContentStatus").ToString().Trim().ToUpperInvariant(), "UNVERIFIED")
            If vStatus = "MISMATCH" OrElse cStatus = "CONTENT_MISMATCH" Then
                MismatchPeriodsCount += 1
            End If
        Next

        ExpireStaleContentVerificationJobs()
        LatestVerifyJob = GetLatestContentVerificationJob()
        ContentVerifyActive = False
        LatestVerifyAgeSeconds = 0
        If LatestVerifyJob IsNot Nothing Then
            Dim jStatus As String = Convert.ToString(LatestVerifyJob("Status")).Trim().ToUpperInvariant()
            If Not IsDBNull(LatestVerifyJob("CreatedAt")) Then
                LatestVerifyAgeSeconds = Math.Max(0, CInt((DateTime.Now - CDate(LatestVerifyJob("CreatedAt"))).TotalSeconds))
            End If
            If jStatus = "WAITING" OrElse jStatus = "CLAIMED" OrElse jStatus = "PROCESSING" Then
                ContentVerifyActive = True
            End If
        End If

        If gvPeriodInventory.AllowPaging AndAlso data.Rows.Count > 0 Then
            Dim maxPage = (data.Rows.Count - 1) \ gvPeriodInventory.PageSize
            If gvPeriodInventory.PageIndex > maxPage Then
                gvPeriodInventory.PageIndex = maxPage
            End If
        End If
        gvPeriodInventory.DataSource = data
        gvPeriodInventory.DataBind()
    End Sub

    Private Sub ExpireStaleContentVerificationJobs()
        Try
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand("dbo.sp_ExpireStaleContentVerification", cn)
                    cmd.CommandType = CommandType.StoredProcedure
                    cn.Open()
                    cmd.ExecuteNonQuery()
                End Using
            End Using
        Catch
        End Try
    End Sub

    Private Function ExtractVerifyProgressPercent(status As String, progressMessage As String) As Integer
        Dim msg As String = If(progressMessage, "").Trim()
        Dim pctMatch = System.Text.RegularExpressions.Regex.Match(msg, "^\[(\d{1,3})%\]")
        If pctMatch.Success Then
            Dim parsed As Integer
            If Integer.TryParse(pctMatch.Groups(1).Value, parsed) Then
                Return Math.Min(100, Math.Max(0, parsed))
            End If
        End If
        Dim fracMatch = System.Text.RegularExpressions.Regex.Match(msg, "\((\d+)\s*/\s*(\d+)\)")
        If fracMatch.Success Then
            Dim num As Integer, denom As Integer
            If Integer.TryParse(fracMatch.Groups(1).Value, num) AndAlso Integer.TryParse(fracMatch.Groups(2).Value, denom) AndAlso denom > 0 Then
                Return Math.Min(95, Math.Max(5, 5 + CInt(Math.Round((45.0 * num) / denom))))
            End If
        End If
        Select Case If(status, "").Trim().ToUpperInvariant()
            Case "WAITING" : Return 0
            Case "CLAIMED" : Return 5
            Case "PROCESSING" : Return 50
            Case "SUCCESS", "FAILED" : Return 100
            Case Else : Return 0
        End Select
    End Function

    Private Function CleanVerifyProgressMessage(progressMessage As String) As String
        Dim msg As String = If(progressMessage, "").Trim()
        Return System.Text.RegularExpressions.Regex.Replace(msg, "^\[\d{1,3}%\]\s*", "")
    End Function

    Private Sub WriteContentVerificationStatusJson()
        ExpireStaleContentVerificationJobs()
        Dim job = GetLatestContentVerificationJob()
        Dim inv = GetInventorySummary()
        Dim mismatchCount As Integer = 0
        For Each row As DataRow In inv.Rows
            Dim vStatus As String = If(IsDBNull(row("VerificationStatus")), "UNVERIFIED", row("VerificationStatus").ToString().Trim().ToUpperInvariant())
            Dim cStatus As String = If(inv.Columns.Contains("ContentStatus") AndAlso Not IsDBNull(row("ContentStatus")), row("ContentStatus").ToString().Trim().ToUpperInvariant(), "UNVERIFIED")
            If vStatus = "MISMATCH" OrElse cStatus = "CONTENT_MISMATCH" Then
                mismatchCount += 1
            End If
        Next

        Dim payload As New System.Collections.Generic.Dictionary(Of String, Object)()
        If job Is Nothing Then
            payload("active") = False
            payload("verificationId") = ""
            payload("status") = ""
            payload("targetThAkdk") = ""
            payload("progressMessage") = ""
            payload("progressPercent") = 0
            payload("errorMessage") = ""
            payload("matchedTables") = 0
            payload("mismatchedTables") = 0
            payload("totalDiffRows") = 0
            payload("completedAt") = ""
            payload("createdAt") = ""
            payload("ageSeconds") = 0
            payload("isStale") = False
            payload("mismatchPeriodsCount") = mismatchCount
        Else
            Dim jStatus As String = Convert.ToString(job("Status")).Trim().ToUpperInvariant()
            Dim isActive As Boolean = (jStatus = "WAITING" OrElse jStatus = "CLAIMED" OrElse jStatus = "PROCESSING")
            Dim ageSec As Integer = If(IsDBNull(job("CreatedAt")), 0, Math.Max(0, CInt((DateTime.Now - CDate(job("CreatedAt"))).TotalSeconds)))
            Dim rawTa As String = If(IsDBNull(job("TargetThAkdk")), "", Convert.ToString(job("TargetThAkdk")).Trim())
            Dim rawProgressMsg As String = If(IsDBNull(job("ProgressMessage")), "", Convert.ToString(job("ProgressMessage")))
            payload("active") = isActive
            payload("verificationId") = Convert.ToString(job("VerificationId"))
            payload("status") = jStatus
            payload("targetThAkdk") = rawTa
            payload("progressMessage") = CleanVerifyProgressMessage(rawProgressMsg)
            payload("progressPercent") = ExtractVerifyProgressPercent(jStatus, rawProgressMsg)
            payload("errorMessage") = If(IsDBNull(job("ErrorMessage")), "", Convert.ToString(job("ErrorMessage")))
            payload("matchedTables") = Convert.ToInt32(job("MatchedTables"))
            payload("mismatchedTables") = Convert.ToInt32(job("MismatchedTables"))
            payload("totalDiffRows") = Convert.ToInt32(job("TotalDiffRows"))
            payload("completedAt") = If(IsDBNull(job("CompletedAt")), "", CDate(job("CompletedAt")).ToString("dd MMM yyyy HH:mm"))
            payload("createdAt") = If(IsDBNull(job("CreatedAt")), "", CDate(job("CreatedAt")).ToString("dd MMM yyyy HH:mm"))
            payload("ageSeconds") = ageSec
            payload("isStale") = (jStatus = "WAITING" AndAlso ageSec >= 45)
            payload("mismatchPeriodsCount") = mismatchCount
        End If

        Dim json = New System.Web.Script.Serialization.JavaScriptSerializer().Serialize(payload)
        Response.Clear()
        Response.ContentType = "application/json; charset=utf-8"
        Response.Write(json)
        Response.Flush()
        Response.End()
    End Sub

    Protected Sub btnCancelVerification_Click(sender As Object, e As EventArgs)
        RequireBackupStaff()
        CurrentSection = "reconciliation"
        Try
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand("dbo.sp_CancelContentVerification", cn)
                    cmd.CommandType = CommandType.StoredProcedure
                    cmd.CommandTimeout = 120
                    cmd.Parameters.Add("@VerificationId", SqlDbType.UniqueIdentifier).Value = DBNull.Value
                    cmd.Parameters.Add("@CancelledBy", SqlDbType.VarChar, 50).Value = BackupRequestedBy()
                    cn.Open()
                    cmd.ExecuteNonQuery()
                End Using
            End Using
            LoadInventorySummary()
            litHistoryMessage.Text = "<div class='alert alert-warning alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-ban'></i> <strong>Pemeriksaan Isi Data Dibatalkan.</strong> Antrean pemeriksaan isi data yang tertunda atau berjalan telah dibatalkan.</div>"
        Catch ex As Exception
            litHistoryMessage.Text = "<div class='alert alert-danger alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><strong>Gagal membatalkan verifikasi:</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
        End Try
    End Sub

    Protected Sub btnRefreshReconciliation_Click(sender As Object, e As EventArgs)
        RequireBackupStaff()
        CurrentSection = "reconciliation"
        LoadInventorySummary()
    End Sub

    Protected Sub gvPeriodInventory_PageIndexChanging(sender As Object, e As GridViewPageEventArgs)
        CurrentSection = "reconciliation"
        gvPeriodInventory.PageIndex = e.NewPageIndex
        LoadInventorySummary()
    End Sub

    Protected Sub btnSyncAllPeriods_Click(sender As Object, e As EventArgs)
        CurrentSection = "reconciliation"
        Try
            If Not IsBackupStaff() Then
                Throw New ApplicationException("Hanya staf operator backup yang berhak menjalankan sinkronisasi data.")
            End If
            Dim inventory = GetInventorySummary()
            If inventory.Rows.Count = 0 Then
                Throw New ApplicationException("Belum ada data periode di database backup untuk disinkronkan.")
            End If
            Dim syncTargets As New System.Collections.Generic.List(Of String)()
            Dim mismatchCount As Integer = 0
            For Each row As DataRow In inventory.Rows
                Dim ta As String = If(IsDBNull(row("ThAkdk")), "", row("ThAkdk").ToString().Trim())
                Dim vStatus As String = If(IsDBNull(row("VerificationStatus")), "UNVERIFIED", row("VerificationStatus").ToString().Trim().ToUpperInvariant())
                Dim cStatus As String = If(inventory.Columns.Contains("ContentStatus") AndAlso Not IsDBNull(row("ContentStatus")), row("ContentStatus").ToString().Trim().ToUpperInvariant(), "UNVERIFIED")
                If vStatus = "MISMATCH" OrElse cStatus = "CONTENT_MISMATCH" Then
                    mismatchCount += 1
                End If
                If ta <> "" AndAlso CanSyncBackup(row("VerificationStatus"), row("LiveStudentCount"), row("BackupStudents"), row("ContentStatus")) Then
                    If Not syncTargets.Contains(ta) Then syncTargets.Add(ta)
                End If
            Next
            If syncTargets.Count = 0 Then
                LoadInventorySummary()
                If mismatchCount > 0 Then
                    litHistoryMessage.Text = "<div class='alert alert-warning alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-exclamation-triangle'></i> <strong>Tidak Ada Periode Selisih yang Disinkronkan ke Backup.</strong> Periode selisih yang tersisa memiliki jumlah data backup lebih banyak daripada data aktif, sehingga penanganannya menggunakan tombol <strong>Pulihkan Selisih</strong> pada baris terkait.</div>"
                Else
                    litHistoryMessage.Text = "<div class='alert alert-info alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Tidak Ada Periode Selisih.</strong> Seluruh periode yang sudah ada di database backup berstatus sesuai atau belum memiliki selisih yang perlu disinkronkan.</div>"
                End If
                Return
            End If

            EnsureBackupServiceReady(ReadBackupServiceState(), "Sinkronisasi semua periode selisih")
            Dim maxTa As String = syncTargets(0)
            For Each ta As String In syncTargets
                If String.Compare(ta, maxTa, StringComparison.Ordinal) > 0 Then maxTa = ta
            Next

            Using cn As New SqlConnection(connstringLive)
                cn.Open()
                Using cmd As New SqlCommand("dbo.sp_CreateBackupTransferJob", cn)
                    cmd.CommandType = CommandType.StoredProcedure
                    cmd.CommandTimeout = 300
                    cmd.Parameters.Add("@CutoffThAkdk", SqlDbType.Char, 5).Value = maxTa
                    cmd.Parameters.Add("@RequestedBy", SqlDbType.VarChar, 50).Value = BackupRequestedBy()
                    cmd.Parameters.Add("@TriggerSource", SqlDbType.VarChar, 10).Value = "MANUAL"
                    If syncTargets.Count = 1 Then
                        cmd.Parameters.Add("@SelectionMode", SqlDbType.VarChar, 10).Value = "SINGLE"
                        cmd.Parameters.Add("@StartThAkdk", SqlDbType.Char, 5).Value = DBNull.Value
                    Else
                        cmd.Parameters.Add("@SelectionMode", SqlDbType.VarChar, 10).Value = "LIST"
                        cmd.Parameters.Add("@StartThAkdk", SqlDbType.Char, 5).Value = DBNull.Value
                        cmd.Parameters.Add("@PeriodList", SqlDbType.NVarChar, -1).Value = String.Join(",", syncTargets.ToArray())
                    End If
                    cmd.Parameters.Add("@SelectedTables", SqlDbType.VarChar, 100).Value = "tbio01,treg,tkrs06,t_absensi14"
                    Using rd = cmd.ExecuteReader()
                        If Not rd.Read() Then Throw New ApplicationException("Pembuatan job sinkronisasi periode selisih tidak menghasilkan status.")
                    End Using
                End Using
            End Using
            Session("BackupSyncReturnSection") = "reconciliation"
            CurrentSection = "active"
            LoadActiveJobs()
            LoadInventorySummary()
            Dim scopeDesc As String = syncTargets.Count.ToString() & " periode selisih (" & Server.HtmlEncode(String.Join(", ", syncTargets.ToArray())) & ")"
            litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Sinkronisasi Periode Selisih Berhasil Dibuat!</strong> Antrean sinkronisasi untuk <strong>" & scopeDesc & "</strong> telah dibuat dan akan segera diproses.</div>"
        Catch ex As Exception
            litHistoryMessage.Text = "<div class='alert alert-danger alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><strong>Sinkronisasi Periode Selisih Gagal:</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
        End Try
    End Sub

    Private Sub ExecuteVerifyBackupPeriodInventory(cn As SqlConnection, thAkdk As Object)
        Using cmd As New SqlCommand("dbo.sp_VerifyBackupPeriodInventory", cn)
            cmd.CommandType = CommandType.StoredProcedure
            cmd.CommandTimeout = 300
            cmd.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = thAkdk
            cmd.ExecuteNonQuery()
        End Using
    End Sub

    Protected Sub btnCheckVerification_Click(sender As Object, e As EventArgs)
        CurrentSection = "reconciliation"
        Try
            Dim serviceState = ReadBackupServiceState()
            Using cn As New SqlConnection(connstringLive)
                cn.Open()
                If serviceState.IsReady Then
                    Try
                        Using cmdContent As New SqlCommand("dbo.sp_RequestContentVerification", cn)
                            cmdContent.CommandType = CommandType.StoredProcedure
                            cmdContent.CommandTimeout = 300
                            cmdContent.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = DBNull.Value
                            cmdContent.Parameters.Add("@RequestedBy", SqlDbType.VarChar, 50).Value = BackupRequestedBy()
                            cmdContent.ExecuteNonQuery()
                        End Using
                        litHistoryMessage.Text = "<div class='alert alert-info alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-shield'></i> <strong>Verifikasi Jumlah &amp; Pemeriksaan Isi Data Dimulai.</strong> Pemeriksaan jumlah mahasiswa selesai, dan layanan backup kini sedang memeriksa kesesuaian isi data.</div>"
                    Catch sqlEx As SqlException When sqlEx.Number = 2812
                        ExecuteVerifyBackupPeriodInventory(cn, DBNull.Value)
                        litHistoryMessage.Text = "<div class='alert alert-info alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Verifikasi Jumlah Selesai.</strong> Fitur pemeriksaan isi data belum diaktifkan pada database.</div>"
                    End Try
                Else
                    ExecuteVerifyBackupPeriodInventory(cn, DBNull.Value)
                    litHistoryMessage.Text = "<div class='alert alert-warning alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Verifikasi Jumlah Selesai, Layanan Backup Offline.</strong> Jumlah mahasiswa telah diperiksa, namun pemeriksaan isi data tidak dapat dimulai karena layanan backup belum siap.</div>"
                End If
            End Using
            LoadInventorySummary()
        Catch ex As Exception
            litHistoryMessage.Text = "<div class='alert alert-danger alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><strong>Gagal verifikasi data:</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
        End Try
    End Sub

    Protected Sub gvPeriodInventory_RowCommand(sender As Object, e As GridViewCommandEventArgs)
        Dim targetTa As String = Convert.ToString(e.CommandArgument).Trim()
        If String.IsNullOrWhiteSpace(targetTa) Then Return

        If e.CommandName = "SyncPeriod" Then
            Try
                If Not IsBackupStaff() Then
                    Throw New ApplicationException("Hanya staf operator backup yang berhak menjalankan sinkronisasi data.")
                End If
                EnsureBackupServiceReady(ReadBackupServiceState(), "Sinkronisasi backup")
                Using cn As New SqlConnection(connstringLive)
                    Using cmd As New SqlCommand("dbo.sp_CreateBackupTransferJob", cn)
                        cmd.CommandType = CommandType.StoredProcedure
                        cmd.CommandTimeout = 300
                        cmd.Parameters.Add("@CutoffThAkdk", SqlDbType.Char, 5).Value = targetTa
                        cmd.Parameters.Add("@RequestedBy", SqlDbType.VarChar, 50).Value = BackupRequestedBy()
                        cmd.Parameters.Add("@TriggerSource", SqlDbType.VarChar, 10).Value = "MANUAL"
                        cmd.Parameters.Add("@SelectionMode", SqlDbType.VarChar, 10).Value = "SINGLE"
                        cmd.Parameters.Add("@StartThAkdk", SqlDbType.Char, 5).Value = DBNull.Value
                        cmd.Parameters.Add("@SelectedTables", SqlDbType.VarChar, 100).Value = "tbio01,treg,tkrs06,t_absensi14"
                        cn.Open()
                        Using rd = cmd.ExecuteReader()
                            If Not rd.Read() Then Throw New ApplicationException("Pembuatan job sinkronisasi tidak menghasilkan status.")
                        End Using
                    End Using
                End Using
                Session("BackupSyncReturnSection") = "reconciliation"
                CurrentSection = "active"
                LoadActiveJobs()
                LoadInventorySummary()
                litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Sinkronisasi Backup Berhasil Dibuat!</strong> Antrean backup untuk Tahun Akademik <strong>" & Server.HtmlEncode(targetTa) & "</strong> telah berhasil dibuat. Agent akan memproses data.</div>"
            Catch ex As Exception
                litHistoryMessage.Text = "<div class='alert alert-danger alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><strong>Sinkronisasi Gagal:</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
            End Try
        ElseIf e.CommandName = "RestorePeriod" Then
            Try
                If Not IsBackupStaff() Then
                    Throw New ApplicationException("Hanya staf operator backup yang berhak menjalankan pemulihan data.")
                End If
                EnsureBackupServiceReady(ReadBackupServiceState(), "Pemulihan data")
                Using cn As New SqlConnection(connstringLive)
                    Using cmd As New SqlCommand("dbo.sp_CreateRestoreTransferJob", cn)
                        cmd.CommandType = CommandType.StoredProcedure
                        cmd.CommandTimeout = 300
                        cmd.Parameters.Add("@StudentNim", SqlDbType.Char, 9).Value = DBNull.Value
                        cmd.Parameters.Add("@ThAkdkList", SqlDbType.NVarChar, -1).Value = targetTa
                        cmd.Parameters.Add("@RequestedBy", SqlDbType.VarChar, 50).Value = BackupRequestedBy()
                        cmd.Parameters.Add("@ExpectedStudents", SqlDbType.Int).Value = DBNull.Value
                        cmd.Parameters.Add("@SelectedTables", SqlDbType.VarChar, 100).Value = "tbio01,treg,tkrs06,t_absensi14"
                        cn.Open()
                        Using rd = cmd.ExecuteReader()
                            If Not rd.Read() Then Throw New ApplicationException("Pembuatan job pemulihan tidak menghasilkan status.")
                        End Using
                    End Using
                End Using
                CurrentSection = "active"
                LoadActiveJobs()
                LoadInventorySummary()
                litHistoryMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Pemulihan Berhasil Dibuat!</strong> Antrean pemulihan data untuk Tahun Akademik <strong>" & Server.HtmlEncode(targetTa) & "</strong> telah berhasil dibuat. Agent akan memulihkan data ke database aktif.</div>"
            Catch ex As Exception
                litHistoryMessage.Text = "<div class='alert alert-danger alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><strong>Pemulihan Gagal:</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
            End Try
        ElseIf e.CommandName = "VerifyPeriodContent" Then
            CurrentSection = "reconciliation"
            Try
                If Not IsBackupStaff() Then
                    Throw New ApplicationException("Hanya staf operator backup yang berhak memicu verifikasi isi data.")
                End If
                EnsureBackupServiceReady(ReadBackupServiceState(), "Pemeriksaan isi data")
                Using cn As New SqlConnection(connstringLive)
                    Using cmd As New SqlCommand("dbo.sp_RequestContentVerification", cn)
                        cmd.CommandType = CommandType.StoredProcedure
                        cmd.CommandTimeout = 300
                        cmd.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = targetTa
                        cmd.Parameters.Add("@RequestedBy", SqlDbType.VarChar, 50).Value = BackupRequestedBy()
                        cn.Open()
                        cmd.ExecuteNonQuery()
                    End Using
                End Using
                LoadInventorySummary()
                litHistoryMessage.Text = "<div class='alert alert-info alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-shield'></i> <strong>Pemeriksaan Isi Data TA " & Server.HtmlEncode(targetTa) & " Dijadwalkan.</strong> Layanan backup sedang memeriksa kesesuaian isi data pada periode ini.</div>"
            Catch ex As Exception
                litHistoryMessage.Text = "<div class='alert alert-danger alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><strong>Verifikasi Isi Gagal:</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
            End Try
        ElseIf e.CommandName = "InspectContent" Then
            CurrentSection = "reconciliation"
            SelectedInspectTa = targetTa
            InspectTableSummary = GetContentVerificationPeriodTables(targetTa)
            InspectDiffRows = GetContentVerificationDiffRows(targetTa, 200)
        End If
    End Sub

    Protected Function CanSyncBackup(statusObj As Object, liveObj As Object, backupObj As Object, Optional contentStatusObj As Object = Nothing) As Boolean
        If Not IsBackupStaff() Then Return False
        Dim status = If(statusObj Is Nothing OrElse IsDBNull(statusObj), "", statusObj.ToString().Trim().ToUpperInvariant())
        Dim contentStatus = If(contentStatusObj Is Nothing OrElse IsDBNull(contentStatusObj), "", contentStatusObj.ToString().Trim().ToUpperInvariant())
        Dim liveCount = If(liveObj Is Nothing OrElse IsDBNull(liveObj), 0, Convert.ToInt32(liveObj))
        Dim backupCount = If(backupObj Is Nothing OrElse IsDBNull(backupObj), 0, Convert.ToInt32(backupObj))
        Return (status = "MISMATCH" AndAlso liveCount > backupCount) OrElse (contentStatus = "CONTENT_MISMATCH" AndAlso liveCount > 0)
    End Function

    Protected Function CanVerifyPeriodContent(statusObj As Object, contentStatusObj As Object) As Boolean
        If Not IsBackupStaff() Then Return False
        Dim status = If(statusObj Is Nothing OrElse IsDBNull(statusObj), "", statusObj.ToString().Trim().ToUpperInvariant())
        Dim contentStatus = If(contentStatusObj Is Nothing OrElse IsDBNull(contentStatusObj), "", contentStatusObj.ToString().Trim().ToUpperInvariant())
        Return status = "MISMATCH" OrElse contentStatus = "CONTENT_MISMATCH"
    End Function

    Protected Function CanInspectContent(contentStatusObj As Object) As Boolean
        Dim cs = If(contentStatusObj Is Nothing OrElse IsDBNull(contentStatusObj), "UNVERIFIED", contentStatusObj.ToString().Trim().ToUpperInvariant())
        Return cs = "CONTENT_MATCH" OrElse cs = "CONTENT_MISMATCH" OrElse cs = "ARCHIVED"
    End Function

    Protected Function CanRestorePeriod(statusObj As Object, liveObj As Object, backupObj As Object) As Boolean
        If Not IsBackupStaff() Then Return False
        Dim status = If(statusObj Is Nothing OrElse IsDBNull(statusObj), "", statusObj.ToString().Trim().ToUpperInvariant())
        Dim liveCount = If(liveObj Is Nothing OrElse IsDBNull(liveObj), 0, Convert.ToInt32(liveObj))
        Dim backupCount = If(backupObj Is Nothing OrElse IsDBNull(backupObj), 0, Convert.ToInt32(backupObj))
        Return (status = "ARCHIVED") OrElse (status = "MISMATCH" AndAlso backupCount > liveCount)
    End Function

    Protected Function RestoreButtonText(liveObj As Object) As String
        Dim liveCount = If(liveObj Is Nothing OrElse IsDBNull(liveObj), 0, Convert.ToInt32(liveObj))
        If liveCount = 0 Then
            Return "<i class='fa fa-history'></i> Pulihkan ke Aktif"
        Else
            Return "<i class='fa fa-history'></i> Pulihkan Selisih"
        End If
    End Function

    Protected Function ManagerActionLabel(statusObj As Object, liveObj As Object, backupObj As Object) As String
        If IsBackupStaff() Then Return ""
        Dim status = If(statusObj Is Nothing OrElse IsDBNull(statusObj), "", statusObj.ToString().Trim().ToUpperInvariant())
        Dim liveCount = If(liveObj Is Nothing OrElse IsDBNull(liveObj), 0, Convert.ToInt32(liveObj))
        Dim backupCount = If(backupObj Is Nothing OrElse IsDBNull(backupObj), 0, Convert.ToInt32(backupObj))
        If status = "ARCHIVED" Then
            Return "<span class='text-info small'><i class='fa fa-archive'></i> Data Terarsip</span>"
        ElseIf status = "MISMATCH" Then
            If liveCount > backupCount Then
                Return "<span class='text-danger small'><i class='fa fa-exclamation-triangle'></i> Perlu Backup</span>"
            Else
                Return "<span class='text-danger small'><i class='fa fa-exclamation-triangle'></i> Perlu Pulihkan</span>"
            End If
        End If
        Return ""
    End Function
</script>

<div class="backup-page backup-page-monitoring">
    <div class="backup-page-header">
        <span class="backup-page-eyebrow"><i class="fa fa-history" aria-hidden="true"></i> Pemantauan &amp; Audit</span>
        <h1>Riwayat Proses</h1>
        <p>Pantau antrean pekerjaan yang sedang aktif secara langsung, telusuri log riwayat proses selesai, serta lakukan verifikasi dan rekonsiliasi data inventaris per Tahun Akademik.</p>
    </div>

    <asp:Literal ID="litHistoryMessage" runat="server" />

    <!-- SUBTABS NAVIGATION -->
    <ul class="nav nav-tabs backup-u-064" style="margin-bottom: 22px;" role="tablist">
        <li class="<%= If(CurrentSection = "active", "active", "") %>">
            <a href="<%= GetTabUrl("riwayat", "active") %>">
                <i class="fa fa-refresh <%= If(ActiveJobCount > 0, "fa-spin text-primary", "") %>"></i> Antrean Berjalan
                <% If ActiveJobCount > 0 Then %>
                <span class="badge" style="background-color: #A01626; color: #ffffff; margin-left: 6px; font-size: 11px; padding: 3px 7px;"><%= ActiveJobCount %></span>
                <% End If %>
            </a>
        </li>
        <li class="<%= If(CurrentSection = "history", "active", "") %>">
            <a href="<%= GetTabUrl("riwayat", "history") %>">
                <i class="fa fa-history"></i> Riwayat Proses Selesai
            </a>
        </li>
        <li class="<%= If(CurrentSection = "reconciliation", "active", "") %>">
            <a href="<%= GetTabUrl("riwayat", "reconciliation") %>">
                <i class="fa fa-balance-scale"></i> Rekonsiliasi per Periode
                <% If MismatchPeriodsCount > 0 Then %>
                <span class="badge" style="background-color: #ef4444; color: #ffffff; margin-left: 6px; font-size: 11px; padding: 3px 7px;"><%= MismatchPeriodsCount %> Selisih</span>
                <% End If %>
            </a>
        </li>
    </ul>

    <!-- PANE 1: ANTREAN BERJALAN -->
    <div id="pnlSectionActive" style='<%= If(CurrentSection = "active", "", "display:none;") %>'>
        <div class="panel history-card" id="panelActiveProcesses" role="region" aria-label="Daftar proses antrean aktif" aria-live="polite">
            <div class="panel-heading" style="display: flex; justify-content: space-between; align-items: center; padding: 12px 18px;">
                <div>
                    <i class="fa fa-refresh <%= If(ActiveJobCount > 0, "fa-spin text-primary", "") %>"></i> 
                    <strong>Antrean Proses Sedang Berjalan</strong>
                </div>
                <div>
                    <span class="label <%= If(ActiveJobCount > 0, "label-primary", "label-default") %>" style="font-size: 11px; padding: 5px 10px; border-radius: 4px;">
                        <i class="fa <%= If(ActiveJobCount > 0, "fa-circle text-success", "fa-check") %>"></i> <%= ActiveJobCount %> Antrean Aktif
                    </span>
                </div>
            </div>
            <div class="table-responsive">
                <asp:GridView ID="gvActiveDashboard" runat="server" AutoGenerateColumns="false" CssClass="table table-hover table-striped history-table" GridLines="None" EmptyDataText="Tidak ada proses antrean yang sedang berjalan saat ini.">
                    <Columns>
                        <asp:TemplateField HeaderText="Waktu & Operasi" HeaderStyle-Width="180px" HeaderStyle-CssClass="text-center" HeaderStyle-HorizontalAlign="Center" ItemStyle-CssClass="text-center" ItemStyle-HorizontalAlign="Center">
                            <ItemTemplate>
                                <div class="text-center">
                                    <span class='label <%# Eval("OperationBadgeClass") %>' style="font-size: 11px; padding: 4px 8px; display: inline-block; margin-bottom: 4px;">
                                        <i class='fa <%# GetOperationIcon(Eval("OperationType")) %>'></i> <%# Eval("OperationLabel") %>
                                    </span>
                                    <div class="text-muted small">
                                        <i class="fa fa-clock-o"></i> <%# Eval("CreatedAt", "{0:dd MMM yyyy HH:mm}") %>
                                    </div>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>
                        
                        <asp:TemplateField HeaderText="Status" HeaderStyle-Width="140px" HeaderStyle-CssClass="text-center" HeaderStyle-HorizontalAlign="Center" ItemStyle-CssClass="text-center" ItemStyle-HorizontalAlign="Center">
                            <ItemTemplate>
                                <div class="text-center">
                                    <span class='label <%# Eval("StatusBadgeClass") %>' style="font-size: 11px; padding: 4px 8px; display: inline-block;">
                                        <i class='fa <%# GetStatusIcon(Eval("Status")) %>'></i> <%# Eval("StatusLabel") %>
                                    </span>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Progress Mahasiswa" HeaderStyle-Width="300px">
                            <ItemTemplate>
                                <div style="min-width: 220px; padding: 2px 0;">
                                    <div class="progress" style="position: relative; margin-bottom: 5px; height: 20px; border-radius: 4px; background-color: #e9ecef; box-shadow: inset 0 1px 2px rgba(0,0,0,0.1); overflow: hidden;">
                                        <div class='progress-bar progress-bar-striped active <%# GetProgressBarClass(Eval("Status")) %>' 
                                             role="progressbar" 
                                             aria-valuenow='<%# Eval("ProgressPercent") %>' 
                                             aria-valuemin="0" 
                                             aria-valuemax="100" 
                                             aria-label='<%# "Progress " & Eval("OperationLabel") & ": " & Eval("ProgressPercent") & "%" %>' 
                                             style='width: <%# Math.Max(0, Convert.ToInt32(Eval("ProgressPercent"))) %>%; height: 100%; transition: width .4s ease;'>
                                        </div>
                                        <div style="position: absolute; top: 0; left: 0; width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; font-size: 11px; font-weight: bold; color: #ffffff; text-shadow: 0 1px 2px rgba(0,0,0,0.7), 0 0 1px rgba(0,0,0,0.9); pointer-events: none; z-index: 2;">
                                            <%# Eval("ProgressPercent") %>%
                                        </div>
                                    </div>
                                    <div style="display: flex; justify-content: space-between;" class="small text-muted">
                                        <span><i class='fa <%# If(Eval("OperationType").ToString().ToUpperInvariant() = "EXPORT", "fa-file-archive-o", "fa-users") %>'></i> <%# Eval("ProgressLabel") %></span>
                                        <span class="text-primary" style="font-weight: 600;"><%# Eval("ProgressPercent") %>%</span>
                                    </div>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Keterangan / Aktivitas">
                            <ItemTemplate>
                                <div style="font-size: 12px; color: #334155; line-height: 1.4;">
                                    <i class="fa fa-terminal text-muted"></i> 
                                    <%# Server.HtmlEncode(If(String.IsNullOrWhiteSpace(Eval("ProgressMessage").ToString()), "Menunggu pemrosesan oleh agent...", Eval("ProgressMessage").ToString())) %>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>
                    </Columns>
                </asp:GridView>
            </div>
        </div>
    </div>

    <!-- PANE 2: RIWAYAT PROSES SELESAI -->
    <div id="pnlSectionHistory" style='<%= If(CurrentSection = "history", "", "display:none;") %>'>
        <div class="panel panel-default history-filter-panel">
            <div class="panel-heading"><i class="fa fa-filter"></i> Filter Riwayat</div>
            <div class="panel-body history-filter-grid">
                <div class="history-filter-field"><label for="<%= ddlHistoryOperation.ClientID %>">Jenis operasi</label><asp:DropDownList ID="ddlHistoryOperation" runat="server" CssClass="form-control"><asp:ListItem Value="">Semua</asp:ListItem><asp:ListItem Value="BACKUP">Backup</asp:ListItem><asp:ListItem Value="RESTORE">Pemulihan</asp:ListItem><asp:ListItem Value="EXPORT">Ekspor</asp:ListItem></asp:DropDownList></div>
                <div class="history-filter-field"><label for="<%= ddlHistoryStatus.ClientID %>">Status</label><asp:DropDownList ID="ddlHistoryStatus" runat="server" CssClass="form-control"><asp:ListItem Value="">Semua</asp:ListItem><asp:ListItem Value="SUCCESS">Berhasil</asp:ListItem><asp:ListItem Value="FAILED">Gagal</asp:ListItem><asp:ListItem Value="CANCELLED">Dibatalkan</asp:ListItem></asp:DropDownList></div>
                <div class="history-filter-action"><asp:Button ID="btnApplyHistoryFilter" runat="server" Text="Terapkan Filter" CssClass="btn btn-primary" OnClick="btnApplyHistoryFilter_Click" /></div>
            </div>
        </div>
        <div class="panel history-card">
            <div class="panel-heading"><i class="fa fa-history"></i> Riwayat Proses Selesai</div>
            <div class="table-responsive">
                <asp:GridView ID="gvProcessHistory" runat="server" AutoGenerateColumns="false" AllowPaging="false" CssClass="table table-hover history-table" EmptyDataText="Belum ada riwayat proses selesai." GridLines="None">
                    <Columns>
                        <asp:TemplateField HeaderText="Dibuat" HeaderStyle-Width="115px" HeaderStyle-CssClass="text-center" HeaderStyle-HorizontalAlign="Center" ItemStyle-CssClass="text-center history-nowrap" ItemStyle-HorizontalAlign="Center">
                            <ItemTemplate>
                                <div class="text-center" style="white-space: nowrap;">
                                    <div style="font-weight: 600; color: #1e293b; font-size: 12px;"><%# Eval("CreatedAt", "{0:dd MMM yyyy}") %></div>
                                    <div class="text-muted" style="font-size: 11px; margin-top: 1px;"><i class="fa fa-clock-o"></i> <%# Eval("CreatedAt", "{0:HH:mm}") %></div>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Operasi" HeaderStyle-Width="220px">
                            <ItemTemplate>
                                <div style="display: flex; flex-direction: column; align-items: flex-start; gap: 3px;">
                                    <div><%# GetHistoryOperationBadge(Eval("OperationType")) %></div>
                                    <div style="font-weight: 600; color: #1e293b; font-size: 13px; margin-top: 1px;"><%# GetOperationCleanTarget(Eval("OperationLabel"), Eval("OperationType")) %></div>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Tabel" HeaderStyle-Width="180px">
                            <ItemTemplate>
                                <div style="display: flex; flex-wrap: wrap; gap: 3px;">
                                    <%# FormatHistoryTables(Eval("SelectedTables")) %>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Status" HeaderStyle-Width="110px" HeaderStyle-CssClass="text-center" HeaderStyle-HorizontalAlign="Center" ItemStyle-CssClass="text-center" ItemStyle-HorizontalAlign="Center">
                            <ItemTemplate>
                                <div class="text-center">
                                    <%# GetHistoryStatusBadge(Eval("Status"), Eval("ErrorMessage")) %>
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Diproses" HeaderStyle-Width="120px" HeaderStyle-CssClass="text-center" HeaderStyle-HorizontalAlign="Center" ItemStyle-CssClass="text-center history-nowrap" ItemStyle-HorizontalAlign="Center">
                            <ItemTemplate>
                                <%# FormatHistoryProgress(Eval("OperationType"), Eval("ProcessedStudents"), Eval("TotalStudents")) %>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Selesai" HeaderStyle-Width="115px" HeaderStyle-CssClass="text-center" HeaderStyle-HorizontalAlign="Center" ItemStyle-CssClass="text-center history-nowrap" ItemStyle-HorizontalAlign="Center">
                            <ItemTemplate>
                                <%# If(Eval("CompletedAt") IsNot Nothing AndAlso Not Convert.IsDBNull(Eval("CompletedAt")), _
                                    "<div class='text-center' style='white-space: nowrap;'><div style='font-weight: 600; color: #1e293b; font-size: 12px;'>" & String.Format("{0:dd MMM yyyy}", Eval("CompletedAt")) & "</div><div class='text-muted' style='font-size: 11px; margin-top: 1px;'><i class='fa fa-clock-o'></i> " & String.Format("{0:HH:mm}", Eval("CompletedAt")) & "</div></div>", _
                                    "<span class='text-muted'>-</span>") %>
                            </ItemTemplate>
                        </asp:TemplateField>

                        <asp:TemplateField HeaderText="Keterangan">
                            <ItemTemplate>
                                <%# FormatHistoryDetail(Eval("DetailLabel"), Eval("Status"), Eval("OperationType")) %>
                            </ItemTemplate>
                        </asp:TemplateField>
                    </Columns>
                </asp:GridView>
                <asp:Panel ID="pnlHistoryPager" runat="server" CssClass="panel-footer history-pager" Visible="false">
                    <asp:Button ID="btnHistoryFirst" runat="server" Text="«" CssClass="history-pager-button" CommandArgument="first" OnCommand="HistoryPage_Command" CausesValidation="false" ToolTip="Halaman pertama" aria-label="Halaman pertama" />
                    <asp:Button ID="btnHistoryPrevious" runat="server" Text="‹" CssClass="history-pager-button" CommandArgument="previous" OnCommand="HistoryPage_Command" CausesValidation="false" ToolTip="Halaman sebelumnya" aria-label="Halaman sebelumnya" />
                    <asp:Label ID="lblHistoryPage" runat="server" CssClass="history-pager-label" />
                    <asp:Button ID="btnHistoryNext" runat="server" Text="›" CssClass="history-pager-button" CommandArgument="next" OnCommand="HistoryPage_Command" CausesValidation="false" ToolTip="Halaman berikutnya" aria-label="Halaman berikutnya" />
                    <asp:Button ID="btnHistoryLast" runat="server" Text="»" CssClass="history-pager-button" CommandArgument="last" OnCommand="HistoryPage_Command" CausesValidation="false" ToolTip="Halaman terakhir" aria-label="Halaman terakhir" />
                </asp:Panel>
            </div>
        </div>
    </div>

    <!-- PANE 3: REKONSILIASI PER PERIODE -->
    <div id="pnlSectionReconciliation" style='<%= If(CurrentSection = "reconciliation", "", "display:none;") %>'>
        <div class="panel history-card">
            <div class="panel-heading" style="display: flex; justify-content: space-between; align-items: center; padding: 12px 18px;">
                <div style="display: flex; align-items: center; gap: 8px;">
                    <i class="fa fa-balance-scale text-primary" style="font-size: 16px;"></i>
                    <span class="font-bold" style="font-size: 14px; color: #1e293b;">Pusat Rekonsiliasi &amp; Sinkronisasi Data per Periode</span>
                </div>
                <div style="display: flex; gap: 8px; align-items: center; flex-wrap: wrap;">
                    <asp:LinkButton ID="btnSyncAllPeriods" runat="server" CssClass="btn btn-sm btn-warning" style="font-size: 12px; font-weight: 600;" OnClick="btnSyncAllPeriods_Click" OnClientClick="return confirmSyncAllPeriods(this);" Visible='<%# IsBackupStaff() %>' ToolTip="Sinkronkan ulang hanya periode pada database backup yang berstatus selisih terhadap data aktif">
                        <i class="fa fa-refresh"></i> <span>Sinkronkan Semua Selisih</span>
                    </asp:LinkButton>
                    <asp:LinkButton ID="btnCheckVerification" runat="server" CssClass="btn btn-sm btn-default" style="font-size: 12px; font-weight: 600;" OnClick="btnCheckVerification_Click" ToolTip="Periksa kesesuaian jumlah dan isi data seluruh periode">
                        <i class="fa fa-shield"></i> <span>Cek Verifikasi Sekarang</span>
                    </asp:LinkButton>
                </div>
            </div>
            <div style="padding: 10px 18px; background: #f8fafc; border-bottom: 1px solid #e2e8f0; font-size: 13px; color: #475569;">
                <i class="fa fa-info-circle text-primary"></i> Menampilkan perbandingan jumlah mahasiswa serta pemeriksaan kesesuaian isi data antara database aktif dan database backup per semester.
            </div>
            <% If LatestVerifyJob IsNot Nothing Then %>
                <%
                    Dim jStat As String = Convert.ToString(LatestVerifyJob("Status")).Trim().ToUpperInvariant()
                    Dim jTa As String = If(IsDBNull(LatestVerifyJob("TargetThAkdk")) OrElse String.IsNullOrWhiteSpace(Convert.ToString(LatestVerifyJob("TargetThAkdk"))), "Semua Periode", "TA " & Convert.ToString(LatestVerifyJob("TargetThAkdk")).Trim())
                    Dim jMsg As String = If(IsDBNull(LatestVerifyJob("ProgressMessage")), "", Convert.ToString(LatestVerifyJob("ProgressMessage")))
                    Dim jPct As Integer = ExtractVerifyProgressPercent(jStat, jMsg)
                    Dim jCleanMsg As String = CleanVerifyProgressMessage(jMsg)
                    Dim jErr As String = If(IsDBNull(LatestVerifyJob("ErrorMessage")), "", Convert.ToString(LatestVerifyJob("ErrorMessage")))
                    Dim jMatched As Integer = Convert.ToInt32(LatestVerifyJob("MatchedTables"))
                    Dim jMismatched As Integer = Convert.ToInt32(LatestVerifyJob("MismatchedTables"))
                    Dim jDiffRows As Integer = Convert.ToInt32(LatestVerifyJob("TotalDiffRows"))
                    Dim bannerModClass As String = If(jStat = "FAILED" OrElse jMismatched > 0, "verify-banner-failed", If(ContentVerifyActive, "verify-banner-active", "verify-banner-success"))
                %>
                <div id="panelVerifyStatusBanner" class="verify-banner <%= bannerModClass %>">
                    <div id="verifyBannerText" class="verify-banner-text">
                        <% If ContentVerifyActive Then %>
                            <i class="fa fa-spinner fa-spin" aria-hidden="true"></i>
                            <strong>Pemeriksaan Isi Data Berjalan (<%= Server.HtmlEncode(jTa) %>):</strong>
                            <%= Server.HtmlEncode(If(String.IsNullOrWhiteSpace(jCleanMsg), "Sedang memproses...", jCleanMsg)) %>
                            <div class="verify-progress-wrap">
                                <div class="progress verify-progress-track">
                                    <div id="verifyProgressBar" class="progress-bar progress-bar-striped active verify-progress-bar" role="progressbar" aria-valuenow="<%= jPct %>" aria-valuemin="0" aria-valuemax="100" style="width: <%= jPct %>%;"></div>
                                </div>
                                <span id="verifyProgressPct" class="verify-progress-pct"><%= jPct %>%</span>
                            </div>
                            <% If jStat = "WAITING" AndAlso LatestVerifyAgeSeconds >= 45 Then %>
                                <span class="verify-banner-stale"><i class="fa fa-exclamation-circle" aria-hidden="true"></i> Layanan backup belum memproses permintaan ini (&gt; 45 detik). Pastikan perangkat backup sedang menyala &amp; terhubung, atau klik Batalkan.</span>
                            <% End If %>
                        <% ElseIf jStat = "FAILED" Then %>
                            <i class="fa fa-times-circle" aria-hidden="true"></i>
                            <strong>Pemeriksaan Isi Data Gagal (<%= Server.HtmlEncode(jTa) %>):</strong>
                            <%= Server.HtmlEncode(jErr) %>
                        <% Else %>
                            <i class="fa <%= If(jMismatched > 0, "fa-exclamation-triangle", "fa-shield") %>" aria-hidden="true"></i>
                            <strong>Pemeriksaan Isi Data Terakhir (<%= Server.HtmlEncode(jTa) %>):</strong>
                            <%= jMatched %> tabel cocok, <%= jMismatched %> tabel selisih (<%= jDiffRows.ToString("N0") %> baris berbeda).
                            <% If Not IsDBNull(LatestVerifyJob("CompletedAt")) Then %>
                                <span class="verify-banner-meta">&bull; Selesai: <%= CDate(LatestVerifyJob("CompletedAt")).ToString("dd MMM yyyy HH:mm") %></span>
                            <% End If %>
                        <% End If %>
                    </div>
                    <% If ContentVerifyActive Then %>
                    <div id="verifyBannerActions" class="verify-banner-actions">
                        <asp:LinkButton ID="btnCancelVerification" runat="server" CssClass="btn btn-xs btn-danger" CausesValidation="false" OnClick="btnCancelVerification_Click" OnClientClick="return backupConfirm(this, 'Batalkan proses verifikasi isi yang sedang berjalan atau menunggu?', {title:'Konfirmasi Pembatalan',confirmText:'Ya, Batalkan',confirmColor:'#dc2626',icon:'warning'});" ToolTip="Batalkan antrean verifikasi isi yang sedang menunggu atau berjalan">
                            <i class="fa fa-ban" aria-hidden="true"></i> Batalkan
                        </asp:LinkButton>
                    </div>
                    <% End If %>
                </div>
            <% End If %>
            <asp:Button ID="btnRefreshReconciliation" runat="server" Text="Segarkan" CssClass="backup-hidden-postback" style="display:none;" CausesValidation="false" UseSubmitBehavior="false" OnClick="btnRefreshReconciliation_Click" />
            <div class="table-responsive">
                <asp:GridView ID="gvPeriodInventory" runat="server" AutoGenerateColumns="false" CssClass="table table-striped table-hover history-table" GridLines="None" EmptyDataText="Data inventaris per periode belum tersedia."
                    AllowPaging="true" PageSize="10"
                    OnPageIndexChanging="gvPeriodInventory_PageIndexChanging"
                    OnRowCommand="gvPeriodInventory_RowCommand"
                    PagerSettings-Mode="NumericFirstLast"
                    PagerSettings-FirstPageText="«"
                    PagerSettings-LastPageText="»"
                    PagerSettings-PageButtonCount="5"
                    PagerStyle-CssClass="customPager"
                    PagerStyle-HorizontalAlign="Left">
                    <Columns>
                        <asp:BoundField DataField="ThAkdk" HeaderText="Tahun Akademik" ItemStyle-Font-Bold="true" />
                        <asp:BoundField DataField="BackupStudents" HeaderText="Mahasiswa pada Backup" DataFormatString="{0:N0}" ItemStyle-HorizontalAlign="Right" HeaderStyle-CssClass="text-right" />
                        <asp:BoundField DataField="LiveStudentCount" HeaderText="Mahasiswa Data Aktif" DataFormatString="{0:N0}" ItemStyle-HorizontalAlign="Right" HeaderStyle-CssClass="text-right" />
                        <asp:TemplateField HeaderText="Verifikasi Isi Data" ItemStyle-HorizontalAlign="Center" HeaderStyle-CssClass="text-center">
                            <ItemTemplate>
                                <%# CombinedVerificationBadge(Eval("VerificationStatus"), Eval("ContentStatus"), Eval("ContentMismatchCount"), Eval("LiveStudentCount"), Eval("BackupStudents"), Eval("VerifiedAt"), Eval("ContentVerifiedAt")) %>
                            </ItemTemplate>
                        </asp:TemplateField>
                        <asp:BoundField DataField="UpdatedAt" HeaderText="Sinkronisasi Terakhir" DataFormatString="{0:dd MMM yyyy HH:mm:ss}" ItemStyle-HorizontalAlign="Center" HeaderStyle-CssClass="text-center" />
                        <asp:TemplateField HeaderText="Tindakan" ItemStyle-HorizontalAlign="Center" HeaderStyle-CssClass="text-center">
                            <ItemTemplate>
                                <div style="display: inline-flex; gap: 6px; flex-wrap: wrap; justify-content: center; align-items: center;">
                                    <asp:LinkButton ID="btnSyncPeriod" runat="server"
                                        CommandName="SyncPeriod"
                                        CommandArgument='<%# Eval("ThAkdk") %>'
                                        CssClass="btn btn-xs btn-warning"
                                        Visible='<%# CanSyncBackup(Eval("VerificationStatus"), Eval("LiveStudentCount"), Eval("BackupStudents"), Eval("ContentStatus")) %>'
                                        data-ta='<%# Eval("ThAkdk") %>'
                                        OnClientClick="return confirmSyncPeriod(this);"
                                        ToolTip="Salin ulang data aktif ke database backup untuk periode ini">
                                        <i class="fa fa-refresh"></i> Sinkronkan Backup
                                    </asp:LinkButton>
                                    <asp:LinkButton ID="btnRestorePeriod" runat="server"
                                        CommandName="RestorePeriod"
                                        CommandArgument='<%# Eval("ThAkdk") %>'
                                        CssClass="btn btn-xs btn-success"
                                        Visible='<%# CanRestorePeriod(Eval("VerificationStatus"), Eval("LiveStudentCount"), Eval("BackupStudents")) %>'
                                        data-ta='<%# Eval("ThAkdk") %>'
                                        data-students='<%# Eval("BackupStudents") %>'
                                        OnClientClick="return confirmRestorePeriod(this);"
                                        ToolTip="Pulihkan data mahasiswa dari Database Backup ke Database Aktif">
                                        <%# RestoreButtonText(Eval("LiveStudentCount")) %>
                                    </asp:LinkButton>
                                    <asp:LinkButton ID="btnInspectContent" runat="server"
                                        CommandName="InspectContent"
                                        CommandArgument='<%# Eval("ThAkdk") %>'
                                        CssClass='<%# If(Eval("ContentStatus").ToString() = "CONTENT_MISMATCH", "btn btn-xs btn-danger", "btn btn-xs btn-default") %>'
                                        Visible='<%# CanInspectContent(Eval("ContentStatus")) %>'
                                        ToolTip="Lihat rincian tabel dan daftar data yang berbeda">
                                        <i class="fa fa-search"></i> Rincian Isi
                                    </asp:LinkButton>
                                    <asp:LinkButton ID="btnVerifyContent" runat="server"
                                        CommandName="VerifyPeriodContent"
                                        CommandArgument='<%# Eval("ThAkdk") %>'
                                        CssClass="btn btn-xs btn-default"
                                        Visible='<%# CanVerifyPeriodContent(Eval("VerificationStatus"), Eval("ContentStatus")) %>'
                                        ToolTip="Periksa kesesuaian isi data khusus untuk periode ini">
                                        <i class="fa fa-shield"></i> Cek Isi
                                    </asp:LinkButton>
                                    <asp:Label ID="lblContentPending" runat="server"
                                        CssClass="text-muted small"
                                        Visible='<%# (Eval("VerificationStatus").ToString().Trim().ToUpperInvariant() = "VERIFIED" OrElse Eval("VerificationStatus").ToString().Trim().ToUpperInvariant() = "UNVERIFIED") AndAlso Eval("ContentStatus").ToString().Trim().ToUpperInvariant() = "UNVERIFIED" %>'>
                                        <i class="fa fa-clock-o"></i> Belum Dicek
                                    </asp:Label>
                                    <asp:Literal ID="litManagerStatus" runat="server"
                                        Text='<%# ManagerActionLabel(Eval("VerificationStatus"), Eval("LiveStudentCount"), Eval("BackupStudents")) %>' />
                                </div>
                            </ItemTemplate>
                        </asp:TemplateField>
                    </Columns>
                </asp:GridView>
            </div>
        </div>
    </div>
</div>

<!-- MODAL RINCIAN VERIFIKASI ISI DATA (SHA-256 & MERKLE DIFF) -->
<div class="modal fade" id="modalContentDiffDetails" tabindex="-1" role="dialog" aria-labelledby="modalContentDiffTitle">
    <div class="modal-dialog modal-lg" role="document" style="width: 92%; max-width: 1080px;">
        <div class="modal-content">
            <div class="modal-header" style="background: #f8fafc; border-bottom: 1px solid #e2e8f0;">
                <button type="button" class="close" data-dismiss="modal" aria-label="Close"><span aria-hidden="true">&times;</span></button>
                <h4 class="modal-title" id="modalContentDiffTitle">
                    <i class="fa fa-shield text-primary"></i> Rincian Pemeriksaan Isi Data &mdash; TA <%= Server.HtmlEncode(SelectedInspectTa) %>
                </h4>
            </div>
            <div class="modal-body" style="max-height: 75vh; overflow-y: auto;">
                <h5 style="font-weight: 700; color: #1e293b; margin-top: 0;">1. Ringkasan Pemeriksaan per Tabel</h5>
                <div class="table-responsive">
                    <table class="table table-bordered table-condensed table-striped" style="font-size: 12px;">
                        <thead>
                            <tr style="background: #f1f5f9;">
                                <th>Tabel</th>
                                <th class="text-right">Baris Aktif</th>
                                <th class="text-right">Baris Backup</th>
                                <th>Kode Pemeriksaan Aktif</th>
                                <th>Kode Pemeriksaan Backup</th>
                                <th class="text-center">Status</th>
                                <th class="text-right">Baris Selisih</th>
                            </tr>
                        </thead>
                        <tbody>
                            <% If InspectTableSummary IsNot Nothing AndAlso InspectTableSummary.Rows.Count > 0 Then %>
                                <% For Each tr As DataRow In InspectTableSummary.Rows %>
                                    <%
                                        Dim tStat As String = Convert.ToString(tr("Status")).Trim().ToUpperInvariant()
                                        Dim lDig As String = If(IsDBNull(tr("LiveDigest")), "-", Convert.ToString(tr("LiveDigest")).Trim())
                                        Dim bDig As String = If(IsDBNull(tr("BackupDigest")), "-", Convert.ToString(tr("BackupDigest")).Trim())
                                        Dim lDigShort As String = If(lDig.Length > 16, lDig.Substring(0, 16) & "...", lDig)
                                        Dim bDigShort As String = If(bDig.Length > 16, bDig.Substring(0, 16) & "...", bDig)
                                    %>
                                    <tr class="<%= If(tStat = "MISMATCH", "danger", "") %>">
                                        <td><code><%= Server.HtmlEncode(Convert.ToString(tr("TableName"))) %></code></td>
                                        <td class="text-right font-mono"><%= Convert.ToInt64(tr("LiveRowCount")).ToString("N0") %></td>
                                        <td class="text-right font-mono"><%= Convert.ToInt64(tr("BackupRowCount")).ToString("N0") %></td>
                                        <td><code title="<%= Server.HtmlEncode(lDig) %>"><%= Server.HtmlEncode(lDigShort) %></code></td>
                                        <td><code title="<%= Server.HtmlEncode(bDig) %>"><%= Server.HtmlEncode(bDigShort) %></code></td>
                                        <td class="text-center">
                                            <% If tStat = "MATCH" Then %>
                                                <span class="label label-success">Cocok</span>
                                            <% ElseIf tStat = "ARCHIVED" Then %>
                                                <span class="label label-info">Terarsip</span>
                                            <% Else %>
                                                <span class="label label-danger">Selisih</span>
                                            <% End If %>
                                        </td>
                                        <td class="text-right font-mono"><strong><%= Convert.ToInt32(tr("MismatchRowCount")).ToString("N0") %></strong></td>
                                    </tr>
                                <% Next %>
                            <% Else %>
                                <tr><td colspan="7" class="text-center text-muted">Belum ada ringkasan verifikasi isi untuk periode ini.</td></tr>
                            <% End If %>
                        </tbody>
                    </table>
                </div>

                <h5 style="font-weight: 700; color: #1e293b; margin-top: 16px;">2. Rincian Data yang Berbeda</h5>
                <div class="table-responsive">
                    <table class="table table-bordered table-condensed table-hover" style="font-size: 12px;">
                        <thead>
                            <tr style="background: #f1f5f9;">
                                <th style="width: 100px;">Tabel</th>
                                <th style="width: 95px;">NIM</th>
                                <th style="width: 190px;">Kunci Baris</th>
                                <th style="width: 130px;">Jenis Selisih</th>
                                <th>Perbandingan Nilai Kolom (Aktif vs Backup)</th>
                            </tr>
                        </thead>
                        <tbody>
                            <% If InspectDiffRows IsNot Nothing AndAlso InspectDiffRows.Rows.Count > 0 Then %>
                                <% For Each dr As DataRow In InspectDiffRows.Rows %>
                                    <tr>
                                        <td><code><%= Server.HtmlEncode(Convert.ToString(dr("TableName"))) %></code></td>
                                        <td class="font-mono"><strong><%= Server.HtmlEncode(Convert.ToString(dr("Nim1"))) %></strong></td>
                                        <td class="font-mono" style="word-break: break-all;"><%= Server.HtmlEncode(Convert.ToString(dr("RowKey"))) %></td>
                                        <td><%= DiffTypeBadge(dr("DiffType")) %></td>
                                        <td><%= FormatPreviewDiffHtml(dr("LivePreviewJson"), dr("BackupPreviewJson"), dr("DiffType")) %></td>
                                    </tr>
                                <% Next %>
                            <% Else %>
                                <tr><td colspan="5" class="text-center text-muted" style="padding: 18px;">Tidak ada perbedaan baris yang tercatat pada periode ini.</td></tr>
                            <% End If %>
                        </tbody>
                    </table>
                </div>
            </div>
            <div class="modal-footer">
                <button type="button" class="btn btn-default btn-sm" data-dismiss="modal">Tutup</button>
            </div>
        </div>
    </div>
</div>

<script type="text/javascript">
function confirmSyncPeriod(button) {
    var thAkdk = (button && button.getAttribute("data-ta")) || "";
    return backupConfirm(button, "Jalankan job sinkronisasi backup untuk Tahun Akademik " + thAkdk + "? Sistem akan membuat antrean backup data mahasiswa dari database aktif.", {
        title: "Konfirmasi Sinkronisasi TA " + thAkdk,
        confirmText: "Ya, Sinkronkan",
        confirmColor: "#f39c12",
        icon: "warning"
    });
}
function confirmSyncAllPeriods(button) {
    return backupConfirm(button, "Jalankan sinkronisasi backup untuk SEMUA periode yang sudah ada di database backup dan berstatus SELISIH? Hanya periode selisih pada backup yang akan disalin ulang dari database aktif.", {
        title: "Konfirmasi Sinkronisasi Periode Selisih",
        confirmText: "Ya, Sinkronkan Selisih",
        confirmColor: "#f39c12",
        icon: "warning"
    });
}
function confirmRestorePeriod(button) {
    var thAkdk = (button && button.getAttribute("data-ta")) || "";
    var students = (button && button.getAttribute("data-students")) || "";
    var studentInfo = students ? " (" + students + " mahasiswa pada backup)" : "";
    return backupConfirm(button, "Pulihkan data Tahun Akademik " + thAkdk + studentInfo + " dari Database Backup ke Database Aktif? Data yang sudah ada di database aktif tidak akan ditimpa.", {
        title: "Konfirmasi Pemulihan TA " + thAkdk,
        confirmText: "Ya, Pulihkan ke Aktif",
        confirmColor: "#00a65a",
        icon: "question"
    });
}

(function () {
    var activePanelId = "panelActiveProcesses";
    var fastPollInterval = 2500;
    var idlePollInterval = 5000;
    var isPolling = false;
    var hadActiveJobs = <%= If(ActiveJobCount > 0, "true", "false") %>;
    var currentSection = "<%= CurrentSection %>";
    var activeReturnSection = "<%= If(String.Equals(Convert.ToString(Session("BackupSyncReturnSection")), "reconciliation", StringComparison.Ordinal), "reconciliation", "history") %>";

    function pollActiveRiwayat() {
        if (isPolling) return;
        isPolling = true;

        var pollUrl = "<%= GetTabUrl("riwayat", "active", "ajax_poll=1") %>&t=" + Date.now();
        fetch(pollUrl, { credentials: "same-origin", cache: "no-store" })
            .then(function (res) {
                if (!res.ok) throw new Error("HTTP " + res.status);
                return res.text();
            })
            .then(function (html) {
                isPolling = false;
                var parser = new DOMParser();
                var doc = parser.parseFromString(html, "text/html");

                var newPanel = doc.getElementById(activePanelId);
                var curPanel = document.getElementById(activePanelId);

                if (newPanel && curPanel) {
                    if (curPanel.innerHTML !== newPanel.innerHTML) {
                        curPanel.innerHTML = newPanel.innerHTML;
                    }
                }

                var hasActiveBars = doc.querySelectorAll("#" + activePanelId + " .progress-bar").length > 0;
                if (hasActiveBars) {
                    hadActiveJobs = true;
                    setTimeout(pollActiveRiwayat, fastPollInterval);
                } else {
                    if (hadActiveJobs) {
                        setTimeout(function () {
                            if (activeReturnSection === "reconciliation") {
                                window.location.replace("<%= GetTabUrl("riwayat", "reconciliation", "sync_completed=1") %>");
                            } else {
                                window.location.replace("<%= GetTabUrl("riwayat", "history", "completed=1") %>");
                            }
                        }, 1200);
                    } else if (currentSection === "active") {
                        setTimeout(pollActiveRiwayat, idlePollInterval);
                    }
                }
            })
            .catch(function () {
                isPolling = false;
                if (currentSection === "active" || hadActiveJobs) {
                    setTimeout(pollActiveRiwayat, idlePollInterval);
                }
            });
    }

    if (currentSection === "active" || hadActiveJobs) {
        setTimeout(pollActiveRiwayat, hadActiveJobs ? fastPollInterval : idlePollInterval);
    }

    var shouldOpenDiffModal = <%= If(Not String.IsNullOrWhiteSpace(SelectedInspectTa), "true", "false") %>;
    if (shouldOpenDiffModal && window.jQuery && jQuery.fn.modal) {
        jQuery(function () { jQuery("#modalContentDiffDetails").modal("show"); });
    }

    var verifyActive = <%= If(ContentVerifyActive, "true", "false") %>;
    var verifyPollInterval = 3500;
    var isVerifyPolling = false;
    var lastVerifyId = "";
    var maxVerifyPct = 0;

    function renderVerifyBanner(data) {
        var banner = document.getElementById("panelVerifyStatusBanner");
        var textWrap = document.getElementById("verifyBannerText");
        var actionsWrap = document.getElementById("verifyBannerActions");
        if (!banner || !textWrap) return;

        var taLabel = data.targetThAkdk ? ("TA " + data.targetThAkdk) : "Semua Periode";
        var modClass = (data.status === "FAILED" || (data.mismatchedTables || 0) > 0)
            ? "verify-banner-failed"
            : (data.active ? "verify-banner-active" : "verify-banner-success");
        banner.className = "verify-banner " + modClass;

        while (textWrap.firstChild) {
            textWrap.removeChild(textWrap.firstChild);
        }

        var iconEl = document.createElement("i");
        iconEl.setAttribute("aria-hidden", "true");
        var titleEl = document.createElement("strong");

        if (data.active) {
            if (data.verificationId && data.verificationId !== lastVerifyId) {
                lastVerifyId = data.verificationId;
                maxVerifyPct = 0;
            }
            var rawPct = Math.max(0, Math.min(100, Number(data.progressPercent || 0)));
            maxVerifyPct = Math.max(maxVerifyPct, rawPct);
            var pct = maxVerifyPct;
            iconEl.className = "fa fa-spinner fa-spin";
            titleEl.textContent = " Pemeriksaan Isi Data Berjalan (" + taLabel + "): ";
            textWrap.appendChild(iconEl);
            textWrap.appendChild(titleEl);
            textWrap.appendChild(document.createTextNode(data.progressMessage || "Menunggu layanan backup..."));

            var progWrap = document.createElement("div");
            progWrap.className = "verify-progress-wrap";
            var progTrack = document.createElement("div");
            progTrack.className = "progress verify-progress-track";
            var progBar = document.createElement("div");
            progBar.id = "verifyProgressBar";
            progBar.className = "progress-bar progress-bar-striped active verify-progress-bar";
            progBar.setAttribute("role", "progressbar");
            progBar.setAttribute("aria-valuenow", String(pct));
            progBar.setAttribute("aria-valuemin", "0");
            progBar.setAttribute("aria-valuemax", "100");
            progBar.style.width = pct + "%";
            progTrack.appendChild(progBar);
            var progPct = document.createElement("span");
            progPct.id = "verifyProgressPct";
            progPct.className = "verify-progress-pct";
            progPct.textContent = pct + "%";
            progWrap.appendChild(progTrack);
            progWrap.appendChild(progPct);
            textWrap.appendChild(progWrap);

            if (data.status === "WAITING" && (data.ageSeconds || 0) >= 45) {
                var staleEl = document.createElement("span");
                staleEl.className = "verify-banner-stale";
                var warnIcon = document.createElement("i");
                warnIcon.className = "fa fa-exclamation-circle";
                warnIcon.setAttribute("aria-hidden", "true");
                staleEl.appendChild(warnIcon);
                staleEl.appendChild(document.createTextNode(" Layanan backup belum memproses permintaan ini (> 45 detik). Pastikan perangkat backup sedang menyala & terhubung, atau klik Batalkan."));
                textWrap.appendChild(staleEl);
            }
        } else {
            if (actionsWrap) {
                actionsWrap.classList.add("backup-hidden-postback");
            }
            if (data.status === "FAILED") {
                iconEl.className = "fa fa-times-circle";
                titleEl.textContent = " Pemeriksaan Isi Data Gagal (" + taLabel + "): ";
                textWrap.appendChild(iconEl);
                textWrap.appendChild(titleEl);
                textWrap.appendChild(document.createTextNode(data.errorMessage || "Pemeriksaan dihentikan."));
            } else {
                iconEl.className = (data.mismatchedTables || 0) > 0 ? "fa fa-exclamation-triangle" : "fa fa-shield";
                titleEl.textContent = " Pemeriksaan Isi Data Terakhir (" + taLabel + "): ";
                textWrap.appendChild(iconEl);
                textWrap.appendChild(titleEl);
                textWrap.appendChild(document.createTextNode((data.matchedTables || 0) + " tabel cocok, " + (data.mismatchedTables || 0) + " tabel selisih (" + Number(data.totalDiffRows || 0).toLocaleString() + " baris berbeda). "));
                if (data.completedAt) {
                    var metaEl = document.createElement("span");
                    metaEl.className = "verify-banner-meta";
                    metaEl.textContent = "\u2022 Selesai: " + data.completedAt;
                    textWrap.appendChild(metaEl);
                }
            }
        }
    }

    function pollContentVerification() {
        if (isVerifyPolling || !verifyActive || currentSection !== "reconciliation") return;
        isVerifyPolling = true;

        var statusUrl = "<%= GetTabUrl("riwayat", "reconciliation", "ajax_verify_status=1") %>&t=" + Date.now();
        fetch(statusUrl, { credentials: "same-origin", cache: "no-store" })
            .then(function (res) {
                if (!res.ok) throw new Error("HTTP " + res.status);
                return res.json();
            })
            .then(function (data) {
                isVerifyPolling = false;
                renderVerifyBanner(data);

                if (data && data.active) {
                    setTimeout(pollContentVerification, verifyPollInterval);
                } else {
                    verifyActive = false;
                    var modalEl = document.getElementById("modalContentDiffDetails");
                    var modalOpen = document.body.classList.contains("modal-open") || (modalEl && (modalEl.classList.contains("in") || modalEl.classList.contains("show")));
                    if (!modalOpen) {
                        var refreshBtn = document.getElementById("<%= btnRefreshReconciliation.ClientID %>");
                        if (refreshBtn) {
                            setTimeout(function () { refreshBtn.click(); }, 500);
                        }
                    }
                }
            })
            .catch(function () {
                isVerifyPolling = false;
                if (verifyActive && currentSection === "reconciliation") {
                    setTimeout(pollContentVerification, 5000);
                }
            });
    }

    if (currentSection === "reconciliation" && verifyActive) {
        setTimeout(pollContentVerification, verifyPollInterval);
    }
})();
</script>
