# Builds every type that New Project offers, with every option, as the Build button does: run it before each release.
# Needs what build-windows.ps1 needs, its package unpacked, and the iOS SDK (Set Up in XIDE). No Apple account; nothing is signed or installed.
# usage: powershell -ExecutionPolicy Bypass -File packaging\xide\templates-check.ps1 -Package <the unpacked XIDE folder> [-Jobs <n>] [-Only "iPhone Game"]
# The projects stay in %TEMP%\xt until the next run. (ASCII only: Windows PowerShell 5.1 reads this.)
param([Parameter(Mandatory = $true)][string]$Package, [int]$Jobs = 4, [string]$Only = '')
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$bin = (Resolve-Path "$Package\bin").Path
foreach ($tool in 'xide-ios.exe', 'ycode-sdk-macros.exe') { if (-not (Test-Path "$bin\$tool")) { throw "$bin has no $tool" } }

# A short name: Windows programs may refuse paths over 260 characters.
$out = Join-Path $env:TEMP 'xt'
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force $out | Out-Null

if (-not $env:SDKROOT) { $env:SDKROOT = [Environment]::GetEnvironmentVariable('SDKROOT', 'User') }
# For SwiftTerm's build step, as in build-windows.ps1.
$env:GIT_CONFIG_COUNT = '1'; $env:GIT_CONFIG_KEY_0 = 'core.autocrlf'; $env:GIT_CONFIG_VALUE_0 = 'false'
$pins = (Get-Content "$root\ycode\Package.resolved" -Raw | ConvertFrom-Json).pins
$env:SWIFTTERM_BUILD_TAG = ($pins | Where-Object identity -eq 'swiftterm').state.version
$env:SWIFTTERM_BUILD_BRANCH = $env:SWIFTTERM_BUILD_COMMIT = 'none'
$env:SWIFTTERM_BUILD_DIRTY = '0'

# SwiftPM builds all test targets or none. For this run the manifest names only the one with the check; then it gets its bytes back.
$manifest = "$root\ycode\Package.swift"
$own = [IO.File]::ReadAllBytes($manifest)
try {
    [IO.File]::AppendAllText($manifest, "`npackage.targets.removeAll { `$0.type == .test && `$0.name != `"YcodeIDEShellTests`" }`n")
    cmd.exe /d /c "swift build --build-tests --package-path $root\ycode -j $Jobs > $out\log.txt 2>&1"
    if ($LASTEXITCODE -ne 0) { Get-Content $out\log.txt -Tail 60; throw "the tests do not build: see $out\log.txt" }

    # The package's own xide-ios and macros. They come after the build: the package has other DLLs beside them.
    # XIDE looks beside the running program first, and this build put its own xide-ios there.
    $products = cmd.exe /d /c "swift build --show-bin-path --package-path $root\ycode 2>nul"
    if (Test-Path "$products\xide-ios.exe") { Remove-Item "$products\xide-ios.exe" }
    $env:Path = "$bin;$env:Path"
    $env:YCODE_SDK_MACROS = "$bin\ycode-sdk-macros.exe"
    $env:XIDE_TEMPLATES_CHECK = $out
    $env:XIDE_TEMPLATES_ONLY = $Only
    cmd.exe /d /c "swift test --skip-build --no-parallel --package-path $root\ycode --filter OfferedTemplatesTests/everyTypeBuilds >> $out\log.txt 2>&1"
    $failed = $LASTEXITCODE -ne 0
} finally { [IO.File]::WriteAllBytes($manifest, $own) }
'Windows:'
# No line means that no type was built: that is a failure too.
$lines = @(Get-Content $out\log.txt | Where-Object { $_ -match 'templates-check: ' } | ForEach-Object { $_ -replace '^.*(templates-check: )', '$1' })
$lines
if ($failed -or -not $lines) { Get-Content $out\log.txt -Tail 60; throw "Not every type builds: see $out\log.txt" }
