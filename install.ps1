# Installs VenVid on Windows, or updates it if it is already installed.
#
#     irm https://raw.githubusercontent.com/CaiCheng-Li/venVid/main/install.ps1 | iex
#
# Works in Windows PowerShell 5.1. Keep this file ASCII: 5.1 misreads UTF-8 without a BOM.
param(
    # Vencord source folder. Defaults to the one Discord already uses, then VenVidSetup in the user folder.
    [string] $VencordPath,
    # Discord's install folder, e.g. %LOCALAPPDATA%\DiscordCanary. Defaults to Stable, then PTB, then Canary.
    [string] $DiscordPath,
    # Download and build only. Leaves Discord alone.
    [switch] $SkipInject
)

# Everything is in a function so that a failure under "irm | iex" does not close the user's window.
function Install-VenVid {
    param([string] $VencordPath, [string] $DiscordPath, [switch] $SkipInject)

    $ErrorActionPreference = 'Stop'
    $vencordUrl = 'https://github.com/Vendicated/Vencord.git'
    $pluginUrl = 'https://github.com/CaiCheng-Li/venVid.git'

    function Write-Step([string] $Text) { Write-Host "`n==> $Text" -ForegroundColor Cyan }

    function Invoke-Tool([string] $Failure, [string] $Command, [string[]] $Arguments) {
        & $Command @Arguments | Out-Host
        if ($LASTEXITCODE -ne 0) { throw $Failure }
    }

    function Update-SessionPath {
        $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
    }

    function Test-Tool([string] $Name) { [bool](Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue) }

    function Test-Node {
        if (-not (Test-Tool 'node') -or -not (Test-Tool 'npx.cmd')) { return $false }
        [int]((& node --version) -replace '^v(\d+)\..*$', '$1') -ge 22
    }

    # Returns the resources folder of the newest Discord version, or nothing.
    function Get-DiscordResources([string] $Root) {
        Get-ChildItem -LiteralPath $Root -Directory -Filter 'app-*' |
            Where-Object { $_.Name -match '^app-[\d.]+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'resources')) } |
            Sort-Object { [version]$_.Name.Substring(4) } | Select-Object -Last 1 |
            ForEach-Object { Join-Path $_.FullName 'resources' }
    }

    # Returns the patcher.js Discord loads if Vencord is installed, or nothing.
    function Get-InjectedPatcher([string] $Root) {
        $resources = Get-DiscordResources $Root
        if (-not $resources) { return }
        $asar = Join-Path $resources 'app.asar'
        # Vencord replaces app.asar with a tiny one. Discord's own is several megabytes.
        if (-not (Test-Path -LiteralPath $asar -PathType Leaf) -or (Get-Item -LiteralPath $asar).Length -gt 64KB) { return }
        $text = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($asar))
        if ($text -match 'require\("((?:[^"\\]|\\.)+)"\)') { $Matches[1] -replace '\\\\', '\' }
    }

    Write-Step 'Checking tools'
    $tools = @(
        @{ Name = 'Git'; Id = 'Git.Git'; Test = { Test-Tool 'git' } }
        @{ Name = 'Node.js 22 or newer'; Id = 'OpenJS.NodeJS.LTS'; Test = { Test-Node } }
        @{ Name = 'FFmpeg'; Id = 'Gyan.FFmpeg'; Test = { (Test-Tool 'ffmpeg') -and (Test-Tool 'ffprobe') } }
    )
    $missing = @($tools | Where-Object { -not (& $_.Test) })
    if ($missing.Count) {
        $names = ($missing | ForEach-Object { $_.Name }) -join ', '
        if (-not (Test-Tool 'winget')) { throw "Missing: $names. Install them (see the README), then run this again." }
        Write-Host "Missing: $names"
        if ((Read-Host 'Install them now with winget? [Y/n]') -match '^\s*n') { throw 'Nothing was installed.' }
        foreach ($tool in $missing) {
            & winget install --id $tool.Id --exact --source winget | Out-Host
            Update-SessionPath
            if (-not (& $tool.Test)) { throw "$($tool.Name) is still not available. Open a new PowerShell window and run this again." }
        }
    }
    Write-Host 'Git, Node.js and FFmpeg are ready.'

    if (-not $SkipInject) {
        if (-not $DiscordPath) {
            $DiscordPath = 'Discord', 'DiscordPTB', 'DiscordCanary' | ForEach-Object { Join-Path $env:LOCALAPPDATA $_ } |
                Where-Object { (Test-Path -LiteralPath $_) -and (Get-DiscordResources $_) } | Select-Object -First 1
        }
        if (-not $DiscordPath -or -not (Test-Path -LiteralPath $DiscordPath)) {
            throw 'Could not find the Discord desktop app. Install it from https://discord.com/download, open it once, then run this again.'
        }
        $patcher = Get-InjectedPatcher $DiscordPath
        if (-not $VencordPath -and $patcher) {
            $candidate = Split-Path (Split-Path $patcher -Parent) -Parent
            if ((Test-Path -LiteralPath (Join-Path $candidate '.git')) -and (Test-Path -LiteralPath (Join-Path $candidate 'src/plugins'))) { $VencordPath = $candidate }
        }
    }
    if (-not $VencordPath) { $VencordPath = Join-Path $env:USERPROFILE 'VenVidSetup\Vencord' }
    $VencordPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VencordPath)
    $pluginPath = Join-Path $VencordPath 'src\userplugins\venVid'

    Write-Step "Getting Vencord ($VencordPath)"
    if (Test-Path -LiteralPath (Join-Path $VencordPath '.git')) {
        Invoke-Tool 'Could not update Vencord. If Git mentions local changes above, deal with those first. Nothing was overwritten.' 'git' @('-C', $VencordPath, 'pull', '--ff-only')
    } elseif (Test-Path -LiteralPath $VencordPath) {
        throw "$VencordPath already exists but is not a Vencord source folder. Move it, or pass -VencordPath."
    } else {
        Invoke-Tool 'Could not download Vencord.' 'git' @('clone', $vencordUrl, $VencordPath)
    }

    Write-Step 'Getting VenVid'
    if (Test-Path -LiteralPath (Join-Path $pluginPath '.git')) {
        Invoke-Tool 'Could not update VenVid. If Git mentions local changes above, deal with those first. Nothing was overwritten.' 'git' @('-C', $pluginPath, 'pull', '--ff-only')
    } else {
        $backup = $null
        if (Test-Path -LiteralPath $pluginPath) {
            # A copy without Git history cannot be updated in place. Keep it, outside the folder Vencord builds.
            $backup = Join-Path (Split-Path $VencordPath -Parent) "venVid-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            Move-Item -LiteralPath $pluginPath -Destination $backup
            Write-Host "Moved the old copy to $backup"
        }
        & git clone $pluginUrl $pluginPath | Out-Host
        if ($LASTEXITCODE -ne 0) {
            if ($backup -and -not (Test-Path -LiteralPath $pluginPath)) { Move-Item -LiteralPath $backup -Destination $pluginPath }
            throw 'Could not download VenVid.'
        }
    }

    Write-Step 'Building'
    # Use the pnpm version Vencord asks for, so this keeps working when they change it.
    $pnpm = ((Get-Content -LiteralPath (Join-Path $VencordPath 'package.json') -Raw | ConvertFrom-Json).packageManager -split '\+')[0]
    if ($pnpm -notmatch '^pnpm@[\d.]+$') { throw "Vencord's package.json does not name a pnpm version." }
    Push-Location -LiteralPath $VencordPath
    try {
        Invoke-Tool 'Could not download the packages Vencord needs.' 'npx.cmd' @('--yes', $pnpm, 'install', '--frozen-lockfile')
        Invoke-Tool 'The build failed. Please open an issue with the output above: https://github.com/CaiCheng-Li/venVid/issues' 'npx.cmd' @('--yes', $pnpm, 'build')

        if ($SkipInject) {
            Write-Host "`nBuilt VenVid. Discord was not changed." -ForegroundColor Green
            return
        }

        $wanted = Join-Path $VencordPath 'dist\patcher.js'
        if ($patcher -ne $wanted) {
            Write-Step 'Connecting Vencord to Discord'
            if ($patcher) {
                Write-Host "Discord currently loads a different Vencord: $patcher"
                if ((Read-Host 'Switch to the one with VenVid? Your Vencord settings are kept. [Y/n]') -match '^\s*n') { throw 'VenVid is built, but Discord still uses your other Vencord.' }
            }
            while (Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith("$DiscordPath\", [StringComparison]::OrdinalIgnoreCase) }) {
                Read-Host 'Quit Discord: right-click its icon near the clock and choose Quit. Then press Enter' | Out-Null
            }
            Invoke-Tool 'Could not connect Vencord to Discord.' 'node' @('scripts/runInstaller.mjs', '--', '-install', '-location', $DiscordPath)
            # The wrapper exits with 0 even when the installer fails, so look for ourselves.
            if ((Get-InjectedPatcher $DiscordPath) -ne $wanted) { throw 'Vencord was not connected to Discord. See the output above.' }
        }
    } finally {
        Pop-Location
    }

    Write-Host "`nDone. VenVid is up to date." -ForegroundColor Green
    Write-Host 'Fully quit Discord (right-click its icon near the clock, then Quit) and open it again.'
    Write-Host 'First time? Turn VenVid on in User Settings > Vencord > Plugins.'
}

try {
    Install-VenVid @PSBoundParameters
} catch {
    Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red
    # Set when run as a file, so callers and CI see the failure. Empty under "irm | iex", where exit would close the window.
    if ($PSCommandPath) { exit 1 }
}
