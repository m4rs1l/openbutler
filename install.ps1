<#
.SYNOPSIS
  OpenButler installer for Windows: the daemon, the CLI and the executor together.

.DESCRIPTION
  irm https://raw.githubusercontent.com/m4rs1l/openbutler/main/install.ps1 -OutFile $env:TEMP\openbutler-install.ps1
  & $env:TEMP\openbutler-install.ps1 [-Version <YYYY.M.D>] [-Prefix <dir>] [-NoModifyPath] [-Quiet] [-Shape <docker|native>]

  The bundle carries the daemon, the CLI, the executor, the bundled sidecar and the Node
  runtime it runs on; all of it lands beside the binaries, which is where
  the daemon looks for them. Component installs (daemon alone, or a chosen
  version of either) stay available from each component's own repository.

  The boundary shape (docker / native sandbox / approval gate) is
  detected automatically and recorded once in
  <data-dir>\install-shape; -Shape only overrides that choice.
#>
[CmdletBinding()]
param(
    [string]$Version = "",
    [string]$Prefix = "",
    [switch]$NoModifyPath,
    [switch]$Quiet,
    [ValidateSet("", "docker", "native")]
    [string]$Shape = ""
)

$ErrorActionPreference = "Stop"

$App = "openbutlerd"
$Cli = "openbutler"
$Executor = "openbutler-executor"
# Release signing keys (public halves; the seed lives only in CI secrets).
# The manifest signature is verified before anything else is trusted.
$ReleasePubkeyHex = "8677b28ce61bcb62910b0551f2af41d10d9882b24d8371cd5605cc36ada9b1aa"
$ReleaseKeyId = "release-2026-a"
$Repo = if ($env:OPENBUTLER_REPO) { $env:OPENBUTLER_REPO } else { "m4rs1l/openbutler" }
$Root = if ($Prefix) { $Prefix } elseif ($env:OPENBUTLER_INSTALL_DIR) { $env:OPENBUTLER_INSTALL_DIR } else { Join-Path $env:USERPROFILE ".openbutler" }
$Bin = Join-Path $Root "bin"
$Marker = Join-Path $Root ".installed-openbutler"

function Say([string]$Text) { if (-not $Quiet) { Write-Host $Text } }
function Die([string]$Text) { Write-Error "Error: $Text"; exit 1 }

function Show-Bar([int]$Percent, [string]$Phase, [switch]$Finish) {
    if ($Quiet) { return }
    # Only draw on a real console: a piped or redirected run gets plain lines,
    # never a thousand carriage returns in a log file.
    if ([Console]::IsOutputRedirected) { return }
    $filled = [int]($Percent * 20 / 100)
    if ($filled -gt 20) { $filled = 20 }
    $bar = ("=" * $filled) + ("-" * (20 - $filled))
    Write-Host ("`r[{0}] {1,3}% {2}" -f $bar, $Percent, $Phase) -NoNewline
    # The line ends only where the bar itself ends, so a redirected run stays
    # free of blank lines.
    if ($Finish) { Write-Host "" }
}

function Find-OpenSSL {
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($candidate in @(
        (Join-Path $env:ProgramFiles "Git\usr\bin\openssl.exe"),
        (Join-Path $env:ProgramFiles "Git\mingw64\bin\openssl.exe"))) {
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

function ConvertFrom-HexBytes([string]$Hex) {
    $bytes = New-Object byte[] ($Hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16)
    }
    return $bytes
}

function Get-LatestVersion {
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ "User-Agent" = "openbutler-installer" }
    if (-not $release.tag_name) { Die "could not read the latest release of $Repo." }
    return ($release.tag_name -replace '^v', '')
}

function Download([string]$Url, [string]$Path, [string]$Name) {
    Add-Type -AssemblyName System.Net.Http
    $client = [System.Net.Http.HttpClient]::new()
    try {
        $response = $client.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) { Die "download failed ($($response.StatusCode)): $Url" }
        $total = $response.Content.Headers.ContentLength
        $input = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $output = [System.IO.File]::Create($Path)
        try {
            $buffer = New-Object byte[] 81920
            $done = 0
            while (($read = $input.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $output.Write($buffer, 0, $read)
                $done += $read
                if ($total -gt 0) {
                    $percent = [int]($done * 100 / $total)
                    if ($percent -gt 99) { $percent = 99 }
                    Show-Bar $percent "downloading $Name"
                }
            }
        } finally {
            $output.Dispose()
            $input.Dispose()
        }
        Show-Bar 100 "downloading $Name" -Finish
    } finally {
        $client.Dispose()
    }
}

if (-not $Version) { $Version = Get-LatestVersion } else { $Version = $Version -replace '^v', '' }
$Asset = "$Cli-$Version-windows-amd64.zip"

# Install lock: two installers racing on one prefix serialize here;
# the loser re-probes after acquiring and skips work already done.
$lockDir = Join-Path $Root ".install-lock"
New-Item -ItemType Directory -Force -Path $Root | Out-Null
$lockTries = 0
while (-not (New-Item -ItemType Directory $lockDir -ErrorAction SilentlyContinue)) {
    $lockTries++
    if ($lockTries -gt 60) { Die "another installer is running (lock $lockDir); try again in a moment." }
    Start-Sleep -Seconds 1
}

if ((Test-Path $Marker) -and (Test-Path (Join-Path $Bin "$App.exe")) -and (Test-Path (Join-Path $Bin "$Cli.exe")) -and (Test-Path (Join-Path $Bin "$Executor.exe")) -and (Test-Path (Join-Path $Bin "sidecar\dist\entry.js"))) {
    $installed = (Get-Content $Marker | Where-Object { $_ -like "version=*" } | Select-Object -First 1) -replace '^version=', ''
    if ($installed -eq $Version) {
        Say "openbutler $Version is already installed at $(Join-Path $Bin "$App.exe"); nothing to do."
        Remove-Item -Recurse -Force $lockDir -ErrorAction SilentlyContinue
        exit 0
    }
}

$running = @(Get-Process -Name $App -ErrorAction SilentlyContinue | Where-Object {
    $path = $null
    try { $path = $_.Path } catch { }
    $path -and $path.StartsWith($Bin, [StringComparison]::OrdinalIgnoreCase)
})
if ($running.Count -gt 0) {
    Die "$App is running from this prefix (pid $($running[0].Id)); stop it first, then run this installer again."
}
$executorRunning = @(Get-Process -Name $Executor -ErrorAction SilentlyContinue | Where-Object {
    $path = $null
    try { $path = $_.Path } catch { }
    $path -and $path.StartsWith($Bin, [StringComparison]::OrdinalIgnoreCase)
})
if ($executorRunning.Count -gt 0) {
    Die "$Executor is running from this prefix (pid $($executorRunning[0].Id)); stop it first (openbutler executor stop), then run this installer again."
}

$base = "https://github.com/$Repo/releases/download/v$Version"
$tmp = Join-Path $env:TEMP ("openbutler-install-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null

try {
    # Trust first: verify the detached Ed25519 signature over the exact
    # manifest bytes with the pinned public key, before parsing or
    # downloading anything else.
    $openssl = Find-OpenSSL
    if (-not $openssl) { Die "openssl is required (verifies the release manifest signature); install Git for Windows or OpenSSL and retry." }
    Download "$base/release-manifest.json" (Join-Path $tmp "release-manifest.json") "release-manifest.json"
    Download "$base/release-manifest.sig" (Join-Path $tmp "release-manifest.sig") "release-manifest.sig"
    $spkiPrefix = [byte[]](0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00)
    [System.IO.File]::WriteAllBytes((Join-Path $tmp "pub.der"), $spkiPrefix + (ConvertFrom-HexBytes $ReleasePubkeyHex))
    $sigHex = (Get-Content (Join-Path $tmp "release-manifest.sig") -Raw).Trim()
    [System.IO.File]::WriteAllBytes((Join-Path $tmp "sig.raw"), (ConvertFrom-HexBytes $sigHex))
    & $openssl pkeyutl -verify -pubin -inkey (Join-Path $tmp "pub.der") -keyform DER -rawin `
        -in (Join-Path $tmp "release-manifest.json") -sigfile (Join-Path $tmp "sig.raw") *> $null
    if ($LASTEXITCODE -ne 0) { Die "release manifest signature verification failed ($ReleaseKeyId); refusing to install." }

    $manifest = Get-Content (Join-Path $tmp "release-manifest.json") -Raw | ConvertFrom-Json
    $target = $manifest.targets.'windows-amd64'
    if (-not $target) { Die "no install set published for windows-amd64 in release $Version." }
    $Asset = Split-Path $target.install.url -Leaf
    Download $target.install.url (Join-Path $tmp $Asset) $Asset

    $actualSize = (Get-Item (Join-Path $tmp $Asset)).Length
    if ($actualSize -ne [long]$target.install.size) { Die "size mismatch for $Asset (manifest declares $($target.install.size) bytes, got $actualSize)." }
    $actual = (Get-FileHash (Join-Path $tmp $Asset) -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $target.install.sha256) { Die "checksum mismatch for $Asset (expected $($target.install.sha256), got $actual)." }

    Show-Bar 100 "installing" -Finish

    Expand-Archive -Path (Join-Path $tmp $Asset) -DestinationPath $tmp
    $stage = Join-Path $tmp "$Cli-$Version-windows-amd64"
    if (-not (Test-Path $stage)) { Die "the archive did not contain $Cli-$Version-windows-amd64." }

    New-Item -ItemType Directory -Force -Path $Bin | Out-Null
    Copy-Item (Join-Path $stage "$App.exe") (Join-Path $Bin "$App.exe") -Force
    Copy-Item (Join-Path $stage "$Cli.exe") (Join-Path $Bin "$Cli.exe") -Force
    # Executor provisioning (packaging spec section 3): install when
    # absent or older than the bundle, keep when equal or newer — an
    # installer never downgrades the machine's executor.
    $stagedExecutor = Join-Path $stage "$Executor.exe"
    $installedExecutor = Join-Path $Bin "$Executor.exe"
    $installExecutor = $true
    if (Test-Path $installedExecutor) {
        $stagedVer = (((& $stagedExecutor --version 2>&1 | Out-String).Trim()) -split '\s+')[-1]
        $installedVer = (((& $installedExecutor --version 2>&1 | Out-String).Trim()) -split '\s+')[-1]
        try {
            if ([version]$installedVer -ge [version]$stagedVer) {
                $installExecutor = $false
                Say "keeping installed executor $installedVer (bundle has $stagedVer)"
            }
        } catch { $installExecutor = $false; Say "keeping installed executor (its version could not be compared)" }
    }
    if ($installExecutor) {
        Copy-Item $stagedExecutor (Join-Path $Bin ".openbutler-executor.new") -Force
        Move-Item -Force (Join-Path $Bin ".openbutler-executor.new") $installedExecutor
    }
    foreach ($dir in @("sidecar", "node")) {
        $target = Join-Path $Bin $dir
        if (Test-Path $target) { Remove-Item -Recurse -Force $target }
        Copy-Item -Recurse (Join-Path $stage $dir) $target
    }

    # The umbrella version is a date, the binaries carry their component
    # versions, so the check is that both run and identify themselves —
    # not that they match this installer's version.
    $reportedDaemon = (& (Join-Path $Bin "$App.exe") --version 2>&1 | Out-String).Trim()
    if ($reportedDaemon -notmatch [regex]::Escape($App)) {
        Die "the installed daemon does not run (it said: $reportedDaemon)."
    }
    $reportedCli = (& (Join-Path $Bin "$Cli.exe") --version 2>&1 | Out-String).Trim()
    if ($reportedCli -notmatch [regex]::Escape($Cli)) {
        Die "the installed CLI does not run (it said: $reportedCli)."
    }
    $reportedExecutor = (& (Join-Path $Bin "$Executor.exe") --version 2>&1 | Out-String).Trim()
    if ($reportedExecutor -notmatch [regex]::Escape($Executor)) {
        Die "the installed executor does not run (it said: $reportedExecutor)."
    }

    # install.json is the updater's record of what this prefix runs:
    # product version, exact component versions and the target, straight
    # from the verified manifest.
    @{
        product_version = $manifest.version
        components = $manifest.components
        target = "windows-amd64"
        prefix = $Root
    } | ConvertTo-Json -Depth 5 | Set-Content -Path (Join-Path $Root "install.json") -Encoding ascii

    @(
        "version=$Version"
        "asset=windows-amd64"
        "installed_at=$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))"
    ) | Set-Content -Path $Marker -Encoding ascii

    if (-not $NoModifyPath) {
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if (-not $userPath) { $userPath = "" }
        $entries = $userPath -split ';' | Where-Object { $_ }
        if ($entries -notcontains $Bin) {
            $updated = (@($entries) + $Bin) -join ';'
            [Environment]::SetEnvironmentVariable("Path", $updated, "User")
            Say "PATH updated for this user account ($Bin)."
        }
    }

    Say "openbutler $Version installed: $(Join-Path $Bin "$App.exe"), $(Join-Path $Bin "$Cli.exe") and $(Join-Path $Bin "$Executor.exe")"

    # The boundary shape, decided once here and never re-probed at call
    # time: docker when the engine answers, else MXC's Windows build,
    # else the approval gate. -Shape only overrides.
    $dataDir = if ($env:OPENBUTLER_DATA_DIR) { $env:OPENBUTLER_DATA_DIR }
               elseif ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA "openbutlerd" }
               else { Join-Path $Root "data" }
    if (-not $Shape) {
        $dockerUp = $false
        if (Get-Command docker -ErrorAction SilentlyContinue) {
            try {
                docker info *> $null
                $dockerUp = ($LASTEXITCODE -eq 0)
            } catch {
                $dockerUp = $false
            }
        }
        $build = [Environment]::OSVersion.Version.Build
        if ($dockerUp) { $chosen = "docker" }
        elseif ($build -ge 26100) { $chosen = "native" }
        else { $chosen = "approval" }
    } else {
        $chosen = $Shape
        if ($chosen -eq "docker" -and -not (Get-Command docker -ErrorAction SilentlyContinue)) {
            Die "-Shape docker needs docker on this machine (not found on PATH)."
        }
    }
    New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
    Set-Content -Path (Join-Path $dataDir "install-shape") -Value $chosen -NoNewline
    switch ($chosen) {
        "docker" { Say "Boundary: docker (account sandboxes run as containers)." }
        "native" { Say "Boundary: OS-native sandbox (MXC)." }
        "approval" { Say "Boundary: approval gate (no sandbox on this machine)." }
    }

    if (-not $NoModifyPath) {
        Say "Restart the terminal so the updated PATH applies."
    }
    # Registration and first start come from the binary itself:
    # --enable writes the sign-in entry; the serve starts now only
    # when this machine already signed in (login starts it otherwise).
    & (Join-Path $Bin "$Executor.exe") --enable
    if ($LASTEXITCODE -ne 0) { Die "the executor could not register its sign-in entry." }
    Say "executor registered to start at sign-in."
    if (Test-Path (Join-Path $dataDir "credential.json")) {
        Start-Process (Join-Path $Bin "$Executor.exe") -WindowStyle Hidden
        Say "executor started (it also starts at sign-in)."
    }

    Say "The CLI is included; create the account with: openbutler user add <username>"
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $lockDir -ErrorAction SilentlyContinue
}
