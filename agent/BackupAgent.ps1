[CmdletBinding()]
param([Parameter(Mandatory=$true)][Alias('ConfigFile')][ValidateNotNullOrEmpty()][string]$ConfigPath)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data
$config = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
$AgentLogPath = Join-Path $PSScriptRoot 'BackupAgent.log'
if((Test-Path -LiteralPath $AgentLogPath) -and (Get-Item -LiteralPath $AgentLogPath).Length -gt 5MB){Move-Item -LiteralPath $AgentLogPath -Destination ($AgentLogPath+'.previous') -Force}
$script:BackupBatchSize=if($null -eq $config.BackupBatchSize){500}else{[int]$config.BackupBatchSize}
if($script:BackupBatchSize -lt 1 -or $script:BackupBatchSize -gt 1000){throw 'BackupBatchSize harus antara 1 dan 1000.'}
$script:RestoreBatchSize=if($null -eq $config.RestoreBatchSize){500}else{[int]$config.RestoreBatchSize}
if($script:RestoreBatchSize -lt 1 -or $script:RestoreBatchSize -gt 500){throw 'RestoreBatchSize harus antara 1 dan 500.'}

function Write-AgentLog([string]$Message) {
 $line=(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')+' | '+$Message
 try {[IO.File]::AppendAllText($AgentLogPath,$line+[Environment]::NewLine)} catch {}
 Write-Host $line
}
$script:ApiKey=[string]$config.ApiKey
if([string]::IsNullOrWhiteSpace($script:ApiKey) -or $script:ApiKey.Length -lt 32 -or $script:ApiKey.Length -gt 256){throw 'ApiKey minimal 32 karakter dan wajib diisi.'}
$apiUri=$null
if(-not [Uri]::TryCreate([string]$config.ApiBaseUrl,[UriKind]::Absolute,[ref]$apiUri)){throw 'ApiBaseUrl tidak valid.'}
if($apiUri.Scheme -ne 'http' -and $apiUri.Scheme -ne 'https'){throw 'ApiBaseUrl hanya mendukung HTTP atau HTTPS.'}
$allowHttp=if($null -eq $config.AllowHttp){$false}else{[Convert]::ToBoolean($config.AllowHttp)}
if($apiUri.Scheme -eq 'http' -and -not $allowHttp){throw 'ApiBaseUrl HTTP hanya diizinkan jika AllowHttp=true. Production wajib menggunakan HTTPS.'}
$script:ApiBaseUrl=$apiUri.AbsoluteUri.TrimEnd('/')
function Invoke-AgentApi([string]$Action,[hashtable]$Body,[int]$TimeoutSec=120) {
 try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
 $uri=$script:ApiBaseUrl + '/agent.aspx?action=' + $Action
 $jsonBody=($Body | ConvertTo-Json -Compress -Depth 12)
 $utf8Bytes=[Text.Encoding]::UTF8.GetBytes($jsonBody)
 $req=[System.Net.HttpWebRequest]::Create($uri)
 $req.Method='POST'
 $req.Timeout=$TimeoutSec * 1000
 $req.ReadWriteTimeout=$TimeoutSec * 1000
 $req.KeepAlive=$true
 $req.AutomaticDecompression=[System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
 $req.Headers['X-Backup-Agent-Key']=$script:ApiKey
 $req.Headers['Accept-Encoding']='gzip, deflate'
 $req.ContentType='application/json; charset=utf-8'
 if($utf8Bytes.Length -gt 8192){
  $ms=[System.IO.MemoryStream]::new()
  $gz=[System.IO.Compression.GZipStream]::new($ms,[System.IO.Compression.CompressionMode]::Compress,$true)
  $gz.Write($utf8Bytes,0,$utf8Bytes.Length)
  $gz.Close()
  $sendBytes=$ms.ToArray()
  $ms.Dispose()
  $req.Headers['Content-Encoding']='gzip'
 }else{
  $sendBytes=$utf8Bytes
 }
 $req.ContentLength=$sendBytes.Length
 $reqStream=$req.GetRequestStream()
 try{$reqStream.Write($sendBytes,0,$sendBytes.Length)}finally{$reqStream.Close()}
 try{
  $resp=$req.GetResponse()
  try{
   $sr=[System.IO.StreamReader]::new($resp.GetResponseStream(),[Text.Encoding]::UTF8)
   try{$respText=$sr.ReadToEnd()}finally{$sr.Close()}
   if([string]::IsNullOrWhiteSpace($respText)){return $null}
   return ($respText | ConvertFrom-Json)
  }finally{$resp.Close()}
 }catch [System.Net.WebException]{
  $message=$_.Exception.Message;$response=$_.Exception.Response
  if($null -ne $response){try{$encoded=[string]$response.Headers["X-Backup-Error"];if(-not [string]::IsNullOrWhiteSpace($encoded)){$message=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))};$stream=$response.GetResponseStream();if($null -ne $stream){$reader=[IO.StreamReader]::new($stream);$detail=$reader.ReadToEnd();$reader.Dispose();if(-not [string]::IsNullOrWhiteSpace($detail)){$message+=" | "+$detail}}}catch{}}
  throw ('API '+$Action+' gagal: '+$message)
 }catch{
  throw ('API '+$Action+' gagal: '+$_.Exception.Message)
 }
}
function Quote-Id([string]$Name) { '[' + $Name.Replace(']',']]') + ']' }
function Get-LocalConnectionString { return (([string]$config.LocalSqlConnection) -replace '^\s*(ConnectionString|Connection String)\s*=\s*','').Trim() }
function Get-BackupDatabaseName {
 $builder=[System.Data.SqlClient.SqlConnectionStringBuilder]::new((Get-LocalConnectionString))
 if([string]::IsNullOrWhiteSpace($builder.InitialCatalog)){throw 'LocalSqlConnection wajib memiliki Initial Catalog.'}
 return $builder.InitialCatalog
}
function Get-BackupSchema {
 $schema=Invoke-AgentApi 'schema' @{databaseReady=$false;message='Memeriksa schema lokal'}
 if (-not $schema.ok -or $schema.tables.Count -eq 0) { throw 'Schema sumber tidak tersedia.' }
 return $schema
}
function Ensure-BackupSchema($schema) {
 if($null -eq $schema){$schema=Get-BackupSchema}
 $database=Get-BackupDatabaseName;$localConnection=Get-LocalConnectionString
 $masterConnection=[regex]::Replace($localConnection,'(?i)(Initial\s+Catalog|Database)\s*=\s*[^;]*','Initial Catalog=master')
 if($masterConnection -eq $localConnection){$masterConnection += ';Initial Catalog=master'}
 $cn=[System.Data.SqlClient.SqlConnection]::new($masterConnection);$cn.Open()
 try{$cmd=$cn.CreateCommand();$cmd.CommandText="IF DB_ID(N'$($database.Replace("'","''"))') IS NULL CREATE DATABASE $(Quote-Id $database);";[void]$cmd.ExecuteNonQuery()}finally{$cn.Close()}
 $cn=[System.Data.SqlClient.SqlConnection]::new($localConnection);$cn.Open()
 try{
  $schema.tables|Group-Object table|ForEach-Object{
   $table=$_.Name;$columns=$_.Group|Sort-Object order|ForEach-Object{"$(Quote-Id $_.name) $($_.type) $(if($_.nullable){'NULL'}else{'NOT NULL'})"}
   $cmd=$cn.CreateCommand();$cmd.CommandText="IF OBJECT_ID(N'dbo.$table',N'U') IS NULL CREATE TABLE dbo.$(Quote-Id $table) ("+($columns -join ',')+');';[void]$cmd.ExecuteNonQuery()
  }
  $cmd=$cn.CreateCommand();$cmd.CommandTimeout=600
   $cmd.CommandText=@"
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.tbio01_backup') AND name=N'IX_tbio01_backup_nim1') CREATE INDEX IX_tbio01_backup_nim1 ON dbo.tbio01_backup(nim1);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.treg_backup') AND name=N'IX_treg_backup_nim1') CREATE INDEX IX_treg_backup_nim1 ON dbo.treg_backup(nim1);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.treg_backup') AND name=N'IX_treg_backup_th_akdk_nim1') CREATE INDEX IX_treg_backup_th_akdk_nim1 ON dbo.treg_backup(th_akdk,nim1);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.tkrs06_backup') AND name=N'IX_tkrs06_backup_nim1') CREATE INDEX IX_tkrs06_backup_nim1 ON dbo.tkrs06_backup(nim1);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.tkrs06_backup') AND name=N'IX_tkrs06_backup_th_akdk_nim1') CREATE INDEX IX_tkrs06_backup_th_akdk_nim1 ON dbo.tkrs06_backup(th_akdk,nim1);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.t_absensi14_backup') AND name=N'IX_t_absensi14_backup_nim1') CREATE INDEX IX_t_absensi14_backup_nim1 ON dbo.t_absensi14_backup(nim1);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.t_absensi14_backup') AND name=N'IX_t_absensi14_backup_th_akdk_nim1') CREATE INDEX IX_t_absensi14_backup_th_akdk_nim1 ON dbo.t_absensi14_backup(th_akdk,nim1);
"@
  [void]$cmd.ExecuteNonQuery()
 }finally{$cn.Close()}
 return $schema
}
function Test-BackupDatabase {
 try{
  $cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
  try{
   $cmd=$cn.CreateCommand();$cmd.CommandText=@"
;WITH RowCounts AS
(
 SELECT o.name TableName,SUM(p.rows) TotalRows
 FROM sys.objects o
 JOIN sys.partitions p ON p.object_id=o.object_id AND p.index_id IN(0,1)
 WHERE o.schema_id=SCHEMA_ID('dbo') AND o.name IN('tbio01_backup','treg_backup','tkrs06_backup','t_absensi14_backup')
 GROUP BY o.name
)
SELECT
 CASE WHEN OBJECT_ID('dbo.tbio01_backup','U') IS NOT NULL AND OBJECT_ID('dbo.treg_backup','U') IS NOT NULL AND OBJECT_ID('dbo.tkrs06_backup','U') IS NOT NULL AND OBJECT_ID('dbo.t_absensi14_backup','U') IS NOT NULL THEN 1 ELSE 0 END TablesReady,
 ISNULL(MAX(CASE WHEN TableName='tbio01_backup' THEN TotalRows END),0) BioRows,
 ISNULL(MAX(CASE WHEN TableName='treg_backup' THEN TotalRows END),0) RegRows,
 ISNULL(MAX(CASE WHEN TableName='tkrs06_backup' THEN TotalRows END),0) KrsRows,
 ISNULL(MAX(CASE WHEN TableName='t_absensi14_backup' THEN TotalRows END),0) AbsensiRows,
 (SELECT COUNT(*) FROM (SELECT nim1 FROM dbo.treg_backup UNION SELECT nim1 FROM dbo.tkrs06_backup UNION SELECT nim1 FROM dbo.t_absensi14_backup) a WHERE NOT EXISTS(SELECT 1 FROM dbo.tbio01_backup b WHERE b.nim1=a.nim1)) OrphanRows,
 (SELECT SUM(CONVERT(decimal(18,2),size)*8.0/1024.0) FROM sys.database_files WHERE type=0) SizeMb
FROM RowCounts
"@
    $rd=$cmd.ExecuteReader();if(-not $rd.Read()){throw 'Pemeriksaan konsistensi tidak menghasilkan data.'}
    $tablesReady=([int]$rd['TablesReady'] -eq 1);$bioRows=[int64]$rd['BioRows'];$regRows=[int64]$rd['RegRows'];$krsRows=[int64]$rd['KrsRows'];$absRows=[int64]$rd['AbsensiRows'];$orphans=[int]$rd['OrphanRows'];$sizeMb=[double]$rd['SizeMb'];$ready=$tablesReady -and $orphans -eq 0;$rd.Close()
    $latencyMs=$null
    if($bioRows -gt 0){
     $sample=$cn.CreateCommand();$sample.CommandText='SELECT TOP(1) RTRIM(nim1) FROM dbo.tbio01_backup ORDER BY nim1';$sampleNim=[string]$sample.ExecuteScalar()
     if(-not [string]::IsNullOrWhiteSpace($sampleNim)){$lookup=$cn.CreateCommand();$lookup.CommandText='SELECT COUNT(*) FROM dbo.tbio01_backup WHERE nim1=@nim';$p=$lookup.Parameters.Add('@nim',[System.Data.SqlDbType]::Char,9);$p.Value=$sampleNim;$watch=[Diagnostics.Stopwatch]::StartNew();[void]$lookup.ExecuteScalar();$watch.Stop();$latencyMs=[Math]::Round($watch.Elapsed.TotalMilliseconds,2)}
    }
    $stats=[ordered]@{bioRows=$bioRows;regRows=$regRows;krsRows=$krsRows;absRows=$absRows;sizeMb=[Math]::Round($sizeMb,2);lookupLatencyMs=$latencyMs;inconsistencies=$orphans;checkedAt=(Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')}
    $message=$stats|ConvertTo-Json -Compress
   }finally{$cn.Close()}
   @{Ready=$ready;Message=$message;BioRows=$bioRows;RegRows=$regRows;KrsRows=$krsRows;AbsRows=$absRows;SizeMb=$sizeMb;LookupLatencyMs=$latencyMs;Inconsistencies=$orphans}
 }catch{@{Ready=$false;Message=$_.Exception.Message}}
}
function Get-PeriodInventory {
 $periods=[Collections.Generic.List[object]]::new()
 $cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
 try{
  $cmd=$cn.CreateCommand();$cmd.CommandTimeout=300
  $cmd.CommandText=@"
;WITH AcademicRows AS
(
 SELECT RTRIM(nim1) Nim1,LTRIM(RTRIM(th_akdk)) ThAkdk FROM dbo.treg_backup
 UNION
 SELECT RTRIM(nim1),LTRIM(RTRIM(th_akdk)) FROM dbo.tkrs06_backup
 UNION
 SELECT RTRIM(nim1),LTRIM(RTRIM(th_akdk)) FROM dbo.t_absensi14_backup
),
Registration AS
(
 SELECT
  Nim1,
  ThAkdk,
  ROW_NUMBER() OVER
  (
   PARTITION BY nim1
   ORDER BY ThAkdk DESC
  ) LatestOrder
 FROM AcademicRows
 WHERE nim1 IS NOT NULL
   AND LTRIM(RTRIM(nim1))<>''
   AND ThAkdk LIKE '[0-9][0-9][0-9][0-9][0-9]'
),
PeriodTotals AS
(
 SELECT ThAkdk,COUNT(DISTINCT Nim1) StudentCount
 FROM Registration
 GROUP BY ThAkdk
),
LatestTotals AS
(
 SELECT ThAkdk,COUNT(*) LatestStudentCount
 FROM Registration
 WHERE LatestOrder=1
 GROUP BY ThAkdk
)
SELECT
 p.ThAkdk,
 p.StudentCount,
 ISNULL(l.LatestStudentCount,0) LatestStudentCount
FROM PeriodTotals p
LEFT JOIN LatestTotals l ON l.ThAkdk=p.ThAkdk
ORDER BY p.ThAkdk DESC;
"@
  $rd=$cmd.ExecuteReader()
  while($rd.Read()){
   [void]$periods.Add([pscustomobject][ordered]@{
    thAkdk=$rd['ThAkdk'].ToString().Trim()
    studentCount=[Convert]::ToInt32($rd['StudentCount'])
    latestStudentCount=[Convert]::ToInt32($rd['LatestStudentCount'])
   })
  }
  $rd.Close()
 }finally{$cn.Close()}
 return ,$periods.ToArray()
}
function New-BackupDataTable($cn,$tx,[string]$target,$columns,$rows) {
 $included=@()
 foreach($col in $columns){
  foreach($row in $rows){if($null -ne $row.PSObject.Properties[$col.name]){$included+=$col;break}}
 }
 if($included.Count -eq 0){return $null}
 $schemaCmd=$cn.CreateCommand();$schemaCmd.Transaction=$tx
 $schemaCmd.CommandText='SELECT TOP (0) '+(($included|ForEach-Object{Quote-Id $_.name}) -join ',')+' FROM dbo.'+(Quote-Id $target)
 $reader=$schemaCmd.ExecuteReader();$table=[System.Data.DataTable]::new()
 for($i=0;$i -lt $reader.FieldCount;$i++){[void]$table.Columns.Add($reader.GetName($i),$reader.GetFieldType($i))}
 $reader.Close()
 foreach($sourceRow in $rows){
  $dataRow=$table.NewRow()
  foreach($col in $included){
   $prop=$sourceRow.PSObject.Properties[$col.name]
   if($null -eq $prop -or $null -eq $prop.Value){$dataRow[$col.name]=[DBNull]::Value;continue}
   $value=$prop.Value;$dataType=$table.Columns[$col.name].DataType
   if($dataType -eq [byte[]] -and $value -is [string]){$value=[Convert]::FromBase64String($value)}
   elseif($dataType -eq [Guid] -and $value -isnot [Guid]){$value=[Guid]$value}
   elseif($dataType -eq [DateTime]){
    if($value -is [DateTime]){
     if($value.Kind -eq [DateTimeKind]::Utc){$value=$value.ToLocalTime()}
    } else {
     $parsed=[DateTime]::Parse([string]$value,[System.Globalization.CultureInfo]::InvariantCulture,[System.Globalization.DateTimeStyles]::RoundtripKind)
     if($parsed.Kind -eq [DateTimeKind]::Utc){$parsed=$parsed.ToLocalTime()}
     $value=$parsed
    }
   }
   elseif($dataType -eq [DateTimeOffset] -and $value -isnot [DateTimeOffset]){$value=[DateTimeOffset]::Parse([string]$value,[System.Globalization.CultureInfo]::InvariantCulture,[System.Globalization.DateTimeStyles]::RoundtripKind)}
   elseif($dataType -eq [TimeSpan] -and $value -isnot [TimeSpan]){$value=[TimeSpan]::Parse([string]$value,[System.Globalization.CultureInfo]::InvariantCulture)}
   $dataRow[$col.name]=$value
  }
  [void]$table.Rows.Add($dataRow)
 }
 return ,$table
}
function Get-BackupKeyColumns([string]$target,$columns) {
 $columnList=@($columns)
 if($columnList.Count -eq 0){throw ('Schema tabel '+$target+' tidak ditemukan. Backup dibatalkan.')}
 $keys=@($columnList|Where-Object{$_.key -eq $true}|Sort-Object keyOrder)
 if($keys.Count -gt 0){return @($keys)}
 $normalizedTarget=$target.Trim().ToLowerInvariant()
 if(-not $normalizedTarget.EndsWith('_backup')){$normalizedTarget+='_backup'}
 $fallback=@{
  'tbio01_backup'=@('nim1')
  'treg_backup'=@('th_akdk','nim1')
  'tkrs06_backup'=@('th_akdk','nim1','kode_mk','kd_kls')
  't_absensi14_backup'=@('th_akdk','kd_mk','kd_kls','jns_kul','tgl_temu','nim1','temuke')
 }
 if(-not $fallback.ContainsKey($normalizedTarget)){throw ('Definisi kunci natural tabel '+$target+' tidak tersedia. Backup dibatalkan.')}
 $keys=@()
 $missing=@()
 foreach($name in @($fallback[$normalizedTarget])){
  $match=$columnList|Where-Object{[string]::Equals([string]$_.name,$name,[StringComparison]::OrdinalIgnoreCase)}|Select-Object -First 1
  if($null -eq $match){$missing+=$name}else{$keys+=$match}
 }
 if($missing.Count -gt 0){throw ('Kunci natural tabel '+$target+' tidak lengkap pada schema sumber. Kolom yang tidak ditemukan: '+($missing -join ', ')+'. Backup dibatalkan.')}
 return @($keys)
}
function Get-SelectedTableNames([string]$csv) {
 $order=@('tbio01','treg','tkrs06','t_absensi14')
 if([string]::IsNullOrWhiteSpace($csv)){$csv=$order -join ','}
 $selected=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
 foreach($value in $csv.Split(',')){
  $name=$value.Trim().ToLowerInvariant()
  if([string]::IsNullOrWhiteSpace($name)){continue}
  if($order -notcontains $name){throw ('Pilihan tabel tidak valid: '+$name)}
  [void]$selected.Add($name)
 }
 if($selected.Count -eq 0){throw 'Minimal satu tabel harus dipilih.'}
 if($selected.Count -gt 0){[void]$selected.Add('tbio01')}
 return @($order|Where-Object{$selected.Contains($_)})
}
function Save-BackupBatch($batch,$schema) {
 $cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open();$tx=$cn.BeginTransaction()
 try{
  $nims=@($batch.nims);if($nims.Count -eq 0){$tx.Commit();return}
  $selectedTables=@(Get-SelectedTableNames ([string]$batch.selectedTables))
  $targetTables=@($selectedTables|ForEach-Object{$_+'_backup'})
  $requiredTables=@('tbio01_backup')
  foreach($requiredTable in $requiredTables){
   $foundNims=@{}
   foreach($sourceRow in @($batch.tables.$requiredTable)){if($null -ne $sourceRow -and $null -ne $sourceRow.nim1){$foundNims[[string]$sourceRow.nim1.Trim()]=$true}}
   foreach($requiredNim in $nims){if(-not $foundNims.ContainsKey(([string]$requiredNim).Trim())){throw ('Payload backup tidak lengkap: '+$requiredTable+' tidak memiliki NIM '+$requiredNim+'. Batch dibatalkan sebelum data lokal diubah.')}}
  }
  $academicTables=@('treg_backup','tkrs06_backup','t_absensi14_backup')|Where-Object{$targetTables -contains $_}
  if($academicTables.Count -gt 0){
   $academicFoundNims=@{}
   foreach($tbl in $academicTables){
    foreach($sourceRow in @($batch.tables.$tbl)){if($null -ne $sourceRow -and $null -ne $sourceRow.nim1){$academicFoundNims[[string]$sourceRow.nim1.Trim()]=$true}}
   }
   foreach($requiredNim in $nims){if(-not $academicFoundNims.ContainsKey(([string]$requiredNim).Trim())){throw ('Payload backup tidak lengkap: NIM '+$requiredNim+' tidak memiliki data akademik di tabel manapun dalam batch.')}}
  }
  $scopeText = ([string]$batch.backupScope).Trim().ToUpperInvariant()
  $scopeMode = ''; $scopeStart = ''; $scopeEnd = ''; $scopeList = @()
  if ($scopeText.StartsWith('SINGLE:')) {
   $scopeMode = 'SINGLE'; $scopeEnd = $scopeText.Substring(7).Trim()
  } elseif ($scopeText.StartsWith('UP_TO:')) {
   $scopeMode = 'UP_TO'; $scopeEnd = $scopeText.Substring(6).Trim()
  } elseif ($scopeText.StartsWith('RANGE:')) {
   $parts = $scopeText.Substring(6).Split('-')
   if ($parts.Length -eq 2) { $scopeMode = 'RANGE'; $scopeStart = $parts[0].Trim(); $scopeEnd = $parts[1].Trim() }
  } elseif ($scopeText.StartsWith('LIST:')) {
   $scopeList = @($scopeText.Substring(5).Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d{5}$' } | Select-Object -Unique)
   if ($scopeList.Count -gt 0) { $scopeMode = 'LIST' }
  }
  if (-not [string]::IsNullOrWhiteSpace($scopeText) -and $scopeMode -eq '') {
   throw ('Cakupan backup tidak dikenali atau kosong: ' + $scopeText + '. Batch dibatalkan.')
  }
  $nimsTable = [System.Data.DataTable]::new()
  [void]$nimsTable.Columns.Add('nim1', [string])
  $seenBatchNims = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($batchNim in $nims) {
   $cleanBatchNim = ([string]$batchNim).Trim()
   if (-not [string]::IsNullOrWhiteSpace($cleanBatchNim) -and $seenBatchNims.Add($cleanBatchNim)) {
    [void]$nimsTable.Rows.Add($cleanBatchNim)
   }
  }
  $createNims = $cn.CreateCommand(); $createNims.Transaction = $tx
  $createNims.CommandText = 'CREATE TABLE #BatchNims (nim1 CHAR(9) NOT NULL PRIMARY KEY);'
  [void]$createNims.ExecuteNonQuery()
  $nimBulk = [System.Data.SqlClient.SqlBulkCopy]::new($cn, [System.Data.SqlClient.SqlBulkCopyOptions]::TableLock, $tx)
  try {
   $nimBulk.DestinationTableName = '#BatchNims'; $nimBulk.BatchSize = $nimsTable.Rows.Count; $nimBulk.BulkCopyTimeout = 120
   [void]$nimBulk.ColumnMappings.Add('nim1', 'nim1')
   $nimBulk.WriteToServer($nimsTable)
  } finally { $nimBulk.Close() }

  foreach($target in $targetTables){
   $columns=@($schema.tables|Where-Object{$_.table -eq $target}|Sort-Object order)
   if($columns.Count -eq 0){throw ('Schema tabel '+$target+' tidak ditemukan. Backup dibatalkan.')}
   $delCmd = $cn.CreateCommand(); $delCmd.Transaction = $tx; $delCmd.CommandTimeout = 600
   $scopeClause = ''
   if ($target -ne 'tbio01_backup' -and $scopeMode -ne '') {
    if ($scopeMode -eq 'SINGLE') {
     $scopeClause = ' AND target.th_akdk=@scopeEnd'
     [void]$delCmd.Parameters.Add('@scopeEnd', [System.Data.SqlDbType]::Char, 5); $delCmd.Parameters['@scopeEnd'].Value = $scopeEnd
    } elseif ($scopeMode -eq 'UP_TO') {
     $scopeClause = ' AND target.th_akdk<=@scopeEnd'
     [void]$delCmd.Parameters.Add('@scopeEnd', [System.Data.SqlDbType]::Char, 5); $delCmd.Parameters['@scopeEnd'].Value = $scopeEnd
    } elseif ($scopeMode -eq 'RANGE') {
     $scopeClause = ' AND target.th_akdk BETWEEN @scopeStart AND @scopeEnd'
     [void]$delCmd.Parameters.Add('@scopeStart', [System.Data.SqlDbType]::Char, 5); $delCmd.Parameters['@scopeStart'].Value = $scopeStart
     [void]$delCmd.Parameters.Add('@scopeEnd', [System.Data.SqlDbType]::Char, 5); $delCmd.Parameters['@scopeEnd'].Value = $scopeEnd
    } elseif ($scopeMode -eq 'LIST') {
     $scopeParams = @()
     for ($i = 0; $i -lt $scopeList.Count; $i++) {
      $pn = '@scopeTa' + $i
      $scopeParams += $pn
      [void]$delCmd.Parameters.Add($pn, [System.Data.SqlDbType]::Char, 5); $delCmd.Parameters[$pn].Value = $scopeList[$i]
     }
     $scopeClause = ' AND target.th_akdk IN (' + ($scopeParams -join ',') + ')'
    }
   }
   $delCmd.CommandText = 'DELETE target FROM dbo.' + (Quote-Id $target) + ' target JOIN #BatchNims bn ON bn.nim1=target.nim1 WHERE 1=1' + $scopeClause + ';'
   [void]$delCmd.ExecuteNonQuery()

   $rows=@($batch.tables.$target)
   if($rows.Count -gt 0){
    $data=New-BackupDataTable $cn $tx $target $columns $rows
    if($null -ne $data -and $data.Rows.Count -gt 0){
     $bulk=[System.Data.SqlClient.SqlBulkCopy]::new($cn,[System.Data.SqlClient.SqlBulkCopyOptions]::TableLock,$tx)
     try{
      $bulk.DestinationTableName='dbo.'+(Quote-Id $target);$bulk.BatchSize=$data.Rows.Count;$bulk.BulkCopyTimeout=600
      foreach($column in $data.Columns){[void]$bulk.ColumnMappings.Add($column.ColumnName,$column.ColumnName)}
      $bulk.WriteToServer($data)
     }finally{$bulk.Close()}
    }
   }
  }
  $tx.Commit()
 }catch{try{$tx.Rollback()}catch{};throw}finally{$cn.Close()}
}function Get-LocalRows([string]$table,[string[]]$nims,[string[]]$periods=@()) {
 $result=@();if($nims.Count -eq 0){return $result};$cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
 try{
  $cols=@();$meta=$cn.CreateCommand();$meta.CommandText="SELECT QUOTENAME(name) FROM sys.columns WHERE object_id=OBJECT_ID('dbo.$table') ORDER BY column_id";$rd=$meta.ExecuteReader();while($rd.Read()){$cols+=$rd.GetString(0)};$rd.Close()
  $cmd=$cn.CreateCommand();$ps=@();for($i=0;$i -lt $nims.Count;$i++){$pn='@n'+$i;$ps+=$pn;$p=$cmd.Parameters.Add($pn,[System.Data.SqlDbType]::Char,9);$p.Value=$nims[$i]}
   $periodFilter=''
   if($table -ne 'tbio01_backup' -and $periods.Count -gt 0){
    $periodParameters=@()
    for($i=0;$i -lt $periods.Count;$i++){$pn='@rp'+$i;$periodParameters+=$pn;$p=$cmd.Parameters.Add($pn,[System.Data.SqlDbType]::Char,5);$p.Value=$periods[$i]}
    $periodFilter=' AND LTRIM(RTRIM(th_akdk)) IN ('+($periodParameters -join ',')+')'
   }
   $cmd.CommandText='SELECT '+($cols -join ',')+' FROM dbo.'+(Quote-Id $table)+' WHERE nim1 IN ('+($ps -join ',')+')'+$periodFilter;$rd=$cmd.ExecuteReader()
  while($rd.Read()){$row=[ordered]@{};for($i=0;$i -lt $rd.FieldCount;$i++){if($rd.IsDBNull($i)){$row[$rd.GetName($i)]=$null}else{$v=$rd.GetValue($i);if($v -is [DateTime]){$row[$rd.GetName($i)]=$v.ToString('yyyy-MM-ddTHH:mm:ss.fffffff',[System.Globalization.CultureInfo]::InvariantCulture)}elseif($v -is [DateTimeOffset]){$row[$rd.GetName($i)]=$v.ToString('o',[System.Globalization.CultureInfo]::InvariantCulture)}elseif($v -is [TimeSpan]){$row[$rd.GetName($i)]=$v.ToString('c',[System.Globalization.CultureInfo]::InvariantCulture)}elseif($v -is [byte[]]){$row[$rd.GetName($i)]=[Convert]::ToBase64String($v)}else{$row[$rd.GetName($i)]=$v}}};$result+=[pscustomobject]$row};$rd.Close()
 }finally{$cn.Close()};return $result
}
function Get-RestorePeriods([string]$thAkdkList) {
 $periods=@($thAkdkList.Split(',')|ForEach-Object{$_.Trim()}|Where-Object{$_ -match '^\d{5}$'}|Select-Object -Unique)
 if($periods.Count -eq 0){throw 'Daftar Tahun Akademik job kosong.'}
 return ,$periods
}
function Get-RestoreTotal([string]$studentNim,[string]$thAkdkList,[string]$selectedTablesCsv) {
 $cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
 try{
  $cmd=$cn.CreateCommand()
  if(-not [string]::IsNullOrWhiteSpace($studentNim)){$cmd.CommandText='SELECT COUNT(*) FROM dbo.tbio01_backup WHERE nim1=@nim';$p=$cmd.Parameters.Add('@nim',[System.Data.SqlDbType]::Char,9);$p.Value=$studentNim}
   else{
    $sources=@(Get-SelectedTableNames $selectedTablesCsv|Where-Object{$_ -ne 'tbio01'})
    if($sources.Count -eq 0){throw 'Pemulihan berdasarkan Tahun Akademik memerlukan minimal satu tabel akademik.'}
    $periods=Get-RestorePeriods $thAkdkList;$ps=@();for($i=0;$i -lt $periods.Count;$i++){$pn='@ta'+$i;$ps+=$pn;$p=$cmd.Parameters.Add($pn,[System.Data.SqlDbType]::Char,5);$p.Value=$periods[$i]}
    $unions=@($sources|ForEach-Object{'SELECT nim1,LTRIM(RTRIM(th_akdk)) th_akdk FROM dbo.'+$_+'_backup'})
    $cmd.CommandText='SELECT COUNT(DISTINCT nim1) FROM ('+($unions -join ' UNION ')+') d WHERE th_akdk IN ('+($ps -join ',')+')'
   }
  return [int]$cmd.ExecuteScalar()
 }finally{$cn.Close()}
}
function Get-LocalRestoreBatch([string]$studentNim,[string]$thAkdkList,[string]$selectedTablesCsv,[string]$afterNim,[int]$batchSize) {
 $cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open();$nims=@()
 try{
  $cmd=$cn.CreateCommand();$after=if([string]::IsNullOrWhiteSpace($afterNim)){''}else{$afterNim};$p=$cmd.Parameters.Add('@after',[System.Data.SqlDbType]::Char,9);$p.Value=$after
  $p=$cmd.Parameters.Add('@batch',[System.Data.SqlDbType]::Int);$p.Value=$batchSize
  if(-not [string]::IsNullOrWhiteSpace($studentNim)){$cmd.CommandText='SELECT TOP (@batch) nim1 FROM dbo.tbio01_backup WHERE nim1=@nim AND nim1>@after ORDER BY nim1';$p=$cmd.Parameters.Add('@nim',[System.Data.SqlDbType]::Char,9);$p.Value=$studentNim}
   else{
    $sources=@(Get-SelectedTableNames $selectedTablesCsv|Where-Object{$_ -ne 'tbio01'})
    if($sources.Count -eq 0){throw 'Pemulihan berdasarkan Tahun Akademik memerlukan minimal satu tabel akademik.'}
    $periods=Get-RestorePeriods $thAkdkList;$ps=@();for($i=0;$i -lt $periods.Count;$i++){$pn='@ta'+$i;$ps+=$pn;$p=$cmd.Parameters.Add($pn,[System.Data.SqlDbType]::Char,5);$p.Value=$periods[$i]}
    $unions=@($sources|ForEach-Object{'SELECT nim1,LTRIM(RTRIM(th_akdk)) th_akdk FROM dbo.'+$_+'_backup'})
    $cmd.CommandText='SELECT DISTINCT TOP (@batch) nim1 FROM ('+($unions -join ' UNION ')+') d WHERE th_akdk IN ('+($ps -join ',')+') AND nim1>@after ORDER BY nim1'
   }
  $rd=$cmd.ExecuteReader();while($rd.Read()){$nims+=$rd.GetString(0).Trim()};$rd.Close()
 }finally{$cn.Close()}
  $rowPeriods=if([string]::IsNullOrWhiteSpace($studentNim)){@(Get-RestorePeriods $thAkdkList)}else{@()}
  $selectedTables=@(Get-SelectedTableNames $selectedTablesCsv);$tablePayload=[ordered]@{}
  foreach($source in $selectedTables){$target=$source+'_backup';$tablePayload[$target]=@(Get-LocalRows $target $nims $(if($source -eq 'tbio01'){@()}else{$rowPeriods}))}
  [pscustomobject]@{nims=@($nims);selectedTables=($selectedTables -join ',');tables=$tablePayload}
}
function Process-RestoreJob($claim,$database) {
 $studentNim=[string]$claim.studentNim
 $periods=[string]$claim.restoreThAkdkList
 $selectedTables=[string]$claim.selectedTables
 $after=[string]$claim.lastProgressNim
 $total=Get-RestoreTotal $studentNim $periods $selectedTables
 if(-not (Update-JobProgress $claim 'Menyiapkan pemulihan' 0 $total)){return}
 do{
  $batch=Get-LocalRestoreBatch $studentNim $periods $selectedTables $after $script:RestoreBatchSize
  if(@($batch.nims).Count -eq 0){break}
  if(-not (Update-JobProgress $claim 'Mengirim batch pemulihan' @($batch.nims).Count $total)){return}
  $result=Invoke-AgentApi 'restorepush' @{databaseReady=$database.Ready;message='Proses Pemulihan';jobId=[string]$claim.jobId;nims=@($batch.nims);tables=$batch.tables}
  $after=[string]$result.lastProgressNim
  Write-AgentLog ('Pemulihan job '+$claim.jobId+': '+$result.restoredStudents+' dipulihkan; '+$result.skippedStudents+' dilewati.')
 }while(@($batch.nims).Count -gt 0)
 if(-not (Update-JobProgress $claim 'Menyelesaikan pemulihan' 0 $total)){return}
 $complete=Invoke-AgentApi 'restorecomplete' @{databaseReady=$database.Ready;message='Pemulihan selesai';jobId=[string]$claim.jobId}
 Write-AgentLog ('Pemulihan job '+$claim.jobId+' selesai: '+$complete.processedStudents+' dipulihkan; '+$complete.skippedStudents+' dilewati.')
}
function Get-BackupSearchResult([string]$keyword,[string]$year) {
 $items=@();$cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
 try{
  $cmd=$cn.CreateCommand();$cmd.CommandTimeout=120
  if(-not [string]::IsNullOrWhiteSpace($year)){
   $cmd.CommandText="SELECT TOP(100) RTRIM(b.nim1) Nim1,LTRIM(RTRIM(b.nama)) Nama,ISNULL(r.ThAkdk,'') ThAkdk FROM (SELECT nim1,MAX(th_akdk) ThAkdk FROM dbo.treg_backup WHERE th_akdk LIKE RTRIM(@year)+'%' GROUP BY nim1) r JOIN dbo.tbio01_backup b ON b.nim1=r.nim1 WHERE (@keyword='' OR b.nim1 LIKE @keyword+'%' OR b.nama LIKE '%'+@keyword+'%') ORDER BY r.ThAkdk DESC,b.nim1"
  }else{
   $cmd.CommandText="SELECT TOP(100) RTRIM(b.nim1) Nim1,LTRIM(RTRIM(b.nama)) Nama,ISNULL(r.ThAkdk,'') ThAkdk FROM dbo.tbio01_backup b OUTER APPLY (SELECT MAX(th_akdk) ThAkdk FROM dbo.treg_backup t WHERE t.nim1=b.nim1) r WHERE (@keyword='' OR b.nim1 LIKE @keyword+'%' OR b.nama LIKE '%'+@keyword+'%') ORDER BY ISNULL(r.ThAkdk,'') DESC,b.nim1"
  }
  $cmd.Parameters.Add('@year',[System.Data.SqlDbType]::Char,4).Value=if([string]::IsNullOrWhiteSpace($year)){''}else{$year}
  $cmd.Parameters.Add('@keyword',[System.Data.SqlDbType]::NVarChar,100).Value=if([string]::IsNullOrWhiteSpace($keyword)){''}else{$keyword}
  $rd=$cmd.ExecuteReader();while($rd.Read()){$items+=[pscustomobject]@{nim1=$rd['Nim1'].ToString().Trim();nama=$rd['Nama'].ToString().Trim();thAkdk=$rd['ThAkdk'].ToString().Trim()}};$rd.Close()
 }finally{$cn.Close()}
 [pscustomobject]@{students=@($items);limited=($items.Count -eq 100)}
}
function Get-BackupPeriodLookupResult {
 $periodRows=@();$cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
 try{
  $cmd=$cn.CreateCommand();$cmd.CommandTimeout=300
  $cmd.CommandText=";WITH A AS(SELECT nim1,LTRIM(RTRIM(th_akdk)) th_akdk FROM dbo.treg_backup UNION SELECT nim1,LTRIM(RTRIM(th_akdk)) FROM dbo.tkrs06_backup UNION SELECT nim1,LTRIM(RTRIM(th_akdk)) FROM dbo.t_absensi14_backup) SELECT th_akdk,COUNT(DISTINCT nim1) StudentCount FROM A WHERE th_akdk LIKE '[0-9][0-9][0-9][0-9][0-9]' GROUP BY th_akdk ORDER BY th_akdk DESC"
  $rd=$cmd.ExecuteReader();while($rd.Read()){$periodRows+=[pscustomobject]@{thAkdk=$rd['th_akdk'].ToString().Trim();studentCount=[int]$rd['StudentCount']}};$rd.Close()
  }finally{$cn.Close()}
 $periods=@($periodRows|ForEach-Object{[pscustomobject]@{thAkdk=$_.thAkdk;backupMhs=[int]$_.studentCount;eligibleMhs=[int]$_.studentCount}})
 [pscustomobject]@{periods=$periods}
}
function Process-BackupLookups {
 for($i=0;$i -lt 5;$i++){
  $lookup=Invoke-AgentApi 'lookupclaim' @{databaseReady=$true;message='Memeriksa permintaan pencarian backup'}
  if(-not [bool]$lookup.hasLookup){break}
  try{
   $result=if(([string]$lookup.queryType).ToUpperInvariant() -eq 'PERIODS'){Get-BackupPeriodLookupResult}else{Get-BackupSearchResult ([string]$lookup.searchKeyword) ([string]$lookup.filterYear)}
   [void](Invoke-AgentApi 'lookupcomplete' @{databaseReady=$true;message='Lookup backup selesai';lookupId=[string]$lookup.lookupId;success=$true;result=$result})
  }catch{
   $reason=[string]$_.Exception.Message
   try{[void](Invoke-AgentApi 'lookupcomplete' @{databaseReady=$true;message='Lookup backup gagal';lookupId=[string]$lookup.lookupId;success=$false;errorMessage=$reason})}catch{}
   Write-AgentLog ('Lookup '+[string]$lookup.lookupId+' gagal: '+$reason)
  }
 }
}
function Update-JobProgress($claim,[string]$message,[int]$currentBatch,[int]$totalStudents) {
 $progress=Invoke-AgentApi 'jobprogress' @{databaseReady=$true;message=$message;jobId=[string]$claim.jobId;currentBatchStudents=$currentBatch;totalStudents=$totalStudents}
 if([bool]$progress.cancelled){Write-AgentLog ('Job '+$claim.jobId+' sudah dibatalkan pengguna; proses dihentikan dengan aman.');return $false}
 return $true
}
function Process-ExportJob($claim,$database) {
 if(-not (Update-JobProgress $claim 'Menyiapkan ekspor database backup' 0 0)){return}
 $outputDirectory=if([string]::IsNullOrWhiteSpace([string]$config.ExportDirectory)){Join-Path $PSScriptRoot 'Exports'}else{[string]$config.ExportDirectory}
 $outputDirectory=[IO.Path]::GetFullPath($outputDirectory)
 if($outputDirectory.TrimEnd('\') -eq [IO.Path]::GetPathRoot($outputDirectory).TrimEnd('\')){throw 'ExportDirectory tidak boleh berupa root drive.'}
 [IO.Directory]::CreateDirectory($outputDirectory)|Out-Null
 $databaseName=Get-BackupDatabaseName
 $safeDatabaseName=($databaseName -replace '[^0-9A-Za-z_-]','_')
  $timestamp=(Get-Date).ToString("yyyyMMdd_HHmmss")
  $fileName=$safeDatabaseName+'_export_'+$timestamp+'.bak'
  $backupPath=Join-Path $outputDirectory $fileName
  if(Test-Path -LiteralPath $backupPath){
   $fileName=$safeDatabaseName+'_export_'+$timestamp+'_'+([string]$claim.jobId).Substring(0,8)+'.bak'
   $backupPath=Join-Path $outputDirectory $fileName
  }
 $cn=[System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString));$cn.Open()
 try{
  $cmd=$cn.CreateCommand();$cmd.CommandTimeout=0
  $cmd.CommandText='BACKUP DATABASE '+(Quote-Id $databaseName)+' TO DISK=@path WITH COPY_ONLY,INIT,CHECKSUM,NAME=@name,STATS=10;'
  $cmd.Parameters.Add('@path',[System.Data.SqlDbType]::NVarChar,4000).Value=$backupPath
  $cmd.Parameters.Add('@name',[System.Data.SqlDbType]::NVarChar,128).Value=('Ekspor manual '+$databaseName+' '+(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  [void]$cmd.ExecuteNonQuery()
  if(-not (Update-JobProgress $claim 'Memverifikasi file ekspor' 0 0)){return}
  $verify=$cn.CreateCommand();$verify.CommandTimeout=0;$verify.CommandText='RESTORE VERIFYONLY FROM DISK=@path WITH CHECKSUM;';$verify.Parameters.Add('@path',[System.Data.SqlDbType]::NVarChar,4000).Value=$backupPath;[void]$verify.ExecuteNonQuery()
 }catch{
  if(Test-Path -LiteralPath $backupPath){try{[IO.File]::Delete($backupPath)}catch{}}
  throw
 }finally{$cn.Close()}
 $file=[IO.FileInfo]::new($backupPath)
 if(-not $file.Exists -or $file.Length -le 0){throw 'File ekspor tidak terbentuk.'}
 $confirm=Invoke-AgentApi 'exportconfirm' @{databaseReady=$database.Ready;message='Ekspor database selesai';jobId=[string]$claim.jobId;fileName=$file.Name;sizeBytes=$file.Length}
 Write-AgentLog ('Ekspor job '+$claim.jobId+' selesai: '+$backupPath+' | '+$file.Length+' bytes | RESTORE VERIFYONLY berhasil')
}
function Get-LocalPeriodsMatchingScope([string]$ScopeText) {
 $allLocal = [Collections.Generic.List[string]]::new()
 $cn = [System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString))
 $cn.Open()
 try {
  foreach ($ta in (Get-BackupPeriodsList $cn '')) {
   [void]$allLocal.Add($ta)
  }
 } finally { $cn.Close() }
 $s = ([string]$ScopeText).Trim().ToUpperInvariant()
 if ([string]::IsNullOrWhiteSpace($s)) { return ,$allLocal.ToArray() }
 $matched = [Collections.Generic.List[string]]::new()
 if ($s.StartsWith('SINGLE:')) {
  $targetTa = $s.Substring(7).Trim()
  if ($targetTa -match '^\d{5}$') { [void]$matched.Add($targetTa) }
 } elseif ($s.StartsWith('UP_TO:')) {
  $endTa = $s.Substring(6).Trim()
  foreach ($ta in $allLocal) { if ($ta -le $endTa) { [void]$matched.Add($ta) } }
 } elseif ($s.StartsWith('RANGE:')) {
  $parts = $s.Substring(6).Split('-')
  if ($parts.Length -eq 2) {
   $startTa = $parts[0].Trim(); $endTa = $parts[1].Trim()
   foreach ($ta in $allLocal) { if ($ta -ge $startTa -and $ta -le $endTa) { [void]$matched.Add($ta) } }
  }
 } elseif ($s.StartsWith('LIST:')) {
  foreach ($rawTa in $s.Substring(5).Split(',')) {
   $cleanTa = $rawTa.Trim()
   if ($cleanTa -match '^\d{5}$' -and -not $matched.Contains($cleanTa)) { [void]$matched.Add($cleanTa) }
  }
 }
 return ,$matched.ToArray()
}
function Get-BackupMultiPeriodBuckets([System.Data.SqlClient.SqlConnection]$Cn, [string[]]$Periods, [string[]]$TableNames, $Meta, [int]$BucketCount) {
 $buckets = [Collections.Generic.List[object]]::new()
 if ($Periods.Count -eq 0 -or $TableNames.Count -eq 0) { return ,$buckets.ToArray() }
 $setupCmd = $Cn.CreateCommand(); $setupCmd.CommandTimeout = 120
 $setupCmd.CommandText = "IF OBJECT_ID('tempdb..#DeltaLocalPeriods') IS NOT NULL DROP TABLE #DeltaLocalPeriods; CREATE TABLE #DeltaLocalPeriods (ThAkdk CHAR(5) NOT NULL PRIMARY KEY);"
 [void]$setupCmd.ExecuteNonQuery()
 $pTable = [System.Data.DataTable]::new()
 [void]$pTable.Columns.Add('ThAkdk', [string])
 foreach ($p in $Periods) { [void]$pTable.Rows.Add($p) }
 $pBulk = [System.Data.SqlClient.SqlBulkCopy]::new($Cn)
 try { $pBulk.DestinationTableName = '#DeltaLocalPeriods'; $pBulk.BatchSize = $pTable.Rows.Count; [void]$pBulk.ColumnMappings.Add('ThAkdk', 'ThAkdk'); $pBulk.WriteToServer($pTable) } finally { $pBulk.Close() }

 foreach ($tbl in $TableNames) {
  $tMeta = $Meta.$tbl
  if ($null -eq $tMeta) { continue }
  $fastExpr = if (-not [string]::IsNullOrWhiteSpace([string]$tMeta.fastChecksumExpr)) { [string]$tMeta.fastChecksumExpr } else { [string]$tMeta.canonicalExpr }
  $backupTable = $tbl + '_backup'
  $chk = $Cn.CreateCommand()
  $chk.CommandText = "SELECT CASE WHEN OBJECT_ID(@tbl,'U') IS NULL THEN 0 ELSE 1 END"
  [void]$chk.Parameters.Add('@tbl', [System.Data.SqlDbType]::NVarChar, 128); $chk.Parameters['@tbl'].Value = "dbo.$backupTable"
  if ([int]$chk.ExecuteScalar() -eq 0) { continue }

  if ($tbl -eq 'tbio01') {
   $sql = @"
IF OBJECT_ID('tempdb..#DeltaLocalPeriodNims') IS NOT NULL DROP TABLE #DeltaLocalPeriodNims;
CREATE TABLE #DeltaLocalPeriodNims (ThAkdk CHAR(5) NOT NULL, nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, nim1));
INSERT #DeltaLocalPeriodNims(ThAkdk, nim1)
SELECT DISTINCT p.ThAkdk, r.nim1 FROM dbo.treg_backup r JOIN #DeltaLocalPeriods p ON p.ThAkdk = r.th_akdk
UNION
SELECT DISTINCT p.ThAkdk, k.nim1 FROM dbo.tkrs06_backup k JOIN #DeltaLocalPeriods p ON p.ThAkdk = k.th_akdk
UNION
SELECT DISTINCT p.ThAkdk, a.nim1 FROM dbo.t_absensi14_backup a JOIN #DeltaLocalPeriods p ON p.ThAkdk = a.th_akdk;

;WITH FastRows AS (
 SELECT pn.ThAkdk,
  CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
  BINARY_CHECKSUM($fastExpr) AS Bc,
  CHECKSUM($fastExpr) AS Cs
 FROM #DeltaLocalPeriodNims pn
 JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
)
SELECT ThAkdk, BucketId, COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
GROUP BY ThAkdk, BucketId;
"@
  } else {
   $sql = @"
;WITH FastRows AS (
 SELECT p.ThAkdk,
  CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
  BINARY_CHECKSUM($fastExpr) AS Bc,
  CHECKSUM($fastExpr) AS Cs
 FROM dbo.[$backupTable] src
 JOIN #DeltaLocalPeriods p ON p.ThAkdk = src.th_akdk
)
SELECT ThAkdk, BucketId, COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
GROUP BY ThAkdk, BucketId;
"@
  }
  $cmd = $Cn.CreateCommand(); $cmd.CommandTimeout = 900; $cmd.CommandText = $sql
  [void]$cmd.Parameters.Add('@bc', [System.Data.SqlDbType]::Int); $cmd.Parameters['@bc'].Value = $BucketCount
  $rd = $cmd.ExecuteReader()
  try {
   while ($rd.Read()) {
    [void]$buckets.Add([pscustomobject]@{
     thAkdk     = ([string]$rd['ThAkdk']).Trim()
     tableName  = $tbl
     bucketId   = [int]$rd['BucketId']
     rowCount   = [int64]$rd['RowCnt']
     digestHash = [string]$rd['DigestHash']
    })
   }
  } finally { $rd.Close() }
 }
 return ,$buckets.ToArray()
}
function Get-BackupBucketNimDigests([System.Data.SqlClient.SqlConnection]$Cn, [string]$TableName, $TargetPairs, [string]$FastChecksumExpr, [int]$BucketCount) {
 $rows = [Collections.Generic.List[object]]::new()
 if ($null -eq $TargetPairs -or @($TargetPairs).Count -eq 0) { return ,$rows.ToArray() }
 $backupTable = $TableName + '_backup'
 $chk = $Cn.CreateCommand()
 $chk.CommandText = "SELECT CASE WHEN OBJECT_ID(@tbl,'U') IS NULL THEN 0 ELSE 1 END"
 [void]$chk.Parameters.Add('@tbl', [System.Data.SqlDbType]::NVarChar, 128); $chk.Parameters['@tbl'].Value = "dbo.$backupTable"
 if ([int]$chk.ExecuteScalar() -eq 0) { return ,$rows.ToArray() }

 $setupCmd = $Cn.CreateCommand(); $setupCmd.CommandTimeout = 120
 $setupCmd.CommandText = "IF OBJECT_ID('tempdb..#DeltaLocalTargetBuckets') IS NOT NULL DROP TABLE #DeltaLocalTargetBuckets; CREATE TABLE #DeltaLocalTargetBuckets (ThAkdk CHAR(5) NOT NULL, BucketId INT NOT NULL, PRIMARY KEY (ThAkdk, BucketId));"
 [void]$setupCmd.ExecuteNonQuery()
 $bTable = [System.Data.DataTable]::new()
 [void]$bTable.Columns.Add('ThAkdk', [string]); [void]$bTable.Columns.Add('BucketId', [int])
 $seenPair = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
 foreach ($tp in @($TargetPairs)) {
  $key = ([string]$tp.thAkdk) + '|' + ([int]$tp.bucketId)
  if ($seenPair.Add($key)) { [void]$bTable.Rows.Add([string]$tp.thAkdk, [int]$tp.bucketId) }
 }
 $bBulk = [System.Data.SqlClient.SqlBulkCopy]::new($Cn)
 try { $bBulk.DestinationTableName = '#DeltaLocalTargetBuckets'; $bBulk.BatchSize = $bTable.Rows.Count; [void]$bBulk.ColumnMappings.Add('ThAkdk', 'ThAkdk'); [void]$bBulk.ColumnMappings.Add('BucketId', 'BucketId'); $bBulk.WriteToServer($bTable) } finally { $bBulk.Close() }

 if ($TableName -eq 'tbio01') {
  $sql = @"
IF OBJECT_ID('tempdb..#DeltaDistinctTa') IS NOT NULL DROP TABLE #DeltaDistinctTa;
SELECT DISTINCT ThAkdk INTO #DeltaDistinctTa FROM #DeltaLocalTargetBuckets;
IF OBJECT_ID('tempdb..#DeltaLocalBucketNims') IS NOT NULL DROP TABLE #DeltaLocalBucketNims;
CREATE TABLE #DeltaLocalBucketNims (ThAkdk CHAR(5) NOT NULL, nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, nim1));
INSERT #DeltaLocalBucketNims(ThAkdk, nim1)
SELECT DISTINCT p.ThAkdk, r.nim1 FROM dbo.treg_backup r JOIN #DeltaDistinctTa p ON p.ThAkdk = r.th_akdk
UNION
SELECT DISTINCT p.ThAkdk, k.nim1 FROM dbo.tkrs06_backup k JOIN #DeltaDistinctTa p ON p.ThAkdk = k.th_akdk
UNION
SELECT DISTINCT p.ThAkdk, a.nim1 FROM dbo.t_absensi14_backup a JOIN #DeltaDistinctTa p ON p.ThAkdk = a.th_akdk;

;WITH FastRows AS (
 SELECT pn.ThAkdk,
  CONVERT(CHAR(9), LTRIM(RTRIM(src.nim1))) AS Nim1,
  BINARY_CHECKSUM($FastChecksumExpr) AS Bc,
  CHECKSUM($FastChecksumExpr) AS Cs
 FROM #DeltaLocalBucketNims pn
 JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
 JOIN #DeltaLocalTargetBuckets tb ON tb.ThAkdk = pn.ThAkdk
  AND tb.BucketId = CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc)
)
SELECT ThAkdk, RTRIM(Nim1) AS Nim1, COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
GROUP BY ThAkdk, Nim1;
"@
 } else {
  $sql = @"
;WITH FastRows AS (
 SELECT tb.ThAkdk,
  CONVERT(CHAR(9), LTRIM(RTRIM(src.nim1))) AS Nim1,
  BINARY_CHECKSUM($FastChecksumExpr) AS Bc,
  CHECKSUM($FastChecksumExpr) AS Cs
 FROM dbo.[$backupTable] src
 JOIN #DeltaLocalTargetBuckets tb ON tb.ThAkdk = src.th_akdk
  AND tb.BucketId = CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc)
)
SELECT ThAkdk, RTRIM(Nim1) AS Nim1, COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
GROUP BY ThAkdk, Nim1;
"@
 }
 $cmd = $Cn.CreateCommand(); $cmd.CommandTimeout = 600; $cmd.CommandText = $sql
 [void]$cmd.Parameters.Add('@bc', [System.Data.SqlDbType]::Int); $cmd.Parameters['@bc'].Value = $BucketCount
 $rd = $cmd.ExecuteReader()
 try {
  while ($rd.Read()) {
   [void]$rows.Add([pscustomobject]@{
    thAkdk     = ([string]$rd['ThAkdk']).Trim()
    nim1       = ([string]$rd['Nim1']).Trim()
    rowCount   = [int64]$rd['RowCnt']
    digestHash = [string]$rd['DigestHash']
   })
  }
 } finally { $rd.Close() }
 return ,$rows.ToArray()
}
function Remove-BackupExtraPeriodNims([System.Data.SqlClient.SqlConnection]$Cn, $ExtraItemsByTable) {
 if ($null -eq $ExtraItemsByTable -or $ExtraItemsByTable.Count -eq 0) { return 0 }
 $deletedTotal = 0
 $tx = $Cn.BeginTransaction()
 try {
  foreach ($tbl in $ExtraItemsByTable.Keys) {
   if ($tbl -notin @('treg', 'tkrs06', 't_absensi14')) { continue }
   $items = @($ExtraItemsByTable[$tbl])
   if ($items.Count -eq 0) { continue }
   $backupTable = $tbl + '_backup'
   $setup = $Cn.CreateCommand(); $setup.Transaction = $tx; $setup.CommandTimeout = 120
   $setup.CommandText = "IF OBJECT_ID('tempdb..#DeltaExtraDelete') IS NOT NULL DROP TABLE #DeltaExtraDelete; CREATE TABLE #DeltaExtraDelete (ThAkdk CHAR(5) NOT NULL, Nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, Nim1));"
   [void]$setup.ExecuteNonQuery()
   $dt = [System.Data.DataTable]::new()
   [void]$dt.Columns.Add('ThAkdk', [string]); [void]$dt.Columns.Add('Nim1', [string])
   $seenDel = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
   foreach ($it in $items) {
    $k = $it.thAkdk + '|' + $it.nim1
    if ($seenDel.Add($k)) { [void]$dt.Rows.Add($it.thAkdk, $it.nim1) }
   }
   $bulk = [System.Data.SqlClient.SqlBulkCopy]::new($Cn, [System.Data.SqlClient.SqlBulkCopyOptions]::TableLock, $tx)
   try { $bulk.DestinationTableName = '#DeltaExtraDelete'; $bulk.BatchSize = $dt.Rows.Count; [void]$bulk.ColumnMappings.Add('ThAkdk', 'ThAkdk'); [void]$bulk.ColumnMappings.Add('Nim1', 'Nim1'); $bulk.WriteToServer($dt) } finally { $bulk.Close() }
   $del = $Cn.CreateCommand(); $del.Transaction = $tx; $del.CommandTimeout = 600
   $del.CommandText = "DELETE target FROM dbo.$(Quote-Id $backupTable) target JOIN #DeltaExtraDelete ex ON ex.ThAkdk = target.th_akdk AND ex.Nim1 = target.nim1;"
   $deletedTotal += [int]$del.ExecuteNonQuery()
  }
  $tx.Commit()
  return $deletedTotal
 } catch {
  try { $tx.Rollback() } catch {}
  throw
 }
}
function Invoke-BackupDeltaPlan($claim, $database) {
 if (-not [string]::IsNullOrWhiteSpace([string]$claim.studentNim) -or $database.BioRows -le 0) { return $null }
 try {
  $scopeInfo = Invoke-AgentApi 'backupdeltascope' @{ databaseReady = $database.Ready; message = 'Mempersiapkan Delta Sync'; jobId = [string]$claim.jobId } 120
  if (-not [bool]$scopeInfo.deltaSupported) { return $null }
  $periodSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($p in @($scopeInfo.periods)) { if (-not [string]::IsNullOrWhiteSpace([string]$p)) { [void]$periodSet.Add(([string]$p).Trim()) } }
  foreach ($p in (Get-LocalPeriodsMatchingScope ([string]$scopeInfo.backupScope))) { if (-not [string]::IsNullOrWhiteSpace([string]$p)) { [void]$periodSet.Add(([string]$p).Trim()) } }
  if ($periodSet.Count -eq 0) { return $null }
  $allPeriods = @($periodSet | Sort-Object -Descending)
  $tableNames = @($scopeInfo.selectedTables | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Where-Object { $_ -ne '' })
  $bucketCount = if ($scopeInfo.bucketCount) { [int]$scopeInfo.bucketCount } else { 128 }
  $meta = $scopeInfo.meta

  if (-not (Update-JobProgress $claim 'Delta Sync: membandingkan ringkasan bucket backup vs aktif' 0 0)) { return [pscustomobject]@{ status = 'CANCELLED' } }
  $cn = [System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString))
  $cn.Open()
  try {
   $localBuckets = Get-BackupMultiPeriodBuckets $cn $allPeriods $tableNames $meta $bucketCount
   $backupRowsByPeriod = @{}
   $backupLiveBucketByPeriod = @{}
   foreach ($p in $allPeriods) { $backupRowsByPeriod[$p] = 0L }
   foreach ($b in $localBuckets) { $backupRowsByPeriod[$b.thAkdk] = [int64]$backupRowsByPeriod[$b.thAkdk] + [int64]$b.rowCount }

   $bktResult = Invoke-AgentApi 'backupdeltabuckets' @{ databaseReady = $database.Ready; message = 'Delta Sync bucket'; jobId = [string]$claim.jobId; bucketCount = $bucketCount; periods = @($allPeriods); buckets = @($localBuckets) } 600
   $mismatched = @($bktResult.mismatched)
   if ($mismatched.Count -eq 0) {
    $applyEmpty = Invoke-AgentApi 'backupapplydelta' @{ databaseReady = $database.Ready; jobId = [string]$claim.jobId; keepNims = @(); fullPeriods = @(); triggerVerify = $false } 300
    Write-AgentLog ('Delta Sync job ' + $claim.jobId + ': seluruh ' + $applyEmpty.skippedStudents + ' mahasiswa sudah identik.')
    return $applyEmpty
   }

   $mismatchBucketsByPeriod = @{}
   $liveBucketsByPeriod = @{}
   foreach ($p in $allPeriods) { $mismatchBucketsByPeriod[$p] = 0; $liveBucketsByPeriod[$p] = 0 }
   foreach ($m in $mismatched) {
    $mTa = [string]$m.thAkdk
    if (-not $mismatchBucketsByPeriod.ContainsKey($mTa)) { $mismatchBucketsByPeriod[$mTa] = 0 }
    $mismatchBucketsByPeriod[$mTa] += 1
   }
   $fullPeriods = [Collections.Generic.List[string]]::new()
   $fullPeriodSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
   foreach ($p in $allPeriods) {
    $bRows = [int64]$backupRowsByPeriod[$p]
    $totalPossibleBuckets = [Math]::Max(1, $bucketCount * $tableNames.Count)
    if ($bRows -eq 0 -or $mismatchBucketsByPeriod[$p] -gt [int]([Math]::Floor($totalPossibleBuckets * 0.80))) {
     [void]$fullPeriods.Add($p)
     [void]$fullPeriodSet.Add($p)
    }
   }

   $deltaByTable = @{}
   foreach ($m in $mismatched) {
    $mTa = [string]$m.thAkdk
    if ($fullPeriodSet.Contains($mTa)) { continue }
    $mTbl = ([string]$m.tableName).Trim().ToLowerInvariant()
    if (-not $deltaByTable.ContainsKey($mTbl)) { $deltaByTable[$mTbl] = [Collections.Generic.List[object]]::new() }
    [void]$deltaByTable[$mTbl].Add([pscustomobject]@{ thAkdk = $mTa; bucketId = [int]$m.bucketId })
   }

   $keepNimSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
   $extraByTable = @{}
   $deltaChunkSize = 32
   foreach ($tbl in $deltaByTable.Keys) {
    $tMeta = $meta.$tbl
    if ($null -eq $tMeta) { continue }
    $fastExpr = if (-not [string]::IsNullOrWhiteSpace([string]$tMeta.fastChecksumExpr)) { [string]$tMeta.fastChecksumExpr } else { [string]$tMeta.canonicalExpr }
    $pairs = @($deltaByTable[$tbl])
    for ($idx = 0; $idx -lt $pairs.Count; $idx += $deltaChunkSize) {
     $endIdx = [Math]::Min($pairs.Count - 1, $idx + $deltaChunkSize - 1)
     $chunkPairs = @($pairs[$idx..$endIdx])
     $localNimDigests = Get-BackupBucketNimDigests $cn $tbl $chunkPairs $fastExpr $bucketCount
     $nimResp = Invoke-AgentApi 'backupdeltanims' @{ databaseReady = $database.Ready; jobId = [string]$claim.jobId; bucketCount = $bucketCount; tableName = $tbl; targetBuckets = @($chunkPairs); backupNims = @($localNimDigests) } 600
     foreach ($dRow in @($nimResp.diffRows)) {
      $dNim = ([string]$dRow.nim1).Trim()
      $dAct = ([string]$dRow.actionType).Trim().ToUpperInvariant()
      $dTa = ([string]$dRow.thAkdk).Trim()
      if ($dAct -eq 'DELETE_EXTRA') {
       if ($tbl -in @('treg', 'tkrs06', 't_absensi14') -and $dNim.Length -eq 9) {
        if (-not $extraByTable.ContainsKey($tbl)) { $extraByTable[$tbl] = [Collections.Generic.List[object]]::new() }
        [void]$extraByTable[$tbl].Add([pscustomobject]@{ thAkdk = $dTa; nim1 = $dNim })
       }
      } elseif ($dNim.Length -eq 9) {
       [void]$keepNimSet.Add($dNim)
      }
     }
    }
   }

   $deletedExtraCount = Remove-BackupExtraPeriodNims $cn $extraByTable
   if ($deletedExtraCount -gt 0) {
    Write-AgentLog ('Delta Sync job ' + $claim.jobId + ': menghapus ' + $deletedExtraCount + ' baris ekstra di database backup.')
   }
   $keepNimsArr = @($keepNimSet)
   $applyRes = Invoke-AgentApi 'backupapplydelta' @{ databaseReady = $database.Ready; jobId = [string]$claim.jobId; keepNims = @($keepNimsArr); fullPeriods = @($fullPeriods); triggerVerify = ($deletedExtraCount -gt 0) } 300
   Write-AgentLog ('Delta Sync job ' + $claim.jobId + ': ' + $applyRes.pendingStudents + ' mahasiswa selisih akan disalin, ' + $applyRes.skippedStudents + ' mahasiswa identik dilewati.')
   return $applyRes
  } finally {
   $cn.Close()
  }
 } catch {
  Write-AgentLog ('Peringatan Delta Sync dilewati (lanjut sinkronisasi penuh): ' + $_.Exception.Message)
  return $null
 }
}
function Process-BackupJobs($schema,$database) {
 $claim=Invoke-AgentApi 'claim' @{databaseReady=$database.Ready;message=$database.Message};if(-not $claim.hasJob){return}
 try{
  if([string]$claim.operationType -eq 'EXPORT'){Process-ExportJob $claim $database;return}
  if([string]$claim.operationType -eq 'RESTORE'){
   Process-RestoreJob $claim $database
   try{[void](Invoke-AgentApi 'inventory' @{databaseReady=$database.Ready;message='Memperbarui inventaris setelah pemulihan';periods=(Get-PeriodInventory)});Write-AgentLog ('Inventaris backup berhasil disinkronkan setelah pemulihan '+$claim.jobId)}catch{Write-AgentLog ('Peringatan: gagal sinkronisasi inventaris setelah pemulihan: '+$_.Exception.Message)}
   return
  }
  if([string]$claim.operationType -ne 'BACKUP'){throw ('Operasi tidak didukung: '+[string]$claim.operationType)}
  if($null -eq $schema){$schema=Get-BackupSchema}
  $baseline=$null
  try{$baseline=Invoke-AgentApi 'backupmetrics' @{databaseReady=$database.Ready;message='Mengambil baseline sebelum backup';phase='baseline';jobId=[string]$claim.jobId}}catch{Write-AgentLog ('Peringatan: baseline job '+$claim.jobId+' tidak tercatat: '+$_.Exception.Message)}
  $deltaResult = Invoke-BackupDeltaPlan $claim $database
  if ($null -ne $deltaResult -and [string]$deltaResult.status -eq 'CANCELLED') { return }
  if ($null -ne $deltaResult -and [string]$deltaResult.status -eq 'SUCCESS' -and [int]$deltaResult.pendingStudents -eq 0) {
   try{[void](Invoke-AgentApi 'inventory' @{databaseReady=$database.Ready;message='Memperbarui inventaris setelah Delta Sync';periods=(Get-PeriodInventory)});Write-AgentLog ('Inventaris backup berhasil disinkronkan setelah Delta Sync '+$claim.jobId)}catch{Write-AgentLog ('Peringatan: gagal sinkronisasi inventaris setelah Delta Sync: '+$_.Exception.Message)}
   if($null -ne $baseline){
    try{
     $after=Test-BackupDatabase
     [void](Invoke-AgentApi 'backupmetrics' @{databaseReady=$after.Ready;message='Menyimpan perbandingan sebelum dan sesudah backup';phase='complete';jobId=[string]$claim.jobId;liveBioBefore=[int64]$baseline.bioRows;liveRegBefore=[int64]$baseline.regRows;liveKrsBefore=[int64]$baseline.krsRows;liveAbsBefore=[int64]$baseline.absRows;liveSizeBefore=[double]$baseline.sizeMb;arcBioBefore=[int64]$database.BioRows;arcRegBefore=[int64]$database.RegRows;arcKrsBefore=[int64]$database.KrsRows;arcAbsBefore=[int64]$database.AbsRows;arcSizeBefore=[double]$database.SizeMb;arcBioAfter=[int64]$after.BioRows;arcRegAfter=[int64]$after.RegRows;arcKrsAfter=[int64]$after.KrsRows;arcAbsAfter=[int64]$after.AbsRows;arcSizeAfter=[double]$after.SizeMb})
    }catch{Write-AgentLog ('Peringatan: snapshot job '+$claim.jobId+' tidak tersimpan: '+$_.Exception.Message)}
   }
   return
  }
  $confirm=$null
  do{
   $batch=Invoke-AgentApi 'backupbatch' @{databaseReady=$database.Ready;message='Proses Backup';jobId=[string]$claim.jobId;batchSize=$script:BackupBatchSize} 300
   if(@($batch.nims).Count -eq 0){break}
   if(-not (Update-JobProgress $claim 'Proses Backup' @($batch.nims).Count 0)){return}
   Save-BackupBatch $batch $schema
   if(-not (Update-JobProgress $claim 'Proses Backup' @($batch.nims).Count 0)){return}
   $confirm=Invoke-AgentApi 'backupconfirm' @{databaseReady=$database.Ready;message='Proses Backup';jobId=[string]$claim.jobId;nims=@($batch.nims)} 300
   Write-AgentLog ('Backup job '+$claim.jobId+': '+$confirm.status+'; tersalin '+$confirm.copiedStudents+' mahasiswa.')
  }while([int]$confirm.pendingStudents -gt 0)
  if($null -ne $confirm -and [string]$confirm.status -eq 'SUCCESS'){
   try{[void](Invoke-AgentApi 'inventory' @{databaseReady=$database.Ready;message='Memperbarui inventaris setelah backup';periods=(Get-PeriodInventory)});Write-AgentLog ('Inventaris backup berhasil disinkronkan setelah job '+$claim.jobId)}catch{Write-AgentLog ('Peringatan: gagal sinkronisasi inventaris setelah backup: '+$_.Exception.Message)}
   if($null -ne $baseline){
    try{
     $after=Test-BackupDatabase
     [void](Invoke-AgentApi 'backupmetrics' @{databaseReady=$after.Ready;message='Menyimpan perbandingan sebelum dan sesudah backup';phase='complete';jobId=[string]$claim.jobId;liveBioBefore=[int64]$baseline.bioRows;liveRegBefore=[int64]$baseline.regRows;liveKrsBefore=[int64]$baseline.krsRows;liveAbsBefore=[int64]$baseline.absRows;liveSizeBefore=[double]$baseline.sizeMb;arcBioBefore=[int64]$database.BioRows;arcRegBefore=[int64]$database.RegRows;arcKrsBefore=[int64]$database.KrsRows;arcAbsBefore=[int64]$database.AbsRows;arcSizeBefore=[double]$database.SizeMb;arcBioAfter=[int64]$after.BioRows;arcRegAfter=[int64]$after.RegRows;arcKrsAfter=[int64]$after.KrsRows;arcAbsAfter=[int64]$after.AbsRows;arcSizeAfter=[double]$after.SizeMb})
    }catch{Write-AgentLog ('Peringatan: snapshot job '+$claim.jobId+' tidak tersimpan: '+$_.Exception.Message)}
   }
  }
 }catch{
  $reason=[string]$_.Exception.Message
  try{$failed=Invoke-AgentApi 'jobfail' @{databaseReady=$database.Ready;message='Job dihentikan oleh agent';jobId=[string]$claim.jobId;errorMessage=$reason};Write-AgentLog ('Job '+$claim.jobId+' ditandai '+$failed.status+': '+$reason)}catch{Write-AgentLog ('Pelaporan gagal untuk job '+$claim.jobId+' juga gagal: '+$_.Exception.Message)}
  throw $reason
 }
}
function Get-BackupPeriodsList([System.Data.SqlClient.SqlConnection]$Cn, [string]$SingleTa) {
 if (-not [string]::IsNullOrWhiteSpace($SingleTa)) {
  return @($SingleTa.Trim())
 }
 $sql = @"
SELECT DISTINCT ThAkdk FROM (
 SELECT LTRIM(RTRIM(th_akdk)) AS ThAkdk FROM dbo.treg_backup WHERE OBJECT_ID('dbo.treg_backup','U') IS NOT NULL
 UNION
 SELECT LTRIM(RTRIM(th_akdk)) AS ThAkdk FROM dbo.tkrs06_backup WHERE OBJECT_ID('dbo.tkrs06_backup','U') IS NOT NULL
 UNION
 SELECT LTRIM(RTRIM(th_akdk)) AS ThAkdk FROM dbo.t_absensi14_backup WHERE OBJECT_ID('dbo.t_absensi14_backup','U') IS NOT NULL
) x
WHERE ThAkdk LIKE '[0-9][0-9][0-9][0-9][0-9]'
ORDER BY ThAkdk DESC;
"@
 $list = [Collections.Generic.List[string]]::new()
 $cmd = $Cn.CreateCommand()
 $cmd.CommandTimeout = 900
 $cmd.CommandText = $sql
 $rd = $cmd.ExecuteReader()
 try {
  while ($rd.Read()) { [void]$list.Add([string]$rd['ThAkdk']) }
 } finally { $rd.Close() }
 return ,$list.ToArray()
}
function Get-BackupMultiPeriodDigests([System.Data.SqlClient.SqlConnection]$Cn, [string[]]$ChunkPeriods, $Meta) {
 $digests = [Collections.Generic.List[object]]::new()
 if ($null -eq $ChunkPeriods -or $ChunkPeriods.Count -eq 0) { return ,$digests.ToArray() }
 $setupCmd = $Cn.CreateCommand(); $setupCmd.CommandTimeout = 120
 $setupCmd.CommandText = "IF OBJECT_ID('tempdb..#TargetL1Periods') IS NOT NULL DROP TABLE #TargetL1Periods; CREATE TABLE #TargetL1Periods (ThAkdk CHAR(5) NOT NULL PRIMARY KEY);"
 [void]$setupCmd.ExecuteNonQuery()
 $pTable = [System.Data.DataTable]::new()
 [void]$pTable.Columns.Add('ThAkdk', [string])
 foreach ($p in $ChunkPeriods) { [void]$pTable.Rows.Add($p) }
 $pBulk = [System.Data.SqlClient.SqlBulkCopy]::new($Cn)
 try { $pBulk.DestinationTableName = '#TargetL1Periods'; $pBulk.BatchSize = $pTable.Rows.Count; [void]$pBulk.ColumnMappings.Add('ThAkdk', 'ThAkdk'); $pBulk.WriteToServer($pTable) } finally { $pBulk.Close() }

 $emptyDigest = 'd77147e7dc24992c252304a2dd7c3711df4613f9f6875760b0b6a29300d4a37e'
 foreach ($tbl in @('tbio01', 'treg', 'tkrs06', 't_absensi14')) {
  $tMeta = $Meta.$tbl
  if ($null -eq $tMeta) { continue }
  $fastColExpr = if (-not [string]::IsNullOrWhiteSpace([string]$tMeta.fastChecksumExpr)) { [string]$tMeta.fastChecksumExpr } else { [string]$tMeta.canonicalExpr }
  $backupTable = $tbl + '_backup'
  $chk = $Cn.CreateCommand()
  $chk.CommandText = "SELECT CASE WHEN OBJECT_ID(@tbl,'U') IS NULL THEN 0 ELSE 1 END"
  [void]$chk.Parameters.Add('@tbl', [System.Data.SqlDbType]::NVarChar, 128); $chk.Parameters['@tbl'].Value = "dbo.$backupTable"
  if ([int]$chk.ExecuteScalar() -eq 0) {
   foreach ($ta in $ChunkPeriods) {
    [void]$digests.Add([pscustomobject]@{ thAkdk = $ta; tableName = $tbl; rowCount = 0L; digestHash = $emptyDigest })
   }
   continue
  }
  if ($tbl -eq 'tbio01') {
   $sql = @"
IF OBJECT_ID('tempdb..#PeriodNimsL1') IS NOT NULL DROP TABLE #PeriodNimsL1;
CREATE TABLE #PeriodNimsL1 (ThAkdk CHAR(5) NOT NULL, nim1 CHAR(9) NOT NULL, PRIMARY KEY (ThAkdk, nim1));
INSERT #PeriodNimsL1(ThAkdk, nim1)
SELECT DISTINCT p.ThAkdk, r.nim1 FROM dbo.treg_backup r JOIN #TargetL1Periods p ON p.ThAkdk = r.th_akdk
UNION
SELECT DISTINCT p.ThAkdk, k.nim1 FROM dbo.tkrs06_backup k JOIN #TargetL1Periods p ON p.ThAkdk = k.th_akdk
UNION
SELECT DISTINCT p.ThAkdk, a.nim1 FROM dbo.t_absensi14_backup a JOIN #TargetL1Periods p ON p.ThAkdk = a.th_akdk;

;WITH FastRows AS (
 SELECT pn.ThAkdk,
  BINARY_CHECKSUM($fastColExpr) AS Bc,
  CHECKSUM($fastColExpr) AS Cs
 FROM #PeriodNimsL1 pn
 JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
)
SELECT p.ThAkdk,
 COUNT_BIG(f.Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(f.Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Cs)), 0))
 )), 2)) AS DigestHash
FROM #TargetL1Periods p
LEFT JOIN FastRows f ON f.ThAkdk = p.ThAkdk
GROUP BY p.ThAkdk;
"@
  } else {
   $sql = @"
;WITH FastRows AS (
 SELECT p.ThAkdk,
  BINARY_CHECKSUM($fastColExpr) AS Bc,
  CHECKSUM($fastColExpr) AS Cs
 FROM dbo.[$backupTable] src
 JOIN #TargetL1Periods p ON p.ThAkdk = src.th_akdk
)
SELECT p.ThAkdk,
 COUNT_BIG(f.Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(f.Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(f.Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, f.Cs)), 0))
 )), 2)) AS DigestHash
FROM #TargetL1Periods p
LEFT JOIN FastRows f ON f.ThAkdk = p.ThAkdk
GROUP BY p.ThAkdk;
"@
  }
  $cmd = $Cn.CreateCommand(); $cmd.CommandTimeout = 900; $cmd.CommandText = $sql
  $rd = $cmd.ExecuteReader()
  try {
   while ($rd.Read()) {
    [void]$digests.Add([pscustomobject]@{
     thAkdk     = ([string]$rd['ThAkdk']).Trim()
     tableName  = $tbl
     rowCount   = [int64]$rd['RowCnt']
     digestHash = [string]$rd['DigestHash']
    })
   }
  } finally { $rd.Close() }
 }
 return ,$digests.ToArray()
}
function Get-BackupPeriodDigest([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [string]$FastChecksumExpr) {
 $backupTable = $TableName + '_backup'
 $chk = $Cn.CreateCommand()
 $chk.CommandText = "SELECT CASE WHEN OBJECT_ID(@tbl,'U') IS NULL THEN 0 ELSE 1 END"
 [void]$chk.Parameters.Add('@tbl', [System.Data.SqlDbType]::NVarChar, 128)
 $chk.Parameters['@tbl'].Value = "dbo.$backupTable"
 $exists = [int]$chk.ExecuteScalar()
 if ($exists -eq 0) {
  return [pscustomobject]@{ thAkdk = $ThAkdk; tableName = $TableName; rowCount = 0L; digestHash = 'd77147e7dc24992c252304a2dd7c3711df4613f9f6875760b0b6a29300d4a37e' }
 }
 $fastAgg = @"
SELECT
 COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
"@
 if ($TableName -eq 'tbio01') {
  $sql = @"
IF OBJECT_ID('tempdb..#PeriodNimsL1') IS NOT NULL DROP TABLE #PeriodNimsL1;
CREATE TABLE #PeriodNimsL1 (nim1 CHAR(9) NOT NULL PRIMARY KEY);
INSERT #PeriodNimsL1(nim1)
SELECT DISTINCT nim1 FROM dbo.treg_backup WHERE th_akdk = @ta
UNION SELECT DISTINCT nim1 FROM dbo.tkrs06_backup WHERE th_akdk = @ta
UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14_backup WHERE th_akdk = @ta;

;WITH FastRows AS (
 SELECT BINARY_CHECKSUM($FastChecksumExpr) AS Bc,
        CHECKSUM($FastChecksumExpr) AS Cs
 FROM #PeriodNimsL1 pn
 JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
)
$fastAgg;
"@
 } else {
  $sql = @"
;WITH FastRows AS (
 SELECT BINARY_CHECKSUM($FastChecksumExpr) AS Bc,
        CHECKSUM($FastChecksumExpr) AS Cs
 FROM dbo.[$backupTable] src
 WHERE src.th_akdk = @ta
)
$fastAgg;
"@
 }
 $cmd = $Cn.CreateCommand()
 $cmd.CommandTimeout = 900
 $cmd.CommandText = $sql
 [void]$cmd.Parameters.Add('@ta', [System.Data.SqlDbType]::Char, 5)
 $cmd.Parameters['@ta'].Value = $ThAkdk
 $rd = $cmd.ExecuteReader()
 try {
  if ($rd.Read()) {
   return [pscustomobject]@{
    thAkdk     = $ThAkdk
    tableName  = $TableName
    rowCount   = [int64]$rd['RowCnt']
    digestHash = [string]$rd['DigestHash']
   }
  }
 } finally { $rd.Close() }
 return $null
}
function Get-BackupBucketDigests([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [string]$FastChecksumExpr, [int]$BucketCount) {
 $backupTable = $TableName + '_backup'
 if ($TableName -eq 'tbio01') {
  $sql = @"
IF OBJECT_ID('tempdb..#PeriodNimsL2') IS NOT NULL DROP TABLE #PeriodNimsL2;
CREATE TABLE #PeriodNimsL2 (nim1 CHAR(9) NOT NULL PRIMARY KEY);
INSERT #PeriodNimsL2(nim1)
SELECT DISTINCT nim1 FROM dbo.treg_backup WHERE th_akdk = @ta
UNION SELECT DISTINCT nim1 FROM dbo.tkrs06_backup WHERE th_akdk = @ta
UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14_backup WHERE th_akdk = @ta;

;WITH FastRows AS (
 SELECT
  CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
  BINARY_CHECKSUM($FastChecksumExpr) AS Bc,
  CHECKSUM($FastChecksumExpr) AS Cs
 FROM #PeriodNimsL2 pn
 JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
)
SELECT BucketId, COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
GROUP BY BucketId
ORDER BY BucketId;
"@
 } else {
  $sql = @"
;WITH FastRows AS (
 SELECT
  CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) AS BucketId,
  BINARY_CHECKSUM($FastChecksumExpr) AS Bc,
  CHECKSUM($FastChecksumExpr) AS Cs
 FROM dbo.[$backupTable] src
 WHERE src.th_akdk = @ta
)
SELECT BucketId, COUNT_BIG(Bc) AS RowCnt,
 LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
  CONVERT(VARCHAR(30), COUNT_BIG(Bc)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Bc), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Bc)), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(CHECKSUM_AGG(Cs), 0)), ':',
  CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, Cs)), 0))
 )), 2)) AS DigestHash
FROM FastRows
GROUP BY BucketId
ORDER BY BucketId;
"@
 }
 $cmd = $Cn.CreateCommand()
 $cmd.CommandTimeout = 900
 $cmd.CommandText = $sql
 [void]$cmd.Parameters.Add('@ta', [System.Data.SqlDbType]::Char, 5)
 $cmd.Parameters['@ta'].Value = $ThAkdk
 [void]$cmd.Parameters.Add('@bc', [System.Data.SqlDbType]::Int)
 $cmd.Parameters['@bc'].Value = $BucketCount
 $buckets = [Collections.Generic.List[object]]::new()
 $rd = $cmd.ExecuteReader()
 try {
  while ($rd.Read()) {
   [void]$buckets.Add([pscustomobject]@{
    bucketId   = [int]$rd['BucketId']
    rowCount   = [int64]$rd['RowCnt']
    digestHash = [string]$rd['DigestHash']
   })
  }
 } finally { $rd.Close() }
 return ,$buckets.ToArray()
}
function Get-BackupBucketRows([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [object]$TableMeta, [int[]]$BucketIds, [int]$BucketCount) {
 $backupTable = $TableName + '_backup'
 $canonicalExpr = [string]$TableMeta.canonicalExpr
 $keyExpr = [string]$TableMeta.keyExpr
 if ($TableName -eq 'tbio01') {
  $sql = @"
IF OBJECT_ID('tempdb..#PeriodNimsL3') IS NOT NULL DROP TABLE #PeriodNimsL3;
CREATE TABLE #PeriodNimsL3 (nim1 CHAR(9) NOT NULL PRIMARY KEY);
INSERT #PeriodNimsL3(nim1)
SELECT DISTINCT nim1 FROM dbo.treg_backup WHERE th_akdk = @ta
UNION SELECT DISTINCT nim1 FROM dbo.tkrs06_backup WHERE th_akdk = @ta
UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14_backup WHERE th_akdk = @ta;

;WITH Scoped AS (
 SELECT
  LTRIM(RTRIM(src.nim1)) AS Nim1,
  CONVERT(NVARCHAR(240), $keyExpr) AS BaseKey,
  LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', $canonicalExpr), 2)) AS RowHash
 FROM #PeriodNimsL3 pn
 JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
 WHERE CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) IN (SELECT CONVERT(INT, [value]) FROM OPENJSON(@bidsJson))
)
SELECT
 Nim1,
 LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N'#' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'' END, 250) AS RowKey,
 RowHash
FROM Scoped
ORDER BY Nim1, RowKey;
"@
 } else {
  $sql = @"
;WITH Scoped AS (
 SELECT
  LTRIM(RTRIM(src.nim1)) AS Nim1,
  CONVERT(NVARCHAR(240), $keyExpr) AS BaseKey,
  LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', $canonicalExpr), 2)) AS RowHash
 FROM dbo.[$backupTable] src
 WHERE src.th_akdk = @ta
   AND CONVERT(INT, ABS(CONVERT(BIGINT, BINARY_CHECKSUM(LTRIM(RTRIM(src.nim1))))) % @bc) IN (SELECT CONVERT(INT, [value]) FROM OPENJSON(@bidsJson))
)
SELECT
 Nim1,
 LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N'#' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'' END, 250) AS RowKey,
 RowHash
FROM Scoped
ORDER BY Nim1, RowKey;
"@
 }
 $bidsJson = '[' + (($BucketIds | ForEach-Object { [int]$_ }) -join ',') + ']'
 $cmd = $Cn.CreateCommand()
 $cmd.CommandTimeout = 900
 $cmd.CommandText = $sql
 [void]$cmd.Parameters.Add('@ta', [System.Data.SqlDbType]::Char, 5)
 $cmd.Parameters['@ta'].Value = $ThAkdk
 [void]$cmd.Parameters.Add('@bc', [System.Data.SqlDbType]::Int)
 $cmd.Parameters['@bc'].Value = $BucketCount
 [void]$cmd.Parameters.Add('@bidsJson', [System.Data.SqlDbType]::NVarChar, -1)
 $cmd.Parameters['@bidsJson'].Value = $bidsJson
 $rows = [Collections.Generic.List[object]]::new()
 $rd = $cmd.ExecuteReader()
 try {
  while ($rd.Read()) {
   [void]$rows.Add([pscustomobject]@{
    nim1    = [string]$rd['Nim1']
    rowKey  = [string]$rd['RowKey']
    rowHash = [string]$rd['RowHash']
   })
  }
 } finally { $rd.Close() }
 return ,$rows.ToArray()
}
function Get-BackupDiffRowPreviews([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [object]$TableMeta, [object[]]$NeedKeys) {
 if (@($NeedKeys).Count -eq 0) { return ,@() }
 $backupTable = $TableName + '_backup'
 $canonicalExpr = [string]$TableMeta.canonicalExpr
 $keyExpr = [string]$TableMeta.keyExpr
 $previewExpr = [string]$TableMeta.previewExpr
 $nims = @($NeedKeys | ForEach-Object { [string]$_.nim1 } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
 if ($nims.Count -eq 0) { return ,@() }
 $nimsJson = ConvertTo-Json -InputObject @($nims) -Compress
 $keysSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
 foreach ($nk in $NeedKeys) {
  if (-not [string]::IsNullOrWhiteSpace([string]$nk.rowKey)) { [void]$keysSet.Add([string]$nk.rowKey) }
 }
 if ($TableName -eq 'tbio01') {
  $sql = @"
;WITH TargetNims AS (
 SELECT CONVERT(CHAR(9), LTRIM(RTRIM([value]))) AS Nim1 FROM OPENJSON(@nimsJson)
),
Scoped AS (
 SELECT
  CONVERT(NVARCHAR(240), $keyExpr) AS BaseKey,
  LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', $canonicalExpr), 2)) AS RowHash,
  (SELECT $previewExpr FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER) AS PreviewJson
 FROM TargetNims tn
 JOIN dbo.tbio01_backup src ON src.nim1 = tn.Nim1
)
SELECT
 LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N'#' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'' END, 250) AS RowKey,
 PreviewJson
FROM Scoped;
"@
 } else {
  $sql = @"
;WITH TargetNims AS (
 SELECT CONVERT(CHAR(9), LTRIM(RTRIM([value]))) AS Nim1 FROM OPENJSON(@nimsJson)
),
Scoped AS (
 SELECT
  CONVERT(NVARCHAR(240), $keyExpr) AS BaseKey,
  LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', $canonicalExpr), 2)) AS RowHash,
  (SELECT $previewExpr FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER) AS PreviewJson
 FROM dbo.[$backupTable] src
 JOIN TargetNims tn ON tn.Nim1 = src.nim1
 WHERE src.th_akdk = @ta
)
SELECT
 LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N'#' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'' END, 250) AS RowKey,
 PreviewJson
FROM Scoped;
"@
 }
 $cmd = $Cn.CreateCommand()
 $cmd.CommandTimeout = 300
 $cmd.CommandText = $sql
 [void]$cmd.Parameters.Add('@ta', [System.Data.SqlDbType]::Char, 5)
 $cmd.Parameters['@ta'].Value = $ThAkdk
 [void]$cmd.Parameters.Add('@nimsJson', [System.Data.SqlDbType]::NVarChar, -1)
 $cmd.Parameters['@nimsJson'].Value = $nimsJson
 $previews = [Collections.Generic.List[object]]::new()
 $rd = $cmd.ExecuteReader()
 try {
  while ($rd.Read()) {
   $rk = [string]$rd['RowKey']
   if (-not $keysSet.Contains($rk)) { continue }
   $pj = [string]$rd['PreviewJson']
   $previewObj = if (-not [string]::IsNullOrWhiteSpace($pj)) { ($pj | ConvertFrom-Json) } else { $null }
   [void]$previews.Add([pscustomobject]@{
    rowKey  = $rk
    preview = $previewObj
   })
  }
 } finally { $rd.Close() }
 return ,$previews.ToArray()
}
function Update-VerificationProgress([string]$VerificationId, [string]$ProgressMessage, [bool]$DatabaseReady) {
 if ([string]::IsNullOrWhiteSpace($VerificationId)) { return }
 try {
  [void](Invoke-AgentApi 'verifyprogress' @{ databaseReady = $DatabaseReady; verificationId = $VerificationId; message = $ProgressMessage } 120)
 } catch {}
}
function Process-ContentVerificationJobs($database) {
 $claim = Invoke-AgentApi 'verifyclaim' @{ databaseReady = $database.Ready; message = 'Memeriksa antrean verifikasi isi SHA-256' } 600
 if (-not [bool]$claim.hasJob) { return }
 $vId = [string]$claim.verificationId
 $bucketCount = if ($claim.bucketCount) { [int]$claim.bucketCount } else { 32 }
 $targetTa = [string]$claim.targetThAkdk
 $meta = $claim.meta
 $tables = @('tbio01', 'treg', 'tkrs06', 't_absensi14')
 $scopeLabel = if ([string]::IsNullOrWhiteSpace($targetTa)) { 'semua periode' } else { "TA $targetTa" }
 Write-AgentLog ('Memulai verifikasi isi SHA-256 job ' + $vId + ' (' + $scopeLabel + ')')
 $cn = [System.Data.SqlClient.SqlConnection]::new((Get-LocalConnectionString))
 $cn.Open()
 try {
  $periods = Get-BackupPeriodsList $cn $targetTa
  $skipSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  if ([string]::IsNullOrWhiteSpace($targetTa) -and $null -ne $claim.skipPeriods) {
   foreach ($spTa in @($claim.skipPeriods)) {
    $cleanSp = [string]$spTa
    if (-not [string]::IsNullOrWhiteSpace($cleanSp)) { [void]$skipSet.Add($cleanSp.Trim()) }
   }
  }
  if ($skipSet.Count -gt 0) {
   $periods = @($periods | Where-Object { -not $skipSet.Contains($_) })
   Write-AgentLog ("Verifikasi isi melewati $($skipSet.Count) periode yang sudah cocok & tidak berubah.")
  }
  if ($periods.Count -eq 0) {
   $done = Invoke-AgentApi 'verifycomplete' @{ databaseReady = $database.Ready; verificationId = $vId; success = $true } 600
   Write-AgentLog ('Verifikasi isi job ' + $vId + ' selesai: seluruh periode sudah terverifikasi dan sesuai.')
   return
  }
  $tableLabels = @{ 'tbio01' = 'Biodata'; 'treg' = 'Registrasi'; 'tkrs06' = 'KRS'; 't_absensi14' = 'Absensi' }
  $totalPeriods = $periods.Count
  $chunkSize = 6
  $diffCapReached = $false
  $bucketBatchSize = 16
  $processedPeriods = 0
  for ($cStart = 0; $cStart -lt $totalPeriods; $cStart += $chunkSize) {
   $cEnd = [Math]::Min($totalPeriods - 1, $cStart + $chunkSize - 1)
   $chunkPeriods = @($periods[$cStart..$cEnd])
   $pctStart = 5 + [int][Math]::Round((80.0 * $processedPeriods) / [Math]::Max(1, $totalPeriods))
   Update-VerificationProgress $vId ("[$pctStart%] Memeriksa ringkasan data backup ($($cStart + 1)-$($cEnd + 1) dari $totalPeriods periode)...") $database.Ready
   $chunkDigests = Get-BackupMultiPeriodDigests $cn $chunkPeriods $meta
   $processedPeriods += $chunkPeriods.Count
   $pctCompare = 5 + [int][Math]::Round((88.0 * $processedPeriods) / [Math]::Max(1, $totalPeriods))
   Update-VerificationProgress $vId ("[$pctCompare%] Membandingkan dengan database aktif ($processedPeriods/$totalPeriods periode)...") $database.Ready
   $l1Result = Invoke-AgentApi 'verifydigests' @{ databaseReady = $database.Ready; verificationId = $vId; digests = @($chunkDigests) } 900
   $mismatchedItems = @($l1Result.mismatched)
   $mismatchedTotal = $mismatchedItems.Count
   $mismatchedIdx = 0
   foreach ($m in $mismatchedItems) {
    if ($diffCapReached) { break }
    $mismatchedIdx++
    $mTa = [string]$m.thAkdk
    $tbl = [string]$m.tableName
    $tMeta = $meta.$tbl
    if ($null -eq $tMeta) { continue }
    $tblLabel = if ($tableLabels.ContainsKey($tbl)) { $tableLabels[$tbl] } else { $tbl }
    Update-VerificationProgress $vId ("[$pctCompare%] Mencari rincian perbedaan TA $mTa - $tblLabel ($mismatchedIdx/$mismatchedTotal)...") $database.Ready
    $fastColExpr = if (-not [string]::IsNullOrWhiteSpace([string]$tMeta.fastChecksumExpr)) { [string]$tMeta.fastChecksumExpr } else { [string]$tMeta.canonicalExpr }
    $buckets = Get-BackupBucketDigests $cn $mTa $tbl $fastColExpr $bucketCount
    $l2Result = Invoke-AgentApi 'verifybuckets' @{ databaseReady = $database.Ready; verificationId = $vId; thAkdk = $mTa; tableName = $tbl; buckets = @($buckets) } 900
    $mismatchedBuckets = @($l2Result.mismatchedBuckets | ForEach-Object { [int]$_.bucketId })
    for ($bStart = 0; $bStart -lt $mismatchedBuckets.Count; $bStart += $bucketBatchSize) {
     $bEnd = [Math]::Min($mismatchedBuckets.Count - 1, $bStart + $bucketBatchSize - 1)
     $batchIds = [int[]]@($mismatchedBuckets[$bStart..$bEnd])
     $rows = Get-BackupBucketRows $cn $mTa $tbl $tMeta $batchIds $bucketCount
     $r3Result = Invoke-AgentApi 'verifyrows' @{ databaseReady = $database.Ready; verificationId = $vId; thAkdk = $mTa; tableName = $tbl; bucketIds = @($batchIds); rows = @($rows) } 900
     if ($null -ne $r3Result.needPreviewKeys -and @($r3Result.needPreviewKeys).Count -gt 0) {
      $previews = Get-BackupDiffRowPreviews $cn $mTa $tbl $tMeta @($r3Result.needPreviewKeys)
      if (@($previews).Count -gt 0) {
       [void](Invoke-AgentApi 'verifypreviews' @{ databaseReady = $database.Ready; verificationId = $vId; thAkdk = $mTa; tableName = $tbl; previews = @($previews) } 300)
      }
     }
     if ($r3Result.diffCapReached -or ([int]$r3Result.storedTotalDiffs -ge 500)) {
      $diffCapReached = $true
      Write-AgentLog ("Verifikasi isi job $vId mencapai batas 500 rincian perbedaan; melanjutkan periode berikutnya.")
      break
     }
    }
   }
  }
  Update-VerificationProgress $vId ("[98%] Menyimpan hasil pemeriksaan...") $database.Ready
  $done = Invoke-AgentApi 'verifycomplete' @{ databaseReady = $database.Ready; verificationId = $vId; success = $true } 600
  Write-AgentLog ('Verifikasi isi job ' + $vId + ' selesai: ' + [string]$done.status + ' | ' + [string]$done.message)
 } catch {
  $reason = [string]$_.Exception.Message
  try {
   [void](Invoke-AgentApi 'verifycomplete' @{ databaseReady = $database.Ready; verificationId = $vId; success = $false; errorMessage = $reason } 600)
  } catch {}
  Write-AgentLog ('Verifikasi isi job ' + $vId + ' gagal: ' + $reason)
 } finally {
  $cn.Close()
 }
}
try{
 $database=Test-BackupDatabase
 $schema=$null
 if(-not $database.Ready){$schema=Ensure-BackupSchema $null;$database=Test-BackupDatabase}
 $heartbeat=Invoke-AgentApi 'heartbeat' @{databaseReady=$database.Ready;message=$database.Message}
 if($database.Ready){
  if((Get-Date).Minute % 5 -eq 0){[void](Invoke-AgentApi 'inventory' @{databaseReady=$database.Ready;message='Memperbarui inventaris lokal';periods=(Get-PeriodInventory)})}
  Process-BackupJobs $schema $database
  try{Process-ContentVerificationJobs $database}catch{Write-AgentLog ('Peringatan: pemeriksaan verifikasi isi belum tersedia: '+$_.Exception.Message)}
  $loopDeadline = (Get-Date).AddSeconds(48)
  $loopTick = 0
  do {
   $loopTick++
   try{Process-BackupLookups}catch{Write-AgentLog ('Peringatan: lookup backup belum tersedia: '+$_.Exception.Message);break}
   if($loopTick % 4 -eq 0){
    try{Process-ContentVerificationJobs $database}catch{Write-AgentLog ('Peringatan: verifikasi isi gagal: '+$_.Exception.Message)}
   }
   if((Get-Date) -ge $loopDeadline){break}
   Start-Sleep -Milliseconds 1500
  } while((Get-Date) -lt $loopDeadline)
 }
 Write-AgentLog ($heartbeat|ConvertTo-Json -Compress)
}catch{
 $detail="Backup agent gagal: $($_.Exception.Message)"
 Write-AgentLog $detail
 Write-Error $detail
 exit 1
}
