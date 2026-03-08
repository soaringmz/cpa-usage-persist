<#
.SYNOPSIS
  根据本地快照与 main 日志尽量恢复缺失的使用统计。

.DESCRIPTION
  - 自动选择本地最完整的 usage 快照作为恢复基线
  - 若服务端统计明显更小，则先把本地基线导回服务端
  - 再从 logs\main*.log 提取缺失日期的业务请求，构造恢复导出并导入
  - 最后刷新 使用统计\usage-latest.json，并按当前保留策略整理 使用统计\归档\
#>

[CmdletBinding()]
param(
  [switch] $Help,
  [string] $BaseUrl = 'http://127.0.0.1:8317',
  [string] $ConfigPath = 'config.yaml',
  [string] $ManagementKey = '',
  [string] $ManagementKeyFile = '.secrets\cpa-management-key.txt',
  [string] $OutputPath = '使用统计\usage-latest.json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
if ($null -eq $scriptDir -or $scriptDir -eq '') {
  $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$repoRoot = Resolve-Path (Join-Path $scriptDir '..') | Select-Object -ExpandProperty Path
$libPath = Join-Path $scriptDir 'cpa-usage-persist.lib.ps1'
if (-not (Test-Path -Path $libPath)) {
  throw "缺少依赖脚本：$libPath"
}
. $libPath

function Parse-CpaJsonAsHashtable {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $JsonText
  )

  function ConvertTo-CpaHashtableDeep {
    param([Parameter(Mandatory = $true)] $Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IDictionary]) {
      $out = @{}
      foreach ($k in $Value.Keys) {
        $out[$k] = ConvertTo-CpaHashtableDeep -Value $Value[$k]
      }
      return $out
    }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
      $arr = @()
      foreach ($item in $Value) {
        $arr += ,(ConvertTo-CpaHashtableDeep -Value $item)
      }
      return $arr
    }
    if ($Value -is [pscustomobject]) {
      $out = @{}
      foreach ($p in $Value.PSObject.Properties) {
        $out[$p.Name] = ConvertTo-CpaHashtableDeep -Value $p.Value
      }
      return $out
    }
    return $Value
  }

  $convertCmd = Get-Command ConvertFrom-Json -ErrorAction Stop
  $hasDepth = $convertCmd.Parameters.ContainsKey('Depth')
  $hasAsHashtable = $convertCmd.Parameters.ContainsKey('AsHashtable')
  if ($hasAsHashtable) {
    if ($hasDepth) {
      return ($JsonText | ConvertFrom-Json -Depth 100 -AsHashtable)
    }
    return ($JsonText | ConvertFrom-Json -AsHashtable)
  }

  $obj = if ($hasDepth) { $JsonText | ConvertFrom-Json -Depth 100 } else { $JsonText | ConvertFrom-Json }
  return (ConvertTo-CpaHashtableDeep -Value $obj)
}

function Resolve-CpaRepoPath {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $RepoRoot,
    [Parameter(Mandatory = $true)]
    [string] $Path
  )

  $repoFull = [System.IO.Path]::GetFullPath($RepoRoot)
  if (-not $repoFull.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
    $repoFull = $repoFull + [System.IO.Path]::DirectorySeparatorChar
  }

  $full = if ([System.IO.Path]::IsPathRooted($Path)) {
    [System.IO.Path]::GetFullPath($Path)
  }
  else {
    [System.IO.Path]::GetFullPath((Join-Path $RepoRoot $Path))
  }

  if (-not $full.StartsWith($repoFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "路径必须位于 workspace 内：$Path"
  }

  return $full
}

function Show-HelpText {
  Write-Host ''
  Write-Host '根据本地快照与日志恢复使用统计'
  Write-Host ''
  Write-Host '用法：'
  Write-Host '  pwsh -NoProfile -File scripts\cpa-usage-recover-from-logs.ps1'
  Write-Host ''
  Write-Host '默认行为：'
  Write-Host '  1) 从 使用统计\usage-latest.json、历史导出和 使用统计\归档 中挑选最完整的快照'
  Write-Host '  2) 如果服务端统计更小，先把本地基线导回服务端'
  Write-Host '  3) 从 logs\main*.log 提取缺失日期请求，生成恢复导出并导入'
  Write-Host '  4) 刷新 使用统计\usage-latest.json，并按当前保留策略整理 使用统计\归档\'
  Write-Host ''
}

function Invoke-CpaJsonRequest {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Method,
    [Parameter(Mandatory = $true)]
    [string] $Uri,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers,
    [string] $Body
  )

  $requestParams = @{
    Method     = $Method
    Uri        = $Uri
    Headers    = $Headers
    TimeoutSec = 30
  }
  if ($Method -match '^(POST|PUT|PATCH)$' -and $null -ne $Body) {
    $requestParams['Body'] = $Body
    $requestParams['ContentType'] = 'application/json'
  }

  $invokeWebRequestCmd = Get-Command Invoke-WebRequest -ErrorAction Stop
  if ($invokeWebRequestCmd.Parameters.ContainsKey('UseBasicParsing')) {
    $requestParams['UseBasicParsing'] = $true
  }

  $resp = Invoke-WebRequest @requestParams
  $content = $resp.Content
  if ($null -eq $content) { $content = '' }
  return $content
}

function Get-CpaUsageExportRaw {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers
  )

  $url = "$BaseUrl/v0/management/usage/export"
  return (Invoke-CpaJsonRequest -Method 'GET' -Uri $url -Headers $Headers)
}

function Save-CpaArtifact {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Content,
    [Parameter(Mandatory = $true)]
    [string] $Path,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir
  )

  Write-CpaAtomicFile -Content $Content -DestinationPath $Path -SessionDir $SessionDir
}

function Get-CandidateUsageFiles {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $UsageDir
  )

  $paths = New-Object System.Collections.Generic.List[string]
  $patterns = @(
    (Join-Path $UsageDir 'usage-latest.json'),
    (Join-Path $UsageDir 'usage-export-*.json'),
    (Join-Path $UsageDir '归档\usage-archive-*.json')
  )

  foreach ($pattern in $patterns) {
    $dir = Split-Path -Parent $pattern
    $leaf = Split-Path -Leaf $pattern
    if (-not (Test-Path -Path $dir)) { continue }
    foreach ($file in @(Get-ChildItem -Path $dir -File -Filter $leaf -ErrorAction SilentlyContinue)) {
      if (-not $paths.Contains($file.FullName)) {
        [void]$paths.Add($file.FullName)
      }
    }
  }

  return @($paths)
}

function Get-CpaUsageSnapshotInfo {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Path
  )

  $raw = Get-Content -Path $Path -Raw -Encoding UTF8
  $export = Parse-CpaJsonAsHashtable -JsonText $raw
  $summary = Get-CpaUsageExportSummary -Export $export
  return @{
    Path = $Path
    Raw = $raw
    Export = $export
    Summary = $summary
    Length = (Get-Item -LiteralPath $Path).Length
  }
}

function Select-BestCpaUsageSnapshot {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [array] $Snapshots
  )

  return ($Snapshots | Sort-Object `
    @{ Expression = { [int64]$_.Summary.TotalRequests }; Descending = $true }, `
    @{ Expression = { [int]$_.Summary.DayCount }; Descending = $true }, `
    @{ Expression = { [string]$_.Summary.DayMax }; Descending = $true }, `
    @{ Expression = { [int64]$_.Length }; Descending = $true } | Select-Object -First 1)
}

if ($Help) {
  Show-HelpText
  exit 0
}

$configFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $ConfigPath
$outputFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $OutputPath
$usageDir = Split-Path -Parent $outputFullPath
$sessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'usage-recover'

$configText = Get-Content -Path $configFullPath -Raw -Encoding UTF8
$configSecretKey = Get-CpaManagementKeyFromConfigYamlContent -YamlText $configText
$fileManagementKey = ''
if (-not [string]::IsNullOrWhiteSpace($ManagementKeyFile)) {
  $managementKeyFileFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $ManagementKeyFile
  $fileManagementKey = Read-CpaManagementKeyFromFile -FilePath $managementKeyFileFullPath
}
$requestManagementKey = Resolve-CpaManagementKeyForRequest -ConfigSecretKey $configSecretKey -OverrideKey $ManagementKey -EnvKey $env:CPA_MANAGEMENT_KEY -FileKey $fileManagementKey
$normalizedBaseUrl = Normalize-CpaBaseUrl -BaseUrl $BaseUrl
$headers = @{
  'Accept'           = 'application/json'
  'X-Management-Key' = $requestManagementKey
  'Authorization'    = "Bearer $requestManagementKey"
}

try {
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $serviceRaw = Get-CpaUsageExportRaw -BaseUrl $normalizedBaseUrl -Headers $headers
  $serviceExport = Parse-CpaJsonAsHashtable -JsonText $serviceRaw
  $serviceSummary = Get-CpaUsageExportSummary -Export $serviceExport
  $serviceBackupPath = Join-Path $sessionDir ("usage-service-before-recover-{0}.json" -f $stamp)
  Save-CpaArtifact -Content $serviceRaw -Path $serviceBackupPath -SessionDir $sessionDir
  Write-Host ("[{0}] 已备份当前服务端统计：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $serviceBackupPath)

  $candidatePaths = Get-CandidateUsageFiles -UsageDir $usageDir
  if ($candidatePaths.Count -eq 0) {
    throw '未找到可用的本地 usage 快照。'
  }

  $snapshots = foreach ($candidatePath in $candidatePaths) {
    try {
      Get-CpaUsageSnapshotInfo -Path $candidatePath
    }
    catch {
    }
  }
  $snapshots = @($snapshots | Where-Object { $null -ne $_ -and $_.Summary.Valid })
  if ($snapshots.Count -eq 0) {
    throw '未找到可解析的本地 usage 快照。'
  }

  $bestSnapshot = Select-BestCpaUsageSnapshot -Snapshots $snapshots
  Write-Host ("[{0}] 选中的恢复基线：{1}（requests={2}, days={3}, day_max={4}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $bestSnapshot.Path, $bestSnapshot.Summary.TotalRequests, $bestSnapshot.Summary.DayCount, $bestSnapshot.Summary.DayMax)

  if ([int64]$serviceSummary.TotalRequests -lt [int64]$bestSnapshot.Summary.TotalRequests -or [int]$serviceSummary.DayCount -lt [int]$bestSnapshot.Summary.DayCount) {
    $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
    [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $bestSnapshot.Raw)
    Write-Host ("[{0}] 已先把本地基线导回服务端。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }
  else {
    Write-Host ("[{0}] 服务端统计不小于本地基线，跳过基线导回。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }

  $logDir = Join-Path $repoRoot 'logs'
  $logFiles = @(Get-ChildItem -Path $logDir -File -Filter 'main*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
  if ($logFiles.Count -eq 0) {
    throw '未找到 logs\\main*.log，无法根据日志回填。'
  }

  $logLines = New-Object System.Collections.ArrayList
  foreach ($logFile in $logFiles) {
    foreach ($line in (Get-Content -Path $logFile.FullName -Encoding UTF8)) {
      if ($line -like '*"/v1/chat/completions"*' -or $line -like '*"/v1/responses"*' -or $line -like '*"/v1/messages"*' -or $line -like '*"/v1/embeddings"*') {
        [void]$logLines.Add($line)
      }
    }
  }

  $recoveryExport = New-CpaUsageRecoveryExportFromLogLines -BaseExport $bestSnapshot.Export -LogLines @($logLines)
  if ($null -eq $recoveryExport) {
    Write-Host ("[{0}] 日志中没有发现可回填的缺失日期。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }
  else {
    $recoveryRaw = $recoveryExport | ConvertTo-Json -Depth 100 -Compress
    $recoverySummary = Get-CpaUsageExportSummary -Export $recoveryExport
    $recoveryPath = Join-Path $sessionDir ("usage-recovered-from-logs-{0}.json" -f $stamp)
    Save-CpaArtifact -Content $recoveryRaw -Path $recoveryPath -SessionDir $sessionDir
    Write-Host ("[{0}] 已生成日志回填导出：{1}（requests={2}, days={3}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $recoveryPath, $recoverySummary.TotalRequests, $recoverySummary.DayCount)

    $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
    [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $recoveryRaw)
    Write-Host ("[{0}] 已将日志回填导入服务端。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }

  $finalRaw = Get-CpaUsageExportRaw -BaseUrl $normalizedBaseUrl -Headers $headers
  Save-CpaArtifact -Content $finalRaw -Path $outputFullPath -SessionDir $sessionDir
  $cleanupResult = Invoke-CpaUsageDirectoryCleanup -UsageDir $usageDir -Now (Get-Date)
  $finalSummary = Get-CpaUsageExportSummary -Export (Parse-CpaJsonAsHashtable -JsonText $finalRaw)
  Write-Host ("[{0}] 恢复完成：requests={1}, days={2}, day_max={3}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $finalSummary.TotalRequests, $finalSummary.DayCount, $finalSummary.DayMax)
  if (($cleanupResult.RemovedRootFiles + $cleanupResult.RemovedBackupDirs + $cleanupResult.RemovedArchiveNonArchiveFiles + $cleanupResult.RemovedArchiveFiles) -gt 0) {
    Write-Host (("[{0}] 已整理使用统计目录：根目录清理 {1}，移除旧备份目录 {2}，归档杂项清理 {3}，归档分层收口 {4}。") -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $cleanupResult.RemovedRootFiles, $cleanupResult.RemovedBackupDirs, $cleanupResult.RemovedArchiveNonArchiveFiles, $cleanupResult.RemovedArchiveFiles)
  }
}
finally {
  if (Test-Path -Path $sessionDir) {
    Remove-Item -Recurse -Force -Path $sessionDir
  }
}




