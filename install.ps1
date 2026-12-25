# Installs or updates XIDE on Windows 11 for this user, without administrator rights:
#   irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1 | iex
# Everything goes to %LOCALAPPDATA%\XIDE (the app: XIDE\app). Remove it with
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Xmilon/XIDE/main/install.ps1))) remove
# XIDE_PACKAGE names another package: a .zip file on this PC, with its .sha256 beside it.
# (ASCII only, and no "exit": Windows PowerShell 5.1 runs this in the user's window.)
param([string]$Action = 'install')

function Install-XIDE([string]$Action) {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $folder = Join-Path $env:LOCALAPPDATA 'XIDE'
    $app = Join-Path $folder 'app'
    $shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\XIDE.lnk'
    $package = 'https://github.com/Xmilon/XIDE/releases/latest/download/XIDE-windows-x86_64.zip'
    if ($env:XIDE_PACKAGE) { $package = $env:XIDE_PACKAGE }

    # Windows does not replace a program that is open.
    function Wait-Closed {
        $said = $false
        while (Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith("$app\", 'OrdinalIgnoreCase') }) {
            if (-not $said) { Write-Host 'Close XIDE to go on.'; $said = $true }
            Start-Sleep -Milliseconds 500
        }
    }

    if ($Action -eq 'remove') {
        Wait-Closed
        foreach ($path in $app, "$folder\app.old", "$folder\new", "$folder\ios", $shortcut) { if (Test-Path $path) { Remove-Item -Recurse -Force $path } }
        Write-Host 'XIDE is removed. Your projects, settings and sign-in are still there. Swift, Visual Studio Build Tools, LLVM and Apple Devices'
        Write-Host 'are still there too: other programs may use them. You can uninstall them in Settings > Apps.'
        return
    }

    $build = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber
    if ($build -lt 22000) { throw 'it needs Windows 11.' }
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'there is no package for this processor yet, only for x86-64.' }

    $new = Join-Path $folder 'new'
    if (Test-Path $new) { Remove-Item -Recurse -Force $new }
    New-Item -ItemType Directory -Force $new | Out-Null
    try {
        Write-Host 'Downloading XIDE'
        $zip = Join-Path $new 'XIDE.zip'
        if (Test-Path $package) { Copy-Item $package $zip; $sum = [IO.File]::ReadAllText("$package.sha256") }
        else {
            try {
                Invoke-WebRequest -UseBasicParsing $package -OutFile $zip
                Invoke-WebRequest -UseBasicParsing "$package.sha256" -OutFile "$zip.sha256"
            } catch { throw "the download did not work ($package). There may be no release yet." }
            $sum = [IO.File]::ReadAllText("$zip.sha256")
        }
        if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $sum.Split(' ')[0]) { throw 'the download is damaged. Try again.' }
        tar.exe -x -f $zip -C $new
        if ($LASTEXITCODE -ne 0) { throw 'the package could not be unpacked.' }
        & "$new\XIDE\bin\ycode-bsp.exe" --version | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'it does not run on this PC.' }

        # The old version stays until the new one is in place.
        Wait-Closed
        if (Test-Path "$folder\app.old") { Remove-Item -Recurse -Force "$folder\app.old" }
        if (Test-Path $app) { Rename-Item $app 'app.old' }
        try { Move-Item "$new\XIDE" $app }
        catch { if (Test-Path "$folder\app.old") { Rename-Item "$folder\app.old" 'app' }; throw }
        if (Test-Path "$folder\app.old") { Remove-Item -Recurse -Force "$folder\app.old" }
    } finally { if (Test-Path $new) { Remove-Item -Recurse -Force $new } }

    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $link.TargetPath = "$app\bin\xide.exe"
    $link.WorkingDirectory = $env:USERPROFILE
    $link.IconLocation = "$app\share\xide.ico"
    $link.Description = 'Build iPhone apps and run them on your iPhone'
    $link.Save()
    Write-Host "XIDE $([IO.File]::ReadAllText("$app\share\VERSION")) is installed. Open it from the Start menu."
    Write-Host 'The first project you open shows the iPhone setup, which does the rest.'
}

try { Install-XIDE $Action } catch { Write-Host "XIDE was not $(if ($Action -eq 'remove') { 'removed' } else { 'installed' }): $($_.Exception.Message)" -ForegroundColor Red }
