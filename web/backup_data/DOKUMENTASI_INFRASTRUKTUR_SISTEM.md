# DOKUMENTASI ARSITEKTUR & INFRASTRUKTUR SISTEM
## Sistem Manajemen Backup & Pemulihan Data Historis Terdistribusi (LINTAR)

---

### DAFTAR ISI
1. [Ringkasan Eksekutif & Filosofi Desain](#1-ringkasan-eksekutif--filosofi-desain)
2. [Topologi Jaringan & Arsitektur Fisik (3-Tier)](#2-topologi-jaringan--arsitektur-fisik-3-tier)
3. [Komponen Web Tier (ASP.NET Web Forms)](#3-komponen-web-tier-aspnet-web-forms)
4. [Komponen API Gateway (agent.aspx)](#4-komponen-api-gateway-agentaspx)
5. [Komponen Backup Worker Node (BackupAgent.ps1)](#5-komponen-backup-worker-node-backupagentps1)
6. [Arsitektur Database Tier & Kamus Data](#6-arsitektur-database-tier--kamus-data)
7. [Katalog 18 Stored Procedures](#7-katalog-18-stored-procedures)
8. [Mekanisme Fault-Tolerance & Verifikasi Integritas Data](#8-mekanisme-fault-tolerance--verifikasi-integritas-data)
9. [Panduan Konfigurasi & Deployment Production](#9-panduan-konfigurasi--deployment-production)

---

### 1. RINGKASAN EKSEKUTIF & FILOSOFI DESAIN

Sistem **LINTAR Backup Data** dirancang untuk memecahkan permasalahan beban transaksi basis data akademik (*LINTAR*) akibat akumulasi data historis puluhan tahun. Data mahasiswa, registrasi, KRS, dan absensi pada tahun akademik terdahulu tetap harus tersedia untuk keperluan akreditasi, ijazah, dan audit akademik, namun tidak boleh membebani performa operasional harian.

#### Mengapa Memilih Model Agen Terdistribusi (Hybrid Pull Model)?
Bukan menggunakan *Linked Server* atau *Direct Remote SQL Connection*, sistem ini menggunakan pendekatan **Autonomous Worker Agent (Pull Model)**:

```mermaid
flowchart LR
    subgraph ServerPusat["Server Pusat (LINTAR Intranet)"]
        WebAdmin["Web UI (ASP.NET)"]
        APIGw["API Gateway (agent.aspx)"]
        ActiveDB[("Database Aktif\ndec_dummy")]
    end

    subgraph NodeBackup["Node Backup (Secondary Server / Laptop)"]
        AgentPS["Worker Agent (PowerShell Engine)"]
        BackupDB[("Database Backup\ndec_dummy_backup")]
        StorageBAK["Storage File .BAK"]
    end

    WebAdmin -->|Kelola Antrean & Pantau| ActiveDB
    APIGw -->|Query Data Akademik & Status| ActiveDB
    AgentPS -->|"1. Poll Job & Pull Data (HTTPS/HTTP Port 80/443)"| APIGw
    AgentPS -->|"2. Batch Insert & Atomic MERGE"| BackupDB
    AgentPS -->|"3. Export & RESTORE VERIFYONLY"| StorageBAK
```

**Keunggulan Desain Ini:**
1. **Keamanan Port Basis Data (Zero Incoming Port):** Server Pusat tidak perlu membuka port SQL Server (1433) ke jaringan luar. Node laptop/server backup hanya melakukan koneksi keluar (*outbound call*) melalui HTTP/HTTPS ke Web API.
2. **Isolasi Beban IO & Memori:** Kompresi file `.bak`, perhitungan checksum data, dan transformasi relasional dilakukan oleh prosesor dan memori pada node backup sekunder, menjaga CPU server utama tetap stabil.
3. **Resiliensi Jaringan Lemah:** Menggunakan mekanisme antrean (*queue-based*) dengan *batch chunking* (500 records) dan *distributed leasing*, sehingga jika koneksi jaringan terputus tiba-tiba, proses tidak merusak integritas basis data (*fail-safe*).

---

### 2. TOPOLOGI JARINGAN & ARSITEKTUR FISIK (3-TIER)

```mermaid
flowchart TD
    subgraph Tier1["Tier 1: Client & Administrator Presentation"]
        UserBrowser["Web Browser (Admin / Operator LINTAR)"]
    end

    subgraph Tier2["Tier 2: Web Server & Gateway (IIS 10 / Windows Server)"]
        IIS["Internet Information Services (IIS 10)"]
        WebForms["ASP.NET Web Forms 4.8 (.aspx / .ascx)"]
        APIAgent["API Endpoint (agent.aspx)"]
        AuthModule["Token Auth Module (SHA-256 Validated)"]
    end

    subgraph Tier3A["Tier 3A: Production Database Server"]
        SQLProd[("SQL Server Enterprise / Standard")]
        ProdDB["Database Aktif (dec_dummy / DB_LINTAR)"]
    end

    subgraph Tier3B["Tier 3B: Autonomous Secondary Node (Laptop / Storage Server)"]
        PSHost["PowerShell 5.1/7 Runtime"]
        AgentScript["BackupAgent.ps1 (Daemon / Task Scheduler)"]
        SQLBackup[("SQL Server Localhost")]
        LocalDB["Database Backup (dec_dummy_backup)"]
        DiskBackup["Local Storage (D:\BackupLINTAR\*.bak)"]
    end

    UserBrowser -->|"HTTP / HTTPS (Port 80/443)"| IIS
    IIS --> WebForms
    IIS --> APIAgent
    APIAgent --> AuthModule
    WebForms -->|"ADO.NET (Port 1433 Internal)"| ProdDB
    APIAgent -->|"ADO.NET / Stored Procedures"| ProdDB

    AgentScript -->|"Heartbeat & Pull Data (HTTP Port 80/443)"| APIAgent
    AgentScript -->|"Local SQL Connection (Port 1433 Local)"| LocalDB
    AgentScript -->|"File IO (Streaming Write)"| DiskBackup
```

#### Spesifikasi Protokol & Parameter Jaringan:
* **Komunikasi Agent ke API:** REST-like HTTP POST dengan header otentikasi wajib `X-Backup-Agent-Key`.
* **Ukuran Payload Data:** Dipotong dalam batch berukuran tetap (`$BatchSize = 500` mahasiswa per permintaan) untuk membatasi konsumsi memori IIS.
* **Interval Heartbeat:** Setiap 30 detik untuk memperbarui status liveness agent pada tabel `backup_agent_registry`.
* **Distributed Lease Duration:** 5 menit (300 detik). Jika agent mati tanpa lapor, server secara otomatis mencabut lease agar job dapat di-recover.

---

### 3. KOMPONEN WEB TIER (ASP.NET WEB FORMS)

Modul web diletakkan di bawah path `backup_data/` pada aplikasi LINTAR 2022. Komponen ini dirancang menggunakan arsitektur modular **User Control (`.ascx`)** yang dipanggil secara dinamis oleh master controller `default.aspx`.

```
z:\lintar2022\backup_data\
├── default.aspx / .cs            (Master Controller & Tab Router)
├── api\
│   └── agent.aspx / .cs          (Gateway API Penghubung Agent)
├── controls\
│   ├── statistik.ascx / .cs      (Dashboard, Realtime Status & Rekonsiliasi Per Periode)
│   ├── backup_wizard.ascx / .cs  (Form Antrean Pencadangan Data Baru)
│   ├── pemulihan_wizard.ascx/.cs (Form Pemulihan Granular & On-Demand)
│   ├── riwayat_antrean.ascx / .cs(Audit Trail, Monitor Progres & Kontrol Antrean)
│   ├── summary_report.ascx / .cs (Laporan Audit Hasil Sinkronisasi Read-Only)
│   ├── operator_manajemen.ascx   (Manajemen Hak Akses & Role Operator)
│   └── ekspor_bak.ascx / .cs     (Orkestrasi Pembuatan File Fisik .BAK)
└── App_Code\
    ├── DatabaseHelper.cs         (Koneksi SQL, Eksekusi SP & Manajemen Transaksi)
    ├── BackupAuthHelper.cs       (Validasi Token SHA-256 & Session Operator)
    └── SecurityAuditHelper.cs    (Pencatatan Audit Trail Akses Pengguna)
```

#### Rincian Modul & Tanggung Jawab Teknis:
1. **`statistik.ascx` (Pusat Monitoring & Rekonsiliasi):**
   * Menampilkan metrik global: Total Data Terbackup, Antrean Berjalan, Status Agent Aktif, dan Riwayat Terakhir.
   * **Pusat Rekonsiliasi & Sinkronisasi Data per Periode:** Menampilkan tabel seluruh Tahun Akademik (misal 20201, 20202, dst.) yang dilengkapi status audit (`VERIFIED`, `ARCHIVED`, `MISMATCH`), tombol **Verifikasi On-Demand**, dan tombol **Sinkronkan Sekarang** (terproteksi hak akses role `STAFF_BACKUP` / `ADMIN_BACKUP`). Dilengkapi pagination dinamis 10 baris.
2. **`backup_wizard.ascx`:**
   * Antarmuka pemilihan parameter pencadangan: Berdasarkan Tahun Akademik (`th_akademik`), Program Studi, atau NIM Spesifik.
   * Memvalidasi ketersediaan data sebelum memasukkan perintah ke dalam tabel antrean `backup_queue` via stored procedure `sp_backup_enqueue_job`.
3. **`pemulihan_wizard.ascx`:**
   * Antarmuka pemulihan data dari node backup kembali ke database operasional.
   * Mendukung skenario pemulihan menyeluruh per periode maupun pemulihan selektif (*on-demand single student* untuk keperluan legalisir ijazah).
4. **`riwayat_antrean.ascx`:**
   * Monitor status antrean secara *real-time* (`PENDING`, `IN_PROGRESS`, `COMPLETED`, `FAILED`, `CANCELLED`).
   * Tombol intervensi operator: **Batalkan Job** atau **Coba Lagi (Retry)**.
5. **`summary_report.ascx`:**
   * Modul laporan audit murni (*Read-Only*). Menyediakan filter rentang tanggal pencadangan yang saling mengunci (*date range validation*).
   * Paging 5 data pada rincian log mahasiswa untuk mencegah penurunan performa rendering tabel web.
6. **`operator_manajemen.ascx`:**
   * Pengelolaan hak akses operator pencadangan berbasis User ID LINTAR. Mendukung role: `ADMIN_BACKUP`, `STAFF_BACKUP`, dan `AUDITOR_BACKUP`.
7. **`ekspor_bak.ascx`:**
   * Memicu instruksi pembuatan file fisik `.bak` pada SQL Server node backup dengan verifikasi checksum biner.

---

### 4. KOMPONEN API GATEWAY (`agent.aspx`)

File `agent.aspx` berfungsi sebagai pintu gerbang komunikasi (*API Gateway*) antara script `BackupAgent.ps1` dan basis data pusat.

#### Mekanisme Otentikasi:
Setiap permintaan HTTP POST dari agent wajib menyertakan header:
```http
POST /backup_data/api/agent.aspx HTTP/1.1
Host: lintar.tarumanagara.ac.id
X-Backup-Agent-Key: A9zK2mP7vX1qR8wT4bY6uC3fJ8kL5nM0
Content-Type: application/json
```
Di sisi server (`agent.aspx.cs`), token ini di-hash menggunakan algoritma **SHA-256** dan divalidasi ke database via `sp_backup_auth_validate_agent`. Jika token tidak cocok atau agent berstatus non-aktif, sistem mengembalikan status HTTP `401 Unauthorized`.

#### Matriks Aksi API (15 Endpoint Actions):

| No | Nilai Parameter `action` | Method | Parameter Utama | Deskripsi Teknis |
|:---|:-------------------------|:------:|:----------------|:-----------------|
| 1 | `ping` | POST | - | Pengujian handshake dasar konektivitas |
| 2 | `heartbeat` | POST | `agent_name`, `metrics` | Memperbarui `LastSeenAt` dan utilitas disk/memori agent |
| 3 | `fetch-next-job` | POST | `agent_name` | Mengambil 1 job tertua berstatus `PENDING` via `sp_backup_agent_fetch_job` |
| 4 | `renew-lease` | POST | `job_id`, `lease_token` | Memperpanjang masa sewa job sebesar 5 menit agar tidak di-reclaim server |
| 5 | `report-progress` | POST | `job_id`, `percent`, `msg` | Memperbarui baris progres di tabel `backup_queue` |
| 6 | `fetch-mahasiswa-batch` | POST | `job_id`, `batch_size`, `offset` | Mengambil daftar 500 NIM target untuk periode terkait |
| 7 | `fetch-data-batch` | POST | `nims[]`, `table_name` | Mengekstraksi rekaman akademik aktif (`tbio01`, `treg`, `tkrs06`, `t_absensi14`) |
| 8 | `fetch-restore-batch` | POST | `nims[]`, `table_name` | Mengekstraksi data dari node backup untuk dipulihkan ke aktif |
| 9 | `update-job-status` | POST | `job_id`, `status`, `error` | Mengubah status akhir job (`COMPLETED` atau `FAILED`) |
| 10 | `verify-reconciliation` | POST | `th_akademik` | Menjalankan audit rekonsiliasi data aktif vs backup via `sp_backup_verify_reconciliation` |
| 11 | `report-backup-file` | POST | `job_id`, `file_name`, `size`, `checksum` | Mencatat metadata file fisik `.bak` yang berhasil digenerate |
| 12 | `log-execution` | POST | `job_id`, `level`, `message` | Menulis entri log terperinci ke tabel `backup_execution_logs` |
| 13 | `update-mahasiswa-status`| POST | `job_id`, `nim`, `status` | Menandai status per mahasiswa di `backup_queue_detail` (`DONE`/`FAILED`) |
| 14 | `check-cancelled` | POST | `job_id` | Memeriksa apakah job telah dibatalkan oleh operator dari Web UI |
| 15 | `get-agent-config` | POST | `agent_name` | Mengambil parameter konfigurasi runtime terbaru dari server |

---

### 5. KOMPONEN BACKUP WORKER NODE (`BackupAgent.ps1`)

Worker Agent dibangun menggunakan PowerShell 5.1/7 sebagai service engine yang berjalan di node backup (laptop/server sekunder).

```mermaid
sequenceDiagram
    autonumber
    participant Agent as BackupAgent.ps1 (Laptop)
    participant API as agent.aspx (Server LINTAR)
    participant DBProd as dec_dummy (DB Aktif)
    participant DBLocal as dec_dummy_backup (DB Laptop)

    loop Setiap 30 Detik
        Agent->>API: Heartbeat (metrics CPU & Disk)
        API->>DBProd: Update LastSeenAt di backup_agent_registry
    end

    Agent->>API: fetch-next-job (X-Backup-Agent-Key)
    API->>DBProd: sp_backup_agent_fetch_job (Lock Lease 5 Menit)
    DBProd-->>API: Data Job (ID, th_akademik, tipe)
    API-->>Agent: JSON Response (Job Info)

    loop Setiap Batch 500 Mahasiswa
        Agent->>API: fetch-mahasiswa-batch (batch=500, offset=N)
        API->>DBProd: Query Mahasiswa treg & tbio01
        DBProd-->>API: 500 NIMs
        API-->>Agent: 500 NIMs

        Agent->>API: fetch-data-batch (tbio01, treg, tkrs06, t_absensi14)
        API->>DBProd: Extract Data Relasional
        DBProd-->>API: Data Rows (JSON)
        API-->>Agent: Data Rows

        Agent->>DBLocal: BEGIN TRANSACTION
        Agent->>DBLocal: SqlBulkCopy ke #BackupStage (Memory/TempDB)
        Agent->>DBLocal: MERGE dari #BackupStage ke Tabel Fisik
        Agent->>DBLocal: COMMIT TRANSACTION

        Agent->>API: update-mahasiswa-status (Batch Status DONE)
        Agent->>API: renew-lease (Job ID, Lease Token)
    end

    Agent->>API: verify-reconciliation (th_akademik)
    API->>DBProd: sp_backup_verify_reconciliation
    DBProd-->>API: VERIFIED MATCH
    API-->>Agent: Rekonsiliasi Valid

    Agent->>API: update-job-status (COMPLETED)
```

#### Struktur Fungsi Internal `BackupAgent.ps1` (23 Fungsi Moduler):
1. **Core Runtime:** `Write-AgentLog`, `Get-AgentConfig`, `Test-ServerConnectivity`, `Send-Heartbeat`.
2. **Job Coordination:** `Fetch-NextJob`, `Renew-JobLease`, `Report-JobProgress`, `Check-JobCancellation`, `Complete-Job`, `Fail-Job`.
3. **Data Pipeline Execution:** `Execute-BackupJob`, `Execute-RestoreJob`, `Process-MahasiswaChunk`, `Get-MahasiswaBatch`, `Get-AcademicDataBatch`.
4. **Database Operations (Local SQL):** `Open-LocalDbConnection`, `BulkInsert-StageData`, `Merge-StageToTarget`, `Update-LocalSyncIndex`.
5. **Physical Backup (.BAK) Engine:** `Export-DatabaseBak`, `Test-DatabaseBak`, `Calculate-FileChecksum`, `Send-BackupMetadata`.

---

### 6. ARSITEKTUR DATABASE TIER & KAMUS DATA

#### A. 7 Tabel Manajemen Kontrol (Database Aktif `dec_dummy`)

```mermaid
erDiagram
    backup_agent_registry ||--o{ backup_queue : "processes"
    backup_operator_role ||--o{ backup_queue : "triggers"
    backup_queue ||--o{ backup_queue_detail : "contains"
    backup_queue ||--o{ backup_execution_logs : "records"
    backup_reconciliation_summary ||--o{ backup_reconciliation_history : "logs"

    backup_queue {
        bigint job_id PK
        varchar job_type
        varchar th_akademik
        varchar status
        int total_mahasiswa
        int processed_mahasiswa
        varchar lease_agent
        datetime lease_expiry
    }

    backup_queue_detail {
        bigint detail_id PK
        bigint job_id FK
        varchar nim
        varchar status
        int row_count_tbio01
        int row_count_treg
        int row_count_tkrs06
        int row_count_absensi
    }

    backup_agent_registry {
        int agent_id PK
        varchar agent_name
        varchar token_hash
        varchar ip_address
        varchar status
        datetime last_seen_at
    }

    backup_operator_role {
        int role_id PK
        varchar user_id
        varchar role_name
        bit is_active
    }

    backup_execution_logs {
        bigint log_id PK
        bigint job_id FK
        varchar log_level
        varchar message
        datetime created_at
    }

    backup_reconciliation_summary {
        varchar th_akademik PK
        int active_mahasiswa_count
        int backup_mahasiswa_count
        varchar audit_status
        datetime last_verified_at
    }

    backup_reconciliation_history {
        bigint history_id PK
        varchar th_akademik
        int diff_count
        varchar details
        datetime checked_at
    }
```

#### B. 4 Tabel Entitas Akademik yang Di-backup (Database Backup `dec_dummy_backup`)
1. **`tbio01` (Biodata Pokok Mahasiswa):** Menyimpan identitas tunggal mahasiswa (`nim1`, `nama`, `kd_prodi`, `th_masuk`, status kewarganegaraan, dll).
2. **`treg` (Registrasi Semester):** Menyimpan status registrasi mahasiswa per semester (`nim1`, `th_akademik`, status aktif/cuti/keluar).
3. **`tkrs06` (Kartu Rencana Studi & Nilai):** Menyimpan riwayat mata kuliah yang diambil mahasiswa, jumlah SKS, kelas, dan nilai huruf/mutu per semester.
4. **`t_absensi14` (Presensi Perkuliahan):** Menyimpan riwayat tatap muka perkuliahan dan kehadiran mahasiswa tiap pertemuan.

---

### 7. KATALOG 18 STORED PROCEDURES

Seluruh transaksi manipulasi data dan orkestrasi status dieksekusi melalui **Stored Procedures** terkompilasi pada SQL Server untuk memastikan performa tinggi dan pencegahan serangan SQL Injection.

| No | Nama Stored Procedure | Kategori | Deskripsi Teknis |
|:---|:----------------------|:--------:|:-----------------|
| 1 | `sp_backup_enqueue_job` | Antrean | Mendaftarkan instruksi pencadangan atau pemulihan baru ke dalam tabel `backup_queue` dan menginisialisasi rincian mahasiswa ke `backup_queue_detail`. |
| 2 | `sp_backup_agent_fetch_job` | Worker | Mengambil 1 job tertua yang berstatus `PENDING` dengan klausa `ROWLOCK, READPAST` dan memberikan masa sewa (*distributed lease*) 5 menit ke agen peminta. |
| 3 | `sp_backup_agent_renew_lease` | Worker | Memperbarui masa sewa (`lease_expiry = DATEADD(minute, 5, GETDATE())`) selama agen masih aktif memproses batch data. |
| 4 | `sp_backup_agent_heartbeat` | Worker | Memperbarui stempel waktu `last_seen_at` agen dan status operasional pada tabel `backup_agent_registry`. |
| 5 | `sp_backup_agent_update_status` | Worker | Mengubah status job (`IN_PROGRESS`, `COMPLETED`, `FAILED`) serta mencatat waktu selesai dan pesan kesalahan jika terjadi error. |
| 6 | `sp_backup_agent_log` | Logging | Mencatat aktivitas eksekusi teknis tingkat granular ke dalam tabel `backup_execution_logs`. |
| 7 | `sp_backup_get_queue_list` | Monitoring | Mengambil daftar riwayat antrean untuk antarmuka web dengan dukungan pagination, sorting, dan filter status. |
| 8 | `sp_backup_get_job_detail` | Monitoring | Mengambil data rincian satu job, termasuk progres persentase dan daftar status per mahasiswa di `backup_queue_detail`. |
| 9 | `sp_backup_cancel_job` | Intervensi | Membatalkan job yang sedang menunggu atau berjalan atas perintah operator yang memiliki kewenangan. |
| 10 | `sp_backup_retry_job` | Intervensi | Mengatur ulang status job yang gagal menjadi `PENDING` dan me-reset mahasiswa yang belum berstatus `DONE`. |
| 11 | `sp_backup_dashboard_metrics` | Dashboard | Menghitung metrik agregat statistik secara cepat (total data tersinkronisasi, job aktif, kapasitas penyimpanan). |
| 12 | `sp_backup_verify_reconciliation` | Integritas | Membandingkan jumlah dan keselarasan rekaman aktif vs rekaman cadangan per tahun akademik dan menentukan status verifikasi. |
| 13 | `sp_backup_get_reconciliation_summary`| Dashboard | Mengambil rangkuman seluruh status rekonsiliasi per periode tahun akademik untuk grid dashboard web. |
| 14 | `sp_backup_get_reconciliation_history`| Audit | Mengambil riwayat log audit rekonsiliasi historis untuk keperluan pembuktian integritas data. |
| 15 | `sp_backup_auth_validate_agent` | Keamanan | Memvalidasi kecocokan SHA-256 token agen yang dikirim via HTTP header dengan data yang terdaftar di basis data. |
| 16 | `sp_backup_operator_check_access` | Keamanan | Memvalidasi hak akses operator LINTAR (User ID) sebelum memperbolehkan eksekusi fungsi administratif. |
| 17 | `sp_backup_operator_manage` | Keamanan | Stored procedure CRUD untuk penambahan, pembaruan, atau penonaktifan role operator pencadangan data. |
| 18 | `sp_backup_housekeeping_cleanup` | Pemeliharaan | Membersihkan log eksekusi usang yang berumur lebih dari 90 hari guna menghemat ruang penyimpanan server. |

---

### 8. MEKANISME FAULT-TOLERANCE & VERIFIKASI INTEGRITAS DATA

#### A. Formula Rekonsiliasi Tingkat Entitas Akademik
Untuk membuktikan bahwa seluruh mahasiswa dalam satu periode tahun akademik telah tercadangkan tanpa ada data yang tertinggal (*zero data loss*), sistem menggunakan relasi gabungan:

$$\text{Populasi Mahasiswa} = \text{DISTINCT}(NIM) \in \{treg \cup tkrs06 \cup t\_absensi14\} \bowtie tbio01$$

Query rekonsiliasi yang dijalankan oleh `sp_backup_verify_reconciliation`:
```sql
SELECT 
    @ActiveCount = COUNT(DISTINCT b.nim1)
FROM tbio01 b
INNER JOIN (
    SELECT nim1 FROM treg WHERE th_akademik = @ThAkademik
    UNION
    SELECT nim1 FROM tkrs06 WHERE th_akademik = @ThAkademik
    UNION
    SELECT nim1 FROM t_absensi14 WHERE th_akademik = @ThAkademik
) act ON b.nim1 = act.nim1;
```

**Logika Penentuan Status Integritas:**
1. **`VERIFIED` (Cocok Penuh):** Jumlah mahasiswa di database aktif sama persis dengan di database backup (`ActiveCount == BackupCount` dan `ActiveCount > 0`).
2. **`ARCHIVED` (Telah Diarsipkan Penuh):** Seluruh data pada periode lampau telah dipindahkan ke database backup dan dihapus dari database aktif (`ActiveCount == 0` dan `BackupCount > 0`).
3. **`MISMATCH` (Selisih Data):** Terjadi ketidaksamaan jumlah rekaman (`ActiveCount != BackupCount`), sehingga sistem menandai perlunya sinkronisasi ulang.

---

#### B. Skenario Putus Jaringan / Kabel LAN Dicabut

Salah satu keunggulan utama dari arsitektur ini adalah ketahanannya terhadap gangguan konektivitas fisik:

```mermaid
stateDiagram-v2
    [*] --> Idle: Agen Standby
    Idle --> Processing: Ambil Batch 500 NIM
    Processing --> LAN_Disconnected: Kabel LAN Dicabut!

    state LAN_Disconnected {
        RollbackLocal: Rollback Transaksi Lokal di Laptop
        WaitTimeout: Server Menunggu Distributed Lease (5 Menit)
        AutoFail: Server Tandai Job Stalled / Failed
    }

    LAN_Disconnected --> Reconnected: Kabel LAN Dicolok Kembali
    Reconnected --> AutoResume: Operator / Agen Memicu Retry
    AutoResume --> SkipDone: Lewati Mahasiswa Berstatus DONE
    SkipDone --> ProcessingRemaining: Lanjutkan Sisa Mahasiswa PENDING
    ProcessingRemaining --> [*]: Selesai Utuh
```

1. **Sisi Laptop (Node Backup):**
   * Tiap batch 500 mahasiswa dieksekusi di dalam blok transaksi ADO.NET (`SqlTransaction`).
   * Jika kabel LAN dicabut saat proses penarikan data atau transfer berlangsung, eksepsi `WebException` atau `SqlException` tertangkap di blok `try...catch` PowerShell, memicu `ROLLBACK TRANSACTION`.
   * **Hasil:** Database lokal tidak mengalami korupsi atau data separuh tersimpan (*atomic operation*).
2. **Sisi Server (Pusat):**
   * Server menerapkan mekanisme **Distributed Lease** selama 5 menit.
   * Karena kabel dicabut, agent tidak dapat memanggil `renew-lease`. Setelah 5 menit berlalu, status lock otomatis kedaluwarsa.
   * Saat jaringan pulih, operator cukup mengklik tombol **Coba Lagi (Retry)** di web. Sistem tidak akan mengulang dari awal, melainkan memeriksa tabel `backup_queue_detail` dan hanya memproses mahasiswa yang berstatus `PENDING`, sehingga efisiensi waktu tetap terjaga.

---

#### C. Verifikasi File Fisik `.BAK`
Saat mengekspor basis data cadangan menjadi berkas fisik `.bak`, sistem menerapkan verifikasi biner bertingkat:
1. **Ekspor dengan Checksum:**
   ```sql
   BACKUP DATABASE [dec_dummy_backup] 
   TO DISK = 'D:\BackupLINTAR\dec_dummy_backup_20201.bak' 
   WITH COPY_ONLY, INIT, CHECKSUM;
   ```
2. **Verifikasi Biner Mandiri (*RESTORE VERIFYONLY*):**
   ```sql
   RESTORE VERIFYONLY 
   FROM DISK = 'D:\BackupLINTAR\dec_dummy_backup_20201.bak' 
   WITH CHECKSUM;
   ```
   Perintah ini memaksa SQL Server membaca kembali setiap blok penyimpanan pada file `.bak` dan menghitung ulang hash internalnya. Jika terdapat satu bit saja yang rusak (*bit-rot*), proses verifikasi langsung menghasilkan error dan berkas ditolak sebelum dilaporkan ke dashboard.

---

### 9. PANDUAN KONFIGURASI & DEPLOYMENT PRODUCTION

Folder staging siap pakai telah tersedia pada direktori: `C:\BackupAgentProduction`

#### 1. Struktur Berkas di Server/Laptop Backup:
```
C:\BackupAgentProduction\
├── BackupAgent.ps1                 (Engine worker versi production)
├── agent.config.production.json     (Konfigurasi endpoint & token rahasia)
├── install_backup_data_all.sql     (Skrip inisialisasi basis data lengkap)
└── run_agent.bat                   (Script runner cepat untuk testing)
```

#### 2. Berkas Konfigurasi `agent.config.production.json`:
```json
{
  "ServerUrl": "http://localhost/backup_data/api/agent.aspx",
  "AgentName": "BACKUP-SERVER-UTAMA",
  "AgentToken": "A9zK2mP7vX1qR8wT4bY6uC3fJ8kL5nM0",
  "LocalDbConnectionString": "Server=localhost;Database=dec_dummy_backup;Integrated Security=True;TrustServerCertificate=True;",
  "BatchSize": 500,
  "PollIntervalSeconds": 10,
  "HeartbeatIntervalSeconds": 30,
  "LogLevel": "INFO",
  "BackupStoragePath": "D:\\BackupLINTAR_Production"
}
```

#### 3. Langkah Instalasi di Database Baru:
1. Buka SQL Server Management Studio (SSMS) pada database target.
2. Buka dan jalankan berkas `install_backup_data_all.sql`. Skrip ini secara otomatis:
   * Membuat 7 tabel kontrol antrean dan rekonsiliasi.
   * Mengompilasi ke-18 Stored Procedures.
   * Mendaftarkan operator default: User ID `20014001` (Role `STAFF_BACKUP`).
   * Mendaftarkan agent default: `BACKUP-SERVER-UTAMA` dengan token `A9zK2mP7vX1qR8wT4bY6uC3fJ8kL5nM0`.
3. Buka PowerShell dan jalankan agent:
   ```powershell
   cd C:\BackupAgentProduction
   .\BackupAgent.ps1 -ConfigFile .\agent.config.production.json
   ```
4. Verifikasi pada dashboard web LINTAR (`http://<server-ip>/backup_data/default.aspx?tab=dashboard`). Lampu indikator agent akan berubah menjadi **Hijau (Online)** dengan stempel waktu detik berjalan.

---
*Dokumen ini disusun sebagai panduan teknis komprehensif implementasi skripsi Sistem Manajemen Pencadangan & Pemulihan Data Historis Terdistribusi pada Sistem Informasi Akademik LINTAR.*
