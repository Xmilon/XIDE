# Builds XIDE's Windows package: <Out>\XIDE-windows-x86_64.zip and its .sha256.
# Needs Swift for Windows, Visual Studio Build Tools (x64), and Rust for x86_64-pc-windows-msvc.
# usage: powershell -ExecutionPolicy Bypass -File packaging\xide\build-windows.ps1 [-Out <folder>] [-Jobs <n>]
# (ASCII only: Windows PowerShell 5.1 reads this.)
param([string]$Out, [int]$Jobs = 4)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
if (-not $Out) { $Out = "$PSScriptRoot\out" }
$sdl = '3.4.22'
$work = Join-Path $env:TEMP "xide-package-$PID"
$stage = "$work\XIDE"
New-Item -ItemType Directory -Force "$stage\bin", "$stage\share", $Out | Out-Null

# Runs a tool and stops when it fails. (What it writes to stderr is no error to PowerShell this way.)
function Invoke-Tool([string]$Line) {
    cmd.exe /d /c "$Line 2>&1"
    if ($LASTEXITCODE -ne 0) { throw "failed ($LASTEXITCODE): $Line" }
}

if (-not $env:SDKROOT) { $env:SDKROOT = [Environment]::GetEnvironmentVariable('SDKROOT', 'User') }
$runtime = Split-Path (Get-Command swiftCore.dll).Source
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest -property installationPath
$crt = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" | Sort-Object FullName | Select-Object -Last 1

# The window library.
Invoke-WebRequest -UseBasicParsing "https://github.com/libsdl-org/SDL/releases/download/release-$sdl/SDL3-devel-$sdl-VC.zip" -OutFile "$work\sdl.zip"
Expand-Archive "$work\sdl.zip" $work
Copy-Item "$work\SDL3-$sdl\lib\x64\SDL3.dll" "$stage\bin"
Copy-Item "$work\SDL3-$sdl\LICENSE.txt" "$stage\share\LICENSE-SDL.txt"

# The iPhone helper and the GPU renderer.
$env:RUSTFLAGS = "-C target-feature=+crt-static --remap-path-prefix=$env:USERPROFILE=~ --remap-path-prefix=$root=xide"
foreach ($crate in 'phone', 'frameworks\swiftui\render') { Invoke-Tool "cargo build --release --locked -j $Jobs --manifest-path $root\$crate\Cargo.toml" }
Copy-Item "$root\phone\target\release\xide-phone.exe", "$root\frameworks\swiftui\render\target\release\xide_render.dll" "$stage\bin"

# SwiftTerm's build step reads one of its files by "\n" lines, which git turns into "\r\n" on Windows,
# and asks git for its version and crashes when an answer is empty.
$env:GIT_CONFIG_COUNT = '1'; $env:GIT_CONFIG_KEY_0 = 'core.autocrlf'; $env:GIT_CONFIG_VALUE_0 = 'false'
$pins = (Get-Content "$root\ycode\Package.resolved" -Raw | ConvertFrom-Json).pins
$env:SWIFTTERM_BUILD_TAG = ($pins | Where-Object identity -eq 'swiftterm').state.version
$env:SWIFTTERM_BUILD_BRANCH = $env:SWIFTTERM_BUILD_COMMIT = 'none'
$env:SWIFTTERM_BUILD_DIRTY = '0'

# The IDE and the tools it starts, then the macros of the iOS SDK.
$rc = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\rc.exe" | Sort-Object FullName | Select-Object -Last 1
[IO.File]::WriteAllText("$work\xide.rc", '1 ICON "' + "$root\packaging\icon\xide.ico".Replace('\', '\\') + '"')
Invoke-Tool "`"$($rc.FullName)`" /nologo /fo $work\xide.res $work\xide.rc"
$flags = "-c release --debug-info-format none -j $Jobs -Xlinker $work\xide.res -Xswiftc -file-prefix-map -Xswiftc $root=xide -Xcc -ffile-prefix-map=$root=xide -Xcxx -ffile-prefix-map=$root=xide"
foreach ($part in @{ In = "$root\ycode"; Tools = 'ycode-ide', 'ycode-bsp', 'xide-ios' }, @{ In = "$root\ycode\Tools\ycode-sdk-macros"; Tools = 'ycode-sdk-macros', 'ycode-foundation-macros' }) {
    foreach ($tool in $part.Tools) { Invoke-Tool "swift build --package-path $($part.In) $flags --product $tool" }
    $bin = cmd.exe /d /c "swift build --package-path $($part.In) -c release --show-bin-path 2>nul" | Select-Object -Last 1
    foreach ($tool in $part.Tools) { Copy-Item "$bin\$tool.exe" "$stage\bin" }
    Get-ChildItem $bin -Directory | Where-Object { $_.Extension -in '.resources', '.bundle' } | Copy-Item -Destination "$stage\bin" -Recurse
}
# The IDE is installed as xide: the name of its process.
Rename-Item "$stage\bin\ycode-ide.exe" 'xide.exe'

# Swift's and Microsoft's run-time libraries, so that XIDE starts before anything else is installed.
Copy-Item "$runtime\*.dll", "$($crt.FullName)\*.dll" "$stage\bin"

Copy-Item "$root\LICENSE", "$root\THIRD_PARTY_NOTICES.md", "$root\packaging\icon\xide.ico" "$stage\share"
$version = [regex]::Match([IO.File]::ReadAllText("$root\ycode\Sources\YcodeIDECore\App\ProductIdentity.swift"), 'static let version = "(.*?)"').Groups[1].Value
[IO.File]::WriteAllText("$stage\share\VERSION", $version)

$zip = "$Out\XIDE-windows-x86_64.zip"
if (Test-Path $zip) { Remove-Item $zip }
# tar writes a zip that every Windows opens, and much faster than Compress-Archive.
Invoke-Tool "tar.exe -a -c -f $zip -C $work XIDE"
[IO.File]::WriteAllText("$zip.sha256", (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower() + "  XIDE-windows-x86_64.zip" + [char]10)
Remove-Item -Recurse -Force $work
Get-ChildItem $Out | ForEach-Object { "$($_.Name) $($_.Length)" }
