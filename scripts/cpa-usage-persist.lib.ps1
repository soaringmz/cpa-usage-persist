Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Normalize-CpaBaseUrl {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl
  )

  $value = $BaseUrl
  if ($null -eq $value) { $value = '' }
  $value = $value.Trim()
  if ($value -eq '') {
    return ''
  }

  # 兼容用户把管理端路径也粘进来的情况：去掉末尾 /v0/management
  $value = $value -replace '/?v0/management/?$', ''
  $value = $value -replace '/+$', ''

  if ($value -notmatch '^https?://') {
    $value = "http://$value"
  }

  return $value
}

function Get-CpaObjectMemberValue {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Object,
    [Parameter(Mandatory = $true)]
    [string] $Name,
    $Default = $null
  )

  if ($null -eq $Object) {
    return $Default
  }

  if ($Object -is [System.Collections.IDictionary]) {
    if ($Object.Contains($Name)) {
      return $Object[$Name]
    }

    foreach ($key in $Object.Keys) {
      if ([string]::Equals([string]$key, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Object[$key]
      }
    }

    return $Default
  }

  $directProperty = $Object.PSObject.Properties[$Name]
  if ($null -ne $directProperty) {
    return $directProperty.Value
  }

  foreach ($property in $Object.PSObject.Properties) {
    if ([string]::Equals([string]$property.Name, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
      return $property.Value
    }
  }

  return $Default
}

function Get-CpaVersionSegments {
  [CmdletBinding()]
  param(
    [string] $Version
  )

  $value = if ($null -eq $Version) { '' } else { $Version.Trim() }
  if ([string]::IsNullOrWhiteSpace($value)) {
    return @()
  }

  $matches = [regex]::Matches($value, '\d+')
  if ($null -eq $matches -or $matches.Count -eq 0) {
    return @()
  }

  $segments = @()
  foreach ($match in $matches) {
    try {
      $segments += [int64]$match.Value
    }
    catch {
      $segments += 0L
    }
  }

  return $segments
}

function Normalize-CpaVersion {
  [CmdletBinding()]
  param(
    [string] $Version
  )

  $value = if ($null -eq $Version) { '' } else { $Version.Trim() }
  if ([string]::IsNullOrWhiteSpace($value)) {
    return ''
  }

  $segments = @(Get-CpaVersionSegments -Version $value)
  if ($segments.Count -gt 0) {
    return ('v{0}' -f ($segments -join '.'))
  }

  if ($value.StartsWith('v', [System.StringComparison]::OrdinalIgnoreCase)) {
    return ('v{0}' -f $value.Substring(1))
  }

  return ('v{0}' -f $value)
}

function Compare-CpaVersion {
  [CmdletBinding()]
  param(
    [string] $LeftVersion,
    [string] $RightVersion
  )

  $leftSegments = @(Get-CpaVersionSegments -Version $LeftVersion)
  $rightSegments = @(Get-CpaVersionSegments -Version $RightVersion)
  if ($leftSegments.Count -gt 0 -and $rightSegments.Count -gt 0) {
    $maxCount = [Math]::Max($leftSegments.Count, $rightSegments.Count)
    for ($index = 0; $index -lt $maxCount; $index++) {
      $leftValue = if ($index -lt $leftSegments.Count) { [int64]$leftSegments[$index] } else { 0L }
      $rightValue = if ($index -lt $rightSegments.Count) { [int64]$rightSegments[$index] } else { 0L }
      if ($leftValue -gt $rightValue) { return 1 }
      if ($leftValue -lt $rightValue) { return -1 }
    }
    return 0
  }

  $leftNormalized = Normalize-CpaVersion -Version $LeftVersion
  $rightNormalized = Normalize-CpaVersion -Version $RightVersion
  $comparison = [string]::Compare($leftNormalized, $rightNormalized, [System.StringComparison]::OrdinalIgnoreCase)
  if ($comparison -gt 0) { return 1 }
  if ($comparison -lt 0) { return -1 }
  return 0
}

function Convert-CpaGitHubChecksumsTextToMap {
  [CmdletBinding()]
  param(
    [string] $ChecksumsText
  )

  $map = @{}
  $value = if ($null -eq $ChecksumsText) { '' } else { $ChecksumsText }
  foreach ($line in ($value -split "(`r`n|`n|`r)")) {
    $trimmed = if ($null -eq $line) { '' } else { $line.Trim() }
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
      continue
    }

    if ($trimmed -match '^(?<sha>[0-9a-fA-F]{64})\s+\*?(?<name>[^\s].+?)\s*$') {
      $map[$matches['name']] = $matches['sha'].ToLowerInvariant()
    }
  }

  return $map
}

function Select-CpaGitHubReleaseAsset {
  [CmdletBinding()]
  param(
    $Assets,
    [string] $OSArchitecture
  )

  $result = @{
    Asset = $null
    Checksums = $null
    ReasonCode = ''
    AssetSuffix = ''
  }

  $normalizedArchitecture = if ($null -eq $OSArchitecture) { '' } else { $OSArchitecture.Trim().ToUpperInvariant() }
  switch ($normalizedArchitecture) {
    'X64' { $result['AssetSuffix'] = 'windows_amd64.zip' }
    'AMD64' { $result['AssetSuffix'] = 'windows_amd64.zip' }
    'ARM64' { $result['AssetSuffix'] = 'windows_arm64.zip' }
    'AARCH64' { $result['AssetSuffix'] = 'windows_arm64.zip' }
    default {
      $result['ReasonCode'] = 'unsupported-architecture'
      return $result
    }
  }

  foreach ($asset in @($Assets)) {
    if ($null -eq $asset) { continue }

    $assetName = [string](Get-CpaObjectMemberValue -Object $asset -Name 'name' -Default '')
    if ([string]::IsNullOrWhiteSpace($assetName)) { continue }

    if ($assetName -ieq 'checksums.txt') {
      $result['Checksums'] = $asset
      continue
    }

    if ($assetName.EndsWith([string]$result.AssetSuffix, [System.StringComparison]::OrdinalIgnoreCase)) {
      $result['Asset'] = $asset
    }
  }

  if ($null -eq $result.Asset) {
    $result['ReasonCode'] = 'release-asset-missing'
    return $result
  }

  if ($null -eq $result.Checksums) {
    $result['ReasonCode'] = 'checksums-asset-missing'
    return $result
  }

  return $result
}

function Get-CpaAutoUpdatePlan {
  [CmdletBinding()]
  param(
    [string] $CurrentVersion,
    [string] $ServiceLatestVersion,
    [string] $GitHubTagName,
    [switch] $ReleaseDraft,
    [switch] $ReleasePreRelease,
    $ReleaseAssets,
    [string] $OSArchitecture,
    [switch] $CanUseManagementApi
  )

  $result = @{
    ShouldStage = $false
    ReasonCode = ''
    CurrentVersion = (Normalize-CpaVersion -Version $CurrentVersion)
    ServiceLatestVersion = (Normalize-CpaVersion -Version $ServiceLatestVersion)
    GitHubTagName = (Normalize-CpaVersion -Version $GitHubTagName)
    TargetVersion = ''
    AssetName = ''
    AssetUrl = ''
    ChecksumsName = ''
    ChecksumsUrl = ''
  }

  if (-not $CanUseManagementApi) {
    $result['ReasonCode'] = 'management-api-unavailable'
    return $result
  }

  if ([string]::IsNullOrWhiteSpace([string]$result.CurrentVersion)) {
    $result['ReasonCode'] = 'current-version-unavailable'
    return $result
  }

  if ([string]::IsNullOrWhiteSpace([string]$result.ServiceLatestVersion)) {
    $result['ReasonCode'] = 'service-latest-unavailable'
    return $result
  }

  if ([string]::IsNullOrWhiteSpace([string]$result.GitHubTagName)) {
    $result['ReasonCode'] = 'github-release-unavailable'
    return $result
  }

  if (-not [string]::Equals([string]$result.ServiceLatestVersion, [string]$result.GitHubTagName, [System.StringComparison]::OrdinalIgnoreCase)) {
    $result['ReasonCode'] = 'version-source-mismatch'
    return $result
  }

  if ($ReleaseDraft -or $ReleasePreRelease) {
    $result['ReasonCode'] = 'unstable-release'
    return $result
  }

  if ((Compare-CpaVersion -LeftVersion ([string]$result.CurrentVersion) -RightVersion ([string]$result.ServiceLatestVersion)) -ge 0) {
    $result['ReasonCode'] = 'already-latest'
    return $result
  }

  $assetSelection = Select-CpaGitHubReleaseAsset -Assets $ReleaseAssets -OSArchitecture $OSArchitecture
  if ($null -eq $assetSelection.Asset) {
    $result['ReasonCode'] = if (-not [string]::IsNullOrWhiteSpace([string]$assetSelection.ReasonCode)) { [string]$assetSelection.ReasonCode } else { 'release-asset-missing' }
    return $result
  }

  if ($null -eq $assetSelection.Checksums) {
    $result['ReasonCode'] = if (-not [string]::IsNullOrWhiteSpace([string]$assetSelection.ReasonCode)) { [string]$assetSelection.ReasonCode } else { 'checksums-asset-missing' }
    return $result
  }

  $result['ShouldStage'] = $true
  $result['TargetVersion'] = [string]$result.ServiceLatestVersion
  $result['AssetName'] = [string](Get-CpaObjectMemberValue -Object $assetSelection.Asset -Name 'name' -Default '')
  $result['AssetUrl'] = [string](Get-CpaObjectMemberValue -Object $assetSelection.Asset -Name 'browser_download_url' -Default '')
  $result['ChecksumsName'] = [string](Get-CpaObjectMemberValue -Object $assetSelection.Checksums -Name 'name' -Default '')
  $result['ChecksumsUrl'] = [string](Get-CpaObjectMemberValue -Object $assetSelection.Checksums -Name 'browser_download_url' -Default '')
  return $result
}

function Get-CpaAutoUpdateExecutionMode {
  [CmdletBinding()]
  param(
    [switch] $IsLocalBaseUrl,
    [switch] $DisableAutoUpdate,
    [switch] $Once,
    [switch] $CheckNow,
    [switch] $DryRun
  )

  $result = @{
    ShouldCheck = $false
    AutoUpdateEnabled = $false
    TriggerImmediate = $false
    AllowStage = $false
    AllowCutover = $false
    DryRun = [bool]$DryRun
    ReasonCode = ''
  }

  if (-not $IsLocalBaseUrl) {
    $result['ReasonCode'] = 'remote-base-url'
    return $result
  }

  $result['AutoUpdateEnabled'] = ((-not $DisableAutoUpdate) -and (-not $Once))
  $result['TriggerImmediate'] = [bool]$CheckNow
  $result['ShouldCheck'] = ([bool]$result.AutoUpdateEnabled -or [bool]$result.TriggerImmediate)

  if (-not $result.ShouldCheck) {
    if ($DisableAutoUpdate) {
      $result['ReasonCode'] = 'disabled'
    }
    elseif ($Once) {
      $result['ReasonCode'] = 'once-mode'
    }
    else {
      $result['ReasonCode'] = 'not-requested'
    }
    return $result
  }

  if ($DryRun) {
    $result['ReasonCode'] = 'dry-run'
    return $result
  }

  $result['AllowStage'] = $true
  $result['AllowCutover'] = $true
  $result['ReasonCode'] = 'ready'
  return $result
}

function Get-CpaAutoUpdateCleanupPlan {
  [CmdletBinding()]
  param(
    $CleanupRecord,
    [string] $CurrentVersion,
    [switch] $CurrentVersionHealthy,
    [datetimeoffset] $Now = ([datetimeoffset](Get-Date))
  )

  $result = @{
    ShouldDelete = $false
    ReasonCode = ''
    TargetVersion = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $CleanupRecord -Name 'NewVersion' -Default ''))
  }

  if ($null -eq $CleanupRecord) {
    $result['ReasonCode'] = 'cleanup-record-missing'
    return $result
  }

  $status = [string](Get-CpaObjectMemberValue -Object $CleanupRecord -Name 'Status' -Default '')
  if (-not [string]::Equals($status, 'pending-cleanup', [System.StringComparison]::OrdinalIgnoreCase)) {
    $result['ReasonCode'] = 'cleanup-status-mismatch'
    return $result
  }

  $deleteAfterText = [string](Get-CpaObjectMemberValue -Object $CleanupRecord -Name 'DeleteAfter' -Default '')
  if ([string]::IsNullOrWhiteSpace($deleteAfterText)) {
    $result['ReasonCode'] = 'cleanup-delete-after-missing'
    return $result
  }

  try {
    $deleteAfter = [datetimeoffset]$deleteAfterText
  }
  catch {
    $result['ReasonCode'] = 'cleanup-delete-after-invalid'
    return $result
  }

  if ($Now -lt $deleteAfter) {
    $result['ReasonCode'] = 'cleanup-not-due'
    return $result
  }

  if (-not $CurrentVersionHealthy) {
    $result['ReasonCode'] = 'current-version-unhealthy'
    return $result
  }

  $normalizedCurrentVersion = Normalize-CpaVersion -Version $CurrentVersion
  if (-not [string]::Equals($normalizedCurrentVersion, [string]$result.TargetVersion, [System.StringComparison]::OrdinalIgnoreCase)) {
    $result['ReasonCode'] = 'current-version-mismatch'
    return $result
  }

  $result['ShouldDelete'] = $true
  return $result
}

function Get-CpaAutoUpdateRecoveryPlan {
  [CmdletBinding()]
  param(
    $UpdateState,
    [switch] $MainExeExists,
    [switch] $RollbackExeExists
  )

  $result = @{
    Action = 'none'
    ReasonCode = ''
    TargetVersion = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $UpdateState -Name 'TargetVersion' -Default ''))
    PreviousVersion = Normalize-CpaVersion -Version ([string](Get-CpaObjectMemberValue -Object $UpdateState -Name 'PreviousVersion' -Default ''))
  }

  if ($null -eq $UpdateState) {
    $result['ReasonCode'] = 'update-state-missing'
    return $result
  }

  $phase = [string](Get-CpaObjectMemberValue -Object $UpdateState -Name 'Phase' -Default '')
  if (-not [string]::Equals($phase, 'cutover', [System.StringComparison]::OrdinalIgnoreCase)) {
    $result['ReasonCode'] = 'no-cutover-recovery-needed'
    return $result
  }

  if ((-not $MainExeExists) -and $RollbackExeExists) {
    $result['Action'] = 'restore-rollback'
    return $result
  }

  if ($MainExeExists -and $RollbackExeExists) {
    $result['Action'] = 'post-ready-verify'
    return $result
  }

  if ($MainExeExists -and (-not $RollbackExeExists)) {
    $result['Action'] = 'clear-state'
    $result['ReasonCode'] = 'cutover-already-promoted'
    return $result
  }

  $result['Action'] = 'warn'
  $result['ReasonCode'] = 'cutover-artifacts-missing'
  return $result
}
function Get-CpaManagementKeyFromConfigYamlContent {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $YamlText
  )

  $lines = $YamlText -split "(`r`n|`n|`r)"
  $inRemote = $false
  $remoteIndent = 0

  foreach ($line in $lines) {
    if (-not $inRemote) {
      if ($line -match '^(\s*)remote-management\s*:\s*(?:#.*)?$') {
        $inRemote = $true
        $remoteIndent = $matches[1].Length
        continue
      }
      continue
    }

    if ($line -match '^\s*$') {
      continue
    }

    if ($line -match '^(\s*)\S') {
      $indent = $matches[1].Length
      if ($indent -le $remoteIndent) {
        $inRemote = $false
        continue
      }
    }

    $candidateKeys = @(
      'secret-key',
      'secret_key',
      'secretKey',
      'management-key',
      'management_key',
      'managementKey',
      'key'
    )

    foreach ($keyName in $candidateKeys) {
      $pattern = '^\s*' + [Regex]::Escape($keyName) + '\s*:\s*(.*?)\s*(?:#.*)?$'
      if ($line -match $pattern) {
        $raw = $matches[1]
        if ($null -eq $raw) { $raw = '' }
        $raw = $raw.Trim()
      if ($raw -eq '') {
        return ''
      }

      if (($raw.StartsWith('"') -and $raw.EndsWith('"')) -or ($raw.StartsWith("'") -and $raw.EndsWith("'"))) {
        return $raw.Substring(1, $raw.Length - 2)
      }

      return $raw
    }
    }
  }

  return ''
}

function Test-CpaBcryptHash {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Value
  )

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return $false
  }

  $v = $Value.Trim()

  # bcrypt: $2a$10$<53 chars>
  # - prefix: $2a$ / $2b$ / $2x$ / $2y$
  # - cost: 2 digits
  # - payload: 53 chars of bcrypt base64 alphabet (./0-9A-Za-z)
  return ($v -match '^\$2[abxy]\$\d{2}\$[./0-9A-Za-z]{53}$')
}

function Read-CpaManagementKeyFromFile {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $FilePath
  )

  if ([string]::IsNullOrWhiteSpace($FilePath)) {
    return ''
  }

  if (-not (Test-Path -Path $FilePath)) {
    return ''
  }

  $raw = Get-Content -Path $FilePath -Raw -Encoding UTF8
  if ($null -eq $raw) { $raw = '' }
  $raw = $raw.Trim()
  if ($raw -eq '') {
    return ''
  }

  # 仅取第一条非空行，避免把换行/注释误带进 Header。
  $lines = @($raw -split "(`r`n|`n|`r)" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  if ($lines.Count -eq 0) {
    return ''
  }

  $value = [string]$lines[0]
  $value = $value.Trim()

  # 兼容：enc::dpapi::<ConvertFrom-SecureString 输出>
  $dpapiPrefix = 'enc::dpapi::'
  if ($value.StartsWith($dpapiPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    $cipherText = $value.Substring($dpapiPrefix.Length).Trim()
    if ($cipherText -eq '') {
      return ''
    }

    try {
      $secure = ConvertTo-SecureString $cipherText
      $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
      try {
        $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        if ($null -eq $plain) { $plain = '' }
        return $plain.Trim()
      }
      finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
      }
    }
    catch {
      throw "管理密钥文件解密失败（enc::dpapi::）：$($_.Exception.Message)"
    }
  }

  return $value
}

function Write-CpaManagementKeyFile {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $FilePath,
    [Parameter(Mandatory = $true)]
    [string] $ManagementKey,
    [switch] $ProtectWithDpapi = $true
  )

  $pathValue = if ($null -eq $FilePath) { '' } else { $FilePath.Trim() }
  if ([string]::IsNullOrWhiteSpace($pathValue)) {
    throw '管理密钥文件路径不能为空。'
  }

  $keyValue = if ($null -eq $ManagementKey) { '' } else { $ManagementKey.Trim() }
  if ([string]::IsNullOrWhiteSpace($keyValue)) {
    throw '管理密钥不能为空。'
  }

  $parentDir = Split-Path -Parent $pathValue
  if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not (Test-Path -Path $parentDir)) {
    New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
  }

  $contentToWrite = $keyValue
  if ($ProtectWithDpapi) {
    $secure = ConvertTo-SecureString $keyValue -AsPlainText -Force
    $cipher = $secure | ConvertFrom-SecureString
    $contentToWrite = ('enc::dpapi::{0}' -f $cipher)
  }

  Set-Content -Path $pathValue -Value $contentToWrite -Encoding UTF8
}

function Get-CpaManagementKeyResolutionResult {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string] $ConfigSecretKey,
    [string] $OverrideKey = '',
    [string] $EnvKey = '',
    [string] $FileKey = '',
    [switch] $AllowPromptWhenConfigIsBcrypt,
    [switch] $AllowPromptWhenConfigIsMissing,
    [scriptblock] $PromptForKey,
    [string] $PersistFilePath = '',
    [switch] $PersistPromptedKeyAsDpapi,
    [scriptblock] $PersistPromptedKey
  )

  if (-not [string]::IsNullOrWhiteSpace($OverrideKey)) {
    return @{
      Key = $OverrideKey.Trim()
      Source = 'override'
      Prompted = $false
      Persisted = $false
      PersistPath = ''
      PromptReason = ''
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($EnvKey)) {
    return @{
      Key = $EnvKey.Trim()
      Source = 'env'
      Prompted = $false
      Persisted = $false
      PersistPath = ''
      PromptReason = ''
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($FileKey)) {
    return @{
      Key = $FileKey.Trim()
      Source = 'file'
      Prompted = $false
      Persisted = $false
      PersistPath = ''
      PromptReason = ''
    }
  }

  $configKey = $ConfigSecretKey
  if ($null -eq $configKey) { $configKey = '' }
  $configKey = $configKey.Trim()

  $promptReason = ''
  if ([string]::IsNullOrWhiteSpace($configKey)) {
    $promptReason = 'config-missing'
  }
  elseif (Test-CpaBcryptHash -Value $configKey) {
    $promptReason = 'config-bcrypt'
  }
  else {
    return @{
      Key = $configKey
      Source = 'config'
      Prompted = $false
      Persisted = $false
      PersistPath = ''
      PromptReason = ''
    }
  }

  if ($promptReason -eq 'config-bcrypt' -and -not $AllowPromptWhenConfigIsBcrypt) {
    throw "config.yaml 的 remote-management.secret-key 看起来是 bcrypt 哈希。管理 API 请求必须使用明文管理密钥（无法从哈希反推）。请使用 -ManagementKey / `$env:CPA_MANAGEMENT_KEY / -ManagementKeyFile 提供明文管理密钥。"
  }

  if ($promptReason -eq 'config-missing' -and -not $AllowPromptWhenConfigIsMissing) {
    return @{
      Key = ''
      Source = 'config'
      Prompted = $false
      Persisted = $false
      PersistPath = ''
      PromptReason = $promptReason
    }
  }

  if ($null -eq $PromptForKey) {
    throw '当前场景需要交互输入明文管理密钥，但未提供 PromptForKey。'
  }

  $promptedKey = [string](& $PromptForKey)
  if ($null -eq $promptedKey) { $promptedKey = '' }
  $promptedKey = $promptedKey.Trim()
  if ([string]::IsNullOrWhiteSpace($promptedKey)) {
    throw '未提供明文管理密钥，无法继续。'
  }

  $persisted = $false
  $persistPath = ''
  if (-not [string]::IsNullOrWhiteSpace($PersistFilePath)) {
    if ($null -ne $PersistPromptedKey) {
      & $PersistPromptedKey $PersistFilePath $promptedKey
    }
    else {
      Write-CpaManagementKeyFile -FilePath $PersistFilePath -ManagementKey $promptedKey -ProtectWithDpapi:$PersistPromptedKeyAsDpapi
    }
    $persisted = $true
    $persistPath = $PersistFilePath
  }

  return @{
    Key = $promptedKey
    Source = 'prompt'
    Prompted = $true
    Persisted = $persisted
    PersistPath = $persistPath
    PromptReason = $promptReason
  }
}

function Resolve-CpaManagementKeyForRequest {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [AllowEmptyString()]
    [string] $ConfigSecretKey,
    [string] $OverrideKey = '',
    [string] $EnvKey = '',
    [string] $FileKey = ''
  )

  return [string](Get-CpaManagementKeyResolutionResult -ConfigSecretKey $ConfigSecretKey -OverrideKey $OverrideKey -EnvKey $EnvKey -FileKey $FileKey).Key
}

function Get-CpaPortFromConfigYamlContent {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $YamlText
  )

  $lines = $YamlText -split "(`r`n|`n|`r)"
  foreach ($line in $lines) {
    if ($line -match '^port\s*:\s*(\d+)\s*(?:#.*)?$') {
      return [int]$matches[1]
    }
  }

  return $null
}

function New-CpaAuthFailureMessage {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [int] $StatusCode,
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [string] $ConfigPathForHint,
    [int[]] $RunningProcessIds = @(),
    [switch] $IncludeTakeoverHint
  )

  $safeBaseUrl = $BaseUrl
  if ([string]::IsNullOrWhiteSpace($safeBaseUrl)) {
    $safeBaseUrl = '(未提供)'
  }

  $safeConfigPath = $ConfigPathForHint
  if ([string]::IsNullOrWhiteSpace($safeConfigPath)) {
    $safeConfigPath = 'config.yaml'
  }

  $parts = @()
  $parts += ("鉴权失败（HTTP {0}）。" -f $StatusCode)
  $parts += ("BaseUrl={0}。" -f $safeBaseUrl)
  $parts += ("管理密钥来源：{0}（值已隐藏）。" -f $safeConfigPath)
  $parts += "请确认 remote-management 管理密钥与目标实例一致。"

  $pids = @()
  if ($null -ne $RunningProcessIds) {
    $pids = @($RunningProcessIds | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
  }

  if ($pids.Count -gt 0) {
    $parts += ("检测到正在运行的 cli-proxy-api.exe：PID={0}。" -f ($pids -join ','))
    $parts += "这通常表示当前实例使用了不同密钥。"
    $parts += "下一步：1) 用 -BaseUrl 指向正确实例；2) 或先停止上述 PID 后重试。"
  }
  else {
    $parts += "下一步：可用 -BaseUrl 指向正确实例，或修正 config.yaml 后重试。"
  }

  if ($IncludeTakeoverHint) {
    $parts += "也可显式使用 -Takeover：仅当 BaseUrl 为本机且端口监听进程名确认为 cli-proxy-api 时，脚本才会停止冲突实例并按当前目录配置重启。"
  }

  return ($parts -join ' ')
}

function Get-CpaBaseUrlEndpointInfo {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl
  )

  $result = @{
    IsValid = $false
    IsLocal = $false
    Host    = ''
    Port    = 0
  }

  try {
    $normalized = Normalize-CpaBaseUrl -BaseUrl $BaseUrl
    if ([string]::IsNullOrWhiteSpace($normalized)) {
      return $result
    }

    $uri = [Uri]$normalized
    $hostName = $uri.Host
    if ($null -eq $hostName) { $hostName = '' }
    $hostName = $hostName.ToLowerInvariant()

    $result['IsValid'] = $true
    $result['Host'] = $hostName
    $result['Port'] = [int]$uri.Port
    $result['IsLocal'] = ($hostName -in @('127.0.0.1', 'localhost', '::1'))
    return $result
  }
  catch {
    return $result
  }
}

function Get-CpaListenerProcessIdsByPort {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [ValidateRange(1, 65535)]
    [int] $Port
  )

  try {
    $getNetTcpConnCmd = Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue
    if ($null -eq $getNetTcpConnCmd) {
      return @()
    }

    $listening = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
    if ($listening.Count -eq 0) {
      $listening = @(Get-NetTCPConnection -LocalPort $Port -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Listen' })
    }

    if ($listening.Count -eq 0) {
      return @()
    }

    return @(
      $listening |
        Select-Object -ExpandProperty OwningProcess |
        Where-Object { $_ -gt 0 } |
        Sort-Object -Unique
    )
  }
  catch {
    return @()
  }
}

function Get-CpaProcessNameById {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [int] $ProcessId
  )

  try {
    $p = Get-Process -Id $ProcessId -ErrorAction Stop
    if ($null -eq $p -or [string]::IsNullOrWhiteSpace($p.ProcessName)) {
      return ''
    }
    return $p.ProcessName
  }
  catch {
    return ''
  }
}

function Stop-CpaProcessByIdSafely {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [int] $ProcessId
  )

  try {
    Stop-Process -Id $ProcessId -ErrorAction Stop
  }
  catch {
    Stop-Process -Id $ProcessId -Force -ErrorAction Stop
  }
}

function New-CpaManagedStartProcessParams {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $FilePath,
    [Parameter(Mandatory = $true)]
    [string] $WorkingDirectory,
    [string] $ArgumentList = '',
    [string] $WindowStyle = 'Minimized',
    [switch] $PassThru = $true
  )

  $params = @{
    FilePath = $FilePath
    WorkingDirectory = $WorkingDirectory
    PassThru = [bool]$PassThru
    WindowStyle = $WindowStyle
  }

  if (-not [string]::IsNullOrWhiteSpace($ArgumentList)) {
    $params['ArgumentList'] = $ArgumentList
  }

  return $params
}

function Get-CpaStartedProcessId {
  [CmdletBinding()]
  param(
    $StartedProcess
  )

  if ($null -eq $StartedProcess) {
    return 0
  }

  if ($StartedProcess -is [int]) {
    return [int]$StartedProcess
  }

  if ($StartedProcess -is [hashtable] -and $StartedProcess.ContainsKey('Id')) {
    return [int]$StartedProcess['Id']
  }

  if ($null -ne $StartedProcess.PSObject.Properties['Id']) {
    return [int]$StartedProcess.Id
  }

  return 0
}
function Get-CpaWindowMinimizeTargetProcessIds {
  [CmdletBinding()]
  param(
    $StartedProcess,
    [scriptblock] $ResolveAdditionalProcessIds,
    [ValidateRange(0, 5000)]
    [int] $AdditionalProcessWaitMilliseconds = 1200,
    [ValidateRange(10, 1000)]
    [int] $AdditionalProcessPollMilliseconds = 120
  )

  $orderedIds = New-Object System.Collections.ArrayList
  $seen = [System.Collections.Generic.HashSet[int]]::new()

  $addPid = {
    param($Value)
    if ($null -eq $Value) { return }
    $pidValue = 0
    try {
      $pidValue = [int]$Value
    }
    catch {
      return
    }
    if ($pidValue -le 0) { return }
    if ($seen.Add($pidValue)) {
      [void]$orderedIds.Add($pidValue)
    }
  }

  $addPidValues = {
    param($Value)
    if ($null -eq $Value) { return }

    if (($Value -is [System.Collections.IEnumerable]) -and -not ($Value -is [string]) -and -not ($Value -is [hashtable])) {
      foreach ($item in $Value) {
        & $addPidValues $item
      }
      return
    }

    & $addPid $Value
  }

  & $addPid (Get-CpaStartedProcessId -StartedProcess $StartedProcess)

  if ($null -ne $ResolveAdditionalProcessIds) {
    $initialCount = $orderedIds.Count
    $settledPolls = 0
    $deadline = [DateTime]::UtcNow.AddMilliseconds($AdditionalProcessWaitMilliseconds)

    while ($true) {
      $countBefore = $orderedIds.Count
      try {
        & $addPidValues (& $ResolveAdditionalProcessIds)
      }
      catch {
      }

      if ($orderedIds.Count -gt $countBefore) {
        $settledPolls = 0
      }
      else {
        $settledPolls += 1
      }

      $foundAdditionalProcess = (($initialCount -gt 0) -and ($orderedIds.Count -gt $initialCount)) -or (($initialCount -eq 0) -and ($orderedIds.Count -gt 0))
      if ($foundAdditionalProcess -and $settledPolls -ge 1) {
        break
      }

      if ([DateTime]::UtcNow -ge $deadline) {
        break
      }

      Start-Sleep -Milliseconds $AdditionalProcessPollMilliseconds
    }
  }

  return @($orderedIds | ForEach-Object { [int]$_ })
}
function Invoke-CpaProcessWindowMinimizeBestEffort {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [int] $ProcessId,
    [ValidateRange(100, 10000)]
    [int] $WaitTimeoutMilliseconds = 3000,
    [ValidateRange(10, 1000)]
    [int] $PollMilliseconds = 100,
    [scriptblock] $GetProcessById,
    [scriptblock] $MinimizeWindowHandle,
    [scriptblock] $IsWindowMinimized
  )

  if ($ProcessId -le 0) {
    return $false
  }

  if ($null -eq $GetProcessById) {
    $GetProcessById = {
      param([int] $Id)
      return (Get-Process -Id $Id -ErrorAction Stop)
    }
  }

  if ($null -eq $MinimizeWindowHandle) {
    if (-not ('CpaWindowNativeMethods' -as [type])) {
      Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class CpaWindowNativeMethods {
  [DllImport("user32.dll")]
  public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);

  [DllImport("user32.dll")]
  public static extern bool IsIconic(IntPtr hWnd);
}
"@
    }

    $MinimizeWindowHandle = {
      param([IntPtr] $Handle)
      return [CpaWindowNativeMethods]::ShowWindowAsync($Handle, 2)
    }
  }

  if ($null -eq $IsWindowMinimized) {
    $IsWindowMinimized = {
      param([IntPtr] $Handle)
      return [CpaWindowNativeMethods]::IsIconic($Handle)
    }
  }

  $deadline = [DateTime]::UtcNow.AddMilliseconds($WaitTimeoutMilliseconds)
  $lastWindowHandle = [IntPtr]::Zero
  while ([DateTime]::UtcNow -lt $deadline) {
    $proc = $null
    try {
      $proc = & $GetProcessById $ProcessId
    }
    catch {
      return $false
    }

    if ($null -eq $proc) {
      return $false
    }

    try {
      $proc.Refresh()
    }
    catch {
    }

    $windowHandle = [IntPtr]::Zero
    try {
      $windowHandle = [IntPtr]$proc.MainWindowHandle
    }
    catch {
      $windowHandle = [IntPtr]::Zero
    }

    if ($windowHandle -ne [IntPtr]::Zero) {
      $lastWindowHandle = $windowHandle

      try {
        # 关键逻辑：只要窗口还没有真正进入最小化状态，就继续重试，不能只看 ShowWindowAsync 的返回值。
        if ([bool](& $IsWindowMinimized $windowHandle)) {
          return $true
        }
      }
      catch {
      }

      try {
        [void](& $MinimizeWindowHandle $windowHandle)
      }
      catch {
      }
    }

    Start-Sleep -Milliseconds $PollMilliseconds
  }

  if ($lastWindowHandle -ne [IntPtr]::Zero) {
    try {
      return [bool](& $IsWindowMinimized $lastWindowHandle)
    }
    catch {
    }
  }

  return $false
}
function Start-CpaManagedProcess {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [hashtable] $StartParams,
    [scriptblock] $StartProcessAction,
    [scriptblock] $ResolveAdditionalProcessIds,
    [scriptblock] $MinimizeProcessWindowAction,
    [ValidateRange(100, 5000)]
    [int] $AdditionalProcessWaitMilliseconds = 1200,
    [ValidateRange(10, 1000)]
    [int] $AdditionalProcessPollMilliseconds = 120,
    [ValidateRange(100, 15000)]
    [int] $WindowMinimizeTimeoutMilliseconds = 900,
    [ValidateRange(10, 1000)]
    [int] $WindowMinimizePollMilliseconds = 100
  )

  $started = if ($null -ne $StartProcessAction) {
    & $StartProcessAction $StartParams
  }
  else {
    Start-Process @StartParams
  }

  $targetProcessIds = @(Get-CpaWindowMinimizeTargetProcessIds -StartedProcess $started -ResolveAdditionalProcessIds $ResolveAdditionalProcessIds -AdditionalProcessWaitMilliseconds $AdditionalProcessWaitMilliseconds -AdditionalProcessPollMilliseconds $AdditionalProcessPollMilliseconds)
  foreach ($targetProcessId in $targetProcessIds) {
    try {
      if ($null -ne $MinimizeProcessWindowAction) {
        [void](& $MinimizeProcessWindowAction $targetProcessId)
      }
      else {
        [void](Invoke-CpaProcessWindowMinimizeBestEffort -ProcessId $targetProcessId -WaitTimeoutMilliseconds $WindowMinimizeTimeoutMilliseconds -PollMilliseconds $WindowMinimizePollMilliseconds)
      }
    }
    catch {
    }
  }

  return $started
}
function Start-CpaProcessFromRepo {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $CpaExeFullPath,
    [Parameter(Mandatory = $true)]
    [string] $RepoRoot,
    [scriptblock] $StartProcessAction,
    [scriptblock] $ResolveAdditionalProcessIds,
    [scriptblock] $MinimizeProcessWindowAction,
    [ValidateRange(100, 5000)]
    [int] $AdditionalProcessWaitMilliseconds = 1200,
    [ValidateRange(10, 1000)]
    [int] $AdditionalProcessPollMilliseconds = 120,
    [ValidateRange(100, 15000)]
    [int] $WindowMinimizeTimeoutMilliseconds = 900,
    [ValidateRange(10, 1000)]
    [int] $WindowMinimizePollMilliseconds = 100
  )

  $startParams = New-CpaManagedStartProcessParams -FilePath $CpaExeFullPath -WorkingDirectory $RepoRoot
  return (Start-CpaManagedProcess -StartParams $startParams -StartProcessAction $StartProcessAction -ResolveAdditionalProcessIds $ResolveAdditionalProcessIds -MinimizeProcessWindowAction $MinimizeProcessWindowAction -AdditionalProcessWaitMilliseconds $AdditionalProcessWaitMilliseconds -AdditionalProcessPollMilliseconds $AdditionalProcessPollMilliseconds -WindowMinimizeTimeoutMilliseconds $WindowMinimizeTimeoutMilliseconds -WindowMinimizePollMilliseconds $WindowMinimizePollMilliseconds)
}
function Get-CpaProcessCommandLineById {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [int] $ProcessId
  )

  try {
    $proc = Get-CimInstance Win32_Process -Filter ("ProcessId = {0}" -f $ProcessId) -ErrorAction Stop
    if ($null -eq $proc -or [string]::IsNullOrWhiteSpace($proc.CommandLine)) {
      return ''
    }
    return [string]$proc.CommandLine
  }
  catch {
    return ''
  }
}

function Resolve-CcsStartFilePath {
  [CmdletBinding()]
  param(
    [string] $RepoRoot = '',
    [string] $RequestedStartFilePath = '',
    [scriptblock] $ResolveRepoPath,
    [scriptblock] $ResolveCommandPath,
    [string[]] $CandidateExecutablePaths = @()
  )

  $result = @{
    FilePath = ''
    Source   = ''
  }

  $requested = ''
  if ($null -ne $RequestedStartFilePath) {
    $requested = $RequestedStartFilePath.Trim()
  }

  if (-not [string]::IsNullOrWhiteSpace($requested)) {
    $looksLikePath = $requested.Contains('\') -or $requested.Contains('/') -or $requested.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)
    if ($looksLikePath) {
      $resolvedRequestedPath = $requested
      if ($null -ne $ResolveRepoPath) {
        $resolvedRequestedPath = [string](& $ResolveRepoPath $RepoRoot $requested)
      }
      else {
        if ([System.IO.Path]::IsPathRooted($requested)) {
          $resolvedRequestedPath = [System.IO.Path]::GetFullPath($requested)
        }
        elseif (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
          $resolvedRequestedPath = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot $requested))
        }
        else {
          $resolvedRequestedPath = [System.IO.Path]::GetFullPath($requested)
        }
      }

      $result['FilePath'] = $resolvedRequestedPath
      $result['Source'] = 'user-path'
      return $result
    }

    $result['FilePath'] = $requested
    $result['Source'] = 'user-command'
    return $result
  }

  $candidates = @()
  if ($CandidateExecutablePaths -and $CandidateExecutablePaths.Count -gt 0) {
    $candidates += $CandidateExecutablePaths
  }
  else {
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
      $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\CC Switch\cc-switch.exe')
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
      $candidates += (Join-Path $env:ProgramFiles 'CC Switch\cc-switch.exe')
    }
    if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) {
      $candidates += (Join-Path ${env:ProgramFiles(x86)} 'CC Switch\cc-switch.exe')
    }
  }

  foreach ($candidate in $candidates) {
    if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
    try {
      if (Test-Path -LiteralPath $candidate) {
        $result['FilePath'] = $candidate
        $result['Source'] = 'installed-path'
        return $result
      }
    }
    catch {
      continue
    }
  }

  $commandsToTry = @('cc-switch.exe', 'cc-switch', 'cc')
  foreach ($commandName in $commandsToTry) {
    $resolvedCommandPath = ''
    try {
      if ($null -ne $ResolveCommandPath) {
        $resolvedCommandPath = [string](& $ResolveCommandPath $commandName)
      }
      else {
        $cmd = Get-Command -Name $commandName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cmd) {
          if (-not [string]::IsNullOrWhiteSpace([string]$cmd.Source)) {
            $resolvedCommandPath = [string]$cmd.Source
          }
          elseif (-not [string]::IsNullOrWhiteSpace([string]$cmd.Path)) {
            $resolvedCommandPath = [string]$cmd.Path
          }
          else {
            $resolvedCommandPath = [string]$cmd.Name
          }
        }
      }
    }
    catch {
      $resolvedCommandPath = ''
    }

    if (-not [string]::IsNullOrWhiteSpace($resolvedCommandPath)) {
      $result['FilePath'] = $resolvedCommandPath.Trim()
      $result['Source'] = 'path-command'
      return $result
    }
  }

  $result['FilePath'] = 'cc-switch.exe'
  $result['Source'] = 'fallback'
  return $result
}

function Resolve-CcsGuardProfile {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $ResolvedStartFilePath,
    [string] $ConfiguredProcessName = '',
    [string] $ConfiguredSubCommandKeyword = '',
    [string] $ConfiguredStartArguments = '',
    [switch] $ProcessNameSpecified,
    [switch] $SubCommandKeywordSpecified,
    [switch] $StartArgumentsSpecified
  )

  $startPath = ''
  if ($null -ne $ResolvedStartFilePath) {
    $startPath = $ResolvedStartFilePath.Trim()
  }

  $startPathLower = $startPath.ToLowerInvariant()
  $startLeaf = ''
  try {
    $startLeaf = [System.IO.Path]::GetFileName($startPath)
  }
  catch {
    $startLeaf = ''
  }
  $startLeafLower = $startLeaf.ToLowerInvariant()

  $defaultProcessName = 'cc'
  if ($startLeafLower -eq 'cc-switch.exe' -or $startPathLower -eq 'cc-switch' -or $startPathLower -eq 'cc-switch.exe' -or $startPathLower.Contains('\cc-switch.exe') -or $startPathLower.Contains('/cc-switch.exe')) {
    $defaultProcessName = 'cc-switch'
  }
  elseif ($startLeafLower -eq 'cc' -or $startLeafLower -eq 'cc.exe' -or $startPathLower -eq 'cc') {
    $defaultProcessName = 'cc'
  }
  elseif (-not [string]::IsNullOrWhiteSpace($startLeaf)) {
    $derivedName = [System.IO.Path]::GetFileNameWithoutExtension($startLeaf)
    if (-not [string]::IsNullOrWhiteSpace($derivedName)) {
      $defaultProcessName = $derivedName.Trim()
    }
  }

  $processName = $defaultProcessName
  if ($ProcessNameSpecified -and -not [string]::IsNullOrWhiteSpace($ConfiguredProcessName)) {
    $processName = $ConfiguredProcessName.Trim()
  }

  $subCommandKeyword = ''
  if ($SubCommandKeywordSpecified) {
    if ($null -ne $ConfiguredSubCommandKeyword) {
      $subCommandKeyword = $ConfiguredSubCommandKeyword.Trim()
    }
  }
  else {
    if ($processName.Equals('cc', [System.StringComparison]::OrdinalIgnoreCase)) {
      $subCommandKeyword = 'switch'
    }
  }

  $startArguments = ''
  if ($StartArgumentsSpecified) {
    if ($null -ne $ConfiguredStartArguments) {
      $startArguments = $ConfiguredStartArguments.Trim()
    }
  }
  else {
    if ($processName.Equals('cc', [System.StringComparison]::OrdinalIgnoreCase)) {
      $startArguments = 'switch'
    }
  }

  return @{
    ProcessName        = $processName
    SubCommandKeyword  = $subCommandKeyword
    StartArguments     = $startArguments
  }
}

function Get-CcsGuardEnabledMessage {
  [CmdletBinding()]
  param(
    [switch] $IsLocalBaseUrl
  )

  if ($IsLocalBaseUrl) {
    return '已启用 ccs 守护：检测到 ccs 退出时将自动拉起。'
  }

  return '已启用 ccs 守护，但 BaseUrl 非本机地址，守护策略不会触发自动拉起。'
}

function Get-CcsRunningProcessIds {
  [CmdletBinding()]
  param(
    [string] $CcsProcessName = 'cc',
    [string] $CcsSubCommandKeyword = '',
    [scriptblock] $GetProcessesByName,
    [scriptblock] $GetProcessCommandLineById
  )

  if ([string]::IsNullOrWhiteSpace($CcsProcessName)) {
    return ,@()
  }

  $candidates = @()
  try {
    if ($null -ne $GetProcessesByName) {
      $candidates = @(& $GetProcessesByName $CcsProcessName)
    }
    else {
      $candidates = @(Get-Process -Name $CcsProcessName -ErrorAction SilentlyContinue)
    }
  }
  catch {
    $candidates = @()
  }

  if ($candidates.Count -eq 0) {
    return ,@()
  }

  $normalizedProcessName = $CcsProcessName.Trim().ToLowerInvariant()
  $keywordRequired = -not [string]::IsNullOrWhiteSpace($CcsSubCommandKeyword)
  $normalizedKeyword = ''
  if ($keywordRequired) {
    $normalizedKeyword = $CcsSubCommandKeyword.Trim().ToLowerInvariant()
  }

  $matchedPids = @()
  foreach ($candidate in $candidates) {
    if ($null -eq $candidate) { continue }

    $processIdLocal = 0
    if ($candidate -is [int]) {
      $processIdLocal = [int]$candidate
    }
    elseif ($candidate -is [hashtable] -and $candidate.ContainsKey('Id')) {
      $processIdLocal = [int]$candidate['Id']
    }
    elseif ($null -ne $candidate.PSObject.Properties['Id']) {
      $processIdLocal = [int]$candidate.Id
    }

    if ($processIdLocal -le 0) { continue }

    if (-not $keywordRequired) {
      $matchedPids += $processIdLocal
      continue
    }

    $commandLine = ''
    try {
      if ($null -ne $GetProcessCommandLineById) {
        $commandLine = [string](& $GetProcessCommandLineById $processIdLocal)
      }
      else {
        $commandLine = Get-CpaProcessCommandLineById -ProcessId $processIdLocal
      }
    }
    catch {
      $commandLine = ''
    }

    if ([string]::IsNullOrWhiteSpace($commandLine)) { continue }

    $normalizedCommandLine = $commandLine.ToLowerInvariant()
    $patternA = "{0} {1}" -f $normalizedProcessName, $normalizedKeyword
    $patternB = "{0}.exe {1}" -f $normalizedProcessName, $normalizedKeyword
    if ($normalizedCommandLine.Contains($patternA) -or $normalizedCommandLine.Contains($patternB)) {
      $matchedPids += $processIdLocal
    }
  }

  return ,@($matchedPids | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
}

function Invoke-CpaStartupSequence {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [scriptblock] $StartServices,
    [scriptblock] $AnnounceGuards,
    [scriptblock] $WarmupGuards,
    [scriptblock] $WaitForReady,
    [scriptblock] $RunDeferredPreparation
  )

  $result = @{
    StartServices = $null
    AnnounceGuards = $null
    WarmupGuards = $null
    WaitForReady = $null
    RunDeferredPreparation = $null
  }

  $result.StartServices = & $StartServices

  if ($null -ne $AnnounceGuards) {
    $result.AnnounceGuards = & $AnnounceGuards
  }

  if ($null -ne $WarmupGuards) {
    $result.WarmupGuards = & $WarmupGuards
  }

  if ($null -ne $WaitForReady) {
    $result.WaitForReady = & $WaitForReady
  }

  if ($null -ne $RunDeferredPreparation) {
    $result.RunDeferredPreparation = & $RunDeferredPreparation
  }

  return $result
}

function Invoke-CpaProcessGuardRestart {
  [CmdletBinding()]
  param(
    [switch] $EnableGuard,
    [switch] $IsLocalBaseUrl,
    [string] $ProcessLabel = 'process',
    [scriptblock] $GetRunningProcessIds,
    [scriptblock] $StartProcess
  )

  $result = @{
    Restarted        = $false
    StartedProcessId = 0
    RunningProcessIds = @()
    Reason           = ''
  }

  if (-not $EnableGuard) {
    $result['Reason'] = ("未启用 {0} 守护。" -f $ProcessLabel)
    return $result
  }

  if (-not $IsLocalBaseUrl) {
    $result['Reason'] = ("BaseUrl 不是本机地址，{0} 守护策略不执行自动拉起。" -f $ProcessLabel)
    return $result
  }

  if ($null -eq $GetRunningProcessIds) {
    $result['Reason'] = ("缺少 {0} 运行状态探测器。" -f $ProcessLabel)
    return $result
  }

  if ($null -eq $StartProcess) {
    $result['Reason'] = ("缺少 {0} 启动回调，无法自动拉起。" -f $ProcessLabel)
    return $result
  }

  $runningPids = @()
  try {
    $runningPids = @(& $GetRunningProcessIds)
  }
  catch {
    $runningPids = @()
  }

  $runningPids = @($runningPids | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
  $result['RunningProcessIds'] = $runningPids

  if ($runningPids.Count -gt 0) {
    $result['Reason'] = ("检测到 {0} 正在运行（PID={1}），无需拉起。" -f $ProcessLabel, ($runningPids -join ','))
    return $result
  }

  $started = $null
  try {
    $started = & $StartProcess $ProcessLabel
  }
  catch {
    $result['Reason'] = ("拉起 {0} 失败：{1}" -f $ProcessLabel, $_.Exception.Message)
    return $result
  }

  $startedPid = 0
  if ($null -ne $started) {
    if ($started -is [int]) {
      $startedPid = [int]$started
    }
    elseif ($started -is [hashtable] -and $started.ContainsKey('Id')) {
      $startedPid = [int]$started['Id']
    }
    elseif ($null -ne $started.PSObject.Properties['Id']) {
      $startedPid = [int]$started.Id
    }
  }

  $result['StartedProcessId'] = $startedPid
  $result['Restarted'] = ($startedPid -gt 0)
  if ($result['Restarted']) {
    $result['Reason'] = ''
  }
  else {
    $result['Reason'] = ("{0} 守护已尝试拉起，但未获取到有效 PID。" -f $ProcessLabel)
  }

  return $result
}

function Invoke-CpaGuardHeartbeat {
  [CmdletBinding()]
  param(
    [switch] $EnableCpaGuard,
    [switch] $EnableCcsGuard,
    [switch] $IsLocalBaseUrl,
    [scriptblock] $InvokeCpaGuardRestart,
    [scriptblock] $InvokeCcsGuardRestart,
    [scriptblock] $OnCpaRestart,
    [scriptblock] $OnCcsRestart
  )

  $result = @{
    Restarted = $false
    Reasons = @()
    CpaResult = $null
    CcsResult = $null
  }

  if ($EnableCpaGuard -and $IsLocalBaseUrl -and $null -ne $InvokeCpaGuardRestart) {
    $cpaGuardResult = & $InvokeCpaGuardRestart
    $result['CpaResult'] = $cpaGuardResult
    if ($null -ne $cpaGuardResult -and [bool]$cpaGuardResult.Restarted) {
      $result['Restarted'] = $true
      if ($null -ne $OnCpaRestart) {
        & $OnCpaRestart $cpaGuardResult
      }
    }
    elseif ($null -ne $cpaGuardResult -and -not [string]::IsNullOrWhiteSpace([string]$cpaGuardResult.Reason)) {
      $result['Reasons'] += ('cpa：{0}' -f [string]$cpaGuardResult.Reason)
    }
  }

  if ($EnableCcsGuard -and $IsLocalBaseUrl -and $null -ne $InvokeCcsGuardRestart) {
    $ccsGuardResult = & $InvokeCcsGuardRestart
    $result['CcsResult'] = $ccsGuardResult
    if ($null -ne $ccsGuardResult -and [bool]$ccsGuardResult.Restarted) {
      $result['Restarted'] = $true
      if ($null -ne $OnCcsRestart) {
        & $OnCcsRestart $ccsGuardResult
      }
    }
    elseif ($null -ne $ccsGuardResult -and -not [string]::IsNullOrWhiteSpace([string]$ccsGuardResult.Reason)) {
      $result['Reasons'] += ('ccs：{0}' -f [string]$ccsGuardResult.Reason)
    }
  }

  return $result
}

function Wait-CpaWithGuardHeartbeat {
  [CmdletBinding()]
  param(
    [ValidateRange(0, 3600)]
    [int] $TotalSeconds,
    [ValidateRange(1, 60)]
    [int] $HeartbeatSeconds = 1,
    [scriptblock] $InvokeHeartbeat,
    [scriptblock] $SleepAction
  )

  $result = @{
    Restarted = $false
    HeartbeatCount = 0
    LastHeartbeat = $null
  }

  if ($TotalSeconds -le 0) {
    return $result
  }

  $sleepCallback = $SleepAction
  if ($null -eq $sleepCallback) {
    $sleepCallback = {
      param([int] $Seconds)
      Start-Sleep -Seconds $Seconds
    }
  }

  $remaining = $TotalSeconds
  while ($remaining -gt 0) {
    $slice = [int][Math]::Min($remaining, $HeartbeatSeconds)
    & $sleepCallback $slice
    $remaining -= $slice

    if ($null -eq $InvokeHeartbeat) {
      continue
    }

    $heartbeatResult = & $InvokeHeartbeat
    $result['HeartbeatCount'] = [int]$result['HeartbeatCount'] + 1
    $result['LastHeartbeat'] = $heartbeatResult
    if ($null -ne $heartbeatResult -and [bool]$heartbeatResult.Restarted) {
      $result['Restarted'] = $true
      break
    }
  }

  return $result
}

function Invoke-CpaAuthFailureTakeover {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [int] $StatusCode,
    [switch] $Takeover,
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,
    [Parameter(Mandatory = $true)]
    [string] $CpaExeFullPath,
    [Parameter(Mandatory = $true)]
    [string] $RepoRoot,
    [scriptblock] $GetListenerProcessIdsByPort,
    [scriptblock] $GetProcessNameById,
    [scriptblock] $StopProcessById,
    [scriptblock] $StartCpaProcess
  )

  $result = @{
    Handled          = $false
    TakeoverRequested = [bool]$Takeover
    StoppedProcessId = 0
    StartedProcessId = 0
    ListenerPort     = 0
    Reason           = ''
  }

  if ($StatusCode -ne 401 -and $StatusCode -ne 403) {
    $result['Reason'] = 'HTTP 状态码不是 401/403，不触发接管。'
    return $result
  }

  if (-not $Takeover) {
    $result['Reason'] = '未启用 -Takeover。'
    return $result
  }

  $endpoint = Get-CpaBaseUrlEndpointInfo -BaseUrl $BaseUrl
  if (-not $endpoint.IsValid) {
    $result['Reason'] = 'BaseUrl 解析失败，无法执行接管。'
    return $result
  }

  if (-not $endpoint.IsLocal) {
    $result['Reason'] = 'BaseUrl 不是本机地址，安全策略禁止接管。'
    return $result
  }

  $port = [int]$endpoint.Port
  if ($port -le 0) {
    $result['Reason'] = 'BaseUrl 端口无效，无法执行接管。'
    return $result
  }
  $result['ListenerPort'] = $port

  $listenerPids = @()
  if ($null -ne $GetListenerProcessIdsByPort) {
    $listenerPids = @(& $GetListenerProcessIdsByPort $port)
  }
  else {
    $listenerPids = @(Get-CpaListenerProcessIdsByPort -Port $port)
  }
  $listenerPids = @($listenerPids | Where-Object { $_ -gt 0 } | Sort-Object -Unique)

  if ($listenerPids.Count -eq 0) {
    $result['Reason'] = ("未找到端口 {0} 的监听进程，无法执行接管。" -f $port)
    return $result
  }

  if ($listenerPids.Count -gt 1) {
    $result['Reason'] = ("端口 {0} 存在多个监听 PID（{1}），为避免误杀不执行接管。" -f $port, ($listenerPids -join ','))
    return $result
  }

  $targetPid = [int]$listenerPids[0]

  $targetName = ''
  if ($null -ne $GetProcessNameById) {
    $targetName = & $GetProcessNameById $targetPid
  }
  else {
    $targetName = Get-CpaProcessNameById -ProcessId $targetPid
  }

  if ($null -eq $targetName) { $targetName = '' }
  $targetName = $targetName.Trim()
  if (-not ($targetName.Equals('cli-proxy-api', [System.StringComparison]::OrdinalIgnoreCase))) {
    $safeName = if ($targetName -eq '') { '<unknown>' } else { $targetName }
    $result['Reason'] = ("端口 {0} 监听进程名为 {1}，非 cli-proxy-api，安全策略禁止接管。" -f $port, $safeName)
    return $result
  }

  try {
    if ($null -ne $StopProcessById) {
      & $StopProcessById $targetPid
    }
    else {
      Stop-CpaProcessByIdSafely -ProcessId $targetPid
    }
  }
  catch {
    $result['Reason'] = ("停止冲突实例 PID={0} 失败：{1}" -f $targetPid, $_.Exception.Message)
    return $result
  }

  $started = $null
  try {
    if ($null -ne $StartCpaProcess) {
      $started = & $StartCpaProcess $CpaExeFullPath $RepoRoot
    }
    else {
      $started = Start-CpaProcessFromRepo -CpaExeFullPath $CpaExeFullPath -RepoRoot $RepoRoot
    }
  }
  catch {
    $result['Reason'] = ("重启 cli-proxy-api.exe 失败：{0}" -f $_.Exception.Message)
    return $result
  }

  $startedPid = 0
  if ($null -ne $started) {
    if ($started -is [int]) {
      $startedPid = [int]$started
    }
    elseif ($started -is [hashtable] -and $started.ContainsKey('Id')) {
      $startedPid = [int]$started['Id']
    }
    elseif ($null -ne $started.PSObject.Properties['Id']) {
      $startedPid = [int]$started.Id
    }
  }

  $result['StoppedProcessId'] = $targetPid
  $result['StartedProcessId'] = $startedPid
  $result['Handled'] = ($startedPid -gt 0)
  if ($result['Handled']) {
    $result['Reason'] = ''
  }
  else {
    $result['Reason'] = '接管已停止冲突实例，但重启新实例失败。'
  }

  return $result
}

function New-CpaCodexSessionDir {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $RepoRoot,
    [Parameter(Mandatory = $true)]
    [string] $Purpose
  )

  $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $rand = ([Guid]::NewGuid().ToString('N')).Substring(0, 8)
  $safePurpose = ($Purpose -replace '[^A-Za-z0-9_.-]+', '-').Trim('-')
  if ($safePurpose -eq '') { $safePurpose = 'session' }

  $codexTmpRoot = Join-Path $RepoRoot '.tmp\codex'
  $sessionDir = Join-Path $codexTmpRoot ("{0}-{1}-{2}" -f $timestamp, $safePurpose, $rand)

  New-Item -ItemType Directory -Force -Path $sessionDir | Out-Null
  return $sessionDir
}

function Test-CpaUsageExportIsAllZero {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Export
  )

  function Get-NodeValue {
    param(
      [Parameter(Mandatory = $true)] $Object,
      [Parameter(Mandatory = $true)] [string] $Key
    )

    if ($null -eq $Object) { return $null }

    if ($Object -is [System.Collections.IDictionary]) {
      if ($Object.Contains($Key)) { return $Object[$Key] }
      return $null
    }

    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $null
  }

  function Add-NumericLeaves {
    param(
      [Parameter(Mandatory = $true)] $Value,
      [string] $Path = '',
      [Parameter(Mandatory = $true)] [hashtable] $Out
    )

    if ($null -eq $Value) { return }

    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or $Value -is [int64] -or
        $Value -is [uint16] -or $Value -is [uint32] -or $Value -is [uint64] -or
        $Value -is [single] -or $Value -is [double] -or $Value -is [decimal]) {
      $Out[$Path] = [double]$Value
      return
    }

    if ($Value -is [string] -or $Value -is [bool]) {
      return
    }

    if ($Value -is [System.Collections.IDictionary]) {
      foreach ($k in $Value.Keys) {
        $childPath = if ($Path -eq '') { "/$k" } else { "$Path/$k" }
        Add-NumericLeaves -Value $Value[$k] -Path $childPath -Out $Out
      }
      return
    }

    if ($Value -is [pscustomobject]) {
      foreach ($p in $Value.PSObject.Properties) {
        $childPath = if ($Path -eq '') { "/$($p.Name)" } else { "$Path/$($p.Name)" }
        Add-NumericLeaves -Value $p.Value -Path $childPath -Out $Out
      }
      return
    }

    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
      $i = 0
      foreach ($item in $Value) {
        $childPath = if ($Path -eq '') { "/$i" } else { "$Path/$i" }
        Add-NumericLeaves -Value $item -Path $childPath -Out $Out
        $i++
      }
      return
    }
  }

  $usage = Get-NodeValue -Object $Export -Key 'usage'
  $leaves = @{}
  Add-NumericLeaves -Value $usage -Path '' -Out $leaves

  if ($leaves.Count -eq 0) {
    return $false
  }

  foreach ($v in $leaves.Values) {
    if ([double]$v -ne 0.0) {
      return $false
    }
  }

  return $true
}

function Get-CpaUsageImportDecision {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $LocalExport,
    [Parameter(Mandatory = $true)]
    $ServerExport
  )

  function Get-NodeValue {
    param(
      [Parameter(Mandatory = $true)] $Object,
      [Parameter(Mandatory = $true)] [string] $Key
    )

    if ($null -eq $Object) { return $null }

    if ($Object -is [System.Collections.IDictionary]) {
      if ($Object.Contains($Key)) { return $Object[$Key] }
      return $null
    }

    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $null
  }

  function Get-NumericLeaves {
    param(
      [Parameter(Mandatory = $true)] $Value,
      [string] $Path = '',
      [Parameter(Mandatory = $true)] [hashtable] $Out
    )

    if ($null -eq $Value) { return }

    if ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int32] -or $Value -is [int64] -or
        $Value -is [uint16] -or $Value -is [uint32] -or $Value -is [uint64] -or
        $Value -is [single] -or $Value -is [double] -or $Value -is [decimal]) {
      $Out[$Path] = [double]$Value
      return
    }

    if ($Value -is [string] -or $Value -is [bool]) {
      return
    }

    if ($Value -is [System.Collections.IDictionary]) {
      foreach ($k in $Value.Keys) {
        $childPath = if ($Path -eq '') { "/$k" } else { "$Path/$k" }
        Get-NumericLeaves -Value $Value[$k] -Path $childPath -Out $Out
      }
      return
    }

    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
      $i = 0
      foreach ($item in $Value) {
        $childPath = if ($Path -eq '') { "/$i" } else { "$Path/$i" }
        Get-NumericLeaves -Value $item -Path $childPath -Out $Out
        $i++
      }
      return
    }
  }

  $localVersion = Get-NodeValue -Object $LocalExport -Key 'version'
  $serverVersion = Get-NodeValue -Object $ServerExport -Key 'version'
  if ($null -ne $localVersion -and $null -ne $serverVersion -and ($localVersion -ne $serverVersion)) {
    return 'Inconclusive'
  }

  $localUsage = Get-NodeValue -Object $LocalExport -Key 'usage'
  $serverUsage = Get-NodeValue -Object $ServerExport -Key 'usage'

  $localLeaves = @{}
  Get-NumericLeaves -Value $localUsage -Path '' -Out $localLeaves
  if ($localLeaves.Count -eq 0) {
    return 'Inconclusive'
  }

  $serverLeaves = @{}
  Get-NumericLeaves -Value $serverUsage -Path '' -Out $serverLeaves

  foreach ($path in $localLeaves.Keys) {
    $localVal = [double]$localLeaves[$path]
    $serverVal = if ($serverLeaves.ContainsKey($path)) { [double]$serverLeaves[$path] } else { 0.0 }
    if ($serverVal -lt $localVal) {
      return 'NeedsImport'
    }
  }

  return 'AlreadyApplied'
}

function Get-CpaUsageExportSummary {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Export
  )

  function Get-NodeValue {
    param(
      [Parameter(Mandatory = $true)] $Object,
      [Parameter(Mandatory = $true)] [string] $Key
    )

    if ($null -eq $Object) { return $null }

    if ($Object -is [System.Collections.IDictionary]) {
      if ($Object.Contains($Key)) { return $Object[$Key] }
      return $null
    }

    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $null
  }

  function To-Int64Safe {
    param($Value)
    try {
      if ($null -eq $Value) { return 0L }
      return [int64]$Value
    }
    catch {
      return 0L
    }
  }

  function Get-ChildValues {
    param($Node)

    if ($null -eq $Node) { return @() }

    if ($Node -is [System.Collections.IDictionary]) {
      return @($Node.Values)
    }

    return @($Node.PSObject.Properties | ForEach-Object { $_.Value })
  }

  $usage = Get-NodeValue -Object $Export -Key 'usage'
  if ($null -eq $usage) {
    return @{
      Valid         = $false
      TotalRequests = 0L
      TotalTokens   = 0L
      DetailsCount  = 0L
      DayCount      = 0
      DayMin        = ''
      DayMax        = ''
    }
  }

  $requestsByDay = Get-NodeValue -Object $usage -Key 'requests_by_day'
  $dayKeys = @()
  if ($requestsByDay -is [System.Collections.IDictionary]) {
    $dayKeys = @($requestsByDay.Keys | ForEach-Object { [string]$_ } | Sort-Object)
  }
  elseif ($null -ne $requestsByDay) {
    $dayKeys = @($requestsByDay.PSObject.Properties.Name | ForEach-Object { [string]$_ } | Sort-Object)
  }

  $detailsCount = 0L
  $apis = Get-NodeValue -Object $usage -Key 'apis'
  foreach ($apiEntry in (Get-ChildValues -Node $apis)) {
    $models = Get-NodeValue -Object $apiEntry -Key 'models'
    foreach ($modelEntry in (Get-ChildValues -Node $models)) {
      $details = Get-NodeValue -Object $modelEntry -Key 'details'
      if ($null -eq $details) {
        continue
      }

      if ($details -is [System.Collections.ICollection]) {
        $detailsCount += [int64]$details.Count
        continue
      }

      if ($details -is [System.Collections.IEnumerable] -and -not ($details -is [string]) -and -not ($details -is [System.Collections.IDictionary])) {
        foreach ($item in $details) {
          $detailsCount++
        }
        continue
      }

      $detailsCount++
    }
  }

  return @{
    Valid         = $true
    TotalRequests = (To-Int64Safe (Get-NodeValue -Object $usage -Key 'total_requests'))
    TotalTokens   = (To-Int64Safe (Get-NodeValue -Object $usage -Key 'total_tokens'))
    DetailsCount  = $detailsCount
    DayCount      = $dayKeys.Count
    DayMin        = if ($dayKeys.Count -gt 0) { [string]$dayKeys[0] } else { '' }
    DayMax        = if ($dayKeys.Count -gt 0) { [string]$dayKeys[-1] } else { '' }
  }
}

function Test-CpaUsageExportRegression {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $PreviousSummary,
    [Parameter(Mandatory = $true)]
    $CurrentSummary
  )

  $result = @{
    IsRegression = $false
    Reasons      = @()
  }

  if ($null -eq $PreviousSummary -or $null -eq $CurrentSummary) {
    return $result
  }

  if (-not $PreviousSummary.Valid -or -not $CurrentSummary.Valid) {
    return $result
  }

  $reasons = @()
  $requestDropRatioThreshold = 0.80
  $tokenDropRatioThreshold = 0.80
  $detailsDropRatioThreshold = 0.80
  $maxDayCountLoss = 3

  $prevRequests = [int64]$PreviousSummary.TotalRequests
  $currRequests = [int64]$CurrentSummary.TotalRequests
  if ($prevRequests -ge 100) {
    $requestFloor = [int64][Math]::Floor($prevRequests * $requestDropRatioThreshold)
    if ($currRequests -lt $requestFloor) {
      $reasons += ("total_requests 从 {0} 降到 {1}" -f $prevRequests, $currRequests)
    }
  }

  $prevTokens = [int64]$PreviousSummary.TotalTokens
  $currTokens = [int64]$CurrentSummary.TotalTokens
  if ($prevTokens -ge 1000) {
    $tokenFloor = [int64][Math]::Floor($prevTokens * $tokenDropRatioThreshold)
    if ($currTokens -lt $tokenFloor) {
      $reasons += ("total_tokens 从 {0} 降到 {1}" -f $prevTokens, $currTokens)
    }
  }

  $prevDetails = [int64]$PreviousSummary.DetailsCount
  $currDetails = [int64]$CurrentSummary.DetailsCount
  if ($prevDetails -ge 200) {
    $detailsFloor = [int64][Math]::Floor($prevDetails * $detailsDropRatioThreshold)
    if ($currDetails -lt $detailsFloor) {
      $reasons += ("details_count 从 {0} 降到 {1}" -f $prevDetails, $currDetails)
    }
  }

  $prevDayCount = [int]$PreviousSummary.DayCount
  $currDayCount = [int]$CurrentSummary.DayCount
  if ($prevDayCount -ge 7 -and ($prevDayCount - $currDayCount) -gt $maxDayCountLoss) {
    $reasons += ("day_count 从 {0} 降到 {1}" -f $prevDayCount, $currDayCount)
  }

  $prevDayMax = [string]$PreviousSummary.DayMax
  $currDayMax = [string]$CurrentSummary.DayMax
  if ($prevDayMax -match '^\d{4}-\d{2}-\d{2}$' -and $currDayMax -match '^\d{4}-\d{2}-\d{2}$') {
    if ($currDayMax -lt $prevDayMax) {
      $reasons += ("day_max 从 {0} 回退到 {1}" -f $prevDayMax, $currDayMax)
    }
  }

  if ($reasons.Count -gt 0) {
    $result['IsRegression'] = $true
    $result['Reasons'] = $reasons
  }

  return $result
}

function Convert-CpaUsageTimestampToDateTimeOffset {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Timestamp
  )

  if ([string]::IsNullOrWhiteSpace($Timestamp)) {
    throw 'timestamp 不能为空。'
  }

  $value = $Timestamp.Trim()
  $culture = [System.Globalization.CultureInfo]::InvariantCulture
  $styles = [System.Globalization.DateTimeStyles]::AllowWhiteSpaces

  try {
    return [datetimeoffset]::Parse($value, $culture, $styles)
  }
  catch {
  }

  $plainDateTime = [datetime]::ParseExact($value, 'MM/dd/yyyy HH:mm:ss', $culture)
  $offset = [System.TimeZoneInfo]::Local.GetUtcOffset($plainDateTime)
  return [datetimeoffset]::new($plainDateTime, $offset)
}

function Get-CpaUsageDetailTotalTokens {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Tokens
  )

  function Get-TokenValue {
    param(
      [Parameter(Mandatory = $true)] $Object,
      [Parameter(Mandatory = $true)] [string] $Key
    )

    if ($null -eq $Object) { return 0L }
    if ($Object -is [System.Collections.IDictionary]) {
      if ($Object.Contains($Key)) { return [int64]$Object[$Key] }
      return 0L
    }

    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return [int64]$prop.Value }
    return 0L
  }

  $totalTokens = Get-TokenValue -Object $Tokens -Key 'total_tokens'
  if ($totalTokens -gt 0) {
    return $totalTokens
  }

  $inputTokens = Get-TokenValue -Object $Tokens -Key 'input_tokens'
  $outputTokens = Get-TokenValue -Object $Tokens -Key 'output_tokens'
  $reasoningTokens = Get-TokenValue -Object $Tokens -Key 'reasoning_tokens'
  $cachedTokens = [Math]::Max((Get-TokenValue -Object $Tokens -Key 'cached_tokens'), (Get-TokenValue -Object $Tokens -Key 'cache_tokens'))
  return ($inputTokens + $outputTokens + $reasoningTokens + $cachedTokens)
}

function Get-CpaUsageArchiveSlotId {
  [CmdletBinding()]
  param(
    [datetime] $Now = (Get-Date),
    [ValidateRange(1, 1440)]
    [int] $IntervalMinutes = 10
  )

  $slotMinute = [int]([Math]::Floor($Now.Minute / $IntervalMinutes) * $IntervalMinutes)
  $slotTime = Get-Date -Date $Now -Hour $Now.Hour -Minute $slotMinute -Second 0
  return $slotTime.ToString('yyyyMMdd-HHmm')
}

function Get-CpaUsageArchiveCheckpointMode {
  [CmdletBinding()]
  param(
    [datetime] $Now = (Get-Date),
    [ValidateRange(1, 1440)]
    [int] $IntervalMinutes = 10,
    [ValidateRange(1, 1440)]
    [int] $FullCheckpointMinutes = 30
  )

  if (($FullCheckpointMinutes % $IntervalMinutes) -ne 0) {
    throw "FullCheckpointMinutes 必须是 IntervalMinutes 的整数倍。"
  }

  $slotMinute = [int]([Math]::Floor($Now.Minute / $IntervalMinutes) * $IntervalMinutes)
  $slotTime = Get-Date -Date $Now -Hour $Now.Hour -Minute $slotMinute -Second 0
  if (($slotTime.Minute % $FullCheckpointMinutes) -eq 0) {
    return 'full'
  }

  return 'incremental'
}

function Convert-CpaJsonToHashtable {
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

function Get-CpaSha256Hex {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Text
  )

  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  $bytes = $utf8NoBom.GetBytes($Text)
  $sha256 = [System.Security.Cryptography.SHA256]::Create()
  try {
    $hashBytes = $sha256.ComputeHash($bytes)
  }
  finally {
    $sha256.Dispose()
  }

  return (-join ($hashBytes | ForEach-Object { $_.ToString('x2') }))
}

function New-CpaUsageArchiveRawFromPayloadRaw {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $PayloadRaw,
    [Parameter(Mandatory = $true)]
    [string] $SlotId,
    [string] $Mode = 'full',
    [switch] $IsClean,
    [string] $CleanReason = 'trusted-latest',
    [string] $CreatedAt = ''
  )

  $normalizedPayloadRaw = if ($null -eq $PayloadRaw) { '' } else { $PayloadRaw.Trim() }
  if ([string]::IsNullOrWhiteSpace($normalizedPayloadRaw) -or (-not $normalizedPayloadRaw.StartsWith('{')) -or (-not $normalizedPayloadRaw.EndsWith('}'))) {
    throw '归档 payload 必须是 JSON 对象。'
  }

  $normalizedMode = if ([string]::IsNullOrWhiteSpace($Mode)) { 'full' } else { $Mode.Trim().ToLowerInvariant() }
  $normalizedCleanReason = if ($IsClean) {
    if ([string]::IsNullOrWhiteSpace($CleanReason)) { 'trusted-latest' } else { $CleanReason.Trim() }
  }
  else {
    'explicitly-marked-dirty'
  }
  $normalizedCreatedAt = if ([string]::IsNullOrWhiteSpace($CreatedAt)) { (Get-Date).ToString('o') } else { $CreatedAt.Trim() }

  $metadata = [ordered]@{
    version = 2
    slot_id = $SlotId
    mode = $normalizedMode
    is_clean = [bool]$IsClean
    clean_reason = $normalizedCleanReason
    payload_length = $normalizedPayloadRaw.Length
    payload_sha256 = (Get-CpaSha256Hex -Text $normalizedPayloadRaw)
    created_at = $normalizedCreatedAt
  }
  $metadataRaw = ($metadata | ConvertTo-Json -Depth 20 -Compress)
  return ($normalizedPayloadRaw.Substring(0, $normalizedPayloadRaw.Length - 1) + ',"archive_metadata":' + $metadataRaw + '}')
}

function New-CpaUsageArchiveRaw {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Export,
    [Parameter(Mandatory = $true)]
    [string] $SlotId,
    [string] $Mode = 'full',
    [switch] $IsClean,
    [string] $CleanReason = 'trusted-latest'
  )

  $payloadRaw = ($Export | ConvertTo-Json -Depth 100 -Compress)
  return (New-CpaUsageArchiveRawFromPayloadRaw -PayloadRaw $payloadRaw -SlotId $SlotId -Mode $Mode -IsClean:$IsClean -CleanReason $CleanReason)
}
function New-CpaUsageArchivePayload {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Export,
    [Parameter(Mandatory = $true)]
    [string] $SlotId,
    [string] $Mode = 'full',
    [switch] $IsClean,
    [string] $CleanReason = 'trusted-latest'
  )

  $archiveRaw = New-CpaUsageArchiveRaw -Export $Export -SlotId $SlotId -Mode $Mode -IsClean:$IsClean -CleanReason $CleanReason
  return (Convert-CpaJsonToHashtable -JsonText $archiveRaw)
}

function Get-CpaUsageArchiveMetadataFromRaw {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $RawJson
  )

  if ([string]::IsNullOrWhiteSpace($RawJson)) {
    return $null
  }

  $regexOptions = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline
  $metadataMatch = [regex]::Match($RawJson, '"archive_metadata"\s*:\s*\{(?<body>.*?)\}', $regexOptions)
  if (-not $metadataMatch.Success) {
    return $null
  }

  $metadataBody = [string]$metadataMatch.Groups['body'].Value
  $cleanMatch = [regex]::Match($metadataBody, '"is_clean"\s*:\s*(?<value>true|false)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if (-not $cleanMatch.Success) {
    return $null
  }

  $modeMatch = [regex]::Match($metadataBody, '"mode"\s*:\s*"(?<value>[^"]*)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  $versionMatch = [regex]::Match($metadataBody, '"version"\s*:\s*(?<value>\d+)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  $slotMatch = [regex]::Match($metadataBody, '"slot_id"\s*:\s*"(?<value>[^"]*)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  $cleanReasonMatch = [regex]::Match($metadataBody, '"clean_reason"\s*:\s*"(?<value>[^"]*)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  $createdAtMatch = [regex]::Match($metadataBody, '"created_at"\s*:\s*"(?<value>[^"]*)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  $lengthMatch = [regex]::Match($metadataBody, '"payload_length"\s*:\s*(?<value>\d+)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  $shaMatch = [regex]::Match($metadataBody, '"payload_sha256"\s*:\s*"(?<value>[0-9a-fA-F]{64})"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

  return @{
    IsClean = ($cleanMatch.Groups['value'].Value.Trim().ToLowerInvariant() -eq 'true')
    Mode = if ($modeMatch.Success) { [string]$modeMatch.Groups['value'].Value } else { '' }
    Version = if ($versionMatch.Success) { [int]$versionMatch.Groups['value'].Value } else { 0 }
    SlotId = if ($slotMatch.Success) { [string]$slotMatch.Groups['value'].Value } else { '' }
    CleanReason = if ($cleanReasonMatch.Success) { [string]$cleanReasonMatch.Groups['value'].Value } else { '' }
    CreatedAt = if ($createdAtMatch.Success) { [string]$createdAtMatch.Groups['value'].Value } else { '' }
    PayloadLength = if ($lengthMatch.Success) { [int]$lengthMatch.Groups['value'].Value } else { -1 }
    PayloadSha256 = if ($shaMatch.Success) { [string]$shaMatch.Groups['value'].Value.ToLowerInvariant() } else { '' }
    HasVerificationFields = ($versionMatch.Success -and $slotMatch.Success -and $lengthMatch.Success -and $shaMatch.Success)
  }
}
function Get-CpaUsageArchivePayloadRawFromArchiveRaw {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $RawJson
  )

  if ([string]::IsNullOrWhiteSpace($RawJson)) {
    return ''
  }

  $normalizedRaw = $RawJson.Trim()
  if ([string]::IsNullOrWhiteSpace($normalizedRaw)) {
    return ''
  }

  $marker = ',"archive_metadata":'
  $markerIndex = $normalizedRaw.LastIndexOf($marker, [System.StringComparison]::Ordinal)
  if ($markerIndex -lt 0) {
    return ''
  }

  if (-not $normalizedRaw.StartsWith('{') -or -not $normalizedRaw.EndsWith('}')) {
    return ''
  }

  return ($normalizedRaw.Substring(0, $markerIndex) + '}')
}

function Get-CpaUsageArchiveSlotIdFromPath {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Path
  )

  $leaf = ''
  try {
    $leaf = [System.IO.Path]::GetFileName($Path)
  }
  catch {
    $leaf = ''
  }

  if ([string]::IsNullOrWhiteSpace($leaf)) {
    return ''
  }

  if ($leaf -match '^usage-archive-(?<slot>\d{8}-\d{4})\.json$') {
    return [string]$matches['slot']
  }

  return ''
}

function Test-CpaUsageArchiveMetadataVerification {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Path,
    [Parameter(Mandatory = $true)]
    [string] $RawJson,
    [Parameter(Mandatory = $true)]
    $Metadata
  )

  $result = @{
    CanTrustFastPath = $false
    VerificationFailed = $false
    Reason = ''
  }

  if ($null -eq $Metadata -or (-not [bool]$Metadata.IsClean)) {
    $result['Reason'] = 'metadata-not-clean'
    return $result
  }

  $version = 0
  try {
    $version = [int]$Metadata.Version
  }
  catch {
    $version = 0
  }

  if ($version -lt 2) {
    $result['Reason'] = 'metadata-verification-not-available'
    return $result
  }

  if (-not [bool]$Metadata.HasVerificationFields) {
    $result['VerificationFailed'] = $true
    $result['Reason'] = 'metadata-verification-fields-missing'
    return $result
  }

  $expectedSlotId = Get-CpaUsageArchiveSlotIdFromPath -Path $Path
  if ([string]::IsNullOrWhiteSpace($expectedSlotId)) {
    $result['VerificationFailed'] = $true
    $result['Reason'] = 'metadata-slot-id-unverifiable'
    return $result
  }

  $actualSlotId = [string]$Metadata.SlotId
  if (-not [string]::Equals($expectedSlotId, $actualSlotId, [System.StringComparison]::OrdinalIgnoreCase)) {
    $result['VerificationFailed'] = $true
    $result['Reason'] = 'metadata-slot-id-mismatch'
    return $result
  }

  $payloadRaw = Get-CpaUsageArchivePayloadRawFromArchiveRaw -RawJson $RawJson
  if ([string]::IsNullOrWhiteSpace($payloadRaw)) {
    $result['VerificationFailed'] = $true
    $result['Reason'] = 'metadata-payload-extract-failed'
    return $result
  }

  $expectedPayloadLength = -1
  try {
    $expectedPayloadLength = [int]$Metadata.PayloadLength
  }
  catch {
    $expectedPayloadLength = -1
  }
  if ($payloadRaw.Length -ne $expectedPayloadLength) {
    $result['VerificationFailed'] = $true
    $result['Reason'] = 'metadata-payload-length-mismatch'
    return $result
  }

  $expectedPayloadSha256 = [string]$Metadata.PayloadSha256
  $actualPayloadSha256 = Get-CpaSha256Hex -Text $payloadRaw
  if (-not [string]::Equals($expectedPayloadSha256, $actualPayloadSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
    $result['VerificationFailed'] = $true
    $result['Reason'] = 'metadata-payload-sha256-mismatch'
    return $result
  }

  $result['CanTrustFastPath'] = $true
  $result['Reason'] = 'metadata-verified-clean'
  return $result
}

function Get-CpaUsageArchiveAssessment {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Path,
    [scriptblock] $TestPathAction,
    [scriptblock] $ReadContentAction,
    [scriptblock] $ParseJsonAction
  )

  $defaultSummary = @{
    Valid = $false
    TotalRequests = 0L
    TotalTokens = 0L
    DetailsCount = 0L
    DayCount = 0
    DayMin = ''
    DayMax = ''
  }

  $exists = $false
  try {
    if ($null -ne $TestPathAction) {
      $exists = [bool](& $TestPathAction $Path)
    }
    else {
      $exists = (Test-Path -Path $Path)
    }
  }
  catch {
    $exists = $false
  }

  $result = @{
    Exists = $exists
    IsDirty = $false
    IsClean = $false
    IsLegacy = $true
    Mode = ''
    Reason = ''
    Summary = $defaultSummary
  }

  if (-not $result.Exists) {
    return $result
  }

  try {
    $raw = ''
    if ($null -ne $ReadContentAction) {
      $raw = [string](& $ReadContentAction $Path)
    }
    else {
      $raw = Get-Content -Path $Path -Raw -Encoding UTF8
    }
    if ($null -eq $raw) { $raw = '' }

    $metadata = Get-CpaUsageArchiveMetadataFromRaw -RawJson $raw
    $verificationFailureReason = ''
    if ($null -ne $metadata -and $metadata.IsClean) {
      $verification = Test-CpaUsageArchiveMetadataVerification -Path $Path -RawJson $raw -Metadata $metadata
      if ($verification.CanTrustFastPath) {
        $result['IsLegacy'] = $false
        $result['Mode'] = [string]$metadata.Mode
        $result['IsDirty'] = $false
        $result['IsClean'] = $true
        $result['Reason'] = [string]$verification.Reason
        return $result
      }

      if ($verification.VerificationFailed) {
        $verificationFailureReason = [string]$verification.Reason
      }
    }

    $export = $null
    if ($null -ne $ParseJsonAction) {
      $export = & $ParseJsonAction $raw
    }
    else {
      $export = Convert-CpaJsonToHashtable -JsonText $raw
    }

    $summary = Get-CpaUsageExportSummary -Export $export
    $result['Summary'] = $summary

    if ($export -is [System.Collections.IDictionary] -and $export.Contains('archive_metadata')) {
      $metadata = $export['archive_metadata']
    }

    if (-not [string]::IsNullOrWhiteSpace($verificationFailureReason)) {
      $verificationFailureMode = ''
      if ($null -ne $metadata) {
        if ($metadata -is [System.Collections.IDictionary]) {
          if ($metadata.Contains('mode')) {
            $verificationFailureMode = [string]$metadata['mode']
          }
          elseif ($metadata.Contains('Mode')) {
            $verificationFailureMode = [string]$metadata['Mode']
          }
        }
        else {
          $modeProp = $metadata.PSObject.Properties['mode']
          if ($null -eq $modeProp) {
            $modeProp = $metadata.PSObject.Properties['Mode']
          }
          if ($null -ne $modeProp) {
            $verificationFailureMode = [string]$modeProp.Value
          }
        }
      }

      $result['IsLegacy'] = $false
      $result['Mode'] = $verificationFailureMode
      $result['IsDirty'] = $true
      $result['IsClean'] = $false
      $result['Reason'] = $verificationFailureReason
      return $result
    }
    if ($null -ne $metadata) {
      $isClean = $false
      $archiveMode = ''
      if ($metadata -is [System.Collections.IDictionary]) {
        if ($metadata.Contains('is_clean')) {
          $isClean = [bool]$metadata['is_clean']
        }
        if ($metadata.Contains('mode')) {
          $archiveMode = [string]$metadata['mode']
        }
      }
      else {
        $metaProp = $metadata.PSObject.Properties['is_clean']
        if ($null -ne $metaProp) {
          $isClean = [bool]$metaProp.Value
        }

        $modeProp = $metadata.PSObject.Properties['mode']
        if ($null -ne $modeProp) {
          $archiveMode = [string]$modeProp.Value
        }
      }

      $result['IsLegacy'] = $false
      $result['Mode'] = $archiveMode
      $result['IsDirty'] = (-not $isClean)
      $result['IsClean'] = $isClean
      $result['Reason'] = if ($isClean) { 'metadata-clean' } else { 'metadata-dirty' }
      return $result
    }

    $looksDirty = (-not $summary.Valid)
    $reason = if ($looksDirty) { 'legacy-invalid' } else { 'legacy-clean' }
    if (-not $looksDirty) {
      if ($summary.DayCount -le 1 -and $summary.TotalRequests -le 100 -and $summary.DetailsCount -le 100) {
        $looksDirty = $true
        $reason = 'legacy-small-regressed-shape'
      }
    }

    $result['IsLegacy'] = $true
    $result['IsDirty'] = $looksDirty
    $result['IsClean'] = (-not $looksDirty)
    $result['Reason'] = $reason
    return $result
  }
  catch {
    $result['IsDirty'] = $true
    $result['IsClean'] = $false
    $result['Reason'] = 'parse-failed'
    return $result
  }
}

function Get-CpaUsageArchivePlan {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $ArchiveDir,
    [datetime] $Now = (Get-Date),
    [ValidateRange(1, 1440)]
    [int] $IntervalMinutes = 10
  )

  if (-not (Test-Path -Path $ArchiveDir)) {
    New-Item -ItemType Directory -Force -Path $ArchiveDir | Out-Null
  }

  $slotId = Get-CpaUsageArchiveSlotId -Now $Now -IntervalMinutes $IntervalMinutes
  $archivePath = Join-Path $ArchiveDir ("usage-archive-{0}.json" -f $slotId)
  $assessment = if (Test-Path -Path $archivePath) { Get-CpaUsageArchiveAssessment -Path $archivePath } else { $null }
  $due = (-not (Test-Path -Path $archivePath))
  if ($null -ne $assessment -and $assessment.IsDirty) {
    $due = $true
  }

  return @{
    Due         = $due
    SlotId      = $slotId
    ArchivePath = $archivePath
    ExistingAssessment = $assessment
  }
}

function Get-CpaUsageArchiveFileInfo {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Path
  )

  $leaf = Split-Path -Leaf $Path
  if ($leaf -notmatch '^usage-archive-(?<slot>\d{8}-\d{4})\.json$') {
    return $null
  }

  try {
    $timestamp = [datetime]::ParseExact($matches['slot'], 'yyyyMMdd-HHmm', [System.Globalization.CultureInfo]::InvariantCulture)
  }
  catch {
    return $null
  }

  return @{
    Path = $Path
    Name = $leaf
    Timestamp = $timestamp
  }
}

function Get-CpaUsageArchiveRetentionMode {
  [CmdletBinding()]
  param(
    $Assessment = $null,
    [Parameter(Mandatory = $true)]
    [datetime] $Timestamp,
    [ValidateRange(1, 1440)]
    [int] $FullCheckpointMinutes = 30
  )

  $mode = ''
  $isLegacy = $true
  if ($null -ne $Assessment) {
    try {
      $mode = [string]$Assessment.Mode
    }
    catch {
      $mode = ''
    }

    try {
      $isLegacy = [bool]$Assessment.IsLegacy
    }
    catch {
      $isLegacy = $true
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($mode)) {
    return $mode.Trim().ToLowerInvariant()
  }

  if ($isLegacy) {
    if (($Timestamp.Minute % $FullCheckpointMinutes) -eq 0) {
      return 'full'
    }
  }

  return 'incremental'
}

function Get-CpaUsageArchiveRetentionBucketKey {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [datetime] $Timestamp,
    [string] $ArchiveMode = 'full',
    [datetime] $Now = (Get-Date)
  )

  $age = $Now - $Timestamp
  if ($age.TotalDays -gt 366) {
    return $null
  }

  if ($age.TotalDays -le 1) {
    return ('slot:{0}' -f $Timestamp.ToString('yyyyMMdd-HHmm'))
  }

  if (-not [string]::Equals($ArchiveMode, 'full', [System.StringComparison]::OrdinalIgnoreCase)) {
    return $null
  }

  if ($age.TotalDays -le 7) {
    return ('day:{0}' -f $Timestamp.ToString('yyyyMMdd'))
  }

  if ($age.TotalDays -le 30) {
    $offsetFromMonday = (([int]$Timestamp.DayOfWeek) + 6) % 7
    $weekStart = $Timestamp.Date.AddDays(-$offsetFromMonday)
    return ('week:{0}' -f $weekStart.ToString('yyyyMMdd'))
  }

  return ('month:{0}' -f $Timestamp.ToString('yyyyMM'))
}

function Get-CpaUsageArchiveRetentionPlan {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $ArchiveDir,
    [datetime] $Now = (Get-Date)
  )

  if (-not (Test-Path -Path $ArchiveDir)) {
    return @{
      KeepFiles = @()
      DeleteFiles = @()
      DirtyFindings = @()
    }
  }

  $parsedEntries = New-Object System.Collections.ArrayList
  $deleteFiles = New-Object System.Collections.ArrayList
  $dirtyFindings = New-Object System.Collections.ArrayList
  foreach ($file in @(Get-ChildItem -Path $ArchiveDir -File -Filter 'usage-archive-*.json' -ErrorAction SilentlyContinue)) {
    $info = Get-CpaUsageArchiveFileInfo -Path $file.FullName
    if ($null -eq $info) {
      [void]$deleteFiles.Add($file.FullName)
      continue
    }

    $assessment = Get-CpaUsageArchiveAssessment -Path $file.FullName
    if ($assessment.IsDirty) {
      [void]$deleteFiles.Add($file.FullName)
      [void]$dirtyFindings.Add(@{
        Path = $file.FullName
        Name = $info.Name
        Reason = [string]$assessment.Reason
        TotalRequests = [int64]$assessment.Summary.TotalRequests
        DayCount = [int]$assessment.Summary.DayCount
        DetailsCount = [int64]$assessment.Summary.DetailsCount
      })
      continue
    }

    $archiveMode = Get-CpaUsageArchiveRetentionMode -Assessment $assessment -Timestamp $info.Timestamp
    $bucketKey = Get-CpaUsageArchiveRetentionBucketKey -Timestamp $info.Timestamp -ArchiveMode $archiveMode -Now $Now
    if ([string]::IsNullOrWhiteSpace($bucketKey)) {
      [void]$deleteFiles.Add($file.FullName)
      continue
    }

    [void]$parsedEntries.Add(@{
      Path = $file.FullName
      Name = $info.Name
      Timestamp = $info.Timestamp
      ArchiveMode = $archiveMode
      BucketKey = $bucketKey
    })
  }

  $keepFiles = New-Object System.Collections.ArrayList
  foreach ($group in @($parsedEntries | Group-Object BucketKey)) {
    $orderedEntries = @($group.Group | Sort-Object @{ Expression = { $_.Timestamp }; Descending = $true }, @{ Expression = { $_.Path }; Descending = $false })
    if ($orderedEntries.Count -gt 0) {
      [void]$keepFiles.Add($orderedEntries[0].Path)
      foreach ($entry in @($orderedEntries | Select-Object -Skip 1)) {
        [void]$deleteFiles.Add($entry.Path)
      }
    }
  }

  return @{
    KeepFiles = @($keepFiles)
    DeleteFiles = @($deleteFiles | Sort-Object -Unique)
    DirtyFindings = @($dirtyFindings)
  }
}

function Invoke-CpaUsageArchiveRetention {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $ArchiveDir,
    [datetime] $Now = (Get-Date)
  )

  if (-not (Test-Path -Path $ArchiveDir)) {
    New-Item -ItemType Directory -Force -Path $ArchiveDir | Out-Null
  }

  $plan = Get-CpaUsageArchiveRetentionPlan -ArchiveDir $ArchiveDir -Now $Now
  $dirtyFindings = @($plan.DirtyFindings)
  $dirtyPathSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($finding in $dirtyFindings) {
    if ($null -eq $finding) { continue }
    $findingPath = [string]$finding.Path
    if ([string]::IsNullOrWhiteSpace($findingPath)) { continue }
    [void]$dirtyPathSet.Add($findingPath)
  }

  $removedCount = 0
  $removedDirtyCount = 0
  foreach ($path in @($plan.DeleteFiles)) {
    try {
      if (Test-Path -Path $path) {
        Remove-Item -Force -Path $path -ErrorAction Stop
        $removedCount++
        if ($dirtyPathSet.Contains([string]$path)) {
          $removedDirtyCount++
        }
      }
    }
    catch {
    }
  }

  return @{
    RemovedFiles = $removedCount
    RemovedDirtyFiles = $removedDirtyCount
    DirtyFindings = @($dirtyFindings)
    KeepFiles = @($plan.KeepFiles)
    DeleteFiles = @($plan.DeleteFiles)
  }
}

function Invoke-CpaUsageArchiveMetadataUpgrade {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $ArchiveDir,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir,
    [datetime] $Now = (Get-Date),
    [ValidateRange(1, 1440)]
    [int] $FullCheckpointMinutes = 30
  )

  if (-not (Test-Path -Path $ArchiveDir)) {
    New-Item -ItemType Directory -Force -Path $ArchiveDir | Out-Null
  }
  if (-not (Test-Path -Path $SessionDir)) {
    New-Item -ItemType Directory -Force -Path $SessionDir | Out-Null
  }

  $upgradedFiles = New-Object System.Collections.ArrayList
  foreach ($file in @(Get-ChildItem -Path $ArchiveDir -File -Filter 'usage-archive-*.json' -ErrorAction SilentlyContinue)) {
    $info = Get-CpaUsageArchiveFileInfo -Path $file.FullName
    if ($null -eq $info) {
      continue
    }

    $raw = ''
    try {
      $raw = Get-Content -Path $file.FullName -Raw -Encoding UTF8
    }
    catch {
      continue
    }
    if ($null -eq $raw) {
      $raw = ''
    }

    $metadata = Get-CpaUsageArchiveMetadataFromRaw -RawJson $raw
    if ($null -ne $metadata) {
      $version = 0
      try {
        $version = [int]$metadata.Version
      }
      catch {
        $version = 0
      }

      if ($version -ge 2 -and [bool]$metadata.HasVerificationFields) {
        continue
      }
      if (-not [bool]$metadata.IsClean) {
        continue
      }
    }

    $assessment = Get-CpaUsageArchiveAssessment -Path $file.FullName
    if (-not $assessment.IsClean) {
      continue
    }

    $assessmentReason = [string]$assessment.Reason
    if (@('metadata-clean', 'legacy-clean') -notcontains $assessmentReason) {
      continue
    }

    $payloadRaw = ''
    if ($null -ne $metadata) {
      $payloadRaw = Get-CpaUsageArchivePayloadRawFromArchiveRaw -RawJson $raw
    }
    if ([string]::IsNullOrWhiteSpace($payloadRaw)) {
      $payloadRaw = $raw.Trim()
    }
    if ([string]::IsNullOrWhiteSpace($payloadRaw) -or (-not $payloadRaw.StartsWith('{')) -or (-not $payloadRaw.EndsWith('}'))) {
      try {
        $payloadExport = Convert-CpaJsonToHashtable -JsonText $raw
        if ($payloadExport -is [System.Collections.IDictionary] -and $payloadExport.Contains('archive_metadata')) {
          [void]$payloadExport.Remove('archive_metadata')
        }
        $payloadRaw = ($payloadExport | ConvertTo-Json -Depth 100 -Compress)
      }
      catch {
        continue
      }
    }

    $slotId = Get-CpaUsageArchiveSlotIdFromPath -Path $file.FullName
    if ([string]::IsNullOrWhiteSpace($slotId)) {
      continue
    }

    $archiveMode = ''
    $cleanReason = ''
    $createdAt = ''
    if ($null -ne $metadata) {
      $archiveMode = [string]$metadata.Mode
      $cleanReason = [string]$metadata.CleanReason
      $createdAt = [string]$metadata.CreatedAt
    }
    if ([string]::IsNullOrWhiteSpace($archiveMode)) {
      $archiveMode = Get-CpaUsageArchiveRetentionMode -Assessment $assessment -Timestamp $info.Timestamp -FullCheckpointMinutes $FullCheckpointMinutes
    }
    if ([string]::IsNullOrWhiteSpace($cleanReason)) {
      $cleanReason = if ([string]::Equals($assessmentReason, 'metadata-clean', [System.StringComparison]::OrdinalIgnoreCase)) { 'legacy-metadata-upgraded' } else { 'legacy-clean-upgraded' }
    }

    $upgradedRaw = New-CpaUsageArchiveRawFromPayloadRaw -PayloadRaw $payloadRaw -SlotId $slotId -Mode $archiveMode -IsClean -CleanReason $cleanReason -CreatedAt $createdAt
    Write-CpaAtomicFile -Content $upgradedRaw -DestinationPath $file.FullName -SessionDir $SessionDir
    [void]$upgradedFiles.Add($file.FullName)
  }

  return @{
    UpgradedArchiveCount = $upgradedFiles.Count
    UpgradedArchiveFiles = @($upgradedFiles)
  }
}

function Invoke-CpaUsageDirectoryCleanup {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $UsageDir,
    [datetime] $Now = (Get-Date),
    [string] $SessionDir = ''
  )

  if (-not (Test-Path -Path $UsageDir)) {
    New-Item -ItemType Directory -Force -Path $UsageDir | Out-Null
  }

  $cleanupSessionDir = $SessionDir
  $createdCleanupSessionDir = $false
  if ([string]::IsNullOrWhiteSpace($cleanupSessionDir)) {
    $repoRoot = Split-Path -Parent $UsageDir
    if ([string]::IsNullOrWhiteSpace($repoRoot)) {
      $repoRoot = $UsageDir
    }
    $cleanupSessionDir = New-CpaCodexSessionDir -RepoRoot $repoRoot -Purpose 'usage-cleanup'
    $createdCleanupSessionDir = $true
  }
  elseif (-not (Test-Path -Path $cleanupSessionDir)) {
    New-Item -ItemType Directory -Force -Path $cleanupSessionDir | Out-Null
  }

  try {
    $archiveDir = Join-Path $UsageDir '归档'
    if (-not (Test-Path -Path $archiveDir)) {
      New-Item -ItemType Directory -Force -Path $archiveDir | Out-Null
    }

    $removedRootFiles = 0
    foreach ($pattern in @('usage-export-*.json', 'usage-latest.before-restore-*.json')) {
      foreach ($file in @(Get-ChildItem -Path $UsageDir -File -Filter $pattern -ErrorAction SilentlyContinue)) {
        try {
          Remove-Item -Force -Path $file.FullName -ErrorAction Stop
          $removedRootFiles++
        }
        catch {
        }
      }
    }

    $removedBackupDirs = 0
    $backupDir = Join-Path $UsageDir 'usage-backups'
    if (Test-Path -Path $backupDir) {
      try {
        Remove-Item -Recurse -Force -Path $backupDir -ErrorAction Stop
        $removedBackupDirs++
      }
      catch {
      }
    }

    $removedArchiveNonArchiveFiles = 0
    foreach ($file in @(Get-ChildItem -Path $archiveDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'usage-archive-*.json' })) {
      try {
        Remove-Item -Force -Path $file.FullName -ErrorAction Stop
        $removedArchiveNonArchiveFiles++
      }
      catch {
      }
    }

    $upgradeResult = Invoke-CpaUsageArchiveMetadataUpgrade -ArchiveDir $archiveDir -SessionDir $cleanupSessionDir -Now $Now
    $archiveRetentionResult = Invoke-CpaUsageArchiveRetention -ArchiveDir $archiveDir -Now $Now
    return @{
      RemovedRootFiles = $removedRootFiles
      RemovedBackupDirs = $removedBackupDirs
      RemovedArchiveNonArchiveFiles = $removedArchiveNonArchiveFiles
      RemovedArchiveFiles = $archiveRetentionResult.RemovedFiles
      RemovedDirtyArchiveFiles = $archiveRetentionResult.RemovedDirtyFiles
      DirtyArchiveFindings = @($archiveRetentionResult.DirtyFindings)
      KeepArchiveFiles = @($archiveRetentionResult.KeepFiles)
      UpgradedArchiveCount = [int]$upgradeResult.UpgradedArchiveCount
      UpgradedArchiveFiles = @($upgradeResult.UpgradedArchiveFiles)
    }
  }
  finally {
    if ($createdCleanupSessionDir -and (Test-Path -Path $cleanupSessionDir)) {
      Remove-Item -Recurse -Force -Path $cleanupSessionDir
    }
  }
}
function Get-CpaUsageRehydratePlan {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $PreviousSummary,
    [Parameter(Mandatory = $true)]
    $CurrentSummary,
    [switch] $HasLocalBaseline,
    [object] $LastAttemptAt = $null,
    [datetimeoffset] $Now = ([datetimeoffset](Get-Date)),
    [ValidateRange(1, 3600)]
    [int] $CooldownSeconds = 60
  )

  $regression = Test-CpaUsageExportRegression -PreviousSummary $PreviousSummary -CurrentSummary $CurrentSummary
  $cooldownActive = $false
  if ($null -ne $LastAttemptAt) {
    try {
      $lastAttemptDto = [datetimeoffset]$LastAttemptAt
      $cooldownActive = (($Now - $lastAttemptDto).TotalSeconds -lt $CooldownSeconds)
    }
    catch {
      $cooldownActive = $false
    }
  }

  return @{
    Regression = $regression
    CooldownActive = $cooldownActive
    ShouldRehydrate = ([bool]$HasLocalBaseline -and $regression.IsRegression -and (-not $cooldownActive))
  }
}
function Test-CpaUsageSummaryHasMeaningfulData {
  [CmdletBinding()]
  param(
    $Summary
  )

  if ($null -eq $Summary) {
    return $false
  }

  try {
    if (-not [bool]$Summary.Valid) {
      return $false
    }
  }
  catch {
    return $false
  }

  return (
    [int64]$Summary.TotalRequests -gt 0 -or
    [int64]$Summary.TotalTokens -gt 0 -or
    [int64]$Summary.DetailsCount -gt 0 -or
    [int]$Summary.DayCount -gt 0
  )
}

function Get-CpaUsageLatestAutoRepairPlan {
  [CmdletBinding()]
  param(
    $CurrentSummary = $null,
    $ServiceSummary = $null,
    $BestSnapshotSummary = $null,
    [switch] $HasBusinessLogs
  )

  if ($null -ne $CurrentSummary -and [bool]$CurrentSummary.Valid) {
    return @{
      ShouldRepair = $false
      CanRepair = $false
      PreferredSource = 'current'
      ShouldImportSnapshotToService = $false
      ShouldReplayLogsToService = $false
      Reason = 'current-valid'
    }
  }

  $serviceUsable = Test-CpaUsageSummaryHasMeaningfulData -Summary $ServiceSummary
  $snapshotUsable = Test-CpaUsageSummaryHasMeaningfulData -Summary $BestSnapshotSummary

  if ($serviceUsable -and $snapshotUsable) {
    $serviceRegression = Test-CpaUsageExportRegression -PreviousSummary $BestSnapshotSummary -CurrentSummary $ServiceSummary
    if (-not $serviceRegression.IsRegression) {
      return @{
        ShouldRepair = $true
        CanRepair = $true
        PreferredSource = 'service-export'
        ShouldImportSnapshotToService = $false
        ShouldReplayLogsToService = $false
        Reason = 'service-healthy'
      }
    }
  }

  if ($snapshotUsable) {
    return @{
      ShouldRepair = $true
      CanRepair = $true
      PreferredSource = if ($HasBusinessLogs) { 'snapshot+logs' } else { 'snapshot' }
      ShouldImportSnapshotToService = $true
      ShouldReplayLogsToService = [bool]$HasBusinessLogs
      Reason = if ($serviceUsable) { 'service-regressed-below-snapshot' } else { 'no-usable-service-baseline' }
    }
  }

  if ($serviceUsable) {
    return @{
      ShouldRepair = $true
      CanRepair = $true
      PreferredSource = 'service-export'
      ShouldImportSnapshotToService = $false
      ShouldReplayLogsToService = $false
      Reason = 'service-only-baseline'
    }
  }

  return @{
    ShouldRepair = $true
    CanRepair = $false
    PreferredSource = 'none'
    ShouldImportSnapshotToService = $false
    ShouldReplayLogsToService = $false
    Reason = 'no-repair-source'
  }
}

function Convert-CpaUsageLogLineToRecord {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Line
  )

  if ([string]::IsNullOrWhiteSpace($Line)) {
    return $null
  }

  $pattern = '^\[(?<day>\d{4}-\d{2}-\d{2})\s(?<clock>\d{2}:\d{2}:\d{2})\].*?\]\s+(?<code>\d{3})\s+\|.*?\|\s+(?<method>[A-Z]+)\s+"(?<path>[^"]+)"'
  if ($Line -notmatch $pattern) {
    return $null
  }

  $path = [string]$matches['path']
  $allowedPaths = @('/v1/chat/completions', '/v1/responses', '/v1/messages', '/v1/embeddings')
  if ($allowedPaths -notcontains $path) {
    return $null
  }

  $dateTimeText = ('{0} {1}' -f $matches['day'], $matches['clock'])
  $parsed = [datetime]::ParseExact($dateTimeText, 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
  $offset = [System.TimeZoneInfo]::Local.GetUtcOffset($parsed)
  $dto = [datetimeoffset]::new($parsed, $offset)
  $statusCode = [int]$matches['code']

  return @{
    Day        = [string]$matches['day']
    Hour       = $parsed.ToString('HH')
    Timestamp  = $dto.ToString('yyyy-MM-ddTHH:mm:sszzz')
    StatusCode = $statusCode
    Failed     = ($statusCode -lt 200 -or $statusCode -ge 400)
    Path       = $path
    Method     = [string]$matches['method']
  }
}

function New-CpaUsageRecoveryExportFromLogLines {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $BaseExport,
    [Parameter(Mandatory = $true)]
    [string[]] $LogLines,
    [string] $RecoveredApiName = 'recovered-log',
    [string] $RecoveredModelName = 'recovered-from-main-log'
  )

  function Get-NodeValue {
    param(
      [Parameter(Mandatory = $true)] $Object,
      [Parameter(Mandatory = $true)] [string] $Key
    )

    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
      if ($Object.Contains($Key)) { return $Object[$Key] }
      return $null
    }

    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $null
  }

  $existingDays = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  $usage = Get-NodeValue -Object $BaseExport -Key 'usage'
  $requestsByDay = Get-NodeValue -Object $usage -Key 'requests_by_day'
  if ($requestsByDay -is [System.Collections.IDictionary]) {
    foreach ($k in $requestsByDay.Keys) {
      [void]$existingDays.Add([string]$k)
    }
  }
  elseif ($null -ne $requestsByDay) {
    foreach ($k in $requestsByDay.PSObject.Properties.Name) {
      [void]$existingDays.Add([string]$k)
    }
  }

  $details = New-Object System.Collections.ArrayList
  $requestsByDayRecovered = @{}
  $requestsByHourRecovered = @{}
  $tokensByDayRecovered = @{}
  $tokensByHourRecovered = @{}
  $successCount = 0L
  $failureCount = 0L

  foreach ($line in $LogLines) {
    $record = Convert-CpaUsageLogLineToRecord -Line $line
    if ($null -eq $record) {
      continue
    }

    if ($existingDays.Contains([string]$record.Day)) {
      continue
    }

    if (-not $requestsByDayRecovered.ContainsKey($record.Day)) { $requestsByDayRecovered[$record.Day] = 0L }
    if (-not $requestsByHourRecovered.ContainsKey($record.Hour)) { $requestsByHourRecovered[$record.Hour] = 0L }
    if (-not $tokensByDayRecovered.ContainsKey($record.Day)) { $tokensByDayRecovered[$record.Day] = 0L }
    if (-not $tokensByHourRecovered.ContainsKey($record.Hour)) { $tokensByHourRecovered[$record.Hour] = 0L }

    $requestsByDayRecovered[$record.Day]++
    $requestsByHourRecovered[$record.Hour]++

    if ($record.Failed) {
      $failureCount++
    }
    else {
      $successCount++
    }

    [void]$details.Add(@{
      timestamp = [string]$record.Timestamp
      source = $RecoveredApiName
      auth_index = 'recovered-from-main-log'
      tokens = @{
        input_tokens = 0
        output_tokens = 0
        reasoning_tokens = 0
        cached_tokens = 0
        total_tokens = 0
      }
      failed = [bool]$record.Failed
    })
  }

  if ($details.Count -eq 0) {
    return $null
  }

  return @{
    version = if ($null -ne $BaseExport -and $BaseExport.ContainsKey('version')) { $BaseExport.version } else { 1 }
    exported_at = (Get-Date).ToString('o')
    usage = @{
      total_requests = [int64]$details.Count
      success_count = $successCount
      failure_count = $failureCount
      total_tokens = 0L
      apis = @{
        $RecoveredApiName = @{
          total_requests = [int64]$details.Count
          total_tokens = 0L
          models = @{
            $RecoveredModelName = @{
              total_requests = [int64]$details.Count
              total_tokens = 0L
              details = @($details)
            }
          }
        }
      }
      requests_by_day = $requestsByDayRecovered
      requests_by_hour = $requestsByHourRecovered
      tokens_by_day = $tokensByDayRecovered
      tokens_by_hour = $tokensByHourRecovered
    }
  }
}

function New-CpaUsageDeltaExportSinceTimestamp {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    $Export,
    [Parameter(Mandatory = $true)]
    [datetimeoffset] $Since
  )

  function Get-NodeValue {
    param(
      [Parameter(Mandatory = $true)] $Object,
      [Parameter(Mandatory = $true)] [string] $Key
    )

    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
      if ($Object.Contains($Key)) { return $Object[$Key] }
      return $null
    }

    $prop = $Object.PSObject.Properties[$Key]
    if ($null -ne $prop) { return $prop.Value }
    return $null
  }

  function Get-ChildEntries {
    param($Node)

    $entries = @()
    if ($null -eq $Node) { return $entries }
    if ($Node -is [System.Collections.IDictionary]) {
      foreach ($key in $Node.Keys) {
        $entries += [pscustomobject]@{ Name = [string]$key; Value = $Node[$key] }
      }
      return $entries
    }

    foreach ($prop in $Node.PSObject.Properties) {
      $entries += [pscustomobject]@{ Name = [string]$prop.Name; Value = $prop.Value }
    }
    return $entries
  }

  $usage = Get-NodeValue -Object $Export -Key 'usage'
  $apiBuckets = @{}
  $requestsByDay = @{}
  $requestsByHour = @{}
  $tokensByDay = @{}
  $tokensByHour = @{}
  $totalRequests = 0L
  $successCount = 0L
  $failureCount = 0L
  $totalTokens = 0L

  foreach ($apiEntry in (Get-ChildEntries -Node (Get-NodeValue -Object $usage -Key 'apis'))) {
    foreach ($modelEntry in (Get-ChildEntries -Node (Get-NodeValue -Object $apiEntry.Value -Key 'models'))) {
      $details = Get-NodeValue -Object $modelEntry.Value -Key 'details'
      if ($null -eq $details) {
        continue
      }

      $newDetails = New-Object System.Collections.ArrayList
      $modelRequests = 0L
      $modelTokens = 0L

      foreach ($detail in @($details)) {
        $timestampValue = Get-NodeValue -Object $detail -Key 'timestamp'
        if ($null -eq $timestampValue) {
          continue
        }

        $dto = Convert-CpaUsageTimestampToDateTimeOffset -Timestamp ([string]$timestampValue)
        if ($dto -le $Since) {
          continue
        }

        $tokens = Get-NodeValue -Object $detail -Key 'tokens'
        $detailTokens = Get-CpaUsageDetailTotalTokens -Tokens $tokens
        $localTime = $dto.ToLocalTime()
        $dayKey = $localTime.ToString('yyyy-MM-dd')
        $hourKey = $localTime.ToString('HH')
        $failed = [bool](Get-NodeValue -Object $detail -Key 'failed')

        [void]$newDetails.Add($detail)
        $modelRequests++
        $modelTokens += $detailTokens
        $totalRequests++
        $totalTokens += $detailTokens

        if ($failed) { $failureCount++ } else { $successCount++ }
        if (-not $requestsByDay.ContainsKey($dayKey)) { $requestsByDay[$dayKey] = 0L }
        if (-not $requestsByHour.ContainsKey($hourKey)) { $requestsByHour[$hourKey] = 0L }
        if (-not $tokensByDay.ContainsKey($dayKey)) { $tokensByDay[$dayKey] = 0L }
        if (-not $tokensByHour.ContainsKey($hourKey)) { $tokensByHour[$hourKey] = 0L }
        $requestsByDay[$dayKey]++
        $requestsByHour[$hourKey]++
        $tokensByDay[$dayKey] += $detailTokens
        $tokensByHour[$hourKey] += $detailTokens
      }

      if ($newDetails.Count -eq 0) {
        continue
      }

      if (-not $apiBuckets.ContainsKey($apiEntry.Name)) {
        $apiBuckets[$apiEntry.Name] = @{
          total_requests = 0L
          total_tokens = 0L
          models = @{}
        }
      }

      $apiBuckets[$apiEntry.Name].total_requests += $modelRequests
      $apiBuckets[$apiEntry.Name].total_tokens += $modelTokens
      $apiBuckets[$apiEntry.Name].models[$modelEntry.Name] = @{
        total_requests = $modelRequests
        total_tokens = $modelTokens
        details = @($newDetails)
      }
    }
  }

  if ($totalRequests -eq 0) {
    return $null
  }

  $version = 1
  if ($null -ne $Export) {
    if ($Export -is [System.Collections.IDictionary]) {
      if ($Export.ContainsKey('version')) { $version = [int]$Export['version'] }
    }
    elseif ($null -ne $Export.PSObject.Properties['version']) {
      $version = [int]$Export.version
    }
  }

  return @{
    version = $version
    exported_at = (Get-Date).ToString('o')
    usage = @{
      total_requests = $totalRequests
      success_count = $successCount
      failure_count = $failureCount
      total_tokens = $totalTokens
      apis = $apiBuckets
      requests_by_day = $requestsByDay
      requests_by_hour = $requestsByHour
      tokens_by_day = $tokensByDay
      tokens_by_hour = $tokensByHour
    }
  }
}
function Write-CpaAtomicFile {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string] $Content,
    [Parameter(Mandatory = $true)]
    [string] $DestinationPath,
    [Parameter(Mandatory = $true)]
    [string] $SessionDir
  )

  $destDir = Split-Path -Parent $DestinationPath
  if ($destDir -and -not (Test-Path -Path $destDir)) {
    New-Item -ItemType Directory -Force -Path $destDir | Out-Null
  }

  if (-not (Test-Path -Path $SessionDir)) {
    New-Item -ItemType Directory -Force -Path $SessionDir | Out-Null
  }

  $tmpName = "atomic-{0}.tmp" -f ([Guid]::NewGuid().ToString('N'))
  $tmpPath = Join-Path $SessionDir $tmpName
  $backupPath = Join-Path $SessionDir ("backup-{0}.bak" -f ([Guid]::NewGuid().ToString('N')))

  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  try {
    [System.IO.File]::WriteAllText($tmpPath, $Content, $utf8NoBom)

    if (Test-Path -Path $DestinationPath) {
      # File.Replace 在 Windows 上可实现近似原子替换；备份文件放在 sessionDir，完成后立即删除。
      [System.IO.File]::Replace($tmpPath, $DestinationPath, $backupPath, $true)
      if (Test-Path -Path $backupPath) {
        Remove-Item -Force -Path $backupPath
      }
    }
    else {
      [System.IO.File]::Move($tmpPath, $DestinationPath)
    }
  }
  finally {
    if (Test-Path -Path $tmpPath) {
      Remove-Item -Force -Path $tmpPath
    }
  }
}
