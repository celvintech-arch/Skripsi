<%-- 
=============================================================================================
DASHBOARD PEMANTAUAN & COCKPIT OPERASIONAL (statistik.ascx)
Menyajikan status kesehatan agen terdistribusi (liveness & heartbeat), kapasitas fisik basis
data aktif vs cadangan, perbandingan baris fisik per tabel, antrean proses berjalan secara
real-time via polling AJAX, serta pusat rekonsiliasi sinkronisasi per Tahun Akademik.
=============================================================================================
--%>
<!-- #INCLUDE file ="con_backup.ascx" -->
<%@ Import Namespace="System.Data" %>
<%@ Import Namespace="System.Data.SqlClient" %>
<%@ Import Namespace="System.Collections.Generic" %>
<%@ Import Namespace="System.Web.Script.Serialization" %>

<script runat="server">
    Protected IsStaffDashboard As Boolean = False
    Protected ActiveJobCount As Integer = 0
    Protected LiveBioVal As Long = 0, LiveRegVal As Long = 0, LiveKrsVal As Long = 0, LiveAbsVal As Long = 0
    Protected ArcBioVal As Long = 0, ArcRegVal As Long = 0, ArcKrsVal As Long = 0, ArcAbsVal As Long = 0
    Protected SizeLiveMb As Double = 0.0, SizeBackupMb As Double = 0.0
    Protected TotalPeriodsCount As Integer = 0, VerifiedPeriodsCount As Integer = 0, MismatchPeriodsCount As Integer = 0, UnverifiedPeriodsCount As Integer = 0
    Protected SyncRatePercent As Double = 100.0
    Protected InventoryTable As DataTable = Nothing
    Protected LatestContentDiffs As DataTable = Nothing
    Protected ContentMismatchTotalRows As Integer = 0
    Protected TotalLiveRows As Long = 0, TotalBackupRows As Long = 0
    Protected BackupCoveragePercent As Double = 0.0

    Public Class EarlyWarningItem
        Public Property Severity As String
        Public Property Title As String
        Public Property Description As String
        Public Property ActionText As String
        Public Property ActionUrl As String
        Public Property ModalTarget As String
        Public Property IconClass As String
    End Class

    Protected EarlyWarnings As New List(Of EarlyWarningItem)()
    Protected CriticalWarningCount As Integer = 0
    Protected WarningAlertCount As Integer = 0

    ' =========================================================================================
    ' FORMAT NOMOR RINGKAS (COMPACT NUMBER FORMAT)
    ' Format jutaan menjadi ringkas (misal: 11.6jt) sesuai arahan Kepala PUSDATIN
    ' =========================================================================================
    Protected Function FormatCompactNumber(val As Long) As String
        If val >= 1000000000L Then
            Return (CDbl(val) / 1000000000.0).ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) & "M"
        ElseIf val >= 1000000L Then
            Return (CDbl(val) / 1000000.0).ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) & "jt"
        ElseIf val >= 1000L Then
            Return (CDbl(val) / 1000.0).ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) & "rb"
        Else
            Return val.ToString("N0")
        End If
    End Function

    ' =========================================================================================
    ' SIKLUS HIDUP KONTROL: Page_Load
    ' Memeriksa izin akses (Staff atau Manager) dan memuat metrik observabilitas sistem.
    ' =========================================================================================
    Protected Sub Page_Load(ByVal sender As Object, ByVal e As EventArgs)
        RequireBackupReportAccess()
        IsStaffDashboard = IsBackupStaff()
        If Not IsPostBack Then
            ' 1. Muat status agen, konfigurasi jadwal, dan antrean proses aktif
            LoadMonitoringOverview()
            
            ' 2. Muat statistik kapasitas dan rekonsiliasi inventaris jika bukan request polling ringan
            If Request.QueryString("ajax_poll") <> "1" Then
                LoadDatabaseStats()
                LoadInventorySummary()
                LoadEarlyWarnings()
                CheckRedirectNotifications()
            End If
        Else
            ' Pada PostBack (paging/verifikasi), pastikan variabel statistik tetap terisi untuk render chart & drill-down
            If Request.QueryString("ajax_poll") <> "1" Then
                LoadDatabaseStats()
                LoadInventorySummary()
                LoadEarlyWarnings()
            End If
        End If
    End Sub

    Private Sub CheckRedirectNotifications()
        Dim refParam = Request.QueryString("ref")
        If String.IsNullOrWhiteSpace(refParam) Then Return
        Select Case refParam.Trim().ToLowerInvariant()
            Case "backup"
                litMonitoringMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Backup Berhasil Dimasukkan ke Antrean!</strong> Antrean proses backup sedang disiapkan dan diproses oleh agent. Pantau prosesnya di bawah.</div>"
            Case "restore"
                litMonitoringMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Pemulihan Berhasil Dimasukkan ke Antrean!</strong> Antrean proses pemulihan data sedang disiapkan dan diproses oleh agent. Pantau prosesnya di bawah.</div>"
            Case "export"
                litMonitoringMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Ekspor Database Berhasil Dimasukkan ke Antrean!</strong> Antrean pembuatan file .BAK sedang disiapkan dan diproses oleh agent. Pantau prosesnya di bawah.</div>"
            Case "sync"
                litMonitoringMessage.Text = "<div class='alert alert-success alert-dismissible'><button type='button' class='close' data-dismiss='alert' aria-label='Close'><span aria-hidden='true'>&times;</span></button><i class='fa fa-check-circle'></i> <strong>Job Sinkronisasi Backup Berhasil Dimasukkan ke Antrean!</strong> Antrean sinkronisasi sedang disiapkan dan diproses oleh agent. Pantau prosesnya di bawah.</div>"
        End Select
    End Sub

    Private Sub CheckAndTriggerScheduledBackup()
        Try
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand("SELECT TOP(1) IsEnabled,Frequency,ExecutionTime,CutoffThAkdk,NextRunAt,SelectedTables,UpdatedBy,ISNULL(SelectionMode,'UP_TO') SelectionMode FROM dbo.BackupJobConfiguration WHERE ConfigurationId=1", cn)
                    cn.Open()
                    Dim enabled As Boolean = False, frequency As String = "", cutoff As String = "", selectedTables As String = "tbio01,treg,tkrs06,t_absensi14", requestedBy As String = "Application", executionTime As TimeSpan, nextRun As Nullable(Of DateTime) = Nothing, selectionMode As String = "UP_TO"
                    Using rd = cmd.ExecuteReader()
                        If Not rd.Read() Then Return
                        enabled = Convert.ToBoolean(rd("IsEnabled"))
                        frequency = rd("Frequency").ToString().Trim()
                        executionTime = CType(rd("ExecutionTime"), TimeSpan)
                        cutoff = rd("CutoffThAkdk").ToString().Trim()
                        selectedTables = rd("SelectedTables").ToString().Trim()
                        requestedBy = rd("UpdatedBy").ToString().Trim()
                        selectionMode = rd("SelectionMode").ToString().Trim().ToUpperInvariant()
                        If Not rd.IsDBNull(rd.GetOrdinal("NextRunAt")) Then nextRun = CType(rd("NextRunAt"), DateTime)
                    End Using
                    If Not enabled OrElse Not nextRun.HasValue OrElse nextRun.Value > DateTime.Now Then Return
                    Using cmdCheck As New SqlCommand("SELECT COUNT(*) FROM dbo.BackupTransferJob WHERE OperationType='BACKUP' AND Status IN('WAITING','CLAIMED','TRANSFERRING')", cn)
                        If Convert.ToInt32(cmdCheck.ExecuteScalar()) > 0 Then Return
                    End Using
                    Using cmdJob As New SqlCommand("dbo.sp_CreateBackupTransferJob", cn)
                        cmdJob.CommandType = CommandType.StoredProcedure
                        cmdJob.Parameters.Add("@CutoffThAkdk", SqlDbType.Char, 5).Value = cutoff
                        cmdJob.Parameters.Add("@RequestedBy", SqlDbType.VarChar, 50).Value = requestedBy
                        cmdJob.Parameters.Add("@TriggerSource", SqlDbType.VarChar, 10).Value = "SCHEDULED"
                        cmdJob.Parameters.Add("@SelectionMode", SqlDbType.VarChar, 10).Value = selectionMode
                        cmdJob.Parameters.Add("@SelectedTables", SqlDbType.VarChar, 100).Value = selectedTables
                        cmdJob.CommandTimeout = 60
                        cmdJob.ExecuteNonQuery()
                    End Using
                    Using cmdSave As New SqlCommand("dbo.sp_SaveBackupJobConfiguration", cn)
                        cmdSave.CommandType = CommandType.StoredProcedure
                        cmdSave.Parameters.Add("@IsEnabled", SqlDbType.Bit).Value = True
                        cmdSave.Parameters.Add("@Frequency", SqlDbType.VarChar, 10).Value = frequency
                        cmdSave.Parameters.Add("@ExecutionTime", SqlDbType.Time).Value = executionTime
                        cmdSave.Parameters.Add("@CutoffThAkdk", SqlDbType.Char, 5).Value = cutoff
                        cmdSave.Parameters.Add("@AdminUser", SqlDbType.VarChar, 50).Value = requestedBy
                        cmdSave.Parameters.Add("@SelectedTables", SqlDbType.VarChar, 100).Value = selectedTables
                        cmdSave.Parameters.Add("@SelectionMode", SqlDbType.VarChar, 10).Value = selectionMode
                        cmdSave.ExecuteNonQuery()
                    End Using
                End Using
            End Using
        Catch ex As Exception
            System.Diagnostics.Trace.TraceWarning("Scheduled backup check: {0}", ex.Message)
        End Try
    End Sub

    Private Sub LoadMonitoringOverview()
        Try
            CheckAndTriggerScheduledBackup()
            Dim serviceState=ReadBackupServiceState()
            litServiceStatus.Text="<span class='monitor-status monitor-status-" & serviceState.CssClass & "'><i class='fa " & If(serviceState.IsReady,"fa-check-circle","fa-exclamation-circle") & "'></i>" & Server.HtmlEncode(serviceState.StatusText) & "</span>"
            litAgentName.Text=Server.HtmlEncode(serviceState.AgentName)
            litLastHeartbeat.Text=If(serviceState.LastSeenAt.HasValue,serviceState.LastSeenAt.Value.ToString("dd MMM yyyy HH:mm:ss"),"Belum pernah terhubung")
            pnlAgentMessage.Visible=False
            litAgentMessage.Text=If(serviceState.IsReady,"",Server.HtmlEncode(serviceState.LastMessage))

            Dim ds As New DataSet()
            Dim sql="SELECT TOP(1) IsEnabled,Frequency,CutoffThAkdk,NextRunAt,ISNULL(SelectionMode,'UP_TO') SelectionMode FROM dbo.BackupJobConfiguration WHERE ConfigurationId=1;" & _
                "SELECT TOP(5) JobId,OperationType,Status,ProcessedStudents,TotalStudents,CreatedAt,ProgressMessage FROM dbo.BackupTransferJob WHERE Status IN('WAITING','CLAIMED','TRANSFERRING') ORDER BY CreatedAt;"
            Using cn As New SqlConnection(connstringLive),ad As New SqlDataAdapter(sql,cn)
                ad.Fill(ds)
            End Using

            If ds.Tables.Count>0 AndAlso ds.Tables(0).Rows.Count>0 Then
                Dim config=ds.Tables(0).Rows(0),enabled=Convert.ToBoolean(config("IsEnabled"))
                litAutomaticStatus.Text="<span class='monitor-status monitor-status-" & If(enabled,"success","neutral") & "'>" & If(enabled,"ON","OFF") & "</span>"
                litAutomaticFrequency.Text=FrequencyText(config("Frequency").ToString())
                Dim scopeMode = If(config.Table.Columns.Contains("SelectionMode") AndAlso Not config.IsNull("SelectionMode"), config("SelectionMode").ToString().Trim().ToUpperInvariant(), "UP_TO")
                Dim cutoffStr = Server.HtmlEncode(config("CutoffThAkdk").ToString().Trim())
                litAutomaticScope.Text = If(scopeMode = "SINGLE", "Hanya TA " & cutoffStr, "TA " & cutoffStr & " dan sebelumnya")
                litNextSchedule.Text=If(enabled AndAlso Not config.IsNull("NextRunAt"),Convert.ToDateTime(config("NextRunAt")).ToString("dd MMM yyyy HH:mm"),"Belum dijadwalkan")
            Else
                litAutomaticStatus.Text="<span class='monitor-status monitor-status-neutral'>Belum dikonfigurasi</span>"
                litAutomaticFrequency.Text="-":litAutomaticScope.Text="-":litNextSchedule.Text="-"
            End If

            Dim active As DataTable = If(ds.Tables.Count > 1, ds.Tables(1), New DataTable())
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
                    If op = "EXPORT" Then
                        row("ProgressLabel") = "Ekspor database .BAK"
                    Else
                        row("ProgressLabel") = processed.ToString("N0") & " dari " & If(total > 0, total.ToString("N0"), "-") & " mhs"
                    End If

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
            litActiveProcessCount.Text = ActiveJobCount.ToString("N0")
            litDashboardRefresh.Text = ""
        Catch ex As Exception
            litMonitoringMessage.Text="<div class='alert alert-warning'><strong>Ringkasan pemantauan belum dapat dimuat.</strong> " & Server.HtmlEncode(BackupErrorMessage(ex)) & "</div>"
            litServiceStatus.Text="<span class='monitor-status monitor-status-danger'>Belum siap</span>"
            litAgentName.Text="-":litLastHeartbeat.Text="-":litAgentMessage.Text="Status belum tersedia.":pnlAgentMessage.Visible=False
            litAutomaticStatus.Text="<span class='monitor-status monitor-status-neutral'>-</span>":litAutomaticFrequency.Text="-":litAutomaticScope.Text="-":litNextSchedule.Text="-"
            litActiveProcessCount.Text="0"
            litDashboardRefresh.Text=""
        End Try
    End Sub

    Private Function FrequencyText(value As String) As String
        Select Case value.Trim().ToUpperInvariant()
            Case "DAILY":Return "Harian"
            Case "MONTHLY":Return "Bulanan"
            Case "SEMESTER":Return "Setiap semester"
            Case Else:Return If(String.IsNullOrWhiteSpace(value),"-",value)
        End Select
    End Function



    Private Function JobStatusText(value As String) As String
        Select Case value.Trim().ToUpperInvariant()
            Case "WAITING":Return "Menunggu"
            Case "CLAIMED","TRANSFERRING":Return "Diproses"
            Case "SUCCESS":Return "Berhasil"
            Case "FAILED":Return "Gagal/Dibatalkan"
            Case Else:Return value
        End Select
    End Function

    Private Function GetOperationIcon(ByVal val As Object) As String
        If val Is Nothing Then Return "fa-tasks"
        Select Case val.ToString().Trim().ToUpperInvariant()
            Case "BACKUP": Return "fa-arrow-circle-down"
            Case "RESTORE": Return "fa-arrow-circle-up"
            Case "EXPORT": Return "fa-file-archive-o"
            Case Else: Return "fa-tasks"
        End Select
    End Function

    Private Function GetStatusIcon(ByVal val As Object) As String
        If val Is Nothing Then Return "fa-info-circle"
        Select Case val.ToString().Trim().ToUpperInvariant()
            Case "TRANSFERRING": Return "fa-refresh fa-spin"
            Case "CLAIMED": Return "fa-cog fa-spin"
            Case "WAITING": Return "fa-hourglass-half"
            Case Else: Return "fa-info-circle"
        End Select
    End Function

    Private Function GetProgressBarClass(ByVal val As Object) As String
        If val Is Nothing Then Return "progress-bar-info"
        Select Case val.ToString().Trim().ToUpperInvariant()
            Case "TRANSFERRING": Return "progress-bar-success"
            Case "CLAIMED": Return "progress-bar-info"
            Case "WAITING": Return "progress-bar-warning"
            Case Else: Return "progress-bar-primary"
        End Select
    End Function

    Private Sub LoadDatabaseStats()
        Try
            ' Statistik fisik memakai metadata partisi, tanpa scan seluruh tabel pada setiap polling.
            Dim qryStat As String = ";WITH PhysicalRows AS (" & _
                "SELECT o.name,SUM(CONVERT(bigint,p.rows)) [RowCount] FROM sys.partitions p " & _
                "JOIN sys.objects o ON o.object_id=p.object_id WHERE o.schema_id=SCHEMA_ID('dbo') " & _
                "AND o.type='U' AND p.index_id IN(0,1) AND o.name IN('tbio01','treg','tkrs06','t_absensi14') GROUP BY o.name) SELECT " & _
                "COALESCE((SELECT [RowCount] FROM PhysicalRows WHERE name='tbio01'),0) AS LiveBio, " & _
                "COALESCE((SELECT [RowCount] FROM PhysicalRows WHERE name='treg'),0) AS LiveReg, " & _
                "COALESCE((SELECT [RowCount] FROM PhysicalRows WHERE name='tkrs06'),0) AS LiveKrs, " & _
                "COALESCE((SELECT [RowCount] FROM PhysicalRows WHERE name='t_absensi14'),0) AS LiveAbs, " & _
                "(SELECT SUM(size * 8.0 / 1024.0) FROM sys.database_files WHERE type=0) AS SizeLive, " & _
                "(SELECT TOP(1) LastMessage FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1) AS BackupStatsJson"
            Dim stats As New DataTable()
            Using adapter As New SqlDataAdapter(qryStat,connstringLive)
                adapter.Fill(stats)
            End Using
            Dim r As DataRow=stats.Rows(0)
            Dim liveBio As Long=CLng(r("LiveBio")), liveReg As Long=CLng(r("LiveReg")), liveKrs As Long=CLng(r("LiveKrs")), liveAbs As Long=CLng(r("LiveAbs"))
            Dim sizeLive As Double=If(IsDBNull(r("SizeLive")),0.0,CDbl(r("SizeLive")))
            Dim backupStats=ParseBackupStats(If(IsDBNull(r("BackupStatsJson")),"",r("BackupStatsJson").ToString()))
            Dim arcBio As Long=StatLong(backupStats,"bioRows"),arcReg As Long=StatLong(backupStats,"regRows"),arcKrs As Long=StatLong(backupStats,"krsRows"),arcAbs As Long=StatLong(backupStats,"absRows")
            Dim backupSize As Double=StatDouble(backupStats,"sizeMb")
            Dim hasBackupStats As Boolean=backupStats IsNot Nothing AndAlso backupStats.ContainsKey("bioRows")
            Dim hasBackupSize As Boolean = hasBackupStats AndAlso backupSize >= 0
            litSizeLive.Text = FormatSizeSuffix(sizeLive)
            litSizeBackup.Text = If(hasBackupSize, FormatSizeSuffix(backupSize), "")
            litSizeTotal.Text = If(hasBackupSize, FormatSizeSuffix(sizeLive + backupSize), "")
            litLiveBio.Text=String.Format("{0:N0}",liveBio):litLiveReg.Text=String.Format("{0:N0}",liveReg):litLiveKrs.Text=String.Format("{0:N0}",liveKrs):litLiveAbs.Text=String.Format("{0:N0}",liveAbs)
            litArcBio.Text=If(hasBackupStats,String.Format("{0:N0}",arcBio),"-"):litArcReg.Text=If(hasBackupStats,String.Format("{0:N0}",arcReg),"-"):litArcKrs.Text=If(hasBackupStats,String.Format("{0:N0}",arcKrs),"-"):litArcAbs.Text=If(hasBackupStats,String.Format("{0:N0}",arcAbs),"-")
            litTotalBio.Text=If(hasBackupStats,String.Format("{0:N0}",liveBio+arcBio),"-"):litTotalReg.Text=If(hasBackupStats,String.Format("{0:N0}",liveReg+arcReg),"-"):litTotalKrs.Text=If(hasBackupStats,String.Format("{0:N0}",liveKrs+arcKrs),"-"):litTotalAbs.Text=If(hasBackupStats,String.Format("{0:N0}",liveAbs+arcAbs),"-")
            Dim totalLive As Long=liveBio+liveReg+liveKrs+liveAbs
            Dim totalBackup As Long=arcBio+arcReg+arcKrs+arcAbs
            litLiveCount.Text=String.Format("{0:N0}",totalLive)
            litBackupCount.Text=If(hasBackupStats,String.Format("{0:N0}",totalBackup),"-")
            litTotalCount.Text=If(hasBackupStats,String.Format("{0:N0}",totalLive+totalBackup),"-")

            ' Simpan nilai statistik fisik ke properti Protected untuk rendering visual Chart.js
            LiveBioVal = liveBio
            LiveRegVal = liveReg
            LiveKrsVal = liveKrs
            LiveAbsVal = liveAbs
            ArcBioVal = arcBio
            ArcRegVal = arcReg
            ArcKrsVal = arcKrs
            ArcAbsVal = arcAbs
            SizeLiveMb = sizeLive
            SizeBackupMb = If(hasBackupSize, backupSize, 0.0)

            TotalLiveRows = totalLive
            TotalBackupRows = totalBackup
            If TotalLiveRows > 0 Then
                BackupCoveragePercent = Math.Round((CDbl(TotalBackupRows) / CDbl(TotalLiveRows)) * 100.0, 1)
            Else
                BackupCoveragePercent = 0.0
            End If
        Catch ex As Exception
            System.Diagnostics.Trace.TraceError("Backup Data dashboard statistics: {0}",ex)
            TotalLiveRows = 0: TotalBackupRows = 0: BackupCoveragePercent = 0.0
            litSizeLive.Text="":litSizeBackup.Text="":litSizeTotal.Text=""
            litLiveBio.Text="-":litLiveReg.Text="-":litLiveKrs.Text="-":litLiveAbs.Text="-"
            litArcBio.Text="-":litArcReg.Text="-":litArcKrs.Text="-":litArcAbs.Text="-"
            litTotalBio.Text="-":litTotalReg.Text="-":litTotalKrs.Text="-":litTotalAbs.Text="-"
            litLiveCount.Text="-":litBackupCount.Text="-":litTotalCount.Text="-"
            litMonitoringMessage.Text &= "<div class='alert alert-warning'>Statistik database belum dapat dimuat. Silakan muat ulang halaman.</div>"
        End Try
    End Sub

    Private Function ParseBackupStats(value As String) As Dictionary(Of String,Object)
        If String.IsNullOrWhiteSpace(value) OrElse Not value.TrimStart().StartsWith("{") Then Return Nothing
        Try
            Return New JavaScriptSerializer().Deserialize(Of Dictionary(Of String,Object))(value)
        Catch
            Return Nothing
        End Try
    End Function

    Private Function StatLong(stats As Dictionary(Of String,Object),key As String) As Long
        If stats Is Nothing OrElse Not stats.ContainsKey(key) OrElse stats(key) Is Nothing Then Return 0
        Dim result As Long=0:Long.TryParse(stats(key).ToString(),result):Return result
    End Function

    Private Function StatDouble(stats As Dictionary(Of String,Object),key As String) As Double
        If stats Is Nothing OrElse Not stats.ContainsKey(key) OrElse stats(key) Is Nothing Then Return -1
        Try:Return Convert.ToDouble(stats(key),System.Globalization.CultureInfo.InvariantCulture):Catch:Return -1:End Try
    End Function

    Private Function FormatDatabaseSize(sizeMb As Double) As String
        If sizeMb < 0 Then Return "-"
        If sizeMb >= 1000.0 Then
            Return String.Format("{0:N2} GB", sizeMb / 1024.0)
        Else
            Return String.Format("{0:N1} MB", sizeMb)
        End If
    End Function

    Private Function FormatSizeSuffix(sizeMb As Double) As String
        Dim formatted As String = FormatDatabaseSize(sizeMb)
        If String.IsNullOrEmpty(formatted) OrElse formatted = "-" Then Return ""
        Return " <span style='font-weight: 600; font-size: 12px;'>(" & formatted & ")</span>"
    End Function

    Private Function GetInventorySummary() As DataTable
        Return GetInventorySummaryData()
    End Function

    Private Sub LoadInventorySummary()
        InventoryTable = GetInventorySummary()
        If InventoryTable Is Nothing Then InventoryTable = New DataTable()
        
        ' Hitung ringkasan integritas untuk indikator KPI dan grafik donat
        TotalPeriodsCount = InventoryTable.Rows.Count
        VerifiedPeriodsCount = 0
        MismatchPeriodsCount = 0
        UnverifiedPeriodsCount = 0
        ContentMismatchTotalRows = 0
        For Each row As DataRow In InventoryTable.Rows
            Dim vStatus As String = If(IsDBNull(row("VerificationStatus")), "UNVERIFIED", row("VerificationStatus").ToString().Trim().ToUpperInvariant())
            Dim cStatus As String = If(InventoryTable.Columns.Contains("ContentStatus") AndAlso Not IsDBNull(row("ContentStatus")), row("ContentStatus").ToString().Trim().ToUpperInvariant(), "UNVERIFIED")
            Dim cDiff As Integer = If(InventoryTable.Columns.Contains("ContentMismatchCount") AndAlso Not IsDBNull(row("ContentMismatchCount")), Convert.ToInt32(row("ContentMismatchCount")), 0)
            ContentMismatchTotalRows += cDiff
            If vStatus = "MISMATCH" OrElse cStatus = "CONTENT_MISMATCH" Then
                MismatchPeriodsCount += 1
            ElseIf vStatus = "VERIFIED" OrElse vStatus = "ARCHIVED" Then
                VerifiedPeriodsCount += 1
            Else
                UnverifiedPeriodsCount += 1
            End If
        Next
        LatestContentDiffs = GetContentVerificationDiffRows("", 50)
        If TotalPeriodsCount > 0 Then
            SyncRatePercent = Math.Round((CDbl(VerifiedPeriodsCount) / CDbl(TotalPeriodsCount)) * 100.0, 1)
        Else
            SyncRatePercent = 100.0
        End If
    End Sub

    ' =========================================================================================
    ' EARLY WARNING SYSTEM (EWS)
    ' Mengevaluasi 6 indikator risiko operasional secara proaktif (Monitor -> Analyze -> Detail).
    ' =========================================================================================
    Private Sub LoadEarlyWarnings()
        EarlyWarnings.Clear()
        CriticalWarningCount = 0
        WarningAlertCount = 0

        Try
            ' 1. Cek Kesiapan & Heartbeat Agen Backup (Critical)
            Dim serviceState = ReadBackupServiceState()
            If Not serviceState.IsReady Then
                EarlyWarnings.Add(New EarlyWarningItem() With {
                    .Severity = "critical",
                    .IconClass = "fa-plug",
                    .Title = "Agen Backup Offline / Belum Siap",
                    .Description = If(String.IsNullOrWhiteSpace(serviceState.Description), "Layanan agen backup belum terhubung.", serviceState.Description),
                    .ActionText = If(IsStaffDashboard, "Cek Antrean", ""),
                    .ActionUrl = If(IsStaffDashboard, GetTabUrl("riwayat", "active"), "")
                })
            End If

            Using cn As New SqlConnection(connstringLive)
                cn.Open()

                ' 2. Cek Antrean Pekerjaan Macet > 15 Menit (Critical)
                Dim sqlStuck As String = "SELECT TOP(1) JobId, OperationType, CreatedAt FROM dbo.BackupTransferJob WHERE Status IN ('WAITING','CLAIMED','TRANSFERRING') AND CreatedAt < DATEADD(MINUTE, -15, GETDATE()) ORDER BY CreatedAt ASC"
                Using cmd As New SqlCommand(sqlStuck, cn)
                    Using rd = cmd.ExecuteReader()
                        If rd.Read() Then
                            Dim stuckId As Integer = Convert.ToInt32(rd("JobId"))
                            Dim stuckOp As String = OperationText(rd("OperationType").ToString())
                            Dim stuckSince As DateTime = Convert.ToDateTime(rd("CreatedAt"))
                            EarlyWarnings.Add(New EarlyWarningItem() With {
                                .Severity = "critical",
                                .IconClass = "fa-hourglass-end",
                                .Title = "Antrean Proses Terindikasi Macet",
                                .Description = String.Format("Job #{0} ({1}) tertahan sejak {2:dd MMM HH:mm} (lebih dari 15 menit).", stuckId, stuckOp, stuckSince),
                                .ActionText = If(IsStaffDashboard, "Kelola Antrean", ""),
                                .ActionUrl = If(IsStaffDashboard, GetTabUrl("riwayat", "active"), "")
                            })
                        End If
                    End Using
                End Using

                ' 3. Cek Kegagalan Backup Terakhir dalam 24 Jam (Critical)
                Dim sqlLastBackup As String = "SELECT TOP(1) JobId, Status, FinishedAt FROM dbo.BackupTransferJob WHERE OperationType='BACKUP' AND Status IN ('SUCCESS','FAILED') AND FinishedAt >= DATEADD(HOUR, -24, GETDATE()) ORDER BY FinishedAt DESC"
                Using cmd As New SqlCommand(sqlLastBackup, cn)
                    Using rd = cmd.ExecuteReader()
                        If rd.Read() AndAlso rd("Status").ToString().Trim().ToUpperInvariant() = "FAILED" Then
                            Dim failId As Integer = Convert.ToInt32(rd("JobId"))
                            Dim failAt As DateTime = Convert.ToDateTime(rd("FinishedAt"))
                            EarlyWarnings.Add(New EarlyWarningItem() With {
                                .Severity = "critical",
                                .IconClass = "fa-times-circle",
                                .Title = "Proses Backup Terakhir Gagal",
                                .Description = String.Format("Job backup #{0} gagal diselesaikan pada {1:dd MMM yyyy HH:mm}.", failId, failAt),
                                .ActionText = If(IsStaffDashboard, "Lihat Log", ""),
                                .ActionUrl = If(IsStaffDashboard, GetTabUrl("riwayat", "history"), "")
                            })
                        End If
                    End Using
                End Using

                ' 4. Cek Status Jadwal Backup Otomatis (Warning)
                Dim sqlSched As String = "SELECT TOP(1) IsEnabled, NextRunAt FROM dbo.BackupJobConfiguration WHERE ConfigurationId=1"
                Using cmd As New SqlCommand(sqlSched, cn)
                    Using rd = cmd.ExecuteReader()
                        Dim isEnabled As Boolean = False
                        Dim nextRun As Nullable(Of DateTime) = Nothing
                        If rd.Read() Then
                            isEnabled = Convert.ToBoolean(rd("IsEnabled"))
                            If Not rd.IsDBNull(rd.GetOrdinal("NextRunAt")) Then nextRun = Convert.ToDateTime(rd("NextRunAt"))
                        End If
                        If Not isEnabled Then
                            EarlyWarnings.Add(New EarlyWarningItem() With {
                                .Severity = "warning",
                                .IconClass = "fa-calendar-times-o",
                                .Title = "Jadwal Backup Otomatis Nonaktif (OFF)",
                                .Description = "Pencadangan berkala belum diaktifkan. Data baru tidak disalin secara otomatis.",
                                .ActionText = If(IsStaffDashboard, "Atur Jadwal", ""),
                                .ActionUrl = If(IsStaffDashboard, GetTabUrl("backup", "auto"), "")
                            })
                        ElseIf nextRun.HasValue AndAlso nextRun.Value < DateTime.Now.AddMinutes(-30) Then
                            EarlyWarnings.Add(New EarlyWarningItem() With {
                                .Severity = "warning",
                                .IconClass = "fa-clock-o",
                                .Title = "Jadwal Backup Otomatis Terlewat",
                                .Description = String.Format("Jadwal eksekusi ({0:dd MMM HH:mm}) sudah terlewat dan menunggu pemicu.", nextRun.Value),
                                .ActionText = If(IsStaffDashboard, "Periksa Jadwal", ""),
                                .ActionUrl = If(IsStaffDashboard, GetTabUrl("backup", "auto"), "")
                            })
                        End If
                    End Using
                End Using

                ' 5. Cek Selisih Integritas Data per Periode (Warning)
                If MismatchPeriodsCount > 0 Then
                    EarlyWarnings.Add(New EarlyWarningItem() With {
                        .Severity = "warning",
                        .IconClass = "fa-shield",
                        .Title = String.Format("{0} Periode Akademik Memiliki Selisih Data", MismatchPeriodsCount),
                        .Description = "Terdapat perbedaan jumlah mahasiswa atau isi baris data (SHA-256) antara Database Aktif dan Database Cadangan.",
                        .ActionText = "Lihat Rincian",
                        .ModalTarget = "#modalIntegrityDrilldown"
                    })
                End If

                ' 6. Cek Pembaruan Arsip Fisik .BAK > 7 Hari (Warning)
                Dim sqlExport As String = "SELECT MAX(FinishedAt) FROM dbo.BackupTransferJob WHERE OperationType='EXPORT' AND Status='SUCCESS'"
                Using cmd As New SqlCommand(sqlExport, cn)
                    Dim objLastExport = cmd.ExecuteScalar()
                    If objLastExport Is Nothing OrElse IsDBNull(objLastExport) Then
                        EarlyWarnings.Add(New EarlyWarningItem() With {
                            .Severity = "warning",
                            .IconClass = "fa-file-archive-o",
                            .Title = "Belum Ada Arsip Berkas .BAK",
                            .Description = "Belum tercatat ekspor file .BAK yang berhasil sebagai cadangan arsip fisik.",
                            .ActionText = If(IsStaffDashboard, "Ekspor .BAK", ""),
                            .ActionUrl = If(IsStaffDashboard, GetTabUrl("ekspor"), "")
                        })
                    ElseIf Convert.ToDateTime(objLastExport) < DateTime.Now.AddDays(-7) Then
                        Dim lastExp As DateTime = Convert.ToDateTime(objLastExport)
                        EarlyWarnings.Add(New EarlyWarningItem() With {
                            .Severity = "warning",
                            .IconClass = "fa-file-archive-o",
                            .Title = "Arsip Berkas .BAK Belum Diperbarui (> 7 Hari)",
                            .Description = String.Format("Ekspor file .BAK terakhir berhasil pada {0:dd MMM yyyy}.", lastExp),
                            .ActionText = If(IsStaffDashboard, "Ekspor .BAK", ""),
                            .ActionUrl = If(IsStaffDashboard, GetTabUrl("ekspor"), "")
                        })
                    End If
                End Using
            End Using

            For Each item As EarlyWarningItem In EarlyWarnings
                If item.Severity = "critical" Then
                    CriticalWarningCount += 1
                Else
                    WarningAlertCount += 1
                End If
            Next
        Catch ex As Exception
            System.Diagnostics.Trace.TraceWarning("LoadEarlyWarnings error: {0}", ex.Message)
        End Try
    End Sub

    Protected Function GetActionBannerHtml() As String
        Return ""
    End Function
</script>

<div class="backup-page backup-page-monitoring dashboard-single-screen">
    <!-- DASHBOARD TOP HEADER & QUICK TOOLBAR -->
    <div class="dashboard-header-compact">
        <div class="dashboard-title-area">
            <span class="backup-page-eyebrow">Pusat Kendali Eksekutif</span>
            <h1 class="dashboard-title">Dashboard Backup Data</h1>
        </div>
        <!-- QUICK NAVIGATION TOOLBAR (HORIZONTAL BUTTONS) -->
        <div class="dashboard-quick-toolbar" role="toolbar" aria-label="Akses Cepat Menu Operasional">
            <% If IsStaffDashboard Then %>
            <a href="<%= GetTabUrl("backup") %>" class="btn btn-quick-nav btn-quick-nav-backup" title="Jalankan pencadangan data mahasiswa">
                <i class="fa fa-database"></i> <span>Backup Data</span>
            </a>
            <a href="<%= GetTabUrl("pemulihan") %>" class="btn btn-quick-nav btn-quick-nav-restore" title="Pulihkan data mahasiswa ke database aktif">
                <i class="fa fa-history"></i> <span>Pemulihan</span>
            </a>
            <a href="<%= GetTabUrl("ekspor") %>" class="btn btn-quick-nav btn-quick-nav-export" title="Ekspor database ke file .BAK">
                <i class="fa fa-file-archive-o"></i> <span>Ekspor .BAK</span>
            </a>
            <a href="<%= GetTabUrl("operator") %>" class="btn btn-quick-nav btn-quick-nav-users" title="Kelola hak akses pengguna">
                <i class="fa fa-users"></i> <span>Pengguna</span>
            </a>
            <% End If %>
            <a href="<%= GetTabUrl("summary") %>" class="btn btn-quick-nav btn-quick-nav-report" title="Lihat laporan ringkasan perbandingan">
                <i class="fa fa-bar-chart"></i> <span>Laporan</span>
            </a>
            <% If IsStaffDashboard Then %>
            <a href="<%= GetTabUrl("riwayat") %>" class="btn btn-quick-nav btn-quick-nav-history" title="Lihat riwayat proses dan log aktivitas">
                <i class="fa fa-clock-o"></i> <span>Riwayat Log</span>
            </a>
            <% End If %>
        </div>
    </div>

    <!-- FLASH MESSAGES / REFRESH LITERALS -->
    <asp:Literal ID="litMonitoringMessage" runat="server" />
    <asp:Literal ID="litDashboardRefresh" runat="server" />

    <!-- LAYER 0: EARLY WARNING SYSTEM (EWS) -->
    <% If EarlyWarnings.Count = 0 Then %>
    <div class="ews-banner ews-banner-healthy">
        <div class="ews-banner-header ews-toggle-btn" role="button" tabindex="0" onclick="$('#ewsHealthyBody').slideToggle(180); $(this).find('.ews-chevron').toggleClass('fa-chevron-down fa-chevron-up');">
            <div class="ews-banner-title">
                <i class="fa fa-check-circle"></i>
                <span><strong>Semua Sistem Normal</strong> &mdash; Agen backup aktif, jadwal otomatis berjalan, dan integritas data terjaga.</span>
                <span class="ews-badges">
                    <span class="ews-pill ews-pill-healthy">6/6 Indikator Aman</span>
                </span>
            </div>
            <div class="ews-banner-toggle-label">
                <span>Lihat Indikator</span>
                <i class="fa fa-chevron-down ews-chevron"></i>
            </div>
        </div>
        <div id="ewsHealthyBody" class="ews-banner-body" style="display:none;">
            <div class="ews-item ews-item-healthy">
                <div class="ews-item-icon"><i class="fa fa-plug"></i></div>
                <div class="ews-item-content">
                    <div class="ews-item-title">Koneksi &amp; Heartbeat Agen Backup</div>
                    <div class="ews-item-desc">Agen terhubung normal dan siap memproses antrean.</div>
                </div>
                <div class="ews-item-action"><span class="label label-success">Aman</span></div>
            </div>
            <div class="ews-item ews-item-healthy">
                <div class="ews-item-icon"><i class="fa fa-hourglass-half"></i></div>
                <div class="ews-item-content">
                    <div class="ews-item-title">Kelancaran Antrean Proses</div>
                    <div class="ews-item-desc">Tidak ada antrean yang tertahan lebih dari 15 menit.</div>
                </div>
                <div class="ews-item-action"><span class="label label-success">Aman</span></div>
            </div>
            <div class="ews-item ews-item-healthy">
                <div class="ews-item-icon"><i class="fa fa-check-square-o"></i></div>
                <div class="ews-item-content">
                    <div class="ews-item-title">Status Backup Terakhir (24 Jam)</div>
                    <div class="ews-item-desc">Tidak ditemukan kegagalan proses backup dalam 24 jam terakhir.</div>
                </div>
                <div class="ews-item-action"><span class="label label-success">Aman</span></div>
            </div>
            <div class="ews-item ews-item-healthy">
                <div class="ews-item-icon"><i class="fa fa-calendar-check-o"></i></div>
                <div class="ews-item-content">
                    <div class="ews-item-title">Jadwal Backup Otomatis</div>
                    <div class="ews-item-desc">Penjadwalan otomatis aktif (ON) dan berjalan sesuai waktu yang ditentukan.</div>
                </div>
                <div class="ews-item-action"><span class="label label-success">Aman</span></div>
            </div>
            <div class="ews-item ews-item-healthy">
                <div class="ews-item-icon"><i class="fa fa-shield"></i></div>
                <div class="ews-item-content">
                    <div class="ews-item-title">Keselarasan Integritas Data</div>
                    <div class="ews-item-desc">Tidak ada selisih jumlah mahasiswa antara Database Aktif dan Cadangan.</div>
                </div>
                <div class="ews-item-action"><span class="label label-success">Aman</span></div>
            </div>
            <div class="ews-item ews-item-healthy">
                <div class="ews-item-icon"><i class="fa fa-file-archive-o"></i></div>
                <div class="ews-item-content">
                    <div class="ews-item-title">Pembaruan Arsip Fisik (.BAK)</div>
                    <div class="ews-item-desc">Tersedia arsip berkas .BAK yang berhasil dibuat dalam 7 hari terakhir.</div>
                </div>
                <div class="ews-item-action"><span class="label label-success">Aman</span></div>
            </div>
        </div>
    </div>
    <% Else %>
    <% Dim hasCritical As Boolean = (CriticalWarningCount > 0) %>
    <div class="ews-banner <%= If(hasCritical, "ews-banner-critical", "ews-banner-warning") %>">
        <div class="ews-banner-header ews-toggle-btn" role="button" tabindex="0" onclick="$('#ewsDetailsBody').slideToggle(180); $(this).find('.ews-chevron').toggleClass('fa-chevron-down fa-chevron-up');">
            <div class="ews-banner-title">
                <i class="fa <%= If(hasCritical, "fa-exclamation-circle", "fa-exclamation-triangle") %>"></i>
                <strong>Peringatan Dini Sistem (Early Warning)</strong>
                <span class="ews-badges">
                    <% If CriticalWarningCount > 0 Then %>
                        <span class="ews-pill ews-pill-critical"><%= CriticalWarningCount %> Kritis</span>
                    <% End If %>
                    <% If WarningAlertCount > 0 Then %>
                        <span class="ews-pill ews-pill-warning"><%= WarningAlertCount %> Perhatian</span>
                    <% End If %>
                </span>
            </div>
            <div class="ews-banner-toggle-label">
                <span>Rincian</span>
                <i class="fa <%= If(hasCritical, "fa-chevron-up", "fa-chevron-down") %> ews-chevron"></i>
            </div>
        </div>
        <div id="ewsDetailsBody" class="ews-banner-body" style="<%= If(hasCritical, "", "display:none;") %>">
            <% For Each item As EarlyWarningItem In EarlyWarnings %>
            <div class="ews-item ews-item-<%= item.Severity %>">
                <div class="ews-item-icon">
                    <i class="fa <%= item.IconClass %>"></i>
                </div>
                <div class="ews-item-content">
                    <div class="ews-item-title"><%= Server.HtmlEncode(item.Title) %></div>
                    <div class="ews-item-desc"><%= Server.HtmlEncode(item.Description) %></div>
                </div>
                <% If Not String.IsNullOrEmpty(item.ActionText) Then %>
                    <div class="ews-item-action">
                        <% If Not String.IsNullOrEmpty(item.ModalTarget) Then %>
                            <button type="button" class="btn btn-xs <%= If(item.Severity = "critical", "btn-danger", "btn-warning") %>" data-toggle="modal" data-target="<%= item.ModalTarget %>">
                                <%= Server.HtmlEncode(item.ActionText) %> <i class="fa fa-angle-right"></i>
                            </button>
                        <% ElseIf Not String.IsNullOrEmpty(item.ActionUrl) Then %>
                            <a href="<%= item.ActionUrl %>" class="btn btn-xs <%= If(item.Severity = "critical", "btn-danger", "btn-warning") %>">
                                <%= Server.HtmlEncode(item.ActionText) %> <i class="fa fa-angle-right"></i>
                            </a>
                        <% End If %>
                    </div>
                <% End If %>
            </div>
            <% Next %>
        </div>
    </div>
    <% End If %>

    <!-- LAYER 1: KEY PERFORMANCE INDICATORS (KPIs) -->
    <div class="kpi-grid">
        <!-- KPI 1: STATUS LAYANAN & AGEN -->
        <div class="kpi-card kpi-card-service">
            <div class="kpi-header">
                <span class="kpi-label"><i class="fa fa-server"></i> Status Agen Backup</span>
                <asp:Literal ID="litServiceStatus" runat="server" />
            </div>
            <div class="kpi-main">
                <div class="kpi-value-sm" title='<%= litAgentName.Text %>'>
                    <asp:Literal ID="litAgentName" runat="server" />
                </div>
                <div class="kpi-meta text-muted">
                    Heartbeat: <asp:Literal ID="litLastHeartbeat" runat="server" />
                </div>
            </div>
        </div>

        <!-- KPI 2: INTEGRITAS SINKRONISASI (MODAL) -->
        <div class="kpi-card kpi-card-integrity kpi-card-clickable <%= If(MismatchPeriodsCount > 0, "kpi-card-alert", "") %>" 
             data-toggle="modal" data-target="#modalIntegrityDrilldown" role="button" tabindex="0"
             title="Klik untuk melihat status integritas per periode">
            <div class="kpi-header">
                <span class="kpi-label"><i class="fa fa-shield"></i> Integritas Data</span>
            </div>
            <div class="kpi-main">
                <div class="kpi-value <%= If(MismatchPeriodsCount > 0, "text-danger", "text-success") %>">
                    <%= SyncRatePercent %>%
                </div>
                <div class="kpi-meta text-muted">
                    <%= VerifiedPeriodsCount %> dari <%= TotalPeriodsCount %> Periode Terverifikasi Sesuai
                </div>
            </div>
        </div>

        <!-- KPI 3: KAPASITAS BASIS DATA (RINGKAS & MODAL) -->
        <div class="kpi-card kpi-card-capacity kpi-card-clickable" 
             data-toggle="modal" data-target="#modalCapacityDrilldown" role="button" tabindex="0"
             title="Total: <%= (LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal + ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal).ToString("N0") %> baris fisik. Klik untuk melihat rincian kapasitas data fisik per tabel.">
            <div class="kpi-header">
                <span class="kpi-label"><i class="fa fa-database"></i> Kapasitas Data Fisik</span>
            </div>
            <div class="kpi-main">
                <div class="kpi-value kpi-value-dark" style="color: #0f172a !important;">
                    <%= FormatCompactNumber(LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal + ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal) %> <span class="kpi-unit" style="color: #475569;">baris</span>
                </div>
                <div class="kpi-meta text-muted">
                    Akumulasi 4 tabel (Live &amp; Cadangan)
                </div>
            </div>
        </div>

        <!-- KPI 4: ANTREAN & JADWAL OTOMATIS -->
        <div class="kpi-card kpi-card-schedule">
            <div class="kpi-header">
                <span class="kpi-label"><i class="fa fa-clock-o"></i> Antrean &amp; Penjadwalan</span>
                <asp:Literal ID="litAutomaticStatus" runat="server" />
            </div>
            <div class="kpi-main">
                <div class="kpi-value <%= If(ActiveJobCount > 0, "text-primary", "text-muted") %>">
                    <%= ActiveJobCount %> <span class="kpi-unit">proses aktif</span>
                </div>
                <div class="kpi-meta text-muted">
                    Frekuensi: <strong><asp:Literal ID="litAutomaticFrequency" runat="server" /></strong> &bull; Berikutnya: <asp:Literal ID="litNextSchedule" runat="server" />
                </div>
            </div>
            <!-- Keep hidden literals to avoid Code-Behind reference errors -->
            <asp:Literal ID="litAutomaticScope" runat="server" Visible="false" />
            <asp:Literal ID="litActiveProcessCount" runat="server" Visible="false" />
        </div>
    </div>

    <!-- LAYER 2: VISUAL CHARTS (ANALYSIS) -->
    <div class="charts-grid">
        <!-- CHART 1: BARIS DATA FISIK LIVE VS BACKUP -->
        <div class="chart-card chart-card-clickable" onclick="$('#modalCapacityDrilldown').modal('show');" title="Klik untuk melihat rincian kapasitas fisik per tabel">
            <div class="chart-card-header">
                <div>
                    <h3 class="chart-card-title"><i class="fa fa-bar-chart" style="color: #2563eb;"></i> Perbandingan Baris Data Fisik</h3>
                    <p class="chart-card-subtitle">Perbandingan rekaman modul antara Database Aktif (Server) dan Cadangan (Laptop)</p>
                </div>
                <div class="chart-legend-custom">
                    <span class="legend-chip legend-live"><i class="fa fa-circle"></i> Database Aktif</span>
                    <span class="legend-chip legend-backup"><i class="fa fa-circle"></i> Database Backup</span>
                </div>
            </div>
            <div class="chart-canvas-wrapper">
                <canvas id="chartPhysicalRows" height="175"></canvas>
            </div>
        </div>

        <!-- CHART 2: PERSENTASE DATA AKTIF TERBACKUP -->
        <div class="chart-card chart-card-clickable" onclick="$('#modalCapacityDrilldown').modal('show');" title="Klik untuk melihat rincian perbandingan kapasitas per modul">
            <div class="chart-card-header">
                <div>
                    <h3 class="chart-card-title"><i class="fa fa-pie-chart" style="color: #2563eb;"></i> Persentase Data Aktif Terbackup</h3>
                    <p class="chart-card-subtitle">Rasio data aktif yang telah berhasil disalin ke database cadangan</p>
                </div>
                <div class="chart-legend-custom">
                    <span class="legend-chip" style="color: #2563eb;"><i class="fa fa-circle"></i> Terbackup (<%= BackupCoveragePercent %>%)</span>
                    <span class="legend-chip" style="color: #94a3b8;"><i class="fa fa-circle"></i> Belum (<%= (100.0 - Math.Min(100.0, BackupCoveragePercent)).ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) %>%)</span>
                </div>
            </div>
            <div class="chart-canvas-wrapper chart-canvas-donut">
                <canvas id="chartBackupCoverageDonut" height="175"></canvas>
            </div>
        </div>
    </div>

    <!-- ========================================================================================= -->
    <!-- MODAL 1: STATUS INTEGRITAS DATA & REKONSILIASI PERIODE                                    -->
    <!-- Menampilkan rincian keselarasan data per Tahun Akademik tanpa berpindah halaman           -->
    <!-- ========================================================================================= -->
    <div class="modal fade" id="modalIntegrityDrilldown" tabindex="-1" role="dialog" aria-labelledby="modalIntegrityTitle">
        <div class="modal-dialog modal-lg" role="document" style="width: 92%; max-width: 1000px;">
            <div class="modal-content drilldown-modal-content">
                <div class="modal-header drilldown-modal-header">
                    <button type="button" class="close" data-dismiss="modal" aria-label="Close">
                        <span aria-hidden="true">&times;</span>
                    </button>
                    <h4 class="modal-title" id="modalIntegrityTitle">
                        <i class="fa fa-shield text-primary" style="margin-right: 6px;"></i>
                        Status Integritas &amp; Rekonsiliasi per Periode
                    </h4>
                    <p class="drilldown-modal-subtitle">
                        Rincian status keselarasan jumlah mahasiswa dan integritas isi baris data (SHA-256 + Bucket/Merkle Digest) antara Database Aktif dan Cadangan.
                    </p>
                </div>
                <div class="modal-body" style="padding: 16px 20px; max-height: 74vh; overflow-y: auto;">
                    <!-- Mini KPI Summary Strip -->
                    <div class="drilldown-strip">
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Total Periode</span>
                            <span class="drilldown-strip-val" style="color: #0f172a;"><%= TotalPeriodsCount %></span>
                        </div>
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Selaras / Sesuai</span>
                            <span class="drilldown-strip-val text-success">
                                <i class="fa fa-check-circle"></i> <%= VerifiedPeriodsCount %>
                            </span>
                        </div>
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Selisih (Perlu Sync)</span>
                            <span class="drilldown-strip-val <%= If(MismatchPeriodsCount > 0, "text-danger", "text-muted") %>">
                                <i class="fa <%= If(MismatchPeriodsCount > 0, "fa-exclamation-triangle", "fa-check") %>"></i> <%= MismatchPeriodsCount %>
                            </span>
                        </div>
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Tingkat Integritas</span>
                            <span class="drilldown-strip-val" style="color: #2563eb;"><%= SyncRatePercent %>%</span>
                        </div>
                    </div>

                    <!-- Scrollable Periods Table -->
                    <div class="drilldown-table-wrapper">
                        <table class="table table-hover table-striped drilldown-table">
                            <thead>
                                <tr>
                                    <th style="width: 120px;">Tahun Akademik</th>
                                    <th class="text-right" style="width: 115px; color: #2563eb;"><i class="fa fa-server"></i> Aktif</th>
                                    <th class="text-right" style="width: 115px; color: #0d9488;"><i class="fa fa-laptop"></i> Cadangan</th>
                                    <th class="text-right" style="width: 85px;">Selisih</th>
                                    <th class="text-center" style="width: 120px;">Status Jumlah</th>
                                    <th class="text-center" style="width: 160px;">Verifikasi Isi (SHA-256)</th>
                                    <th style="width: 135px;">Waktu Verifikasi</th>
                                </tr>
                            </thead>
                            <tbody>
                                <% If InventoryTable IsNot Nothing AndAlso InventoryTable.Rows.Count > 0 Then %>
                                    <% For Each r As System.Data.DataRow In InventoryTable.Rows %>
                                        <% 
                                            Dim bStudents As Integer = If(IsDBNull(r("BackupStudents")), 0, Convert.ToInt32(r("BackupStudents")))
                                            Dim lStudents As Integer = If(IsDBNull(r("LiveStudentCount")), 0, Convert.ToInt32(r("LiveStudentCount")))
                                            Dim diff As Integer = Math.Abs(bStudents - lStudents)
                                            Dim vStatus As String = If(IsDBNull(r("VerificationStatus")), "UNVERIFIED", r("VerificationStatus").ToString().Trim().ToUpperInvariant())
                                            Dim cStatus As String = If(InventoryTable.Columns.Contains("ContentStatus") AndAlso Not IsDBNull(r("ContentStatus")), r("ContentStatus").ToString().Trim().ToUpperInvariant(), "UNVERIFIED")
                                            Dim rowClass As String = If(vStatus = "MISMATCH" OrElse cStatus = "CONTENT_MISMATCH", "danger", "")
                                        %>
                                        <tr class="<%= rowClass %>">
                                            <td><strong>TA <%= Server.HtmlEncode(r("ThAkdk").ToString().Trim()) %></strong></td>
                                            <td class="text-right font-mono" style="color: #2563eb; font-weight: 500;"><%= lStudents.ToString("N0") %> mhs</td>
                                            <td class="text-right font-mono" style="color: #0d9488; font-weight: 500;"><%= bStudents.ToString("N0") %> mhs</td>
                                            <td class="text-right font-mono">
                                                <% If diff = 0 Then %>
                                                    <span class="text-success font-weight-bold" style="color: #10b981;">0</span>
                                                <% Else %>
                                                    <span class="text-danger font-weight-bold" style="color: #ef4444;">&plusmn;<%= diff.ToString("N0") %></span>
                                                <% End If %>
                                            </td>
                                            <td class="text-center">
                                                <%= VerificationBadge(r("VerificationStatus"), r("VerifiedAt")) %>
                                            </td>
                                            <td class="text-center">
                                                <%= ContentVerificationBadge(r("ContentStatus"), r("ContentMismatchCount"), r("ContentVerifiedAt")) %>
                                            </td>
                                            <td class="text-muted text-sm">
                                                <%= If(InventoryTable.Columns.Contains("ContentVerifiedAt") AndAlso Not IsDBNull(r("ContentVerifiedAt")), CDate(r("ContentVerifiedAt")).ToString("dd/MM/yyyy HH:mm"), If(Not IsDBNull(r("VerifiedAt")), CDate(r("VerifiedAt")).ToString("dd/MM/yyyy HH:mm"), If(Not IsDBNull(r("UpdatedAt")), CDate(r("UpdatedAt")).ToString("dd/MM/yyyy HH:mm"), "-"))) %>
                                            </td>
                                        </tr>
                                    <% Next %>
                                <% Else %>
                                    <tr>
                                        <td colspan="7" class="text-center text-muted" style="padding: 24px;">
                                            Belum ada data inventaris periode yang tercatat.
                                        </td>
                                    </tr>
                                <% End If %>
                            </tbody>
                        </table>
                    </div>

                    <% If LatestContentDiffs IsNot Nothing AndAlso LatestContentDiffs.Rows.Count > 0 Then %>
                    <div style="margin-top: 18px; border-top: 1px solid #e2e8f0; padding-top: 14px;">
                        <h5 style="font-weight: 700; color: #991b1b; margin: 0 0 8px 0;">
                            <i class="fa fa-exclamation-circle"></i> Rincian Perbedaan Isi Baris Terbaru (Maks. 50 Baris)
                        </h5>
                        <div class="table-responsive" style="max-height: 260px; overflow-y: auto;">
                            <table class="table table-bordered table-condensed table-hover" style="font-size: 12px; margin-bottom: 0;">
                                <thead>
                                    <tr style="background: #fef2f2;">
                                        <th>TA</th>
                                        <th>Tabel</th>
                                        <th>NIM</th>
                                        <th>Kunci Baris</th>
                                        <th>Jenis</th>
                                        <th>Perbandingan Nilai Kolom</th>
                                    </tr>
                                </thead>
                                <tbody>
                                    <% For Each dr As System.Data.DataRow In LatestContentDiffs.Rows %>
                                    <tr>
                                        <td><strong><%= Server.HtmlEncode(Convert.ToString(dr("ThAkdk"))) %></strong></td>
                                        <td><code><%= Server.HtmlEncode(Convert.ToString(dr("TableName"))) %></code></td>
                                        <td class="font-mono"><%= Server.HtmlEncode(Convert.ToString(dr("Nim1"))) %></td>
                                        <td class="font-mono" style="word-break: break-all;"><%= Server.HtmlEncode(Convert.ToString(dr("RowKey"))) %></td>
                                        <td><%= DiffTypeBadge(dr("DiffType")) %></td>
                                        <td><%= FormatPreviewDiffHtml(dr("LivePreviewJson"), dr("BackupPreviewJson"), dr("DiffType")) %></td>
                                    </tr>
                                    <% Next %>
                                </tbody>
                            </table>
                        </div>
                    </div>
                    <% End If %>
                </div>
                <div class="modal-footer drilldown-modal-footer">
                    <div class="pull-left text-muted text-sm" style="padding-top: 6px;">
                        <i class="fa fa-info-circle"></i> Rekonsiliasi data mahasiswa per Tahun Akademik.
                    </div>
                    <% If IsStaffDashboard Then %>
                    <a href="<%= GetTabUrl("riwayat", "reconciliation") %>" class="btn btn-sm btn-primary">
                        <i class="fa fa-balance-scale"></i> Buka Halaman Rekonsiliasi Penuh <i class="fa fa-external-link"></i>
                    </a>
                    <% End If %>
                    <button type="button" class="btn btn-sm btn-default" data-dismiss="modal">Tutup</button>
                </div>
            </div>
        </div>
    </div>

    <!-- ========================================================================================= -->
    <!-- MODAL 2: RINCIAN KAPASITAS DATA FISIK PER TABEL                                           -->
    <!-- Menampilkan rincian baris data 4 tabel akademik (tbio01, treg, tkrs06, t_absensi14)      -->
    <!-- dan perbandingan alokasi storage Database Aktif vs Cadangan.                              -->
    <!-- ========================================================================================= -->
    <div class="modal fade" id="modalCapacityDrilldown" tabindex="-1" role="dialog" aria-labelledby="modalCapacityTitle">
        <div class="modal-dialog modal-lg" role="document" style="max-width: 820px;">
            <div class="modal-content drilldown-modal-content">
                <div class="modal-header drilldown-modal-header">
                    <button type="button" class="close" data-dismiss="modal" aria-label="Close">
                        <span aria-hidden="true">&times;</span>
                    </button>
                    <h4 class="modal-title" id="modalCapacityTitle">
                        <i class="fa fa-database" style="color: #2563eb; margin-right: 6px;"></i>
                        Rincian Kapasitas Data Fisik per Tabel
                    </h4>
                    <p class="drilldown-modal-subtitle">
                        Rincian jumlah rekaman modul akademik dan kapasitas penyimpanan antara Database Aktif dan Database Cadangan.
                    </p>
                </div>
                <div class="modal-body" style="padding: 16px 20px;">
                    <!-- Mini KPI Summary Strip -->
                    <div class="drilldown-strip">
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Total Baris Fisik</span>
                            <span class="drilldown-strip-val" style="color: #0f172a;">
                                <%= FormatCompactNumber(LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal + ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal) %>
                                <span style="font-size: 11px; font-weight: normal; color: #64748b;">
                                    (<%= (LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal + ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal).ToString("N0") %>)
                                </span>
                            </span>
                        </div>
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Database Aktif (Server)</span>
                            <span class="drilldown-strip-val" style="color: #2563eb;">
                                <%= (LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal).ToString("N0") %>
                                <span style="font-size: 11px; font-weight: normal; color: #64748b;">
                                    <%= If(SizeLiveMb >= 1000.0, String.Format("({0:N2} GB)", SizeLiveMb / 1024.0), String.Format("({0:N1} MB)", SizeLiveMb)) %>
                                </span>
                            </span>
                        </div>
                        <div class="drilldown-strip-item">
                            <span class="drilldown-strip-label">Database Cadangan</span>
                            <span class="drilldown-strip-val" style="color: #0d9488;">
                                <%= (ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal).ToString("N0") %>
                                <span style="font-size: 11px; font-weight: normal; color: #64748b;">
                                    <%= If(SizeBackupMb > 0, If(SizeBackupMb >= 1000.0, String.Format("({0:N2} GB)", SizeBackupMb / 1024.0), String.Format("({0:N1} MB)", SizeBackupMb)), "") %>
                                </span>
                            </span>
                        </div>
                    </div>

                    <!-- Table Breakdown per Table -->
                    <div class="drilldown-table-wrapper">
                        <table class="table table-hover table-striped drilldown-table">
                            <thead>
                                <tr>
                                    <th>Modul Akademik</th>
                                    <th class="text-right" style="width: 160px; color: #2563eb;"><i class="fa fa-server"></i> Database Aktif</th>
                                    <th class="text-right" style="width: 160px; color: #0d9488;"><i class="fa fa-laptop"></i> Database Cadangan</th>
                                    <th class="text-right" style="width: 160px; color: #0f172a;"><i class="fa fa-database"></i> Total Baris</th>
                                    <th class="text-center" style="width: 110px;">Rasio Backup</th>
                                </tr>
                            </thead>
                            <tbody>
                                <tr>
                                    <td>
                                        <strong>Biodata Mahasiswa</strong>
                                    </td>
                                    <td class="text-right font-mono" style="color: #2563eb; font-weight: 600;"><%= LiveBioVal.ToString("N0") %></td>
                                    <td class="text-right font-mono" style="color: #0d9488; font-weight: 600;"><%= ArcBioVal.ToString("N0") %></td>
                                    <td class="text-right font-mono font-weight-bold" style="color: #1e293b;"><%= (LiveBioVal + ArcBioVal).ToString("N0") %></td>
                                    <td class="text-center">
                                        <% Dim ratioBio As Double = If(LiveBioVal + ArcBioVal > 0, Math.Round((CDbl(ArcBioVal) / CDbl(LiveBioVal + ArcBioVal)) * 100, 1), 0.0) %>
                                        <span class="label <%= If(ratioBio >= 50.0, "label-success", "label-default") %>"><%= ratioBio %>%</span>
                                    </td>
                                </tr>
                                <tr>
                                    <td>
                                        <strong>Registrasi Semester</strong>
                                    </td>
                                    <td class="text-right font-mono" style="color: #2563eb; font-weight: 600;"><%= LiveRegVal.ToString("N0") %></td>
                                    <td class="text-right font-mono" style="color: #0d9488; font-weight: 600;"><%= ArcRegVal.ToString("N0") %></td>
                                    <td class="text-right font-mono font-weight-bold" style="color: #1e293b;"><%= (LiveRegVal + ArcRegVal).ToString("N0") %></td>
                                    <td class="text-center">
                                        <% Dim ratioReg As Double = If(LiveRegVal + ArcRegVal > 0, Math.Round((CDbl(ArcRegVal) / CDbl(LiveRegVal + ArcRegVal)) * 100, 1), 0.0) %>
                                        <span class="label <%= If(ratioReg >= 50.0, "label-success", "label-default") %>"><%= ratioReg %>%</span>
                                    </td>
                                </tr>
                                <tr>
                                    <td>
                                        <strong>Kartu Rencana Studi (KRS)</strong>
                                    </td>
                                    <td class="text-right font-mono" style="color: #2563eb; font-weight: 600;"><%= LiveKrsVal.ToString("N0") %></td>
                                    <td class="text-right font-mono" style="color: #0d9488; font-weight: 600;"><%= ArcKrsVal.ToString("N0") %></td>
                                    <td class="text-right font-mono font-weight-bold" style="color: #1e293b;"><%= (LiveKrsVal + ArcKrsVal).ToString("N0") %></td>
                                    <td class="text-center">
                                        <% Dim ratioKrs As Double = If(LiveKrsVal + ArcKrsVal > 0, Math.Round((CDbl(ArcKrsVal) / CDbl(LiveKrsVal + ArcKrsVal)) * 100, 1), 0.0) %>
                                        <span class="label <%= If(ratioKrs >= 50.0, "label-success", "label-default") %>"><%= ratioKrs %>%</span>
                                    </td>
                                </tr>
                                <tr>
                                    <td>
                                        <strong>Presensi / Absensi Kuliah</strong>
                                    </td>
                                    <td class="text-right font-mono" style="color: #2563eb; font-weight: 600;"><%= LiveAbsVal.ToString("N0") %></td>
                                    <td class="text-right font-mono" style="color: #0d9488; font-weight: 600;"><%= ArcAbsVal.ToString("N0") %></td>
                                    <td class="text-right font-mono font-weight-bold" style="color: #1e293b;"><%= (LiveAbsVal + ArcAbsVal).ToString("N0") %></td>
                                    <td class="text-center">
                                        <% Dim ratioAbs As Double = If(LiveAbsVal + ArcAbsVal > 0, Math.Round((CDbl(ArcAbsVal) / CDbl(LiveAbsVal + ArcAbsVal)) * 100, 1), 0.0) %>
                                        <span class="label <%= If(ratioAbs >= 50.0, "label-success", "label-default") %>"><%= ratioAbs %>%</span>
                                    </td>
                                </tr>
                            </tbody>
                            <tfoot style="background: #f8fafc; font-weight: bold;">
                                <tr>
                                    <td>Total Seluruh Modul</td>
                                    <td class="text-right font-mono" style="color: #2563eb; font-weight: 700; font-size: 13px;"><%= (LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal).ToString("N0") %></td>
                                    <td class="text-right font-mono" style="color: #0d9488; font-weight: 700; font-size: 13px;"><%= (ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal).ToString("N0") %></td>
                                    <td class="text-right font-mono font-weight-bold" style="color: #0f172a; font-weight: 700; font-size: 13px;"><%= (LiveBioVal + LiveRegVal + LiveKrsVal + LiveAbsVal + ArcBioVal + ArcRegVal + ArcKrsVal + ArcAbsVal).ToString("N0") %></td>
                                    <td class="text-center">
                                        <span class="label label-info">100%</span>
                                    </td>
                                </tr>
                            </tfoot>
                        </table>
                    </div>
                </div>
                <div class="modal-footer drilldown-modal-footer">
                    <button type="button" class="btn btn-sm btn-default" data-dismiss="modal">Tutup</button>
                </div>
            </div>
        </div>
    </div>

    <!-- HIDDEN SERVER CONTROLS (Preserved for Code-Behind compatibility) -->
    <asp:PlaceHolder ID="phHiddenStats" runat="server" Visible="false">
        <asp:Literal ID="litLiveBio" runat="server" />
        <asp:Literal ID="litLiveReg" runat="server" />
        <asp:Literal ID="litLiveKrs" runat="server" />
        <asp:Literal ID="litLiveAbs" runat="server" />
        <asp:Literal ID="litArcBio" runat="server" />
        <asp:Literal ID="litArcReg" runat="server" />
        <asp:Literal ID="litArcKrs" runat="server" />
        <asp:Literal ID="litArcAbs" runat="server" />
        <asp:Literal ID="litTotalBio" runat="server" />
        <asp:Literal ID="litTotalReg" runat="server" />
        <asp:Literal ID="litTotalKrs" runat="server" />
        <asp:Literal ID="litTotalAbs" runat="server" />
        <asp:Literal ID="litLiveCount" runat="server" />
        <asp:Literal ID="litBackupCount" runat="server" />
        <asp:Literal ID="litTotalCount" runat="server" />
        <asp:Literal ID="litSizeLive" runat="server" />
        <asp:Literal ID="litSizeBackup" runat="server" />
        <asp:Literal ID="litSizeTotal" runat="server" />
        <asp:Panel ID="pnlAgentMessage" runat="server" Visible="false">
            <asp:Literal ID="litAgentMessage" runat="server" />
        </asp:Panel>
    </asp:PlaceHolder>
</div>

<script type="text/javascript">
// Inisialisasi Grafik Chart.js
var dashboardChartsInitialized = false;
function initDashboardCharts() {
    if (typeof Chart === 'undefined') {
        console.warn('Chart.js belum siap atau sedang dimuat...');
        return;
    }
    if (dashboardChartsInitialized) return;
    dashboardChartsInitialized = true;

    // 1. Grouped Bar Chart: Perbandingan Baris Fisik Live vs Backup
    var ctxBar = document.getElementById('chartPhysicalRows');
    if (ctxBar) {
        new Chart(ctxBar.getContext('2d'), {
            type: 'bar',
            data: {
                labels: ['Biodata', 'Registrasi', 'KRS', 'Absensi'],
                datasets: [
                    {
                        label: 'Database Aktif',
                        backgroundColor: '#2563eb',
                        borderColor: '#1d4ed8',
                        borderWidth: 1,
                        data: [<%= LiveBioVal %>, <%= LiveRegVal %>, <%= LiveKrsVal %>, <%= LiveAbsVal %>]
                    },
                    {
                        label: 'Database Backup',
                        backgroundColor: '#0d9488',
                        borderColor: '#0f766e',
                        borderWidth: 1,
                        data: [<%= ArcBioVal %>, <%= ArcRegVal %>, <%= ArcKrsVal %>, <%= ArcAbsVal %>]
                    }
                ]
            },
            options: {
                responsive: true,
                maintainAspectRatio: false,
                legend: {
                    display: false
                },
                tooltips: {
                    callbacks: {
                        label: function(tooltipItem, data) {
                            var datasetLabel = data.datasets[tooltipItem.datasetIndex].label || '';
                            return datasetLabel + ': ' + Number(tooltipItem.yLabel).toLocaleString('id-ID') + ' baris';
                        }
                    }
                },
                scales: {
                    xAxes: [{
                        gridLines: { display: false }
                    }],
                    yAxes: [{
                        ticks: {
                            beginAtZero: true,
                            callback: function(value) {
                                if (value >= 1000000) return (value / 1000000).toFixed(1) + 'M';
                                if (value >= 1000) return (value / 1000).toFixed(0) + 'K';
                                return value;
                            }
                        },
                        gridLines: { color: '#f1f5f9' }
                    }]
                }
            }
        });
    }

    // 2. Donut Chart: Persentase Data Aktif yang Sudah Terbackup
    var ctxDonut = document.getElementById('chartBackupCoverageDonut');
    if (ctxDonut) {
        var backupRows = <%= TotalBackupRows %>;
        var liveRows = <%= TotalLiveRows %>;
        var unbackedRows = Math.max(0, liveRows - backupRows);
        if (backupRows === 0 && unbackedRows === 0) {
            unbackedRows = 1;
        }

        new Chart(ctxDonut.getContext('2d'), {
            type: 'doughnut',
            data: {
                labels: ['Sudah Terbackup', 'Belum Terbackup'],
                datasets: [{
                    data: [backupRows, unbackedRows],
                    backgroundColor: ['#2563eb', '#cbd5e1'],
                    borderColor: ['#ffffff', '#ffffff'],
                    borderWidth: 2,
                    hoverBackgroundColor: ['#1d4ed8', '#94a3b8']
                }]
            },
            options: {
                responsive: true,
                maintainAspectRatio: false,
                cutoutPercentage: 65,
                legend: {
                    position: 'bottom',
                    labels: {
                        boxWidth: 12,
                        fontSize: 11,
                        padding: 10
                    }
                },
                tooltips: {
                    callbacks: {
                        label: function(tooltipItem, data) {
                            var dataset = data.datasets[tooltipItem.datasetIndex];
                            var currentValue = dataset.data[tooltipItem.index];
                            var currentLabel = data.labels[tooltipItem.index];
                            var total = dataset.data.reduce(function(a, b) { return a + b; }, 0);
                            var pct = total > 0 ? ((currentValue / total) * 100).toFixed(1) : '0';
                            return currentLabel + ': ' + Number(currentValue).toLocaleString('id-ID') + ' baris (' + pct + '%)';
                        }
                    }
                }
            }
        });
    }
}

if (document.readyState === 'complete' || document.readyState === 'interactive') {
    setTimeout(initDashboardCharts, 120);
} else {
    document.addEventListener('DOMContentLoaded', initDashboardCharts);
}

// Aksesibilitas keyboard untuk KPI card clickable (Enter / Space membuka modal)
$(document).on('keydown', '.kpi-card-clickable', function(e) {
    if (e.which === 13 || e.which === 32) {
        e.preventDefault();
        $(this).trigger('click');
    }
});
</script>
