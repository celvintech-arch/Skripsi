/* ============================================================================
   MIGRASI DELTA SYNC & INDEKS PERFORMA SKALA BESAR (11 JUTA BARIS)
   Database Target: dec_dummy
   Aman dijalankan berulang kali (idempotent) pada instalasi yang sudah berjalan.
   ============================================================================ */

USE [dec_dummy];
GO
SET XACT_ABORT ON;
GO

/* 1. Indeks Non-Clustered Performa Verifikasi & Sinkronisasi pada Tabel Aktif
      Hanya dibuat jika belum ada indeks aktif dengan pasangan kolom awal yang sama. */
IF OBJECT_ID(N'dbo.treg', N'U') IS NOT NULL
   AND NOT EXISTS (
       SELECT 1 FROM sys.indexes i
       JOIN sys.index_columns ic1 ON ic1.object_id = i.object_id AND ic1.index_id = i.index_id AND ic1.key_ordinal = 1 AND ic1.is_included_column = 0
       JOIN sys.columns c1 ON c1.object_id = ic1.object_id AND c1.column_id = ic1.column_id AND LOWER(c1.name) = 'th_akdk'
       JOIN sys.index_columns ic2 ON ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.key_ordinal = 2 AND ic2.is_included_column = 0
       JOIN sys.columns c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id AND LOWER(c2.name) = 'nim1'
       WHERE i.object_id = OBJECT_ID(N'dbo.treg') AND i.is_disabled = 0
   )
BEGIN
    CREATE NONCLUSTERED INDEX IX_BackupPerf_treg_thakdk_nim1 ON dbo.treg(th_akdk, nim1);
END;
GO

IF OBJECT_ID(N'dbo.treg', N'U') IS NOT NULL
   AND NOT EXISTS (
       SELECT 1 FROM sys.indexes i
       JOIN sys.index_columns ic1 ON ic1.object_id = i.object_id AND ic1.index_id = i.index_id AND ic1.key_ordinal = 1 AND ic1.is_included_column = 0
       JOIN sys.columns c1 ON c1.object_id = ic1.object_id AND c1.column_id = ic1.column_id AND LOWER(c1.name) = 'nim1'
       JOIN sys.index_columns ic2 ON ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.key_ordinal = 2 AND ic2.is_included_column = 0
       JOIN sys.columns c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id AND LOWER(c2.name) = 'th_akdk'
       WHERE i.object_id = OBJECT_ID(N'dbo.treg') AND i.is_disabled = 0
   )
BEGIN
    CREATE NONCLUSTERED INDEX IX_BackupPerf_treg_nim1_thakdk ON dbo.treg(nim1, th_akdk);
END;
GO

IF OBJECT_ID(N'dbo.tkrs06', N'U') IS NOT NULL
   AND NOT EXISTS (
       SELECT 1 FROM sys.indexes i
       JOIN sys.index_columns ic1 ON ic1.object_id = i.object_id AND ic1.index_id = i.index_id AND ic1.key_ordinal = 1 AND ic1.is_included_column = 0
       JOIN sys.columns c1 ON c1.object_id = ic1.object_id AND c1.column_id = ic1.column_id AND LOWER(c1.name) = 'th_akdk'
       JOIN sys.index_columns ic2 ON ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.key_ordinal = 2 AND ic2.is_included_column = 0
       JOIN sys.columns c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id AND LOWER(c2.name) = 'nim1'
       WHERE i.object_id = OBJECT_ID(N'dbo.tkrs06') AND i.is_disabled = 0
   )
BEGIN
    CREATE NONCLUSTERED INDEX IX_BackupPerf_tkrs06_thakdk_nim1 ON dbo.tkrs06(th_akdk, nim1);
END;
GO

IF OBJECT_ID(N'dbo.tkrs06', N'U') IS NOT NULL
   AND NOT EXISTS (
       SELECT 1 FROM sys.indexes i
       JOIN sys.index_columns ic1 ON ic1.object_id = i.object_id AND ic1.index_id = i.index_id AND ic1.key_ordinal = 1 AND ic1.is_included_column = 0
       JOIN sys.columns c1 ON c1.object_id = ic1.object_id AND c1.column_id = ic1.column_id AND LOWER(c1.name) = 'nim1'
       JOIN sys.index_columns ic2 ON ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.key_ordinal = 2 AND ic2.is_included_column = 0
       JOIN sys.columns c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id AND LOWER(c2.name) = 'th_akdk'
       WHERE i.object_id = OBJECT_ID(N'dbo.tkrs06') AND i.is_disabled = 0
   )
BEGIN
    CREATE NONCLUSTERED INDEX IX_BackupPerf_tkrs06_nim1_thakdk ON dbo.tkrs06(nim1, th_akdk);
END;
GO

IF OBJECT_ID(N'dbo.t_absensi14', N'U') IS NOT NULL
   AND NOT EXISTS (
       SELECT 1 FROM sys.indexes i
       JOIN sys.index_columns ic1 ON ic1.object_id = i.object_id AND ic1.index_id = i.index_id AND ic1.key_ordinal = 1 AND ic1.is_included_column = 0
       JOIN sys.columns c1 ON c1.object_id = ic1.object_id AND c1.column_id = ic1.column_id AND LOWER(c1.name) = 'th_akdk'
       JOIN sys.index_columns ic2 ON ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.key_ordinal = 2 AND ic2.is_included_column = 0
       JOIN sys.columns c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id AND LOWER(c2.name) = 'nim1'
       WHERE i.object_id = OBJECT_ID(N'dbo.t_absensi14') AND i.is_disabled = 0
   )
BEGIN
    CREATE NONCLUSTERED INDEX IX_BackupPerf_tabsensi14_thakdk_nim1 ON dbo.t_absensi14(th_akdk, nim1);
END;
GO

IF OBJECT_ID(N'dbo.t_absensi14', N'U') IS NOT NULL
   AND NOT EXISTS (
       SELECT 1 FROM sys.indexes i
       JOIN sys.index_columns ic1 ON ic1.object_id = i.object_id AND ic1.index_id = i.index_id AND ic1.key_ordinal = 1 AND ic1.is_included_column = 0
       JOIN sys.columns c1 ON c1.object_id = ic1.object_id AND c1.column_id = ic1.column_id AND LOWER(c1.name) = 'nim1'
       JOIN sys.index_columns ic2 ON ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.key_ordinal = 2 AND ic2.is_included_column = 0
       JOIN sys.columns c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id AND LOWER(c2.name) = 'th_akdk'
       WHERE i.object_id = OBJECT_ID(N'dbo.t_absensi14') AND i.is_disabled = 0
   )
BEGIN
    CREATE NONCLUSTERED INDEX IX_BackupPerf_tabsensi14_nim1_thakdk ON dbo.t_absensi14(nim1, th_akdk);
END;
GO

/* 2. Optimasi Pre-DISTINCT sebelum UNION pada Verifikasi Jumlah Mahasiswa */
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

/* 3. Konfirmasi Batch Backup dengan Dukungan Status SKIPPED (Delta Sync) */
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
   UPDATE dbo.BackupTransferJob
   SET Status='SUCCESS',
       CompletedAt=SYSDATETIME(),
       LeaseExpiresAt=NULL,
       ProgressMessage=NULL,
       TotalStudents=CASE WHEN @skipped>0 THEN @copied ELSE TotalStudents END,
       ResultMessage=COALESCE(ResultMessage,CONCAT(@copied,' Data Mahasiswa Berhasil Dibackup',CASE WHEN @skipped>0 THEN CONCAT(' (',@skipped,' dilewati karena sudah identik)') ELSE '' END)),
       ErrorMessage=NULL
   WHERE JobId=@JobId;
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

/* 4. Delta Sync Level-2: Bandingkan Digest Bucket Multi-Periode untuk Job Backup */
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

/* 5. Delta Sync Level-2.5: Bandingkan Digest per NIM pada Bucket yang Mismatch (Tanpa Batas 500 Baris) */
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

/* 6. Terapkan Rencana Delta: Tandai Mahasiswa Identik sebagai SKIPPED di BackupTransferJobStudent */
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

GRANT EXECUTE ON dbo.sp_AgentSyncPeriodInventory TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_VerifyBackupPeriodInventory TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentConfirmBackupBatch TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentCompareBackupBuckets TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentCompareBackupBucketNims TO [IIS APPPOOL\DefaultAppPool];
GRANT EXECUTE ON dbo.sp_AgentApplyBackupDeltaNims TO [IIS APPPOOL\DefaultAppPool];
GO

PRINT N'Migrasi Delta Sync & Indeks Performa selesai.';
GO
