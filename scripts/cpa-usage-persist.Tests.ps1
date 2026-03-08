# 需要 PowerShell 7+（pwsh）以获得更一致的行为。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Resolve-Path (Join-Path $scriptDir '..') | Select-Object -ExpandProperty Path

$libPath = Join-Path $scriptDir 'cpa-usage-persist.lib.ps1'
if (-not (Test-Path -Path $libPath)) {
  throw "缺少依赖脚本：$libPath"
}

. $libPath

function Assert-Equal {
  param(
    [Parameter(Mandatory = $true)] $Actual,
    [Parameter(Mandatory = $true)] $Expected,
    [Parameter(Mandatory = $true)] [string] $Message
  )

  if ($Actual -ne $Expected) {
    throw "断言失败：$Message`nExpected: $Expected`nActual: $Actual"
  }
}

function Assert-True {
  param(
    [Parameter(Mandatory = $true)] [bool] $Condition,
    [Parameter(Mandatory = $true)] [string] $Message
  )

  if (-not $Condition) {
    throw "断言失败：$Message"
  }
}

function Assert-Throws {
  param(
    [Parameter(Mandatory = $true)]
    [scriptblock] $Action,
    [Parameter(Mandatory = $true)]
    [string] $Message,
    [string] $LikeMessage
  )

  $thrown = $false
  try {
    & $Action
  }
  catch {
    $thrown = $true
    if (-not [string]::IsNullOrWhiteSpace($LikeMessage)) {
      $actual = $_.Exception.Message
      if ($null -eq $actual) { $actual = '' }
      Assert-True ($actual -like $LikeMessage) ("{0}（实际消息不匹配；Actual={1}）" -f $Message, $actual)
    }
  }

  Assert-True $thrown $Message
}

function New-TestCpaUsageExport {
  param(
    [int64] $TotalRequests = 1,
    [int64] $TotalTokens = 10,
    [string] $Day = '2026-03-06',
    [string] $Hour = '10',
    [int] $DetailsCount = 1
  )

  $details = @()
  for ($i = 0; $i -lt $DetailsCount; $i++) {
    $details += @{
      timestamp = ('{0}T{1}:{2:D2}:00+08:00' -f $Day, $Hour, $i)
      source = 'test-source'
      auth_index = 'test-auth'
      failed = $false
      tokens = @{
        input_tokens = 1
        output_tokens = 2
        reasoning_tokens = 0
        cached_tokens = 0
        total_tokens = 3
      }
    }
  }

  return @{
    version = 1
    usage = @{
      total_requests = $TotalRequests
      success_count = $TotalRequests
      failure_count = 0
      total_tokens = $TotalTokens
      apis = @{
        test = @{
          total_requests = $TotalRequests
          total_tokens = $TotalTokens
          models = @{
            'test-model' = @{
              total_requests = $TotalRequests
              total_tokens = $TotalTokens
              details = $details
            }
          }
        }
      }
      requests_by_day = @{ $Day = $TotalRequests }
      requests_by_hour = @{ $Hour = $TotalRequests }
      tokens_by_day = @{ $Day = $TotalTokens }
      tokens_by_hour = @{ $Hour = $TotalTokens }
    }
  }
}

Write-Host "[TEST] Normalize-CpaBaseUrl"
Assert-Equal (Normalize-CpaBaseUrl '127.0.0.1:8317/') 'http://127.0.0.1:8317' '应补齐 http:// 并去掉尾部 /'
Assert-Equal (Normalize-CpaBaseUrl 'http://127.0.0.1:8317/v0/management') 'http://127.0.0.1:8317' '应去掉 /v0/management'

Write-Host "[TEST] Get-CpaManagementKeyFromConfigYamlContent"
$sampleYaml = @"
port: 8317
remote-management:
  allow-remote: false
  secret-key: abc123
"@
Assert-Equal (Get-CpaManagementKeyFromConfigYamlContent -YamlText $sampleYaml) 'abc123' '应解析 remote-management.secret-key'

$sampleYamlAltKey1 = @"
remote-management:
  secret_key: abc123
"@
Assert-Equal (Get-CpaManagementKeyFromConfigYamlContent -YamlText $sampleYamlAltKey1) 'abc123' '应兼容 remote-management.secret_key'

$sampleYamlAltKey2 = @"
remote-management:
  secretKey: abc123
"@
Assert-Equal (Get-CpaManagementKeyFromConfigYamlContent -YamlText $sampleYamlAltKey2) 'abc123' '应兼容 remote-management.secretKey'

$sampleYamlAltKey3 = @"
remote-management:
  management-key: abc123
"@
Assert-Equal (Get-CpaManagementKeyFromConfigYamlContent -YamlText $sampleYamlAltKey3) 'abc123' '应兼容 remote-management.management-key'

Write-Host "[TEST] Resolve-CpaManagementKeyForRequest"
$fakeBcrypt = '$2a$10$' + ('a' * 53)
Assert-True (Test-CpaBcryptHash -Value $fakeBcrypt) '应识别 bcrypt 格式的哈希'
Assert-True (-not (Test-CpaBcryptHash -Value 'abc123')) '普通明文不应被识别为 bcrypt 哈希'

Assert-Equal (Resolve-CpaManagementKeyForRequest -ConfigSecretKey 'abc123') 'abc123' '未提供覆盖时应使用 config 明文密钥'
Assert-Equal (Resolve-CpaManagementKeyForRequest -ConfigSecretKey $fakeBcrypt -OverrideKey 'plain-override') 'plain-override' '提供 -ManagementKey 时应覆盖 config 值'
Assert-Equal (Resolve-CpaManagementKeyForRequest -ConfigSecretKey $fakeBcrypt -EnvKey 'plain-env') 'plain-env' '提供环境变量时应覆盖 bcrypt config 值'
Assert-Equal (Resolve-CpaManagementKeyForRequest -ConfigSecretKey $fakeBcrypt -FileKey 'plain-file') 'plain-file' '提供密钥文件值时应覆盖 bcrypt config 值'

Assert-Throws `
  -Action { Resolve-CpaManagementKeyForRequest -ConfigSecretKey $fakeBcrypt } `
  -Message 'bcrypt config 且无覆盖时应抛错' `
  -LikeMessage '*bcrypt*'

Write-Host "[TEST] Read-CpaManagementKeyFromFile"
$keySessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-keyfile'
try {
  $keyFilePath = Join-Path $keySessionDir 'key.txt'

  Set-Content -Encoding UTF8 -Path $keyFilePath -Value "  abc123  `r`n"
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $keyFilePath) 'abc123' '应读取第一条非空行并 Trim'

  Set-Content -Encoding UTF8 -Path $keyFilePath -Value "`r`n`r`n foo `r`nbar"
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $keyFilePath) 'foo' '应只取第一条非空行'

  $secure = ConvertTo-SecureString 'dpapi-key-1' -AsPlainText -Force
  $enc = $secure | ConvertFrom-SecureString
  Set-Content -Encoding UTF8 -Path $keyFilePath -Value ("enc::dpapi::" + $enc)
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $keyFilePath) 'dpapi-key-1' '应支持 enc::dpapi:: 解密读取'
}
finally {
  if (Test-Path -Path $keySessionDir) {
    Remove-Item -Recurse -Force -Path $keySessionDir
  }
}
Write-Host "[TEST] Write-CpaManagementKeyFile"
$writeKeySessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-keyfile-write'
try {
  $persistedKeyPath = Join-Path $writeKeySessionDir '.secrets\cpa-management-key.txt'
  Write-CpaManagementKeyFile -FilePath $persistedKeyPath -ManagementKey 'persisted-key-1'

  Assert-True (Test-Path -Path $persistedKeyPath) '应自动创建 cpa-management-key.txt'
  $persistedRaw = Get-Content -Path $persistedKeyPath -Raw -Encoding UTF8
  Assert-True ($persistedRaw.Trim().StartsWith('enc::dpapi::')) '默认应以 DPAPI 形式写入密钥文件'
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $persistedKeyPath) 'persisted-key-1' '写入后的密钥文件应可回读'
}
finally {
  if (Test-Path -Path $writeKeySessionDir) {
    Remove-Item -Recurse -Force -Path $writeKeySessionDir
  }
}

Write-Host "[TEST] Get-CpaManagementKeyResolutionResult"
$promptKeySessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-key-resolution'
try {
  $promptedKeyPath = Join-Path $promptKeySessionDir '.secrets\cpa-management-key.txt'
  $script:promptCallCount = 0
  $resolvedKeyResult = Get-CpaManagementKeyResolutionResult `
    -ConfigSecretKey $fakeBcrypt `
    -AllowPromptWhenConfigIsBcrypt `
    -PromptForKey {
      $script:promptCallCount++
      return 'prompted-key-1'
    } `
    -PersistFilePath $promptedKeyPath `
    -PersistPromptedKeyAsDpapi

  Assert-Equal $resolvedKeyResult.Key 'prompted-key-1' 'bcrypt 配置且无现成明文时应返回交互输入的明文密钥'
  Assert-Equal $resolvedKeyResult.Source 'prompt' '交互输入的来源应标记为 prompt'
  Assert-True $resolvedKeyResult.Prompted 'bcrypt 配置且无现成明文时应触发交互'
  Assert-True $resolvedKeyResult.Persisted '交互输入后应自动落盘密钥文件'
  Assert-Equal $script:promptCallCount 1 'bcrypt 交互应只提示一次'
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $promptedKeyPath) 'prompted-key-1' '交互输入后落盘的密钥文件应可回读'
}
finally {
  Remove-Variable -Name promptCallCount -Scope Script -ErrorAction SilentlyContinue
  if (Test-Path -Path $promptKeySessionDir) {
    Remove-Item -Recurse -Force -Path $promptKeySessionDir
  }
}

Write-Host "[TEST] Get-CpaManagementKeyResolutionResult (Missing Config Key)"
$missingKeySessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-key-resolution-missing'
try {
  $missingPromptedKeyPath = Join-Path $missingKeySessionDir '.secrets\cpa-management-key.txt'
  $script:missingPromptCallCount = 0
  $missingKeyResolution = Get-CpaManagementKeyResolutionResult `
    -ConfigSecretKey '   ' `
    -AllowPromptWhenConfigIsMissing `
    -PromptForKey {
      $script:missingPromptCallCount++
      return 'missing-key-1'
    } `
    -PersistFilePath $missingPromptedKeyPath `
    -PersistPromptedKeyAsDpapi

  Assert-Equal $missingKeyResolution.Key 'missing-key-1' 'config 缺失管理密钥时应返回交互输入的明文密钥'
  Assert-Equal $missingKeyResolution.Source 'prompt' 'config 缺失管理密钥时来源应标记为 prompt'
  Assert-Equal $missingKeyResolution.PromptReason 'config-missing' 'config 缺失管理密钥时应标记缺失原因'
  Assert-True $missingKeyResolution.Prompted 'config 缺失管理密钥时应触发交互'
  Assert-True $missingKeyResolution.Persisted 'config 缺失管理密钥时应自动落盘密钥文件'
  Assert-Equal $script:missingPromptCallCount 1 'config 缺失管理密钥时应只提示一次'
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $missingPromptedKeyPath) 'missing-key-1' 'config 缺失管理密钥时落盘文件应可回读'
}
finally {
  Remove-Variable -Name missingPromptCallCount -Scope Script -ErrorAction SilentlyContinue
  if (Test-Path -Path $missingKeySessionDir) {
    Remove-Item -Recurse -Force -Path $missingKeySessionDir
  }
}

Write-Host "[TEST] Get-CpaManagementKeyResolutionResult (Empty String Config Key)"
$emptyStringKeySessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-key-resolution-empty-string'
try {
  $emptyStringPromptedKeyPath = Join-Path $emptyStringKeySessionDir '.secrets\cpa-management-key.txt'
  $script:emptyStringPromptCallCount = 0
  $emptyStringKeyResolution = Get-CpaManagementKeyResolutionResult `
    -ConfigSecretKey '' `
    -AllowPromptWhenConfigIsMissing `
    -PromptForKey {
      $script:emptyStringPromptCallCount++
      return 'empty-string-key-1'
    } `
    -PersistFilePath $emptyStringPromptedKeyPath `
    -PersistPromptedKeyAsDpapi

  Assert-Equal $emptyStringKeyResolution.Key 'empty-string-key-1' 'config 为空字符串时也应返回交互输入的明文密钥'
  Assert-Equal $emptyStringKeyResolution.Source 'prompt' 'config 为空字符串时来源应标记为 prompt'
  Assert-Equal $emptyStringKeyResolution.PromptReason 'config-missing' 'config 为空字符串时也应标记缺失原因'
  Assert-True $emptyStringKeyResolution.Prompted 'config 为空字符串时应触发交互'
  Assert-True $emptyStringKeyResolution.Persisted 'config 为空字符串时应自动落盘密钥文件'
  Assert-Equal $script:emptyStringPromptCallCount 1 'config 为空字符串时应只提示一次'
  Assert-Equal (Read-CpaManagementKeyFromFile -FilePath $emptyStringPromptedKeyPath) 'empty-string-key-1' 'config 为空字符串时落盘文件应可回读'
}
finally {
  Remove-Variable -Name emptyStringPromptCallCount -Scope Script -ErrorAction SilentlyContinue
  if (Test-Path -Path $emptyStringKeySessionDir) {
    Remove-Item -Recurse -Force -Path $emptyStringKeySessionDir
  }
}

Write-Host "[TEST] New-CpaManagedStartProcessParams"
$defaultStartParams = New-CpaManagedStartProcessParams -FilePath 'C:\Repo\cli-proxy-api.exe' -WorkingDirectory 'C:\Repo'
Assert-Equal $defaultStartParams.FilePath 'C:\Repo\cli-proxy-api.exe' '默认启动参数应保留文件路径'
Assert-Equal $defaultStartParams.WorkingDirectory 'C:\Repo' '默认启动参数应保留工作目录'
Assert-True ([bool]$defaultStartParams.PassThru) '默认启动参数应保留 PassThru'
Assert-Equal $defaultStartParams.WindowStyle 'Minimized' '默认启动窗口应最小化'
Assert-True (-not $defaultStartParams.ContainsKey('ArgumentList')) '未指定参数时不应写入 ArgumentList'

$argStartParams = New-CpaManagedStartProcessParams -FilePath 'C:\Repo\cc-switch.exe' -WorkingDirectory 'C:\Repo' -ArgumentList 'switch'
Assert-Equal $argStartParams.ArgumentList 'switch' '指定启动参数时应保留 ArgumentList'
Assert-Equal $argStartParams.WindowStyle 'Minimized' '带参数的启动窗口也应最小化'

Write-Host "[TEST] Invoke-CpaProcessWindowMinimizeBestEffort"
$script:minimizeAttemptCount = 0
$script:isIconicCheckCount = 0
$fakeWindowProcess = [PSCustomObject]@{
  MainWindowHandle = [IntPtr]12345
}
$fakeWindowProcess | Add-Member -MemberType ScriptMethod -Name Refresh -Value { }
$minimizeVerified = Invoke-CpaProcessWindowMinimizeBestEffort -ProcessId 51001 -WaitTimeoutMilliseconds 200 -PollMilliseconds 10 -GetProcessById {
  param([int] $Id)
  return $fakeWindowProcess
} -MinimizeWindowHandle {
  param([IntPtr] $Handle)
  $script:minimizeAttemptCount++
  return $true
} -IsWindowMinimized {
  param([IntPtr] $Handle)
  $script:isIconicCheckCount++
  return ($script:minimizeAttemptCount -ge 2)
}
Assert-True $minimizeVerified '最小化 helper 应在窗口尚未真正最小化时继续重试直至成功'
Assert-Equal $script:minimizeAttemptCount 2 '最小化 helper 应至少重试到窗口真正最小化'
Assert-True ($script:isIconicCheckCount -ge 2) '最小化 helper 应校验窗口是否真的进入最小化状态'

Write-Host "[TEST] Start-CpaManagedProcess"
$script:capturedManagedStartParams = $null
$script:managedMinimizedPids = New-Object System.Collections.ArrayList
$startedManagedProcess = Start-CpaManagedProcess -StartParams $defaultStartParams -StartProcessAction {
  param($Params)
  $script:capturedManagedStartParams = $Params
  return @{ Id = 53001 }
} -ResolveAdditionalProcessIds {
  return @(53001, 53002, 0, 53002)
} -MinimizeProcessWindowAction {
  param([int] $ProcessId)
  [void]$script:managedMinimizedPids.Add($ProcessId)
  return $true
}
Assert-Equal $startedManagedProcess.Id 53001 'Start-CpaManagedProcess 应返回启动结果'
Assert-Equal $script:capturedManagedStartParams.WindowStyle 'Minimized' '通用启动 helper 应保留最小化窗口参数'
Assert-Equal ($script:managedMinimizedPids -join ',') '53001,53002' '通用启动 helper 应覆盖启动 PID 与附加解析到的 PID'

Write-Host "[TEST] Start-CpaProcessFromRepo"
$script:capturedCpaStartParams = $null
$script:cpaMinimizedPids = New-Object System.Collections.ArrayList
$startedCpa = Start-CpaProcessFromRepo -CpaExeFullPath 'C:\Repo\cli-proxy-api.exe' -RepoRoot 'C:\Repo' -StartProcessAction {
  param($Params)
  $script:capturedCpaStartParams = $Params
  return @{ Id = 52001 }
} -ResolveAdditionalProcessIds {
  return @(52002)
} -MinimizeProcessWindowAction {
  param([int] $ProcessId)
  [void]$script:cpaMinimizedPids.Add($ProcessId)
  return $true
}
Assert-Equal $startedCpa.Id 52001 'Start-CpaProcessFromRepo 应返回启动结果'
Assert-Equal $script:capturedCpaStartParams.WindowStyle 'Minimized' 'CPA 启动窗口应默认最小化'
Assert-Equal $script:capturedCpaStartParams.FilePath 'C:\Repo\cli-proxy-api.exe' 'CPA 启动时应使用正确的文件路径'
Assert-Equal ($script:cpaMinimizedPids -join ',') '52001,52002' 'CPA 启动后应覆盖启动 PID 与补充解析到的 PID'

Write-Host "[TEST] Get-CpaPortFromConfigYamlContent"
$sampleYamlPort = @"
port: 8321
remote-management:
  secret-key: abc123
"@
Assert-Equal (Get-CpaPortFromConfigYamlContent -YamlText $sampleYamlPort) 8321 '应解析顶层 port'

Write-Host "[TEST] Write-CpaAtomicFile"
$sessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests'
try {
  $destDir = Join-Path $repoRoot '.tmp\\codex\\tests-dest'
  $destPath = Join-Path $destDir 'out.json'
  Write-CpaAtomicFile -Content '{\"a\":1}' -DestinationPath $destPath -SessionDir $sessionDir
  Assert-Equal (Get-Content -Path $destPath -Raw -Encoding UTF8) '{\"a\":1}' '首次写入应成功'

  Write-CpaAtomicFile -Content '{\"a\":2}' -DestinationPath $destPath -SessionDir $sessionDir
  Assert-Equal (Get-Content -Path $destPath -Raw -Encoding UTF8) '{\"a\":2}' '覆盖写入应成功'
}
finally {
  if (Test-Path -Path $sessionDir) {
    Remove-Item -Recurse -Force -Path $sessionDir
  }
  $testDestDir = Join-Path $repoRoot '.tmp\\codex\\tests-dest'
  if (Test-Path -Path $testDestDir) {
    Remove-Item -Recurse -Force -Path $testDestDir
  }
}

Write-Host "[TEST] Get-CpaUsageImportDecision"
$localExport = @{
  version = 1
  exported_at = '2026-02-25T00:00:00Z'
  usage = @{
    bySource = @{
      'openai' = @{
        success = 3
        failure = 1
      }
    }
  }
}
$serverSameOrHigher = @{
  version = 1
  exported_at = '2026-02-25T00:00:05Z'
  usage = @{
    bySource = @{
      'openai' = @{
        success = 3
        failure = 2
      }
    }
  }
}
Assert-Equal (Get-CpaUsageImportDecision -LocalExport $localExport -ServerExport $serverSameOrHigher) 'AlreadyApplied' '服务端统计应被视为已包含本地数据'

$serverLower = @{
  version = 1
  exported_at = '2026-02-25T00:00:05Z'
  usage = @{
    bySource = @{
      'openai' = @{
        success = 2
        failure = 1
      }
    }
  }
}
Assert-Equal (Get-CpaUsageImportDecision -LocalExport $localExport -ServerExport $serverLower) 'NeedsImport' '服务端统计更小，应触发导入'

$serverMissingPath = @{
  version = 1
  exported_at = '2026-02-25T00:00:05Z'
  usage = @{
    bySource = @{
      'openai' = @{
        success = 3
        # failure 缺失
      }
    }
  }
}
Assert-Equal (Get-CpaUsageImportDecision -LocalExport $localExport -ServerExport $serverMissingPath) 'NeedsImport' '服务端缺少本地存在的路径时，应视为更小并触发导入'

$serverVersionMismatch = @{
  version = 2
  exported_at = '2026-02-25T00:00:05Z'
  usage = @{
    bySource = @{
      'openai' = @{
        success = 3
        failure = 1
      }
    }
  }
}
Assert-Equal (Get-CpaUsageImportDecision -LocalExport $localExport -ServerExport $serverVersionMismatch) 'Inconclusive' '版本不一致时应保持保守（避免误导入/双倍统计）'

Write-Host "[TEST] Test-CpaUsageExportIsAllZero"
$exportAllZero = @{
  version = 1
  usage = @{
    bySource = @{
      'openai' = @{
        success = 0
        failure = 0
      }
    }
    total = 0
  }
}
Assert-True (Test-CpaUsageExportIsAllZero -Export $exportAllZero) '全部数值叶子为 0 时应视为全零'

$exportHasNonZero = @{
  version = 1
  usage = @{
    bySource = @{
      'openai' = @{
        success = 0
        failure = 1
      }
    }
    total = 1
  }
}
Assert-True (-not (Test-CpaUsageExportIsAllZero -Export $exportHasNonZero)) '存在非零数值叶子时不应视为全零'

$exportNoNumericLeaves = @{
  version = 1
  usage = @{
    bySource = @{
      'openai' = @{
        note = 'x'
      }
    }
  }
}
Assert-True (-not (Test-CpaUsageExportIsAllZero -Export $exportNoNumericLeaves)) '无法提取数值叶子时不应视为全零（保持保守）'

Write-Host "[TEST] New-CpaAuthFailureMessage"
$authMsgWithPid = New-CpaAuthFailureMessage -StatusCode 403 -BaseUrl 'http://127.0.0.1:8317' -ConfigPathForHint 'config.yaml' -RunningProcessIds @(40604, 40605)
Assert-True ($authMsgWithPid -match 'HTTP 403') '应输出真实 HTTP 状态码'
Assert-True (-not ($authMsgWithPid -match 'HTTP \{0\}')) '不应出现未替换占位符'
Assert-True ($authMsgWithPid -match 'PID=40604,40605') '应在冲突场景提示检测到的 PID'
Assert-True ($authMsgWithPid -match '-BaseUrl') '应明确提示可指定 -BaseUrl'

$authMsgWithoutPid = New-CpaAuthFailureMessage -StatusCode 401 -BaseUrl 'http://127.0.0.1:8317' -ConfigPathForHint 'config.yaml'
Assert-True ($authMsgWithoutPid -match 'HTTP 401') '无 PID 场景也应输出真实状态码'
Assert-True ($authMsgWithoutPid -match 'config.yaml') '应提示管理密钥来源配置文件'

$authMsgWithTakeoverHint = New-CpaAuthFailureMessage -StatusCode 403 -BaseUrl 'http://127.0.0.1:8317' -ConfigPathForHint 'config.yaml' -RunningProcessIds @(40604) -IncludeTakeoverHint
Assert-True ($authMsgWithTakeoverHint -match '-Takeover') '应提示可显式使用 -Takeover'

Write-Host "[TEST] Invoke-CpaAuthFailureTakeover"
$script:listenerLookupCount = 0
$script:processNameLookupCount = 0
$script:stopProcessCount = 0
$script:startProcessCount = 0

$takeoverResult = Invoke-CpaAuthFailureTakeover `
  -StatusCode 403 `
  -Takeover `
  -BaseUrl 'http://127.0.0.1:8317' `
  -CpaExeFullPath 'cli-proxy-api.exe' `
  -RepoRoot $repoRoot `
  -GetListenerProcessIdsByPort {
    param([int] $Port)
    $script:listenerLookupCount++
    Assert-Equal $Port 8317 '应使用 BaseUrl 端口查询监听 PID'
    return @(40604)
  } `
  -GetProcessNameById {
    param([int] $ProcessId)
    $script:processNameLookupCount++
    Assert-Equal $ProcessId 40604 '应校验监听 PID 的进程名'
    return 'cli-proxy-api'
  } `
  -StopProcessById {
    param([int] $ProcessId)
    $script:stopProcessCount++
    Assert-Equal $ProcessId 40604 '接管时应停止冲突实例 PID'
  } `
  -StartCpaProcess {
    param([string] $ExePath, [string] $WorkingDirectory)
    $script:startProcessCount++
    Assert-Equal $ExePath 'cli-proxy-api.exe' '应使用当前目录 CPA 可执行文件重启'
    Assert-Equal $WorkingDirectory $repoRoot '应在仓库根目录启动，确保使用当前目录配置'
    return @{ Id = 50001 }
  }

Assert-True ($takeoverResult.Handled) '401/403 + -Takeover 应触发接管流程'
Assert-Equal $takeoverResult.StoppedProcessId 40604 '应记录被停止的 PID'
Assert-Equal $takeoverResult.StartedProcessId 50001 '应记录重启后的 PID'
Assert-Equal $script:listenerLookupCount 1 '接管应进行一次端口监听查询'
Assert-Equal $script:processNameLookupCount 1 '接管应进行一次进程名校验'
Assert-Equal $script:stopProcessCount 1 '接管应触发一次停止动作'
Assert-Equal $script:startProcessCount 1 '接管应触发一次重启动作'

$script:listenerLookupCount = 0
$script:processNameLookupCount = 0
$script:stopProcessCount = 0
$script:startProcessCount = 0

$defaultResult = Invoke-CpaAuthFailureTakeover `
  -StatusCode 403 `
  -BaseUrl 'http://127.0.0.1:8317' `
  -CpaExeFullPath 'cli-proxy-api.exe' `
  -RepoRoot $repoRoot `
  -GetListenerProcessIdsByPort {
    $script:listenerLookupCount++
    return @(40604)
  } `
  -GetProcessNameById {
    $script:processNameLookupCount++
    return 'cli-proxy-api'
  } `
  -StopProcessById {
    $script:stopProcessCount++
  } `
  -StartCpaProcess {
    $script:startProcessCount++
    return @{ Id = 50002 }
  }

Assert-True (-not $defaultResult.Handled) '默认未开启 -Takeover 时不应触发接管'
Assert-Equal $script:listenerLookupCount 0 '默认模式不应查询监听 PID'
Assert-Equal $script:processNameLookupCount 0 '默认模式不应校验进程名'
Assert-Equal $script:stopProcessCount 0 '默认模式不应停止进程'
Assert-Equal $script:startProcessCount 0 '默认模式不应重启进程'

Write-Host "[TEST] Invoke-CpaProcessGuardRestart"
$script:getRunningCount = 0
$script:startGuardCount = 0

Write-Host "[TEST] Invoke-CpaStartupSequence"
$script:startupPhases = New-Object System.Collections.ArrayList
$startupSequenceResult = Invoke-CpaStartupSequence `
  -StartServices {
    [void]$script:startupPhases.Add('start-services')
    return 'started'
  } `
  -AnnounceGuards {
    [void]$script:startupPhases.Add('announce-guards')
    return 'announced'
  } `
  -WarmupGuards {
    [void]$script:startupPhases.Add('warmup-guards')
    return 'warmed'
  } `
  -WaitForReady {
    [void]$script:startupPhases.Add('wait-ready')
    return @{ ServiceReady = $true }
  } `
  -RunDeferredPreparation {
    [void]$script:startupPhases.Add('deferred-preparation')
    return 'deferred'
  }

Assert-Equal ($script:startupPhases -join ',') 'start-services,announce-guards,warmup-guards,wait-ready,deferred-preparation' '启动流程应先拉起服务与守护，再执行延后整理'
Assert-Equal $startupSequenceResult.StartServices 'started' '应返回启动服务阶段结果'
Assert-Equal $startupSequenceResult.AnnounceGuards 'announced' '应返回守护公告阶段结果'
Assert-Equal $startupSequenceResult.WarmupGuards 'warmed' '应返回守护预热阶段结果'
Assert-True $startupSequenceResult.WaitForReady.ServiceReady '应返回服务就绪阶段结果'
Assert-Equal $startupSequenceResult.RunDeferredPreparation 'deferred' '应返回延后准备阶段结果'

$guardRestartResult = Invoke-CpaProcessGuardRestart `
  -EnableGuard `
  -IsLocalBaseUrl `
  -ProcessLabel 'cpa' `
  -GetRunningProcessIds {
    $script:getRunningCount++
    return @()
  } `
  -StartProcess {
    $script:startGuardCount++
    return @{ Id = 51001 }
  }

Assert-True $guardRestartResult.Restarted '已启用守护且进程缺失时应触发重启'
Assert-Equal $guardRestartResult.StartedProcessId 51001 '守护重启应记录新 PID'
Assert-Equal $script:getRunningCount 1 '守护逻辑应查询一次当前运行实例'
Assert-Equal $script:startGuardCount 1 '守护逻辑应触发一次重启'

$script:getRunningCount = 0
$script:startGuardCount = 0

$guardSkipResult = Invoke-CpaProcessGuardRestart `
  -EnableGuard `
  -IsLocalBaseUrl `
  -ProcessLabel 'ccs' `
  -GetRunningProcessIds {
    $script:getRunningCount++
    return @(41001)
  } `
  -StartProcess {
    $script:startGuardCount++
    return @{ Id = 51002 }
  }

Assert-True (-not $guardSkipResult.Restarted) '已检测到运行中实例时不应重启'
Assert-Equal $guardSkipResult.StartedProcessId 0 '未重启时 StartedProcessId 应保持 0'
Assert-Equal ($guardSkipResult.RunningProcessIds -join ',') '41001' '应返回当前检测到的运行 PID'
Assert-Equal $script:getRunningCount 1 '有实例时也应完成一次检测'
Assert-Equal $script:startGuardCount 0 '有实例时不应触发重启'

$script:getRunningCount = 0
$script:startGuardCount = 0

$guardDisabledResult = Invoke-CpaProcessGuardRestart `
  -ProcessLabel 'ccs' `
  -IsLocalBaseUrl `
  -GetRunningProcessIds {
    $script:getRunningCount++
    return @()
  } `
  -StartProcess {
    $script:startGuardCount++
    return @{ Id = 51003 }
  }

Assert-True (-not $guardDisabledResult.Restarted) '未启用守护时不应触发重启'
Assert-Equal $script:getRunningCount 0 '未启用守护时不应执行进程检测'
Assert-Equal $script:startGuardCount 0 '未启用守护时不应执行重启动作'

Write-Host "[TEST] Invoke-CpaGuardHeartbeat"
$script:guardHeartbeatEvents = New-Object System.Collections.ArrayList
$guardHeartbeatResult = Invoke-CpaGuardHeartbeat `
  -EnableCpaGuard `
  -EnableCcsGuard `
  -IsLocalBaseUrl `
  -InvokeCpaGuardRestart {
    [void]$script:guardHeartbeatEvents.Add('check-cpa')
    return @{ Restarted = $true; StartedProcessId = 61001; Reason = '' }
  } `
  -InvokeCcsGuardRestart {
    [void]$script:guardHeartbeatEvents.Add('check-ccs')
    return @{ Restarted = $false; StartedProcessId = 0; Reason = 'ccs-ok' }
  } `
  -OnCpaRestart {
    param($GuardResult)
    [void]$script:guardHeartbeatEvents.Add(("restart-cpa:{0}" -f $GuardResult.StartedProcessId))
  } `
  -OnCcsRestart {
    param($GuardResult)
    [void]$script:guardHeartbeatEvents.Add(("restart-ccs:{0}" -f $GuardResult.StartedProcessId))
  }

Assert-True $guardHeartbeatResult.Restarted '守护心跳检测到缺失进程时应返回 Restarted'
Assert-Equal ($script:guardHeartbeatEvents -join ',') 'check-cpa,restart-cpa:61001,check-ccs' '守护心跳应先检查再触发对应重启回调'
Assert-Equal ($guardHeartbeatResult.Reasons -join '；') 'ccs：ccs-ok' '未重启的一侧应保留原因说明'

Write-Host "[TEST] Wait-CpaWithGuardHeartbeat"
$script:heartbeatSleepSlices = New-Object System.Collections.ArrayList
$script:heartbeatCallCount = 0
$waitHeartbeatResult = Wait-CpaWithGuardHeartbeat `
  -TotalSeconds 5 `
  -HeartbeatSeconds 1 `
  -InvokeHeartbeat {
    $script:heartbeatCallCount++
    if ($script:heartbeatCallCount -ge 2) {
      return @{ Restarted = $true }
    }
    return @{ Restarted = $false }
  } `
  -SleepAction {
    param([int] $Seconds)
    [void]$script:heartbeatSleepSlices.Add($Seconds)
  }

Assert-True $waitHeartbeatResult.Restarted '等待期间守护命中重启时应提前结束等待'
Assert-Equal $waitHeartbeatResult.HeartbeatCount 2 '等待期间应按心跳周期执行守护检查'
Assert-Equal ($script:heartbeatSleepSlices -join ',') '1,1' '等待期间应按 1 秒切片睡眠而不是整段阻塞'

Write-Host "[TEST] Get-CcsRunningProcessIds"
$script:getByNameCount = 0
$script:getCmdCount = 0

$ccsPids = Get-CcsRunningProcessIds `
  -CcsProcessName 'cc' `
  -CcsSubCommandKeyword 'switch' `
  -GetProcessesByName {
    param([string] $Name)
    $script:getByNameCount++
    Assert-Equal $Name 'cc' '应按指定进程名查询 ccs 主进程'
    return @(
      @{ Id = 3001; ProcessName = 'cc' },
      @{ Id = 3002; ProcessName = 'cc' },
      @{ Id = 3003; ProcessName = 'cc' }
    )
  } `
  -GetProcessCommandLineById {
    param([int] $ProcessId)
    $script:getCmdCount++
    if ($ProcessId -eq 3001) { return 'cc switch --port 9000' }
    if ($ProcessId -eq 3002) { return 'cc completion powershell' }
    if ($ProcessId -eq 3003) { return 'CC.EXE SWITCH --daemon' }
    return ''
  }

Assert-Equal ($ccsPids -join ',') '3001,3003' '应仅识别命令行为 cc switch 的进程为 ccs'
Assert-Equal $script:getByNameCount 1 '应执行一次按名称查询'
Assert-Equal $script:getCmdCount 3 '应对候选进程逐个检查命令行'

$script:getByNameCount = 0
$script:getCmdCount = 0

$ccsEmpty = Get-CcsRunningProcessIds `
  -CcsProcessName 'cc' `
  -CcsSubCommandKeyword 'switch' `
  -GetProcessesByName {
    $script:getByNameCount++
    return @()
  } `
  -GetProcessCommandLineById {
    $script:getCmdCount++
    return ''
  }

Assert-Equal $ccsEmpty.Count 0 '无候选进程时应返回空列表'
Assert-Equal $script:getByNameCount 1 '无候选进程时也应执行一次名称查询'
Assert-Equal $script:getCmdCount 0 '无候选进程时不应读取命令行'

Write-Host "[TEST] Get-CcsRunningProcessIds (No Keyword)"
$script:getByNameCount = 0
$script:getCmdCount = 0

$ccsNoKeywordPids = Get-CcsRunningProcessIds `
  -CcsProcessName 'cc-switch' `
  -GetProcessesByName {
    param([string] $Name)
    $script:getByNameCount++
    Assert-Equal $Name 'cc-switch' '无关键字模式应按进程名直接查询'
    return @(
      @{ Id = 7001; ProcessName = 'cc-switch' },
      @{ Id = 7002; ProcessName = 'cc-switch' }
    )
  } `
  -GetProcessCommandLineById {
    $script:getCmdCount++
    return ''
  }

Assert-Equal ($ccsNoKeywordPids -join ',') '7001,7002' '无关键字模式应按进程名直接匹配候选 PID'
Assert-Equal $script:getByNameCount 1 '无关键字模式应执行一次名称查询'
Assert-Equal $script:getCmdCount 0 '无关键字模式不应读取命令行'

Write-Host "[TEST] Resolve-CcsStartFilePath"
$resolveSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-ccs-discovery'
try {
  $fakeInstalledExe = Join-Path $resolveSessionDir 'cc-switch.exe'
  Set-Content -Encoding UTF8 -Path $fakeInstalledExe -Value 'stub'

  $installedPathInfo = Resolve-CcsStartFilePath -CandidateExecutablePaths @($fakeInstalledExe)
  Assert-Equal $installedPathInfo.FilePath $fakeInstalledExe '应优先命中可用安装路径'
  Assert-Equal $installedPathInfo.Source 'installed-path' '命中安装路径时应标记来源 installed-path'

  $commandPathInfo = Resolve-CcsStartFilePath -CandidateExecutablePaths @('Z:\\__not_exists__\\cc-switch.exe') -ResolveCommandPath {
    param([string] $CommandName)
    if ($CommandName -eq 'cc-switch.exe') { return 'C:\\Tools\\cc-switch.exe' }
    return ''
  }
  Assert-Equal $commandPathInfo.FilePath 'C:\\Tools\\cc-switch.exe' '未命中安装路径时应回退 PATH 命令探测'
  Assert-Equal $commandPathInfo.Source 'path-command' 'PATH 命中时应标记来源 path-command'

  $userPathInfo = Resolve-CcsStartFilePath `
    -RepoRoot $repoRoot `
    -RequestedStartFilePath '.\\tools\\cc-switch.exe' `
    -ResolveRepoPath {
      param([string] $Root, [string] $PathValue)
      return ("RESOLVED::{0}" -f $PathValue)
    }
  Assert-Equal $userPathInfo.FilePath 'RESOLVED::.\\tools\\cc-switch.exe' '指定相对路径时应走路径解析回调'
  Assert-Equal $userPathInfo.Source 'user-path' '指定路径时应标记来源 user-path'
}
finally {
  if (Test-Path -Path $resolveSessionDir) {
    Remove-Item -Recurse -Force -Path $resolveSessionDir
  }
}

Write-Host "[TEST] Resolve-CcsGuardProfile"
$profileForCcSwitch = Resolve-CcsGuardProfile -ResolvedStartFilePath 'C:\\Users\\mz\\AppData\\Local\\Programs\\CC Switch\\cc-switch.exe'
Assert-Equal $profileForCcSwitch.ProcessName 'cc-switch' 'cc-switch.exe 应默认推断进程名 cc-switch'
Assert-Equal $profileForCcSwitch.SubCommandKeyword '' 'cc-switch.exe 默认不要求子命令关键字'
Assert-Equal $profileForCcSwitch.StartArguments '' 'cc-switch.exe 默认启动参数应为空'

$profileForCc = Resolve-CcsGuardProfile -ResolvedStartFilePath 'cc'
Assert-Equal $profileForCc.ProcessName 'cc' 'cc 命令默认推断进程名 cc'
Assert-Equal $profileForCc.SubCommandKeyword 'switch' 'cc 命令默认子命令关键字应为 switch'
Assert-Equal $profileForCc.StartArguments 'switch' 'cc 命令默认启动参数应为 switch'

$profileWithOverride = Resolve-CcsGuardProfile `
  -ResolvedStartFilePath 'cc-switch.exe' `
  -ConfiguredStartArguments '--daemon' `
  -StartArgumentsSpecified
Assert-Equal $profileWithOverride.StartArguments '--daemon' '指定启动参数时应保留用户值'

$script:getRunningCount = 0
$script:startGuardCount = 0

$ccsGuardRestartResult = Invoke-CpaProcessGuardRestart `
  -EnableGuard `
  -IsLocalBaseUrl `
  -ProcessLabel 'ccs' `
  -GetRunningProcessIds { return @() } `
  -StartProcess {
    param([string] $Label)
    Assert-Equal $Label 'ccs' 'ccs 守护应将标签传入启动回调'
    return @{ Id = 51001 }
  }

Assert-True $ccsGuardRestartResult.Restarted 'ccs 守护应可独立触发重启'
Assert-Equal $ccsGuardRestartResult.StartedProcessId 51001 'ccs 守护应记录启动后的 PID'

Write-Host "[TEST] Get-CcsGuardEnabledMessage"
$ccsGuardMessage = Get-CcsGuardEnabledMessage -IsLocalBaseUrl
Assert-Equal $ccsGuardMessage '已启用 ccs 守护：检测到 ccs 退出时将自动拉起。' 'ccs 守护默认应输出精简公告'
Assert-True (-not ($ccsGuardMessage -like '*cc-switch.exe*')) '精简公告不应包含完整启动路径'

Write-Host "[TEST] Get-CpaUsageArchiveAssessment (Metadata Fast Path)"
$cleanArchiveFastPathRaw = New-CpaUsageArchiveRaw -Export (New-TestCpaUsageExport -TotalRequests 2 -TotalTokens 20 -Day '2026-03-06' -Hour '11') -SlotId '20260306-1130' -Mode 'full' -IsClean
$script:fastPathParseCount = 0
$fastPathAssessment = Get-CpaUsageArchiveAssessment `
  -Path 'usage-archive-20260306-1130.json' `
  -TestPathAction { return $true } `
  -ReadContentAction { param([string] $TargetPath) return $cleanArchiveFastPathRaw } `
  -ParseJsonAction {
    param([string] $JsonText)
    $script:fastPathParseCount++
    throw 'verified clean archive should not require full JSON parse'
  }

Assert-True $fastPathAssessment.IsClean '带已验证 metadata 的归档应被识别为 clean'
Assert-True (-not $fastPathAssessment.IsDirty) '带已验证 metadata 的归档不应被标记为 dirty'
Assert-Equal $fastPathAssessment.Mode 'full' '快路径仍应保留归档模式'
Assert-Equal $fastPathAssessment.Reason 'metadata-verified-clean' '快路径应标记为 metadata-verified-clean'
Assert-Equal $script:fastPathParseCount 0 '已验证 clean metadata 归档不应触发完整 JSON 解析'

Write-Host "[TEST] Get-CpaUsageArchiveAssessment (Legacy Clean Metadata Fallback)"
$legacyCleanExport = New-TestCpaUsageExport -TotalRequests 3 -TotalTokens 30 -Day '2026-03-06' -Hour '11'
$legacyCleanArchiveObject = Convert-CpaJsonToHashtable -JsonText ($legacyCleanExport | ConvertTo-Json -Depth 100 -Compress)
$legacyCleanArchiveObject['archive_metadata'] = @{
  version = 1
  slot_id = '20260306-1130'
  mode = 'full'
  is_clean = $true
  clean_reason = 'trusted-latest'
  created_at = '2026-03-06T11:30:00.0000000+08:00'
}
$legacyCleanArchiveRaw = $legacyCleanArchiveObject | ConvertTo-Json -Depth 100 -Compress
$script:legacyFallbackParseCount = 0
$legacyFallbackAssessment = Get-CpaUsageArchiveAssessment `
  -Path 'usage-archive-20260306-1130.json' `
  -TestPathAction { return $true } `
  -ReadContentAction { param([string] $TargetPath) return $legacyCleanArchiveRaw } `
  -ParseJsonAction {
    param([string] $JsonText)
    $script:legacyFallbackParseCount++
    return (Convert-CpaJsonToHashtable -JsonText $JsonText)
  }

Assert-True $legacyFallbackAssessment.IsClean '旧版缺少校验字段的 clean metadata 归档在完整解析成功后仍可保留'
Assert-Equal $legacyFallbackAssessment.Reason 'metadata-clean' '旧版 metadata 应回退完整解析后按 metadata-clean 处理'
Assert-Equal $script:legacyFallbackParseCount 1 '缺少校验字段时必须回退完整 JSON 解析'

Write-Host "[TEST] Get-CpaUsageArchiveAssessment (Metadata Verification Failure)"
$tamperedArchiveRaw = $cleanArchiveFastPathRaw.Replace('test-source', 'test-broken')
$script:verifyFailureParseCount = 0
$verifyFailureAssessment = Get-CpaUsageArchiveAssessment `
  -Path 'usage-archive-20260306-1130.json' `
  -TestPathAction { return $true } `
  -ReadContentAction { param([string] $TargetPath) return $tamperedArchiveRaw } `
  -ParseJsonAction {
    param([string] $JsonText)
    $script:verifyFailureParseCount++
    return (Convert-CpaJsonToHashtable -JsonText $JsonText)
  }

Assert-True $verifyFailureAssessment.IsDirty '校验字段与正文不一致时应直接判为 dirty'
Assert-True (-not $verifyFailureAssessment.IsClean) '校验失败时不应继续信任 clean metadata'
Assert-Equal $verifyFailureAssessment.Reason 'metadata-payload-sha256-mismatch' '正文被篡改时应给出明确的 metadata 校验失败原因'
Assert-Equal $script:verifyFailureParseCount 1 'metadata 校验失败时应回退完整解析以补充摘要信息'


Write-Host "[TEST] New-CpaUsageArchiveRawFromPayloadRaw"
$payloadSourceExport = New-TestCpaUsageExport -TotalRequests 4 -TotalTokens 44 -Day '2026-03-06' -Hour '12'
$payloadSourceRaw = $payloadSourceExport | ConvertTo-Json -Depth 100 -Compress
$upgradedArchiveRaw = New-CpaUsageArchiveRawFromPayloadRaw -PayloadRaw $payloadSourceRaw -SlotId '20260306-1200' -Mode 'incremental' -IsClean -CleanReason 'metadata-upgrade'
$upgradedPayloadRaw = Get-CpaUsageArchivePayloadRawFromArchiveRaw -RawJson $upgradedArchiveRaw
$upgradedMetadata = Get-CpaUsageArchiveMetadataFromRaw -RawJson $upgradedArchiveRaw

Assert-Equal $upgradedPayloadRaw $payloadSourceRaw '基于 payload raw 的升级不应重排原始 payload'
Assert-Equal $upgradedMetadata.Version 2 '基于 payload raw 的升级应写入 v2 metadata'
Assert-Equal $upgradedMetadata.PayloadLength $payloadSourceRaw.Length '升级 metadata 应记录原始 payload 长度'
Assert-Equal $upgradedMetadata.PayloadSha256 (Get-CpaSha256Hex -Text $payloadSourceRaw) '升级 metadata 应记录原始 payload 哈希'

Write-Host "[TEST] Invoke-CpaUsageArchiveMetadataUpgrade"
$upgradeSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-archive-upgrade'
try {
  $upgradeArchiveDir = Join-Path $upgradeSessionDir '归档'
  New-Item -ItemType Directory -Force -Path $upgradeArchiveDir | Out-Null

  $legacyMetadataExport = New-TestCpaUsageExport -TotalRequests 6 -TotalTokens 60 -Day '2026-03-06' -Hour '12'
  $legacyMetadataPayloadRaw = $legacyMetadataExport | ConvertTo-Json -Depth 100 -Compress
  $legacyMetadataArchiveObject = Convert-CpaJsonToHashtable -JsonText $legacyMetadataPayloadRaw
  $legacyMetadataArchiveObject['archive_metadata'] = @{
    version = 1
    slot_id = '20260306-1200'
    mode = 'full'
    is_clean = $true
    clean_reason = 'trusted-latest'
    created_at = '2026-03-06T12:00:00.0000000+08:00'
  }
  $legacyMetadataArchiveRaw = $legacyMetadataArchiveObject | ConvertTo-Json -Depth 100 -Compress
  $legacyMetadataPath = Join-Path $upgradeArchiveDir 'usage-archive-20260306-1200.json'
  Set-Content -Encoding UTF8 -Path $legacyMetadataPath -Value $legacyMetadataArchiveRaw

  $legacyCleanExport = New-TestCpaUsageExport -TotalRequests 101 -TotalTokens 1010 -Day '2026-03-06' -Hour '12'
  $legacyCleanRaw = $legacyCleanExport | ConvertTo-Json -Depth 100 -Compress
  $legacyCleanPath = Join-Path $upgradeArchiveDir 'usage-archive-20260306-1210.json'
  Set-Content -Encoding UTF8 -Path $legacyCleanPath -Value $legacyCleanRaw

  $dirtyLegacyRaw = (New-TestCpaUsageExport -TotalRequests 1 -TotalTokens 10 -Day '2026-03-06' -Hour '12' -DetailsCount 1) | ConvertTo-Json -Depth 100 -Compress
  $dirtyLegacyPath = Join-Path $upgradeArchiveDir 'usage-archive-20260306-1220.json'
  Set-Content -Encoding UTF8 -Path $dirtyLegacyPath -Value $dirtyLegacyRaw

  $verifiedArchiveRaw = New-CpaUsageArchiveRaw -Export (New-TestCpaUsageExport -TotalRequests 8 -TotalTokens 80 -Day '2026-03-06' -Hour '12') -SlotId '20260306-1230' -Mode 'full' -IsClean
  $verifiedArchivePath = Join-Path $upgradeArchiveDir 'usage-archive-20260306-1230.json'
  Set-Content -Encoding UTF8 -Path $verifiedArchivePath -Value $verifiedArchiveRaw

  $upgradeWriteSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-archive-upgrade-write'
  try {
    $upgradeResult = Invoke-CpaUsageArchiveMetadataUpgrade -ArchiveDir $upgradeArchiveDir -SessionDir $upgradeWriteSessionDir -Now ([datetime]'2026-03-06T12:40:00')
  }
  finally {
    if (Test-Path -Path $upgradeWriteSessionDir) {
      Remove-Item -Recurse -Force -Path $upgradeWriteSessionDir
    }
  }

  $upgradedNames = @($upgradeResult.UpgradedArchiveFiles | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
  Assert-Equal $upgradeResult.UpgradedArchiveCount 2 '仅旧版 clean 归档应被无损升级'
  Assert-True ($upgradedNames -contains 'usage-archive-20260306-1200.json') '旧版 clean metadata 归档应被升级'
  Assert-True ($upgradedNames -contains 'usage-archive-20260306-1210.json') '纯 legacy clean 归档应被升级'
  Assert-True (-not ($upgradedNames -contains 'usage-archive-20260306-1220.json')) '脏归档不应被升级'
  Assert-True (-not ($upgradedNames -contains 'usage-archive-20260306-1230.json')) '已验证的 v2 归档不应重复升级'

  $upgradedLegacyMetadataRaw = Get-Content -Path $legacyMetadataPath -Raw -Encoding UTF8
  $upgradedLegacyCleanRaw = Get-Content -Path $legacyCleanPath -Raw -Encoding UTF8
  Assert-Equal (Get-CpaUsageArchivePayloadRawFromArchiveRaw -RawJson $upgradedLegacyMetadataRaw) $legacyMetadataPayloadRaw '升级旧版 metadata 归档时应保留原始 payload raw'
  Assert-Equal (Get-CpaUsageArchivePayloadRawFromArchiveRaw -RawJson $upgradedLegacyCleanRaw) $legacyCleanRaw '升级 legacy clean 归档时应保留原始 payload raw'
  Assert-Equal ((Get-CpaUsageArchiveMetadataFromRaw -RawJson $upgradedLegacyMetadataRaw).Version) 2 '升级后应补写 v2 metadata'
  Assert-Equal ((Get-CpaUsageArchiveMetadataFromRaw -RawJson $upgradedLegacyCleanRaw).Version) 2 'legacy clean 升级后也应补写 v2 metadata'
  Assert-Equal (Get-CpaUsageArchiveAssessment -Path $legacyMetadataPath).Reason 'metadata-verified-clean' '升级后的旧版 metadata 归档应转为 verified clean'
  Assert-Equal (Get-CpaUsageArchiveAssessment -Path $legacyCleanPath).Reason 'metadata-verified-clean' '升级后的 legacy clean 归档应转为 verified clean'
  Assert-Equal ((Get-Content -Path $dirtyLegacyPath -Raw -Encoding UTF8).Trim()) $dirtyLegacyRaw '脏归档升级流程不应改写原文件'
  Assert-Equal ((Get-Content -Path $verifiedArchivePath -Raw -Encoding UTF8).Trim()) $verifiedArchiveRaw '已验证 v2 归档不应被改写'
}
finally {
  if (Test-Path -Path $upgradeSessionDir) {
    Remove-Item -Recurse -Force -Path $upgradeSessionDir
  }
}
Write-Host "[TEST] Get-CpaUsageArchiveSlotId"
$slot1000 = Get-CpaUsageArchiveSlotId -Now ([datetime]'2026-03-06T10:09:59') -IntervalMinutes 10
Assert-Equal $slot1000 '20260306-1000' '10:09:59 应归入 10:00 档位'

$slot1010 = Get-CpaUsageArchiveSlotId -Now ([datetime]'2026-03-06T10:10:00') -IntervalMinutes 10
Assert-Equal $slot1010 '20260306-1010' '10:10:00 应归入 10:10 档位'

Write-Host "[TEST] Get-CpaUsageArchiveCheckpointMode"
Assert-Equal (Get-CpaUsageArchiveCheckpointMode -Now ([datetime]'2026-03-06T10:20:00') -IntervalMinutes 10 -FullCheckpointMinutes 30) 'incremental' '非 30 分钟槽位应生成增量检查点'
Assert-Equal (Get-CpaUsageArchiveCheckpointMode -Now ([datetime]'2026-03-06T10:30:00') -IntervalMinutes 10 -FullCheckpointMinutes 30) 'full' '30 分钟槽位应生成全量检查点'
Assert-Equal (Get-CpaUsageArchiveCheckpointMode -Now ([datetime]'2026-03-06T11:00:00') -IntervalMinutes 10 -FullCheckpointMinutes 30) 'full' '整点槽位也应生成全量检查点'


Write-Host "[TEST] Get-CpaUsageArchiveRetentionMode"
Assert-Equal (Get-CpaUsageArchiveRetentionMode -Assessment @{ Mode = 'incremental'; IsLegacy = $false } -Timestamp ([datetime]'2026-03-06T10:30:00') -FullCheckpointMinutes 30) 'incremental' '带 metadata 的增量检查点不应因槽位被误判为全量'
Assert-Equal (Get-CpaUsageArchiveRetentionMode -Assessment @{ Mode = 'full'; IsLegacy = $false } -Timestamp ([datetime]'2026-03-06T10:30:00') -FullCheckpointMinutes 30) 'full' '带 metadata 的全量检查点应保持 full'
Assert-Equal (Get-CpaUsageArchiveRetentionMode -Assessment @{ Mode = ''; IsLegacy = $true } -Timestamp ([datetime]'2026-03-06T10:30:00') -FullCheckpointMinutes 30) 'full' 'legacy 归档在 30 分钟槽位应按全量推断'
Assert-Equal (Get-CpaUsageArchiveRetentionMode -Assessment @{ Mode = ''; IsLegacy = $true } -Timestamp ([datetime]'2026-03-06T10:20:00') -FullCheckpointMinutes 30) 'incremental' 'legacy 归档在普通槽位应按增量推断'

Write-Host "[TEST] Get-CpaUsageArchivePlan"
$archiveSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-archive'
try {
  $archiveDir = Join-Path $archiveSessionDir '归档'
  New-Item -ItemType Directory -Force -Path $archiveDir | Out-Null

  $planWhenEmpty = Get-CpaUsageArchivePlan -ArchiveDir $archiveDir -Now ([datetime]'2026-03-06T10:09:59') -IntervalMinutes 10
  Assert-True $planWhenEmpty.Due '无归档文件时应立即归档'
  Assert-True ($planWhenEmpty.ArchivePath -like '*usage-archive-20260306-1000.json') '应生成当前 10 分钟档位文件名'

  $sameSlotFile = Join-Path $archiveDir 'usage-archive-20260306-1000.json'
  $cleanSameSlotRaw = New-CpaUsageArchiveRaw -Export (New-TestCpaUsageExport -TotalRequests 3 -TotalTokens 30) -SlotId '20260306-1000' -Mode 'incremental' -IsClean
  Set-Content -Encoding UTF8 -Path $sameSlotFile -Value $cleanSameSlotRaw

  $planSameSlot = Get-CpaUsageArchivePlan -ArchiveDir $archiveDir -Now ([datetime]'2026-03-06T10:09:59') -IntervalMinutes 10
  Assert-True (-not $planSameSlot.Due) '同一档位已归档时不应重复归档'

  $dirtySameSlot = New-TestCpaUsageExport -TotalRequests 1 -TotalTokens 30 -Day '2026-03-06' -Hour '10' -DetailsCount 1
  Set-Content -Encoding UTF8 -Path $sameSlotFile -Value ($dirtySameSlot | ConvertTo-Json -Depth 100 -Compress)

  $planDirtySameSlot = Get-CpaUsageArchivePlan -ArchiveDir $archiveDir -Now ([datetime]'2026-03-06T10:09:59') -IntervalMinutes 10
  Assert-True $planDirtySameSlot.Due '同一档位若已有异常归档，应允许重写生成干净归档'

  $planNextSlot = Get-CpaUsageArchivePlan -ArchiveDir $archiveDir -Now ([datetime]'2026-03-06T10:10:00') -IntervalMinutes 10
  Assert-True $planNextSlot.Due '进入下一档位后应触发新归档'
  Assert-True ($planNextSlot.ArchivePath -like '*usage-archive-20260306-1010.json') '下一档位应生成新文件名'
}
finally {
  if (Test-Path -Path $archiveSessionDir) {
    Remove-Item -Recurse -Force -Path $archiveSessionDir
  }
}

Write-Host "[TEST] Get-CpaUsageArchiveRetentionPlan"
$retentionSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-archive-retention'
try {
  $retentionArchiveDir = Join-Path $retentionSessionDir '归档'
  New-Item -ItemType Directory -Force -Path $retentionArchiveDir | Out-Null

  $retentionFiles = @(
    @{ Name = 'usage-archive-20260306-1140.json'; Export = (New-TestCpaUsageExport -TotalRequests 2 -TotalTokens 20 -Day '2026-03-06' -Hour '11'); Clean = $true; Mode = 'incremental' },
    @{ Name = 'usage-archive-20260306-1130.json'; Export = (New-TestCpaUsageExport -TotalRequests 1 -TotalTokens 10 -Day '2026-03-06' -Hour '11'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260306-1150.json'; Export = (New-TestCpaUsageExport -TotalRequests 1 -TotalTokens 30 -Day '2026-03-06' -Hour '11'); Clean = $false; Mode = 'incremental' },
    @{ Name = 'usage-archive-20260305-0900.json'; Export = (New-TestCpaUsageExport -TotalRequests 4 -TotalTokens 40 -Day '2026-03-05' -Hour '09'); Clean = $true; Mode = 'incremental' },
    @{ Name = 'usage-archive-20260305-2130.json'; Export = (New-TestCpaUsageExport -TotalRequests 6 -TotalTokens 60 -Day '2026-03-05' -Hour '21'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260305-0930.json'; Export = (New-TestCpaUsageExport -TotalRequests 5 -TotalTokens 50 -Day '2026-03-05' -Hour '09'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260304-0830.json'; Export = (New-TestCpaUsageExport -TotalRequests 7 -TotalTokens 70 -Day '2026-03-04' -Hour '08'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260220-2230.json'; Export = (New-TestCpaUsageExport -TotalRequests 8 -TotalTokens 80 -Day '2026-02-20' -Hour '22'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260220-2200.json'; Export = (New-TestCpaUsageExport -TotalRequests 3 -TotalTokens 30 -Day '2026-02-20' -Hour '22'); Clean = $true; Mode = 'incremental' },
    @{ Name = 'usage-archive-20260218-0930.json'; Export = (New-TestCpaUsageExport -TotalRequests 9 -TotalTokens 90 -Day '2026-02-18' -Hour '09'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260210-1230.json'; Export = (New-TestCpaUsageExport -TotalRequests 10 -TotalTokens 100 -Day '2026-02-10' -Hour '12'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260128-2330.json'; Export = (New-TestCpaUsageExport -TotalRequests 11 -TotalTokens 110 -Day '2026-01-28' -Hour '23'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20260105-0830.json'; Export = (New-TestCpaUsageExport -TotalRequests 12 -TotalTokens 120 -Day '2026-01-05' -Hour '08'); Clean = $true; Mode = 'full' },
    @{ Name = 'usage-archive-20250115-1230.json'; Export = (New-TestCpaUsageExport -TotalRequests 13 -TotalTokens 130 -Day '2025-01-15' -Hour '12'); Clean = $true; Mode = 'full' }
  )

  foreach ($entry in $retentionFiles) {
    $slotId = ($entry.Name -replace '^usage-archive-', '' -replace '\.json$', '')
    $payloadRaw = if ($entry.Clean) {
      New-CpaUsageArchiveRaw -Export $entry.Export -SlotId $slotId -Mode $entry.Mode -IsClean
    }
    else {
      ($entry.Export | ConvertTo-Json -Depth 100 -Compress)
    }

    Set-Content -Encoding UTF8 -Path (Join-Path $retentionArchiveDir $entry.Name) -Value $payloadRaw
  }

  $retentionPlan = Get-CpaUsageArchiveRetentionPlan -ArchiveDir $retentionArchiveDir -Now ([datetime]'2026-03-06T22:00:00')
  $keptNames = @($retentionPlan.KeepFiles | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
  $deletedNames = @($retentionPlan.DeleteFiles | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
  $dirtyFindingNames = @($retentionPlan.DirtyFindings | ForEach-Object { [string]$_.Name } | Sort-Object)

  Assert-True ($keptNames -contains 'usage-archive-20260306-1140.json') '最近 1 天内应保留增量检查点'
  Assert-True ($keptNames -contains 'usage-archive-20260306-1130.json') '最近 1 天内应保留全量检查点'
  Assert-True ($deletedNames -contains 'usage-archive-20260305-0900.json') '超过 1 天的增量检查点应清理'
  Assert-True ($keptNames -contains 'usage-archive-20260305-2130.json') '最近 7 天内应只保留当天最新的全量检查点'
  Assert-True (-not ($keptNames -contains 'usage-archive-20260305-0930.json')) '最近 7 天内同一天较早的全量检查点应清理'
  Assert-True ($keptNames -contains 'usage-archive-20260304-0830.json') '最近 7 天内另一自然日的全量检查点应保留'
  Assert-True ($keptNames -contains 'usage-archive-20260220-2230.json') '最近 30 天内同一周应保留最新的全量检查点'
  Assert-True ($deletedNames -contains 'usage-archive-20260220-2200.json') '超过 1 天的增量检查点不参与长期保留'
  Assert-True (-not ($keptNames -contains 'usage-archive-20260218-0930.json')) '最近 30 天内同一周较早的全量检查点应清理'
  Assert-True ($keptNames -contains 'usage-archive-20260210-1230.json') '最近 30 天内另一周的全量检查点应保留'
  Assert-True ($keptNames -contains 'usage-archive-20260128-2330.json') '最近 12 个月内同一月份应保留最新全量检查点'
  Assert-True (-not ($keptNames -contains 'usage-archive-20260105-0830.json')) '最近 12 个月内同月较早全量检查点应清理'
  Assert-True (-not ($keptNames -contains 'usage-archive-20260306-1150.json')) '缺少 clean 标记且形态异常的旧归档应清理'
  Assert-True ($deletedNames -contains 'usage-archive-20250115-1230.json') '超过 12 个月的全量检查点应清理'
  Assert-True ($deletedNames -contains 'usage-archive-20260306-1150.json') '异常归档应进入删除列表'
  Assert-True ($dirtyFindingNames -contains 'usage-archive-20260306-1150.json') '归档保留计划应在首次扫描时产出脏归档明细'
}
finally {
  if (Test-Path -Path $retentionSessionDir) {
    Remove-Item -Recurse -Force -Path $retentionSessionDir
  }
}

Write-Host "[TEST] Invoke-CpaUsageDirectoryCleanup"
$cleanupSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'tests-usage-cleanup'
try {
  $usageDir = Join-Path $cleanupSessionDir '使用统计'
  $archiveDir = Join-Path $usageDir '归档'
  $backupDir = Join-Path $usageDir 'usage-backups'
  New-Item -ItemType Directory -Force -Path $archiveDir | Out-Null
  New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

  Set-Content -Encoding UTF8 -Path (Join-Path $usageDir 'usage-latest.json') -Value '{}'
  Set-Content -Encoding UTF8 -Path (Join-Path $usageDir 'usage-export-2026-02-25T00-38-25-029Z.json') -Value '{}'
  Set-Content -Encoding UTF8 -Path (Join-Path $usageDir 'usage-latest.before-restore-20260306-093206.json') -Value '{}'
  Set-Content -Encoding UTF8 -Path (Join-Path $backupDir 'usage-latest-snapshot-20260306-102523.json') -Value '{}'
  $cleanArchiveRaw = New-CpaUsageArchiveRaw -Export (New-TestCpaUsageExport -TotalRequests 2 -TotalTokens 20 -Day '2026-03-06' -Hour '11') -SlotId '20260306-1140' -Mode 'incremental' -IsClean
  Set-Content -Encoding UTF8 -Path (Join-Path $archiveDir 'usage-archive-20260306-1140.json') -Value $cleanArchiveRaw
  $cleanupLegacyExport = New-TestCpaUsageExport -TotalRequests 101 -TotalTokens 1010 -Day '2026-03-06' -Hour '11'
  $cleanupLegacyRaw = $cleanupLegacyExport | ConvertTo-Json -Depth 100 -Compress
  Set-Content -Encoding UTF8 -Path (Join-Path $archiveDir 'usage-archive-20260306-1120.json') -Value $cleanupLegacyRaw
  Set-Content -Encoding UTF8 -Path (Join-Path $archiveDir 'usage-archive-20260306-1130.json') -Value ((New-TestCpaUsageExport -TotalRequests 1 -TotalTokens 10 -Day '2026-03-06' -Hour '11' -DetailsCount 1) | ConvertTo-Json -Depth 100 -Compress)
  Set-Content -Encoding UTF8 -Path (Join-Path $archiveDir 'usage-restored-20260306-112046.json') -Value '{}'
  Set-Content -Encoding UTF8 -Path (Join-Path $archiveDir 'usage-service-before-recover-20260306-112046.json') -Value '{}'

  $cleanupResult = Invoke-CpaUsageDirectoryCleanup -UsageDir $usageDir -Now ([datetime]'2026-03-06T12:00:00') -SessionDir $cleanupSessionDir

  Assert-True (Test-Path -Path (Join-Path $usageDir 'usage-latest.json')) '主文件应保留'
  Assert-True (-not (Test-Path -Path (Join-Path $usageDir 'usage-export-2026-02-25T00-38-25-029Z.json'))) '旧导出对照文件应清理'
  Assert-True (-not (Test-Path -Path (Join-Path $usageDir 'usage-latest.before-restore-20260306-093206.json'))) '恢复前损毁对照文件应清理'
  Assert-True (-not (Test-Path -Path $backupDir)) 'usage-backups 目录应整体清理'
  Assert-True (Test-Path -Path (Join-Path $archiveDir 'usage-archive-20260306-1140.json')) '干净归档文件应保留'
  Assert-True (Test-Path -Path (Join-Path $archiveDir 'usage-archive-20260306-1120.json')) '旧 clean 归档应在清理前被升级并保留'
  Assert-Equal $cleanupResult.UpgradedArchiveCount 1 '目录清理应统计旧 clean 归档升级数量'
  Assert-True (@($cleanupResult.UpgradedArchiveFiles | ForEach-Object { Split-Path $_ -Leaf }) -contains 'usage-archive-20260306-1120.json') '目录清理应返回被升级的归档列表'
  Assert-Equal (Get-CpaUsageArchiveAssessment -Path (Join-Path $archiveDir 'usage-archive-20260306-1120.json')).Reason 'metadata-verified-clean' '目录清理升级后的归档应转为 verified clean'
  Assert-True (-not (Test-Path -Path (Join-Path $archiveDir 'usage-archive-20260306-1130.json'))) '异常归档文件应清理'
  Assert-True (-not (Test-Path -Path (Join-Path $archiveDir 'usage-restored-20260306-112046.json'))) '恢复对照文件应从归档目录清理'
  Assert-True (-not (Test-Path -Path (Join-Path $archiveDir 'usage-service-before-recover-20260306-112046.json'))) '恢复前服务端对照文件应从归档目录清理'
  Assert-True ($cleanupResult.RemovedRootFiles -ge 2) '应统计根目录清理数量'
  Assert-True ($cleanupResult.RemovedArchiveNonArchiveFiles -ge 2) '应统计归档目录中的非归档清理数量'
  Assert-True ($cleanupResult.RemovedArchiveFiles -ge 1) '异常归档应计入归档删除数量'
}
finally {
  if (Test-Path -Path $cleanupSessionDir) {
    Remove-Item -Recurse -Force -Path $cleanupSessionDir
  }
}

Write-Host "[TEST] Get-CpaUsageRehydratePlan"
$rehydratePreviousSummary = @{
  Valid = $true
  TotalRequests = 1000
  TotalTokens = 100000
  DetailsCount = 1000
  DayCount = 10
  DayMin = '2026-02-20'
  DayMax = '2026-03-01'
}
$rehydrateCurrentSummary = @{
  Valid = $true
  TotalRequests = 120
  TotalTokens = 1500
  DetailsCount = 120
  DayCount = 1
  DayMin = '2026-03-06'
  DayMax = '2026-03-06'
}
$rehydratePlan = Get-CpaUsageRehydratePlan -PreviousSummary $rehydratePreviousSummary -CurrentSummary $rehydrateCurrentSummary -HasLocalBaseline -Now ([datetimeoffset]'2026-03-06T23:00:00+08:00')
Assert-True $rehydratePlan.ShouldRehydrate '服务端统计回退且本地基线存在时应建议自动回灌'
$rehydrateCooldownPlan = Get-CpaUsageRehydratePlan -PreviousSummary $rehydratePreviousSummary -CurrentSummary $rehydrateCurrentSummary -HasLocalBaseline -LastAttemptAt ([datetimeoffset]'2026-03-06T22:59:40+08:00') -Now ([datetimeoffset]'2026-03-06T23:00:00+08:00') -CooldownSeconds 60

Write-Host "[TEST] Get-CpaUsageLatestAutoRepairPlan"
$invalidLatestSummary = @{
  Valid = $false
  TotalRequests = 0
  TotalTokens = 0
  DetailsCount = 0
  DayCount = 0
  DayMin = ''
  DayMax = ''
}
$serviceHealthySummary = @{
  Valid = $true
  TotalRequests = 2000
  TotalTokens = 200000
  DetailsCount = 2000
  DayCount = 20
  DayMin = '2026-02-15'
  DayMax = '2026-03-06'
}
$serviceEmptySummary = @{
  Valid = $true
  TotalRequests = 0
  TotalTokens = 0
  DetailsCount = 0
  DayCount = 0
  DayMin = ''
  DayMax = ''
}
$snapshotSummary = @{
  Valid = $true
  TotalRequests = 1000
  TotalTokens = 100000
  DetailsCount = 1000
  DayCount = 10
  DayMin = '2026-02-20'
  DayMax = '2026-03-01'
}
$servicePlan = Get-CpaUsageLatestAutoRepairPlan -CurrentSummary $invalidLatestSummary -ServiceSummary $serviceHealthySummary -BestSnapshotSummary $snapshotSummary
Assert-True $servicePlan.ShouldRepair '主文件损坏时应进入自恢复流程'
Assert-Equal $servicePlan.PreferredSource 'service-export' '服务端统计健康且不低于本地快照时，应优先直接回填主文件'
Assert-True (-not $servicePlan.ShouldImportSnapshotToService) '直接使用服务端回填时不应再导入快照'

$snapshotPlusLogsPlan = Get-CpaUsageLatestAutoRepairPlan -CurrentSummary $invalidLatestSummary -ServiceSummary $rehydrateCurrentSummary -BestSnapshotSummary $snapshotSummary -HasBusinessLogs
Assert-Equal $snapshotPlusLogsPlan.PreferredSource 'snapshot+logs' '服务端明显回退时，应优先使用快照并叠加日志恢复'
Assert-True $snapshotPlusLogsPlan.ShouldImportSnapshotToService '快照恢复时应先将快照导回服务端'
Assert-True $snapshotPlusLogsPlan.ShouldReplayLogsToService '存在业务日志时应继续回放日志恢复缺失日期'

$snapshotOnlyPlan = Get-CpaUsageLatestAutoRepairPlan -CurrentSummary $invalidLatestSummary -ServiceSummary $serviceEmptySummary -BestSnapshotSummary $snapshotSummary
Assert-Equal $snapshotOnlyPlan.PreferredSource 'snapshot' '服务端为空但存在干净快照时，应至少先用快照恢复'
Assert-True $snapshotOnlyPlan.ShouldImportSnapshotToService '快照恢复时应将快照导回服务端'
Assert-True (-not $snapshotOnlyPlan.ShouldReplayLogsToService) '没有日志时不应标记日志恢复'

$noRepairPlan = Get-CpaUsageLatestAutoRepairPlan -CurrentSummary $invalidLatestSummary -ServiceSummary $serviceEmptySummary
Assert-Equal $noRepairPlan.PreferredSource 'none' '没有健康服务端也没有快照时不应伪造恢复来源'
Assert-True (-not $noRepairPlan.CanRepair) '没有任何可用来源时应明确标记无法自动恢复'
Assert-True (-not $rehydrateCooldownPlan.ShouldRehydrate) '回灌冷却时间内不应重复触发自动回灌'

Write-Host "[TEST] Convert-CpaUsageLogLineToRecord"
$recordOk = Convert-CpaUsageLogLineToRecord -Line '[2026-03-04 12:26:34] [--------] [info ] [gin_logger.go:93] 200 |          69ms |       127.0.0.1 | POST    "/v1/chat/completions"'
Assert-True ($null -ne $recordOk) '业务请求日志应可被解析'
Assert-Equal $recordOk.Day '2026-03-04' '应提取日期'
Assert-Equal $recordOk.Hour '12' '应提取小时'
Assert-Equal $recordOk.Path '/v1/chat/completions' '应提取请求路径'
Assert-True (-not $recordOk.Failed) 'HTTP 200 应视为成功'

$recordFail = Convert-CpaUsageLogLineToRecord -Line '[2026-03-04 12:27:01] [--------] [info ] [gin_logger.go:93] 500 |          12ms |       127.0.0.1 | POST    "/v1/responses"'
Assert-True ($null -ne $recordFail) '失败请求也应被解析'
Assert-True $recordFail.Failed 'HTTP 500 应视为失败'

$recordIgnore = Convert-CpaUsageLogLineToRecord -Line '[2026-03-04 12:27:02] [--------] [info ] [gin_logger.go:93] 200 |          12ms |       127.0.0.1 | GET     "/v0/management/usage/export"'
Assert-True ($null -eq $recordIgnore) '管理接口日志不应被当作业务请求恢复'

Write-Host "[TEST] New-CpaUsageRecoveryExportFromLogLines"
$existingExport = @{
  version = 1
  usage = @{
    total_requests = 3
    success_count = 2
    failure_count = 1
    total_tokens = 99
    apis = @{}
    requests_by_day = @{ '2026-03-06' = 3 }
    requests_by_hour = @{ '11' = 3 }
    tokens_by_day = @{ '2026-03-06' = 99 }
    tokens_by_hour = @{ '11' = 99 }
  }
}
$recovery = New-CpaUsageRecoveryExportFromLogLines -BaseExport $existingExport -LogLines @(
  '[2026-03-05 08:00:00] [--------] [info ] [gin_logger.go:93] 200 |          20ms |       127.0.0.1 | POST    "/v1/chat/completions"',
  '[2026-03-05 08:15:00] [--------] [info ] [gin_logger.go:93] 500 |          20ms |       127.0.0.1 | POST    "/v1/responses"',
  '[2026-03-06 09:00:00] [--------] [info ] [gin_logger.go:93] 200 |          20ms |       127.0.0.1 | POST    "/v1/chat/completions"'
)
Assert-True ($null -ne $recovery) '存在缺失日期日志时应生成恢复导出'
Assert-Equal $recovery.usage.total_requests 2 '仅应恢复缺失日期的请求'
Assert-Equal $recovery.usage.success_count 1 '应统计恢复请求中的成功数'
Assert-Equal $recovery.usage.failure_count 1 '应统计恢复请求中的失败数'
Assert-Equal $recovery.usage.requests_by_day.'2026-03-05' 2 '应生成缺失日期的天统计'
Assert-Equal $recovery.usage.requests_by_hour.'08' 2 '应生成缺失日期的小时统计'
Assert-Equal $recovery.usage.apis.'recovered-log'.total_requests 2 '应写入恢复专用 API 桶'
Assert-Equal $recovery.usage.apis.'recovered-log'.models.'recovered-from-main-log'.details.Count 2 '应生成可导入的 details 列表'
Write-Host "[TEST] New-CpaUsageDeltaExportSinceTimestamp"
$deltaSource = @{
  version = 1
  usage = @{
    total_requests = 3
    success_count = 2
    failure_count = 1
    total_tokens = 33
    apis = @{
      codex = @{
        total_requests = 3
        total_tokens = 33
        models = @{
          'gpt-5.3-codex' = @{
            total_requests = 3
            total_tokens = 33
            details = @(
              @{
                timestamp = '2026-03-06T10:00:00+08:00'
                source = 'source-a'
                auth_index = 'idx-a'
                tokens = @{ input_tokens = 1; output_tokens = 2; reasoning_tokens = 0; cached_tokens = 0; total_tokens = 3 }
                failed = $false
              },
              @{
                timestamp = '2026-03-06T10:05:00+08:00'
                source = 'source-a'
                auth_index = 'idx-a'
                tokens = @{ input_tokens = 4; output_tokens = 6; reasoning_tokens = 0; cached_tokens = 0; total_tokens = 10 }
                failed = $true
              },
              @{
                timestamp = '2026-03-06T10:11:00+08:00'
                source = 'source-b'
                auth_index = 'idx-b'
                tokens = @{ input_tokens = 8; output_tokens = 12; reasoning_tokens = 0; cached_tokens = 0; total_tokens = 20 }
                failed = $false
              }
            )
          }
        }
      }
    }
    requests_by_day = @{ '2026-03-06' = 3 }
    requests_by_hour = @{ '10' = 3 }
    tokens_by_day = @{ '2026-03-06' = 33 }
    tokens_by_hour = @{ '10' = 33 }
  }
}
$deltaExport = New-CpaUsageDeltaExportSinceTimestamp -Export $deltaSource -Since ([datetimeoffset]'2026-03-06T10:09:59+08:00')
Assert-True ($null -ne $deltaExport) '存在新明细时应生成增量归档'
Assert-Equal $deltaExport.usage.total_requests 1 '应仅保留时间阈值之后的请求'
Assert-Equal $deltaExport.usage.success_count 1 '增量归档应保留成功数'
Assert-Equal $deltaExport.usage.failure_count 0 '增量归档应保留失败数'
Assert-Equal $deltaExport.usage.total_tokens 20 '增量归档应保留 token 总数'
Assert-Equal $deltaExport.usage.apis.codex.models.'gpt-5.3-codex'.details.Count 1 '增量归档应仅保留新 details'
Assert-Equal $deltaExport.usage.requests_by_hour.'10' 1 '增量归档应生成对应小时统计'
Write-Host "[TEST] Get-CpaUsageExportSummary"
$summarySample = @{
  version = 1
  usage = @{
    total_requests = 200
    total_tokens = 9000
    requests_by_day = @{
      '2026-03-01' = 120
      '2026-03-02' = 80
    }
    apis = @{
      codex = @{
        models = @{
          'gpt-5.3-codex' = @{
            details = @(
              @{
                timestamp = '2026-03-01T10:00:00+08:00'
                failed = $false
              },
              @{
                timestamp = '2026-03-01T10:01:00+08:00'
                failed = $true
              }
            )
          }
        }
      }
    }
  }
}
$summary = Get-CpaUsageExportSummary -Export $summarySample
Assert-True $summary.Valid '应能提取 usage 摘要'
Assert-Equal $summary.TotalRequests 200 '应提取 total_requests'
Assert-Equal $summary.TotalTokens 9000 '应提取 total_tokens'
Assert-Equal $summary.DayCount 2 '应提取 day_count'
Assert-Equal $summary.DayMin '2026-03-01' '应提取最早日期'
Assert-Equal $summary.DayMax '2026-03-02' '应提取最晚日期'
Assert-Equal $summary.DetailsCount 2 '应统计 details 条数'

Write-Host "[TEST] Test-CpaUsageExportRegression"
$previousSummary = @{
  Valid = $true
  TotalRequests = 1000
  TotalTokens = 100000
  DetailsCount = 1000
  DayCount = 10
  DayMin = '2026-02-20'
  DayMax = '2026-03-01'
}
$currentHealthySummary = @{
  Valid = $true
  TotalRequests = 1020
  TotalTokens = 101000
  DetailsCount = 1010
  DayCount = 10
  DayMin = '2026-02-20'
  DayMax = '2026-03-01'
}
$healthyDecision = Test-CpaUsageExportRegression -PreviousSummary $previousSummary -CurrentSummary $currentHealthySummary
Assert-True (-not $healthyDecision.IsRegression) '正常增长时不应判定为回退'

$currentRegressedSummary = @{
  Valid = $true
  TotalRequests = 120
  TotalTokens = 1200
  DetailsCount = 80
  DayCount = 2
  DayMin = '2026-03-01'
  DayMax = '2026-03-01'
}
$regressedDecision = Test-CpaUsageExportRegression -PreviousSummary $previousSummary -CurrentSummary $currentRegressedSummary
Assert-True $regressedDecision.IsRegression '总量骤降时应判定为回退'
Assert-True ($regressedDecision.Reasons.Count -gt 0) '回退判定应附带原因'

$currentDayRollbackSummary = @{
  Valid = $true
  TotalRequests = 995
  TotalTokens = 99950
  DetailsCount = 998
  DayCount = 10
  DayMin = '2026-02-20'
  DayMax = '2026-02-28'
}
$dayRollbackDecision = Test-CpaUsageExportRegression -PreviousSummary $previousSummary -CurrentSummary $currentDayRollbackSummary
Assert-True $dayRollbackDecision.IsRegression '日期上界回退时应判定为回退'

Write-Host "[TEST] Compare-CpaVersion"
Assert-Equal (Compare-CpaVersion -LeftVersion 'v6.8.47' -RightVersion 'v6.8.47') 0 '相同版本应比较为 0'
Assert-Equal (Compare-CpaVersion -LeftVersion 'v6.8.48' -RightVersion 'v6.8.47') 1 '较新的版本应比较为 1'
Assert-Equal (Compare-CpaVersion -LeftVersion '6.8.46' -RightVersion 'v6.8.47') -1 '较旧的版本应比较为 -1'

Write-Host "[TEST] Convert-CpaGitHubChecksumsTextToMap"
$checksumMap = Convert-CpaGitHubChecksumsTextToMap -ChecksumsText @"
41e3d6773df6ef473efff7ef4422e3cf10bf580058f0335d52ac1fc92d149368  CLIProxyAPI_6.8.47_windows_amd64.zip
82ea1678e1bc0ca7ab02da6624508882f615af02f3d6d697d16b3f04b8cbda96  CLIProxyAPI_6.8.47_windows_arm64.zip
"@
Assert-Equal $checksumMap['CLIProxyAPI_6.8.47_windows_amd64.zip'] '41e3d6773df6ef473efff7ef4422e3cf10bf580058f0335d52ac1fc92d149368' '应能解析 windows_amd64 的 SHA256'
Assert-Equal $checksumMap['CLIProxyAPI_6.8.47_windows_arm64.zip'] '82ea1678e1bc0ca7ab02da6624508882f615af02f3d6d697d16b3f04b8cbda96' '应能解析 windows_arm64 的 SHA256'

Write-Host "[TEST] Select-CpaGitHubReleaseAsset"
$releaseAssets = @(
  @{ name = 'checksums.txt'; browser_download_url = 'https://example.invalid/checksums.txt' },
  @{ name = 'CLIProxyAPI_6.8.47_windows_amd64.zip'; browser_download_url = 'https://example.invalid/windows_amd64.zip' },
  @{ name = 'CLIProxyAPI_6.8.47_windows_arm64.zip'; browser_download_url = 'https://example.invalid/windows_arm64.zip' }
)
$selectedX64Asset = Select-CpaGitHubReleaseAsset -Assets $releaseAssets -OSArchitecture 'X64'
Assert-Equal $selectedX64Asset.Asset.name 'CLIProxyAPI_6.8.47_windows_amd64.zip' 'X64 应选择 windows_amd64 资产'
Assert-Equal $selectedX64Asset.Checksums.name 'checksums.txt' '应同时返回 checksums 资产'

$selectedArm64Asset = Select-CpaGitHubReleaseAsset -Assets $releaseAssets -OSArchitecture 'Arm64'
Assert-Equal $selectedArm64Asset.Asset.name 'CLIProxyAPI_6.8.47_windows_arm64.zip' 'Arm64 应选择 windows_arm64 资产'

Write-Host "[TEST] Get-CpaAutoUpdatePlan"
$readyUpdatePlan = Get-CpaAutoUpdatePlan `
  -CurrentVersion 'v6.8.46' `
  -ServiceLatestVersion 'v6.8.47' `
  -GitHubTagName 'v6.8.47' `
  -ReleaseDraft:$false `
  -ReleasePreRelease:$false `
  -ReleaseAssets $releaseAssets `
  -OSArchitecture 'X64' `
  -CanUseManagementApi
Assert-True $readyUpdatePlan.ShouldStage '当前版本落后且双来源一致时应允许进入预下载阶段'
Assert-Equal $readyUpdatePlan.TargetVersion 'v6.8.47' '应返回目标版本号'
Assert-Equal $readyUpdatePlan.AssetName 'CLIProxyAPI_6.8.47_windows_amd64.zip' '应返回待下载的目标资产名'

$mismatchUpdatePlan = Get-CpaAutoUpdatePlan `
  -CurrentVersion 'v6.8.46' `
  -ServiceLatestVersion 'v6.8.47' `
  -GitHubTagName 'v6.8.48' `
  -ReleaseDraft:$false `
  -ReleasePreRelease:$false `
  -ReleaseAssets $releaseAssets `
  -OSArchitecture 'X64' `
  -CanUseManagementApi
Assert-True (-not $mismatchUpdatePlan.ShouldStage) '管理接口与 GitHub 最新版本不一致时不应自动更新'
Assert-Equal $mismatchUpdatePlan.ReasonCode 'version-source-mismatch' '版本来源不一致时应给出明确原因'

$noManagementUpdatePlan = Get-CpaAutoUpdatePlan `
  -CurrentVersion 'v6.8.46' `
  -ServiceLatestVersion 'v6.8.47' `
  -GitHubTagName 'v6.8.47' `
  -ReleaseDraft:$false `
  -ReleasePreRelease:$false `
  -ReleaseAssets $releaseAssets `
  -OSArchitecture 'X64'
Assert-True (-not $noManagementUpdatePlan.ShouldStage) '缺少管理 API 能力时不应自动更新'
Assert-Equal $noManagementUpdatePlan.ReasonCode 'management-api-unavailable' '缺少管理 API 能力时应明确拦截原因'

Write-Host "[TEST] Get-CpaAutoUpdateExecutionMode"
$defaultAutoUpdateExecutionMode = Get-CpaAutoUpdateExecutionMode -IsLocalBaseUrl
Assert-True $defaultAutoUpdateExecutionMode.ShouldCheck '本机默认模式应允许自动更新检查'
Assert-True $defaultAutoUpdateExecutionMode.AutoUpdateEnabled '本机默认模式应启用周期检查'
Assert-True (-not $defaultAutoUpdateExecutionMode.TriggerImmediate) '默认模式不应强制立即检查'
Assert-True $defaultAutoUpdateExecutionMode.AllowStage '默认模式应允许进入预下载阶段'
Assert-True $defaultAutoUpdateExecutionMode.AllowCutover '默认模式应允许完成切换'
Assert-Equal $defaultAutoUpdateExecutionMode.ReasonCode 'ready' '默认模式应给出 ready 原因'

$manualDryRunExecutionMode = Get-CpaAutoUpdateExecutionMode -IsLocalBaseUrl -DisableAutoUpdate -Once -CheckNow -DryRun
Assert-True $manualDryRunExecutionMode.ShouldCheck '手动触发应允许在禁用自动更新和 Once 模式下单次检查'
Assert-True (-not $manualDryRunExecutionMode.AutoUpdateEnabled) '手动触发不应把周期检查重新打开'
Assert-True $manualDryRunExecutionMode.TriggerImmediate '手动触发应要求立即检查'
Assert-True (-not $manualDryRunExecutionMode.AllowStage) 'dry-run 模式不应进入预下载阶段'
Assert-True (-not $manualDryRunExecutionMode.AllowCutover) 'dry-run 模式不应执行切换'
Assert-Equal $manualDryRunExecutionMode.ReasonCode 'dry-run' 'dry-run 模式应给出明确原因'

$remoteAutoUpdateExecutionMode = Get-CpaAutoUpdateExecutionMode -CheckNow
Assert-True (-not $remoteAutoUpdateExecutionMode.ShouldCheck) '远程 BaseUrl 场景不应执行本机自动更新检查'
Assert-Equal $remoteAutoUpdateExecutionMode.ReasonCode 'remote-base-url' '远程 BaseUrl 时应给出明确原因'

Write-Host "[TEST] Get-CpaAutoUpdateCleanupPlan"
$cleanupRecord = @{
  Status = 'pending-cleanup'
  NewVersion = 'v6.8.47'
  DeleteAfter = '2026-03-09T08:00:00+08:00'
}
$cleanupNotDue = Get-CpaAutoUpdateCleanupPlan -CleanupRecord $cleanupRecord -CurrentVersion 'v6.8.47' -CurrentVersionHealthy -Now ([datetimeoffset]'2026-03-09T07:59:59+08:00')
Assert-True (-not $cleanupNotDue.ShouldDelete) '未到 24 小时前不应删除旧版与临时文件'

$cleanupVersionMismatch = Get-CpaAutoUpdateCleanupPlan -CleanupRecord $cleanupRecord -CurrentVersion 'v6.8.48' -CurrentVersionHealthy -Now ([datetimeoffset]'2026-03-09T09:00:00+08:00')
Assert-True (-not $cleanupVersionMismatch.ShouldDelete) '当前运行版本变化时不应误删待回滚文件'
Assert-Equal $cleanupVersionMismatch.ReasonCode 'current-version-mismatch' '版本变化时应明确阻止删除原因'

$cleanupReady = Get-CpaAutoUpdateCleanupPlan -CleanupRecord $cleanupRecord -CurrentVersion 'v6.8.47' -CurrentVersionHealthy -Now ([datetimeoffset]'2026-03-09T09:00:00+08:00')
Assert-True $cleanupReady.ShouldDelete '新版健康且已超过 24 小时时应删除旧版与临时文件'

Write-Host "[TEST] Get-CpaAutoUpdateRecoveryPlan"
$restoreRollbackPlan = Get-CpaAutoUpdateRecoveryPlan -UpdateState @{ Phase = 'cutover'; TargetVersion = 'v6.8.47'; PreviousVersion = 'v6.8.46' } -MainExeExists:$false -RollbackExeExists
Assert-Equal $restoreRollbackPlan.Action 'restore-rollback' '切换中断且主程序丢失时应优先恢复 rollback'

$postVerifyPlan = Get-CpaAutoUpdateRecoveryPlan -UpdateState @{ Phase = 'cutover'; TargetVersion = 'v6.8.47'; PreviousVersion = 'v6.8.46' } -MainExeExists -RollbackExeExists
Assert-Equal $postVerifyPlan.Action 'post-ready-verify' '切换后脚本重启时应要求在服务就绪后做版本核验'

$clearStatePlan = Get-CpaAutoUpdateRecoveryPlan -UpdateState @{ Phase = 'cutover'; TargetVersion = 'v6.8.47'; PreviousVersion = 'v6.8.46' } -MainExeExists
Assert-Equal $clearStatePlan.Action 'clear-state' '切换已完成且 rollback 不存在时应清理遗留状态文件'
Assert-Equal $clearStatePlan.ReasonCode 'cutover-already-promoted' '切换已完成时应给出明确的状态清理原因'

$warnRecoveryPlan = Get-CpaAutoUpdateRecoveryPlan -UpdateState @{ Phase = 'cutover'; TargetVersion = 'v6.8.47'; PreviousVersion = 'v6.8.46' }
Assert-Equal $warnRecoveryPlan.Action 'warn' '主程序和 rollback 都缺失时应保留告警供人工排查'
Assert-Equal $warnRecoveryPlan.ReasonCode 'cutover-artifacts-missing' '恢复文件缺失时应给出明确原因'
Write-Host "[OK] All tests passed."
