[CmdletBinding()]
param(
    [string]$ConfigPath = "",
    [switch]$VerifyAllNow,
    [string]$TargetThAkdk = ""
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot 'agent.config.json'
}

function Load-VerifierConfig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "File konfigurasi tidak ditemukan: $Path"
    }
    return (Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json)
}

function Resolve-AgentEndpointUrl([object]$Config, [string]$Action) {
    $raw = [string]$Config.ApiBaseUrl
    if ([string]::IsNullOrWhiteSpace($raw)) { $raw = [string]$Config.ServerUrl }
    if ([string]::IsNullOrWhiteSpace($raw)) { throw 'ApiBaseUrl atau ServerUrl wajib diisi pada konfigurasi.' }
    $trimmed = $raw.TrimEnd('/')
    if ($trimmed -match '\.aspx$') {
        return "$trimmed?action=$Action"
    }
    return "$trimmed/agent.aspx?action=$Action"
}

function Invoke-VerifierApi([object]$Config, [string]$Action, [hashtable]$Body) {
    $apiKey = [string]$Config.ApiKey
    if ([string]::IsNullOrWhiteSpace($apiKey)) { $apiKey = [string]$Config.AgentToken }
    if ([string]::IsNullOrWhiteSpace($apiKey) -or $apiKey.Length -lt 32) {
        throw 'ApiKey / AgentToken minimal 32 karakter.'
    }
    $uri = Resolve-AgentEndpointUrl $Config $Action
    $headers = @{ 'X-Backup-Agent-Key' = $apiKey }
    $jsonBody = ($Body | ConvertTo-Json -Compress -Depth 12)
    try {
        return Invoke-RestMethod -Method Post -Uri $uri -Headers $headers -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($jsonBody))
    } catch {
        $msg = $_.Exception.Message
        $resp = $_.Exception.Response
        if ($null -ne $resp) {
            try {
                $enc = [string]$resp.Headers['X-Backup-Error']
                if (-not [string]::IsNullOrWhiteSpace($enc)) {
                    $msg = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($enc))
                }
            } catch {}
        }
        throw "API $Action gagal: $msg"
    }
}

function Get-VerifierLocalConnString([object]$Config) {
    $raw = [string]$Config.LocalSqlConnection
    if ([string]::IsNullOrWhiteSpace($raw)) { $raw = [string]$Config.LocalDbConnectionString }
    return ($raw -replace '^\s*(ConnectionString|Connection String)\s*=\s*', '').Trim()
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
    $cmd.CommandTimeout = 300
    $cmd.CommandText = $sql
    $rd = $cmd.ExecuteReader()
    try {
        while ($rd.Read()) { [void]$list.Add([string]$rd['ThAkdk']) }
    } finally { $rd.Close() }
    return ,$list.ToArray()
}

function Get-BackupPeriodDigest([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [string]$CanonicalExpr) {
    $backupTable = $TableName + '_backup'
    $chk = $Cn.CreateCommand()
    $chk.CommandText = "SELECT CASE WHEN OBJECT_ID(@tbl,'U') IS NULL THEN 0 ELSE 1 END"
    [void]$chk.Parameters.Add('@tbl', [System.Data.SqlDbType]::NVarChar, 128)
    $chk.Parameters['@tbl'].Value = "dbo.$backupTable"
    $exists = [int]$chk.ExecuteScalar()
    if ($exists -eq 0) {
        return [pscustomobject]@{ thAkdk = $ThAkdk; tableName = $TableName; rowCount = 0L; digestHash = '6e3b17623e73f7bc24b5d1ee9304f478d56ef32e59f9688df74eb778ca65f97e' }
    }

    $hashAgg = @"
SELECT
    COUNT_BIG(H) AS RowCnt,
    LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
        CONVERT(VARCHAR(30), COUNT_BIG(H)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 1, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 5, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 9, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 13, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 17, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 21, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 25, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 29, 4))), 0))
    )), 2)) AS DigestHash
FROM Hashed
"@

    if ($TableName -eq 'tbio01') {
        $sql = @"
;WITH PeriodNims AS (
    SELECT DISTINCT nim1 FROM dbo.treg_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
    UNION SELECT DISTINCT nim1 FROM dbo.tkrs06_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
    UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
),
Hashed AS (
    SELECT HASHBYTES('SHA2_256', $CanonicalExpr) AS H
    FROM PeriodNims pn
    JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
)
$hashAgg;
"@
    } else {
        $sql = @"
;WITH Hashed AS (
    SELECT HASHBYTES('SHA2_256', $CanonicalExpr) AS H
    FROM dbo.[$backupTable] src
    WHERE LTRIM(RTRIM(src.th_akdk)) = @ta
)
$hashAgg;
"@
    }

    $cmd = $Cn.CreateCommand()
    $cmd.CommandTimeout = 300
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

function Get-BackupBucketDigests([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [string]$CanonicalExpr, [int]$BucketCount) {
    $backupTable = $TableName + '_backup'
    if ($TableName -eq 'tbio01') {
        $sql = @"
;WITH PeriodNims AS (
    SELECT DISTINCT nim1 FROM dbo.treg_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
    UNION SELECT DISTINCT nim1 FROM dbo.tkrs06_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
    UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
),
Hashed AS (
    SELECT
        CONVERT(INT, CONVERT(BIGINT, 0x00000000 + SUBSTRING(HASHBYTES('SHA2_256', CONVERT(VARCHAR(20), LTRIM(RTRIM(src.nim1)))), 1, 4)) % @bc) AS BucketId,
        HASHBYTES('SHA2_256', $CanonicalExpr) AS H
    FROM PeriodNims pn
    JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
)
SELECT BucketId, COUNT_BIG(*) AS RowCnt,
    LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
        CONVERT(VARCHAR(30), COUNT_BIG(*)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 1, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 5, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 9, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 13, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 17, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 21, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 25, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 29, 4))), 0))
    )), 2)) AS DigestHash
FROM Hashed
GROUP BY BucketId
ORDER BY BucketId;
"@
    } else {
        $sql = @"
;WITH Hashed AS (
    SELECT
        CONVERT(INT, CONVERT(BIGINT, 0x00000000 + SUBSTRING(HASHBYTES('SHA2_256', CONVERT(VARCHAR(20), LTRIM(RTRIM(src.nim1)))), 1, 4)) % @bc) AS BucketId,
        HASHBYTES('SHA2_256', $CanonicalExpr) AS H
    FROM dbo.[$backupTable] src
    WHERE LTRIM(RTRIM(src.th_akdk)) = @ta
)
SELECT BucketId, COUNT_BIG(*) AS RowCnt,
    LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', CONCAT(
        CONVERT(VARCHAR(30), COUNT_BIG(*)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 1, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 5, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 9, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 13, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 17, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 21, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 25, 4))), 0)), ':',
        CONVERT(VARCHAR(30), ISNULL(SUM(CONVERT(BIGINT, 0x00000000 + SUBSTRING(H, 29, 4))), 0))
    )), 2)) AS DigestHash
FROM Hashed
GROUP BY BucketId
ORDER BY BucketId;
"@
    }

    $cmd = $Cn.CreateCommand()
    $cmd.CommandTimeout = 300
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

function Get-BackupBucketRows([System.Data.SqlClient.SqlConnection]$Cn, [string]$ThAkdk, [string]$TableName, [object]$TableMeta, [int]$BucketId, [int]$BucketCount) {
    $backupTable = $TableName + '_backup'
    $canonicalExpr = [string]$TableMeta.canonicalExpr
    $keyExpr = [string]$TableMeta.keyExpr
    $previewExpr = [string]$TableMeta.previewExpr

    if ($TableName -eq 'tbio01') {
        $sql = @"
;WITH PeriodNims AS (
    SELECT DISTINCT nim1 FROM dbo.treg_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
    UNION SELECT DISTINCT nim1 FROM dbo.tkrs06_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
    UNION SELECT DISTINCT nim1 FROM dbo.t_absensi14_backup WHERE LTRIM(RTRIM(th_akdk)) = @ta
),
Scoped AS (
    SELECT
        LTRIM(RTRIM(src.nim1)) AS Nim1,
        CONVERT(NVARCHAR(240), $keyExpr) AS BaseKey,
        LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', $canonicalExpr), 2)) AS RowHash,
        (SELECT $previewExpr FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER) AS PreviewJson
    FROM PeriodNims pn
    JOIN dbo.tbio01_backup src ON src.nim1 = pn.nim1
    WHERE CONVERT(INT, CONVERT(BIGINT, 0x00000000 + SUBSTRING(HASHBYTES('SHA2_256', CONVERT(VARCHAR(20), LTRIM(RTRIM(src.nim1)))), 1, 4)) % @bc) = @bid
)
SELECT
    Nim1,
    LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N'#' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'' END, 250) AS RowKey,
    RowHash,
    PreviewJson
FROM Scoped
ORDER BY Nim1, RowKey;
"@
    } else {
        $sql = @"
;WITH Scoped AS (
    SELECT
        LTRIM(RTRIM(src.nim1)) AS Nim1,
        CONVERT(NVARCHAR(240), $keyExpr) AS BaseKey,
        LOWER(CONVERT(VARCHAR(64), HASHBYTES('SHA2_256', $canonicalExpr), 2)) AS RowHash,
        (SELECT $previewExpr FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER) AS PreviewJson
    FROM dbo.[$backupTable] src
    WHERE LTRIM(RTRIM(src.th_akdk)) = @ta
      AND CONVERT(INT, CONVERT(BIGINT, 0x00000000 + SUBSTRING(HASHBYTES('SHA2_256', CONVERT(VARCHAR(20), LTRIM(RTRIM(src.nim1)))), 1, 4)) % @bc) = @bid
)
SELECT
    Nim1,
    LEFT(BaseKey + CASE WHEN COUNT(*) OVER (PARTITION BY BaseKey) > 1 THEN N'#' + CONVERT(NVARCHAR(10), ROW_NUMBER() OVER (PARTITION BY BaseKey ORDER BY RowHash)) ELSE N'' END, 250) AS RowKey,
    RowHash,
    PreviewJson
FROM Scoped
ORDER BY Nim1, RowKey;
"@
    }

    $cmd = $Cn.CreateCommand()
    $cmd.CommandTimeout = 300
    $cmd.CommandText = $sql
    [void]$cmd.Parameters.Add('@ta', [System.Data.SqlDbType]::Char, 5)
    $cmd.Parameters['@ta'].Value = $ThAkdk
    [void]$cmd.Parameters.Add('@bc', [System.Data.SqlDbType]::Int)
    $cmd.Parameters['@bc'].Value = $BucketCount
    [void]$cmd.Parameters.Add('@bid', [System.Data.SqlDbType]::Int)
    $cmd.Parameters['@bid'].Value = $BucketId

    $rows = [Collections.Generic.List[object]]::new()
    $rd = $cmd.ExecuteReader()
    try {
        while ($rd.Read()) {
            $previewObj = $null
            $pj = [string]$rd['PreviewJson']
            if (-not [string]::IsNullOrWhiteSpace($pj)) {
                $previewObj = ($pj | ConvertFrom-Json)
            }
            [void]$rows.Add([pscustomobject]@{
                nim1    = [string]$rd['Nim1']
                rowKey  = [string]$rd['RowKey']
                rowHash = [string]$rd['RowHash']
                preview = $previewObj
            })
        }
    } finally { $rd.Close() }
    return ,$rows.ToArray()
}

function Process-ContentVerificationJobs {
    param(
        [object]$Config,
        [switch]$ForceRunAll,
        [string]$SinglePeriod = ""
    )

    $claim = Invoke-VerifierApi $Config 'verifyclaim' @{ databaseReady = $true; message = 'Memeriksa antrean verifikasi isi SHA-256'; withMeta = 'true' }
    $hasJob = [bool]$claim.hasJob
    if (-not $hasJob -and -not $ForceRunAll) {
        return $null
    }

    $vId = if ($hasJob) { [string]$claim.verificationId } else { $null }
    $bucketCount = if ($claim.bucketCount) { [int]$claim.bucketCount } else { 32 }
    $targetTa = if ($hasJob -and -not [string]::IsNullOrWhiteSpace([string]$claim.targetThAkdk)) { [string]$claim.targetThAkdk } else { $SinglePeriod }
    $meta = $claim.meta
    $tables = @('tbio01', 'treg', 'tkrs06', 't_absensi14')

    $cn = [System.Data.SqlClient.SqlConnection]::new((Get-VerifierLocalConnString $Config))
    $cn.Open()
    try {
        $periods = Get-BackupPeriodsList $cn $targetTa
        if ($periods.Count -eq 0) {
            if ($vId) {
                return Invoke-VerifierApi $Config 'verifycomplete' @{ databaseReady = $true; verificationId = $vId; success = $true }
            }
            return $null
        }

        $digests = [Collections.Generic.List[object]]::new()
        foreach ($ta in $periods) {
            foreach ($tbl in $tables) {
                $tMeta = $meta.$tbl
                if ($null -ne $tMeta) {
                    [void]$digests.Add((Get-BackupPeriodDigest $cn $ta $tbl ([string]$tMeta.canonicalExpr)))
                }
            }
        }

        $l1Payload = @{ databaseReady = $true; digests = @($digests) }
        if (-not [string]::IsNullOrWhiteSpace($vId)) { $l1Payload['verificationId'] = $vId }
        $l1Result = Invoke-VerifierApi $Config 'verifydigests' $l1Payload
        if ([string]::IsNullOrWhiteSpace($vId)) { $vId = [string]$l1Result.verificationId }

        foreach ($m in @($l1Result.mismatched)) {
            $ta = [string]$m.thAkdk
            $tbl = [string]$m.tableName
            $tMeta = $meta.$tbl
            if ($null -eq $tMeta) { continue }

            $buckets = Get-BackupBucketDigests $cn $ta $tbl ([string]$tMeta.canonicalExpr) $bucketCount
            $l2Result = Invoke-VerifierApi $Config 'verifybuckets' @{
                databaseReady  = $true
                verificationId = $vId
                thAkdk         = $ta
                tableName      = $tbl
                buckets        = @($buckets)
            }

            foreach ($mb in @($l2Result.mismatchedBuckets)) {
                $bid = [int]$mb.bucketId
                $rows = Get-BackupBucketRows $cn $ta $tbl $tMeta $bid $bucketCount
                [void](Invoke-VerifierApi $Config 'verifyrows' @{
                    databaseReady  = $true
                    verificationId = $vId
                    thAkdk         = $ta
                    tableName      = $tbl
                    bucketIds      = @($bid)
                    rows           = @($rows)
                })
            }
        }

        return Invoke-VerifierApi $Config 'verifycomplete' @{ databaseReady = $true; verificationId = $vId; success = $true }
    } catch {
        if (-not [string]::IsNullOrWhiteSpace($vId)) {
            try {
                [void](Invoke-VerifierApi $Config 'verifycomplete' @{ databaseReady = $true; verificationId = $vId; success = $false; errorMessage = $_.Exception.Message })
            } catch {}
        }
        throw
    } finally {
        $cn.Close()
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $cfg = Load-VerifierConfig $ConfigPath
    $res = Process-ContentVerificationJobs -Config $cfg -ForceRunAll:$VerifyAllNow -SinglePeriod $TargetThAkdk
    if ($null -ne $res) {
        Write-Host ($res | ConvertTo-Json -Compress)
    } else {
        Write-Host '{"ok":true,"message":"Tidak ada antrean verifikasi isi yang menunggu."}'
    }
}
