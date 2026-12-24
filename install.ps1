# Installs or updates XIDE on Windows 11, in a Linux system of its own (WSL 2):
#   irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1 | iex
# It says what it changes and asks first. Run it again to go on after a restart,
# or to update. Remove it with
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1))) remove
# The iPhone is reached through Apple's own Windows service, not usbipd-win,
# which loses large transfers from iPhones (its issue 959).
# (ASCII only, and no "exit": Windows PowerShell 5.1 runs this in the user's window.)
param([string]$Action = 'install')

function Install-XIDE([string]$Action) {
    $ErrorActionPreference = 'Stop'
    $env:WSL_UTF8 = '1'
    # What is piped to Linux, in UTF-8 without a mark at its start.
    $OutputEncoding = New-Object System.Text.UTF8Encoding $false
    $repo = 'https://raw.githubusercontent.com/Xmilon/XIDE/main'
    $package = 'https://github.com/Xmilon/XIDE/releases/latest/download/XIDE-linux-x86_64.tar.gz'
    $config = Join-Path $env:USERPROFILE '.wslconfig'
    $shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\XIDE.lnk'
    $mark = '# Added by XIDE: Linux reaches the iPhone through Windows'

    function Test-Wsl { cmd.exe /c 'wsl.exe --version >nul 2>&1'; $LASTEXITCODE -eq 0 }
    function Test-Distribution { (Test-Wsl) -and (@(wsl.exe --list --quiet) -contains 'XIDE') }
    function Test-Apple {
        $client = New-Object System.Net.Sockets.TcpClient
        try { $client.Connect('127.0.0.1', 27015); $true } catch { $false } finally { $client.Close() }
    }
    function Assert-Ok([string]$Why) { if ($LASTEXITCODE -ne 0) { throw $Why } }

    if ($Action -eq 'remove') {
        Write-Host 'This deletes the Linux system "XIDE" with EVERYTHING in it, also your projects,'
        Write-Host 'and its entry in the Start menu. Copy what you want to keep first, from'
        Write-Host '  \\wsl.localhost\XIDE\home\xide'
        if ((Read-Host 'Type DELETE to go on') -cne 'DELETE') { Write-Host 'Nothing was changed.'; return }
        if (Test-Distribution) { wsl.exe --unregister XIDE; Assert-Ok 'The Linux system was not deleted.' }
        if (Test-Path $shortcut) { Remove-Item $shortcut }
        if (Test-Path $config) {
            $text = [IO.File]::ReadAllText($config)
            $kept = $text -replace ([regex]::Escape($mark) + '\r?\nnetworkingMode=mirrored\r?\n'), ''
            if ($kept -ne $text) { [IO.File]::WriteAllText($config, $kept) }
        }
        Write-Host 'XIDE is removed. WSL and Apple Mobile Device Support are still there: other programs may use'
        Write-Host 'them. You can uninstall them in Settings > Apps.'
        return
    }

    $build = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber
    if ($build -lt 22621) { throw 'XIDE needs Windows 11, version 22H2 or later.' }
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'There is no package for this processor yet, only for x86-64.' }
    try { Invoke-WebRequest -UseBasicParsing -Method Head -Uri $package | Out-Null }
    catch { throw "There is nothing to download at $package. The first release may not be out yet." }

    $hasWsl = Test-Wsl
    $hasApple = Test-Apple
    $text = ''
    if (Test-Path $config) { $text = [IO.File]::ReadAllText($config) }
    $mode = [regex]::Match($text, '(?im)^\s*networkingMode\s*=\s*"?(\w+)').Groups[1].Value
    if ($mode -and $mode -ne 'mirrored') {
        throw "$config sets networkingMode=$mode. XIDE needs networkingMode=mirrored to reach the iPhone. Change that line if you agree, then run this again."
    }

    Write-Host 'This changes the following on your PC:'
    if (-not $hasWsl) { Write-Host ' - turns on WSL, Windows'' own way to run Linux. Windows asks for administrator rights, and the PC has to restart' }
    if (-not $hasApple) { Write-Host ' - installs Apple Mobile Device Support, Apple''s service for iPhones on the cable. Windows asks for administrator rights' }
    if (-not $mode) { Write-Host " - sets networkingMode=mirrored in $config. This is for all your Linux systems, and stops those that run now" }
    Write-Host ' - adds or updates a Linux system (Ubuntu 24.04) named XIDE, with XIDE in it. Others you have stay as they are'
    Write-Host ' - adds XIDE to the Start menu'
    if ((Read-Host 'Go on? (y/n)') -notmatch '^y') { Write-Host 'Nothing was changed.'; return }

    if (-not $hasWsl) {
        $p = Start-Process wsl.exe -ArgumentList '--install', '--no-distribution' -Verb RunAs -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "WSL was not installed (code $($p.ExitCode))." }
        Write-Host 'Now restart the PC, then run the same line again: it goes on from here.'
        Write-Host '(If you did restart and see this again, run: wsl --update)'
        return
    }

    if (-not $hasApple) {
        winget.exe install --exact --id Apple.AppleMobileDeviceSupport --source winget --accept-source-agreements --accept-package-agreements
        Assert-Ok 'Apple Mobile Device Support was not installed. You can install iTunes from Apple instead, then run this again.'
    }

    if (-not $mode) {
        $line = "$mark" + [char]10 + 'networkingMode=mirrored' + [char]10
        $section = New-Object regex '(?im)^[ \t]*\[wsl2\][^\n]*(\n|$)'
        if ($section.IsMatch($text)) { $text = $section.Replace($text, { param($m) $m.Value.TrimEnd() + [char]10 + $line }, 1) }
        else { $text = (($text.TrimEnd() + [char]10).TrimStart()) + '[wsl2]' + [char]10 + $line }
        [IO.File]::WriteAllText($config, $text)
        wsl.exe --shutdown
    }

    if (-not (Test-Distribution)) {
        wsl.exe --install Ubuntu-24.04 --name XIDE --no-launch
        Assert-Ok 'The Linux system was not installed. If you have not restarted since WSL was installed, restart. Else run "wsl --update". Then run this again.'
    }

    $downloads = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path -replace "'", "'\''"
    $linux = @'
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update -q </dev/null
# What XIDE's own setup would install, and what its window needs.
apt-get install -yq ca-certificates curl fuse3 usbmuxd g++ git libncurses-dev libxml2-dev libsqlite3-dev libcurl4-openssl-dev \
    tesseract-ocr libx11-6 libxext6 libxcursor1 libxi6 libxrandr2 libxfixes3 libxss1 libxtst6 libxkbcommon0 libwayland-client0 \
    libwayland-cursor0 libwayland-egl1 libegl1 libdecor-0-0 fonts-dejavu-core </dev/null
id xide >/dev/null 2>&1 || useradd -m -s /bin/bash xide
printf '[boot]\nsystemd=true\n[user]\ndefault=xide\n' >/etc/wsl.conf
# Apple's service on Windows, instead of the usbmuxd here.
echo 'export USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015' >/etc/profile.d/xide.sh
# Links open in the browser on Windows.
printf '#!/bin/sh\nexec rundll32.exe url.dll,FileProtocolHandler "$1"\n' >/usr/local/bin/xdg-open
chmod 755 /usr/local/bin/xdg-open
# Xcode is downloaded there.
[ -e ~xide/Downloads ] || [ -L ~xide/Downloads ] || ln -s "$(wslpath -u 'DOWNLOADS')" ~xide/Downloads
su - xide -c 'curl -fsSL REPO/install.sh -o /tmp/xide-install.sh && sh /tmp/xide-install.sh' </dev/null
rm -f /tmp/xide-install.sh
'@
    # (PowerShell ends what it pipes with a carriage return: the comment takes it.)
    $linux = $linux.Replace([string][char]13, '').Replace('DOWNLOADS', $downloads).Replace('REPO', $repo) + [char]10 + '#'
    $linux | wsl.exe --distribution XIDE --user root -- bash -s
    Assert-Ok 'XIDE was not installed in the Linux system. The lines above say why. You can run this again.'

    $wslg = @("$env:ProgramFiles\WSL\wslg.exe", "$env:SystemRoot\System32\wslg.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $wslg) { $wslg = "$env:SystemRoot\System32\wsl.exe" }
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $link.TargetPath = $wslg
    $link.Arguments = '--distribution XIDE --cd ~ -- bash -lc .local/bin/xide'
    $link.Description = 'Build iPhone apps and run them on your iPhone'
    $link.Save()

    wsl.exe --distribution XIDE -- bash -c 'exec 3<>/dev/tcp/127.0.0.1/27015'
    if ($LASTEXITCODE -ne 0) { Write-Warning 'Linux does not reach Apple''s service for iPhones yet. Connect the iPhone, tap Trust, restart the PC, and see whether XIDE finds it.' }
    Write-Host 'XIDE is installed. Open it from the Start menu. The first project you open shows the iPhone setup, which does the rest.'
    Write-Host 'Your projects are in \\wsl.localhost\XIDE\home\xide'
}

try { Install-XIDE $Action } catch { Write-Host "XIDE: $($_.Exception.Message)" -ForegroundColor Red }
