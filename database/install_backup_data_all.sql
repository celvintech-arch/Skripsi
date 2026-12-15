/*
  INSTALLER GABUNGAN MODUL BACKUP DATA LINTAR

  Target        : dec_dummy
  Jalankan      : melalui SSMS dengan akun yang berwenang
  Sumber        : 17 file pada scripts/modular sesuai urutan README.md

  PERHATIAN:
  1. Uji terlebih dahulu pada salinan/staging dec_dummy.
  2. Buat full backup dec_dummy sebelum menjalankan pada lingkungan aktif.
  3. Pastikan login IIS pada bagian izin sesuai Application Pool yang digunakan.
  4. Installer ini tidak membuat dec_dummy_backup, tidak mendaftarkan API key,
     dan tidak memasang SQL Server Agent job pada node backup.
  5. Installer memigrasikan relasi agent dari AgentName ke AgentId tanpa menghapus
     job, inventaris, atau permintaan lookup yang sudah tersimpan.
  6. Jika salah satu batch gagal, hentikan eksekusi, perbaiki penyebabnya,
     lalu jalankan kembali karena objek dibuat secara idempotent.
*/

/* ========================================================================== 
   BAGIAN 01/17 : 00_core\01_agent_and_operator_tables.sql
   ========================================================================== */
/*
 Fungsi: Membuat tabel identitas agent dan allowlist operator.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

IF OBJECT_ID('dbo.BackupAgentNode','U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupAgentNode(
        AgentId UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_BackupAgentNode PRIMARY KEY DEFAULT NEWID(),
        AgentName NVARCHAR(128) NOT NULL CONSTRAINT UQ_BackupAgentNode_AgentName UNIQUE,
        ApiKeyHash VARBINARY(32) NULL,
        IsPrimary BIT NOT NULL CONSTRAINT DF_BackupAgentNode_IsPrimary DEFAULT(0),
        IsEnabled BIT NOT NULL CONSTRAINT DF_BackupAgentNode_IsEnabled DEFAULT(1),
        LastSeenAt DATETIME2(0) NULL, LastDatabaseReady BIT NULL, LastMessage NVARCHAR(500) NULL,
        CreatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupAgentNode_CreatedAt DEFAULT SYSDATETIME(),
        UpdatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupAgentNode_UpdatedAt DEFAULT SYSDATETIME()
    );
END;
GO
IF COL_LENGTH('dbo.BackupAgentNode','IsPrimary') IS NULL ALTER TABLE dbo.BackupAgentNode ADD IsPrimary BIT NOT NULL CONSTRAINT DF_BackupAgentNode_IsPrimary DEFAULT(0);
IF COL_LENGTH('dbo.BackupAgentNode','ApiKeyHash') IS NOT NULL ALTER TABLE dbo.BackupAgentNode ALTER COLUMN ApiKeyHash VARBINARY(32) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID('dbo.BackupAgentNode') AND name='UX_BackupAgentNode_Primary')
    CREATE UNIQUE INDEX UX_BackupAgentNode_Primary ON dbo.BackupAgentNode(IsPrimary) WHERE IsPrimary=1;
GO

IF OBJECT_ID('dbo.BackupOperatorAccess','U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupOperatorAccess(
        UserId NVARCHAR(50) NOT NULL CONSTRAINT PK_BackupOperatorAccess PRIMARY KEY,
        AccessRole VARCHAR(30) NOT NULL CONSTRAINT DF_BackupOperatorAccess_Role DEFAULT('STAFF_BACKUP'),
        IsEnabled BIT NOT NULL CONSTRAINT DF_BackupOperatorAccess_Enabled DEFAULT(1),
        CreatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupOperatorAccess_CreatedAt DEFAULT SYSDATETIME(),
        UpdatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupOperatorAccess_UpdatedAt DEFAULT SYSDATETIME(),
        CONSTRAINT CK_BackupOperatorAccess_Role CHECK(AccessRole IN('STAFF_BACKUP','MANAGER_BACKUP','ADMIN_BACKUP','ADMIN','SUPERADMIN'))
    );
END;
GO

IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID('dbo.BackupOperatorAccess') AND name='CK_BackupOperatorAccess_Role')
    ALTER TABLE dbo.BackupOperatorAccess DROP CONSTRAINT CK_BackupOperatorAccess_Role;
GO
ALTER TABLE dbo.BackupOperatorAccess WITH CHECK ADD CONSTRAINT CK_BackupOperatorAccess_Role
    CHECK(AccessRole IN('STAFF_BACKUP','MANAGER_BACKUP','ADMIN_BACKUP','ADMIN','SUPERADMIN'));
GO

IF EXISTS(SELECT 1 FROM sys.default_constraints WHERE parent_object_id=OBJECT_ID('dbo.BackupOperatorAccess') AND name='DF_BackupOperatorAccess_Role')
    ALTER TABLE dbo.BackupOperatorAccess DROP CONSTRAINT DF_BackupOperatorAccess_Role;
GO
ALTER TABLE dbo.BackupOperatorAccess ADD CONSTRAINT DF_BackupOperatorAccess_Role DEFAULT('STAFF_BACKUP') FOR AccessRole;
GO

/* ========================================================================== 
   BAGIAN 02/17 : 00_core\02_transfer_and_inventory_tables.sql
   ========================================================================== */
/*
 Fungsi: Membuat tabel antrean, detail mahasiswa, dan inventaris backup.
 Script kanonik untuk instalasi baru dan migrasi relasi agent lama.
*/

USE [dec_dummy];
GO

SET XACT_ABORT ON;
GO

IF OBJECT_ID(N'dbo.BackupTransferJob', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupTransferJob
    (
        JobId UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_BackupTransferJob PRIMARY KEY DEFAULT NEWID(),
        AgentId UNIQUEIDENTIFIER NOT NULL,
        OperationType VARCHAR(10) NOT NULL,
        TriggerSource VARCHAR(10) NOT NULL CONSTRAINT DF_BackupTransferJob_Trigger DEFAULT('MANUAL'),
        CutoffThAkdk CHAR(5) NULL,
        StudentNim CHAR(9) NULL,
        RestoreThAkdkList NVARCHAR(MAX) NULL,
        SelectedTables VARCHAR(100) NOT NULL CONSTRAINT DF_BackupTransferJob_SelectedTables DEFAULT('tbio01,treg,tkrs06,t_absensi14'),
        RequestedBy VARCHAR(50) NOT NULL,
        Status VARCHAR(20) NOT NULL CONSTRAINT DF_BackupTransferJob_Status DEFAULT('WAITING'),
        LeaseExpiresAt DATETIME2(0) NULL,
        RetryCount INT NOT NULL CONSTRAINT DF_BackupTransferJob_Retry DEFAULT(0),
        LastProgressNim CHAR(9) NULL,
        ProcessedStudents INT NOT NULL CONSTRAINT DF_BackupTransferJob_Processed DEFAULT(0),
        TotalStudents INT NULL,
        ProgressMessage NVARCHAR(2000) NULL,
        ResultMessage NVARCHAR(2000) NULL,
        ErrorMessage NVARCHAR(2000) NULL,
        CreatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupTransferJob_CreatedAt DEFAULT SYSDATETIME(),
        StartedAt DATETIME2(0) NULL,
        CompletedAt DATETIME2(0) NULL,
        CONSTRAINT FK_BackupTransferJob_Agent FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId),
        CONSTRAINT CK_BackupTransferJob_Operation CHECK(OperationType IN('BACKUP','RESTORE','EXPORT')),
        CONSTRAINT CK_BackupTransferJob_Trigger CHECK(TriggerSource IN('MANUAL','SCHEDULED')),
        CONSTRAINT CK_BackupTransferJob_Status CHECK(Status IN('WAITING','CLAIMED','TRANSFERRING','SUCCESS','FAILED'))
    );
END;
GO

/* Migrasi instalasi lama: petakan AgentName ke AgentId sebelum mengganti FK. */
IF COL_LENGTH(N'dbo.BackupTransferJob',N'AgentId') IS NULL
    ALTER TABLE dbo.BackupTransferJob ADD AgentId UNIQUEIDENTIFIER NULL;
GO
IF COL_LENGTH(N'dbo.BackupTransferJob',N'AgentName') IS NOT NULL
BEGIN
    EXEC sys.sp_executesql N'
        UPDATE j SET AgentId=a.AgentId
        FROM dbo.BackupTransferJob j
        JOIN dbo.BackupAgentNode a ON a.AgentName=j.AgentName;';
END;
GO
IF EXISTS(SELECT 1 FROM dbo.BackupTransferJob WHERE AgentId IS NULL)
    THROW 51291,'Migrasi BackupTransferJob gagal karena terdapat AgentName yang tidak terdaftar.',1;
ALTER TABLE dbo.BackupTransferJob ALTER COLUMN AgentId UNIQUEIDENTIFIER NOT NULL;
GO

IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.BackupTransferJob') AND name=N'FK_BackupTransferJob_Agent')
    ALTER TABLE dbo.BackupTransferJob DROP CONSTRAINT FK_BackupTransferJob_Agent;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.BackupTransferJob') AND name=N'FK_BackupTransferJob_Agent')
    ALTER TABLE dbo.BackupTransferJob WITH CHECK ADD CONSTRAINT FK_BackupTransferJob_Agent
        FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId);
GO
IF COL_LENGTH(N'dbo.BackupTransferJob',N'AgentName') IS NOT NULL
    ALTER TABLE dbo.BackupTransferJob DROP COLUMN AgentName;
GO

IF COL_LENGTH(N'dbo.BackupTransferJob',N'SelectedTables') IS NULL
BEGIN
    ALTER TABLE dbo.BackupTransferJob ADD SelectedTables VARCHAR(100) NOT NULL
        CONSTRAINT DF_BackupTransferJob_SelectedTables DEFAULT('tbio01,treg,tkrs06,t_absensi14') WITH VALUES;
END;
GO

IF OBJECT_ID(N'dbo.BackupTransferJobStudent', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupTransferJobStudent
    (
        JobId UNIQUEIDENTIFIER NOT NULL,
        Nim1 CHAR(9) NOT NULL,
        Status VARCHAR(20) NOT NULL CONSTRAINT DF_BackupTransferJobStudent_Status DEFAULT('PENDING'),
        CONSTRAINT PK_BackupTransferJobStudent PRIMARY KEY(JobId,Nim1),
        CONSTRAINT FK_BackupTransferJobStudent_Job FOREIGN KEY(JobId) REFERENCES dbo.BackupTransferJob(JobId),
        CONSTRAINT CK_BackupTransferJobStudent_Status CHECK(Status IN('PENDING','COPIED','RESTORED','SKIPPED'))
    );
END;
GO

IF OBJECT_ID(N'dbo.BackupAgentPeriodInventory', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupAgentPeriodInventory
    (
        AgentId UNIQUEIDENTIFIER NOT NULL,
        ThAkdk CHAR(5) NOT NULL,
        StudentCount INT NOT NULL,
        LatestStudentCount INT NULL,
        UpdatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupAgentPeriodInventory_UpdatedAt DEFAULT SYSDATETIME(),
        CONSTRAINT PK_BackupAgentPeriodInventory PRIMARY KEY(AgentId,ThAkdk),
        CONSTRAINT FK_BackupAgentPeriodInventory_Agent FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId)
    );
END;
GO

/* Migrasi primary key inventaris dari AgentName ke AgentId. */
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory',N'AgentId') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory ADD AgentId UNIQUEIDENTIFIER NULL;
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory',N'AgentName') IS NOT NULL
BEGIN
    EXEC sys.sp_executesql N'
        UPDATE p SET AgentId=a.AgentId
        FROM dbo.BackupAgentPeriodInventory p
        JOIN dbo.BackupAgentNode a ON a.AgentName=p.AgentName;';
END;
GO
IF EXISTS(SELECT 1 FROM dbo.BackupAgentPeriodInventory WHERE AgentId IS NULL)
    THROW 51292,'Migrasi BackupAgentPeriodInventory gagal karena terdapat AgentName yang tidak terdaftar.',1;
ALTER TABLE dbo.BackupAgentPeriodInventory ALTER COLUMN AgentId UNIQUEIDENTIFIER NOT NULL;
GO

IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.BackupAgentPeriodInventory') AND name=N'FK_BackupAgentPeriodInventory_Agent')
    ALTER TABLE dbo.BackupAgentPeriodInventory DROP CONSTRAINT FK_BackupAgentPeriodInventory_Agent;
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory',N'AgentName') IS NOT NULL
BEGIN
    IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'dbo.BackupAgentPeriodInventory') AND name=N'PK_BackupAgentPeriodInventory')
        ALTER TABLE dbo.BackupAgentPeriodInventory DROP CONSTRAINT PK_BackupAgentPeriodInventory;
    ALTER TABLE dbo.BackupAgentPeriodInventory DROP COLUMN AgentName;
END;
GO
IF NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'dbo.BackupAgentPeriodInventory') AND name=N'PK_BackupAgentPeriodInventory')
    ALTER TABLE dbo.BackupAgentPeriodInventory ADD CONSTRAINT PK_BackupAgentPeriodInventory PRIMARY KEY(AgentId,ThAkdk);
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.BackupAgentPeriodInventory') AND name=N'FK_BackupAgentPeriodInventory_Agent')
    ALTER TABLE dbo.BackupAgentPeriodInventory WITH CHECK ADD CONSTRAINT FK_BackupAgentPeriodInventory_Agent
        FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId);
GO

/* Kolom verifikasi data aktif vs backup per periode */
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'LiveStudentCount') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory ADD LiveStudentCount INT NULL;
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'VerificationStatus') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory ADD VerificationStatus VARCHAR(20) NULL CONSTRAINT DF_BackupAgentPeriodInventory_Status DEFAULT 'UNVERIFIED';
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'VerifiedAt') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory ADD VerifiedAt DATETIME2 NULL;
GO

/* ========================================================================== 
   BAGIAN 03/17 : 00_core\03_lookup_schema.sql
   ========================================================================== */
/*
 Fungsi: Membuat tabel antrean lookup backup.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

IF OBJECT_ID('dbo.BackupLookupRequest','U') IS NULL
BEGIN
 CREATE TABLE dbo.BackupLookupRequest(
  LookupId UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_BackupLookupRequest PRIMARY KEY DEFAULT NEWID(),
  AgentId UNIQUEIDENTIFIER NOT NULL,
  QueryType VARCHAR(10) NOT NULL,
  SearchKeyword NVARCHAR(100) NULL,
  FilterYear CHAR(4) NULL,
  RequestedBy VARCHAR(50) NOT NULL,
  Status VARCHAR(20) NOT NULL CONSTRAINT DF_BackupLookupRequest_Status DEFAULT('WAITING'),
  ResultJson NVARCHAR(MAX) NULL,
  ErrorMessage NVARCHAR(1000) NULL,
  LeaseExpiresAt DATETIME2(0) NULL,
  CreatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupLookupRequest_CreatedAt DEFAULT SYSDATETIME(),
  CompletedAt DATETIME2(0) NULL,
  ExpiresAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupLookupRequest_ExpiresAt DEFAULT DATEADD(MINUTE,15,SYSDATETIME()),
  CONSTRAINT FK_BackupLookupRequest_Agent FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId),
  CONSTRAINT CK_BackupLookupRequest_QueryType CHECK(QueryType IN('PERIODS','SEARCH')),
  CONSTRAINT CK_BackupLookupRequest_Status CHECK(Status IN('WAITING','CLAIMED','SUCCESS','FAILED'))
 );
 CREATE INDEX IX_BackupLookupRequest_Queue ON dbo.BackupLookupRequest(AgentId,Status,CreatedAt);
END;
GO

/* Migrasi instalasi lama dari AgentName ke AgentId tanpa kehilangan antrean lookup. */
IF COL_LENGTH(N'dbo.BackupLookupRequest',N'AgentId') IS NULL
 ALTER TABLE dbo.BackupLookupRequest ADD AgentId UNIQUEIDENTIFIER NULL;
GO
IF COL_LENGTH(N'dbo.BackupLookupRequest',N'AgentName') IS NOT NULL
BEGIN
 EXEC sys.sp_executesql N'
  UPDATE q SET AgentId=a.AgentId
  FROM dbo.BackupLookupRequest q
  JOIN dbo.BackupAgentNode a ON a.AgentName=q.AgentName;';
END;
GO
IF EXISTS(SELECT 1 FROM dbo.BackupLookupRequest WHERE AgentId IS NULL)
 THROW 51293,'Migrasi BackupLookupRequest gagal karena terdapat AgentName yang tidak terdaftar.',1;
ALTER TABLE dbo.BackupLookupRequest ALTER COLUMN AgentId UNIQUEIDENTIFIER NOT NULL;
GO
IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.BackupLookupRequest') AND name=N'FK_BackupLookupRequest_Agent')
 ALTER TABLE dbo.BackupLookupRequest DROP CONSTRAINT FK_BackupLookupRequest_Agent;
GO
IF EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.BackupLookupRequest') AND name=N'IX_BackupLookupRequest_Queue')
 DROP INDEX IX_BackupLookupRequest_Queue ON dbo.BackupLookupRequest;
GO
IF COL_LENGTH(N'dbo.BackupLookupRequest',N'AgentName') IS NOT NULL
 ALTER TABLE dbo.BackupLookupRequest DROP COLUMN AgentName;
GO
IF NOT EXISTS(SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.BackupLookupRequest') AND name=N'FK_BackupLookupRequest_Agent')
 ALTER TABLE dbo.BackupLookupRequest WITH CHECK ADD CONSTRAINT FK_BackupLookupRequest_Agent
  FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.BackupLookupRequest') AND name=N'IX_BackupLookupRequest_Queue')
 CREATE INDEX IX_BackupLookupRequest_Queue ON dbo.BackupLookupRequest(AgentId,Status,CreatedAt);
GO

/* ========================================================================== 
   BAGIAN 04/17 : 00_core\04_validate_source_tables.sql
   ========================================================================== */
/*
 Fungsi: Memvalidasi empat tabel sumber langsung pada database dec_dummy.
 Script ini hanya membaca metadata dan tidak membuat, mengubah, atau menghapus
 tabel maupun data akademik.
*/

USE [dec_dummy];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

IF DB_ID(N'dec_dummy') IS NULL
    THROW 51200, 'Database sumber dec_dummy tidak ditemukan pada SQL Server ini.', 1;

DECLARE @RequiredTables TABLE
(
    TableName SYSNAME NOT NULL PRIMARY KEY,
    RequiresAcademicYear BIT NOT NULL
);

INSERT @RequiredTables(TableName, RequiresAcademicYear)
VALUES
    (N'tbio01', 0),
    (N'treg', 1),
    (N'tkrs06', 1),
    (N't_absensi14', 1);

IF EXISTS
(
    SELECT 1
    FROM @RequiredTables r
    WHERE OBJECT_ID(N'dbo.' + r.TableName, N'U') IS NULL
)
BEGIN
    SELECT r.TableName AS MissingTable
    FROM @RequiredTables r
    WHERE OBJECT_ID(N'dbo.' + r.TableName, N'U') IS NULL;

    THROW 51201, 'Satu atau lebih tabel sumber wajib tidak ditemukan pada dec_dummy.', 1;
END;

IF EXISTS
(
    SELECT 1
    FROM @RequiredTables r
    WHERE COL_LENGTH(N'dbo.' + r.TableName, N'nim1') IS NULL
       OR (r.RequiresAcademicYear = 1 AND COL_LENGTH(N'dbo.' + r.TableName, N'th_akdk') IS NULL)
)
BEGIN
    SELECT
        r.TableName,
        CASE WHEN COL_LENGTH(N'dbo.' + r.TableName, N'nim1') IS NULL THEN 0 ELSE 1 END AS HasNim1,
        CASE WHEN r.RequiresAcademicYear = 0 OR COL_LENGTH(N'dbo.' + r.TableName, N'th_akdk') IS NOT NULL THEN 1 ELSE 0 END AS HasThAkdk
    FROM @RequiredTables r;

    THROW 51202, 'Struktur tabel sumber tidak memenuhi kolom minimum backup.', 1;
END;

SELECT
    r.TableName,
    SUM(p.rows) AS TotalRows,
    CAST(1 AS bit) AS IsReady
FROM @RequiredTables r
JOIN sys.tables t ON t.name = r.TableName AND t.schema_id = SCHEMA_ID(N'dbo')
JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
GROUP BY r.TableName
ORDER BY r.TableName;

PRINT N'Validasi tabel sumber dec_dummy selesai. Tidak ada data yang diubah.';
GO

/* ========================================================================== 
   BAGIAN 05/17 : 01_security\01_operator_access.sql
   ========================================================================== */
/*
 Fungsi: Membuat prosedur pengelolaan dan pemeriksaan akses operator.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_SetBackupOperatorAccess
    @UserId NVARCHAR(50),
    @AccessRole VARCHAR(30)='STAFF_BACKUP',
    @IsEnabled BIT=1
AS
BEGIN
    SET NOCOUNT ON;
    SET @UserId=LTRIM(RTRIM(@UserId));
    SET @AccessRole=UPPER(LTRIM(RTRIM(@AccessRole)));
    IF @UserId='' THROW 51120,'UserId wajib diisi.',1;
    IF @AccessRole NOT IN('STAFF_BACKUP','MANAGER_BACKUP') THROW 51121,'Role backup harus STAFF_BACKUP atau MANAGER_BACKUP.',1;

    MERGE dbo.BackupOperatorAccess AS t
    USING(SELECT @UserId AS UserId) AS s ON t.UserId=s.UserId
    WHEN MATCHED THEN UPDATE SET AccessRole=@AccessRole,IsEnabled=@IsEnabled,UpdatedAt=SYSDATETIME()
    WHEN NOT MATCHED THEN INSERT(UserId,AccessRole,IsEnabled) VALUES(@UserId,@AccessRole,@IsEnabled);
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetBackupOperatorRole
    @UserId NVARCHAR(50)
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP(1)
        CASE WHEN IsEnabled=0 THEN 'DENIED_BACKUP' WHEN AccessRole='MANAGER_BACKUP' THEN 'MANAGER_BACKUP' ELSE 'STAFF_BACKUP' END AS AccessRole
    FROM dbo.BackupOperatorAccess
    WHERE UserId=LTRIM(RTRIM(@UserId));
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CheckBackupOperatorAccess
    @UserId NVARCHAR(50)
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CAST(CASE WHEN EXISTS(
        SELECT 1 FROM dbo.BackupOperatorAccess
         WHERE UserId=LTRIM(RTRIM(@UserId))
           AND IsEnabled=1
           AND AccessRole IN('STAFF_BACKUP','MANAGER_BACKUP','ADMIN_BACKUP','ADMIN','SUPERADMIN')
    ) THEN 1 ELSE 0 END AS BIT) AS HasAccess;
END;
GO

/* ========================================================================== 
   BAGIAN 06/17 : 01_security\02_primary_agent_and_heartbeat.sql
   ========================================================================== */
/*
 Fungsi: Mendaftarkan satu primary agent dan menerima heartbeat bertoken.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_RegisterPrimaryBackupAgent
    @AgentName NVARCHAR(128), @ApiKey NVARCHAR(256)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF LEN(@ApiKey)<32 THROW 51101,'ApiKey minimal 32 karakter.',1;
    BEGIN TRAN;
    UPDATE dbo.BackupAgentNode SET IsPrimary=0,IsEnabled=0,UpdatedAt=SYSDATETIME() WHERE AgentName<>LTRIM(RTRIM(@AgentName));
    MERGE dbo.BackupAgentNode AS t
    USING(SELECT LTRIM(RTRIM(@AgentName)) AgentName) AS s ON t.AgentName=s.AgentName
    WHEN MATCHED THEN UPDATE SET ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey),IsPrimary=1,IsEnabled=1,UpdatedAt=SYSDATETIME()
    WHEN NOT MATCHED THEN INSERT(AgentName,ApiKeyHash,IsPrimary,IsEnabled)
         VALUES(s.AgentName,HASHBYTES('SHA2_256',@ApiKey),1,1);
    COMMIT;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AgentHeartbeat
    @ApiKey NVARCHAR(256), @DatabaseReady BIT, @Message NVARCHAR(500)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.BackupAgentNode
       SET LastSeenAt=SYSDATETIME(),LastDatabaseReady=@DatabaseReady,LastMessage=@Message,UpdatedAt=SYSDATETIME()
     WHERE IsPrimary=1 AND IsEnabled=1 AND ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey);
    IF @@ROWCOUNT<>1 THROW 51104,'Token agent tidak terdaftar atau sudah dinonaktifkan.',1;
    SELECT AgentName,LastSeenAt,LastDatabaseReady FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1;
END;
GO

/* ========================================================================== 
   BAGIAN 07/17 : 02_backup\01_create_backup_jobs.sql
   ========================================================================== */
/*
 Fungsi: Membuat antrean backup berdasarkan Tahun Akademik atau satu NIM.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CreateBackupTransferJob
 @CutoffThAkdk CHAR(5),@RequestedBy VARCHAR(50),@TriggerSource VARCHAR(10)='MANUAL',
 @SelectionMode VARCHAR(10)='UP_TO',@StartThAkdk CHAR(5)=NULL,
 @SelectedTables VARCHAR(100)='tbio01,treg,tkrs06,t_absensi14',
 @PeriodList NVARCHAR(MAX)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SelectionMode=UPPER(LTRIM(RTRIM(@SelectionMode))); SET @StartThAkdk=NULLIF(LTRIM(RTRIM(@StartThAkdk)),'');
 SET @PeriodList=NULLIF(LTRIM(RTRIM(@PeriodList)),'');
 SET @SelectedTables=LOWER(REPLACE(ISNULL(NULLIF(LTRIM(RTRIM(@SelectedTables)),''),'tbio01,treg,tkrs06,t_absensi14'),' ',''));
 DECLARE @tables TABLE(TableName VARCHAR(30) PRIMARY KEY);
 INSERT @tables SELECT DISTINCT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@SelectedTables,',') WHERE LTRIM(RTRIM(value))<>'';
 IF NOT EXISTS(SELECT 1 FROM @tables) OR EXISTS(SELECT 1 FROM @tables WHERE TableName NOT IN('tbio01','treg','tkrs06','t_absensi14')) THROW 51147,'Pilihan tabel backup tidak valid.',1;
 IF NOT EXISTS(SELECT 1 FROM @tables WHERE TableName IN('treg','tkrs06','t_absensi14')) THROW 51149,'Pilih minimal satu tabel Registrasi, KRS, atau Absensi.',1;
 IF EXISTS(SELECT 1 FROM @tables WHERE TableName<>'tbio01') AND NOT EXISTS(SELECT 1 FROM @tables WHERE TableName='tbio01') INSERT @tables VALUES('tbio01');
 SET @SelectedTables='tbio01'+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='treg') THEN ',treg' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='tkrs06') THEN ',tkrs06' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='t_absensi14') THEN ',t_absensi14' ELSE '' END;
 IF @TriggerSource NOT IN('MANUAL','SCHEDULED') THROW 51106,'TriggerSource tidak valid.',1;
 IF @SelectionMode NOT IN('SINGLE','RANGE','UP_TO','LIST') THROW 51145,'Cakupan backup tidak valid.',1;
 DECLARE @periods TABLE(ThAkdk CHAR(5) PRIMARY KEY);
 IF @SelectionMode='LIST'
 BEGIN
  IF @PeriodList IS NULL THROW 51146,'Daftar periode backup harus diisi.',1;
  IF EXISTS(SELECT 1 FROM STRING_SPLIT(@PeriodList,',') WHERE LTRIM(RTRIM(value))<>'' AND LTRIM(RTRIM(value)) NOT LIKE '[0-9][0-9][0-9][0-9][0-9]')
   THROW 51146,'Setiap TA dalam daftar periode harus lima digit.',1;
  INSERT @periods(ThAkdk)
  SELECT DISTINCT CONVERT(CHAR(5),LTRIM(RTRIM(value)))
  FROM STRING_SPLIT(@PeriodList,',')
  WHERE LTRIM(RTRIM(value)) LIKE '[0-9][0-9][0-9][0-9][0-9]';
  IF NOT EXISTS(SELECT 1 FROM @periods) THROW 51146,'Daftar periode backup tidak valid.',1;
  SELECT @CutoffThAkdk=MAX(ThAkdk) FROM @periods;
 END
 ELSE
 BEGIN
  IF @CutoffThAkdk NOT LIKE '[0-9][0-9][0-9][0-9][0-9]' THROW 51105,'TA akhir atau batas harus lima digit.',1;
  IF @SelectionMode='RANGE' AND (@StartThAkdk IS NULL OR @StartThAkdk NOT LIKE '[0-9][0-9][0-9][0-9][0-9]') THROW 51146,'TA awal rentang harus lima digit.',1;
  IF @SelectionMode='RANGE' AND @StartThAkdk>@CutoffThAkdk BEGIN DECLARE @swap CHAR(5)=@StartThAkdk;SET @StartThAkdk=@CutoffThAkdk;SET @CutoffThAkdk=@swap;END;
 END;
 DECLARE @agent UNIQUEIDENTIFIER,@job UNIQUEIDENTIFIER=NEWID(),@target NVARCHAR(MAX);
 IF @SelectionMode='LIST'
 BEGIN
  DECLARE @csvList NVARCHAR(MAX)=STUFF((SELECT ','+ThAkdk FROM @periods ORDER BY ThAkdk DESC FOR XML PATH(''),TYPE).value('.','NVARCHAR(MAX)'),1,1,'');
  SET @target=CONCAT('LIST:',@csvList);
 END
 ELSE
 BEGIN
  SET @target=CASE @SelectionMode WHEN 'SINGLE' THEN CONCAT('SINGLE:',@CutoffThAkdk) WHEN 'RANGE' THEN CONCAT('RANGE:',@StartThAkdk,'-',@CutoffThAkdk) ELSE CONCAT('UP_TO:',@CutoffThAkdk) END;
 END;
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1;
 IF @agent IS NULL THROW 51103,'Node backup utama belum didaftarkan.',1;
 BEGIN TRAN;
 IF EXISTS(SELECT 1 FROM dbo.BackupTransferJob WITH(UPDLOCK,HOLDLOCK) WHERE OperationType='BACKUP' AND Status IN('WAITING','CLAIMED','TRANSFERRING'))
 BEGIN
  ROLLBACK;
  THROW 51122,'Masih ada job backup aktif atau menunggu. Tunggu job tersebut selesai sebelum membuat job baru.',1;
 END;
 INSERT dbo.BackupTransferJob(JobId,AgentId,OperationType,TriggerSource,CutoffThAkdk,RestoreThAkdkList,SelectedTables,RequestedBy,Status)
 VALUES(@job,@agent,'BACKUP',@TriggerSource,@CutoffThAkdk,@target,@SelectedTables,@RequestedBy,'WAITING');
 ;WITH AcademicScope AS (
  SELECT th_akdk, nim1 FROM dbo.treg
  WHERE ((@SelectionMode='SINGLE' AND th_akdk=@CutoffThAkdk)
      OR (@SelectionMode='RANGE' AND th_akdk BETWEEN @StartThAkdk AND @CutoffThAkdk)
      OR (@SelectionMode='UP_TO' AND th_akdk<=@CutoffThAkdk)
      OR (@SelectionMode='LIST' AND EXISTS(SELECT 1 FROM @periods p WHERE p.ThAkdk=th_akdk)))
  UNION
  SELECT th_akdk, nim1 FROM dbo.tkrs06
  WHERE ((@SelectionMode='SINGLE' AND th_akdk=@CutoffThAkdk)
      OR (@SelectionMode='RANGE' AND th_akdk BETWEEN @StartThAkdk AND @CutoffThAkdk)
      OR (@SelectionMode='UP_TO' AND th_akdk<=@CutoffThAkdk)
      OR (@SelectionMode='LIST' AND EXISTS(SELECT 1 FROM @periods p WHERE p.ThAkdk=th_akdk)))
  UNION
  SELECT th_akdk, nim1 FROM dbo.t_absensi14
  WHERE ((@SelectionMode='SINGLE' AND th_akdk=@CutoffThAkdk)
      OR (@SelectionMode='RANGE' AND th_akdk BETWEEN @StartThAkdk AND @CutoffThAkdk)
      OR (@SelectionMode='UP_TO' AND th_akdk<=@CutoffThAkdk)
      OR (@SelectionMode='LIST' AND EXISTS(SELECT 1 FROM @periods p WHERE p.ThAkdk=th_akdk)))
 )
 INSERT dbo.BackupTransferJobStudent(JobId,Nim1)
 SELECT DISTINCT @job,b.nim1
 FROM dbo.tbio01 b
 JOIN AcademicScope a ON a.nim1=b.nim1;
 DECLARE @candidateStudents INT=(SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId=@job);
 UPDATE dbo.BackupTransferJob SET TotalStudents=@candidateStudents,ProgressMessage=CASE WHEN @candidateStudents>0 THEN 'Menunggu Database Backup' END,Status=CASE WHEN @candidateStudents=0 THEN 'SUCCESS' ELSE Status END,CompletedAt=CASE WHEN @candidateStudents=0 THEN SYSDATETIME() ELSE CompletedAt END,ResultMessage=CASE WHEN @candidateStudents=0 THEN '0 Data Mahasiswa Berhasil Dibackup' ELSE ResultMessage END WHERE JobId=@job;
 COMMIT;
 SELECT @job JobId,COUNT(*) CandidateStudents,(SELECT Status FROM dbo.BackupTransferJob WHERE JobId=@job) Status
 FROM dbo.BackupTransferJobStudent WHERE JobId=@job;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CreateBackupNimTransferJob
 @StudentNim CHAR(9),@RequestedBy VARCHAR(50),
 @SelectedTables VARCHAR(100)='tbio01,treg,tkrs06,t_absensi14'
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @StudentNim=NULLIF(LTRIM(RTRIM(@StudentNim)),'');
 SET @SelectedTables=LOWER(REPLACE(ISNULL(NULLIF(LTRIM(RTRIM(@SelectedTables)),''),'tbio01,treg,tkrs06,t_absensi14'),' ',''));
 DECLARE @tables TABLE(TableName VARCHAR(30) PRIMARY KEY);
 INSERT @tables SELECT DISTINCT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@SelectedTables,',') WHERE LTRIM(RTRIM(value))<>'';
 IF NOT EXISTS(SELECT 1 FROM @tables) OR EXISTS(SELECT 1 FROM @tables WHERE TableName NOT IN('tbio01','treg','tkrs06','t_absensi14')) THROW 51147,'Pilihan tabel backup tidak valid.',1;
 IF NOT EXISTS(SELECT 1 FROM @tables WHERE TableName IN('treg','tkrs06','t_absensi14')) THROW 51149,'Pilih minimal satu tabel Registrasi, KRS, atau Absensi.',1;
 IF EXISTS(SELECT 1 FROM @tables WHERE TableName<>'tbio01') AND NOT EXISTS(SELECT 1 FROM @tables WHERE TableName='tbio01') INSERT @tables VALUES('tbio01');
 SET @SelectedTables='tbio01'+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='treg') THEN ',treg' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='tkrs06') THEN ',tkrs06' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='t_absensi14') THEN ',t_absensi14' ELSE '' END;
 IF @StudentNim IS NULL OR LEN(@StudentNim)<>9 OR @StudentNim LIKE '%[^0-9A-Za-z]%' THROW 51142,'NIM harus tepat 9 karakter alfanumerik.',1;
 DECLARE @agent UNIQUEIDENTIFIER,@job UNIQUEIDENTIFIER=NEWID(),@latestTa CHAR(5);
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1;
 IF @agent IS NULL THROW 51103,'Node backup utama belum didaftarkan.',1;
 ;WITH AcademicRows AS (
  SELECT th_akdk, nim1, tgl_entry FROM dbo.treg WHERE nim1=@StudentNim
  UNION ALL
  SELECT th_akdk, nim1, NULL FROM dbo.tkrs06 WHERE nim1=@StudentNim
  UNION ALL
  SELECT th_akdk, nim1, NULL FROM dbo.t_absensi14 WHERE nim1=@StudentNim
 )
 SELECT TOP(1) @latestTa=LTRIM(RTRIM(a.th_akdk))
 FROM dbo.tbio01 b JOIN AcademicRows a ON a.nim1=b.nim1
 WHERE b.nim1=@StudentNim ORDER BY a.th_akdk DESC, a.tgl_entry DESC;
 IF @latestTa IS NULL THROW 51143,'NIM tidak ditemukan atau tidak memiliki data registrasi/akademik di database aktif.',1;
 BEGIN TRAN;
 IF EXISTS(SELECT 1 FROM dbo.BackupTransferJob WITH(UPDLOCK,HOLDLOCK) WHERE OperationType='BACKUP' AND Status IN('WAITING','CLAIMED','TRANSFERRING'))
 BEGIN
  ROLLBACK;
  THROW 51122,'Masih ada job backup aktif atau menunggu. Tunggu job tersebut selesai sebelum membuat job baru.',1;
 END;
 INSERT dbo.BackupTransferJob(JobId,AgentId,OperationType,TriggerSource,CutoffThAkdk,StudentNim,SelectedTables,RequestedBy,Status,TotalStudents,ProgressMessage)
 VALUES(@job,@agent,'BACKUP','MANUAL',@latestTa,@StudentNim,@SelectedTables,@RequestedBy,'WAITING',1,'Menunggu Database Backup');
 INSERT dbo.BackupTransferJobStudent(JobId,Nim1) VALUES(@job,@StudentNim);
 COMMIT;
 SELECT @job JobId,1 CandidateStudents,'WAITING' Status;
END;
GO

/* ========================================================================== 
   BAGIAN 08/17 : 02_backup\02_agent_backup_batches.sql
   ========================================================================== */
/*
 Fungsi: Mengambil dan mengonfirmasi batch backup, termasuk tkrs06.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO


CREATE OR ALTER PROCEDURE dbo.sp_AgentGetBackupBatch @ApiKey NVARCHAR(256),@JobId UNIQUEIDENTIFIER,@BatchSize INT=1000
AS
BEGIN
 SET NOCOUNT ON;
 IF @BatchSize NOT BETWEEN 1 AND 1000 THROW 51110,'Ukuran batch tidak valid.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.BackupTransferJob j JOIN dbo.BackupAgentNode a ON a.AgentId=j.AgentId
  WHERE j.JobId=@JobId AND j.OperationType='BACKUP' AND j.Status IN('CLAIMED','TRANSFERRING') AND a.IsPrimary=1 AND a.IsEnabled=1 AND a.ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey)) THROW 51104,'Job atau token tidak valid.',1;
 UPDATE dbo.BackupTransferJob SET Status='TRANSFERRING',LeaseExpiresAt=DATEADD(MINUTE,5,SYSDATETIME()) WHERE JobId=@JobId;
 SELECT TOP(@BatchSize) Nim1 FROM dbo.BackupTransferJobStudent WHERE JobId=@JobId AND Status='PENDING' ORDER BY Nim1;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AgentConfirmBackupBatch @ApiKey NVARCHAR(256),@JobId UNIQUEIDENTIFIER,@NimsJson NVARCHAR(MAX)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF ISJSON(@NimsJson)<>1 THROW 51111,'Daftar mahasiswa tidak valid.',1;
 BEGIN TRAN;
 IF NOT EXISTS(SELECT 1 FROM dbo.BackupTransferJob j JOIN dbo.BackupAgentNode a ON a.AgentId=j.AgentId
  WHERE j.JobId=@JobId AND j.OperationType='BACKUP' AND j.Status IN('CLAIMED','TRANSFERRING') AND a.IsPrimary=1 AND a.IsEnabled=1 AND a.ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey)) BEGIN ROLLBACK; THROW 51104,'Job atau token tidak valid.',1; END;
 ;WITH n AS(SELECT DISTINCT CONVERT(char(9),[value]) Nim1 FROM OPENJSON(@NimsJson) WHERE LEN(CONVERT(varchar(30),[value]))=9)
 UPDATE s SET Status='COPIED' FROM dbo.BackupTransferJobStudent s JOIN n ON n.Nim1=s.Nim1 WHERE s.JobId=@JobId AND s.Status='PENDING';
 DECLARE @copied INT=(SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId=@JobId AND Status='COPIED');
 UPDATE dbo.BackupTransferJob SET Status='TRANSFERRING',LeaseExpiresAt=DATEADD(MINUTE,10,SYSDATETIME()),ProcessedStudents=@copied WHERE JobId=@JobId;
 IF NOT EXISTS(SELECT 1 FROM dbo.BackupTransferJobStudent WHERE JobId=@JobId AND Status='PENDING')
 BEGIN
   DECLARE @skipped INT=(SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId=@JobId AND Status='SKIPPED');
   UPDATE dbo.BackupTransferJob SET Status='SUCCESS',CompletedAt=SYSDATETIME(),LeaseExpiresAt=NULL,ProgressMessage=NULL,TotalStudents=CASE WHEN @skipped>0 THEN @copied ELSE TotalStudents END,ResultMessage=COALESCE(ResultMessage,CONCAT(@copied,' Data Mahasiswa Berhasil Dibackup',CASE WHEN @skipped>0 THEN CONCAT(' (',@skipped,' dilewati karena sudah identik)') ELSE '' END)),ErrorMessage=NULL WHERE JobId=@JobId;
   IF COL_LENGTH('dbo.BackupAgentPeriodInventory','ContentStatus') IS NOT NULL
   BEGIN
    DECLARE @agentId UNIQUEIDENTIFIER,@scopeText NVARCHAR(MAX);
    SELECT @agentId=AgentId,@scopeText=UPPER(LTRIM(RTRIM(ISNULL(RestoreThAkdkList,'')))) FROM dbo.BackupTransferJob WHERE JobId=@JobId;
    UPDATE p
    SET p.ContentStatus='UNVERIFIED', p.ContentMismatchCount=0, p.ContentVerifiedAt=NULL
    FROM dbo.BackupAgentPeriodInventory p
    WHERE p.AgentId=@agentId
      AND (
       @scopeText=''
       OR (@scopeText LIKE 'SINGLE:[0-9][0-9][0-9][0-9][0-9]' AND p.ThAkdk=SUBSTRING(@scopeText,8,5))
       OR (@scopeText LIKE 'UP_TO:[0-9][0-9][0-9][0-9][0-9]' AND p.ThAkdk<=SUBSTRING(@scopeText,7,5))
       OR (@scopeText LIKE 'RANGE:[0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9]' AND p.ThAkdk BETWEEN SUBSTRING(@scopeText,7,5) AND SUBSTRING(@scopeText,13,5))
       OR (@scopeText LIKE 'LIST:%' AND EXISTS(SELECT 1 FROM STRING_SPLIT(SUBSTRING(@scopeText,6,LEN(@scopeText)),',') s WHERE LTRIM(RTRIM(s.value))=p.ThAkdk))
      );
   END;
 END;
 COMMIT;
 SELECT Status,ProcessedStudents CopiedStudents,(SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId=@JobId AND Status='PENDING') PendingStudents FROM dbo.BackupTransferJob WHERE JobId=@JobId;
END;
GO

/* ========================================================================== 
   BAGIAN 09/17 : 03_restore\01_create_restore_job.sql
   ========================================================================== */
/*
 Fungsi: Membuat antrean pemulihan berdasarkan NIM atau daftar Tahun Akademik.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO


CREATE OR ALTER PROCEDURE dbo.sp_CreateRestoreTransferJob
 @StudentNim CHAR(9)=NULL,@ThAkdkList NVARCHAR(MAX)=NULL,@RequestedBy VARCHAR(50),@ExpectedStudents INT=NULL,
 @SelectedTables VARCHAR(100)='tbio01,treg,tkrs06,t_absensi14'
AS
BEGIN
 SET NOCOUNT ON;
 SET @StudentNim=NULLIF(LTRIM(RTRIM(@StudentNim)),''); SET @ThAkdkList=NULLIF(LTRIM(RTRIM(@ThAkdkList)),'');
 SET @SelectedTables=LOWER(REPLACE(ISNULL(NULLIF(LTRIM(RTRIM(@SelectedTables)),''),'tbio01,treg,tkrs06,t_absensi14'),' ',''));
 DECLARE @tables TABLE(TableName VARCHAR(30) PRIMARY KEY);
 INSERT @tables SELECT DISTINCT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@SelectedTables,',') WHERE LTRIM(RTRIM(value))<>'';
 IF NOT EXISTS(SELECT 1 FROM @tables) OR EXISTS(SELECT 1 FROM @tables WHERE TableName NOT IN('tbio01','treg','tkrs06','t_absensi14')) THROW 51148,'Pilihan tabel pemulihan tidak valid.',1;
 IF NOT EXISTS(SELECT 1 FROM @tables WHERE TableName IN('treg','tkrs06','t_absensi14')) THROW 51149,'Pilih minimal satu tabel Registrasi, KRS, atau Absensi.',1;
 IF EXISTS(SELECT 1 FROM @tables WHERE TableName<>'tbio01') AND NOT EXISTS(SELECT 1 FROM @tables WHERE TableName='tbio01') INSERT @tables VALUES('tbio01');
 SET @SelectedTables='tbio01'+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='treg') THEN ',treg' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='tkrs06') THEN ',tkrs06' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='t_absensi14') THEN ',t_absensi14' ELSE '' END;
 IF @StudentNim IS NULL AND @ThAkdkList IS NULL THROW 51107,'Isi NIM atau pilih Tahun Akademik.',1;
 IF @StudentNim IS NOT NULL AND (LEN(@StudentNim)<>9 OR @StudentNim LIKE '%[^0-9A-Za-z]%') THROW 51108,'NIM harus 9 karakter alfanumerik.',1;
 IF @ThAkdkList IS NOT NULL AND EXISTS(SELECT 1 FROM STRING_SPLIT(@ThAkdkList,',') WHERE LTRIM(RTRIM(value)) NOT LIKE '[0-9][0-9][0-9][0-9][0-9]') THROW 51109,'Daftar Tahun Akademik tidak valid.',1;
 IF @ExpectedStudents IS NOT NULL AND @ExpectedStudents<0 THROW 51141,'Jumlah hasil filter tidak valid.',1;
 DECLARE @agent UNIQUEIDENTIFIER,@job UNIQUEIDENTIFIER=NEWID();
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1;
 IF @agent IS NULL THROW 51103,'Node backup utama belum didaftarkan.',1;
 INSERT dbo.BackupTransferJob(JobId,AgentId,OperationType,TriggerSource,StudentNim,RestoreThAkdkList,SelectedTables,RequestedBy,Status,TotalStudents,ProgressMessage)
 VALUES(@job,@agent,'RESTORE','MANUAL',@StudentNim,@ThAkdkList,@SelectedTables,@RequestedBy,'WAITING',@ExpectedStudents,'Menunggu Database Backup');
 SELECT @job JobId,'WAITING' Status;
END;
GO

/* ========================================================================== 
   BAGIAN 10/17 : 03_restore\02_agent_restore_batches.sql
   ========================================================================== */
/*
 Fungsi: Mengonfirmasi batch pemulihan secara idempotent.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO


CREATE OR ALTER PROCEDURE dbo.sp_AgentConfirmRestoreBatch @ApiKey NVARCHAR(256),@JobId UNIQUEIDENTIFIER,@NimsJson NVARCHAR(MAX),@LastNim CHAR(9)
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM dbo.BackupTransferJob j JOIN dbo.BackupAgentNode a ON a.AgentId=j.AgentId WHERE j.JobId=@JobId AND j.OperationType='RESTORE' AND j.Status IN('CLAIMED','TRANSFERRING') AND a.IsPrimary=1 AND a.IsEnabled=1 AND a.ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey)) THROW 51104,'Job atau token tidak valid.',1;
 ;WITH n AS(SELECT DISTINCT CONVERT(char(9),[value]) Nim1 FROM OPENJSON(@NimsJson) WHERE LEN(CONVERT(varchar(30),[value]))=9)
 MERGE dbo.BackupTransferJobStudent t USING n s ON t.JobId=@JobId AND t.Nim1=s.Nim1
 WHEN MATCHED THEN UPDATE SET Status='RESTORED'
 WHEN NOT MATCHED THEN INSERT(JobId,Nim1,Status) VALUES(@JobId,s.Nim1,'RESTORED');
 UPDATE dbo.BackupTransferJob SET Status='TRANSFERRING',LastProgressNim=@LastNim,ProcessedStudents=(SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId=@JobId AND Status='RESTORED'),LeaseExpiresAt=DATEADD(MINUTE,5,SYSDATETIME()) WHERE JobId=@JobId;
 SELECT LastProgressNim,ProcessedStudents FROM dbo.BackupTransferJob WHERE JobId=@JobId;
END;
GO

/* ========================================================================== 
   BAGIAN 11/17 : 04_maintenance\02_export_backup_job.sql
   ========================================================================== */
/*
 Fungsi: Membuat antrean ekspor database backup.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO


CREATE OR ALTER PROCEDURE dbo.sp_CreateBackupExportJob @RequestedBy VARCHAR(50)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @agent UNIQUEIDENTIFIER,@job UNIQUEIDENTIFIER=NEWID();
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1;
 IF @agent IS NULL THROW 51103,'Node backup utama belum didaftarkan.',1;
 BEGIN TRAN;
 IF EXISTS(SELECT 1 FROM dbo.BackupTransferJob WITH(UPDLOCK,HOLDLOCK) WHERE OperationType='EXPORT' AND Status IN('WAITING','CLAIMED','TRANSFERRING'))
 BEGIN ROLLBACK; THROW 51140,'Masih ada ekspor database yang aktif atau menunggu.',1; END;
 INSERT dbo.BackupTransferJob(JobId,AgentId,OperationType,TriggerSource,RequestedBy,Status,ProgressMessage)
 VALUES(@job,@agent,'EXPORT','MANUAL',@RequestedBy,'WAITING','Menunggu Database Backup');
 COMMIT;
 SELECT @job JobId,'WAITING' Status;
END;
GO

/* ========================================================================== 
   BAGIAN 12/17 : 05_lookup\01_backup_lookup.sql
   ========================================================================== */
/*
 Fungsi: Membuat dan membaca lookup backup melalui antrean agent.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CreateBackupLookupRequest
 @QueryType VARCHAR(10),@SearchKeyword NVARCHAR(100)=NULL,@FilterYear CHAR(4)=NULL,@RequestedBy VARCHAR(50)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @QueryType=UPPER(LTRIM(RTRIM(@QueryType)));
 SET @SearchKeyword=NULLIF(LTRIM(RTRIM(@SearchKeyword)),'');
 SET @FilterYear=NULLIF(LTRIM(RTRIM(@FilterYear)),'');
 IF @QueryType NOT IN('PERIODS','SEARCH') THROW 51150,'Jenis lookup backup tidak valid.',1;
 IF @FilterYear IS NOT NULL AND @FilterYear NOT LIKE '[0-9][0-9][0-9][0-9]' THROW 51151,'Filter tahun tidak valid.',1;
 IF LEN(ISNULL(@SearchKeyword,''))>100 THROW 51152,'Kata pencarian terlalu panjang.',1;
 DECLARE @agent UNIQUEIDENTIFIER,@id UNIQUEIDENTIFIER;
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1;
 IF @agent IS NULL THROW 51103,'Node backup utama belum didaftarkan.',1;
 DELETE dbo.BackupLookupRequest WHERE ExpiresAt<DATEADD(HOUR,-1,SYSDATETIME());
 SELECT TOP(1) @id=LookupId FROM dbo.BackupLookupRequest
 WHERE AgentId=@agent AND QueryType=@QueryType
  AND ISNULL(SearchKeyword,'')=ISNULL(@SearchKeyword,'') AND ISNULL(FilterYear,'')=ISNULL(@FilterYear,'')
  AND ((Status IN('WAITING','CLAIMED') AND ExpiresAt>SYSDATETIME()) OR (Status='SUCCESS' AND CompletedAt>DATEADD(MINUTE,-5,SYSDATETIME())))
 ORDER BY CreatedAt DESC;
 IF @id IS NULL
 BEGIN
  SET @id=NEWID();
  INSERT dbo.BackupLookupRequest(LookupId,AgentId,QueryType,SearchKeyword,FilterYear,RequestedBy,Status)
  VALUES(@id,@agent,@QueryType,@SearchKeyword,@FilterYear,@RequestedBy,'WAITING');
 END;
 SELECT LookupId,Status,ResultJson,ErrorMessage,SearchKeyword,FilterYear FROM dbo.BackupLookupRequest WHERE LookupId=@id;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_GetBackupLookupRequest @LookupId UNIQUEIDENTIFIER
AS
BEGIN
 SET NOCOUNT ON;
 SELECT LookupId,QueryType,Status,ResultJson,ErrorMessage,SearchKeyword,FilterYear,CreatedAt,CompletedAt,ExpiresAt
 FROM dbo.BackupLookupRequest WHERE LookupId=@LookupId AND ExpiresAt>SYSDATETIME();
END;
GO

/* ========================================================================== 
   BAGIAN 13/17 : 06_agent\01_claim_job.sql
   ========================================================================== */
/*
 Fungsi: Mengambil satu job dan memulihkan lease yang kedaluwarsa.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AgentClaimBackupTransferJob @ApiKey NVARCHAR(256),@LeaseMinutes INT=5
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @agent UNIQUEIDENTIFIER,@job UNIQUEIDENTIFIER;
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1 AND ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey);
 IF @agent IS NULL THROW 51104,'Token agent tidak valid.',1;
 BEGIN TRAN;
 UPDATE dbo.BackupTransferJob SET Status=CASE WHEN RetryCount>=5 THEN 'FAILED' ELSE 'WAITING' END,
  RetryCount=RetryCount+1,LeaseExpiresAt=NULL,ProgressMessage=CASE WHEN RetryCount>=5 THEN NULL ELSE 'Menunggu Database Backup' END,ResultMessage=NULL,ErrorMessage=CASE WHEN RetryCount>=5 THEN 'Batas retry agent terlampaui.' ELSE NULL END,
  CompletedAt=CASE WHEN RetryCount>=5 THEN SYSDATETIME() ELSE CompletedAt END
 WHERE AgentId=@agent AND Status IN('CLAIMED','TRANSFERRING') AND LeaseExpiresAt<SYSDATETIME();
 SELECT TOP(1) @job=JobId FROM dbo.BackupTransferJob WITH(UPDLOCK,READPAST)
 WHERE AgentId=@agent AND Status='WAITING' ORDER BY CreatedAt,JobId;
 IF @job IS NOT NULL UPDATE dbo.BackupTransferJob SET Status='CLAIMED',StartedAt=COALESCE(StartedAt,SYSDATETIME()),LeaseExpiresAt=DATEADD(MINUTE,@LeaseMinutes,SYSDATETIME()) WHERE JobId=@job;
 COMMIT;
 SELECT JobId,OperationType,CutoffThAkdk,StudentNim,RestoreThAkdkList,SelectedTables,LastProgressNim,RetryCount,
  (SELECT COUNT(*) FROM dbo.BackupTransferJobStudent s WHERE s.JobId=j.JobId) TargetStudents
 FROM dbo.BackupTransferJob j WHERE JobId=@job;
END;
GO

/* ========================================================================== 
   BAGIAN 14/17 : 06_agent\02_sync_inventory.sql
   ========================================================================== */
/*
 Fungsi: Menyinkronkan inventaris backup per Tahun Akademik.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO


CREATE OR ALTER PROCEDURE dbo.sp_AgentSyncPeriodInventory @ApiKey NVARCHAR(256),@InventoryJson NVARCHAR(MAX)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF ISJSON(@InventoryJson)<>1 THROW 51112,'Inventaris agent tidak valid.',1;
 DECLARE @agent UNIQUEIDENTIFIER;
 SELECT @agent=AgentId FROM dbo.BackupAgentNode WHERE IsPrimary=1 AND IsEnabled=1 AND ApiKeyHash=HASHBYTES('SHA2_256',@ApiKey);
 IF @agent IS NULL THROW 51104,'Token agent tidak valid.',1;
 DECLARE @items TABLE(ThAkdk CHAR(5) PRIMARY KEY,StudentCount INT,LatestStudentCount INT);
 INSERT @items SELECT CONVERT(char(5),JSON_VALUE([value],'$.thAkdk')),CONVERT(int,JSON_VALUE([value],'$.studentCount')),CONVERT(int,JSON_VALUE([value],'$.latestStudentCount')) FROM OPENJSON(@InventoryJson) WHERE JSON_VALUE([value],'$.thAkdk') LIKE '[0-9][0-9][0-9][0-9][0-9]';
 BEGIN TRAN;
 DELETE p FROM dbo.BackupAgentPeriodInventory p WHERE p.AgentId=@agent AND NOT EXISTS(SELECT 1 FROM @items i WHERE i.ThAkdk=p.ThAkdk);
 MERGE dbo.BackupAgentPeriodInventory t USING @items s ON t.AgentId=@agent AND t.ThAkdk=s.ThAkdk
 WHEN MATCHED THEN UPDATE SET StudentCount=s.StudentCount,LatestStudentCount=s.LatestStudentCount,UpdatedAt=SYSDATETIME()
 WHEN NOT MATCHED THEN INSERT(AgentId,ThAkdk,StudentCount,LatestStudentCount) VALUES(@agent,s.ThAkdk,s.StudentCount,s.LatestStudentCount);

 -- Hitung verifikasi data aktif (live) vs data backup untuk periode bersangkutan
 ;WITH LiveAcademicRows AS (
  SELECT DISTINCT r.th_akdk, r.nim1 FROM dbo.treg r JOIN @items i ON i.ThAkdk = r.th_akdk
  UNION
  SELECT DISTINCT k.th_akdk, k.nim1 FROM dbo.tkrs06 k JOIN @items i ON i.ThAkdk = k.th_akdk
  UNION
  SELECT DISTINCT a.th_akdk, a.nim1 FROM dbo.t_absensi14 a JOIN @items i ON i.ThAkdk = a.th_akdk
 ),
 LiveCounts AS (
  SELECT a.th_akdk, COUNT(DISTINCT a.nim1) AS LiveCount
  FROM LiveAcademicRows a
  JOIN dbo.tbio01 b ON b.nim1 = a.nim1
  GROUP BY a.th_akdk
 )
 UPDATE p
 SET 
  p.LiveStudentCount = ISNULL(l.LiveCount, 0),
  p.VerificationStatus = CASE 
   WHEN p.StudentCount = ISNULL(l.LiveCount, 0) THEN 'VERIFIED' 
   WHEN ISNULL(l.LiveCount, 0) = 0 AND p.StudentCount > 0 THEN 'ARCHIVED'
   ELSE 'MISMATCH' 
  END,
  p.VerifiedAt = SYSDATETIME()
 FROM dbo.BackupAgentPeriodInventory p
 LEFT JOIN LiveCounts l ON l.th_akdk = p.ThAkdk
 WHERE p.AgentId = @agent;

 COMMIT;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_VerifyBackupPeriodInventory @ThAkdk CHAR(5) = NULL
AS
BEGIN
 SET NOCOUNT ON;

 DECLARE @targets TABLE(ThAkdk CHAR(5) PRIMARY KEY);
 IF @ThAkdk IS NOT NULL AND @ThAkdk <> ''
  INSERT @targets(ThAkdk) VALUES(@ThAkdk);
 ELSE
  INSERT @targets(ThAkdk) SELECT DISTINCT ThAkdk FROM dbo.BackupAgentPeriodInventory;

 ;WITH LiveAcademicRows AS (
  SELECT DISTINCT r.th_akdk, r.nim1 FROM dbo.treg r JOIN @targets t ON t.ThAkdk = r.th_akdk
  UNION
  SELECT DISTINCT k.th_akdk, k.nim1 FROM dbo.tkrs06 k JOIN @targets t ON t.ThAkdk = k.th_akdk
  UNION
  SELECT DISTINCT a.th_akdk, a.nim1 FROM dbo.t_absensi14 a JOIN @targets t ON t.ThAkdk = a.th_akdk
 ),
 LiveCounts AS (
  SELECT a.th_akdk, COUNT(DISTINCT a.nim1) AS LiveCount
  FROM LiveAcademicRows a
  JOIN dbo.tbio01 b ON b.nim1 = a.nim1
  GROUP BY a.th_akdk
 )
 UPDATE p
 SET 
  p.LiveStudentCount = ISNULL(l.LiveCount, 0),
  p.VerificationStatus = CASE 
   WHEN p.StudentCount = ISNULL(l.LiveCount, 0) THEN 'VERIFIED' 
   WHEN ISNULL(l.LiveCount, 0) = 0 AND p.StudentCount > 0 THEN 'ARCHIVED'
   ELSE 'MISMATCH' 
  END,
  p.VerifiedAt = SYSDATETIME()
 FROM dbo.BackupAgentPeriodInventory p
 JOIN @targets t ON t.ThAkdk = p.ThAkdk
 LEFT JOIN LiveCounts l ON l.th_akdk = p.ThAkdk;
END;
GO

/* ========================================================================== 
   BAGIAN 14B : Verifikasi Integritas Isi Baris (SHA-256 + Bucket/Merkle Digest)
   ========================================================================== */
/* 1. Perluasan kolom ringkasan verifikasi isi pada BackupAgentPeriodInventory */
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'ContentStatus') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory
        ADD ContentStatus VARCHAR(25) NULL CONSTRAINT DF_BackupAgentPeriodInventory_ContentStatus DEFAULT('UNVERIFIED');
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'ContentMismatchCount') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory
        ADD ContentMismatchCount INT NOT NULL CONSTRAINT DF_BackupAgentPeriodInventory_ContentMismatchCount DEFAULT(0);
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'ContentVerifiedAt') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory
        ADD ContentVerifiedAt DATETIME2(0) NULL;
GO
IF COL_LENGTH(N'dbo.BackupAgentPeriodInventory', N'ContentDigest') IS NULL
    ALTER TABLE dbo.BackupAgentPeriodInventory
        ADD ContentDigest CHAR(64) NULL;
GO

/* 2. Tabel Antrean Pekerjaan Verifikasi Isi Data */
IF OBJECT_ID(N'dbo.BackupContentVerificationJob', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupContentVerificationJob
    (
        VerificationId UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_BackupContentVerificationJob PRIMARY KEY DEFAULT NEWID(),
        AgentId UNIQUEIDENTIFIER NOT NULL,
        TargetThAkdk CHAR(5) NULL,
        BucketCount INT NOT NULL CONSTRAINT DF_BackupContentVerificationJob_BucketCount DEFAULT(128),
        Status VARCHAR(20) NOT NULL CONSTRAINT DF_BackupContentVerificationJob_Status DEFAULT('WAITING'),
        RequestedBy VARCHAR(50) NOT NULL,
        MatchedTables INT NOT NULL CONSTRAINT DF_BackupContentVerificationJob_MatchedTables DEFAULT(0),
        MismatchedTables INT NOT NULL CONSTRAINT DF_BackupContentVerificationJob_MismatchedTables DEFAULT(0),
        TotalDiffRows INT NOT NULL CONSTRAINT DF_BackupContentVerificationJob_TotalDiffRows DEFAULT(0),
        ProgressMessage NVARCHAR(500) NULL,
        ErrorMessage NVARCHAR(2000) NULL,
        LeaseExpiresAt DATETIME2(0) NULL,
        CreatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupContentVerificationJob_CreatedAt DEFAULT SYSDATETIME(),
        StartedAt DATETIME2(0) NULL,
        CompletedAt DATETIME2(0) NULL,
        CONSTRAINT FK_BackupContentVerificationJob_Agent FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId),
        CONSTRAINT CK_BackupContentVerificationJob_Status CHECK(Status IN('WAITING','CLAIMED','PROCESSING','SUCCESS','FAILED'))
    );
    CREATE INDEX IX_BackupContentVerificationJob_Queue ON dbo.BackupContentVerificationJob(AgentId, Status, CreatedAt DESC);
END;
GO

/* 3. Tabel Hasil Perbandingan Digest Level-1 per (Periode, Tabel) */
IF OBJECT_ID(N'dbo.BackupContentVerificationPeriod', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupContentVerificationPeriod
    (
        VerificationId UNIQUEIDENTIFIER NOT NULL,
        AgentId UNIQUEIDENTIFIER NOT NULL,
        ThAkdk CHAR(5) NOT NULL,
        TableName VARCHAR(30) NOT NULL,
        LiveRowCount BIGINT NOT NULL CONSTRAINT DF_BackupContentVerificationPeriod_LiveRows DEFAULT(0),
        BackupRowCount BIGINT NOT NULL CONSTRAINT DF_BackupContentVerificationPeriod_BackupRows DEFAULT(0),
        LiveDigest CHAR(64) NULL,
        BackupDigest CHAR(64) NULL,
        Status VARCHAR(25) NOT NULL,
        MismatchRowCount INT NOT NULL CONSTRAINT DF_BackupContentVerificationPeriod_MismatchRows DEFAULT(0),
        VerifiedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupContentVerificationPeriod_VerifiedAt DEFAULT SYSDATETIME(),
        CONSTRAINT PK_BackupContentVerificationPeriod PRIMARY KEY(VerificationId, ThAkdk, TableName),
        CONSTRAINT FK_BackupContentVerificationPeriod_Job FOREIGN KEY(VerificationId) REFERENCES dbo.BackupContentVerificationJob(VerificationId) ON DELETE CASCADE,
        CONSTRAINT FK_BackupContentVerificationPeriod_Agent FOREIGN KEY(AgentId) REFERENCES dbo.BackupAgentNode(AgentId),
        CONSTRAINT CK_BackupContentVerificationPeriod_Status CHECK(Status IN('MATCH','MISMATCH','ARCHIVED'))
    );
    CREATE INDEX IX_BackupContentVerificationPeriod_Latest ON dbo.BackupContentVerificationPeriod(AgentId, ThAkdk, TableName, VerifiedAt DESC);
END;
GO

/* 4. Tabel Rincian Perbedaan Isi Baris (Level-3 Merkle Drill-Down) */
IF OBJECT_ID(N'dbo.BackupContentVerificationDiff', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.BackupContentVerificationDiff
    (
        DiffId BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_BackupContentVerificationDiff PRIMARY KEY,
        VerificationId UNIQUEIDENTIFIER NOT NULL,
        ThAkdk CHAR(5) NOT NULL,
        TableName VARCHAR(30) NOT NULL,
        Nim1 CHAR(9) NOT NULL,
        RowKey NVARCHAR(250) NOT NULL,
        DiffType VARCHAR(25) NOT NULL,
        LiveRowHash CHAR(64) NULL,
        BackupRowHash CHAR(64) NULL,
        LivePreviewJson NVARCHAR(MAX) NULL,
        BackupPreviewJson NVARCHAR(MAX) NULL,
        CreatedAt DATETIME2(0) NOT NULL CONSTRAINT DF_BackupContentVerificationDiff_CreatedAt DEFAULT SYSDATETIME(),
        CONSTRAINT FK_BackupContentVerificationDiff_Job FOREIGN KEY(VerificationId) REFERENCES dbo.BackupContentVerificationJob(VerificationId) ON DELETE CASCADE,
        CONSTRAINT CK_BackupContentVerificationDiff_Type CHECK(DiffType IN('MISSING_IN_BACKUP','EXTRA_IN_BACKUP','CONTENT_MISMATCH'))
    );
    CREATE INDEX IX_BackupContentVerificationDiff_Lookup ON dbo.BackupContentVerificationDiff(VerificationId, ThAkdk, TableName, Nim1);
END;
GO

/* 5. Helper: Bangun Ekspresi Kanonik & RowKey Deterministik dari sys.columns
   Menghasilkan ekspresi T-SQL yang identik untuk database aktif maupun database backup. */
CREATE OR ALTER PROCEDURE dbo.sp_GetCanonicalTableMetadata
    @TableName VARCHAR(30),
    @IsBackupTable BIT = 0,
    @CanonicalExpr NVARCHAR(MAX) OUTPUT,
    @KeyExpr NVARCHAR(MAX) OUTPUT,
    @PreviewSelectExpr NVARCHAR(MAX) OUTPUT,
    @FastChecksumExpr NVARCHAR(MAX) = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @cleanTable VARCHAR(30) = LOWER(LTRIM(RTRIM(@TableName)));
    IF @cleanTable NOT IN ('tbio01','treg','tkrs06','t_absensi14')
        THROW 51301, 'Nama tabel verifikasi tidak valid.', 1;

    DECLARE @physTable SYSNAME = CASE WHEN @IsBackupTable = 1 THEN @cleanTable + '_backup' ELSE @cleanTable END;
    DECLARE @objId INT = OBJECT_ID(N'dbo.' + @physTable, N'U');
    IF @objId IS NULL
        THROW 51302, 'Tabel target untuk metadata hash tidak ditemukan.', 1;

    /* Deteksi apakah tabel memiliki kolom LOB besar; hindari NVARCHAR(MAX) pada kolom biasa agar hash jauh lebih cepat */
    DECLARE @hasLob BIT = CASE WHEN EXISTS (
        SELECT 1
        FROM sys.columns c
        JOIN sys.types t ON t.user_type_id = c.user_type_id
        WHERE c.object_id = @objId
          AND c.is_computed = 0
          AND (
              t.name IN ('text','ntext','image','xml')
              OR c.max_length = -1
              OR (t.name IN ('binary','varbinary','varchar','nvarchar') AND c.max_length > 2000)
          )
    ) THEN 1 ELSE 0 END;

    /* Bangun ekspresi kanonik semua kolom non-computed, non-timestamp urut abjad nama kolom */
    SELECT @CanonicalExpr = STUFF((
        SELECT N' + NCHAR(31) + N''[' + LOWER(c.name) + N']='' + ' +
            CASE
                WHEN t.name IN ('date') THEN N'ISNULL(CONVERT(NVARCHAR(10),src.' + QUOTENAME(c.name) + N',23),N''<NULL>'')'
                WHEN t.name IN ('datetime','smalldatetime','datetime2') THEN N'ISNULL(CONVERT(NVARCHAR(33),src.' + QUOTENAME(c.name) + N',126),N''<NULL>'')'
                WHEN t.name IN ('datetimeoffset') THEN N'ISNULL(CONVERT(NVARCHAR(40),src.' + QUOTENAME(c.name) + N',127),N''<NULL>'')'
                WHEN t.name IN ('time') THEN N'ISNULL(CONVERT(NVARCHAR(20),src.' + QUOTENAME(c.name) + N',108),N''<NULL>'')'
                WHEN t.name IN ('binary','varbinary','image') THEN
                    CASE WHEN t.name = 'image' OR c.max_length = -1 OR c.max_length > 2000
                         THEN N'ISNULL(CONVERT(NVARCHAR(MAX),src.' + QUOTENAME(c.name) + N',1),N''<NULL>'')'
                         ELSE N'ISNULL(CONVERT(NVARCHAR(4000),src.' + QUOTENAME(c.name) + N',1),N''<NULL>'')'
                    END
                WHEN t.name IN ('float','real') THEN N'ISNULL(CONVERT(NVARCHAR(50),src.' + QUOTENAME(c.name) + N',2),N''<NULL>'')'
                WHEN t.name IN ('int','bigint','smallint','tinyint','bit','decimal','numeric','money','smallmoney') THEN N'ISNULL(CONVERT(NVARCHAR(60),src.' + QUOTENAME(c.name) + N'),N''<NULL>'')'
                WHEN t.name IN ('text','ntext','xml') OR c.max_length = -1 OR c.max_length > 2000 THEN N'ISNULL(CONVERT(NVARCHAR(MAX),src.' + QUOTENAME(c.name) + N'),N''<NULL>'')'
                ELSE N'ISNULL(CONVERT(NVARCHAR(2000),src.' + QUOTENAME(c.name) + N'),N''<NULL>'')'
            END
        FROM sys.columns c
        JOIN sys.types t ON t.user_type_id = c.user_type_id
        WHERE c.object_id = @objId
          AND c.is_computed = 0
          AND t.name NOT IN ('timestamp','rowversion')
        ORDER BY LOWER(c.name), c.column_id
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 15, N'');

    IF @CanonicalExpr IS NULL OR @CanonicalExpr = N''
        THROW 51303, 'Tabel tidak memiliki kolom yang dapat di-hash.', 1;

    IF @hasLob = 1
        SET @CanonicalExpr = N'CONVERT(NVARCHAR(MAX), N'''') + ' + @CanonicalExpr;

    /* Bangun ekspresi Preview JSON ringkas (kualifikasi src. agar tidak ambigu saat JOIN) */
    SELECT @PreviewSelectExpr = STUFF((
        SELECT N', src.' + QUOTENAME(c.name)
        FROM sys.columns c
        JOIN sys.types t ON t.user_type_id = c.user_type_id
        WHERE c.object_id = @objId
          AND c.is_computed = 0
          AND t.name NOT IN ('timestamp','rowversion','image','varbinary','binary')
        ORDER BY c.column_id
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 2, N'');

    /* Temukan kolom kunci unik dari index atau fallback baku LINTAR */
    DECLARE @keys TABLE (Ord INT IDENTITY(1,1), ColName SYSNAME);
    DECLARE @indexId INT = (
        SELECT TOP(1) i.index_id
        FROM sys.indexes i
        WHERE i.object_id = @objId AND i.is_unique = 1 AND i.is_disabled = 0 AND i.has_filter = 0
        ORDER BY i.is_primary_key DESC, i.index_id
    );

    IF @indexId IS NOT NULL
    BEGIN
        INSERT @keys(ColName)
        SELECT c.name
        FROM sys.index_columns ic
        JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
        WHERE ic.object_id = @objId AND ic.index_id = @indexId AND ic.is_included_column = 0
        ORDER BY ic.key_ordinal;
    END;

    IF NOT EXISTS (SELECT 1 FROM @keys)
    BEGIN
        IF @cleanTable = 'tbio01' INSERT @keys(ColName) VALUES ('nim1');
        ELSE IF @cleanTable = 'treg' INSERT @keys(ColName) VALUES ('th_akdk'),('nim1');
        ELSE IF @cleanTable = 'tkrs06' INSERT @keys(ColName) VALUES ('th_akdk'),('nim1'),('kode_mk'),('kd_kls');
        ELSE IF @cleanTable = 't_absensi14' INSERT @keys(ColName) VALUES ('th_akdk'),('kd_mk'),('kd_kls'),('jns_kul'),('tgl_temu'),('nim1'),('temuke');
    END;

    SELECT @KeyExpr = STUFF((
        SELECT N' + N''|'' + ISNULL(LTRIM(RTRIM(CONVERT(NVARCHAR(100),' +
            CASE WHEN t.name IN ('datetime','smalldatetime','datetime2') THEN N'CONVERT(NVARCHAR(33),src.' + QUOTENAME(k.ColName) + N',126)'
                 WHEN t.name = 'date' THEN N'CONVERT(NVARCHAR(10),src.' + QUOTENAME(k.ColName) + N',23)'
                 ELSE N'src.' + QUOTENAME(k.ColName)
            END + N'))),N'''')'
        FROM @keys k
        JOIN sys.columns c ON c.object_id = @objId AND LOWER(c.name) = LOWER(k.ColName)
        JOIN sys.types t ON t.user_type_id = c.user_type_id
        ORDER BY k.Ord
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 10, N'');

    IF @KeyExpr IS NULL OR @KeyExpr = N''
        SET @KeyExpr = N'LTRIM(RTRIM(CONVERT(NVARCHAR(100),src.nim1)))';

    /* Bangun daftar kolom untuk agregasi cepat native SQL (BINARY_CHECKSUM + CHECKSUM) pada Level-1 */
    SELECT @FastChecksumExpr = STUFF((
        SELECT N', ' +
            CASE
                WHEN c.max_length = -1 THEN N'CONVERT(NVARCHAR(4000),src.' + QUOTENAME(c.name) + N')'
                ELSE N'src.' + QUOTENAME(c.name)
            END
        FROM sys.columns c
        JOIN sys.types t ON t.user_type_id = c.user_type_id
        WHERE c.object_id = @objId
          AND c.is_computed = 0
          AND t.name NOT IN ('timestamp','rowversion','text','ntext','image','xml','geography','geometry','hierarchyid')
        ORDER BY LOWER(c.name), c.column_id
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 2, N'');

    IF @FastChecksumExpr IS NULL OR @FastChecksumExpr = N''
        SET @FastChecksumExpr = N'src.nim1';
END;
GO

/* 6. Hitung Digest Level-1 pada Database Aktif per (ThAkdk, TableName) */
CREATE OR ALTER PROCEDURE dbo.sp_ComputeLivePeriodDigests
    @ThAkdkList NVARCHAR(MAX),
    @TableName VARCHAR(30) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @periods TABLE (ThAkdk CHAR(5) PRIMARY KEY);
    INSERT @periods(ThAkdk)
    SELECT DISTINCT CONVERT(CHAR(5), LTRIM(RTRIM(value)))
    FROM STRING_SPLIT(ISNULL(@ThAkdkList, ''), ',')
    WHERE LTRIM(RTRIM(value)) LIKE '[0-9][0-9][0-9][0-9][0-9]';

    DECLARE @createdTemp BIT = 0;
    IF OBJECT_ID('tempdb..#LivePeriodDigests') IS NULL
    BEGIN
        SET @createdTemp = 1;
        CREATE TABLE #LivePeriodDigests
        (
            ThAkdk CHAR(5) NOT NULL,
            TableName VARCHAR(30) NOT NULL,
            RowCnt BIGINT NOT NULL,
            DigestHash CHAR(64) NOT NULL,
            PRIMARY KEY (ThAkdk, TableName)
        );
    END
    ELSE
    BEGIN
        TRUNCATE TABLE #LivePeriodDigests;
    END;

    DECLARE @tables TABLE (TableName VARCHAR(30) PRIMARY KEY);
    IF NULLIF(LTRIM(RTRIM(@TableName)), '') IS NOT NULL
        INSERT @tables VALUES (LOWER(LTRIM(RTRIM(@TableName))));
    ELSE
        INSERT @tables VALUES ('tbio01'),('treg'),('tkrs06'),('t_absensi14');

    DECLARE @curTable VARCHAR(30), @canonicalExpr NVARCHAR(MAX), @keyExpr NVARCHAR(MAX), @prevExpr NVARCHAR(MAX), @fastExpr NVARCHAR(MAX), @sql NVARCHAR(MAX);
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT TableName FROM @tables;
    OPEN cur;
    FETCH NEXT FROM cur INTO @curTable;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.sp_GetCanonicalTableMetadata @curTable, 0, @canonicalExpr OUTPUT, @keyExpr OUTPUT, @prevExpr OUTPUT, @fastExpr OUTPUT;

        IF @curTable = 'tbio01'
        BEGIN
            SET @sql = N'
                IF OBJECT_ID(''tempdb..#LivePeriodNims'') IS NOT NULL DROP TABLE #LivePeriodNims;
                CREATE TABLE #LivePeriodNims (ThAkdk CHAR(5) NOT NULL, nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, nim1));
                INSERT #LivePeriodNims(ThAkdk, nim1)
                SELECT DISTINCT p.ThAkdk, r.nim1 FROM @p p JOIN dbo.treg r ON r.th_akdk = p.ThAkdk
                UNION
                SELECT DISTINCT p.ThAkdk, k.nim1 FROM @p p JOIN dbo.tkrs06 k ON k.th_akdk = p.ThAkdk
                UNION
                SELECT DISTINCT p.ThAkdk, a.nim1 FROM @p p JOIN dbo.t_absensi14 a ON a.th_akdk = p.ThAkdk;

                ;WITH FastRows AS (
                    SELECT pn.ThAkdk,
                           BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                           CHECKSUM(' + @fastExpr + N') AS Cs
                    FROM #LivePeriodNims pn
                    JOIN dbo.tbio01 src ON src.nim1 = pn.nim1
                )
                INSERT #LivePeriodDigests(ThAkdk, TableName, RowCnt, DigestHash)
                SELECT
                    p.ThAkdk,
                    ''tbio01'',
                    COUNT_BIG(f.Bc),
                    LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                        CONVERT(VARCHAR(30), COUNT_BIG(f.Bc)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Bc), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Bc)), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Cs), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Cs)), 0))
                    )), 2))
                FROM @p p
                LEFT JOIN FastRows f ON f.ThAkdk = p.ThAkdk
                GROUP BY p.ThAkdk;';
        END
        ELSE
        BEGIN
            SET @sql = N'
                ;WITH FastRows AS (
                    SELECT p.ThAkdk,
                           BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                           CHECKSUM(' + @fastExpr + N') AS Cs
                    FROM dbo.' + QUOTENAME(@curTable) + N' src
                    JOIN @p p ON p.ThAkdk = src.th_akdk
                    WHERE EXISTS (SELECT 1 FROM dbo.tbio01 b WHERE b.nim1 = src.nim1)
                )
                INSERT #LivePeriodDigests(ThAkdk, TableName, RowCnt, DigestHash)
                SELECT
                    p.ThAkdk,
                    ''' + @curTable + N''',
                    COUNT_BIG(f.Bc),
                    LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                        CONVERT(VARCHAR(30), COUNT_BIG(f.Bc)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Bc), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Bc)), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Cs), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Cs)), 0))
                    )), 2))
                FROM @p p
                LEFT JOIN FastRows f ON f.ThAkdk = p.ThAkdk
                GROUP BY p.ThAkdk;';
        END;

        /* Jalankan via temp table karena @p tidak bisa langsung diteruskan sebagai TVP tanpa tipe global */
        IF OBJECT_ID('tempdb..#TargetPeriods') IS NOT NULL DROP TABLE #TargetPeriods;
        SELECT ThAkdk INTO #TargetPeriods FROM @periods;
        SET @sql = REPLACE(@sql, N'FROM @p p', N'FROM #TargetPeriods p');
        SET @sql = REPLACE(@sql, N'JOIN @p p', N'JOIN #TargetPeriods p');
        EXEC sys.sp_executesql @sql;

        FETCH NEXT FROM cur INTO @curTable;
    END;
    CLOSE cur;
    DEALLOCATE cur;

    IF @createdTemp = 1
        SELECT ThAkdk, TableName, RowCnt, DigestHash FROM #LivePeriodDigests;
END;
GO

/* 7. Permintaan Verifikasi Isi Data dari Web UI */
CREATE OR ALTER PROCEDURE dbo.sp_RequestContentVerification
    @ThAkdk CHAR(5) = NULL,
    @RequestedBy VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    /* Jalankan juga verifikasi jumlah mahasiswa agar status ringkasan ikut mutakhir */
    EXEC dbo.sp_VerifyBackupPeriodInventory @ThAkdk = @ThAkdk;

    DECLARE @agent UNIQUEIDENTIFIER, @id UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1;
    IF @agent IS NULL THROW 51103, 'Node backup utama belum didaftarkan.', 1;

    DECLARE @cleanTa CHAR(5) = NULLIF(LTRIM(RTRIM(@ThAkdk)), '');
    IF @cleanTa IS NOT NULL AND @cleanTa NOT LIKE '[0-9][0-9][0-9][0-9][0-9]'
        THROW 51304, 'Tahun Akademik target verifikasi tidak valid.', 1;

    BEGIN TRAN;
    /* Tandai antrean WAITING yang tidak diambil agent > 5 menit sebagai FAILED */
    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED',
        CompletedAt = SYSDATETIME(),
        LeaseExpiresAt = NULL,
        ErrorMessage = 'Antrean verifikasi isi tidak diambil oleh agent dalam batas waktu 5 menit. Pastikan layanan BackupAgent sedang berjalan dan terbaru.'
    WHERE AgentId = @agent
      AND Status = 'WAITING'
      AND CreatedAt < DATEADD(MINUTE, -5, SYSDATETIME());

    /* Tandai job verifikasi yang lease-nya kedaluwarsa > 10 menit sebagai FAILED */
    DECLARE @expired TABLE (VerificationId UNIQUEIDENTIFIER PRIMARY KEY);
    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED',
        CompletedAt = SYSDATETIME(),
        LeaseExpiresAt = NULL,
        ErrorMessage = 'Batas waktu tunggu verifikasi oleh agent kedaluwarsa.'
    OUTPUT INSERTED.VerificationId INTO @expired(VerificationId)
    WHERE AgentId = @agent
      AND Status IN ('CLAIMED', 'PROCESSING')
      AND LeaseExpiresAt < SYSDATETIME();

    DECLARE @eid UNIQUEIDENTIFIER;
    DECLARE curE CURSOR LOCAL FAST_FORWARD FOR SELECT VerificationId FROM @expired;
    OPEN curE;
    FETCH NEXT FROM curE INTO @eid;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.sp_FlushContentVerificationInventory @VerificationId = @eid, @AgentId = @agent, @OnlyNonMismatch = 0;
        FETCH NEXT FROM curE INTO @eid;
    END;
    CLOSE curE;
    DEALLOCATE curE;

    /* Reuse job WAITING/CLAIMED/PROCESSING yang masih aktif dengan cakupan sama */
    SELECT TOP(1) @id = VerificationId
    FROM dbo.BackupContentVerificationJob WITH (UPDLOCK, HOLDLOCK)
    WHERE AgentId = @agent
      AND Status IN ('WAITING', 'CLAIMED', 'PROCESSING')
      AND ISNULL(TargetThAkdk, '') = ISNULL(@cleanTa, '')
    ORDER BY CreatedAt DESC;

    IF @id IS NULL
    BEGIN
        SET @id = NEWID();
        INSERT dbo.BackupContentVerificationJob(VerificationId, AgentId, TargetThAkdk, BucketCount, Status, RequestedBy, ProgressMessage)
        VALUES(@id, @agent, @cleanTa, 128, 'WAITING', @RequestedBy, 'Menunggu agent menghitung SHA-256 & Merkle digest database backup');
    END;
    COMMIT;

    SELECT VerificationId, TargetThAkdk, BucketCount, Status, ProgressMessage, CreatedAt
    FROM dbo.BackupContentVerificationJob WHERE VerificationId = @id;
END;
GO

/* 8. Agent Claim Job Verifikasi Isi + Metadata Kanonik */
CREATE OR ALTER PROCEDURE dbo.sp_AgentClaimContentVerification
    @ApiKey NVARCHAR(256)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @agent UNIQUEIDENTIFIER, @id UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    BEGIN TRAN;
    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED', CompletedAt = SYSDATETIME(), LeaseExpiresAt = NULL,
        ErrorMessage = 'Antrean verifikasi isi tidak diambil oleh agent dalam batas waktu 5 menit.'
    WHERE AgentId = @agent AND Status = 'WAITING' AND CreatedAt < DATEADD(MINUTE, -5, SYSDATETIME());

    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED', CompletedAt = SYSDATETIME(), LeaseExpiresAt = NULL,
        ErrorMessage = 'Verifikasi isi kedaluwarsa sebelum diselesaikan agent.'
    WHERE AgentId = @agent AND Status IN ('CLAIMED', 'PROCESSING') AND LeaseExpiresAt < SYSDATETIME();

    SELECT TOP(1) @id = VerificationId
    FROM dbo.BackupContentVerificationJob WITH (UPDLOCK, READPAST)
    WHERE AgentId = @agent AND Status = 'WAITING'
    ORDER BY CreatedAt, VerificationId;

    IF @id IS NOT NULL
    BEGIN
        UPDATE dbo.BackupContentVerificationJob
        SET Status = 'CLAIMED',
            StartedAt = COALESCE(StartedAt, SYSDATETIME()),
            LeaseExpiresAt = DATEADD(MINUTE, 30, SYSDATETIME()),
            ProgressMessage = 'Memulai pemeriksaan isi data pada database backup'
        WHERE VerificationId = @id;
    END;
    COMMIT;

    SELECT VerificationId, TargetThAkdk, BucketCount, Status
    FROM dbo.BackupContentVerificationJob WHERE VerificationId = @id;
END;
GO

/* 9. Level-1: Bandingkan Digest per (Periode, Tabel) antara Backup & Aktif */
CREATE OR ALTER PROCEDURE dbo.sp_AgentComparePeriodDigests
    @ApiKey NVARCHAR(256),
    @VerificationId UNIQUEIDENTIFIER = NULL,
    @BackupDigestsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@BackupDigestsJson) <> 1 THROW 51305, 'Payload digest periode tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    IF @VerificationId IS NULL
    BEGIN
        SET @VerificationId = NEWID();
        INSERT dbo.BackupContentVerificationJob(VerificationId, AgentId, TargetThAkdk, BucketCount, Status, RequestedBy, StartedAt, LeaseExpiresAt, ProgressMessage)
        VALUES(@VerificationId, @agent, NULL, 128, 'PROCESSING', 'AgentAuto', SYSDATETIME(), DATEADD(MINUTE, 10, SYSDATETIME()), 'Membandingkan digest SHA-256 periode');
    END
    ELSE
    BEGIN
        UPDATE dbo.BackupContentVerificationJob
        SET Status = 'PROCESSING',
            LeaseExpiresAt = DATEADD(MINUTE, 30, SYSDATETIME()),
            ProgressMessage = CASE WHEN ProgressMessage LIKE '\[%\]%' ESCAPE '\' THEN ProgressMessage ELSE 'Membandingkan isi data antara database aktif dan backup' END
        WHERE VerificationId = @VerificationId AND AgentId = @agent;
        IF @@ROWCOUNT <> 1 THROW 51306, 'VerificationId tidak ditemukan untuk agent ini.', 1;
    END;

    DECLARE @backup TABLE
    (
        ThAkdk CHAR(5) NOT NULL,
        TableName VARCHAR(30) NOT NULL,
        BackupRowCount BIGINT NOT NULL,
        BackupDigest CHAR(64) NOT NULL,
        PRIMARY KEY (ThAkdk, TableName)
    );

    INSERT @backup(ThAkdk, TableName, BackupRowCount, BackupDigest)
    SELECT
        CONVERT(CHAR(5), LTRIM(RTRIM(JSON_VALUE([value], '$.thAkdk')))),
        LOWER(LTRIM(RTRIM(JSON_VALUE([value], '$.tableName')))),
        CONVERT(BIGINT, JSON_VALUE([value], '$.rowCount')),
        LOWER(CONVERT(CHAR(64), LTRIM(RTRIM(JSON_VALUE([value], '$.digestHash')))))
    FROM OPENJSON(@BackupDigestsJson)
    WHERE JSON_VALUE([value], '$.thAkdk') LIKE '[0-9][0-9][0-9][0-9][0-9]'
      AND LOWER(LTRIM(RTRIM(JSON_VALUE([value], '$.tableName')))) IN ('tbio01','treg','tkrs06','t_absensi14');

    DECLARE @periodCsv NVARCHAR(MAX) = (
        SELECT STUFF((SELECT DISTINCT ',' + ThAkdk FROM @backup FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 1, '')
    );

    CREATE TABLE #LivePeriodDigests
    (
        ThAkdk CHAR(5) NOT NULL,
        TableName VARCHAR(30) NOT NULL,
        RowCnt BIGINT NOT NULL,
        DigestHash CHAR(64) NOT NULL,
        PRIMARY KEY (ThAkdk, TableName)
    );

    IF @periodCsv IS NOT NULL AND @periodCsv <> ''
    BEGIN
        EXEC dbo.sp_ComputeLivePeriodDigests @ThAkdkList = @periodCsv, @TableName = NULL;
    END;

    /* Hitung apakah seluruh periode berstatus ARCHIVED (LiveRowCount total = 0 untuk 4 tabel) */
    DECLARE @periodLiveTotals TABLE (ThAkdk CHAR(5) PRIMARY KEY, TotalLiveRows BIGINT);
    INSERT @periodLiveTotals(ThAkdk, TotalLiveRows)
    SELECT b.ThAkdk, SUM(ISNULL(l.RowCnt, 0))
    FROM @backup b
    LEFT JOIN #LivePeriodDigests l ON l.ThAkdk = b.ThAkdk AND l.TableName = b.TableName
    GROUP BY b.ThAkdk;

    DELETE p
    FROM dbo.BackupContentVerificationPeriod p
    JOIN @backup b ON b.ThAkdk = p.ThAkdk AND b.TableName = p.TableName
    WHERE p.VerificationId = @VerificationId;

    DELETE d
    FROM dbo.BackupContentVerificationDiff d
    JOIN @backup b ON b.ThAkdk = d.ThAkdk AND b.TableName = d.TableName
    WHERE d.VerificationId = @VerificationId;

    INSERT dbo.BackupContentVerificationPeriod
    (
        VerificationId, AgentId, ThAkdk, TableName,
        LiveRowCount, BackupRowCount, LiveDigest, BackupDigest, Status, MismatchRowCount
    )
    SELECT
        @VerificationId,
        @agent,
        b.ThAkdk,
        b.TableName,
        ISNULL(l.RowCnt, 0),
        b.BackupRowCount,
        l.DigestHash,
        b.BackupDigest,
        CASE
            WHEN pt.TotalLiveRows = 0 AND b.BackupRowCount > 0 THEN 'ARCHIVED'
            WHEN ISNULL(l.RowCnt, 0) = b.BackupRowCount AND l.DigestHash = b.BackupDigest THEN 'MATCH'
            ELSE 'MISMATCH'
        END,
        CASE
            WHEN pt.TotalLiveRows = 0 AND b.BackupRowCount > 0 THEN 0
            WHEN ISNULL(l.RowCnt, 0) = b.BackupRowCount AND l.DigestHash = b.BackupDigest THEN 0
            ELSE ABS(ISNULL(l.RowCnt, 0) - b.BackupRowCount)
        END
    FROM @backup b
    JOIN @periodLiveTotals pt ON pt.ThAkdk = b.ThAkdk
    LEFT JOIN #LivePeriodDigests l ON l.ThAkdk = b.ThAkdk AND l.TableName = b.TableName;

    DECLARE @matched INT = (SELECT COUNT(*) FROM dbo.BackupContentVerificationPeriod WHERE VerificationId = @VerificationId AND Status IN ('MATCH','ARCHIVED'));
    DECLARE @mismatched INT = (SELECT COUNT(*) FROM dbo.BackupContentVerificationPeriod WHERE VerificationId = @VerificationId AND Status = 'MISMATCH');

    UPDATE dbo.BackupContentVerificationJob
    SET MatchedTables = @matched,
        MismatchedTables = @mismatched,
        ProgressMessage = CASE WHEN ProgressMessage LIKE '\[%\]%' ESCAPE '\' THEN ProgressMessage WHEN @mismatched > 0 THEN CONCAT('Ditemukan ', @mismatched, ' tabel dengan perbedaan isi; memeriksa rincian...') ELSE 'Pemeriksaan isi data sesuai' END
    WHERE VerificationId = @VerificationId;

    /* Checkpoint otomatis untuk periode yang seluruh 4 tabelnya cocok/terarsip */
    EXEC dbo.sp_FlushContentVerificationInventory @VerificationId = @VerificationId, @AgentId = @agent, @OnlyNonMismatch = 1;

    SELECT @VerificationId AS VerificationId, p.ThAkdk, p.TableName, p.LiveRowCount, p.BackupRowCount, p.LiveDigest, p.BackupDigest, p.Status
    FROM dbo.BackupContentVerificationPeriod p
    JOIN @backup b ON b.ThAkdk = p.ThAkdk AND b.TableName = p.TableName
    WHERE p.VerificationId = @VerificationId AND p.Status = 'MISMATCH'
    ORDER BY p.ThAkdk DESC, p.TableName;
END;
GO

/* 10. Level-2: Bandingkan Digest per Bucket NIM untuk (ThAkdk, TableName) yang Mismatch */
CREATE OR ALTER PROCEDURE dbo.sp_AgentCompareBucketDigests
    @ApiKey NVARCHAR(256),
    @VerificationId UNIQUEIDENTIFIER,
    @ThAkdk CHAR(5),
    @TableName VARCHAR(30),
    @BackupBucketsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@BackupBucketsJson) <> 1 THROW 51307, 'Payload bucket digest tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER, @bucketCount INT;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    SELECT @bucketCount = BucketCount FROM dbo.BackupContentVerificationJob WHERE VerificationId = @VerificationId AND AgentId = @agent;
    IF @bucketCount IS NULL THROW 51306, 'VerificationId tidak valid.', 1;

    DECLARE @cleanTable VARCHAR(30) = LOWER(LTRIM(RTRIM(@TableName)));
    IF @cleanTable NOT IN ('tbio01','treg','tkrs06','t_absensi14') THROW 51301, 'Nama tabel tidak valid.', 1;

    UPDATE dbo.BackupContentVerificationJob
    SET LeaseExpiresAt = DATEADD(MINUTE, 30, SYSDATETIME()),
        ProgressMessage = CASE WHEN ProgressMessage LIKE '\[%\]%' ESCAPE '\' THEN ProgressMessage ELSE CONCAT('Memeriksa rincian selisih TA ', @ThAkdk, ' tabel ', @cleanTable) END
    WHERE VerificationId = @VerificationId;

    DECLARE @backupBuckets TABLE (BucketId INT PRIMARY KEY, BackupRowCount BIGINT NOT NULL, BackupDigest CHAR(64) NOT NULL);
    INSERT @backupBuckets(BucketId, BackupRowCount, BackupDigest)
    SELECT
        CONVERT(INT, JSON_VALUE([value], '$.bucketId')),
        CONVERT(BIGINT, JSON_VALUE([value], '$.rowCount')),
        LOWER(CONVERT(CHAR(64), LTRIM(RTRIM(JSON_VALUE([value], '$.digestHash')))))
    FROM OPENJSON(@BackupBucketsJson);

    DECLARE @canonicalExpr NVARCHAR(MAX), @keyExpr NVARCHAR(MAX), @prevExpr NVARCHAR(MAX), @fastExpr NVARCHAR(MAX), @sql NVARCHAR(MAX);
    EXEC dbo.sp_GetCanonicalTableMetadata @cleanTable, 0, @canonicalExpr OUTPUT, @keyExpr OUTPUT, @prevExpr OUTPUT, @fastExpr OUTPUT;

    CREATE TABLE #LiveBuckets (BucketId INT PRIMARY KEY, LiveRowCount BIGINT NOT NULL, LiveDigest CHAR(64) NOT NULL);

    IF @cleanTable = 'tbio01'
    BEGIN
        SET @sql = N'
            IF OBJECT_ID(''tempdb..#PeriodNimsL2'') IS NOT NULL DROP TABLE #PeriodNimsL2;
            CREATE TABLE #PeriodNimsL2 (nim1 CHAR(9) NOT NULL PRIMARY KEY);
            INSERT #PeriodNimsL2(nim1)
            SELECT DISTINCT nim1 FROM dbo.treg WHERE th_akdk = @ta
            UNION SELECT DISTINCT nim1 FROM dbo.tkrs06 WHERE th_akdk = @ta
            UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14 WHERE th_akdk = @ta;

            ;WITH FastRows AS (
                SELECT
                    CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
                    BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                    CHECKSUM(' + @fastExpr + N') AS Cs
                FROM #PeriodNimsL2 pn
                JOIN dbo.tbio01 src ON src.nim1 = pn.nim1
            )
            INSERT #LiveBuckets(BucketId, LiveRowCount, LiveDigest)
            SELECT BucketId, COUNT_BIG(Bc),
                LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                    CONVERT(VARCHAR(30), COUNT_BIG(Bc)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
                )), 2))
            FROM FastRows
            GROUP BY BucketId;';
    END
    ELSE
    BEGIN
        SET @sql = N'
            ;WITH FastRows AS (
                SELECT
                    CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
                    BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                    CHECKSUM(' + @fastExpr + N') AS Cs
                FROM dbo.' + QUOTENAME(@cleanTable) + N' src
                WHERE src.th_akdk = @ta
                  AND EXISTS (SELECT 1 FROM dbo.tbio01 b WHERE b.nim1 = src.nim1)
            )
            INSERT #LiveBuckets(BucketId, LiveRowCount, LiveDigest)
            SELECT BucketId, COUNT_BIG(Bc),
                LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                    CONVERT(VARCHAR(30), COUNT_BIG(Bc)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
                )), 2))
            FROM FastRows
            GROUP BY BucketId;';
    END;

    EXEC sys.sp_executesql @sql, N'@ta CHAR(5), @bc INT', @ta = @ThAkdk, @bc = @bucketCount;

    SELECT
        COALESCE(l.BucketId, b.BucketId) AS BucketId,
        ISNULL(l.LiveRowCount, 0) AS LiveRowCount,
        ISNULL(b.BackupRowCount, 0) AS BackupRowCount
    FROM #LiveBuckets l
    FULL OUTER JOIN @backupBuckets b ON b.BucketId = l.BucketId
    WHERE ISNULL(l.LiveRowCount, 0) <> ISNULL(b.BackupRowCount, 0)
       OR ISNULL(l.LiveDigest, '') <> ISNULL(b.BackupDigest, '')
    ORDER BY BucketId;
END;
GO

/* 11. Level-3: Bandingkan Baris pada Bucket yang Berbeda & Simpan Rincian Diff */
CREATE OR ALTER PROCEDURE dbo.sp_AgentCompareBucketRows
    @ApiKey NVARCHAR(256),
    @VerificationId UNIQUEIDENTIFIER,
    @ThAkdk CHAR(5),
    @TableName VARCHAR(30),
    @BucketIdsJson NVARCHAR(MAX),
    @BackupRowsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@BucketIdsJson) <> 1 OR ISJSON(@BackupRowsJson) <> 1
        THROW 51308, 'Payload baris bucket verifikasi tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER, @bucketCount INT;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    SELECT @bucketCount = BucketCount FROM dbo.BackupContentVerificationJob WHERE VerificationId = @VerificationId AND AgentId = @agent;
    IF @bucketCount IS NULL THROW 51306, 'VerificationId tidak valid.', 1;

    DECLARE @cleanTable VARCHAR(30) = LOWER(LTRIM(RTRIM(@TableName)));
    IF @cleanTable NOT IN ('tbio01','treg','tkrs06','t_absensi14') THROW 51301, 'Nama tabel tidak valid.', 1;

    IF OBJECT_ID('tempdb..#TargetBuckets') IS NOT NULL DROP TABLE #TargetBuckets;
    CREATE TABLE #TargetBuckets (BucketId INT PRIMARY KEY);
    INSERT #TargetBuckets(BucketId)
    SELECT DISTINCT CONVERT(INT, [value]) FROM OPENJSON(@BucketIdsJson);

    DECLARE @backupRows TABLE
    (
        Nim1 CHAR(9) NOT NULL,
        RowKey NVARCHAR(250) NOT NULL,
        RowHash CHAR(64) NOT NULL,
        PreviewJson NVARCHAR(MAX) NULL,
        PRIMARY KEY (RowKey)
    );

    INSERT @backupRows(Nim1, RowKey, RowHash, PreviewJson)
    SELECT
        CONVERT(CHAR(9), LTRIM(RTRIM(JSON_VALUE([value], '$.nim1')))),
        CONVERT(NVARCHAR(250), JSON_VALUE([value], '$.rowKey')),
        LOWER(CONVERT(CHAR(64), LTRIM(RTRIM(JSON_VALUE([value], '$.rowHash'))))),
        JSON_QUERY([value], '$.preview')
    FROM OPENJSON(@BackupRowsJson);

    DECLARE @canonicalExpr NVARCHAR(MAX), @keyExpr NVARCHAR(MAX), @prevExpr NVARCHAR(MAX), @sql NVARCHAR(MAX);
    EXEC dbo.sp_GetCanonicalTableMetadata @cleanTable, 0, @canonicalExpr OUTPUT, @keyExpr OUTPUT, @prevExpr OUTPUT;

    CREATE TABLE #LiveRows
    (
        Nim1 CHAR(9) NOT NULL,
        RowKey NVARCHAR(250) NOT NULL,
        RowHash CHAR(64) NOT NULL
    );

    IF @cleanTable = 'tbio01'
    BEGIN
        SET @sql = N'
            IF OBJECT_ID(''tempdb..#PeriodNimsL3'') IS NOT NULL DROP TABLE #PeriodNimsL3;
            CREATE TABLE #PeriodNimsL3 (nim1 CHAR(9) NOT NULL PRIMARY KEY);
            INSERT #PeriodNimsL3(nim1)
            SELECT DISTINCT nim1 FROM dbo.treg WHERE th_akdk = @ta
            UNION SELECT DISTINCT nim1 FROM dbo.tkrs06 WHERE th_akdk = @ta
            UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14 WHERE th_akdk = @ta;

            ;WITH Scoped AS (
                SELECT
                    CONVERT(CHAR(9), LTRIM(RTRIM(src.nim1))) AS Nim1,
                    CONVERT(NVARCHAR(240), ' + @keyExpr + N') AS BaseKey,
                    LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', ' + @canonicalExpr + N'), 2)) AS RowHash
                FROM #PeriodNimsL3 pn
                JOIN dbo.tbio01 src ON src.nim1 = pn.nim1
                JOIN #TargetBuckets tb ON tb.BucketId = CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc)
            )
            INSERT #LiveRows(Nim1, RowKey, RowHash)
            SELECT
                Nim1,
                LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N''#'' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'''' END, 250),
                RowHash
            FROM Scoped;';
    END
    ELSE
    BEGIN
        SET @sql = N'
            ;WITH Scoped AS (
                SELECT
                    CONVERT(CHAR(9), LTRIM(RTRIM(src.nim1))) AS Nim1,
                    CONVERT(NVARCHAR(240), ' + @keyExpr + N') AS BaseKey,
                    LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', ' + @canonicalExpr + N'), 2)) AS RowHash
                FROM dbo.' + QUOTENAME(@cleanTable) + N' src
                JOIN #TargetBuckets tb ON tb.BucketId = CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc)
                WHERE src.th_akdk = @ta
                  AND EXISTS (SELECT 1 FROM dbo.tbio01 b WHERE b.nim1 = src.nim1)
            )
            INSERT #LiveRows(Nim1, RowKey, RowHash)
            SELECT
                Nim1,
                LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N''#'' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'''' END, 250),
                RowHash
            FROM Scoped;';
    END;

    EXEC sys.sp_executesql @sql, N'@ta CHAR(5), @bc INT', @ta = @ThAkdk, @bc = @bucketCount;

    DECLARE @diffs TABLE
    (
        Nim1 CHAR(9) NOT NULL,
        RowKey NVARCHAR(250) NOT NULL,
        DiffType VARCHAR(25) NOT NULL,
        LiveRowHash CHAR(64) NULL,
        BackupRowHash CHAR(64) NULL,
        BackupPreviewJson NVARCHAR(MAX) NULL
    );

    INSERT @diffs(Nim1, RowKey, DiffType, LiveRowHash, BackupRowHash, BackupPreviewJson)
    SELECT
        COALESCE(l.Nim1, b.Nim1),
        COALESCE(l.RowKey, b.RowKey),
        CASE
            WHEN b.RowKey IS NULL THEN 'MISSING_IN_BACKUP'
            WHEN l.RowKey IS NULL THEN 'EXTRA_IN_BACKUP'
            ELSE 'CONTENT_MISMATCH'
        END,
        l.RowHash,
        b.RowHash,
        b.PreviewJson
    FROM #LiveRows l
    FULL OUTER JOIN @backupRows b ON b.RowKey = l.RowKey
    WHERE l.RowKey IS NULL OR b.RowKey IS NULL OR l.RowHash <> b.RowHash;

    /* Simpan maksimal 500 rincian diff per job agar ukuran tabel audit tetap terkendali */
    DECLARE @existingDiffs INT = (SELECT COUNT(*) FROM dbo.BackupContentVerificationDiff WHERE VerificationId = @VerificationId);
    DECLARE @remainingCap INT = CASE WHEN 500 - @existingDiffs > 0 THEN 500 - @existingDiffs ELSE 0 END;

    IF OBJECT_ID('tempdb..#InsertedDiffs') IS NOT NULL DROP TABLE #InsertedDiffs;
    CREATE TABLE #InsertedDiffs
    (
        Nim1 CHAR(9) NOT NULL,
        RowKey NVARCHAR(250) NOT NULL,
        DiffType VARCHAR(25) NOT NULL,
        LiveRowHash CHAR(64) NULL,
        BackupRowHash CHAR(64) NULL,
        LivePreviewJson NVARCHAR(MAX) NULL,
        BackupPreviewJson NVARCHAR(MAX) NULL
    );

    IF @remainingCap > 0
    BEGIN
        INSERT #InsertedDiffs(Nim1, RowKey, DiffType, LiveRowHash, BackupRowHash, BackupPreviewJson)
        SELECT TOP(@remainingCap)
            Nim1, RowKey, DiffType, LiveRowHash, BackupRowHash, BackupPreviewJson
        FROM @diffs
        ORDER BY Nim1, RowKey;

        IF EXISTS(SELECT 1 FROM #InsertedDiffs WHERE DiffType IN ('MISSING_IN_BACKUP','CONTENT_MISMATCH'))
        BEGIN
            IF OBJECT_ID('tempdb..#DiffLiveNims') IS NOT NULL DROP TABLE #DiffLiveNims;
            CREATE TABLE #DiffLiveNims (Nim1 CHAR(9) NOT NULL PRIMARY KEY);
            INSERT #DiffLiveNims(Nim1)
            SELECT DISTINCT Nim1 FROM #InsertedDiffs WHERE DiffType IN ('MISSING_IN_BACKUP','CONTENT_MISMATCH');

            IF OBJECT_ID('tempdb..#LiveDiffPreviews') IS NOT NULL DROP TABLE #LiveDiffPreviews;
            CREATE TABLE #LiveDiffPreviews (RowKey NVARCHAR(250) NOT NULL, PreviewJson NVARCHAR(MAX) NULL);

            DECLARE @prevSql NVARCHAR(MAX);
            IF @cleanTable = 'tbio01'
            BEGIN
                SET @prevSql = N'
                    ;WITH Scoped AS (
                        SELECT
                            CONVERT(NVARCHAR(240), ' + @keyExpr + N') AS BaseKey,
                            LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', ' + @canonicalExpr + N'), 2)) AS RowHash,
                            (SELECT ' + @prevExpr + N' FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER) AS PreviewJson
                        FROM #DiffLiveNims dn
                        JOIN dbo.tbio01 src ON src.nim1 = dn.Nim1
                    )
                    INSERT #LiveDiffPreviews(RowKey, PreviewJson)
                    SELECT LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N''#'' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'''' END, 250),
                           PreviewJson
                    FROM Scoped;';
            END
            ELSE
            BEGIN
                SET @prevSql = N'
                    ;WITH Scoped AS (
                        SELECT
                            CONVERT(NVARCHAR(240), ' + @keyExpr + N') AS BaseKey,
                            LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', ' + @canonicalExpr + N'), 2)) AS RowHash,
                            (SELECT ' + @prevExpr + N' FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER) AS PreviewJson
                        FROM dbo.' + QUOTENAME(@cleanTable) + N' src
                        JOIN #DiffLiveNims dn ON dn.Nim1 = src.nim1
                        WHERE src.th_akdk = @ta
                    )
                    INSERT #LiveDiffPreviews(RowKey, PreviewJson)
                    SELECT LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N''#'' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'''' END, 250),
                           PreviewJson
                    FROM Scoped;';
            END;
            EXEC sys.sp_executesql @prevSql, N'@ta CHAR(5)', @ta = @ThAkdk;

            UPDATE id
            SET id.LivePreviewJson = lp.PreviewJson
            FROM #InsertedDiffs id
            JOIN #LiveDiffPreviews lp ON lp.RowKey = id.RowKey
            WHERE id.DiffType IN ('MISSING_IN_BACKUP','CONTENT_MISMATCH');
        END;

        INSERT dbo.BackupContentVerificationDiff
        (
            VerificationId, ThAkdk, TableName, Nim1, RowKey, DiffType,
            LiveRowHash, BackupRowHash, LivePreviewJson, BackupPreviewJson
        )
        SELECT
            @VerificationId, @ThAkdk, @cleanTable, Nim1, RowKey, DiffType,
            LiveRowHash, BackupRowHash, LivePreviewJson, BackupPreviewJson
        FROM #InsertedDiffs;
    END;

    DECLARE @batchDiffs INT = (SELECT COUNT(*) FROM @diffs);
    DECLARE @missing INT = (SELECT COUNT(*) FROM @diffs WHERE DiffType = 'MISSING_IN_BACKUP');
    DECLARE @extra INT = (SELECT COUNT(*) FROM @diffs WHERE DiffType = 'EXTRA_IN_BACKUP');
    DECLARE @modified INT = (SELECT COUNT(*) FROM @diffs WHERE DiffType = 'CONTENT_MISMATCH');

    /* Akumulasi jumlah baris selisih aktual pada periode/tabel ini */
    DECLARE @storedForTable INT = (
        SELECT COUNT(*)
        FROM dbo.BackupContentVerificationDiff d
        WHERE d.VerificationId = @VerificationId AND d.ThAkdk = @ThAkdk AND d.TableName = @cleanTable
    );
    UPDATE dbo.BackupContentVerificationPeriod
    SET MismatchRowCount = CASE WHEN @storedForTable > MismatchRowCount THEN @storedForTable ELSE MismatchRowCount END
    WHERE VerificationId = @VerificationId AND ThAkdk = @ThAkdk AND TableName = @cleanTable;

    UPDATE dbo.BackupContentVerificationJob
    SET LeaseExpiresAt = DATEADD(MINUTE, 30, SYSDATETIME()),
        TotalDiffRows = TotalDiffRows + @batchDiffs
    WHERE VerificationId = @VerificationId;

    DECLARE @storedTotalDiffs INT = (SELECT COUNT(*) FROM dbo.BackupContentVerificationDiff WHERE VerificationId = @VerificationId);
    DECLARE @needPreviewKeysJson NVARCHAR(MAX) = ISNULL((
        SELECT RTRIM(Nim1) AS nim1, RowKey AS rowKey
        FROM #InsertedDiffs
        WHERE DiffType IN ('EXTRA_IN_BACKUP', 'CONTENT_MISMATCH') AND BackupPreviewJson IS NULL
        FOR JSON PATH
    ), N'[]');
    SELECT @batchDiffs AS DiffRows, @missing AS MissingInBackup, @extra AS ExtraInBackup, @modified AS ContentMismatch, @storedTotalDiffs AS StoredTotalDiffs, @needPreviewKeysJson AS NeedPreviewKeysJson;
END;
GO

/* 11b. Lampirkan PreviewJson sisi Backup hanya untuk baris diff yang tersimpan */
CREATE OR ALTER PROCEDURE dbo.sp_AgentAttachBackupPreviews
    @ApiKey NVARCHAR(256),
    @VerificationId UNIQUEIDENTIFIER,
    @ThAkdk CHAR(5),
    @TableName VARCHAR(30),
    @PreviewsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@PreviewsJson) <> 1
        THROW 51309, 'Payload preview baris verifikasi tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.BackupContentVerificationJob WHERE VerificationId = @VerificationId AND AgentId = @agent)
        THROW 51306, 'VerificationId tidak ditemukan.', 1;

    DECLARE @cleanTable VARCHAR(30) = LOWER(LTRIM(RTRIM(@TableName)));
    IF @cleanTable NOT IN ('tbio01','treg','tkrs06','t_absensi14') THROW 51301, 'Nama tabel tidak valid.', 1;

    DECLARE @previews TABLE (RowKey NVARCHAR(250) NOT NULL PRIMARY KEY, PreviewJson NVARCHAR(MAX) NULL);
    INSERT @previews(RowKey, PreviewJson)
    SELECT
        CONVERT(NVARCHAR(250), JSON_VALUE([value], '$.rowKey')),
        JSON_QUERY([value], '$.preview')
    FROM OPENJSON(@PreviewsJson);

    UPDATE d
    SET d.BackupPreviewJson = p.PreviewJson
    FROM dbo.BackupContentVerificationDiff d
    JOIN @previews p ON p.RowKey = d.RowKey
    WHERE d.VerificationId = @VerificationId
      AND d.ThAkdk = @ThAkdk
      AND d.TableName = @cleanTable;

    DECLARE @updated INT = @@ROWCOUNT;
    UPDATE dbo.BackupContentVerificationJob
    SET LeaseExpiresAt = DATEADD(MINUTE, 30, SYSDATETIME())
    WHERE VerificationId = @VerificationId;

    SELECT @updated AS UpdatedPreviews;
END;
GO

/* 12. Checkpoint & Penyelesaian Job Verifikasi -> Mutakhirkan BackupAgentPeriodInventory */
CREATE OR ALTER PROCEDURE dbo.sp_FlushContentVerificationInventory
    @VerificationId UNIQUEIDENTIFIER,
    @AgentId UNIQUEIDENTIFIER,
    @OnlyNonMismatch BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    ;WITH PeriodAgg AS (
        SELECT
            p.ThAkdk,
            CASE
                WHEN MAX(CASE WHEN p.Status = 'MISMATCH' THEN 1 ELSE 0 END) = 1 THEN 'CONTENT_MISMATCH'
                WHEN MAX(CASE WHEN p.Status = 'ARCHIVED' THEN 1 ELSE 0 END) = 1 THEN 'ARCHIVED'
                ELSE 'CONTENT_MATCH'
            END AS NewContentStatus,
            SUM(p.MismatchRowCount) AS TotalMismatchRows,
            LOWER(CONVERT(CHAR(64), HASHBYTES('SHA2_256', (
                SELECT p2.TableName + ':' + ISNULL(p2.BackupDigest, '') + ';'
                FROM dbo.BackupContentVerificationPeriod p2
                WHERE p2.VerificationId = @VerificationId AND p2.ThAkdk = p.ThAkdk
                ORDER BY p2.TableName
                FOR XML PATH(''), TYPE
            ).value('.', 'NVARCHAR(MAX)')), 2)) AS CombinedDigest
        FROM dbo.BackupContentVerificationPeriod p
        WHERE p.VerificationId = @VerificationId
        GROUP BY p.ThAkdk
        HAVING COUNT(*) >= 4
           AND (@OnlyNonMismatch = 0 OR MAX(CASE WHEN p.Status = 'MISMATCH' THEN 1 ELSE 0 END) = 0)
    )
    UPDATE inv
    SET inv.ContentStatus = pa.NewContentStatus,
        inv.ContentMismatchCount = pa.TotalMismatchRows,
        inv.ContentVerifiedAt = SYSDATETIME(),
        inv.ContentDigest = pa.CombinedDigest,
        inv.VerificationStatus = CASE
            WHEN pa.NewContentStatus = 'CONTENT_MISMATCH' THEN 'MISMATCH'
            WHEN pa.NewContentStatus = 'ARCHIVED' THEN 'ARCHIVED'
            WHEN inv.StudentCount = ISNULL(inv.LiveStudentCount, 0) THEN 'VERIFIED'
            ELSE inv.VerificationStatus
        END,
        inv.VerifiedAt = SYSDATETIME()
    FROM dbo.BackupAgentPeriodInventory inv
    JOIN PeriodAgg pa ON pa.ThAkdk = inv.ThAkdk
    WHERE inv.AgentId = @AgentId;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AgentCompleteContentVerification
    @ApiKey NVARCHAR(256),
    @VerificationId UNIQUEIDENTIFIER,
    @Success BIT = 1,
    @ErrorMessage NVARCHAR(2000) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.BackupContentVerificationJob WHERE VerificationId = @VerificationId AND AgentId = @agent)
        THROW 51306, 'VerificationId tidak ditemukan.', 1;

    BEGIN TRAN;
    IF @Success = 0
    BEGIN
        UPDATE dbo.BackupContentVerificationJob
        SET Status = 'FAILED',
            CompletedAt = SYSDATETIME(),
            LeaseExpiresAt = NULL,
            ErrorMessage = LEFT(ISNULL(NULLIF(LTRIM(RTRIM(@ErrorMessage)), ''), 'Verifikasi isi data gagal.'), 2000),
            ProgressMessage = NULL
        WHERE VerificationId = @VerificationId;

        /* Simpan periode yang sudah sempat selesai diperiksa sebelum gagal */
        EXEC dbo.sp_FlushContentVerificationInventory @VerificationId = @VerificationId, @AgentId = @agent, @OnlyNonMismatch = 0;
    END
    ELSE
    BEGIN
        DECLARE @matched INT = (SELECT COUNT(*) FROM dbo.BackupContentVerificationPeriod WHERE VerificationId = @VerificationId AND Status IN ('MATCH','ARCHIVED'));
        DECLARE @mismatched INT = (SELECT COUNT(*) FROM dbo.BackupContentVerificationPeriod WHERE VerificationId = @VerificationId AND Status = 'MISMATCH');
        DECLARE @diffRows INT = (SELECT ISNULL(SUM(CASE WHEN MismatchRowCount > 0 THEN MismatchRowCount ELSE ABS(LiveRowCount - BackupRowCount) END), 0) FROM dbo.BackupContentVerificationPeriod WHERE VerificationId = @VerificationId AND Status = 'MISMATCH');
        DECLARE @alreadyMatched INT = (SELECT COUNT(*) FROM dbo.BackupAgentPeriodInventory WHERE AgentId = @agent AND ContentStatus IN ('CONTENT_MATCH','ARCHIVED'));

        UPDATE dbo.BackupContentVerificationJob
        SET Status = 'SUCCESS',
            MatchedTables = CASE WHEN @matched = 0 AND @mismatched = 0 AND @alreadyMatched > 0 THEN @alreadyMatched * 4 ELSE @matched END,
            MismatchedTables = @mismatched,
            TotalDiffRows = CASE WHEN TotalDiffRows > @diffRows THEN TotalDiffRows ELSE @diffRows END,
            CompletedAt = SYSDATETIME(),
            LeaseExpiresAt = NULL,
            ErrorMessage = NULL,
            ProgressMessage = CASE
                WHEN @matched = 0 AND @mismatched = 0 AND @alreadyMatched > 0 THEN CONCAT('Pemeriksaan selesai: seluruh ', @alreadyMatched, ' periode sudah terverifikasi dan sesuai.')
                WHEN @mismatched = 0 THEN CONCAT('Pemeriksaan selesai: ', @matched, ' tabel periode cocok 100%.')
                ELSE CONCAT('Pemeriksaan selesai: ditemukan selisih isi pada ', @mismatched, ' tabel periode.')
            END
        WHERE VerificationId = @VerificationId;

        /* Mutakhirkan BackupAgentPeriodInventory berdasarkan hasil verifikasi isi per periode */
        EXEC dbo.sp_FlushContentVerificationInventory @VerificationId = @VerificationId, @AgentId = @agent, @OnlyNonMismatch = 0;
    END;
    COMMIT;

    SELECT VerificationId, Status, MatchedTables, MismatchedTables, TotalDiffRows, ProgressMessage, CompletedAt
    FROM dbo.BackupContentVerificationJob WHERE VerificationId = @VerificationId;
END;
GO

/* 12b. Pembatalan Manual Verifikasi Isi dari Web UI */
CREATE OR ALTER PROCEDURE dbo.sp_CancelContentVerification
    @VerificationId UNIQUEIDENTIFIER = NULL,
    @CancelledBy VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1;
    IF @agent IS NULL THROW 51103, 'Node backup utama belum didaftarkan.', 1;

    DECLARE @msg NVARCHAR(2000) = CONCAT(N'Dibatalkan oleh operator (', ISNULL(NULLIF(LTRIM(RTRIM(@CancelledBy)), ''), N'System'), N').');
    DECLARE @cancelled TABLE (VerificationId UNIQUEIDENTIFIER PRIMARY KEY);

    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED',
        CompletedAt = SYSDATETIME(),
        LeaseExpiresAt = NULL,
        ErrorMessage = @msg
    OUTPUT INSERTED.VerificationId INTO @cancelled(VerificationId)
    WHERE AgentId = @agent
      AND Status IN ('WAITING', 'CLAIMED', 'PROCESSING')
      AND (@VerificationId IS NULL OR VerificationId = @VerificationId);

    DECLARE @cid UNIQUEIDENTIFIER;
    DECLARE curC CURSOR LOCAL FAST_FORWARD FOR SELECT VerificationId FROM @cancelled;
    OPEN curC;
    FETCH NEXT FROM curC INTO @cid;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.sp_FlushContentVerificationInventory @VerificationId = @cid, @AgentId = @agent, @OnlyNonMismatch = 0;
        FETCH NEXT FROM curC INTO @cid;
    END;
    CLOSE curC;
    DEALLOCATE curC;

    SELECT COUNT(*) AS CancelledCount FROM @cancelled;
END;
GO

/* 12c. Pembaruan Progres & Perpanjangan Lease Verifikasi Isi oleh Agent */
CREATE OR ALTER PROCEDURE dbo.sp_AgentUpdateContentVerificationProgress
    @ApiKey NVARCHAR(256),
    @VerificationId UNIQUEIDENTIFIER,
    @ProgressMessage NVARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1 AND ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Token agent tidak valid.', 1;

    UPDATE dbo.BackupContentVerificationJob
    SET Status = CASE WHEN Status = 'CLAIMED' THEN 'PROCESSING' ELSE Status END,
        LeaseExpiresAt = DATEADD(MINUTE, 30, SYSDATETIME()),
        ProgressMessage = LEFT(ISNULL(NULLIF(LTRIM(RTRIM(@ProgressMessage)), ''), ProgressMessage), 500)
    WHERE VerificationId = @VerificationId
      AND AgentId = @agent
      AND Status IN ('CLAIMED', 'PROCESSING');

    SELECT VerificationId, Status, ProgressMessage, LeaseExpiresAt
    FROM dbo.BackupContentVerificationJob
    WHERE VerificationId = @VerificationId;
END;
GO

/* 12d. Pembersihan Otomatis Antrean WAITING (> 5 mnt) / Lease Kedaluwarsa */
CREATE OR ALTER PROCEDURE dbo.sp_ExpireStaleContentVerification
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = AgentId FROM dbo.BackupAgentNode WHERE IsPrimary = 1 AND IsEnabled = 1;
    IF @agent IS NULL RETURN;

    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED',
        CompletedAt = SYSDATETIME(),
        LeaseExpiresAt = NULL,
        ErrorMessage = 'Antrean verifikasi isi tidak diambil oleh agent dalam batas waktu 5 menit. Pastikan layanan BackupAgent sedang berjalan dan terbaru.'
    WHERE AgentId = @agent
      AND Status = 'WAITING'
      AND CreatedAt < DATEADD(MINUTE, -5, SYSDATETIME());

    DECLARE @expired TABLE (VerificationId UNIQUEIDENTIFIER PRIMARY KEY);
    UPDATE dbo.BackupContentVerificationJob
    SET Status = 'FAILED',
        CompletedAt = SYSDATETIME(),
        LeaseExpiresAt = NULL,
        ErrorMessage = 'Batas waktu tunggu verifikasi oleh agent kedaluwarsa.'
    OUTPUT INSERTED.VerificationId INTO @expired(VerificationId)
    WHERE AgentId = @agent
      AND Status IN ('CLAIMED', 'PROCESSING')
      AND LeaseExpiresAt < SYSDATETIME();

    DECLARE @eid UNIQUEIDENTIFIER;
    DECLARE curE CURSOR LOCAL FAST_FORWARD FOR SELECT VerificationId FROM @expired;
    OPEN curE;
    FETCH NEXT FROM curE INTO @eid;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.sp_FlushContentVerificationInventory @VerificationId = @eid, @AgentId = @agent, @OnlyNonMismatch = 0;
        FETCH NEXT FROM curE INTO @eid;
    END;
    CLOSE curE;
    DEALLOCATE curE;
END;
GO

/* ========================================================================== 
   BAGIAN 15/17 : 07_scheduler\01_configuration_and_schedule.sql
   ========================================================================== */
/*
 Fungsi: Menyimpan konfigurasi backup otomatis; endpoint claim membuat job ketika jadwal jatuh tempo.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

IF OBJECT_ID('dbo.BackupJobConfiguration','U') IS NULL
BEGIN
 CREATE TABLE dbo.BackupJobConfiguration(
  ConfigurationId INT NOT NULL CONSTRAINT PK_BackupJobConfiguration PRIMARY KEY,
  IsEnabled BIT NOT NULL,Frequency VARCHAR(10) NOT NULL,ExecutionTime TIME(0) NOT NULL,
  CutoffThAkdk CHAR(5) NOT NULL,NextRunAt DATETIME2(0) NULL,
  SelectedTables VARCHAR(100) NOT NULL CONSTRAINT DF_BackupJobConfiguration_SelectedTables DEFAULT('tbio01,treg,tkrs06,t_absensi14'),
  UpdatedAt DATETIME2(0) NOT NULL,UpdatedBy VARCHAR(50) NOT NULL
 );
 INSERT dbo.BackupJobConfiguration(ConfigurationId,IsEnabled,Frequency,ExecutionTime,CutoffThAkdk,NextRunAt,SelectedTables,UpdatedAt,UpdatedBy) VALUES(1,0,'DAILY','23:00','20001',NULL,'tbio01,treg,tkrs06,t_absensi14',SYSDATETIME(),'System');
END;
GO

IF COL_LENGTH(N'dbo.BackupJobConfiguration',N'SelectedTables') IS NULL
BEGIN
 ALTER TABLE dbo.BackupJobConfiguration ADD SelectedTables VARCHAR(100) NOT NULL
  CONSTRAINT DF_BackupJobConfiguration_SelectedTables DEFAULT('tbio01,treg,tkrs06,t_absensi14') WITH VALUES;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_SaveBackupJobConfiguration
 @IsEnabled BIT,@Frequency VARCHAR(10),@ExecutionTime TIME(0),@CutoffThAkdk CHAR(5),@AdminUser VARCHAR(50),
 @SelectedTables VARCHAR(100)='tbio01,treg,tkrs06,t_absensi14'
AS
BEGIN
 SET NOCOUNT ON;
 SET @SelectedTables=LOWER(REPLACE(ISNULL(NULLIF(LTRIM(RTRIM(@SelectedTables)),''),'tbio01,treg,tkrs06,t_absensi14'),' ',''));
 DECLARE @tables TABLE(TableName VARCHAR(30) PRIMARY KEY);
 INSERT @tables SELECT DISTINCT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@SelectedTables,',') WHERE LTRIM(RTRIM(value))<>'';
 IF NOT EXISTS(SELECT 1 FROM @tables) OR EXISTS(SELECT 1 FROM @tables WHERE TableName NOT IN('tbio01','treg','tkrs06','t_absensi14')) THROW 50012,'Pilihan tabel backup otomatis tidak valid.',1;
 IF NOT EXISTS(SELECT 1 FROM @tables WHERE TableName IN('treg','tkrs06','t_absensi14')) THROW 50013,'Pilih minimal satu tabel Registrasi, KRS, atau Absensi.',1;
 IF EXISTS(SELECT 1 FROM @tables WHERE TableName<>'tbio01') AND NOT EXISTS(SELECT 1 FROM @tables WHERE TableName='tbio01') INSERT @tables VALUES('tbio01');
 SET @SelectedTables='tbio01'+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='treg') THEN ',treg' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='tkrs06') THEN ',tkrs06' ELSE '' END+CASE WHEN EXISTS(SELECT 1 FROM @tables WHERE TableName='t_absensi14') THEN ',t_absensi14' ELSE '' END;
 IF @Frequency NOT IN('DAILY','MONTHLY','SEMESTER') THROW 50010,'Frekuensi harus DAILY, MONTHLY, atau SEMESTER.',1;
 IF @CutoffThAkdk NOT LIKE '[0-9][0-9][0-9][0-9][0-9]' THROW 50011,'Cutoff TA harus lima digit.',1;
 DECLARE @now DATETIME2(0)=SYSDATETIME(),@today DATETIME2(0),@next DATETIME2(0),@sec INT=DATEDIFF(SECOND,CAST('00:00:00' AS time),@ExecutionTime);
 SET @today=DATEADD(SECOND,@sec,CAST(CAST(@now AS date) AS datetime2(0)));
 IF @Frequency='DAILY' SET @next=CASE WHEN @today>@now THEN @today ELSE DATEADD(DAY,1,@today) END;
 IF @Frequency='MONTHLY' BEGIN SET @next=DATEADD(SECOND,@sec,CAST(DATEFROMPARTS(YEAR(@now),MONTH(@now),1) AS datetime2(0))); IF @next<=@now SET @next=DATEADD(MONTH,1,@next); END;
 IF @Frequency='SEMESTER' BEGIN
  DECLARE @jan DATETIME2(0)=DATEADD(SECOND,@sec,CAST(DATEFROMPARTS(YEAR(@now),1,1) AS datetime2(0))),@jul DATETIME2(0)=DATEADD(SECOND,@sec,CAST(DATEFROMPARTS(YEAR(@now),7,1) AS datetime2(0)));
  SET @next=CASE WHEN @now<@jan THEN @jan WHEN @now<@jul THEN @jul ELSE DATEADD(YEAR,1,@jan) END;
 END;
 MERGE dbo.BackupJobConfiguration t USING(SELECT 1 ConfigurationId)s ON t.ConfigurationId=s.ConfigurationId
 WHEN MATCHED THEN UPDATE SET IsEnabled=@IsEnabled,Frequency=@Frequency,ExecutionTime=@ExecutionTime,CutoffThAkdk=@CutoffThAkdk,NextRunAt=CASE WHEN @IsEnabled=1 THEN @next ELSE NULL END,SelectedTables=@SelectedTables,UpdatedAt=@now,UpdatedBy=@AdminUser
 WHEN NOT MATCHED THEN INSERT(ConfigurationId,IsEnabled,Frequency,ExecutionTime,CutoffThAkdk,NextRunAt,SelectedTables,UpdatedAt,UpdatedBy) VALUES(1,@IsEnabled,@Frequency,@ExecutionTime,@CutoffThAkdk,CASE WHEN @IsEnabled=1 THEN @next ELSE NULL END,@SelectedTables,@now,@AdminUser);
 SELECT IsEnabled,Frequency,ExecutionTime,CutoffThAkdk,NextRunAt,SelectedTables FROM dbo.BackupJobConfiguration WHERE ConfigurationId=1;
END;
GO

/* ========================================================================== 
   BAGIAN 16/17 : 08_permissions\01_iis_permissions.sql
   ========================================================================== */
/*
 Fungsi: Memberikan seluruh hak minimum aplikasi IIS setelah semua objek dibuat.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

GRANT EXECUTE ON dbo.sp_CheckBackupOperatorAccess TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_GetBackupOperatorRole TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_SetBackupOperatorAccess TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentHeartbeat TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_CreateBackupTransferJob TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_CreateBackupNimTransferJob TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_CreateRestoreTransferJob TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_CreateBackupExportJob TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_CreateBackupLookupRequest TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_GetBackupLookupRequest TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentClaimBackupTransferJob TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentGetBackupBatch TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentConfirmBackupBatch TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentConfirmRestoreBatch TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentSyncPeriodInventory TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_VerifyBackupPeriodInventory TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_SaveBackupJobConfiguration TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupAgentNode TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupOperatorAccess TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupAgentPeriodInventory TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupJobConfiguration TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT, UPDATE ON dbo.BackupTransferJob TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT, INSERT, UPDATE ON dbo.BackupTransferJobStudent TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT, INSERT, UPDATE, DELETE ON dbo.BackupLookupRequest TO [IIS APPPOOL\DefaultAppPool];
-- Tabel sumber hanya dapat dibaca saat backup. INSERT hanya diperlukan ketika
-- operator secara eksplisit menjalankan pemulihan. UPDATE dan DELETE tidak diberikan.
GRANT SELECT, INSERT ON dbo.tbio01 TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT, INSERT ON dbo.treg TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT, INSERT ON dbo.tkrs06 TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT, INSERT ON dbo.t_absensi14 TO [IIS APPPOOL\DefaultAppPool];

/* 13. Hak Eksekusi IIS App Pool */
GRANT EXECUTE ON dbo.sp_GetCanonicalTableMetadata TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_ComputeLivePeriodDigests TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_RequestContentVerification TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentClaimContentVerification TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentComparePeriodDigests TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentCompareBucketDigests TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentCompareBucketRows TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentAttachBackupPreviews TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentCompleteContentVerification TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_FlushContentVerificationInventory TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_CancelContentVerification TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentUpdateContentVerificationProgress TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_ExpireStaleContentVerification TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupContentVerificationJob TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupContentVerificationPeriod TO [IIS APPPOOL\DefaultAppPool];
GRANT SELECT ON dbo.BackupContentVerificationDiff TO [IIS APPPOOL\DefaultAppPool];
GO

/* Delta Sync Level-2 & Level-2.5 untuk Job Backup */
CREATE OR ALTER PROCEDURE dbo.sp_AgentCompareBackupBuckets
    @ApiKey NVARCHAR(256),
    @JobId UNIQUEIDENTIFIER,
    @BucketCount INT = 128,
    @PeriodsJson NVARCHAR(MAX),
    @BackupBucketsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@PeriodsJson) <> 1 OR ISJSON(@BackupBucketsJson) <> 1
        THROW 51307, 'Payload delta bucket tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER, @selectedTables VARCHAR(100);
    SELECT @agent = a.AgentId, @selectedTables = j.SelectedTables
    FROM dbo.BackupTransferJob j
    JOIN dbo.BackupAgentNode a ON a.AgentId = j.AgentId
    WHERE j.JobId = @JobId
      AND j.OperationType = 'BACKUP'
      AND j.Status IN ('CLAIMED', 'TRANSFERRING')
      AND a.IsPrimary = 1 AND a.IsEnabled = 1 AND a.ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Job atau token tidak valid.', 1;

    IF @BucketCount < 8 OR @BucketCount > 1024 SET @BucketCount = 128;

    UPDATE dbo.BackupTransferJob
    SET Status = 'TRANSFERRING',
        LeaseExpiresAt = DATEADD(MINUTE, 15, SYSDATETIME()),
        ProgressMessage = 'Delta Sync: Membandingkan ringkasan bucket data aktif vs backup...'
    WHERE JobId = @JobId;

    IF OBJECT_ID('tempdb..#DeltaPeriods') IS NOT NULL DROP TABLE #DeltaPeriods;
    CREATE TABLE #DeltaPeriods (ThAkdk CHAR(5) NOT NULL PRIMARY KEY);
    INSERT #DeltaPeriods(ThAkdk)
    SELECT DISTINCT CONVERT(CHAR(5), LTRIM(RTRIM([value])))
    FROM OPENJSON(@PeriodsJson)
    WHERE LTRIM(RTRIM([value])) LIKE '[0-9][0-9][0-9][0-9][0-9]';

    DECLARE @backupBuckets TABLE
    (
        ThAkdk CHAR(5) NOT NULL,
        TableName VARCHAR(30) NOT NULL,
        BucketId INT NOT NULL,
        BackupRowCount BIGINT NOT NULL,
        BackupDigest CHAR(64) NOT NULL,
        PRIMARY KEY (ThAkdk, TableName, BucketId)
    );
    INSERT @backupBuckets(ThAkdk, TableName, BucketId, BackupRowCount, BackupDigest)
    SELECT
        CONVERT(CHAR(5), LTRIM(RTRIM(JSON_VALUE([value], '$.thAkdk')))),
        LOWER(LTRIM(RTRIM(JSON_VALUE([value], '$.tableName')))),
        CONVERT(INT, JSON_VALUE([value], '$.bucketId')),
        CONVERT(BIGINT, JSON_VALUE([value], '$.rowCount')),
        LOWER(CONVERT(CHAR(64), LTRIM(RTRIM(JSON_VALUE([value], '$.digestHash')))))
    FROM OPENJSON(@BackupBucketsJson)
    WHERE JSON_VALUE([value], '$.thAkdk') LIKE '[0-9][0-9][0-9][0-9][0-9]'
      AND LOWER(LTRIM(RTRIM(JSON_VALUE([value], '$.tableName')))) IN ('tbio01','treg','tkrs06','t_absensi14');

    IF OBJECT_ID('tempdb..#LiveDeltaBuckets') IS NOT NULL DROP TABLE #LiveDeltaBuckets;
    CREATE TABLE #LiveDeltaBuckets
    (
        ThAkdk CHAR(5) NOT NULL,
        TableName VARCHAR(30) NOT NULL,
        BucketId INT NOT NULL,
        LiveRowCount BIGINT NOT NULL,
        LiveDigest CHAR(64) NOT NULL,
        PRIMARY KEY (ThAkdk, TableName, BucketId)
    );

    DECLARE @tables TABLE (TableName VARCHAR(30) PRIMARY KEY);
    INSERT @tables
    SELECT DISTINCT LOWER(LTRIM(RTRIM([value])))
    FROM STRING_SPLIT(ISNULL(@selectedTables, 'tbio01,treg,tkrs06,t_absensi14'), ',')
    WHERE LOWER(LTRIM(RTRIM([value]))) IN ('tbio01','treg','tkrs06','t_absensi14');

    DECLARE @curTable VARCHAR(30), @canonicalExpr NVARCHAR(MAX), @keyExpr NVARCHAR(MAX), @prevExpr NVARCHAR(MAX), @fastExpr NVARCHAR(MAX), @sql NVARCHAR(MAX);
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT TableName FROM @tables;
    OPEN cur;
    FETCH NEXT FROM cur INTO @curTable;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.sp_GetCanonicalTableMetadata @curTable, 0, @canonicalExpr OUTPUT, @keyExpr OUTPUT, @prevExpr OUTPUT, @fastExpr OUTPUT;

        IF @curTable = 'tbio01'
        BEGIN
            SET @sql = N'
                IF OBJECT_ID(''tempdb..#DeltaPeriodNims'') IS NOT NULL DROP TABLE #DeltaPeriodNims;
                CREATE TABLE #DeltaPeriodNims (ThAkdk CHAR(5) NOT NULL, nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, nim1));
                INSERT #DeltaPeriodNims(ThAkdk, nim1)
                SELECT DISTINCT r.th_akdk, r.nim1 FROM dbo.treg r JOIN #DeltaPeriods p ON p.ThAkdk = r.th_akdk
                UNION
                SELECT DISTINCT k.th_akdk, k.nim1 FROM dbo.tkrs06 k JOIN #DeltaPeriods p ON p.ThAkdk = k.th_akdk
                UNION
                SELECT DISTINCT a.th_akdk, a.nim1 FROM dbo.t_absensi14 a JOIN #DeltaPeriods p ON p.ThAkdk = a.th_akdk;

                ;WITH FastRows AS (
                    SELECT pn.ThAkdk,
                           CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
                           BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                           CHECKSUM(' + @fastExpr + N') AS Cs
                    FROM #DeltaPeriodNims pn
                    JOIN dbo.tbio01 src ON src.nim1 = pn.nim1
                )
                INSERT #LiveDeltaBuckets(ThAkdk, TableName, BucketId, LiveRowCount, LiveDigest)
                SELECT ThAkdk, ''tbio01'', BucketId, COUNT_BIG(Bc),
                    LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                        CONVERT(VARCHAR(30), COUNT_BIG(Bc)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
                    )), 2))
                FROM FastRows
                GROUP BY ThAkdk, BucketId;';
        END
        ELSE
        BEGIN
            SET @sql = N'
                ;WITH FastRows AS (
                    SELECT p.ThAkdk,
                           CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
                           BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                           CHECKSUM(' + @fastExpr + N') AS Cs
                    FROM dbo.' + QUOTENAME(@curTable) + N' src
                    JOIN #DeltaPeriods p ON p.ThAkdk = src.th_akdk
                    WHERE EXISTS (SELECT 1 FROM dbo.tbio01 b WHERE b.nim1 = src.nim1)
                )
                INSERT #LiveDeltaBuckets(ThAkdk, TableName, BucketId, LiveRowCount, LiveDigest)
                SELECT ThAkdk, ''' + @curTable + N''', BucketId, COUNT_BIG(Bc),
                    LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                        CONVERT(VARCHAR(30), COUNT_BIG(Bc)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), '':'',
                        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
                    )), 2))
                FROM FastRows
                GROUP BY ThAkdk, BucketId;';
        END;

        EXEC sys.sp_executesql @sql, N'@bc INT', @bc = @BucketCount;
        FETCH NEXT FROM cur INTO @curTable;
    END;
    CLOSE cur;
    DEALLOCATE cur;

    SELECT
        COALESCE(l.ThAkdk, b.ThAkdk) AS ThAkdk,
        COALESCE(l.TableName, b.TableName) AS TableName,
        COALESCE(l.BucketId, b.BucketId) AS BucketId,
        ISNULL(l.LiveRowCount, 0) AS LiveRowCount,
        ISNULL(b.BackupRowCount, 0) AS BackupRowCount
    FROM #LiveDeltaBuckets l
    FULL OUTER JOIN @backupBuckets b
        ON b.ThAkdk = l.ThAkdk AND b.TableName = l.TableName AND b.BucketId = l.BucketId
    WHERE ISNULL(l.LiveRowCount, 0) <> ISNULL(b.BackupRowCount, 0)
       OR ISNULL(l.LiveDigest, '') <> ISNULL(b.BackupDigest, '')
    ORDER BY ThAkdk DESC, TableName, BucketId;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AgentCompareBackupBucketNims
    @ApiKey NVARCHAR(256),
    @JobId UNIQUEIDENTIFIER,
    @BucketCount INT = 128,
    @TableName VARCHAR(30),
    @TargetBucketsJson NVARCHAR(MAX),
    @BackupNimsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@TargetBucketsJson) <> 1 OR ISJSON(@BackupNimsJson) <> 1
        THROW 51308, 'Payload NIM delta sync tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = a.AgentId
    FROM dbo.BackupTransferJob j
    JOIN dbo.BackupAgentNode a ON a.AgentId = j.AgentId
    WHERE j.JobId = @JobId
      AND j.OperationType = 'BACKUP'
      AND j.Status IN ('CLAIMED', 'TRANSFERRING')
      AND a.IsPrimary = 1 AND a.IsEnabled = 1 AND a.ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Job atau token tidak valid.', 1;

    DECLARE @cleanTable VARCHAR(30) = LOWER(LTRIM(RTRIM(@TableName)));
    IF @cleanTable NOT IN ('tbio01','treg','tkrs06','t_absensi14') THROW 51301, 'Nama tabel tidak valid.', 1;
    IF @BucketCount < 8 OR @BucketCount > 1024 SET @BucketCount = 128;

    IF OBJECT_ID('tempdb..#DeltaTargetBuckets') IS NOT NULL DROP TABLE #DeltaTargetBuckets;
    CREATE TABLE #DeltaTargetBuckets (ThAkdk CHAR(5) NOT NULL, BucketId INT NOT NULL, PRIMARY KEY (ThAkdk, BucketId));
    INSERT #DeltaTargetBuckets(ThAkdk, BucketId)
    SELECT DISTINCT
        CONVERT(CHAR(5), LTRIM(RTRIM(JSON_VALUE([value], '$.thAkdk')))),
        CONVERT(INT, JSON_VALUE([value], '$.bucketId'))
    FROM OPENJSON(@TargetBucketsJson)
    WHERE JSON_VALUE([value], '$.thAkdk') LIKE '[0-9][0-9][0-9][0-9][0-9]';

    DECLARE @backupNims TABLE
    (
        ThAkdk CHAR(5) NOT NULL,
        Nim1 CHAR(9) NOT NULL,
        BackupRowCount BIGINT NOT NULL,
        BackupDigest CHAR(64) NOT NULL,
        PRIMARY KEY (ThAkdk, Nim1)
    );
    INSERT @backupNims(ThAkdk, Nim1, BackupRowCount, BackupDigest)
    SELECT
        CONVERT(CHAR(5), LTRIM(RTRIM(JSON_VALUE([value], '$.thAkdk')))),
        CONVERT(CHAR(9), LTRIM(RTRIM(JSON_VALUE([value], '$.nim1')))),
        CONVERT(BIGINT, JSON_VALUE([value], '$.rowCount')),
        LOWER(CONVERT(CHAR(64), LTRIM(RTRIM(JSON_VALUE([value], '$.digestHash')))))
    FROM OPENJSON(@BackupNimsJson)
    WHERE JSON_VALUE([value], '$.thAkdk') LIKE '[0-9][0-9][0-9][0-9][0-9]'
      AND LEN(LTRIM(RTRIM(JSON_VALUE([value], '$.nim1')))) = 9;

    IF OBJECT_ID('tempdb..#LiveDeltaNims') IS NOT NULL DROP TABLE #LiveDeltaNims;
    CREATE TABLE #LiveDeltaNims
    (
        ThAkdk CHAR(5) NOT NULL,
        Nim1 CHAR(9) NOT NULL,
        LiveRowCount BIGINT NOT NULL,
        LiveDigest CHAR(64) NOT NULL,
        PRIMARY KEY (ThAkdk, Nim1)
    );

    DECLARE @canonicalExpr NVARCHAR(MAX), @keyExpr NVARCHAR(MAX), @prevExpr NVARCHAR(MAX), @fastExpr NVARCHAR(MAX), @sql NVARCHAR(MAX);
    EXEC dbo.sp_GetCanonicalTableMetadata @cleanTable, 0, @canonicalExpr OUTPUT, @keyExpr OUTPUT, @prevExpr OUTPUT, @fastExpr OUTPUT;

    IF @cleanTable = 'tbio01'
    BEGIN
        SET @sql = N'
            IF OBJECT_ID(''tempdb..#DistinctDeltaTa'') IS NOT NULL DROP TABLE #DistinctDeltaTa;
            SELECT DISTINCT ThAkdk INTO #DistinctDeltaTa FROM #DeltaTargetBuckets;

            IF OBJECT_ID(''tempdb..#DeltaBucketNims'') IS NOT NULL DROP TABLE #DeltaBucketNims;
            CREATE TABLE #DeltaBucketNims (ThAkdk CHAR(5) NOT NULL, nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, nim1));
            INSERT #DeltaBucketNims(ThAkdk, nim1)
            SELECT DISTINCT r.th_akdk, r.nim1 FROM dbo.treg r JOIN #DistinctDeltaTa p ON p.ThAkdk = r.th_akdk
            UNION
            SELECT DISTINCT k.th_akdk, k.nim1 FROM dbo.tkrs06 k JOIN #DistinctDeltaTa p ON p.ThAkdk = k.th_akdk
            UNION
            SELECT DISTINCT a.th_akdk, a.nim1 FROM dbo.t_absensi14 a JOIN #DistinctDeltaTa p ON p.ThAkdk = a.th_akdk;

            ;WITH FastRows AS (
                SELECT pn.ThAkdk,
                       CONVERT(CHAR(9), LTRIM(RTRIM(src.nim1))) AS Nim1,
                       BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                       CHECKSUM(' + @fastExpr + N') AS Cs
                FROM #DeltaBucketNims pn
                JOIN dbo.tbio01 src ON src.nim1 = pn.nim1
                JOIN #DeltaTargetBuckets tb ON tb.ThAkdk = pn.ThAkdk
                    AND tb.BucketId = CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc)
            )
            INSERT #LiveDeltaNims(ThAkdk, Nim1, LiveRowCount, LiveDigest)
            SELECT ThAkdk, Nim1, COUNT_BIG(Bc),
                LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                    CONVERT(VARCHAR(30), COUNT_BIG(Bc)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
                )), 2))
            FROM FastRows
            GROUP BY ThAkdk, Nim1;';
    END
    ELSE
    BEGIN
        SET @sql = N'
            ;WITH FastRows AS (
                SELECT tb.ThAkdk,
                       CONVERT(CHAR(9), LTRIM(RTRIM(src.nim1))) AS Nim1,
                       BINARY_CHECKSUM(' + @fastExpr + N') AS Bc,
                       CHECKSUM(' + @fastExpr + N') AS Cs
                FROM dbo.' + QUOTENAME(@cleanTable) + N' src
                JOIN #DeltaTargetBuckets tb ON tb.ThAkdk = src.th_akdk
                    AND tb.BucketId = CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc)
                WHERE EXISTS (SELECT 1 FROM dbo.tbio01 b WHERE b.nim1 = src.nim1)
            )
            INSERT #LiveDeltaNims(ThAkdk, Nim1, LiveRowCount, LiveDigest)
            SELECT ThAkdk, Nim1, COUNT_BIG(Bc),
                LOWER(CONVERT(VARCHAR(64), HASHBYTES(''SHA2_256'', CONCAT(
                    CONVERT(VARCHAR(30), COUNT_BIG(Bc)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), '':'',
                    CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
                )), 2))
            FROM FastRows
            GROUP BY ThAkdk, Nim1;';
    END;

    EXEC sys.sp_executesql @sql, N'@bc INT', @bc = @BucketCount;

    SELECT
        COALESCE(l.ThAkdk, b.ThAkdk) AS ThAkdk,
        RTRIM(COALESCE(l.Nim1, b.Nim1)) AS Nim1,
        CASE
            WHEN ISNULL(l.LiveRowCount, 0) = 0 AND ISNULL(b.BackupRowCount, 0) > 0 THEN 'DELETE_EXTRA'
            ELSE 'SYNC'
        END AS ActionType
    FROM #LiveDeltaNims l
    FULL OUTER JOIN @backupNims b
        ON b.ThAkdk = l.ThAkdk AND b.Nim1 = l.Nim1
    WHERE ISNULL(l.LiveRowCount, 0) <> ISNULL(b.BackupRowCount, 0)
       OR ISNULL(l.LiveDigest, '') <> ISNULL(b.BackupDigest, '')
    ORDER BY ActionType, ThAkdk DESC, Nim1;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AgentApplyBackupDeltaNims
    @ApiKey NVARCHAR(256),
    @JobId UNIQUEIDENTIFIER,
    @KeepNimsJson NVARCHAR(MAX),
    @FullPeriodsJson NVARCHAR(MAX) = '[]'
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF ISJSON(@KeepNimsJson) <> 1 OR ISJSON(ISNULL(@FullPeriodsJson, '[]')) <> 1
        THROW 51308, 'Payload delta plan tidak valid.', 1;

    DECLARE @agent UNIQUEIDENTIFIER;
    SELECT @agent = a.AgentId
    FROM dbo.BackupTransferJob j
    JOIN dbo.BackupAgentNode a ON a.AgentId = j.AgentId
    WHERE j.JobId = @JobId
      AND j.OperationType = 'BACKUP'
      AND j.Status IN ('CLAIMED', 'TRANSFERRING')
      AND a.IsPrimary = 1 AND a.IsEnabled = 1 AND a.ApiKeyHash = HASHBYTES('SHA2_256', @ApiKey);
    IF @agent IS NULL THROW 51104, 'Job atau token tidak valid.', 1;

    DECLARE @keepNims TABLE (Nim1 CHAR(9) PRIMARY KEY);
    INSERT @keepNims(Nim1)
    SELECT DISTINCT CONVERT(CHAR(9), LTRIM(RTRIM([value])))
    FROM OPENJSON(@KeepNimsJson)
    WHERE LEN(LTRIM(RTRIM([value]))) = 9;

    DECLARE @fullPeriods TABLE (ThAkdk CHAR(5) PRIMARY KEY);
    INSERT @fullPeriods(ThAkdk)
    SELECT DISTINCT CONVERT(CHAR(5), LTRIM(RTRIM([value])))
    FROM OPENJSON(ISNULL(@FullPeriodsJson, '[]'))
    WHERE LTRIM(RTRIM([value])) LIKE '[0-9][0-9][0-9][0-9][0-9]';

    IF EXISTS (SELECT 1 FROM @fullPeriods)
    BEGIN
        INSERT @keepNims(Nim1)
        SELECT DISTINCT x.nim1
        FROM (
            SELECT r.nim1 FROM dbo.treg r JOIN @fullPeriods p ON p.ThAkdk = r.th_akdk
            UNION
            SELECT k.nim1 FROM dbo.tkrs06 k JOIN @fullPeriods p ON p.ThAkdk = k.th_akdk
            UNION
            SELECT a.nim1 FROM dbo.t_absensi14 a JOIN @fullPeriods p ON p.ThAkdk = a.th_akdk
        ) x
        WHERE NOT EXISTS (SELECT 1 FROM @keepNims kn WHERE kn.Nim1 = x.nim1);
    END;

    BEGIN TRAN;
    UPDATE s
    SET s.Status = 'SKIPPED'
    FROM dbo.BackupTransferJobStudent s
    WHERE s.JobId = @JobId
      AND s.Status = 'PENDING'
      AND NOT EXISTS (SELECT 1 FROM @keepNims kn WHERE kn.Nim1 = s.Nim1);

    DECLARE @pending INT = (SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId = @JobId AND Status = 'PENDING');
    DECLARE @copied INT = (SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId = @JobId AND Status = 'COPIED');
    DECLARE @skipped INT = (SELECT COUNT(*) FROM dbo.BackupTransferJobStudent WHERE JobId = @JobId AND Status = 'SKIPPED');

    IF @pending = 0
    BEGIN
        UPDATE dbo.BackupTransferJob
        SET Status = 'SUCCESS',
            CompletedAt = SYSDATETIME(),
            LeaseExpiresAt = NULL,
            ProcessedStudents = @copied,
            TotalStudents = @copied,
            ProgressMessage = NULL,
            ResultMessage = CONCAT(@copied, ' Data Mahasiswa Berhasil Dibackup (', @skipped, ' dilewati karena sudah identik)'),
            ErrorMessage = NULL
        WHERE JobId = @JobId;
    END
    ELSE
    BEGIN
        UPDATE dbo.BackupTransferJob
        SET Status = 'TRANSFERRING',
            LeaseExpiresAt = DATEADD(MINUTE, 10, SYSDATETIME()),
            TotalStudents = @pending + @copied,
            ProgressMessage = CONCAT('Delta Sync: menyalin ', @pending, ' mahasiswa selisih (', @skipped, ' identik dilewati)...')
        WHERE JobId = @JobId;
    END;
    COMMIT;

    SELECT Status, @pending AS PendingStudents, @copied AS CopiedStudents, @skipped AS SkippedStudents
    FROM dbo.BackupTransferJob WHERE JobId = @JobId;
END;
GO

GRANT EXECUTE ON dbo.sp_AgentCompareBackupBuckets TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentCompareBackupBucketNims TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentApplyBackupDeltaNims TO [IIS APPPOOL\DefaultAppPool];
GO

/* ========================================================================== 
   BAGIAN 17/17 : 09_verification\01_verify_objects.sql
   ========================================================================== */
/*
 Fungsi: Memastikan tabel dan prosedur wajib tersedia tanpa mengubah data.
 Script kanonik aktif untuk fungsi ini.
*/

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

DECLARE @RequiredObjects TABLE(ObjectName SYSNAME NOT NULL, ObjectType CHAR(2) NOT NULL);
INSERT @RequiredObjects(ObjectName,ObjectType) VALUES
 ('BackupAgentNode','U'),('BackupOperatorAccess','U'),('BackupTransferJob','U'),
 ('BackupTransferJobStudent','U'),('BackupAgentPeriodInventory','U'),('BackupLookupRequest','U'),
 ('tkrs06','U'),('sp_GetBackupOperatorRole','P'),('sp_RegisterPrimaryBackupAgent','P'),('sp_AgentHeartbeat','P'),
 ('sp_CreateBackupTransferJob','P'),('sp_CreateBackupNimTransferJob','P'),
 ('sp_CreateRestoreTransferJob','P'),
 ('sp_CreateBackupExportJob','P'),('sp_CreateBackupLookupRequest','P'),
 ('sp_GetBackupLookupRequest','P'),
 ('sp_AgentClaimBackupTransferJob','P'),('sp_AgentGetBackupBatch','P'),
 ('sp_AgentConfirmBackupBatch','P'),('sp_AgentConfirmRestoreBatch','P'),
 ('sp_AgentSyncPeriodInventory','P'),
 ('sp_VerifyBackupPeriodInventory','P'),
 ('BackupContentVerificationJob','U'),('BackupContentVerificationPeriod','U'),('BackupContentVerificationDiff','U'),
 ('sp_GetCanonicalTableMetadata','P'),('sp_ComputeLivePeriodDigests','P'),('sp_RequestContentVerification','P'),
 ('sp_AgentClaimContentVerification','P'),('sp_AgentComparePeriodDigests','P'),('sp_AgentCompareBucketDigests','P'),
 ('sp_AgentCompareBucketRows','P'),('sp_AgentAttachBackupPreviews','P'),('sp_AgentCompleteContentVerification','P'),
 ('sp_CancelContentVerification','P'),('sp_AgentUpdateContentVerificationProgress','P'),('sp_ExpireStaleContentVerification','P'),
 ('BackupJobConfiguration','U'),('sp_SaveBackupJobConfiguration','P');

SELECT ObjectName,ObjectType,
 CASE WHEN OBJECT_ID(N'dbo.'+ObjectName,ObjectType) IS NULL THEN 'MISSING' ELSE 'OK' END AS InstallationStatus
FROM @RequiredObjects
ORDER BY InstallationStatus DESC,ObjectType,ObjectName;

IF EXISTS(SELECT 1 FROM @RequiredObjects WHERE OBJECT_ID(N'dbo.'+ObjectName,ObjectType) IS NULL)
 THROW 51290,'Instalasi modular belum lengkap. Periksa objek berstatus MISSING.',1;
GO

DECLARE @RequiredAgentForeignKeys TABLE
(
 TableName SYSNAME NOT NULL,
 ForeignKeyName SYSNAME NOT NULL
);
INSERT @RequiredAgentForeignKeys(TableName,ForeignKeyName) VALUES
 (N'BackupTransferJob',N'FK_BackupTransferJob_Agent'),
 (N'BackupAgentPeriodInventory',N'FK_BackupAgentPeriodInventory_Agent'),
 (N'BackupLookupRequest',N'FK_BackupLookupRequest_Agent');

SELECT r.TableName,r.ForeignKeyName,
 CASE WHEN EXISTS
 (
  SELECT 1
  FROM sys.foreign_keys fk
  JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id=fk.object_id
  JOIN sys.columns pc ON pc.object_id=fkc.parent_object_id AND pc.column_id=fkc.parent_column_id
  JOIN sys.columns rc ON rc.object_id=fkc.referenced_object_id AND rc.column_id=fkc.referenced_column_id
  WHERE fk.parent_object_id=OBJECT_ID(N'dbo.'+r.TableName)
    AND fk.name=r.ForeignKeyName
    AND fk.referenced_object_id=OBJECT_ID(N'dbo.BackupAgentNode')
    AND pc.name=N'AgentId' AND rc.name=N'AgentId'
 ) THEN 'OK' ELSE 'MISSING' END AS RelationStatus
FROM @RequiredAgentForeignKeys r;

IF EXISTS
(
 SELECT 1 FROM @RequiredAgentForeignKeys r
 WHERE NOT EXISTS
 (
  SELECT 1
  FROM sys.foreign_keys fk
  JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id=fk.object_id
  JOIN sys.columns pc ON pc.object_id=fkc.parent_object_id AND pc.column_id=fkc.parent_column_id
  JOIN sys.columns rc ON rc.object_id=fkc.referenced_object_id AND rc.column_id=fkc.referenced_column_id
  WHERE fk.parent_object_id=OBJECT_ID(N'dbo.'+r.TableName)
    AND fk.name=r.ForeignKeyName
    AND fk.referenced_object_id=OBJECT_ID(N'dbo.BackupAgentNode')
    AND pc.name=N'AgentId' AND rc.name=N'AgentId'
 )
)
 THROW 51294,'Relasi AgentId belum lengkap. Periksa hasil verifikasi relasi.',1;

IF COL_LENGTH(N'dbo.BackupTransferJob',N'AgentName') IS NOT NULL
 OR COL_LENGTH(N'dbo.BackupAgentPeriodInventory',N'AgentName') IS NOT NULL
 OR COL_LENGTH(N'dbo.BackupLookupRequest',N'AgentName') IS NOT NULL
 THROW 51295,'Kolom relasi AgentName lama masih tersedia pada tabel operasional.',1;
GO

PRINT N'Pemrosesan batch selesai. Instalasi hanya dinyatakan berhasil jika verifikasi tidak menampilkan MISSING dan tidak ada pesan error.';
GO
/* ========================================================================== 
   BAGIAN 18/18 : Inisialisasi Operator dan Registrasi Primary Agent
   ========================================================================== */
PRINT N'Mendaftarkan operator awal dan primary agent...';
GO

-- 1. Pendaftaran Operator Default (User ID 20014001)
EXEC dbo.sp_SetBackupOperatorAccess
    @UserId = '20014001',
    @AccessRole = 'STAFF_BACKUP',
    @IsEnabled = 1;
GO

-- 2. Registrasi Primary Agent dengan Token Aktif Production
EXEC dbo.sp_RegisterPrimaryBackupAgent
    @AgentName = 'Laptop Backup',
    @ApiKey = 'A9zK2mP7vX1qR8wT4bY6uC3fJ8kL5nM0';
GO

PRINT N'Operator 20014001 dan Primary Agent (token: A9zK2mP7vX1qR8wT4bY6uC3fJ8kL5nM0) berhasil didaftarkan.';
GO