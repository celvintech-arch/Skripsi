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
