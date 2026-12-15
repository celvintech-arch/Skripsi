<%@ Import Namespace="System.Configuration" %>
<%@ Import Namespace="System.Data" %>
<%@ Import Namespace="System.Data.SqlClient" %>

<%-- 
=============================================================================================
KONFIGURASI PUSAT & ADAPTER KONEKSI SISTEM BACKUP DATA
Berkas ini bertindak sebagai Single Source of Truth untuk koneksi basis data, pemeriksaan
kesehatan agen background, sistem otorisasi peran (RBAC), dan fungsi pembantu (helpers).
=============================================================================================
--%>

<%-- Sertakan konfigurasi koneksi warisan LINTAR (condecdummy.ascx) --%>
<!-- #INCLUDE virtual="/con_ascx2022/condecdummy.ascx" -->

<script runat="server">
    Private _backupSqlConnectionString As String
    Private _backupSqlConnection As SqlConnection
    Private _backupRoleResolved As Boolean
    Private _backupRole As String

    ' =========================================================================================
    ' STRUKTUR DATA: BackupServiceState
    ' Menyimpan status ketersediaan Agen dan Database Backup sekunder (Node Laptop/Server).
    ' =========================================================================================
    Public Class BackupServiceState
        Public StatusCode As String = "NOT_REGISTERED"
        Public StatusText As String = "Belum terdaftar"
        Public CssClass As String = "danger"
        Public Description As String = "Database Backup utama belum terdaftar."
        Public AgentName As String = "-"
        Public LastSeenAt As Nullable(Of DateTime) = Nothing
        Public LastDatabaseReady As Nullable(Of Boolean) = Nothing
        Public LastMessage As String = "-"
        Public IsReady As Boolean = False
    End Class

    ' =========================================================================================
    ' ADAPTER KONEKSI ADO.NET (connstringLive)
    ' Mengubah format string koneksi OLE DB warisan dari condecdummy.ascx menjadi format SqlClient
    ' murni di memori dengan mengaktifkan Connection Pooling untuk performa tinggi.
    ' =========================================================================================
    Public ReadOnly Property connstringLive As String
        Get
            If String.IsNullOrWhiteSpace(_backupSqlConnectionString) Then
                ' Baca parameter dari koneksi OLE DB
                Dim source As New OleDb.OleDbConnectionStringBuilder(connstringdec)
                Dim target As New SqlConnectionStringBuilder()
                target.DataSource = Convert.ToString(source("Data Source"))
                target.InitialCatalog = Convert.ToString(source("Initial Catalog"))
                target.UserID = Convert.ToString(source("User ID"))
                target.Password = Convert.ToString(source("Password"))
                target.ConnectTimeout = 30
                target.Pooling = True
                target.ApplicationName = "LINTAR Backup Data"
                _backupSqlConnectionString = target.ConnectionString
            End If
            Return _backupSqlConnectionString
        End Get
    End Property

    ' Instansiasi koneksi SQL bersama per siklus permintaan (request)
    Public ReadOnly Property cnsr As SqlConnection
        Get
            If _backupSqlConnection Is Nothing Then _backupSqlConnection = New SqlConnection(connstringLive)
            Return _backupSqlConnection
        End Get
    End Property

    ' Menutup koneksi bersama jika masih terbuka
    Sub tutupsr()
        If _backupSqlConnection IsNot Nothing AndAlso _backupSqlConnection.State <> ConnectionState.Closed Then _backupSqlConnection.Close()
    End Sub

    ' Pembersihan resource otomatis saat halaman selesai di-render (mencegah memory leak)
    Protected Overrides Sub OnUnload(ByVal e As EventArgs)
        Try
            If _backupSqlConnection IsNot Nothing Then _backupSqlConnection.Dispose()
            cndec.Dispose()
        Finally
            MyBase.OnUnload(e)
        End Try
    End Sub

    ' =========================================================================================
    ' PEMERIKSAAN STATUS KESEHATAN AGEN (HEALTH CHECK & HEARTBEAT)
    ' Memeriksa tabel BackupAgentNode untuk mengetahui apakah agen backup aktif dan responsif.
    ' =========================================================================================
    Public Function ReadBackupServiceState() As BackupServiceState
        Dim state As New BackupServiceState()
        Using cn As New SqlConnection(connstringLive)
            Using cmd As New SqlCommand("SELECT TOP(1) AgentName,IsEnabled,LastSeenAt,LastDatabaseReady,LastMessage FROM dbo.BackupAgentNode WHERE IsPrimary=1 ORDER BY UpdatedAt DESC", cn)
                cn.Open()
                Using rd = cmd.ExecuteReader()
                    If Not rd.Read() Then Return state
                    state.AgentName = rd("AgentName").ToString().Trim()
                    Dim enabled = Convert.ToBoolean(rd("IsEnabled"))
                    If Not rd.IsDBNull(rd.GetOrdinal("LastSeenAt")) Then state.LastSeenAt = Convert.ToDateTime(rd("LastSeenAt"))
                    If Not rd.IsDBNull(rd.GetOrdinal("LastDatabaseReady")) Then state.LastDatabaseReady = Convert.ToBoolean(rd("LastDatabaseReady"))
                    state.LastMessage = BackupAgentMessageForDisplay(If(rd.IsDBNull(rd.GetOrdinal("LastMessage")), "", rd("LastMessage").ToString()))
                    
                    ' Evaluasi status berdasarkan batas waktu heartbeat terakhir (3 menit)
                    If Not enabled Then
                        state.StatusCode = "NOT_READY" : state.StatusText = "Belum siap" : state.CssClass = "danger" : state.Description = "Agent backup utama sedang dinonaktifkan."
                    ElseIf Not state.LastSeenAt.HasValue Then
                        state.StatusCode = "NOT_READY" : state.StatusText = "Belum siap" : state.CssClass = "warning" : state.Description = "Agent backup utama belum pernah mengirim heartbeat."
                    ElseIf state.LastSeenAt.Value < DateTime.Now.AddMinutes(-3) Then
                        state.StatusCode = "OFFLINE" : state.StatusText = "Offline" : state.CssClass = "warning" : state.Description = "Heartbeat agent tidak diterima dalam tiga menit terakhir."
                    ElseIf Not state.LastDatabaseReady.GetValueOrDefault(False) Then
                        state.StatusCode = "NOT_READY" : state.StatusText = "Belum siap" : state.CssClass = "warning" : state.Description = "Agent terhubung, tetapi Database Backup belum dapat diakses."
                    Else
                        state.StatusCode = "READY" : state.StatusText = "Siap" : state.CssClass = "success" : state.Description = "Agent terhubung dan Database Backup siap memproses permintaan."
                        state.IsReady = True
                    End If
                End Using
            End Using
        End Using
        Return state
    End Function

    ' Menerjemahkan pesan teknis/JSON dari agen menjadi pesan yang mudah dipahami pengguna
    Public Function BackupAgentMessageForDisplay(value As String) As String
        If String.IsNullOrWhiteSpace(value) Then Return ""
        If value.TrimStart().StartsWith("{") Then Return ""
        Return value.Trim()
    End Function

    ' Menghasilkan markup banner peringatan jika layanan agen belum siap
    Public Function BackupServiceAlertHtml(state As BackupServiceState, activityName As String) As String
        If state Is Nothing Then state = New BackupServiceState()
        If state.IsReady Then Return ""
        Dim detail = state.Description
        If state.LastSeenAt.HasValue Then detail &= " Koneksi terakhir: " & state.LastSeenAt.Value.ToString("dd MMM yyyy HH:mm:ss") & "."
        If Not state.IsReady Then detail &= " " & activityName & " belum dapat dijalankan."
        Return "<div class='alert alert-" & state.CssClass & " backup-service-alert' role='status'><i class='fa " & If(state.IsReady, "fa-check-circle", "fa-exclamation-triangle") & "' aria-hidden='true'></i><div><strong>Database Backup: " & Server.HtmlEncode(state.StatusText) & "</strong><span>" & Server.HtmlEncode(detail) & "</span></div></div>"
    End Function

    ' Memastikan agen siap sebelum mengeksekusi operasi penting; memunculkan exception jika belum siap
    Public Sub EnsureBackupServiceReady(state As BackupServiceState, activityName As String)
        If state Is Nothing OrElse Not state.IsReady Then
            Throw New ApplicationException(activityName & " tidak dapat dijalankan karena Database Backup belum siap. Periksa Dashboard untuk status layanan terbaru.")
        End If
    End Sub

    ' Menyederhanakan pesan galat exception agar tidak membingungkan pengguna umum
    Public Function BackupErrorMessage(ex As Exception) As String
        System.Diagnostics.Trace.TraceError("Backup Data: {0}", ex)
        If TypeOf ex Is ApplicationException Then Return ex.Message
        Dim sqlError = TryCast(ex, SqlException)
        If sqlError IsNot Nothing AndAlso sqlError.Number >= 50000 Then Return sqlError.Message
        Return If(ex IsNot Nothing, "Terjadi kendala pada layanan: " & ex.Message, "Terjadi kendala pada layanan.")
    End Function

    ' =========================================================================================
    ' SISTEM OTORISASI BERBASIS PERAN (ROLE-BASED ACCESS CONTROL)
    ' Mendukung dua peran: STAFF_BACKUP (Akses Penuh) dan MANAGER_BACKUP (Akses Laporan)
    ' =========================================================================================
    Private Function NormalizeBackupRole(ByVal value As Object) As String
        If value Is Nothing Then Return ""
        Dim roleValue As String = value.ToString().Trim().ToUpperInvariant()
        If roleValue = "DENIED_BACKUP" Then Return "DENIED_BACKUP"
        If roleValue = "MANAGER_BACKUP" Then Return "MANAGER_BACKUP"
        If roleValue = "STAFF_BACKUP" OrElse roleValue = "ADMIN_BACKUP" Then Return "STAFF_BACKUP"
        Return ""
    End Function

    ' Mengambil peran operator dari database dengan caching per HTTP Request di Context.Items
    Public Function GetBackupAccessRole() As String
        If _backupRoleResolved Then Return _backupRole
        _backupRoleResolved = True
        _backupRole = ""

        If Session("userid_lintar") Is Nothing OrElse String.IsNullOrWhiteSpace(Session("userid_lintar").ToString()) OrElse
           Session("idlintar") Is Nothing OrElse String.IsNullOrWhiteSpace(Session("idlintar").ToString()) Then
            Return _backupRole
        End If

        Dim userId As String = Session("idlintar").ToString().Trim()
        Dim cacheKey As String = "BackupAccessRole|" & userId
        If Context.Items.Contains(cacheKey) Then
            _backupRole = Convert.ToString(Context.Items(cacheKey))
            Return _backupRole
        End If
        Try
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand("dbo.sp_GetBackupOperatorRole", cn)
                    cmd.CommandType = CommandType.StoredProcedure
                    cmd.Parameters.Add("@UserId", SqlDbType.NVarChar, 50).Value = userId
                    cn.Open()
                    _backupRole = NormalizeBackupRole(cmd.ExecuteScalar())
                End Using
            End Using
        Catch ex As SqlException
            ' Fallback jika stored procedure belum tersedia di basis data
            If ex.Number = 2812 Then
                Try
                    Using cn As New SqlConnection(connstringLive)
                        Using cmd As New SqlCommand("SELECT TOP(1) CASE WHEN IsEnabled=0 THEN 'DENIED_BACKUP' ELSE AccessRole END FROM dbo.BackupOperatorAccess WHERE UserId=@UserId", cn)
                            cmd.Parameters.Add("@UserId", SqlDbType.NVarChar, 50).Value = userId
                            cn.Open()
                            _backupRole = NormalizeBackupRole(cmd.ExecuteScalar())
                        End Using
                    End Using
                Catch fallbackError As SqlException
                    System.Diagnostics.Trace.TraceError("Backup Data role lookup: {0}", fallbackError)
                    _backupRole = ""
                End Try
            Else
                System.Diagnostics.Trace.TraceError("Backup Data role lookup: {0}", ex)
            End If
        End Try

        Context.Items(cacheKey) = _backupRole
        Return _backupRole
    End Function

    ' Memeriksa apakah pengguna memiliki hak akses sah ke modul backup data
    Public Sub EnsureBackupAccess()
        If Session("userid_lintar") Is Nothing OrElse String.IsNullOrWhiteSpace(Session("userid_lintar").ToString()) OrElse
           Session("idlintar") Is Nothing OrElse String.IsNullOrWhiteSpace(Session("idlintar").ToString()) Then
            DenyBackupAccess(401)
            Return
        End If
        Dim roleValue = GetBackupAccessRole()
        If roleValue <> "STAFF_BACKUP" AndAlso roleValue <> "MANAGER_BACKUP" Then DenyBackupAccess(403)
    End Sub

    Public Function IsBackupStaff() As Boolean
        Return String.Equals(GetBackupAccessRole(), "STAFF_BACKUP", StringComparison.Ordinal)
    End Function

    Public Function IsBackupManager() As Boolean
        Return String.Equals(GetBackupAccessRole(), "MANAGER_BACKUP", StringComparison.Ordinal)
    End Function

    ' Wajib Staff: Jika Manager mencoba membuka halaman staf, alihkan ke dashboard
    Public Sub RequireBackupStaff()
        EnsureBackupAccess()
        If Not IsBackupStaff() Then Response.Redirect(GetTabUrl("dashboard", "", "access=denied"))
    End Sub

    ' Wajib Report: Mengizinkan Staff dan Manager untuk membuka laporan ringkasan
    Public Sub RequireBackupReportAccess()
        EnsureBackupAccess()
        If Not IsBackupStaff() AndAlso Not IsBackupManager() Then DenyBackupAccess(403)
    End Sub

    Private Sub DenyBackupAccess(ByVal statusCode As Integer)
        If statusCode = 401 Then
            Session.RemoveAll()
            Response.Redirect("/index.aspx")
        Else
            Response.Redirect("/utama.aspx")
        End If
    End Sub

    ' Mengambil ID operator yang sedang melakukan tindakan untuk audit log
    Public Function BackupRequestedBy() As String
        If Session("idlintar") Is Nothing OrElse String.IsNullOrWhiteSpace(Session("idlintar").ToString()) Then Return "Application"
        Return Session("idlintar").ToString().Trim()
    End Function

    ' =========================================================================================
    ' PROPERTI & FUNGSI BERSAMA (CENTRALIZED HELPERS)
    ' Menghindari duplikasi kode di seluruh modul (Prinsip DRY)
    ' =========================================================================================
    
    ' Mengambil nama basis data aktif dari string koneksi
    Public ReadOnly Property CurrentLiveDbName As String
        Get
            Dim builder As New SqlConnectionStringBuilder(connstringLive)
            Return builder.InitialCatalog
        End Get
    End Property

    ' Mengambil nama basis data cadangan sekunder
    Public ReadOnly Property CurrentBackupDbName As String
        Get
            Return CurrentLiveDbName & "_backup"
        End Get
    End Property

    ' Menerjemahkan kode operasi teknis ke label antarmuka yang seragam
    Public Function OperationText(value As String) As String
        If String.IsNullOrWhiteSpace(value) Then Return "-"
        Select Case value.Trim().ToUpperInvariant()
            Case "BACKUP": Return "Backup"
            Case "RESTORE": Return "Pemulihan"
            Case "EXPORT": Return "Ekspor"
            Case Else: Return value.Trim()
        End Select
    End Function

    ' Menghasilkan HTML badge status rekonsiliasi data per periode akademik
    Public Function VerificationBadge(statusObj As Object, verifiedAtObj As Object) As String
        Dim status As String = If(statusObj Is Nothing OrElse IsDBNull(statusObj), "UNVERIFIED", statusObj.ToString().Trim().ToUpperInvariant())
        Dim tooltip As String = ""
        If verifiedAtObj IsNot Nothing AndAlso Not IsDBNull(verifiedAtObj) Then
            tooltip = " title='Diverifikasi: " & CDate(verifiedAtObj).ToString("dd MMM yyyy HH:mm") & "'"
        End If
        Select Case status
            Case "VERIFIED"
                Return "<span class='label label-success'" & tooltip & "><i class='fa fa-check-circle'></i> Sesuai</span>"
            Case "ARCHIVED"
                Return "<span class='label label-info'" & tooltip & "><i class='fa fa-archive'></i> Terarsip</span>"
            Case "MISMATCH"
                Return "<span class='label label-danger'" & tooltip & "><i class='fa fa-exclamation-triangle'></i> Selisih</span>"
            Case Else
                Return "<span class='label label-default'" & tooltip & "><i class='fa fa-clock-o'></i> Belum Dicek</span>"
        End Select
    End Function

    ' Menghasilkan HTML badge status verifikasi isi baris (SHA-256 + Bucket/Merkle Digest)
    Public Function ContentVerificationBadge(contentStatusObj As Object, mismatchCountObj As Object, contentVerifiedAtObj As Object) As String
        Dim status As String = If(contentStatusObj Is Nothing OrElse IsDBNull(contentStatusObj), "UNVERIFIED", contentStatusObj.ToString().Trim().ToUpperInvariant())
        Dim mismatchCount As Integer = If(mismatchCountObj Is Nothing OrElse IsDBNull(mismatchCountObj), 0, Convert.ToInt32(mismatchCountObj))
        Dim tooltip As String = ""
        If contentVerifiedAtObj IsNot Nothing AndAlso Not IsDBNull(contentVerifiedAtObj) Then
            tooltip = " title='Pemeriksaan isi data: " & CDate(contentVerifiedAtObj).ToString("dd MMM yyyy HH:mm") & "'"
        End If
        Select Case status
            Case "CONTENT_MATCH"
                Return "<span class='label label-success'" & tooltip & "><i class='fa fa-check-square-o'></i> Isi Cocok</span>"
            Case "ARCHIVED"
                Return "<span class='label label-info'" & tooltip & "><i class='fa fa-archive'></i> Terarsip</span>"
            Case "CONTENT_MISMATCH"
                Dim txt As String = If(mismatchCount > 0, mismatchCount.ToString("N0") & " Selisih Baris", "Isi Berbeda")
                Return "<span class='label label-danger'" & tooltip & "><i class='fa fa-exclamation-circle'></i> " & txt & "</span>"
            Case Else
                Return "<span class='label label-default'" & tooltip & "><i class='fa fa-shield'></i> Isi Belum Dicek</span>"
        End Select
    End Function

    ' Menghasilkan HTML badge gabungan verifikasi jumlah mahasiswa dan kesesuaian isi data
    Public Function CombinedVerificationBadge(vStatusObj As Object, cStatusObj As Object, mismatchCountObj As Object, liveObj As Object, backupObj As Object, verifiedAtObj As Object, contentVerifiedAtObj As Object) As String
        Dim vStatus As String = If(vStatusObj Is Nothing OrElse IsDBNull(vStatusObj), "UNVERIFIED", vStatusObj.ToString().Trim().ToUpperInvariant())
        Dim cStatus As String = If(cStatusObj Is Nothing OrElse IsDBNull(cStatusObj), "UNVERIFIED", cStatusObj.ToString().Trim().ToUpperInvariant())
        Dim mismatchCount As Integer = If(mismatchCountObj Is Nothing OrElse IsDBNull(mismatchCountObj), 0, Convert.ToInt32(mismatchCountObj))
        Dim liveCount As Integer = If(liveObj Is Nothing OrElse IsDBNull(liveObj), 0, Convert.ToInt32(liveObj))
        Dim backupCount As Integer = If(backupObj Is Nothing OrElse IsDBNull(backupObj), 0, Convert.ToInt32(backupObj))
        Dim studentDiff As Integer = liveCount - backupCount

        Dim timeParts As New System.Collections.Generic.List(Of String)()
        If verifiedAtObj IsNot Nothing AndAlso Not IsDBNull(verifiedAtObj) Then
            timeParts.Add("Jumlah: " & CDate(verifiedAtObj).ToString("dd MMM yyyy HH:mm"))
        End If
        If contentVerifiedAtObj IsNot Nothing AndAlso Not IsDBNull(contentVerifiedAtObj) Then
            timeParts.Add("Isi: " & CDate(contentVerifiedAtObj).ToString("dd MMM yyyy HH:mm"))
        End If
        Dim tooltip As String = If(timeParts.Count > 0, " title='" & Server.HtmlEncode(String.Join(" | ", timeParts.ToArray())) & "'", "")

        If vStatus = "ARCHIVED" OrElse cStatus = "ARCHIVED" Then
            Return "<span class='label label-info'" & tooltip & "><i class='fa fa-archive'></i> Terarsip</span>"
        End If

        If cStatus = "CONTENT_MISMATCH" Then
            Dim txt As String = If(mismatchCount > 0, mismatchCount.ToString("N0") & " Selisih Baris", "Isi Berbeda")
            Dim html As String = "<span class='label label-danger'" & tooltip & "><i class='fa fa-exclamation-circle'></i> " & txt & "</span>"
            If studentDiff <> 0 Then
                Dim signTxt As String = If(studentDiff > 0, "+" & studentDiff.ToString("N0"), studentDiff.ToString("N0"))
                html &= "<div class='small text-danger' style='margin-top: 3px; font-size: 11px;'>Selisih mahasiswa: " & signTxt & "</div>"
            End If
            Return html
        End If

        If vStatus = "MISMATCH" Then
            Dim signTxt As String = If(studentDiff > 0, "+" & studentDiff.ToString("N0"), studentDiff.ToString("N0"))
            Dim html As String = "<span class='label label-danger'" & tooltip & "><i class='fa fa-exclamation-triangle'></i> Selisih Jumlah (" & signTxt & " mhs)</span>"
            If cStatus = "UNVERIFIED" Then
                html &= "<div class='small text-muted' style='margin-top: 3px; font-size: 11px;'>Isi belum dicek</div>"
            End If
            Return html
        End If

        If vStatus = "VERIFIED" AndAlso cStatus = "CONTENT_MATCH" Then
            Return "<span class='label label-success'" & tooltip & "><i class='fa fa-check-circle'></i> Isi &amp; Jumlah Cocok</span>"
        End If

        If cStatus = "CONTENT_MATCH" Then
            Return "<span class='label label-success'" & tooltip & "><i class='fa fa-check-square-o'></i> Isi Cocok</span>"
        End If

        If vStatus = "VERIFIED" Then
            Return "<span class='label label-default'" & tooltip & "><i class='fa fa-shield'></i> Jumlah Cocok &bull; Isi Belum Dicek</span>"
        End If

        Return "<span class='label label-default'" & tooltip & "><i class='fa fa-clock-o'></i> Belum Dicek</span>"
    End Function

    ' Mengambil ringkasan inventaris per periode beserta kolom integritas isi SHA-256 (kompatibel sebelum & sesudah migrasi SQL)
    Public Function GetInventorySummaryData(Optional thAkdkFilter As String = "") As DataTable
        Dim data As New DataTable()
        Dim hasFilter As Boolean = Not String.IsNullOrWhiteSpace(thAkdkFilter)
        Dim whereExtra As String = If(hasFilter, " AND p.ThAkdk=@ThAkdk", "")
        Dim sqlExtended As String = "SELECT p.ThAkdk, p.StudentCount AS BackupStudents, ISNULL(p.LiveStudentCount,0) AS LiveStudentCount, p.LatestStudentCount, ISNULL(p.VerificationStatus,'UNVERIFIED') AS VerificationStatus, p.VerifiedAt, p.UpdatedAt, ISNULL(p.ContentStatus,'UNVERIFIED') AS ContentStatus, ISNULL(p.ContentMismatchCount,0) AS ContentMismatchCount, p.ContentVerifiedAt, p.ContentDigest FROM dbo.BackupAgentPeriodInventory p JOIN dbo.BackupAgentNode a ON a.AgentId=p.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1" & whereExtra & " ORDER BY p.ThAkdk DESC"
        Dim sqlLegacy As String = "SELECT p.ThAkdk, p.StudentCount AS BackupStudents, ISNULL(p.LiveStudentCount,0) AS LiveStudentCount, p.LatestStudentCount, ISNULL(p.VerificationStatus,'UNVERIFIED') AS VerificationStatus, p.VerifiedAt, p.UpdatedAt, 'UNVERIFIED' AS ContentStatus, 0 AS ContentMismatchCount, CAST(NULL AS DATETIME2(0)) AS ContentVerifiedAt, CAST(NULL AS CHAR(64)) AS ContentDigest FROM dbo.BackupAgentPeriodInventory p JOIN dbo.BackupAgentNode a ON a.AgentId=p.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1" & whereExtra & " ORDER BY p.ThAkdk DESC"

        Using cn As New SqlConnection(connstringLive)
            Try
                Using cmd As New SqlCommand(sqlExtended, cn)
                    If hasFilter Then cmd.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = thAkdkFilter.Trim()
                    Using ad As New SqlDataAdapter(cmd)
                        ad.Fill(data)
                    End Using
                End Using
            Catch ex As SqlException
                data.Clear()
                Using cmd As New SqlCommand(sqlLegacy, cn)
                    If hasFilter Then cmd.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = thAkdkFilter.Trim()
                    Using ad As New SqlDataAdapter(cmd)
                        ad.Fill(data)
                    End Using
                End Using
            End Try
        End Using
        Return data
    End Function

    ' Mengambil status job verifikasi isi (SHA-256) terbaru untuk indikator UI & polling
    Public Function GetLatestContentVerificationJob() As DataRow
        Dim dt As New DataTable()
        Try
            Dim sql As String = "SELECT TOP(1) j.VerificationId, j.TargetThAkdk, j.Status, j.RequestedBy, j.MatchedTables, j.MismatchedTables, j.TotalDiffRows, j.ProgressMessage, j.ErrorMessage, j.CreatedAt, j.StartedAt, j.CompletedAt FROM dbo.BackupContentVerificationJob j JOIN dbo.BackupAgentNode a ON a.AgentId=j.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1 ORDER BY j.CreatedAt DESC"
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand(sql, cn)
                    Using ad As New SqlDataAdapter(cmd)
                        ad.Fill(dt)
                    End Using
                End Using
            End Using
            If dt.Rows.Count > 0 Then Return dt.Rows(0)
        Catch ex As SqlException
        End Try
        Return Nothing
    End Function

    ' Mengambil ringkasan digest level-1 per tabel untuk satu periode (dari verifikasi terbaru pada periode tsb)
    Public Function GetContentVerificationPeriodTables(thAkdk As String) As DataTable
        Dim dt As New DataTable()
        Try
            Dim sql As String = ";WITH LatestPerTable AS (SELECT p.*, ROW_NUMBER() OVER(PARTITION BY p.TableName ORDER BY p.VerifiedAt DESC) AS rn FROM dbo.BackupContentVerificationPeriod p JOIN dbo.BackupAgentNode a ON a.AgentId=p.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1 AND p.ThAkdk=@ThAkdk) SELECT VerificationId, ThAkdk, TableName, LiveRowCount, BackupRowCount, LiveDigest, BackupDigest, Status, MismatchRowCount, VerifiedAt FROM LatestPerTable WHERE rn=1 ORDER BY CASE TableName WHEN 'tbio01' THEN 1 WHEN 'treg' THEN 2 WHEN 'tkrs06' THEN 3 WHEN 't_absensi14' THEN 4 ELSE 5 END"
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand(sql, cn)
                    cmd.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = thAkdk.Trim()
                    Using ad As New SqlDataAdapter(cmd)
                        ad.Fill(dt)
                    End Using
                End Using
            End Using
        Catch ex As SqlException
        End Try
        Return dt
    End Function

    ' Mengambil daftar baris yang berbeda (level-3 Merkle diff) untuk suatu periode atau seluruh periode terbaru
    Public Function GetContentVerificationDiffRows(Optional thAkdk As String = "", Optional maxRows As Integer = 200) As DataTable
        Dim dt As New DataTable()
        Try
            Dim hasTa As Boolean = Not String.IsNullOrWhiteSpace(thAkdk)
            Dim sql As String
            If hasTa Then
                sql = "SELECT TOP(" & maxRows & ") d.ThAkdk, d.TableName, RTRIM(d.Nim1) AS Nim1, d.RowKey, d.DiffType, d.LiveRowHash, d.BackupRowHash, d.LivePreviewJson, d.BackupPreviewJson, d.CreatedAt FROM dbo.BackupContentVerificationDiff d JOIN (SELECT TOP(1) p.VerificationId FROM dbo.BackupContentVerificationPeriod p JOIN dbo.BackupAgentNode a ON a.AgentId=p.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1 AND p.ThAkdk=@ThAkdk ORDER BY p.VerifiedAt DESC) latest ON latest.VerificationId=d.VerificationId WHERE d.ThAkdk=@ThAkdk ORDER BY d.TableName, d.Nim1, d.RowKey"
            Else
                sql = "SELECT TOP(" & maxRows & ") d.ThAkdk, d.TableName, RTRIM(d.Nim1) AS Nim1, d.RowKey, d.DiffType, d.LiveRowHash, d.BackupRowHash, d.LivePreviewJson, d.BackupPreviewJson, d.CreatedAt FROM dbo.BackupContentVerificationDiff d JOIN (SELECT TOP(1) j.VerificationId FROM dbo.BackupContentVerificationJob j JOIN dbo.BackupAgentNode a ON a.AgentId=j.AgentId WHERE a.IsPrimary=1 AND a.IsEnabled=1 AND j.Status='SUCCESS' ORDER BY j.CompletedAt DESC) latest ON latest.VerificationId=d.VerificationId ORDER BY d.ThAkdk DESC, d.TableName, d.Nim1, d.RowKey"
            End If
            Using cn As New SqlConnection(connstringLive)
                Using cmd As New SqlCommand(sql, cn)
                    If hasTa Then cmd.Parameters.Add("@ThAkdk", SqlDbType.Char, 5).Value = thAkdk.Trim()
                    Using ad As New SqlDataAdapter(cmd)
                        ad.Fill(dt)
                    End Using
                End Using
            End Using
        Catch ex As SqlException
        End Try
        Return dt
    End Function

    Public Function DiffTypeBadge(diffTypeObj As Object) As String
        Dim dt As String = If(diffTypeObj Is Nothing OrElse IsDBNull(diffTypeObj), "", diffTypeObj.ToString().Trim().ToUpperInvariant())
        Select Case dt
            Case "MISSING_IN_BACKUP"
                Return "<span class='label label-warning'><i class='fa fa-minus-circle'></i> Hilang di Backup</span>"
            Case "EXTRA_IN_BACKUP"
                Return "<span class='label label-info'><i class='fa fa-plus-circle'></i> Ekstra di Backup</span>"
            Case "CONTENT_MISMATCH"
                Return "<span class='label label-danger'><i class='fa fa-pencil-square-o'></i> Isi Berbeda</span>"
            Case Else
                Return "<span class='label label-default'>" & Server.HtmlEncode(dt) & "</span>"
        End Select
    End Function

    ' Membandingkan kolom-kolom JSON antara baris aktif dan baris backup agar operator langsung melihat kolom yang berubah
    Public Function FormatPreviewDiffHtml(liveJsonObj As Object, backupJsonObj As Object, diffTypeObj As Object) As String
        Dim liveJson As String = If(liveJsonObj Is Nothing OrElse IsDBNull(liveJsonObj), "", liveJsonObj.ToString().Trim())
        Dim backupJson As String = If(backupJsonObj Is Nothing OrElse IsDBNull(backupJsonObj), "", backupJsonObj.ToString().Trim())
        Dim diffType As String = If(diffTypeObj Is Nothing OrElse IsDBNull(diffTypeObj), "", diffTypeObj.ToString().Trim().ToUpperInvariant())
        Dim ser As New System.Web.Script.Serialization.JavaScriptSerializer()
        Dim liveMap As System.Collections.Generic.Dictionary(Of String, Object) = Nothing
        Dim backupMap As System.Collections.Generic.Dictionary(Of String, Object) = Nothing
        Try
            If Not String.IsNullOrWhiteSpace(liveJson) Then liveMap = ser.Deserialize(Of System.Collections.Generic.Dictionary(Of String, Object))(liveJson)
        Catch
        End Try
        Try
            If Not String.IsNullOrWhiteSpace(backupJson) Then backupMap = ser.Deserialize(Of System.Collections.Generic.Dictionary(Of String, Object))(backupJson)
        Catch
        End Try

        If diffType = "CONTENT_MISMATCH" AndAlso liveMap IsNot Nothing AndAlso backupMap IsNot Nothing Then
            Dim changes As New System.Collections.Generic.List(Of String)()
            Dim allKeys As New System.Collections.Generic.HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
            For Each k In liveMap.Keys : allKeys.Add(k) : Next
            For Each k In backupMap.Keys : allKeys.Add(k) : Next
            For Each k In allKeys
                Dim lv As String = If(liveMap.ContainsKey(k) AndAlso liveMap(k) IsNot Nothing, Convert.ToString(liveMap(k)), "<NULL>")
                Dim bv As String = If(backupMap.ContainsKey(k) AndAlso backupMap(k) IsNot Nothing, Convert.ToString(backupMap(k)), "<NULL>")
                If Not String.Equals(lv, bv, StringComparison.Ordinal) Then
                    changes.Add("<div style='margin-bottom:3px;'><strong>" & Server.HtmlEncode(k) & ":</strong> <span class='text-primary'>Aktif='" & Server.HtmlEncode(lv) & "'</span> &rarr; <span class='text-danger'>Backup='" & Server.HtmlEncode(bv) & "'</span></div>")
                End If
            Next
            If changes.Count > 0 Then Return String.Join("", changes.ToArray())
        End If

        Dim sourceMap = If(liveMap IsNot Nothing, liveMap, backupMap)
        If sourceMap IsNot Nothing AndAlso sourceMap.Count > 0 Then
            Dim parts As New System.Collections.Generic.List(Of String)()
            Dim idx As Integer = 0
            For Each kvp In sourceMap
                If idx >= 6 Then Exit For
                Dim v As String = If(kvp.Value Is Nothing, "NULL", Convert.ToString(kvp.Value))
                parts.Add("<span><strong>" & Server.HtmlEncode(kvp.Key) & ":</strong> " & Server.HtmlEncode(v) & "</span>")
                idx += 1
            Next
            Return "<div class='text-muted' style='font-size:11px;'>" & String.Join(" &bull; ", parts.ToArray()) & "</div>"
        End If
        Return "<span class='text-muted'>-</span>"
    End Function

    ' =========================================================================================
    ' SISTEM OBFUSKASI / HASH ROUTING TAB & SEKSI
    ' Menyamarkan nama modul pada URL query string menggunakan hash kriptografis 16-karakter
    ' agar nama tab internal tidak tampak secara kasat mata oleh pengguna.
    ' =========================================================================================
    Private Const TabHashSalt As String = "unt4r_b4ckup_2026"

    Public Function ComputeFastHash(value As String) As String
        If String.IsNullOrWhiteSpace(value) Then Return ""
        Using md5 As System.Security.Cryptography.MD5 = System.Security.Cryptography.MD5.Create()
            Dim bytes As Byte() = System.Text.Encoding.UTF8.GetBytes(value.Trim().ToLowerInvariant() & "_" & TabHashSalt)
            Dim hashBytes As Byte() = md5.ComputeHash(bytes)
            Dim sb As New System.Text.StringBuilder(16)
            For i As Integer = 0 To 7
                sb.Append(hashBytes(i).ToString("x2"))
            Next
            Return sb.ToString()
        End Using
    End Function

    Public Function GetTabHash(tabName As String) As String
        Dim normalized = ResolveTabName(tabName)
        Select Case normalized
            Case "dashboard": Return "cb5ba34f3607ca5c"
            Case "backup": Return "c673b9e703314af4"
            Case "pemulihan": Return "f8f20e8b205d73ce"
            Case "riwayat": Return "0772d571253c7e42"
            Case "operator": Return "2eb7f6f4104b0e43"
            Case "ekspor": Return "7dc686f48955594a"
            Case "summary": Return "cf8e6d83af216791"
            Case Else: Return ComputeFastHash(normalized)
        End Select
    End Function

    Public Function ResolveTabName(input As String) As String
        If String.IsNullOrWhiteSpace(input) Then Return "dashboard"
        Dim clean = input.Trim().ToLowerInvariant()
        Select Case clean
            Case "dashboard", "statistik", "benchmark", "cb5ba34f3607ca5c": Return "dashboard"
            Case "backup", "c673b9e703314af4": Return "backup"
            Case "pemulihan", "restore", "f8f20e8b205d73ce": Return "pemulihan"
            Case "riwayat", "history", "0772d571253c7e42": Return "riwayat"
            Case "operator", "operators", "2eb7f6f4104b0e43": Return "operator"
            Case "ekspor", "export", "7dc686f48955594a": Return "ekspor"
            Case "summary", "summary-report", "laporan", "cf8e6d83af216791": Return "summary"
        End Select
        Return "dashboard"
    End Function

    Public Function GetSectionHash(sectionName As String) As String
        Dim normalized = ResolveSectionName(sectionName)
        Select Case normalized
            Case "otomatis": Return "c6cecdd7e984201b"
            Case "tahun": Return "0421b6d310badcc0"
            Case "active": Return "af0637e461a14601"
            Case "history": Return "eda1c97168bdd54e"
            Case "reconciliation": Return "6b43135689a0677b"
            Case "ta": Return "71d7c3da0626bb7f"
            Case "nim": Return "8195aa77091f5e1d"
            Case Else: Return ComputeFastHash(normalized)
        End Select
    End Function

    Public Function ResolveSectionName(input As String) As String
        If String.IsNullOrWhiteSpace(input) Then Return ""
        Dim clean = input.Trim().ToLowerInvariant()
        Select Case clean
            Case "otomatis", "c6cecdd7e984201b": Return "otomatis"
            Case "tahun", "0421b6d310badcc0": Return "tahun"
            Case "active", "af0637e461a14601": Return "active"
            Case "history", "eda1c97168bdd54e": Return "history"
            Case "reconciliation", "6b43135689a0677b": Return "reconciliation"
            Case "ta", "71d7c3da0626bb7f": Return "ta"
            Case "nim", "8195aa77091f5e1d": Return "nim"
        End Select
        Return clean
    End Function

    Public Function GetTabUrl(tabName As String, Optional sectionName As String = "", Optional extraParams As String = "") As String
        Dim resolvedTab = ResolveTabName(tabName)
        Dim hashTab = GetTabHash(resolvedTab)
        Dim url As String = "index.aspx?tab=" & hashTab
        If Not String.IsNullOrWhiteSpace(sectionName) Then
            Dim hashSec = GetSectionHash(sectionName)
            url &= "&section=" & hashSec
        End If
        If Not String.IsNullOrWhiteSpace(extraParams) Then
            url &= "&" & extraParams.TrimStart("&"c, "?"c)
        End If
        Return url
    End Function


</script>
