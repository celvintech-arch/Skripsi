/* ============================================================================
   MIGRASI FITUR VERIFIKASI INTEGRITAS ISI BARIS (SHA-256 + BUCKET/MERKLE DIGEST)
   Database Target: dec_dummy
   Aman dijalankan berulang kali (idempotent) pada instalasi yang sudah berjalan.
   ============================================================================ */

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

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

PRINT N'Migrasi fitur verifikasi isi baris (SHA-256 + Bucket/Merkle Digest) selesai.';
GO
