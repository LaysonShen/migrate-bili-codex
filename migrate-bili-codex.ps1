#requires -Version 7.0
<#
.SYNOPSIS
    Migrate the Codex -> billion-context -> CC Switch setup to another device.

.DESCRIPTION
    This script is idempotent. It can:
      * verify the SHA-256 integrity manifest shipped with this repository;
      * install billion-context when it is missing;
      * merge the local CC Switch route into the bili configuration;
      * point Codex's custom provider at the local bili proxy;
      * register a per-user login startup entry (Windows/macOS/Linux);
      * start bili and verify its health endpoint.

    It never reads, copies, prints, or stores API keys. Codex authentication and
    CC Switch credentials must be configured separately on the target device.

.PARAMETER BiliPort
    Local bili proxy port. Default: 8787.

.PARAMETER CCSwitchPort
    Local CC Switch port. Default: 15721.

.PARAMETER CCSwitchBaseUrl
    Full CC Switch origin. Overrides CCSwitchPort when supplied.

.PARAMETER ModelContext
    Conservative context window used by bili for compression. Default: 800000.

.PARAMETER ModelOutput
    Output headroom written for explicitly declared model overrides. Default: 32000.

.PARAMETER Models
    Optional model ids to declare explicitly. When omitted, bili uses the
    route-level context limit and leaves any existing per-model table alone.

.PARAMETER UpstreamProtocol
    Wire protocol expected by the CC Switch upstream: Auto, Responses, OpenAI,
    Anthropic, or Google. Auto lets bili infer the protocol from the request
    path and removes a protocol override previously written for this route.

.PARAMETER CodexHome
    Codex home directory. Defaults to $env:CODEX_HOME or ~/.codex.

.PARAMETER BiliConfigPath
    bili JSON configuration path. Defaults to the XDG-style config location:
    $XDG_CONFIG_HOME/billion-context/billion-context.json or
    ~/.config/billion-context/billion-context.json.

.PARAMETER BiliCommand
    Explicit path to the bili executable. Auto-detected otherwise.

.PARAMETER Startup
    Login startup mechanism: Auto, Windows, MacOS, Linux, or None.
    Auto selects the current operating system. Default: Auto.

.PARAMETER SkipInstall
    Fail instead of installing billion-context when bili is missing.

.PARAMETER NoStart
    Configure files and startup registration without starting the proxy now.

.PARAMETER NoCodexEdit
    Leave ~/.codex/config.toml untouched.

.PARAMETER SkipIntegrityCheck
    Skip SHA256SUMS verification. Intended for development only.

.PARAMETER UpdateManifest
    Recompute SHA256SUMS for the distributable files and exit.

.PARAMETER VerifyOnly
    Verify SHA256SUMS and exit without changing the machine.

.EXAMPLE
    pwsh -File ./migrate-bili-codex.ps1

.EXAMPLE
    pwsh -File ./migrate-bili-codex.ps1 -CCSwitchPort 15721 -ModelContext 131072

.EXAMPLE
    pwsh -File ./migrate-bili-codex.ps1 -CodexHome /home/me/.codex -Startup Linux

.EXAMPLE
    pwsh -File ./migrate-bili-codex.ps1 -UpstreamProtocol Anthropic -Models claude-sonnet-4-5
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 65535)]
    [int]$BiliPort = 8787,

    [ValidateRange(1, 65535)]
    [int]$CCSwitchPort = 15721,

    [string]$CCSwitchBaseUrl,

    [ValidateSet('Auto', 'Responses', 'OpenAI', 'Anthropic', 'Google')]
    [string]$UpstreamProtocol = 'Auto',

    [ValidateRange(1024, 10000000)]
    [int]$ModelContext = 800000,

    [ValidateRange(1, 1000000)]
    [int]$ModelOutput = 32000,

    [string[]]$Models = @(),

    [string]$CodexHome,

    [string]$BiliConfigPath,

    [string]$BiliCommand,

    [ValidateSet('Auto', 'Windows', 'MacOS', 'Linux', 'None')]
    [string]$Startup = 'Auto',

    [switch]$SkipInstall,
    [switch]$NoStart,
    [switch]$NoCodexEdit,
    [switch]$SkipIntegrityCheck,
    [switch]$UpdateManifest,
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Ok([string]$Message) {
    Write-Host "    OK  $Message" -ForegroundColor Green
}

function Write-Note([string]$Message) {
    Write-Host "    ..  $Message" -ForegroundColor DarkGray
}

function Write-Warn2([string]$Message) {
    Write-Warning $Message
}

function Get-PlatformName {
    if ($IsWindows) { return 'Windows' }
    if ($IsMacOS) { return 'MacOS' }
    if ($IsLinux) { return 'Linux' }
    return 'Unknown'
}

function Get-ManifestEntries {
    $manifest = Join-Path $PSScriptRoot 'SHA256SUMS'
    if (-not (Test-Path -LiteralPath $manifest)) { return @() }

    $entries = @()
    $lineNo = 0
    foreach ($line in Get-Content -LiteralPath $manifest) {
        $lineNo++
        if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
        if ($line -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$') {
            throw "Invalid SHA256SUMS line ${lineNo}: $line"
        }
        $entries += [pscustomobject]@{ Hash = $matches[1].ToLowerInvariant(); File = $matches[2] }
    }
    return $entries
}

function Test-DistributionIntegrity {
    if ($SkipIntegrityCheck) {
        Write-Warn2 'SHA-256 integrity verification skipped (-SkipIntegrityCheck).'
        return
    }

    $entries = @(Get-ManifestEntries)
    if ($entries.Count -eq 0) {
        Write-Warn2 'SHA256SUMS is absent or empty; integrity verification skipped.'
        return
    }

    foreach ($entry in $entries) {
        $file = Join-Path $PSScriptRoot $entry.File
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Integrity manifest names a missing file: $($entry.File)"
        }
        $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $entry.Hash) {
            throw "SHA-256 mismatch for $($entry.File). Expected $($entry.Hash), got $actual."
        }
    }
    Write-Ok "SHA-256 integrity verified for $($entries.Count) file(s)."
}

function Update-DistributionManifest {
    $names = @('migrate-bili-codex.ps1', 'README.md', 'LICENSE', 'THIRD_PARTY_NOTICES.md')
    $lines = @('# SHA-256 integrity manifest. This is a digest, not encryption.')
    foreach ($name in $names) {
        $file = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        $lines += "$hash  $name"
    }
    $target = Join-Path $PSScriptRoot 'SHA256SUMS'
    [System.IO.File]::WriteAllLines($target, $lines, [System.Text.UTF8Encoding]::new($false))
    Write-Ok "Wrote $target"
}

function Backup-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = "$Path.bak-$stamp"
    Copy-Item -LiteralPath $Path -Destination $backup -Force
    return $backup
}

function Read-JsonHashtable([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @{} }
    $raw = Get-Content -LiteralPath $Path -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
    try {
        return $raw | ConvertFrom-Json -AsHashtable
    } catch {
        throw "Cannot parse JSON at ${Path}: $($_.Exception.Message)"
    }
}

function Write-JsonFile([string]$Path, [hashtable]$Value) {
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $json = $Value | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($Path, $json + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
}

function Resolve-BiliCommand {
    if ($BiliCommand) {
        if (Test-Path -LiteralPath $BiliCommand -PathType Leaf) {
            return (Resolve-Path -LiteralPath $BiliCommand).Path
        }
        return $BiliCommand
    }

    $cmd = Get-Command bili -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }

    if ($IsWindows -and $env:APPDATA) {
        $candidate = Join-Path $env:APPDATA 'npm\bili.cmd'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    return $null
}

function Ensure-Bili {
    $resolved = Resolve-BiliCommand
    if ($resolved) { return $resolved }

    if ($SkipInstall) {
        throw 'bili was not found. Install billion-context or pass -BiliCommand.'
    }

    $npm = Get-Command npm -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $npm) {
        throw 'npm was not found. Install Node.js 20+ first, then rerun this script.'
    }

    Write-Step 'Installing billion-context globally'
    & $npm.Source install -g billion-context@latest
    if ($LASTEXITCODE -ne 0) {
        throw "npm install failed with exit code $LASTEXITCODE. You may need to fix npm permissions."
    }

    $resolved = Resolve-BiliCommand
    if (-not $resolved) { throw 'billion-context installed, but bili is still not discoverable.' }
    return $resolved
}

function Write-BiliConfiguration {
    $existing = Read-JsonHashtable $BiliConfigPath
    $backup = Backup-File $BiliConfigPath

    if (-not $existing.ContainsKey('providers') -or $null -eq $existing.providers) {
        $existing.providers = @{}
    }

    $routeKey = $CCSwitchBaseUrl.TrimEnd('/')
    if (-not $existing.providers.ContainsKey($routeKey) -or $null -eq $existing.providers[$routeKey]) {
        $existing.providers[$routeKey] = @{}
    }
    $route = $existing.providers[$routeKey]

    $protocolValue = switch ($UpstreamProtocol) {
        'Responses' { 'responses' }
        'OpenAI'    { 'openai' }
        'Anthropic' { 'anthropic' }
        'Google'    { 'google' }
        default     { $null }
    }
    if ($protocolValue) {
        $route.protocol = $protocolValue
    } elseif ($route.ContainsKey('protocol')) {
        $route.Remove('protocol')
    }

    $modelList = @($Models | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() } | Select-Object -Unique)
    if ($modelList.Count -gt 0) {
        if (-not $route.ContainsKey('models') -or $null -eq $route.models) { $route.models = @{} }
        foreach ($model in $modelList) {
            $route.models[$model] = @{
                context = $ModelContext
                output  = $ModelOutput
            }
        }
    }

    if (-not $route.ContainsKey('compress') -or $null -eq $route.compress) { $route.compress = @{} }
    $route.compress.modelContextLimit = $ModelContext
    $route.compress.maxContextLimit = '80%'
    $route.compress.emergencyThresholdPercent = '92%'
    $route.compress.preserveRecentTokens = 60000

    if (-not $existing.ContainsKey('compress') -or $null -eq $existing.compress) { $existing.compress = @{} }
    $existing.compress.nudgeGrowthTokens = 30000
    $existing.compress.maxContextLimit = '80%'
    $existing.compress.emergencyThresholdPercent = '92%'

    if (-not $existing.ContainsKey('codexCompact')) { $existing.codexCompact = 'intercept' }

    Write-JsonFile $BiliConfigPath $existing
    if ($backup) { Write-Ok "bili config backed up to $backup" }
    Write-Ok "bili config written to $BiliConfigPath"
}

function Update-CodexConfiguration {
    $path = Join-Path $CodexHome 'config.toml'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Codex config not found: $path. Start Codex once, or pass -CodexHome."
    }

    $backup = Backup-File $path
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in Get-Content -LiteralPath $path) { $lines.Add([string]$line) }

    $inCustom = $false
    $customStart = -1
    $baseUrlIndex = -1
    $customEnd = $lines.Count

    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -match '^\s*\[([^\]]+)\]\s*$') {
            $section = $matches[1]
            if ($inCustom) { $customEnd = $i; break }
            if ($section -eq 'model_providers.custom') {
                $inCustom = $true
                $customStart = $i
            }
            continue
        }
        if ($inCustom -and $line -match '^\s*base_url\s*=') { $baseUrlIndex = $i }
    }

    $baseUrlLine = 'base_url = "' + $CodexBaseUrl + '"'

    if ($baseUrlIndex -ge 0) {
        $lines[$baseUrlIndex] = $baseUrlLine
    } elseif ($customStart -ge 0) {
        $insertAt = $customStart + 1
        $lines.Insert($insertAt, $baseUrlLine)
    } else {
        if ($lines.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($lines[$lines.Count - 1])) { $lines.Add('') }
        $lines.Add('[model_providers.custom]')
        $lines.Add('name = "OpenAI"')
        $lines.Add($baseUrlLine)
        $lines.Add('wire_api = "responses"')
        $lines.Add('requires_openai_auth = false')
        Write-Warn2 'Created [model_providers.custom]. Configure its authentication in Codex before use.'
    }

    $hasModelProvider = $false
    foreach ($line in $lines) {
        if ($line -match '^\s*model_provider\s*=\s*"custom"\s*$') { $hasModelProvider = $true; break }
        if ($line -match '^\s*\[') { break }
    }
    if (-not $hasModelProvider) {
        Write-Warn2 'Top-level model_provider is not explicitly "custom"; verify Codex is using the custom provider.'
    }

    [System.IO.File]::WriteAllLines($path, $lines, [System.Text.UTF8Encoding]::new($false))
    if ($backup) { Write-Ok "Codex config backed up to $backup" }
    Write-Ok "Codex custom provider now points to $CodexBaseUrl"
}

function Write-StartupLauncher {
    $dir = Split-Path -Parent $BiliConfigPath
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $launcher = Join-Path $dir 'start-bili.ps1'

    $health = "$BiliBaseUrl/__bili/health"
    $biliForScript = $script:BiliPath.Replace("'", "''")
    $configForScript = $BiliConfigPath.Replace("'", "''")

    $lines = @(
        '$ErrorActionPreference = "Continue"',
        "`$health = '$health'",
        "`$bili = '$biliForScript'",
        "`$config = '$configForScript'",
        'if (-not (Test-Path -LiteralPath $bili)) { throw "bili not found at $bili" }',
        '$logDir = Split-Path -Parent $config',
        '$supervisorLog = Join-Path $logDir ''supervisor.log''',
        'New-Item -ItemType Directory -Path $logDir -Force | Out-Null',
        'function Write-SupervisorLog([string]$Message) {',
        '    $line = "{0} {1}" -f (Get-Date -Format ''yyyy-MM-ddTHH:mm:ss.fff''), $Message',
        '    Add-Content -LiteralPath $supervisorLog -Value $line',
        '}',
        'function Test-BiliHealth {',
        '    try {',
        '        $r = Invoke-RestMethod -Uri $health -TimeoutSec 2',
        '        return [bool]$r.ok',
        '    } catch {',
        '        return $false',
        '    }',
        '}',
        'if (Test-Path -LiteralPath $supervisorLog) {',
        '    $item = Get-Item -LiteralPath $supervisorLog',
        '    if ($item.Length -gt 5MB) {',
        '        Move-Item -LiteralPath $supervisorLog -Destination ($supervisorLog + ''.1'') -Force',
        '    }',
        '}',
        '$consecutiveShortRuns = 0',
        'while ($true) {',
        '    if (Test-BiliHealth) {',
        '        Start-Sleep -Seconds 10',
        '        continue',
        '    }',
        '    $startedAt = Get-Date',
        '    Write-SupervisorLog "starting bili (short-run streak: $consecutiveShortRuns)"',
        '    try {',
        "        & `$bili start --port $BiliPort --no-auto-update -c `$config",
        '        Write-SupervisorLog "bili exited with code $LASTEXITCODE"',
        '    } catch {',
        '        Write-SupervisorLog ("bili launch failed: " + $_.Exception.Message)',
        '    }',
        '    $runtime = ((Get-Date) - $startedAt).TotalSeconds',
        '    if ($runtime -lt 60) { $consecutiveShortRuns++ } else { $consecutiveShortRuns = 0 }',
        '    $delay = [int][Math]::Min(60, 5 * [Math]::Max(1, $consecutiveShortRuns))',
        '    Write-SupervisorLog "restarting in $delay seconds (last runtime: $([Math]::Round($runtime))s)"',
        '    Start-Sleep -Seconds $delay',
        '}'
    )

    [System.IO.File]::WriteAllLines($launcher, $lines, [System.Text.UTF8Encoding]::new($false))
    Write-Ok "Startup launcher written to $launcher"
    return $launcher
}

function Install-StartupWindows([string]$Launcher) {
    $taskName = 'BillionContextProxy'
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $powershell -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $Launcher)
    $userId = "$env:USERDOMAIN\$env:USERNAME"
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $userId
    $principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Start billion-context proxy for Codex at user logon' -Force | Out-Null
    Write-Ok "Windows scheduled task registered: $taskName"
    return 'Windows scheduled task BillionContextProxy'
}

function Install-StartupMacOS([string]$Launcher) {
    $label = 'io.github.laysonshen.migrate-bili-codex'
    $dir = Join-Path $HOME 'Library/LaunchAgents'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $plist = Join-Path $dir "$label.plist"
    Backup-File $plist | Out-Null
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $xmlLauncher = [System.Security.SecurityElement]::Escape($Launcher)
    $xmlPwsh = [System.Security.SecurityElement]::Escape($pwsh)
    $content = @(
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
        '<plist version="1.0">',
        '<dict>',
        '  <key>Label</key>',
        "  <string>$label</string>",
        '  <key>ProgramArguments</key>',
        '  <array>',
        "    <string>$xmlPwsh</string>",
        '    <string>-NoProfile</string>',
        '    <string>-File</string>',
        "    <string>$xmlLauncher</string>",
        '  </array>',
        '  <key>RunAtLoad</key>',
        '  <true/>',
        '  <key>ProcessType</key>',
        '  <string>Background</string>',
        '</dict>',
        '</plist>'
    )
    [System.IO.File]::WriteAllLines($plist, $content, [System.Text.UTF8Encoding]::new($false))
    $uid = (& id -u).Trim()
    & launchctl bootout "gui/$uid/$label" 2>$null | Out-Null
    & launchctl bootstrap "gui/$uid" $plist
    if ($LASTEXITCODE -ne 0) { throw 'launchctl bootstrap failed.' }
    Write-Ok "macOS LaunchAgent registered: $label"
    return "macOS LaunchAgent $label"
}

function Install-StartupLinux([string]$Launcher) {
    $serviceName = 'billion-context-proxy.service'
    $dir = Join-Path $HOME '.config/systemd/user'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $service = Join-Path $dir $serviceName
    Backup-File $service | Out-Null
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $escapedLauncher = $Launcher.Replace('\', '\\').Replace('"', '\"')
    $escapedPwsh = $pwsh.Replace('\', '\\').Replace('"', '\"')
    $content = @(
        '[Unit]',
        'Description=billion-context proxy for Codex',
        'After=network-online.target',
        '',
        '[Service]',
        'Type=simple',
        "ExecStart=`"$escapedPwsh`" -NoProfile -File `"$escapedLauncher`"",
        'Restart=on-failure',
        'RestartSec=5',
        '',
        '[Install]',
        'WantedBy=default.target'
    )
    [System.IO.File]::WriteAllLines($service, $content, [System.Text.UTF8Encoding]::new($false))
    & systemctl --user daemon-reload
    & systemctl --user enable --now $serviceName
    if ($LASTEXITCODE -ne 0) { throw 'systemctl --user enable failed. Ensure a systemd user session is available.' }
    Write-Ok "Linux user service registered: $serviceName"
    return "Linux systemd user service $serviceName"
}

function Install-Startup([string]$Launcher) {
    switch ($Startup) {
        'None' { Write-Note 'Startup registration disabled (-Startup None).'; return 'none' }
        'Windows' { return Install-StartupWindows $Launcher }
        'MacOS' { return Install-StartupMacOS $Launcher }
        'Linux' { return Install-StartupLinux $Launcher }
        default { Write-Warn2 "Unsupported platform '$Startup'; startup registration skipped."; return 'none' }
    }
}

function Test-BiliHealth {
    try {
        $r = Invoke-RestMethod -Uri "$BiliBaseUrl/__bili/health" -TimeoutSec 3
        return [bool]$r.ok
    } catch {
        return $false
    }
}

function Start-BiliNow([string]$StartupResult) {
    if (Test-BiliHealth) { Write-Ok "bili is already healthy at $BiliBaseUrl"; return }

    if ($StartupResult -like 'Windows scheduled task*') {
        Start-ScheduledTask -TaskName 'BillionContextProxy'
    } elseif ($StartupResult -like 'macOS LaunchAgent*') {
        $uid = (& id -u).Trim()
        & launchctl kickstart -k "gui/$uid/io.github.laysonshen.migrate-bili-codex"
    } elseif ($StartupResult -like 'Linux systemd user service*') {
        & systemctl --user start billion-context-proxy.service
    } else {
        $launcher = Join-Path (Split-Path -Parent $BiliConfigPath) 'start-bili.ps1'
        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        if ($IsWindows) {
            Start-Process -FilePath $pwsh -ArgumentList @('-NoProfile', '-File', $launcher) -WindowStyle Hidden | Out-Null
        } else {
            Start-Process -FilePath $pwsh -ArgumentList @('-NoProfile', '-File', $launcher) | Out-Null
        }
    }

    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 1
        if (Test-BiliHealth) { Write-Ok "bili started and healthy at $BiliBaseUrl"; return }
    }
    throw "bili did not become healthy at $BiliBaseUrl within 30 seconds."
}

function Test-CCSwitchReachable {
    $uri = "$($CCSwitchBaseUrl.TrimEnd('/'))/v1/models"
    try {
        Invoke-RestMethod -Uri $uri -TimeoutSec 5 | Out-Null
        Write-Ok "CC Switch responded to the /v1/models probe at $CCSwitchBaseUrl"
    } catch {
        Write-Warn2 "CC Switch did not answer /v1/models at $CCSwitchBaseUrl. This is not fatal because a gateway may expose different API paths. ($($_.Exception.Message))"
    }
}

# ---- main ----------------------------------------------------------------

if ($UpdateManifest) {
    Update-DistributionManifest
    exit 0
}

Test-DistributionIntegrity
if ($VerifyOnly) { exit 0 }

if (-not $CodexHome) {
    $CodexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
}
$CodexHome = [System.IO.Path]::GetFullPath($CodexHome)

if (-not $BiliConfigPath) {
    $configRoot = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }
    $BiliConfigPath = Join-Path (Join-Path $configRoot 'billion-context') 'billion-context.json'
}
$BiliConfigPath = [System.IO.Path]::GetFullPath($BiliConfigPath)

if (-not $CCSwitchBaseUrl) { $CCSwitchBaseUrl = "http://127.0.0.1:$CCSwitchPort" }
$CCSwitchBaseUrl = $CCSwitchBaseUrl.TrimEnd('/')
if ($CCSwitchBaseUrl.EndsWith('/v1')) { $CCSwitchBaseUrl = $CCSwitchBaseUrl.Substring(0, $CCSwitchBaseUrl.Length - 3) }

$BiliBaseUrl = "http://127.0.0.1:$BiliPort"
$CodexBaseUrl = "$BiliBaseUrl/bili/$CCSwitchBaseUrl/v1"

$platform = Get-PlatformName
if ($Startup -eq 'Auto') { $Startup = $platform }

Write-Step "Platform: $platform"
Write-Note "Codex home: $CodexHome"
Write-Note "bili config: $BiliConfigPath"
Write-Note "Proxy chain: Codex -> $BiliBaseUrl -> $CCSwitchBaseUrl -> Agent/API upstream"

$script:BiliPath = Ensure-Bili
Write-Ok "bili: $script:BiliPath"

Test-CCSwitchReachable
Write-BiliConfiguration

if (-not $NoCodexEdit) {
    Update-CodexConfiguration
} else {
    Write-Note 'Codex config edit skipped (-NoCodexEdit).'
}

$launcher = Write-StartupLauncher
$startupResult = Install-Startup $launcher

if (-not $NoStart) {
    Start-BiliNow $startupResult
}

Write-Step 'Migration complete'
Write-Note "Startup: $startupResult"
Write-Note "The upstream Agent/API remains configured through CC Switch; no credentials were copied."
Write-Note "Restart Codex or open a new thread so the new provider base_url is loaded."



