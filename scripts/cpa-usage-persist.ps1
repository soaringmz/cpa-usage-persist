<#
.SYNOPSIS
  CLI Proxy API 使用统计自动持久化（旁路方案，不修改 cli-proxy-api.exe）

.DESCRIPTION
  - 启动时：等待服务可用；若本地存在 usage-latest.json，则按“去重策略”决定是否导入一次
  - 运行中：按固定间隔高频导出使用统计，原子覆盖写入到单一最新文件
  - 本机模式下：默认启用 cpa 自动更新检查；只有当管理接口最新版本与 GitHub Release 双来源一致时，才会预下载、校验、解压，并把真正的停机窗口收敛到“最终导出 + 文件切换 + 启动复验”这一步

  输出文件默认：使用统计\usage-latest.json（覆盖写）；增量归档默认保存到 使用统计\归档\
  自动更新缓存：.update-cache\（staging 为预下载缓存；cleanup-pending 为已标记待清理的旧版与更新临时文件；failed 为失败现场）
  临时文件默认：.tmp\codex\<session>\（退出时清理；强杀进程可能遗留）

.PARAMETER IntervalSeconds
  导出间隔秒数。默认 15 秒。

.PARAMETER BaseUrl
  服务地址，默认 http://127.0.0.1:8317

.PARAMETER CpaExePath
  `cli-proxy-api.exe` 的路径（相对仓库根目录；必须位于 workspace 内），默认 cli-proxy-api.exe

.PARAMETER ConfigPath
  配置文件路径（相对仓库根目录），默认 config.yaml

.PARAMETER ManagementKey
  明文管理密钥（可选）。当 config.yaml 的 remote-management.secret-key 使用 bcrypt 哈希（例如以 `$2a$` 开头）时，脚本无法从哈希反推明文，需用此参数或环境变量提供明文管理密钥。
  也可用环境变量：`$env:CPA_MANAGEMENT_KEY`

.PARAMETER ManagementKeyFile
  明文管理密钥文件路径（可选；相对仓库根目录；必须位于 workspace 内）。默认 `.secrets\cpa-management-key.txt`。
  文件内容规则：取第一条非空行；支持两种格式：
  1) 直接写明文管理密钥
  2) `enc::dpapi::<...>`（使用 `ConvertFrom-SecureString` 的 DPAPI 输出；仅当前 Windows 用户可解密）

.PARAMETER OutputPath
  输出文件路径（相对仓库根目录），默认 使用统计\usage-latest.json

.PARAMETER Once
  只执行一次导出（仍会先等待服务就绪；导入行为可用 -NoImport 控制）。

.PARAMETER NoImport
  禁用启动导入（用于只验证导出，不希望改变服务端统计的场景）。

.PARAMETER ForceImport
  强制执行启动导入（无视去重判定）。

.PARAMETER StopCpaOnExit
  仅当脚本本次“自动启动了 CPA”时：脚本退出时尝试停止该进程。默认不停止。

.PARAMETER WriteEvenIfUnchanged
  即使导出内容与上次完全相同，也依然写盘（默认：内容未变则跳过写盘）。

.PARAMETER AllowUsageRegressionWrite
  允许统计回退覆盖写盘。默认关闭；仅在你明确知道自己要接受回退结果时才建议临时开启。

.PARAMETER DisableAutoUpdate
  禁用本机 cpa 自动更新。默认情况下，本机 BaseUrl 且非 -Once 模式会自动检查新版本。

.PARAMETER AutoUpdateCheckMinutes
  自动更新检查间隔（分钟），默认 30。检查时会先比较管理接口最新版本与 GitHub Release，再决定是否进入预下载阶段。

.PARAMETER AutoUpdateCleanupAfterHours
  新版健康运行满多少小时后，自动清理旧版与本次更新过程产生的临时文件。默认 24 小时。

.PARAMETER CheckAutoUpdateNow
  服务就绪后立即执行一次 cpa 更新检查。可与 -Once 组合使用，做一次手动触发更新检查。

.PARAMETER AutoUpdateDryRun
  只检查并输出 cpa 更新计划，不执行预下载、切换或替换文件。可与 -CheckAutoUpdateNow 组合做一次手动演练。

.PARAMETER Takeover
  显式启用“接管旧实例”：当出现 401/403 且 BaseUrl 指向本机时，脚本会尝试停止端口冲突的 cli-proxy-api 进程并用当前目录配置重启。

.PARAMETER EnableCpaGuard
  启用 cpa 守护：当检测到 cli-proxy-api.exe（cpa）退出时，自动拉起并继续导出循环。

.PARAMETER EnableCcsGuard
  启用 ccs 守护：当检测到 cc switch（ccs）进程退出时，自动拉起并继续导出循环。

.PARAMETER CcsProcessName
  ccs 主进程名（可选，默认自动推断）。脚本会结合命令行与启动命令自动推断识别规则。

.PARAMETER CcsSubCommandKeyword
  ccs 子命令关键字（可选，默认自动推断）。对 `cc` 命令默认推断为 `switch`；对 `cc-switch.exe` 默认不要求子命令匹配。

.PARAMETER CcsStartFilePath
  ccs 启动命令（可选，默认自动探测安装位置）。会优先探测常见安装路径（如 `%LOCALAPPDATA%\Programs\CC Switch\cc-switch.exe`），其次尝试 PATH 中命令。

.PARAMETER CcsStartArguments
  ccs 启动参数（可选，默认自动推断）。对 `cc` 命令默认推断为 `switch`；对 `cc-switch.exe` 默认空参数。

.PARAMETER SelfTest
  运行本地自检（不依赖服务）。

.PARAMETER Help
  打印使用说明并退出。

.EXAMPLE
  pwsh -NoProfile -File scripts\cpa-usage-persist.ps1

.EXAMPLE
  pwsh -NoProfile -File scripts\cpa-usage-persist.ps1 -Once -NoImport

.EXAMPLE
  pwsh -NoProfile -File scripts\cpa-usage-persist.ps1 -IntervalSeconds 15 -BaseUrl http://127.0.0.1:8317
#>

[CmdletBinding()]
param(
  [switch] $Help,
  [switch] $SelfTest,
  [switch] $Once,
  [switch] $NoImport,
  [switch] $ForceImport,
  [switch] $Takeover,
  [switch] $EnableCpaGuard,
  [switch] $EnableCcsGuard,
  [switch] $StopCpaOnExit,
  [switch] $WriteEvenIfUnchanged,
  [switch] $AllowUsageRegressionWrite,
  [switch] $DisableAutoUpdate,
  [switch] $CheckAutoUpdateNow,
  [switch] $AutoUpdateDryRun,

  [ValidateRange(1, 3600)]
  [int] $IntervalSeconds = 15,

  [ValidateRange(5, 1440)]
  [int] $AutoUpdateCheckMinutes = 30,

  [ValidateRange(1, 168)]
  [int] $AutoUpdateCleanupAfterHours = 24,

  [string] $BaseUrl = 'http://127.0.0.1:8317',
  [string] $CpaExePath = 'cli-proxy-api.exe',
  [string] $ConfigPath = 'config.yaml',
  [string] $ManagementKey = '',
  [string] $ManagementKeyFile = '.secrets\cpa-management-key.txt',
  [string] $CcsProcessName = '',
  [string] $CcsSubCommandKeyword = '',
  [string] $CcsStartFilePath = '',
  [string] $CcsStartArguments = '',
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

function Show-CpaUsagePersistHelp {
  Write-Host ""
  Write-Host "CLI Proxy API 使用统计自动持久化（旁路脚本）"
  Write-Host ""
  Write-Host "推荐启动方式：双击仓库根目录的 run-cpa-usage-persist.cmd（自动绕过 ExecutionPolicy）。"
  Write-Host ""
  Write-Host "用法："
  Write-Host "  pwsh -NoProfile -File scripts\\cpa-usage-persist.ps1 [-IntervalSeconds 15] [-BaseUrl http://127.0.0.1:8317] [-ConfigPath config.yaml] [-ManagementKey <明文>] [-ManagementKeyFile .secrets\\cpa-management-key.txt] [-OutputPath 使用统计\\usage-latest.json] [-Takeover] [-EnableCpaGuard] [-EnableCcsGuard] [-AllowUsageRegressionWrite] [-DisableAutoUpdate] [-CheckAutoUpdateNow] [-AutoUpdateDryRun] [-AutoUpdateCheckMinutes 30] [-AutoUpdateCleanupAfterHours 24]"
  Write-Host ""
  Write-Host "常用参数："
  Write-Host "  -Once        只执行一次导出后退出（建议搭配 -NoImport 做验证）"
  Write-Host "  -NoImport    禁用启动导入"
  Write-Host "  -ForceImport 强制启动导入（无视去重判定）"
  Write-Host "  -CpaExePath  指定 cli-proxy-api.exe 路径（相对仓库根目录）"
  Write-Host "  -ManagementKey 明文管理密钥（可选；会优先覆盖 config/file/env；也可用 `$env:CPA_MANAGEMENT_KEY）"
  Write-Host "  -ManagementKeyFile 明文管理密钥文件路径（默认 .secrets\\cpa-management-key.txt；可用 enc::dpapi:: 加密格式）"
  Write-Host "  -Takeover    遇到 401/403 时可尝试自动接管旧实例（仅本机 BaseUrl + 进程名校验通过时才执行）"
  Write-Host "  -EnableCpaGuard  检测到 cpa（cli-proxy-api.exe）退出时自动拉起"
  Write-Host "  -EnableCcsGuard  检测到 ccs（cc switch / cc-switch.exe）退出时自动拉起"
  Write-Host "  -CcsProcessName / -CcsSubCommandKeyword  指定 ccs 识别规则（默认自动推断）"
  Write-Host "  -CcsStartFilePath / -CcsStartArguments    指定 ccs 自动拉起命令（默认自动探测安装路径）"
  Write-Host "  -StopCpaOnExit  仅当脚本自动启动了 CPA 时，退出时停止该进程（默认不停止）"
  Write-Host "  -WriteEvenIfUnchanged  即使内容未变也写盘（默认：内容未变跳过写盘）"
  Write-Host "  -AllowUsageRegressionWrite  允许回退统计覆盖写盘（默认关闭）"
  Write-Host "  -DisableAutoUpdate  禁用本机 cpa 自动更新"
  Write-Host "  -CheckAutoUpdateNow  服务就绪后立即执行一次 cpa 更新检查"
  Write-Host "  -AutoUpdateDryRun  只检查并输出更新计划，不执行预下载或切换"
  Write-Host "  -AutoUpdateCheckMinutes  自动更新检查间隔（默认 30 分钟）"
  Write-Host "  -AutoUpdateCleanupAfterHours  新版持续健康运行多久后清理旧版与更新临时文件（默认 24 小时）"
  Write-Host "  -SelfTest    运行本地自检（不依赖服务）"
  Write-Host ""
  Write-Host "说明："
  Write-Host "  - 管理密钥默认从 config.yaml 的 remote-management 下读取（例如 secret-key/secret_key/secretKey/management-key；不会打印到日志）。"
  Write-Host "  - 若 config.yaml 中的 secret-key 缺失/为空，或为 bcrypt 哈希（例如以 `$2a$` 开头），脚本会提示输入一次明文管理密钥，并默认自动写入 .secrets\\cpa-management-key.txt（DPAPI 加密，仅当前 Windows 用户可解密）。"
  Write-Host "  - 你也可以把明文管理密钥写到 .secrets\\cpa-management-key.txt（建议配合 .gitignore，避免误提交）。"
  Write-Host "  - 脚本启动时若检测到 CPA 未运行，会自动从仓库根目录启动 cli-proxy-api.exe（WorkingDirectory=repo root）。"
  Write-Host "  - 本机 BaseUrl 且非 -Once 模式下，默认启用 cpa 自动更新：先在 .update-cache\\staging\\ 预下载/校验/解压，再在切换前做一次最终导出，成功后把旧版与更新临时文件移到 .update-cache\\cleanup-pending\\ 并打标；若新版持续健康运行满设定小时数后自动清理。"
  Write-Host "  - 可用 -CheckAutoUpdateNow 手动触发一次立即检查；若再叠加 -AutoUpdateDryRun，则只输出计划，不下载、不切换。"
  Write-Host "  - 自动更新失败现场会保留在 .update-cache\\failed\\；异常默认只记日志，不会中断使用统计导出与守护。"
  Write-Host "  - 输出文件为单一最新：使用统计\\usage-latest.json（原子覆盖写）；增量归档默认写入 使用统计\\归档\\。"
  Write-Host ""
}

function Get-CpaHttpStatusCode {
  param([Parameter(Mandatory = $true)] $ErrorRecord)
  $ex = $ErrorRecord.Exception
  try {
    if ($null -ne $ex -and $null -ne $ex.GetType() -and $ex.GetType().FullName -eq 'Microsoft.PowerShell.Commands.HttpResponseException') {
      if ($null -ne $ex.Response -and $null -ne $ex.Response.StatusCode) {
        return [int]$ex.Response.StatusCode
      }
    }

    if ($ex -is [System.Net.WebException] -and $null -ne $ex.Response -and $ex.Response -is [System.Net.HttpWebResponse]) {
      return [int]$ex.Response.StatusCode
    }
    if ($null -ne $ex.Response -and $null -ne $ex.Response.StatusCode) {
      return [int]$ex.Response.StatusCode
    }
  }
  catch {
    return $null
  }
  return $null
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
    TimeoutSec = 10
  }
  if ($Method -match '^(POST|PUT|PATCH)$' -and $null -ne $Body) {
    $requestParams['Body'] = $Body
    $requestParams['ContentType'] = 'application/json'
  }

  # 兼容 Windows PowerShell 5.1：避免 Invoke-WebRequest 触发 IE 解析依赖导致空引用异常。
  $invokeWebRequestCmd = Get-Command Invoke-WebRequest -ErrorAction Stop
  if ($invokeWebRequestCmd.Parameters.ContainsKey('UseBasicParsing')) {
    $requestParams['UseBasicParsing'] = $true
  }

  $resp = Invoke-WebRequest @requestParams
  $content = $resp.Content
  if ($null -eq $content) { $content = '' }
  return $content
}

function Invoke-CpaJsonRequestResponse {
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
    TimeoutSec = 10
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
  return @{
    Content = $content
    Headers = $resp.Headers
    StatusCode = if ($null -ne $resp.StatusCode) { [int]$resp.StatusCode } else { 0 }
  }
}

function Get-CpaResponseHeaderValue {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Headers,
    [Parameter(Mandatory = $true)]
    [string[]] $Names
  )

  if ($null -eq $Headers) {
    return ''
  }

  foreach ($name in @($Names)) {
    if ([string]::IsNullOrWhiteSpace($name)) { continue }

    try {
      if ($Headers -is [System.Collections.IDictionary]) {
        foreach ($key in $Headers.Keys) {
          if ([string]::Equals([string]$key, $name, [System.StringComparison]::OrdinalIgnoreCase)) {
            $value = $Headers[$key]
            if ($value -is [System.Collections.IEnumerable] -and -not ($value -is [string])) {
              foreach ($item in $value) {
                $text = [string]$item
                if (-not [string]::IsNullOrWhiteSpace($text)) {
                  return $text.Trim()
                }
              }
            }
            else {
              $text = [string]$value
              if (-not [string]::IsNullOrWhiteSpace($text)) {
                return $text.Trim()
              }
            }
          }
        }
      }
      else {
        $property = $Headers.PSObject.Properties[$name]
        if ($null -ne $property) {
          $text = [string]$property.Value
          if (-not [string]::IsNullOrWhiteSpace($text)) {
            return $text.Trim()
          }
        }
      }
    }
    catch {
    }
  }

  return ''
}

function Get-CpaVersionInfoFromHeaders {
  [CmdletBinding()]
  param(
    $Headers
  )

  $rawVersion = Get-CpaResponseHeaderValue -Headers $Headers -Names @('x-cpa-version', 'x-server-version')
  $buildDate = Get-CpaResponseHeaderValue -Headers $Headers -Names @('x-cpa-build-date', 'x-server-build-date')
  return @{
    RawVersion = $rawVersion
    Version = Normalize-CpaVersion -Version $rawVersion
    BuildDate = $buildDate
  }
}

function Get-CpaUsageExportResponse {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers
  )

  $url = "$BaseUrl/v0/management/usage/export"
  return (Invoke-CpaJsonRequestResponse -Method 'GET' -Uri $url -Headers $Headers)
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
  return Invoke-CpaJsonRequest -Method 'GET' -Uri $url -Headers $Headers
}

function Parse-CpaJsonAsHashtable {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $JsonText
  )

  function ConvertTo-CpaHashtableDeep {
    param(
      [Parameter(Mandatory = $true)]
      $Value
    )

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
        $arr += (ConvertTo-CpaHashtableDeep -Value $item)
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

  try {
    $convertCmd = Get-Command ConvertFrom-Json -ErrorAction Stop

    # PowerShell 7+ 支持 -AsHashtable，可避免额外的深拷贝转换，显著提升大 JSON 的解析速度。
    $hasDepth = $convertCmd.Parameters.ContainsKey('Depth')
    $hasAsHashtable = $convertCmd.Parameters.ContainsKey('AsHashtable')

    if ($hasAsHashtable) {
      $obj = if ($hasDepth) {
        $JsonText | ConvertFrom-Json -Depth 100 -AsHashtable
      }
      else {
        $JsonText | ConvertFrom-Json -AsHashtable
      }

      return $obj
    }

    $obj = if ($hasDepth) { $JsonText | ConvertFrom-Json -Depth 100 } else { $JsonText | ConvertFrom-Json }

    return (ConvertTo-CpaHashtableDeep -Value $obj)
  }
  catch {
    # 兼容极端情况下的 JSON/编码问题：保持错误明确
    throw "JSON 解析失败：$($_.Exception.Message)"
  }
}

function Get-CpaRunningProcessIds {
  [CmdletBinding()]
  param()

  try {
    return @(Get-Process -Name 'cli-proxy-api' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
  }
  catch {
    return @()
  }
}

function Wait-CpaServiceReady {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers,
    [int] $StartedProcessId,
    [int[]] $KnownRunningProcessIds = @(),
    [string] $ConfigPathForHint = 'config.yaml',
    [switch] $IsLocalBaseUrl,
    [switch] $ReturnAuthFailureStatus
  )

  Write-Host ("[{0}] 等待服务就绪：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $BaseUrl)
  $attempt = 0
  while ($true) {
    $attempt++
    try {
      [void](Get-CpaUsageExportRaw -BaseUrl $BaseUrl -Headers $Headers)
      Write-Host ("[{0}] 服务已就绪" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      return @{
        ServiceReady    = $true
        AuthFailure     = $false
        StatusCode      = 0
        RunningProcessIds = @()
      }
    }
    catch {
      if ($StartedProcessId) {
        $p = Get-Process -Id $StartedProcessId -ErrorAction SilentlyContinue
        if ($null -eq $p) {
          throw "cli-proxy-api.exe 在等待期间已退出（PID=$StartedProcessId）。请检查 logs\\ 或 config.yaml 配置。"
        }
      }

      $status = Get-CpaHttpStatusCode -ErrorRecord $_
      if ($status -eq 401 -or $status -eq 403) {
        $runningPids = @()
        if ($KnownRunningProcessIds) {
          $runningPids += $KnownRunningProcessIds
        }
        if ($IsLocalBaseUrl) {
          $runningPids += (Get-CpaRunningProcessIds)
        }
        if ($StartedProcessId) {
          $runningPids += $StartedProcessId
        }

        $runningPids = @($runningPids | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
        if ($ReturnAuthFailureStatus) {
          return @{
            ServiceReady      = $false
            AuthFailure       = $true
            StatusCode        = [int]$status
            RunningProcessIds = $runningPids
          }
        }

        throw (New-CpaAuthFailureMessage -StatusCode $status -BaseUrl $BaseUrl -ConfigPathForHint $ConfigPathForHint -RunningProcessIds $runningPids -IncludeTakeoverHint:$IsLocalBaseUrl)
      }
      if ($status -eq 404) {
        throw "接口不存在（HTTP 404）：请确认 BaseUrl 是否指向 CLI Proxy API 服务根地址（例如 http://127.0.0.1:8317）。"
      }

      if ($attempt -eq 1 -or ($attempt % 10 -eq 0)) {
        $msg = $_.Exception.Message
        Write-Host ("[{0}] 尚未就绪，重试中...（{1}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg)
      }
      Start-Sleep -Seconds 1
    }
  }
}

function Get-CpaUsageSummaryFromRaw {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $RawJson
  )

  $export = Parse-CpaJsonAsHashtable -JsonText $RawJson
  return (Get-CpaUsageExportSummary -Export $export)
}

function Get-CpaUsageBackupDir {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $DestinationPath
  )

  $destDir = Split-Path -Parent $DestinationPath
  if ([string]::IsNullOrWhiteSpace($destDir)) {
    throw "无法解析输出目录：$DestinationPath"
  }

  $backupDir = Join-Path $destDir '归档'
  if (-not (Test-Path -Path $backupDir)) {
    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
  }
  return $backupDir
}

function Trim-CpaUsageBackupFiles {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BackupDir,
    [Parameter(Mandatory = $true)]
    [string] $FilePrefix,
    [int] $KeepCount = 24
  )

  if (-not (Test-Path -Path $BackupDir)) {
    return
  }

  $files = @(Get-ChildItem -Path $BackupDir -File -Filter ("{0}-*.json" -f $FilePrefix) -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  if ($files.Count -le $KeepCount) {
    return
  }

  $toDelete = @($files | Select-Object -Skip $KeepCount)
  foreach ($f in $toDelete) {
    try {
      Remove-Item -Force -Path $f.FullName -ErrorAction Stop
    }
    catch {
    }
  }
}

function New-CpaZeroUsageExport {
  [CmdletBinding()]
  param(
    [int] $Version = 1
  )

  return @{
    version = $Version
    exported_at = (Get-Date).ToString('o')
    usage = @{
      total_requests = 0L
      success_count = 0L
      failure_count = 0L
      total_tokens = 0L
      apis = @{}
      requests_by_day = @{}
      requests_by_hour = @{}
      tokens_by_day = @{}
      tokens_by_hour = @{}
    }
  }
}

function Write-CpaUsageArchiveIfDue {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $CurrentRaw,
    [Parameter(Mandatory = $true)]
    [string] $DestinationPath,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir,
    [ValidateRange(1, 1440)]
    [int] $IntervalMinutes = 10,
    [int] $KeepCount = 1008
  )

  $archiveDir = Get-CpaUsageBackupDir -DestinationPath $DestinationPath
  $now = Get-Date
  $plan = Get-CpaUsageArchivePlan -ArchiveDir $archiveDir -Now $now -IntervalMinutes $IntervalMinutes
  if (-not $plan.Due) {
    return @{ Written = $false; Reason = 'same-slot'; ArchivePath = $plan.ArchivePath; Mode = '' }
  }

  $desiredCheckpointMode = Get-CpaUsageArchiveCheckpointMode -Now $now -IntervalMinutes $IntervalMinutes -FullCheckpointMinutes 30
  $archiveMode = 'full'
  $currentExport = Parse-CpaJsonAsHashtable -JsonText $CurrentRaw
  $archiveExport = $currentExport
  if ($desiredCheckpointMode -eq 'incremental') {
    $latestArchive = @(Get-ChildItem -Path $archiveDir -File -Filter 'usage-archive-*.json' -ErrorAction SilentlyContinue | Where-Object {
      if ($_.FullName -eq $plan.ArchivePath) {
        return $false
      }
      $assessment = Get-CpaUsageArchiveAssessment -Path $_.FullName
      return (-not $assessment.IsDirty)
    } | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
    if ($latestArchive.Count -gt 0) {
      $deltaExport = New-CpaUsageDeltaExportSinceTimestamp -Export $currentExport -Since ([datetimeoffset]$latestArchive[0].LastWriteTime)
      if ($null -eq $deltaExport) {
        $version = if ($currentExport.ContainsKey('version')) { [int]$currentExport['version'] } else { 1 }
        $archiveExport = New-CpaZeroUsageExport -Version $version
        $archiveMode = 'incremental-empty'
      }
      else {
        $archiveExport = $deltaExport
        $archiveMode = 'incremental'
      }
    }
  }

  $archiveRaw = New-CpaUsageArchiveRaw -Export $archiveExport -SlotId $plan.SlotId -Mode $archiveMode -IsClean
  Write-CpaAtomicFile -Content $archiveRaw -DestinationPath $plan.ArchivePath -SessionDir $SessionDir
  $usageDir = Split-Path -Parent $DestinationPath
  $cleanupResult = Invoke-CpaUsageDirectoryCleanup -UsageDir $usageDir -Now (Get-Date) -SessionDir $SessionDir
  $overwroteDirtyArchive = ($null -ne $plan.ExistingAssessment -and $plan.ExistingAssessment.IsDirty)
  return @{
    Written = $true
    Reason = ''
    ArchivePath = $plan.ArchivePath
    Mode = $archiveMode
    CleanupResult = $cleanupResult
    OverwroteDirtyArchive = $overwroteDirtyArchive
    DirtyArchiveReason = if ($overwroteDirtyArchive) { [string]$plan.ExistingAssessment.Reason } else { '' }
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

function Get-CpaArchiveSnapshotInfos {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $ArchiveDir
  )

  if (-not (Test-Path -Path $ArchiveDir)) {
    return @()
  }

  $snapshots = foreach ($file in @(Get-ChildItem -Path $ArchiveDir -File -Filter 'usage-archive-*.json' -ErrorAction SilentlyContinue)) {
    $assessment = Get-CpaUsageArchiveAssessment -Path $file.FullName
    if ($assessment.IsDirty) {
      continue
    }

    try {
      $raw = Get-Content -Path $file.FullName -Raw -Encoding UTF8
      $export = Parse-CpaJsonAsHashtable -JsonText $raw
      $summary = Get-CpaUsageExportSummary -Export $export
      if (-not $summary.Valid) {
        continue
      }

      [pscustomobject]@{
        Path = $file.FullName
        Name = $file.Name
        Raw = $raw
        Export = $export
        Summary = $summary
        Length = $file.Length
        LastWriteTime = $file.LastWriteTime
      }
    }
    catch {
    }
  }

  return @($snapshots)
}

function Get-CpaBusinessLogReplayBundle {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $LogDir
  )

  if (-not (Test-Path -Path $LogDir)) {
    return @{ Files = @(); Lines = @() }
  }

  $logFiles = @(Get-ChildItem -Path $LogDir -File -Filter 'main*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
  if ($logFiles.Count -eq 0) {
    return @{ Files = @(); Lines = @() }
  }

  $lines = New-Object System.Collections.ArrayList
  foreach ($logFile in $logFiles) {
    foreach ($line in (Get-Content -Path $logFile.FullName -Encoding UTF8)) {
      if ($line -like '*"/v1/chat/completions"*' -or $line -like '*"/v1/responses"*' -or $line -like '*"/v1/messages"*' -or $line -like '*"/v1/embeddings"*') {
        [void]$lines.Add($line)
      }
    }
  }

  return @{
    Files = @($logFiles | ForEach-Object { $_.FullName })
    Lines = @($lines)
  }
}

function Write-CpaUsageCleanupLog {
  [CmdletBinding()]
  param(
    $CleanupResult,
    [string] $Prefix = '已整理使用统计目录'
  )

  if ($null -eq $CleanupResult) {
    return
  }

  $totalRemoved = [int]$CleanupResult.RemovedRootFiles + [int]$CleanupResult.RemovedBackupDirs + [int]$CleanupResult.RemovedArchiveNonArchiveFiles + [int]$CleanupResult.RemovedArchiveFiles
  if ($totalRemoved -gt 0) {
    Write-Host (("[{0}] {1}：根目录清理 {2}，移除旧备份目录 {3}，归档杂项清理 {4}，归档分层收口 {5}。") -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Prefix, $CleanupResult.RemovedRootFiles, $CleanupResult.RemovedBackupDirs, $CleanupResult.RemovedArchiveNonArchiveFiles, $CleanupResult.RemovedArchiveFiles)
  }

  $upgradedArchiveCount = [int]$CleanupResult.UpgradedArchiveCount
  if ($upgradedArchiveCount -gt 0) {
    Write-Host (("[{0}] 旧归档 metadata 已无损升级：{1} 个。") -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $upgradedArchiveCount)
  }

  $dirtyFindings = @($CleanupResult.DirtyArchiveFindings)
  if ($dirtyFindings.Count -gt 0) {
    $dirtyText = @($dirtyFindings | ForEach-Object {
      '{0}（{1}; requests={2}; days={3}; details={4}）' -f $_.Name, $_.Reason, $_.TotalRequests, $_.DayCount, $_.DetailsCount
    }) -join '；'
    Write-Host (("[{0}] 异常归档过滤命中：{1}") -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $dirtyText)
  }
}

function Repair-CpaUsageLatestIfNeeded {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $OutputFullPath,
    [Parameter(Mandatory = $true)]
    [string] $UsageDir,
    [Parameter(Mandatory = $true)]
    [string] $RepoRoot,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir,
    [Parameter(Mandatory = $true)]
    [string] $ServiceRaw,
    [Parameter(Mandatory = $true)]
    [string] $NormalizedBaseUrl,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers,
    [string] $OutputPathForLog = '使用统计\usage-latest.json'
  )

  $result = @{
    Attempted = $false
    Repaired = $false
    CurrentValid = $true
    Source = 'current'
    Summary = $null
    Message = ''
    SnapshotPath = ''
    ReplayedLogFiles = @()
    ReplayedLogRequestCount = 0L
    CleanupResult = $null
    Plan = $null
  }

  if (-not (Test-Path -Path $OutputFullPath)) {
    return $result
  }

  $currentSummary = $null
  try {
    $currentRaw = Get-Content -Path $OutputFullPath -Raw -Encoding UTF8
    $currentSummary = Get-CpaUsageSummaryFromRaw -RawJson $currentRaw
    if ($currentSummary.Valid) {
      $result.Summary = $currentSummary
      return $result
    }

    $result.Attempted = $true
    $result.CurrentValid = $false
    $result.Message = 'usage-latest.json 结构可读但统计摘要无效'
  }
  catch {
    $result.Attempted = $true
    $result.CurrentValid = $false
    $result.Message = $_.Exception.Message
  }

  $serviceSummary = $null
  try {
    $serviceSummary = Get-CpaUsageSummaryFromRaw -RawJson $ServiceRaw
  }
  catch {
    $serviceSummary = @{ Valid = $false; TotalRequests = 0L; TotalTokens = 0L; DetailsCount = 0L; DayCount = 0; DayMin = ''; DayMax = '' }
  }

  $archiveDir = Get-CpaUsageBackupDir -DestinationPath $OutputFullPath
  $snapshots = @(Get-CpaArchiveSnapshotInfos -ArchiveDir $archiveDir)
  $bestSnapshot = if ($snapshots.Count -gt 0) { Select-BestCpaUsageSnapshot -Snapshots $snapshots } else { $null }
  $logBundle = Get-CpaBusinessLogReplayBundle -LogDir (Join-Path $RepoRoot 'logs')
  $plan = Get-CpaUsageLatestAutoRepairPlan -CurrentSummary $currentSummary -ServiceSummary $serviceSummary -BestSnapshotSummary $(if ($null -ne $bestSnapshot) { $bestSnapshot.Summary } else { $null }) -HasBusinessLogs:($logBundle.Files.Count -gt 0)
  $result.Plan = $plan

  if (-not $plan.CanRepair) {
    $result.Source = 'none'
    $result.Message = ('{0}；且当前没有可用的服务端健康导出、干净归档或业务日志可用于自动恢复。' -f $result.Message)
    return $result
  }

  switch ($plan.PreferredSource) {
    'service-export' {
      Write-CpaAtomicFile -Content $ServiceRaw -DestinationPath $OutputFullPath -SessionDir $SessionDir
      $result.Repaired = $true
      $result.Source = 'service-export'
      $result.Summary = $serviceSummary
      return $result
    }

    'snapshot' {
      $importUrl = "$NormalizedBaseUrl/v0/management/usage/import"
      [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $Headers -Body $bestSnapshot.Raw)
      $finalRaw = Get-CpaUsageExportRaw -BaseUrl $NormalizedBaseUrl -Headers $Headers
      Write-CpaAtomicFile -Content $finalRaw -DestinationPath $OutputFullPath -SessionDir $SessionDir
      $result.Repaired = $true
      $result.Source = 'snapshot'
      $result.SnapshotPath = $bestSnapshot.Path
      $result.Summary = Get-CpaUsageSummaryFromRaw -RawJson $finalRaw
      return $result
    }

    'snapshot+logs' {
      $importUrl = "$NormalizedBaseUrl/v0/management/usage/import"
      [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $Headers -Body $bestSnapshot.Raw)
      $result.SnapshotPath = $bestSnapshot.Path
      $result.ReplayedLogFiles = @($logBundle.Files)

      if ($logBundle.Lines.Count -gt 0) {
        $recoveryExport = New-CpaUsageRecoveryExportFromLogLines -BaseExport $bestSnapshot.Export -LogLines @($logBundle.Lines)
        if ($null -ne $recoveryExport) {
          $recoveryRaw = $recoveryExport | ConvertTo-Json -Depth 100 -Compress
          $recoverySummary = Get-CpaUsageExportSummary -Export $recoveryExport
          $result.ReplayedLogRequestCount = [int64]$recoverySummary.TotalRequests
          [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $Headers -Body $recoveryRaw)
        }
      }

      $finalRaw = Get-CpaUsageExportRaw -BaseUrl $NormalizedBaseUrl -Headers $Headers
      Write-CpaAtomicFile -Content $finalRaw -DestinationPath $OutputFullPath -SessionDir $SessionDir
      $cleanupResult = Invoke-CpaUsageDirectoryCleanup -UsageDir $UsageDir -Now (Get-Date) -SessionDir $SessionDir
      $result.CleanupResult = $cleanupResult
      $result.Repaired = $true
      $result.Source = 'snapshot+logs'
      $result.Summary = Get-CpaUsageSummaryFromRaw -RawJson $finalRaw
      return $result
    }

    default {
      $result.Source = [string]$plan.PreferredSource
      $result.Message = ('{0}；未识别的恢复策略：{1}' -f $result.Message, $plan.PreferredSource)
      return $result
    }
  }
}

if ($Help) {
  Show-CpaUsagePersistHelp
  exit 0
}

if ($SelfTest) {
  $testsPath = Join-Path $scriptDir 'cpa-usage-persist.Tests.ps1'
  if (-not (Test-Path -Path $testsPath)) {
    throw "缺少测试脚本：$testsPath"
  }
  & $testsPath
  exit 0
}

function Invoke-CpaBasicWebRequest {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Uri,
    [hashtable] $Headers = @{},
    [string] $OutFile = '',
    [ValidateRange(5, 600)]
    [int] $TimeoutSec = 60
  )

  $params = @{
    Method = 'GET'
    Uri = $Uri
    TimeoutSec = $TimeoutSec
  }
  if ($Headers.Count -gt 0) {
    $params['Headers'] = $Headers
  }
  if (-not [string]::IsNullOrWhiteSpace($OutFile)) {
    $params['OutFile'] = $OutFile
  }

  $invokeWebRequestCmd = Get-Command Invoke-WebRequest -ErrorAction Stop
  if ($invokeWebRequestCmd.Parameters.ContainsKey('UseBasicParsing')) {
    $params['UseBasicParsing'] = $true
  }

  return (Invoke-WebRequest @params)
}

function Get-CpaLatestVersionFromService {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers
  )

  $url = "$BaseUrl/v0/management/latest-version"
  $response = Invoke-CpaJsonRequestResponse -Method 'GET' -Uri $url -Headers $Headers
  $payload = Parse-CpaJsonAsHashtable -JsonText ([string]$response.Content)
  $latestVersion = [string](Get-CpaObjectMemberValue -Object $payload -Name 'latest-version' -Default '')
  if ([string]::IsNullOrWhiteSpace($latestVersion)) {
    $latestVersion = [string](Get-CpaObjectMemberValue -Object $payload -Name 'latest_version' -Default '')
  }
  if ([string]::IsNullOrWhiteSpace($latestVersion)) {
    $latestVersion = [string](Get-CpaObjectMemberValue -Object $payload -Name 'latest' -Default '')
  }
  return (Normalize-CpaVersion -Version $latestVersion)
}

function Get-CpaCurrentVersionInfo {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [hashtable] $Headers
  )

  try {
    $response = Invoke-CpaJsonRequestResponse -Method 'GET' -Uri ("{0}/v0/management/config" -f $BaseUrl) -Headers $Headers
    $info = Get-CpaVersionInfoFromHeaders -Headers $response.Headers
    if (-not [string]::IsNullOrWhiteSpace($info.Version)) {
      return $info
    }
  }
  catch {
  }

  $exportResponse = Get-CpaUsageExportResponse -BaseUrl $BaseUrl -Headers $Headers
  return (Get-CpaVersionInfoFromHeaders -Headers $exportResponse.Headers)
}

function Get-CpaGitHubLatestReleaseInfo {
  [CmdletBinding()]
  param()

  $headers = @{
    'User-Agent' = 'CLIProxyAPI-usage-persist'
    'Accept' = 'application/vnd.github+json'
  }
  $response = Invoke-CpaBasicWebRequest -Uri 'https://api.github.com/repos/router-for-me/CLIProxyAPI/releases/latest' -Headers $headers -TimeoutSec 30
  $payload = Parse-CpaJsonAsHashtable -JsonText ([string]$response.Content)
  return @{
    TagName = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $payload -Name 'tag_name' -Default ''))
    Draft = [bool](Get-CpaObjectMemberValue -Object $payload -Name 'draft' -Default $false)
    PreRelease = [bool](Get-CpaObjectMemberValue -Object $payload -Name 'prerelease' -Default $false)
    Assets = @((Get-CpaObjectMemberValue -Object $payload -Name 'assets' -Default @()))
  }
}

function Get-CpaAutoUpdatePaths {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $RepoRoot
  )

  $root = Join-Path $RepoRoot '.update-cache'
  return @{
    Root = $root
    StatePath = Join-Path $root 'state.json'
    StagingRoot = Join-Path $root 'staging'
    CleanupRoot = Join-Path $root 'cleanup-pending'
    FailedRoot = Join-Path $root 'failed'
  }
}

function Get-CpaAutoUpdateSafeToken {
  [CmdletBinding()]
  param(
    [string] $Value
  )

  $normalized = Normalize-CpaVersion -Version $Value
  if ([string]::IsNullOrWhiteSpace($normalized)) {
    $normalized = if ($null -eq $Value) { '' } else { $Value.Trim() }
  }
  $safe = ($normalized -replace '[^A-Za-z0-9_.-]+', '-').Trim('-')
  if ([string]::IsNullOrWhiteSpace($safe)) {
    return 'unknown'
  }
  return $safe
}

function Get-CpaAutoUpdateState {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $StatePath
  )

  if (-not (Test-Path -Path $StatePath)) {
    return $null
  }

  $raw = Get-Content -Path $StatePath -Raw -Encoding UTF8
  if ([string]::IsNullOrWhiteSpace($raw)) {
    return $null
  }

  return (Parse-CpaJsonAsHashtable -JsonText $raw)
}

function Set-CpaAutoUpdateState {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $State,
    [Parameter(Mandatory = $true)]
    [string] $StatePath,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir
  )

  $raw = $State | ConvertTo-Json -Depth 20
  Write-CpaAtomicFile -Content $raw -DestinationPath $StatePath -SessionDir $SessionDir
}

function Clear-CpaAutoUpdateState {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $StatePath
  )

  if (Test-Path -Path $StatePath) {
    Remove-Item -Force -Path $StatePath
  }
}

function Get-CpaFileSha256Hex {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Path
  )

  if (-not (Test-Path -Path $Path)) {
    throw "文件不存在，无法计算 SHA256：$Path"
  }

  $hash = Get-FileHash -Algorithm SHA256 -Path $Path -ErrorAction Stop
  return ([string]$hash.Hash).ToLowerInvariant()
}

function Invoke-CpaAutoUpdateStage {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $StagePlan,
    [Parameter(Mandatory = $true)]
    $UpdatePaths,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir,
    [ValidateRange(1, 168)]
    [int] $CleanupAfterHours = 24
  )

  foreach ($dir in @($UpdatePaths.Root, $UpdatePaths.StagingRoot, $UpdatePaths.CleanupRoot, $UpdatePaths.FailedRoot)) {
    if (-not (Test-Path -Path $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
  }

  $targetVersion = [string]$StagePlan.TargetVersion
  $stageToken = Get-CpaAutoUpdateSafeToken -Value $targetVersion
  $stagingDir = Join-Path $UpdatePaths.StagingRoot $stageToken
  $manifestPath = Join-Path $stagingDir 'stage.json'
  $checksumsPath = Join-Path $stagingDir 'checksums.txt'
  $packagePath = Join-Path $stagingDir ([string]$StagePlan.AssetName)
  $extractDir = Join-Path $stagingDir 'extracted'
  $preparedExePath = Join-Path $extractDir 'cli-proxy-api.exe'

  if (Test-Path -Path $manifestPath) {
    try {
      $existingManifest = Get-CpaAutoUpdateState -StatePath $manifestPath
      $existingTargetVersion = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $existingManifest -Name 'TargetVersion' -Default ''))
      $existingPreparedExePath = [string](Get-CpaObjectMemberValue -Object $existingManifest -Name 'PreparedExePath' -Default '')
      if ([string]::IsNullOrWhiteSpace($existingPreparedExePath)) {
        $existingPreparedExePath = $preparedExePath
      }
      if ((Test-Path -Path $existingPreparedExePath) -and [string]::Equals($existingTargetVersion, (Normalize-CpaVersion -Version $targetVersion), [System.StringComparison]::OrdinalIgnoreCase)) {
        $preparedExeSha256 = Get-CpaFileSha256Hex -Path $existingPreparedExePath
        return @{
          Reused = $true
          TargetVersion = $existingTargetVersion
          StagingDir = $stagingDir
          ManifestPath = $manifestPath
          ChecksumsPath = $checksumsPath
          PackagePath = $packagePath
          PreparedExePath = $existingPreparedExePath
          PreparedExeSha256 = $preparedExeSha256
          CleanupAfterHours = [int](Get-CpaObjectMemberValue -Object $existingManifest -Name 'CleanupAfterHours' -Default $CleanupAfterHours)
        }
      }
    }
    catch {
    }

    Remove-Item -Recurse -Force -Path $stagingDir -ErrorAction SilentlyContinue
  }

  New-Item -ItemType Directory -Force -Path $stagingDir | Out-Null

  Invoke-CpaBasicWebRequest -Uri ([string]$StagePlan.ChecksumsUrl) -OutFile $checksumsPath -TimeoutSec 30 | Out-Null
  $checksumsText = Get-Content -Path $checksumsPath -Raw -Encoding UTF8
  $checksumMap = Convert-CpaGitHubChecksumsTextToMap -ChecksumsText $checksumsText
  $expectedPackageSha256 = [string](Get-CpaObjectMemberValue -Object $checksumMap -Name ([string]$StagePlan.AssetName) -Default '')
  if ([string]::IsNullOrWhiteSpace($expectedPackageSha256)) {
    throw "checksums.txt 未找到目标资产校验值：$($StagePlan.AssetName)"
  }

  $downloadRequired = $true
  if (Test-Path -Path $packagePath) {
    try {
      $existingPackageSha256 = Get-CpaFileSha256Hex -Path $packagePath
      if ([string]::Equals($existingPackageSha256, $expectedPackageSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
        $downloadRequired = $false
      }
    }
    catch {
      $downloadRequired = $true
    }
  }

  if ($downloadRequired) {
    $downloadTempPath = Join-Path $SessionDir ("download-{0}.tmp" -f ([guid]::NewGuid().ToString('N')))
    try {
      Invoke-CpaBasicWebRequest -Uri ([string]$StagePlan.AssetUrl) -OutFile $downloadTempPath -TimeoutSec 180 | Out-Null
      $downloadedPackageSha256 = Get-CpaFileSha256Hex -Path $downloadTempPath
      if (-not [string]::Equals($downloadedPackageSha256, $expectedPackageSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "下载后的 ZIP 校验失败：expected=$expectedPackageSha256, actual=$downloadedPackageSha256"
      }
      Move-Item -Force -Path $downloadTempPath -Destination $packagePath
    }
    finally {
      if (Test-Path -Path $downloadTempPath) {
        Remove-Item -Force -Path $downloadTempPath
      }
    }
  }

  if (Test-Path -Path $extractDir) {
    Remove-Item -Recurse -Force -Path $extractDir
  }
  Expand-Archive -Path $packagePath -DestinationPath $extractDir -Force
  if (-not (Test-Path -Path $preparedExePath)) {
    throw "更新包内缺少 cli-proxy-api.exe：$packagePath"
  }

  $preparedExeSha256 = Get-CpaFileSha256Hex -Path $preparedExePath
  $manifest = @{
    Schema = 1
    Status = 'prepared'
    TargetVersion = (Normalize-CpaVersion -Version $targetVersion)
    AssetName = [string]$StagePlan.AssetName
    AssetUrl = [string]$StagePlan.AssetUrl
    ChecksumsUrl = [string]$StagePlan.ChecksumsUrl
    ExpectedPackageSha256 = $expectedPackageSha256
    PackagePath = $packagePath
    ChecksumsPath = $checksumsPath
    PreparedExePath = $preparedExePath
    PreparedExeSha256 = $preparedExeSha256
    CleanupAfterHours = $CleanupAfterHours
    PreparedAt = (Get-Date).ToString('o')
  }
  Set-CpaAutoUpdateState -State $manifest -StatePath $manifestPath -SessionDir $SessionDir
  return @{
    Reused = $false
    TargetVersion = [string]$manifest.TargetVersion
    StagingDir = $stagingDir
    ManifestPath = $manifestPath
    ChecksumsPath = $checksumsPath
    PackagePath = $packagePath
    PreparedExePath = $preparedExePath
    PreparedExeSha256 = $preparedExeSha256
    CleanupAfterHours = $CleanupAfterHours
  }
}

function Move-CpaAutoUpdateStageToCleanupPending {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $UpdatePaths,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir,
    [Parameter(Mandatory = $true)]
    [string] $StagingDir,
    [Parameter(Mandatory = $true)]
    [string] $PreviousVersion,
    [Parameter(Mandatory = $true)]
    [string] $TargetVersion,
    [ValidateRange(1, 168)]
    [int] $CleanupAfterHours = 24,
    [datetimeoffset] $SwitchedAt = ([datetimeoffset](Get-Date))
  )

  if (-not (Test-Path -Path $UpdatePaths.CleanupRoot)) {
    New-Item -ItemType Directory -Force -Path $UpdatePaths.CleanupRoot | Out-Null
  }

  $cleanupName = '{0}-{1}' -f $SwitchedAt.ToString('yyyyMMdd-HHmmss'), (Get-CpaAutoUpdateSafeToken -Value $TargetVersion)
  $cleanupDir = Join-Path $UpdatePaths.CleanupRoot $cleanupName
  if (Test-Path -Path $cleanupDir) {
    $cleanupDir = Join-Path $UpdatePaths.CleanupRoot ('{0}-{1}' -f $cleanupName, ([guid]::NewGuid().ToString('N').Substring(0, 6)))
  }

  Move-Item -Path $StagingDir -Destination $cleanupDir
  $cleanupRecordPath = Join-Path $cleanupDir 'cleanup-record.json'
  $cleanupRecord = @{
    Schema = 1
    Status = 'pending-cleanup'
    PreviousVersion = (Normalize-CpaVersion -Version $PreviousVersion)
    NewVersion = (Normalize-CpaVersion -Version $TargetVersion)
    SwitchedAt = $SwitchedAt.ToString('o')
    DeleteAfter = $SwitchedAt.AddHours($CleanupAfterHours).ToString('o')
  }
  Set-CpaAutoUpdateState -State $cleanupRecord -StatePath $cleanupRecordPath -SessionDir $SessionDir
  return @{
    CleanupDir = $cleanupDir
    CleanupRecordPath = $cleanupRecordPath
    CleanupRecord = $cleanupRecord
  }
}

function Move-CpaAutoUpdateStageToFailed {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $UpdatePaths,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir,
    [Parameter(Mandatory = $true)]
    [string] $StagingDir,
    [Parameter(Mandatory = $true)]
    [string] $TargetVersion,
    [Parameter(Mandatory = $true)]
    [string] $Reason
  )

  if (-not (Test-Path -Path $UpdatePaths.FailedRoot)) {
    New-Item -ItemType Directory -Force -Path $UpdatePaths.FailedRoot | Out-Null
  }

  $failedName = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), (Get-CpaAutoUpdateSafeToken -Value $TargetVersion)
  $failedDir = Join-Path $UpdatePaths.FailedRoot $failedName
  if (Test-Path -Path $failedDir) {
    $failedDir = Join-Path $UpdatePaths.FailedRoot ('{0}-{1}' -f $failedName, ([guid]::NewGuid().ToString('N').Substring(0, 6)))
  }

  Move-Item -Path $StagingDir -Destination $failedDir
  $failedRecordPath = Join-Path $failedDir 'failed-record.json'
  $failedRecord = @{
    Schema = 1
    Status = 'failed-rollback'
    TargetVersion = (Normalize-CpaVersion -Version $TargetVersion)
    FailedAt = (Get-Date).ToString('o')
    Reason = $Reason
  }
  Set-CpaAutoUpdateState -State $failedRecord -StatePath $failedRecordPath -SessionDir $SessionDir
  return @{
    FailedDir = $failedDir
    FailedRecordPath = $failedRecordPath
  }
}

function Invoke-CpaAutoUpdateCleanupPending {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $UpdatePaths,
    [string] $CurrentVersion,
    [switch] $CurrentVersionHealthy,
    [datetimeoffset] $Now = ([datetimeoffset](Get-Date))
  )

  $result = @{
    RemovedDirs = @()
    PendingDirs = @()
  }

  if (-not (Test-Path -Path $UpdatePaths.CleanupRoot)) {
    return $result
  }

  foreach ($dir in @(Get-ChildItem -Path $UpdatePaths.CleanupRoot -Directory -ErrorAction SilentlyContinue)) {
    $recordPath = Join-Path $dir.FullName 'cleanup-record.json'
    $record = $null
    try {
      $record = Get-CpaAutoUpdateState -StatePath $recordPath
    }
    catch {
      $record = $null
    }
    if ($null -eq $record) {
      $result['PendingDirs'] += $dir.FullName
      continue
    }

    $plan = Get-CpaAutoUpdateCleanupPlan -CleanupRecord $record -CurrentVersion $CurrentVersion -CurrentVersionHealthy:$CurrentVersionHealthy -Now $Now
    if ($plan.ShouldDelete) {
      Remove-Item -Recurse -Force -Path $dir.FullName -ErrorAction Stop
      $result['RemovedDirs'] += $dir.FullName
    }
    else {
      $result['PendingDirs'] += $dir.FullName
    }
  }

  return $result
}
$baseUrlWasSpecified = $PSBoundParameters.ContainsKey('BaseUrl')
$ccsStartFilePathSpecified = $PSBoundParameters.ContainsKey('CcsStartFilePath')
$ccsProcessNameSpecified = $PSBoundParameters.ContainsKey('CcsProcessName')
$ccsSubCommandKeywordSpecified = $PSBoundParameters.ContainsKey('CcsSubCommandKeyword')
$ccsStartArgumentsSpecified = $PSBoundParameters.ContainsKey('CcsStartArguments')

$configFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $ConfigPath
$outputFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $OutputPath
$usageDir = Split-Path -Parent $outputFullPath
$cpaExeFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $CpaExePath
$ccsStartFilePathInfo = Resolve-CcsStartFilePath -RepoRoot $repoRoot -RequestedStartFilePath $CcsStartFilePath -ResolveRepoPath {
  param([string] $Root, [string] $PathValue)
  return (Resolve-CpaRepoPath -RepoRoot $Root -Path $PathValue)
}
$ccsStartFilePathResolved = [string]$ccsStartFilePathInfo.FilePath

if (-not (Test-Path -Path $configFullPath)) {
  throw "未找到配置文件：$ConfigPath"
}

$configText = Get-Content -Path $configFullPath -Raw -Encoding UTF8
$configSecretKey = Get-CpaManagementKeyFromConfigYamlContent -YamlText $configText
$configSecretKeyNormalized = if ($null -eq $configSecretKey) { '' } else { $configSecretKey.Trim() }
$managementKeyPromptReason = if ([string]::IsNullOrWhiteSpace($configSecretKeyNormalized)) {
  'config-missing'
}
elseif (Test-CpaBcryptHash -Value $configSecretKeyNormalized) {
  'config-bcrypt'
}
else {
  ''
}

$managementKeyFileFullPath = ''
$fileManagementKey = ''
$fileManagementKeyReadError = ''
if (-not [string]::IsNullOrWhiteSpace($ManagementKeyFile)) {
  $managementKeyFileFullPath = Resolve-CpaRepoPath -RepoRoot $repoRoot -Path $ManagementKeyFile
  try {
    $fileManagementKey = Read-CpaManagementKeyFromFile -FilePath $managementKeyFileFullPath
  }
  catch {
    $fileManagementKeyReadError = $_.Exception.Message
    $fileManagementKey = ''
  }
}

$managementKeyResolution = Get-CpaManagementKeyResolutionResult `
  -ConfigSecretKey $configSecretKeyNormalized `
  -OverrideKey $ManagementKey `
  -EnvKey $env:CPA_MANAGEMENT_KEY `
  -FileKey $fileManagementKey `
  -AllowPromptWhenConfigIsBcrypt `
  -AllowPromptWhenConfigIsMissing `
  -PromptForKey {
    if (-not [string]::IsNullOrWhiteSpace($fileManagementKeyReadError)) {
      Write-Host ("[{0}] 检测到现有管理密钥文件不可用：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $fileManagementKeyReadError)
    }

    switch ($managementKeyPromptReason) {
      'config-missing' {
        if (-not [string]::IsNullOrWhiteSpace($managementKeyFileFullPath)) {
          Write-Host ("[{0}] 无法从 config.yaml 解析 remote-management.secret-key（为空或缺失），需要输入一次明文管理密钥。输入后将自动保存到 {1}（DPAPI 加密，仅当前 Windows 用户可解密）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $ManagementKeyFile)
        }
        else {
          Write-Host ("[{0}] 无法从 config.yaml 解析 remote-management.secret-key（为空或缺失），需要输入一次明文管理密钥。当前未配置 -ManagementKeyFile，输入的密钥仅用于本次运行。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        }
      }
      default {
        if (-not [string]::IsNullOrWhiteSpace($managementKeyFileFullPath)) {
          Write-Host ("[{0}] 检测到 config.yaml 中的 remote-management.secret-key 为 bcrypt 哈希，需要输入一次明文管理密钥。输入后将自动保存到 {1}（DPAPI 加密，仅当前 Windows 用户可解密）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $ManagementKeyFile)
        }
        else {
          Write-Host ("[{0}] 检测到 config.yaml 中的 remote-management.secret-key 为 bcrypt 哈希，需要输入一次明文管理密钥。当前未配置 -ManagementKeyFile，输入的密钥仅用于本次运行。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        }
      }
    }

    $securePromptedKey = Read-Host -Prompt '请输入 CPA 管理密钥（输入时不会回显）' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePromptedKey)
    try {
      $plainPromptedKey = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
      if ($null -eq $plainPromptedKey) { $plainPromptedKey = '' }
      return $plainPromptedKey.Trim()
    }
    finally {
      [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
  } `
  -PersistFilePath $managementKeyFileFullPath `
  -PersistPromptedKeyAsDpapi

$requestManagementKey = [string]$managementKeyResolution.Key
if ([string]::IsNullOrWhiteSpace($requestManagementKey)) {
  throw "管理密钥为空：请检查 config.yaml 的 remote-management.secret-key，或使用 -ManagementKey / `$env:CPA_MANAGEMENT_KEY / -ManagementKeyFile 提供明文管理密钥。"
}

if ($managementKeyResolution.Prompted) {
  if ($managementKeyResolution.Persisted) {
    Write-Host ("[{0}] 已自动创建或更新管理密钥文件：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $ManagementKeyFile)
  }
  else {
    Write-Host ("[{0}] 已接收本次运行使用的明文管理密钥，但未持久化到文件。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }
}

$ccsGuardProfile = Resolve-CcsGuardProfile `
  -ResolvedStartFilePath $ccsStartFilePathResolved `
  -ConfiguredProcessName $CcsProcessName `
  -ConfiguredSubCommandKeyword $CcsSubCommandKeyword `
  -ConfiguredStartArguments $CcsStartArguments `
  -ProcessNameSpecified:$ccsProcessNameSpecified `
  -SubCommandKeywordSpecified:$ccsSubCommandKeywordSpecified `
  -StartArgumentsSpecified:$ccsStartArgumentsSpecified

$effectiveCcsProcessName = [string]$ccsGuardProfile.ProcessName
$effectiveCcsSubCommandKeyword = [string]$ccsGuardProfile.SubCommandKeyword
$effectiveCcsStartArguments = [string]$ccsGuardProfile.StartArguments

if ($EnableCcsGuard -and [string]::IsNullOrWhiteSpace($ccsStartFilePathResolved)) {
  throw "启用 ccs 守护时，CcsStartFilePath 不能为空。"
}
if ($EnableCcsGuard -and [string]::IsNullOrWhiteSpace($effectiveCcsProcessName)) {
  throw "启用 ccs 守护时，无法推断 CcsProcessName。"
}

$portFromConfig = Get-CpaPortFromConfigYamlContent -YamlText $configText
if (-not $baseUrlWasSpecified -and $portFromConfig) {
  $BaseUrl = "http://127.0.0.1:$portFromConfig"
}

$normalizedBaseUrl = Normalize-CpaBaseUrl -BaseUrl $BaseUrl
if ($normalizedBaseUrl -eq '') {
  throw "BaseUrl 不能为空。"
}

$headers = @{
  'Accept'           = 'application/json'
  'X-Management-Key' = $requestManagementKey
  'Authorization'    = "Bearer $requestManagementKey"
}

$sessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'usage-persist'
$autoUpdatePaths = Get-CpaAutoUpdatePaths -RepoRoot $repoRoot
$scriptStartedCpa = $false
$startedProcessId = 0
$serviceReady = $false
$lastExportRaw = $null
$enableUsageRegressionGuard = (-not $AllowUsageRegressionWrite)
$lastWrittenSummary = $null
$archiveIntervalMinutes = 10
$skippedRegressionCount = 0
$lastRehydrateAttemptAt = $null
$initialCleanupResult = $null
$detectedRunningPids = @()
$takeoverAttempted = $false
$lastKnownCpaVersion = ''
$autoUpdateEnabled = $false
$autoUpdateExecutionMode = $null
$script:pendingAutoUpdateState = $null
$lastAutoUpdateCheckAt = $null
$lastAutoUpdateCleanupAt = $null
$autoUpdateCleanupCheckMinutes = 10
$script:lastObservedExportHealthy = $false
$script:suspendCpaGuardRestart = $false
$startCpaProcessForGuard = {
  param([string] $ProcessLabel)
  if (-not (Test-Path -Path $cpaExeFullPath)) {
    throw "未找到 cli-proxy-api.exe：$CpaExePath"
  }
  return (Start-CpaProcessFromRepo -CpaExeFullPath $cpaExeFullPath -RepoRoot $repoRoot -ResolveAdditionalProcessIds $getCpaRunningForGuard)
}
$getCpaRunningForGuard = {
  return @(Get-CpaRunningProcessIds)
}
$startCcsProcessForGuard = {
  param([string] $ProcessLabel)
  $startParams = New-CpaManagedStartProcessParams -FilePath $ccsStartFilePathResolved -WorkingDirectory $repoRoot -ArgumentList $effectiveCcsStartArguments
  return (Start-CpaManagedProcess -StartParams $startParams -ResolveAdditionalProcessIds $getCcsRunningForGuard -WindowMinimizeTimeoutMilliseconds 6000 -WindowMinimizePollMilliseconds 150)
}
$getCcsRunningForGuard = {
  return @(Get-CcsRunningProcessIds -CcsProcessName $effectiveCcsProcessName -CcsSubCommandKeyword $effectiveCcsSubCommandKeyword)
}

if ($AllowUsageRegressionWrite) {
  Write-Host ("[{0}] 已启用 -AllowUsageRegressionWrite：将允许统计回退覆盖写盘（不建议长期使用）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
}
else {
  Write-Host ("[{0}] 已启用统计回退保护：检测到总量骤降/日期回退时将拒绝覆盖。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
}

try {
  $baseEndpoint = Get-CpaBaseUrlEndpointInfo -BaseUrl $normalizedBaseUrl
  $isLocalBaseUrl = [bool]$baseEndpoint.IsLocal
  $autoUpdateExecutionMode = Get-CpaAutoUpdateExecutionMode -IsLocalBaseUrl:$isLocalBaseUrl -DisableAutoUpdate:$DisableAutoUpdate -Once:$Once -CheckNow:$CheckAutoUpdateNow -DryRun:$AutoUpdateDryRun
  $autoUpdateEnabled = [bool]$autoUpdateExecutionMode.AutoUpdateEnabled
  $existingAutoUpdateState = Get-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
  if ($null -ne $existingAutoUpdateState) {
    $rollbackExePath = [string](Get-CpaObjectMemberValue -Object $existingAutoUpdateState -Name 'RollbackExePath' -Default '')
    $recoveryPlan = Get-CpaAutoUpdateRecoveryPlan -UpdateState $existingAutoUpdateState -MainExeExists:(Test-Path -Path $cpaExeFullPath) -RollbackExeExists:(-not [string]::IsNullOrWhiteSpace($rollbackExePath) -and (Test-Path -Path $rollbackExePath))
    switch ([string]$recoveryPlan.Action) {
      'restore-rollback' {
        Move-Item -Force -Path $rollbackExePath -Destination $cpaExeFullPath
        Clear-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
        Write-Host ("[{0}] 检测到上次自动更新在切换阶段中断且主程序缺失，已自动恢复 rollback 版本。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      }
      'post-ready-verify' {
        $pendingAutoUpdateState = $existingAutoUpdateState
        Write-Host ("[{0}] 检测到上次自动更新在切换后中断，服务就绪后将核验版本并收口状态。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      }
      'clear-state' {
        Clear-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
        if (-not [string]::IsNullOrWhiteSpace([string]$recoveryPlan.ReasonCode)) {
          Write-Host ("[{0}] 检测到上次自动更新状态可安全清理：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), [string]$recoveryPlan.ReasonCode)
        }
      }
      'warn' {
        Write-Host ("[{0}] 检测到未完成的自动更新状态，但缺少足够的恢复文件：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), [string]$recoveryPlan.ReasonCode)
      }
    }
  }

  if ($autoUpdateEnabled) {
    Write-Host ("[{0}] 已启用 cpa 自动更新：将每 {1} 分钟检查一次新版本，并在后台完成预下载/校验；旧版与更新临时文件将在新版健康满 {2} 小时后自动清理。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $AutoUpdateCheckMinutes, $AutoUpdateCleanupAfterHours)
  }
  elseif ($DisableAutoUpdate -and (-not $CheckAutoUpdateNow)) {
    Write-Host ("[{0}] 已禁用 cpa 自动更新（-DisableAutoUpdate）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }
  elseif (-not $isLocalBaseUrl) {
    Write-Host ("[{0}] BaseUrl 非本机地址，自动更新不会执行文件替换：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $normalizedBaseUrl)
  }

  if ($AutoUpdateDryRun -and [bool]$autoUpdateExecutionMode.ShouldCheck) {
    Write-Host ("[{0}] 已启用 cpa 自动更新 dry-run：本次运行只检查并输出计划，不执行预下载或切换。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  }

  if ($CheckAutoUpdateNow) {
    if ([bool]$autoUpdateExecutionMode.TriggerImmediate) {
      Write-Host ("[{0}] 已指定 -CheckAutoUpdateNow：服务就绪后将立即执行一次 cpa 更新检查。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    }
    else {
      Write-Host ("[{0}] 已指定 -CheckAutoUpdateNow，但当前场景不支持本机自动更新检查：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), [string]$autoUpdateExecutionMode.ReasonCode)
    }
  }

  $guardHeartbeatSeconds = 1
  $invokeGuardHeartbeat = {
    return (Invoke-CpaGuardHeartbeat `
      -EnableCpaGuard:$($EnableCpaGuard -and (-not $script:suspendCpaGuardRestart)) `
      -EnableCcsGuard:$EnableCcsGuard `
      -IsLocalBaseUrl:$isLocalBaseUrl `
      -InvokeCpaGuardRestart {
        return (Invoke-CpaProcessGuardRestart -EnableGuard:$($EnableCpaGuard -and (-not $script:suspendCpaGuardRestart)) -IsLocalBaseUrl:$isLocalBaseUrl -ProcessLabel 'cpa' -GetRunningProcessIds $getCpaRunningForGuard -StartProcess $startCpaProcessForGuard)
      } `
      -InvokeCcsGuardRestart {
        return (Invoke-CpaProcessGuardRestart -EnableGuard:$EnableCcsGuard -IsLocalBaseUrl:$isLocalBaseUrl -ProcessLabel 'ccs' -GetRunningProcessIds $getCcsRunningForGuard -StartProcess $startCcsProcessForGuard)
      } `
      -OnCpaRestart {
        param($GuardResult)
        $script:scriptStartedCpa = $true
        $script:startedProcessId = [int]$GuardResult.StartedProcessId
        $script:detectedRunningPids = @($script:startedProcessId)
        Write-Host (("[{0}] cpa 守护检测到 cli-proxy-api.exe 已退出，已自动拉起（PID={1}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $script:startedProcessId))
      } `
      -OnCcsRestart {
        param($GuardResult)
        Write-Host (("[{0}] ccs 守护检测到进程已退出，已自动拉起（PID={1}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $GuardResult.StartedProcessId))
      })
  }


  Write-Host ("[{0}] 启动初始化：优先拉起 cpa / ccs 守护，使用统计整理将在服务就绪后执行。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

  [void](Invoke-CpaStartupSequence `
    -StartServices {
      if ($isLocalBaseUrl) {
        $running = @(Get-CpaRunningProcessIds)
        $script:detectedRunningPids = @($running)
        if ($running.Count -gt 0) {
          Write-Host ("[{0}] 已检测到 cli-proxy-api.exe 正在运行（PID={1}），不重复启动。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), ($running -join ','))
        }
        else {
          if (-not (Test-Path -Path $cpaExeFullPath)) {
            throw "未找到 cli-proxy-api.exe：$CpaExePath"
          }

          Write-Host ("[{0}] 检测到 cli-proxy-api.exe 未运行，自动启动：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $CpaExePath)
          $startParams = New-CpaManagedStartProcessParams -FilePath $cpaExeFullPath -WorkingDirectory $repoRoot
          $proc = Start-CpaManagedProcess -StartParams $startParams -ResolveAdditionalProcessIds $getCpaRunningForGuard
          $script:scriptStartedCpa = $true
          $script:startedProcessId = $proc.Id
          Write-Host ("[{0}] 已启动 cli-proxy-api.exe（PID={1}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $script:startedProcessId)
        }
      }
      else {
        Write-Host ("[{0}] BaseUrl 不是本机地址，跳过自动启动 CPA：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $normalizedBaseUrl)
        if ($Takeover) {
          Write-Host ("[{0}] 已指定 -Takeover，但 BaseUrl 非本机地址，安全策略不会执行接管。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        }
      }
    } `
    -AnnounceGuards {
      if ($EnableCpaGuard) {
        if ($isLocalBaseUrl) {
          Write-Host ("[{0}] 已启用 cpa 守护：检测到 cli-proxy-api.exe（cpa）退出时将自动拉起。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        }
        else {
          Write-Host ("[{0}] 已启用 cpa 守护，但 BaseUrl 非本机地址，守护策略不会触发自动拉起。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        }
      }

      if ($EnableCcsGuard) {
        Write-Host ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), (Get-CcsGuardEnabledMessage -IsLocalBaseUrl:$isLocalBaseUrl))
      }
    } `
    -WarmupGuards {
      if ($EnableCpaGuard -and $isLocalBaseUrl) {
        $cpaStartupGuardResult = Invoke-CpaProcessGuardRestart -EnableGuard -IsLocalBaseUrl -ProcessLabel 'cpa' -GetRunningProcessIds $getCpaRunningForGuard -StartProcess $startCpaProcessForGuard
        if ($cpaStartupGuardResult.Restarted) {
          $script:scriptStartedCpa = $true
          $script:startedProcessId = [int]$cpaStartupGuardResult.StartedProcessId
          $script:detectedRunningPids = @($script:startedProcessId)
          Write-Host ("[{0}] cpa 守护启动预检发现 cli-proxy-api.exe 缺失，已自动拉起（PID={1}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $script:startedProcessId)
        }
      }

      if ($EnableCcsGuard -and $isLocalBaseUrl) {
        $ccsStartupGuardResult = Invoke-CpaProcessGuardRestart -EnableGuard -IsLocalBaseUrl -ProcessLabel 'ccs' -GetRunningProcessIds $getCcsRunningForGuard -StartProcess $startCcsProcessForGuard
        if ($ccsStartupGuardResult.Restarted) {
          Write-Host ("[{0}] ccs 守护启动预检发现进程缺失，已自动拉起（PID={1}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $ccsStartupGuardResult.StartedProcessId)
        }
      }
    } `
    -WaitForReady {
      while ($true) {
        $waitResult = Wait-CpaServiceReady -BaseUrl $normalizedBaseUrl -Headers $headers -StartedProcessId $script:startedProcessId -KnownRunningProcessIds $script:detectedRunningPids -ConfigPathForHint $ConfigPath -IsLocalBaseUrl:$isLocalBaseUrl -ReturnAuthFailureStatus
        if ($waitResult.ServiceReady) {
          $script:serviceReady = $true
          break
        }

        $status = [int]$waitResult.StatusCode
        $runningPids = @($waitResult.RunningProcessIds)
        $takeoverResult = $null
        if ($Takeover -and -not $script:takeoverAttempted) {
          $takeoverResult = Invoke-CpaAuthFailureTakeover -StatusCode $status -Takeover -BaseUrl $normalizedBaseUrl -CpaExeFullPath $cpaExeFullPath -RepoRoot $repoRoot
          if ($takeoverResult.Handled) {
            $script:takeoverAttempted = $true
            $script:scriptStartedCpa = $true
            $script:startedProcessId = [int]$takeoverResult.StartedProcessId
            $script:detectedRunningPids = @($script:startedProcessId)
            Write-Host ("[{0}] 已执行接管：停止冲突实例 PID={1}，并重启当前目录 cli-proxy-api.exe（新 PID={2}，配置来源：{3}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $takeoverResult.StoppedProcessId, $takeoverResult.StartedProcessId, $ConfigPath)
            continue
          }
        }

        $authFailureMessage = New-CpaAuthFailureMessage -StatusCode $status -BaseUrl $normalizedBaseUrl -ConfigPathForHint $ConfigPath -RunningProcessIds $runningPids -IncludeTakeoverHint:$isLocalBaseUrl
        if ($Takeover -and $null -ne $takeoverResult -and -not [string]::IsNullOrWhiteSpace($takeoverResult.Reason)) {
          $authFailureMessage = "{0} 接管未执行：{1}" -f $authFailureMessage, $takeoverResult.Reason
        }
        throw $authFailureMessage
      }
    } `
    -RunDeferredPreparation {
      $script:initialCleanupResult = Invoke-CpaUsageDirectoryCleanup -UsageDir $usageDir -Now (Get-Date) -SessionDir $sessionDir
      Write-CpaUsageCleanupLog -CleanupResult $script:initialCleanupResult -Prefix '已整理使用统计目录'

      if ($enableUsageRegressionGuard -and (Test-Path -Path $outputFullPath)) {
        try {
          $existingRaw = Get-Content -Path $outputFullPath -Raw -Encoding UTF8
          $script:lastWrittenSummary = Get-CpaUsageSummaryFromRaw -RawJson $existingRaw
          Write-Host ("[{0}] 已加载本地基线统计：requests={1}, tokens={2}, days={3}, details={4}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $script:lastWrittenSummary.TotalRequests, $script:lastWrittenSummary.TotalTokens, $script:lastWrittenSummary.DayCount, $script:lastWrittenSummary.DetailsCount)
        }
        catch {
          Write-Host ("[{0}] 读取本地基线统计失败：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
        }
      }
    })
  $startupServiceRaw = $null
  $startupLocalRepairResult = $null
  if (Test-Path -Path $outputFullPath) {
    Write-Host ("[{0}] 检查本地主文件健康，并预取服务端统计以备启动导入/恢复..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    $startupServiceRaw = Get-CpaUsageExportRaw -BaseUrl $normalizedBaseUrl -Headers $headers
    $startupLocalRepairResult = Repair-CpaUsageLatestIfNeeded -OutputFullPath $outputFullPath -UsageDir $usageDir -RepoRoot $repoRoot -SessionDir $sessionDir -ServiceRaw $startupServiceRaw -NormalizedBaseUrl $normalizedBaseUrl -Headers $headers -OutputPathForLog $OutputPath
    if ($startupLocalRepairResult.Attempted) {
      Write-Host ("[{0}] 检测到 {1} 异常：{2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $startupLocalRepairResult.Message)
      if ($startupLocalRepairResult.Repaired) {
        switch ($startupLocalRepairResult.Source) {
          'service-export' {
            Write-Host ("[{0}] 已自动使用当前服务端统计回填 {1}。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath)
          }
          'snapshot' {
            Write-Host ("[{0}] 已自动使用最近的干净归档恢复 {1}，并同步回灌服务端。基线：{2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $startupLocalRepairResult.SnapshotPath)
          }
          'snapshot+logs' {
            Write-Host ("[{0}] 已自动使用干净归档 + logs\\main*.log 恢复 {1}，并同步回灌服务端。基线：{2}；日志回放请求 {3} 条（日志恢复的 token 统计可能为 0）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $startupLocalRepairResult.SnapshotPath, $startupLocalRepairResult.ReplayedLogRequestCount)
          }
        }

        if ($enableUsageRegressionGuard -and $null -ne $startupLocalRepairResult.Summary) {
          $lastWrittenSummary = $startupLocalRepairResult.Summary
        }
        Write-CpaUsageCleanupLog -CleanupResult $startupLocalRepairResult.CleanupResult -Prefix '自动恢复后已整理使用统计目录'
      }
      else {
        throw ("{0} 已损坏，且自动恢复失败：{1}" -f $OutputPath, $startupLocalRepairResult.Message)
      }
    }
  }

  $shouldConsiderImport = (-not $NoImport) -and (Test-Path -Path $outputFullPath) -and ($null -eq $startupLocalRepairResult -or (-not $startupLocalRepairResult.Repaired))
  if ($shouldConsiderImport) {
    $importSw = [System.Diagnostics.Stopwatch]::StartNew()
    Write-Host ("[{0}] 检测到本地统计文件，评估是否需要启动导入：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath)

    $localSizeBytes = 0
    try {
      $localSizeBytes = (Get-Item -LiteralPath $outputFullPath -ErrorAction Stop).Length
    }
    catch {
      $localSizeBytes = 0
    }
    $localSizeMb = [Math]::Round(($localSizeBytes / 1MB), 2)

    Write-Host ("[{0}] 读取本地统计文件...（{1} MB）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $localSizeMb)
    $localJson = Get-Content -Path $outputFullPath -Raw -Encoding UTF8

    if ($ForceImport) {
      Write-Host ("[{0}] 已指定 -ForceImport，执行导入一次..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
      [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $localJson)
      Write-Host ("[{0}] 导入完成。（耗时 {1}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $importSw.Elapsed)
    }
    else {
      Write-Host ("[{0}] 请求服务端统计 export..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      $serverRaw = if (-not [string]::IsNullOrWhiteSpace($startupServiceRaw)) { $startupServiceRaw } else { Get-CpaUsageExportRaw -BaseUrl $normalizedBaseUrl -Headers $headers }
      $serverSize = ($serverRaw | Measure-Object -Character).Characters
      Write-Host ("[{0}] 获取服务端 export 成功（{1} chars），解析中..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $serverSize)
      $serverExport = Parse-CpaJsonAsHashtable -JsonText $serverRaw

      # 优化：当服务端统计可可靠判定为“全零”时，直接导入本地统计，避免对超大本地 JSON 做深度解析与比较（通常会让用户感觉“卡住”）。
      if (Test-CpaUsageExportIsAllZero -Export $serverExport) {
        Write-Host ("[{0}] 快速判定：服务端统计为全 0，直接导入本地统计（跳过本地 JSON 解析）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
        [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $localJson)
        Write-Host ("[{0}] 导入完成。（耗时 {1}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $importSw.Elapsed)
      }
      else {
        Write-Host ("[{0}] 解析本地统计 JSON（文件较大时可能需要数十秒）..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        $localExport = Parse-CpaJsonAsHashtable -JsonText $localJson

        Write-Host ("[{0}] 去重比较中..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        $decision = Get-CpaUsageImportDecision -LocalExport $localExport -ServerExport $serverExport
        switch ($decision) {
          'AlreadyApplied' {
            Write-Host ("[{0}] 去重判定：服务端已包含本地统计，跳过导入。（耗时 {1}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $importSw.Elapsed)
          }
          'NeedsImport' {
            Write-Host ("[{0}] 去重判定：服务端统计更小，执行导入一次..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
            $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
            [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $localJson)
            Write-Host ("[{0}] 导入完成。（耗时 {1}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $importSw.Elapsed)
          }
          'Inconclusive' {
            Write-Host ("[{0}] 去重判定：无法可靠比较（例如版本变化/结构变化），为避免双倍统计，默认跳过导入。可用 -ForceImport 强制导入。（耗时 {1}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $importSw.Elapsed)
          }
          default {
            throw "未知去重判定结果：$decision"
          }
        }
      }
    }

  }

  $invokeAutoUpdateCleanup = {
    param(
      [string] $CurrentVersion,
      [switch] $CurrentVersionHealthy,
      [switch] $Force
    )

    if ([string]::IsNullOrWhiteSpace($CurrentVersion)) {
      return
    }

    $nowCleanup = Get-Date
    if ((-not $Force) -and $null -ne $script:lastAutoUpdateCleanupAt) {
      if ((New-TimeSpan -Start $script:lastAutoUpdateCleanupAt -End $nowCleanup).TotalMinutes -lt $autoUpdateCleanupCheckMinutes) {
        return
      }
    }

    $cleanupResult = Invoke-CpaAutoUpdateCleanupPending -UpdatePaths $autoUpdatePaths -CurrentVersion $CurrentVersion -CurrentVersionHealthy:$CurrentVersionHealthy -Now ([datetimeoffset]$nowCleanup)
    $script:lastAutoUpdateCleanupAt = $nowCleanup
    if (@($cleanupResult.RemovedDirs).Count -gt 0) {
      Write-Host ("[{0}] 已自动清理更新后过期文件：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), ((@($cleanupResult.RemovedDirs) | ForEach-Object { Split-Path $_ -Leaf }) -join '，'))
    }
  }

  $finalizePendingAutoUpdateState = {
    param([string] $CurrentVersion)

    if ($null -eq $script:pendingAutoUpdateState -or [string]::IsNullOrWhiteSpace($CurrentVersion)) {
      return
    }

    $targetVersionPending = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $script:pendingAutoUpdateState -Name 'TargetVersion' -Default ''))
    $previousVersionPending = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $script:pendingAutoUpdateState -Name 'PreviousVersion' -Default ''))
    $pendingStagingDir = [string](Get-CpaObjectMemberValue -Object $script:pendingAutoUpdateState -Name 'StagingDir' -Default '')

    if ([string]::Equals($CurrentVersion, $targetVersionPending, [System.StringComparison]::OrdinalIgnoreCase) -and -not [string]::IsNullOrWhiteSpace($pendingStagingDir) -and (Test-Path -Path $pendingStagingDir)) {
      $cleanupPendingResult = Move-CpaAutoUpdateStageToCleanupPending -UpdatePaths $autoUpdatePaths -SessionDir $sessionDir -StagingDir $pendingStagingDir -PreviousVersion $previousVersionPending -TargetVersion $targetVersionPending -CleanupAfterHours $AutoUpdateCleanupAfterHours
      Clear-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
      $script:pendingAutoUpdateState = $null
      Write-Host ("[{0}] 已收口上次未完成的自动更新状态：当前版本 {1} 已确认生效，旧版与临时文件将在 {2} 后自动清理。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $targetVersionPending, [string]$cleanupPendingResult.CleanupRecord.DeleteAfter)
      return
    }

    if ([string]::Equals($CurrentVersion, $previousVersionPending, [System.StringComparison]::OrdinalIgnoreCase)) {
      Clear-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
      $script:pendingAutoUpdateState = $null
      Write-Host ("[{0}] 检测到未完成的自动更新切换已回到旧版 {1}，状态文件已清理。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $previousVersionPending)
      return
    }

    Write-Host ("[{0}] 检测到未完成的自动更新状态，但当前版本 {1} 与目标 {2} / 旧版 {3} 均不一致；暂保留状态文件以便继续排查。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $CurrentVersion, $targetVersionPending, $previousVersionPending)
  }

  $invokeAutoUpdateCutover = {
    param(
      $StagedUpdate,
      [string] $CurrentVersion
    )

    $targetVersion = Normalize-CpaVersion -Version ([string]$StagedUpdate.TargetVersion)
    if ([string]::IsNullOrWhiteSpace($targetVersion) -or [string]::IsNullOrWhiteSpace($CurrentVersion)) {
      return $false
    }
    if ((Compare-CpaVersion -LeftVersion $CurrentVersion -RightVersion $targetVersion) -ge 0) {
      return $false
    }

    $stagingDir = [string]$StagedUpdate.StagingDir
    $preparedExePath = [string]$StagedUpdate.PreparedExePath
    $preparedExeSha256 = [string]$StagedUpdate.PreparedExeSha256
    $rollbackDir = Join-Path $stagingDir 'rollback'
    $rollbackExePath = Join-Path $rollbackDir 'cli-proxy-api.exe'
    $baselinePath = Join-Path $stagingDir 'usage-final-checkpoint.json'

    if (-not (Test-Path -Path $rollbackDir)) {
      New-Item -ItemType Directory -Force -Path $rollbackDir | Out-Null
    }

    $cutoverState = @{
      Schema = 1
      Phase = 'cutover'
      TargetVersion = $targetVersion
      PreviousVersion = $CurrentVersion
      StagingDir = $stagingDir
      PreparedExePath = $preparedExePath
      PreparedExeSha256 = $preparedExeSha256
      RollbackExePath = $rollbackExePath
      StartedAt = (Get-Date).ToString('o')
    }
    Set-CpaAutoUpdateState -State $cutoverState -StatePath $autoUpdatePaths.StatePath -SessionDir $sessionDir

    $script:suspendCpaGuardRestart = $true
    try {
      $baselineRaw = ''
      $baselineSummary = $null
      try {
        $finalResponse = Get-CpaUsageExportResponse -BaseUrl $normalizedBaseUrl -Headers $headers
        $candidateRaw = [string]$finalResponse.Content
        $candidateSummary = Get-CpaUsageSummaryFromRaw -RawJson $candidateRaw
        $useCandidate = [bool]$candidateSummary.Valid
        if ($useCandidate -and $enableUsageRegressionGuard -and $null -ne $lastWrittenSummary) {
          $candidateRegression = Test-CpaUsageExportRegression -PreviousSummary $lastWrittenSummary -CurrentSummary $candidateSummary
          if ($candidateRegression.IsRegression) {
            $useCandidate = $false
            Write-Host ("[{0}] 更新前最终导出命中回退保护，改用本地主文件作为切换检查点：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), ($candidateRegression.Reasons -join '；'))
          }
        }

        if ($useCandidate) {
          $baselineRaw = $candidateRaw
          $baselineSummary = $candidateSummary
          Write-CpaAtomicFile -Content $candidateRaw -DestinationPath $outputFullPath -SessionDir $sessionDir
          $script:lastExportRaw = $candidateRaw
          if ($enableUsageRegressionGuard) {
            $script:lastWrittenSummary = $candidateSummary
          }
          Write-Host ("[{0}] 更新前最终导出成功：已刷新 {1}。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath)
        }
      }
      catch {
        Write-Host ("[{0}] 更新前最终导出失败，将尝试使用本地主文件作为切换检查点：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
      }

      if ([string]::IsNullOrWhiteSpace($baselineRaw)) {
        if (-not (Test-Path -Path $outputFullPath)) {
          throw '更新前既无法获得干净导出，也没有本地主文件可作为统计检查点。'
        }
        $baselineRaw = Get-Content -Path $outputFullPath -Raw -Encoding UTF8
        $baselineSummary = Get-CpaUsageSummaryFromRaw -RawJson $baselineRaw
        if (-not $baselineSummary.Valid) {
          throw '本地主文件无法解析为有效统计摘要，已拒绝自动更新。'
        }
      }

      Write-CpaAtomicFile -Content $baselineRaw -DestinationPath $baselinePath -SessionDir $sessionDir
      $cutoverState['BaselinePath'] = $baselinePath
      Set-CpaAutoUpdateState -State $cutoverState -StatePath $autoUpdatePaths.StatePath -SessionDir $sessionDir

      foreach ($runningPid in @(Get-CpaRunningProcessIds)) {
        Stop-CpaProcessByIdSafely -ProcessId $runningPid
      }
      $stopDeadline = [DateTime]::UtcNow.AddSeconds(15)
      while (@(Get-CpaRunningProcessIds).Count -gt 0 -and [DateTime]::UtcNow -lt $stopDeadline) {
        Start-Sleep -Milliseconds 200
      }
      if (@(Get-CpaRunningProcessIds).Count -gt 0) {
        throw '停止 cli-proxy-api.exe 超时。'
      }
      Start-Sleep -Milliseconds 300

      if (-not (Test-Path -Path $cpaExeFullPath)) {
        throw "切换前未找到当前 cli-proxy-api.exe：$cpaExeFullPath"
      }
      if (-not (Test-Path -Path $preparedExePath)) {
        throw "切换前未找到预解压的新版本 cli-proxy-api.exe：$preparedExePath"
      }
      if (Test-Path -Path $rollbackExePath) {
        Remove-Item -Force -Path $rollbackExePath
      }

      Move-Item -Force -Path $cpaExeFullPath -Destination $rollbackExePath
      Move-Item -Force -Path $preparedExePath -Destination $cpaExeFullPath
      $promotedExeSha256 = Get-CpaFileSha256Hex -Path $cpaExeFullPath
      if (-not [string]::Equals($promotedExeSha256, $preparedExeSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "新版本落盘校验失败：expected=$preparedExeSha256, actual=$promotedExeSha256"
      }

      $startedNewCpa = Start-CpaProcessFromRepo -CpaExeFullPath $cpaExeFullPath -RepoRoot $repoRoot -ResolveAdditionalProcessIds $getCpaRunningForGuard
      $script:scriptStartedCpa = $true
      $script:startedProcessId = [int]$startedNewCpa.Id
      $script:detectedRunningPids = @($script:startedProcessId)
      Start-Sleep -Seconds 1
      [void](Wait-CpaServiceReady -BaseUrl $normalizedBaseUrl -Headers $headers -StartedProcessId $script:startedProcessId -KnownRunningProcessIds $script:detectedRunningPids -ConfigPathForHint $ConfigPath -IsLocalBaseUrl:$isLocalBaseUrl)

      $postUpdateResponse = Get-CpaUsageExportResponse -BaseUrl $normalizedBaseUrl -Headers $headers
      $postUpdateVersionInfo = Get-CpaVersionInfoFromHeaders -Headers $postUpdateResponse.Headers
      if (-not [string]::Equals([string]$postUpdateVersionInfo.Version, $targetVersion, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "自动更新后版本校验失败：期望 $targetVersion，实际 $([string]$postUpdateVersionInfo.Version)"
      }

      $postUpdateRaw = [string]$postUpdateResponse.Content
      $postUpdateSummary = Get-CpaUsageSummaryFromRaw -RawJson $postUpdateRaw
      $needsRepair = (-not $postUpdateSummary.Valid)
      if (-not $needsRepair -and $null -ne $baselineSummary -and $baselineSummary.Valid) {
        $postRegression = Test-CpaUsageExportRegression -PreviousSummary $baselineSummary -CurrentSummary $postUpdateSummary
        $needsRepair = [bool]$postRegression.IsRegression
      }

      if ($needsRepair) {
        $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
        [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $baselineRaw)
        $postUpdateResponse = Get-CpaUsageExportResponse -BaseUrl $normalizedBaseUrl -Headers $headers
        $postUpdateVersionInfo = Get-CpaVersionInfoFromHeaders -Headers $postUpdateResponse.Headers
        $postUpdateRaw = [string]$postUpdateResponse.Content
        $postUpdateSummary = Get-CpaUsageSummaryFromRaw -RawJson $postUpdateRaw
        $postRepairRegression = Test-CpaUsageExportRegression -PreviousSummary $baselineSummary -CurrentSummary $postUpdateSummary
        if (-not $postUpdateSummary.Valid -or $postRepairRegression.IsRegression) {
          throw "新版启动后统计回退，且回导更新前检查点后仍未恢复。"
        }
        Write-Host ("[{0}] 新版启动后检测到统计回退，已自动回导更新前检查点并复验通过。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      }

      $script:lastKnownCpaVersion = [string]$postUpdateVersionInfo.Version
      $script:lastExportRaw = $postUpdateRaw
      $script:lastObservedExportHealthy = $true
      if ($enableUsageRegressionGuard -and $postUpdateSummary.Valid) {
        $script:lastWrittenSummary = $postUpdateSummary
      }

      $cleanupPendingResult = Move-CpaAutoUpdateStageToCleanupPending -UpdatePaths $autoUpdatePaths -SessionDir $sessionDir -StagingDir $stagingDir -PreviousVersion $CurrentVersion -TargetVersion $targetVersion -CleanupAfterHours $AutoUpdateCleanupAfterHours
      Clear-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
      Write-Host ("[{0}] cpa 自动更新完成：{1} -> {2}。旧版与更新临时文件已标记，若新版持续健康到 {3} 将自动清理。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $CurrentVersion, $targetVersion, [string]$cleanupPendingResult.CleanupRecord.DeleteAfter)
      return $true
    }
    catch {
      $cutoverError = $_.Exception.Message
      try {
        foreach ($runningPid in @(Get-CpaRunningProcessIds)) {
          Stop-CpaProcessByIdSafely -ProcessId $runningPid
        }
      }
      catch {
      }

      try {
        if (Test-Path -Path $cpaExeFullPath) {
          Remove-Item -Force -Path $cpaExeFullPath
        }
      }
      catch {
      }

      try {
        if (Test-Path -Path $rollbackExePath) {
          Move-Item -Force -Path $rollbackExePath -Destination $cpaExeFullPath
        }
      }
      catch {
        $cutoverError = "{0}；回滚文件恢复失败：{1}" -f $cutoverError, $_.Exception.Message
      }

      try {
        if (Test-Path -Path $cpaExeFullPath) {
          $restoredCpa = Start-CpaProcessFromRepo -CpaExeFullPath $cpaExeFullPath -RepoRoot $repoRoot -ResolveAdditionalProcessIds $getCpaRunningForGuard
          $script:scriptStartedCpa = $true
          $script:startedProcessId = [int]$restoredCpa.Id
          $script:detectedRunningPids = @($script:startedProcessId)
          Start-Sleep -Seconds 1
          [void](Wait-CpaServiceReady -BaseUrl $normalizedBaseUrl -Headers $headers -StartedProcessId $script:startedProcessId -KnownRunningProcessIds $script:detectedRunningPids -ConfigPathForHint $ConfigPath -IsLocalBaseUrl:$isLocalBaseUrl)
        }
      }
      catch {
        $cutoverError = "{0}；回滚后重启旧版失败：{1}" -f $cutoverError, $_.Exception.Message
      }

      try {
        if (Test-Path -Path $stagingDir) {
          $failedStageResult = Move-CpaAutoUpdateStageToFailed -UpdatePaths $autoUpdatePaths -SessionDir $sessionDir -StagingDir $stagingDir -TargetVersion $targetVersion -Reason $cutoverError
          Write-Host ("[{0}] 自动更新失败，已回滚旧版；失败现场已保留：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $failedStageResult.FailedDir)
        }
      }
      catch {
        Write-Host ("[{0}] 自动更新失败后保留现场时出错：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
      }

      Clear-CpaAutoUpdateState -StatePath $autoUpdatePaths.StatePath
      throw ("自动更新失败，已尝试回滚旧版：{0}" -f $cutoverError)
    }
    finally {
      $script:suspendCpaGuardRestart = $false
    }
  }

  $invokeAutoUpdateCheck = {
    param(
      [string] $CurrentVersion,
      [switch] $Force,
      [switch] $DryRun
    )

    if (((-not $autoUpdateEnabled) -and (-not $Force)) -or $script:suspendCpaGuardRestart) {
      return
    }

    if ([string]::IsNullOrWhiteSpace($CurrentVersion)) {
      if ($Force) {
        Write-Host ("[{0}] 手动更新检查已跳过：当前版本号不可用。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      }
      return
    }

    $nowUpdateCheck = Get-Date
    if ((-not $Force) -and $null -ne $script:lastAutoUpdateCheckAt) {
      if ((New-TimeSpan -Start $script:lastAutoUpdateCheckAt -End $nowUpdateCheck).TotalMinutes -lt $AutoUpdateCheckMinutes) {
        return
      }
    }
    $script:lastAutoUpdateCheckAt = $nowUpdateCheck

    $checkLabel = if ($Force) { '手动更新检查' } else { '自动更新检查' }
    $serviceLatestVersion = Get-CpaLatestVersionFromService -BaseUrl $normalizedBaseUrl -Headers $headers
    $releaseInfo = Get-CpaGitHubLatestReleaseInfo
    $updatePlan = Get-CpaAutoUpdatePlan -CurrentVersion $CurrentVersion -ServiceLatestVersion $serviceLatestVersion -GitHubTagName ([string]$releaseInfo.TagName) -ReleaseDraft:$([bool]$releaseInfo.Draft) -ReleasePreRelease:$([bool]$releaseInfo.PreRelease) -ReleaseAssets $releaseInfo.Assets -OSArchitecture ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()) -CanUseManagementApi

    if (-not $updatePlan.ShouldStage) {
      $reasonText = switch ([string]$updatePlan.ReasonCode) {
        'already-latest' { '当前已是最新版本。' }
        'version-source-mismatch' { "管理接口最新版本 $($updatePlan.ServiceLatestVersion) 与 GitHub Release $($updatePlan.GitHubTagName) 不一致。" }
        'management-api-unavailable' { '管理接口不可用。' }
        'current-version-unavailable' { '当前版本号不可用。' }
        'service-latest-unavailable' { '管理接口未返回最新版本。' }
        'github-release-unavailable' { 'GitHub Release 未返回可用版本。' }
        'unstable-release' { '最新 Release 是 draft / prerelease，已按安全策略跳过。' }
        'unsupported-architecture' { '当前系统架构没有匹配的更新包。' }
        'release-asset-missing' { 'Release 缺少对应平台的更新包。' }
        'checksums-asset-missing' { 'Release 缺少 checksums.txt。' }
        default { "原因码：$([string]$updatePlan.ReasonCode)" }
      }

      if ($Force -or $DryRun -or $updatePlan.ReasonCode -eq 'version-source-mismatch') {
        Write-Host ("[{0}] {1}已跳过：{2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $checkLabel, $reasonText)
      }
      return
    }

    if ($DryRun) {
      Write-Host ("[{0}] {1} dry-run：发现可更新版本 {2} -> {3}；目标资产：{4}；不会执行预下载或切换。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $checkLabel, $CurrentVersion, $updatePlan.TargetVersion, [string]$updatePlan.AssetName)
      return
    }

    $stagedUpdate = Invoke-CpaAutoUpdateStage -StagePlan $updatePlan -UpdatePaths $autoUpdatePaths -SessionDir $sessionDir -CleanupAfterHours $AutoUpdateCleanupAfterHours
    if ($stagedUpdate.Reused) {
      Write-Host ("[{0}] {1}：已复用已校验的新版本缓存：{2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $checkLabel, $stagedUpdate.TargetVersion)
    }
    else {
      Write-Host ("[{0}] {1}：已完成新版本预下载与校验：{2}（{3}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $checkLabel, $stagedUpdate.TargetVersion, [string]$updatePlan.AssetName)
    }

    [void](& $invokeAutoUpdateCutover $stagedUpdate $CurrentVersion)
  }

  $invokeAutoUpdateMaintenance = {
    param(
      [string] $CurrentVersion,
      [switch] $CurrentVersionHealthy,
      [switch] $ForceCleanup
    )

    if ([string]::IsNullOrWhiteSpace($CurrentVersion)) {
      return
    }

    if (-not $CurrentVersionHealthy) {
      return
    }

    try {
      & $finalizePendingAutoUpdateState $CurrentVersion
    }
    catch {
      Write-Host ("[{0}] 自动更新状态收口失败（已跳过本轮，不影响统计守护）：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
    }

    try {
      & $invokeAutoUpdateCleanup -CurrentVersion $CurrentVersion -CurrentVersionHealthy -Force:$ForceCleanup
    }
    catch {
      Write-Host ("[{0}] 自动更新清理失败（已跳过本轮，不影响统计守护）：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
    }

    try {
      & $invokeAutoUpdateCheck -CurrentVersion $CurrentVersion -DryRun:$AutoUpdateDryRun
    }
    catch {
      Write-Host ("[{0}] 自动更新检查失败（已保留当前版本并继续统计守护）：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
    }
  }

  $currentVersionInfo = Get-CpaCurrentVersionInfo -BaseUrl $normalizedBaseUrl -Headers $headers
  $lastKnownCpaVersion = [string]$currentVersionInfo.Version
  if ([bool]$autoUpdateExecutionMode.TriggerImmediate) {
    try {
      & $invokeAutoUpdateCheck -CurrentVersion $lastKnownCpaVersion -Force -DryRun:$AutoUpdateDryRun
    }
    catch {
      Write-Host ("[{0}] 手动更新检查失败（已保留当前版本并继续统计守护）：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_.Exception.Message)
    }
  }
  $backoffSeconds = $IntervalSeconds
  $unchangedCount = 0
  while ($true) {
    try {
      $exportResponse = Get-CpaUsageExportResponse -BaseUrl $normalizedBaseUrl -Headers $headers
      $raw = [string]$exportResponse.Content
      $currentLoopVersionInfo = Get-CpaVersionInfoFromHeaders -Headers $exportResponse.Headers
      if (-not [string]::IsNullOrWhiteSpace([string]$currentLoopVersionInfo.Version)) {
        $lastKnownCpaVersion = [string]$currentLoopVersionInfo.Version
      }
      $shouldWrite = $true
      if (-not $WriteEvenIfUnchanged) {
        if ($null -ne $lastExportRaw -and $raw -eq $lastExportRaw) {
          $shouldWrite = $false
        }
      }

      $blockedByRegression = $false
      $rehydrateTriggered = $false
      $candidateSummary = $null
      $currentVersionHealthy = [bool]$script:lastObservedExportHealthy
      if ($shouldWrite) {
        $size = ($raw | Measure-Object -Character).Characters

        if ($enableUsageRegressionGuard) {
          try {
            $candidateSummary = Get-CpaUsageSummaryFromRaw -RawJson $raw
            if ($null -ne $lastWrittenSummary) {
              $regression = Test-CpaUsageExportRegression -PreviousSummary $lastWrittenSummary -CurrentSummary $candidateSummary
              if ($regression.IsRegression) {
                $blockedByRegression = $true
                $skippedRegressionCount++
                $rehydratePlan = Get-CpaUsageRehydratePlan -PreviousSummary $lastWrittenSummary -CurrentSummary $candidateSummary -HasLocalBaseline:(Test-Path -Path $outputFullPath) -LastAttemptAt $lastRehydrateAttemptAt -Now ([datetimeoffset](Get-Date))
                $rehydrateFailureMessage = ''
                if ($rehydratePlan.ShouldRehydrate) {
                  try {
                    $baselineRaw = Get-Content -Path $outputFullPath -Raw -Encoding UTF8
                    $importUrl = "$normalizedBaseUrl/v0/management/usage/import"
                    [void](Invoke-CpaJsonRequest -Method 'POST' -Uri $importUrl -Headers $headers -Body $baselineRaw)
                    $lastRehydrateAttemptAt = [datetimeoffset](Get-Date)
                    $rehydrateTriggered = $true
                    Write-Host ("[{0}] 检测到服务端统计回退，已自动将本地主文件重新导回服务端，跳过本次覆盖。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
                  }
                  catch {
                    $rehydrateFailureMessage = $_.Exception.Message
                  }
                }

                if (-not $rehydrateTriggered) {
                  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
                  $candidatePath = Join-Path $sessionDir ("usage-regression-{0}.json" -f $stamp)
                  Write-CpaAtomicFile -Content $raw -DestinationPath $candidatePath -SessionDir $sessionDir
                  $reasonText = ($regression.Reasons -join '；')
                  if ($rehydratePlan.CooldownActive) {
                    $reasonText = "{0}；自动回灌冷却中" -f $reasonText
                  }
                  if (-not [string]::IsNullOrWhiteSpace($rehydrateFailureMessage)) {
                    $reasonText = "{0}；自动回灌失败：{1}" -f $reasonText, $rehydrateFailureMessage
                  }
                  Write-Host ("[{0}] 已拦截一次可疑导出（未覆盖 {1}）：{2}；证据：{3}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $reasonText, $candidatePath)
                }
              }
            }
          }
          catch {
            $blockedByRegression = $true
            $skippedRegressionCount++
            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            $candidatePath = Join-Path $sessionDir ("usage-regression-parse-failed-{0}.json" -f $stamp)
            Write-CpaAtomicFile -Content $raw -DestinationPath $candidatePath -SessionDir $sessionDir
            Write-Host ("[{0}] 已拦截一次可疑导出（解析失败，未覆盖 {1}）：{2}；证据：{3}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $_.Exception.Message, $candidatePath)
          }
        }

        if ($blockedByRegression) {
          $script:lastObservedExportHealthy = $false
          $currentVersionHealthy = $false
          if ($rehydrateTriggered) {
            $lastExportRaw = $null
            $unchangedCount = 0
            $backoffSeconds = $IntervalSeconds
            Start-Sleep -Seconds 1
            continue
          }

          $lastExportRaw = $raw
          $unchangedCount = 0
          if ($skippedRegressionCount -gt 1 -and ($skippedRegressionCount % 30 -eq 0)) {
            Write-Host ("[{0}] 已连续拦截可疑导出 {1} 次。如确需覆盖可使用 -AllowUsageRegressionWrite。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $skippedRegressionCount)
          }
        }
        else {
          Write-CpaAtomicFile -Content $raw -DestinationPath $outputFullPath -SessionDir $sessionDir
          $lastExportRaw = $raw
          $unchangedCount = 0
          $script:lastObservedExportHealthy = $true
          $currentVersionHealthy = $true
          if ($enableUsageRegressionGuard -and $null -ne $candidateSummary) {
            $script:lastWrittenSummary = $candidateSummary
          }
          $skippedRegressionCount = 0
          Write-Host ("[{0}] 导出成功：{1}（{2} chars）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $size)
        }
      }
      else {
        $unchangedCount++
        if ($unchangedCount -eq 1 -or ($unchangedCount % 30 -eq 0)) {
          Write-Host ("[{0}] 导出成功：内容未变化，跳过写盘（连续 {1} 次）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $unchangedCount)
        }
      }

      $archiveSourceRaw = $null
      if ($blockedByRegression) {
        if (Test-Path -Path $outputFullPath) {
          $archiveSourceRaw = Get-Content -Path $outputFullPath -Raw -Encoding UTF8
        }
      }
      else {
        $archiveSourceRaw = $raw
      }

      if (-not [string]::IsNullOrWhiteSpace($archiveSourceRaw)) {
        $archiveResult = Write-CpaUsageArchiveIfDue -CurrentRaw $archiveSourceRaw -DestinationPath $outputFullPath -SessionDir $sessionDir -IntervalMinutes $archiveIntervalMinutes
          if ($archiveResult.Written) {
            Write-Host ("[{0}] 已写入 10 分钟归档：{1}（模式：{2}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $archiveResult.ArchivePath, $archiveResult.Mode)
            if ($archiveResult.OverwroteDirtyArchive) {
              Write-Host ("[{0}] 异常归档过滤命中：当前 10 分钟槽位已存在脏归档，已重写为干净归档。原因：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $archiveResult.DirtyArchiveReason)
            }
            Write-CpaUsageCleanupLog -CleanupResult $archiveResult.CleanupResult -Prefix '归档后已整理使用统计目录'
          }
      }

      if (-not [string]::IsNullOrWhiteSpace($lastKnownCpaVersion)) {
        & $invokeAutoUpdateMaintenance -CurrentVersion $lastKnownCpaVersion -CurrentVersionHealthy:$currentVersionHealthy
      }

      $guardHeartbeat = & $invokeGuardHeartbeat
      if ($guardHeartbeat.Restarted) {
        Start-Sleep -Seconds 1
        $backoffSeconds = $IntervalSeconds
        continue
      }

      $backoffSeconds = $IntervalSeconds
      if ($Once) {
        break
      }

      $waitHeartbeatResult = Wait-CpaWithGuardHeartbeat -TotalSeconds $IntervalSeconds -HeartbeatSeconds $guardHeartbeatSeconds -InvokeHeartbeat $invokeGuardHeartbeat
      if ($waitHeartbeatResult.Restarted) {
        Start-Sleep -Seconds 1
        $backoffSeconds = $IntervalSeconds
        continue
      }
    }
    catch {
      $status = Get-CpaHttpStatusCode -ErrorRecord $_
      if ($status -eq 401 -or $status -eq 403) {
        $runningPids = @()
        if ($detectedRunningPids) {
          $runningPids += $detectedRunningPids
        }
        if ($isLocalBaseUrl) {
          $runningPids += (Get-CpaRunningProcessIds)
        }
        if ($startedProcessId) {
          $runningPids += $startedProcessId
        }

        $takeoverResult = $null
        if ($Takeover -and -not $takeoverAttempted) {
          $takeoverResult = Invoke-CpaAuthFailureTakeover -StatusCode $status -Takeover -BaseUrl $normalizedBaseUrl -CpaExeFullPath $cpaExeFullPath -RepoRoot $repoRoot
          if ($takeoverResult.Handled) {
            $takeoverAttempted = $true
            $scriptStartedCpa = $true
            $startedProcessId = [int]$takeoverResult.StartedProcessId
            $detectedRunningPids = @($startedProcessId)
            Write-Host ("[{0}] 已执行接管：停止冲突实例 PID={1}，并重启当前目录 cli-proxy-api.exe（新 PID={2}，配置来源：{3}）。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $takeoverResult.StoppedProcessId, $takeoverResult.StartedProcessId, $ConfigPath)
            Start-Sleep -Seconds 1
            $backoffSeconds = $IntervalSeconds
            continue
          }
        }

        $authFailureMessage = New-CpaAuthFailureMessage -StatusCode $status -BaseUrl $normalizedBaseUrl -ConfigPathForHint $ConfigPath -RunningProcessIds $runningPids -IncludeTakeoverHint:$isLocalBaseUrl
        if ($Takeover -and $null -ne $takeoverResult -and -not [string]::IsNullOrWhiteSpace($takeoverResult.Reason)) {
          $authFailureMessage = "{0} 接管未执行：{1}" -f $authFailureMessage, $takeoverResult.Reason
        }
        throw $authFailureMessage
      }

      $guardHeartbeat = & $invokeGuardHeartbeat
      if ($guardHeartbeat.Restarted) {
        Start-Sleep -Seconds 1
        $backoffSeconds = $IntervalSeconds
        continue
      }

      $msg = $_.Exception.Message
      $guardReasons = @($guardHeartbeat.Reasons)
      if ($guardReasons.Count -gt 0) {
        $msg = "{0}（守护状态：{1}）" -f $msg, ($guardReasons -join '；')
      }
      Write-Host (("[{0}] 导出失败：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg))

      if ($Once) {
        throw
      }

      $backoffSeconds = [Math]::Min([Math]::Max($backoffSeconds * 2, $IntervalSeconds), 60)
      Write-Host (("[{0}] {1}s 后重试..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $backoffSeconds))
      $waitHeartbeatResult = Wait-CpaWithGuardHeartbeat -TotalSeconds $backoffSeconds -HeartbeatSeconds $guardHeartbeatSeconds -InvokeHeartbeat $invokeGuardHeartbeat
      if ($waitHeartbeatResult.Restarted) {
        Start-Sleep -Seconds 1
        $backoffSeconds = $IntervalSeconds
        continue
      }
    }
  }
}
finally {
  if ($serviceReady) {
    try {
      $rawFinal = Get-CpaUsageExportRaw -BaseUrl $normalizedBaseUrl -Headers $headers
      $shouldWriteFinal = $true
      if (-not $WriteEvenIfUnchanged) {
        if ($null -ne $lastExportRaw -and $rawFinal -eq $lastExportRaw) {
          $shouldWriteFinal = $false
        }
      }

      if ($shouldWriteFinal) {
        $allowFinalWrite = $true
        $finalSummary = $null
        if ($enableUsageRegressionGuard) {
          $finalSummary = Get-CpaUsageSummaryFromRaw -RawJson $rawFinal
          if ($null -ne $lastWrittenSummary) {
            $finalRegression = Test-CpaUsageExportRegression -PreviousSummary $lastWrittenSummary -CurrentSummary $finalSummary
            if ($finalRegression.IsRegression) {
              $allowFinalWrite = $false
              $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
              $candidatePath = Join-Path $sessionDir ("usage-regression-final-{0}.json" -f $stamp)
              Write-CpaAtomicFile -Content $rawFinal -DestinationPath $candidatePath -SessionDir $sessionDir
              Write-Host ("[{0}] Final 导出被回退保护拦截（未覆盖 {1}）：{2}；证据：{3}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, ($finalRegression.Reasons -join '；'), $candidatePath)
            }
          }
        }

        if ($allowFinalWrite) {
          Write-CpaAtomicFile -Content $rawFinal -DestinationPath $outputFullPath -SessionDir $sessionDir
          if ($enableUsageRegressionGuard -and $null -ne $finalSummary) {
            $lastWrittenSummary = $finalSummary
          }
          $sizeFinal = ($rawFinal | Measure-Object -Character).Characters
          Write-Host ("[{0}] Final 导出成功：{1}（{2} chars）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $OutputPath, $sizeFinal)
          $archiveResult = Write-CpaUsageArchiveIfDue -CurrentRaw $rawFinal -DestinationPath $outputFullPath -SessionDir $sessionDir -IntervalMinutes $archiveIntervalMinutes
          if ($archiveResult.Written) {
            Write-Host ("[{0}] 已写入 10 分钟归档：{1}（模式：{2}）" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $archiveResult.ArchivePath, $archiveResult.Mode)
            if ($archiveResult.OverwroteDirtyArchive) {
              Write-Host ("[{0}] 异常归档过滤命中：当前 10 分钟槽位已存在脏归档，已重写为干净归档。原因：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $archiveResult.DirtyArchiveReason)
            }
            Write-CpaUsageCleanupLog -CleanupResult $archiveResult.CleanupResult -Prefix '归档后已整理使用统计目录'
          }
        }
      }
      else {
        Write-Host ("[{0}] Final 导出：内容未变化，跳过写盘。" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
      }
    }
    catch {
      $msgFinal = $_.Exception.Message
      Write-Host ("[{0}] Final 导出失败：{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msgFinal)
    }
  }

  if ($StopCpaOnExit -and $scriptStartedCpa -and $startedProcessId) {
    Write-Host ("[{0}] 已指定 -StopCpaOnExit，尝试停止 cli-proxy-api.exe（PID={1}）..." -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $startedProcessId)
    try {
      Stop-Process -Id $startedProcessId -ErrorAction Stop
    }
    catch {
      try {
        Stop-Process -Id $startedProcessId -Force -ErrorAction Stop
      }
      catch {
        Write-Host ("[{0}] 停止进程失败（PID={1}）：{2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $startedProcessId, $_.Exception.Message)
      }
    }
  }

  if (Test-Path -Path $sessionDir) {
    Remove-Item -Recurse -Force -Path $sessionDir
  }
}
