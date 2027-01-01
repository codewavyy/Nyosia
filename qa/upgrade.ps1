$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $env:QA_HOST -ne 'github-hosted') { throw 'Requires a clean GitHub Windows runner' }
$evidence = (New-Item -Type Directory -Path evidence).FullName
$root = (New-Item -Type Directory -Path (Join-Path $env:RUNNER_TEMP 'Nyosia test')).FullName
$data = Join-Path $env:APPDATA 'Godot/app_userdata/Nyosia'
if (Test-Path $data) { throw 'Refusing to use an existing profile' }
New-Item -Type Directory $data | Out-Null
$profileFiles = 'hunter.dat','settings.cfg'
foreach ($file in $profileFiles) { Copy-Item "$PSScriptRoot/$file" $data }
function Check-File($file,$expected) {
    if ((Get-FileHash -LiteralPath $file).Hash -ne $expected) { throw "Content mismatch for $file" }
}
function Check-Profile($phase) {
    foreach ($file in $profileFiles) {
        $hash = (Get-FileHash "$PSScriptRoot/$file").Hash
        Check-File "$data/$file" $hash
        Check-File "$data/$file.0.1.8.bak" $hash
    }
    Write-Host "$phase - hunter, settings and both backups match byte for byte"
}
function Get-Archive($url,$name,$digest) {
    curl.exe --fail --silent --show-error --location --retry 2 $url -o "$root/$name"
    if ($LASTEXITCODE) { throw "Download failed for $name" }
    Check-File "$root/$name" $digest
}
Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,OSArchitecture | Format-List
$release = 'https://github.com/codewavyy/Nyosia/releases/download'
foreach ($v in '0.1.8','0.1.9') {
    $digest = if ($v -eq '0.1.8') { '5a8d3068009cb779d51449bc2a65f9db8705f0e211d1c830c1ce9be917c433d6' } else { '7d6fb1101e3534a9eb2a1c788298372492db14a922fc27ff408475a9ed518415' }
    Get-Archive "$release/v$v-alpha/NYOSIA-Alpha-$v-Windows-x64.zip" "$v.zip" $digest
    Expand-Archive "$root/$v.zip" "$root/$v"
    Write-Host "Verified $v"
}
$game = "$root/0.1.8/NYOSIA-Alpha-0.1.8-Windows-x64"
$reference = "$root/0.1.9/NYOSIA-Alpha-0.1.9-Windows-x64"
$work = "$game/.nyosia-update"
# Hosted Windows has no physical graphics adapter. Supply software OpenGL locally.
Get-Archive 'https://github.com/pal1000/mesa-dist-win/releases/download/24.3.4/mesa3d-24.3.4-release-mingw.7z' 'mesa.7z' 'a2cabe369c2712d20feb54b7721f7ac3eb98f8469002f5feccb6efb8548c5659'
7z x "$root/mesa.7z" "-o$root/mesa" 'x64/*' -y | Out-Null
if ($LASTEXITCODE) { throw 'OpenGL extraction failed' }
foreach ($dll in 'opengl32.dll','libgallium_wgl.dll','libglapi.dll','pipe_swrast.dll') {
    Copy-Item "$root/mesa/x64/$dll" $game
}
$env:LIBGL_ALWAYS_SOFTWARE = 'true'
$env:LP_NUM_THREADS = '2'
$env:MESA_LOG_FILE = "$evidence/mesa.txt"
$env:GALLIUM_DRIVER = 'llvmpipe'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class GameWindow {
 [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h,int m,int k,int l);
 [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h,IntPtr dc,uint flags);
 [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h,out Box r);
 [StructLayout(LayoutKind.Sequential)] public struct Box {public int l,t,w,h;}
}
'@
function Wait-For($label,[scriptblock]$condition,$seconds=35) {
    $until = (Get-Date).AddSeconds($seconds)
    do {
        if (Test-Path "$work/error.txt") { throw (Get-Content "$work/error.txt" -Raw) }
        if (& $condition) { Write-Host "OK $label"; return }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $until)
    throw "Timeout waiting for $label"
}
function Game-Process {
    Get-Process Nyosia -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq (Join-Path $game 'Nyosia.exe').Replace('/','\') -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
}
function Shot($name) {
    $p = Game-Process
    if (!$p) { return }
    $h = $p.MainWindowHandle
    $rect = New-Object GameWindow+Box
    [void][GameWindow]::GetClientRect($h,[ref]$rect)
    $bmp = [Drawing.Bitmap]::new($rect.w,$rect.h)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $dc = $g.GetHdc()
    [void][GameWindow]::PrintWindow($h,$dc,3)
    $g.ReleaseHdc($dc)
    $g.Dispose()
    $bmp.Save("$evidence/$name.png",[Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}
function Press-Key($key,$scan) {
    $p = Game-Process
    if (!$p) { throw 'Game window missing' }
    $arg = 1 -bor ($scan -shl 16)
    [void][GameWindow]::PostMessage($p.MainWindowHandle,256,$key,$arg)
    Start-Sleep -Milliseconds 150
    [void][GameWindow]::PostMessage($p.MainWindowHandle,257,$key,($arg -bor 0xC0000000))
    Start-Sleep -Milliseconds 350
}
function Load-And-Close($name) {
    $p = Game-Process
    $before = (Get-Item "$data/hunter.dat").LastWriteTimeUtc
    Press-Key 13 28
    Wait-For 'Load Game wrote the existing save' { (Get-Item "$data/hunter.dat").LastWriteTimeUtc -gt $before }
    Start-Sleep -Seconds 5
    if ($p.HasExited -or !$p.Responding) { throw 'Game unresponsive' }
    Shot $name
    Check-Profile $name
    [void]$p.CloseMainWindow()
    if (!$p.WaitForExit(15000) -or $p.ExitCode -ne 0) { throw 'Unclean exit' }
    Check-Profile "$name closed"
}
try {
    $old = Start-Process "$game/Nyosia.exe" -WorkingDirectory $game -PassThru
    Wait-For '0.1.8 window' { Game-Process }
    Start-Sleep -Seconds 18
    $old.Refresh()
    Write-Host $old.MainWindowTitle
    $old.Modules | Where-Object ModuleName -match 'opengl|gallium|swrast|glapi' | Select-Object FileName | Format-Table
    Shot '01-prompt'
    if (Select-String -Path "$data/logs/godot.log" -Pattern 'Failed to create native OpenGL window') { throw 'Graphics initialization failed' }
    Press-Key 37 331
    Shot '02-update-now'
    Press-Key 13 28
    Wait-For 'in-game download and installer' { Test-Path "$work/install.exe" } 80
    Wait-For 'automatic restart' { (Test-Path "$work/started") -and $old.HasExited -and (Game-Process) } 80
    if ((Get-Content "$work/started" -Raw).Trim() -ne '0.1.9') { throw 'Incorrect version' }
    foreach ($f in Get-ChildItem $reference -File) { Check-File "$game/$($f.Name)" (Get-FileHash $f.FullName).Hash }
    Write-Host 'All installed files match the published 0.1.9 ZIP'
    Check-Profile 'After restart'
    Start-Sleep -Seconds 3
    Shot '03-updated'
    Load-And-Close '04-loaded'
    Start-Process "$game/Nyosia.exe" -WorkingDirectory $game
    Wait-For 'cold launch' { Game-Process }
    Start-Sleep -Seconds 8
    Load-And-Close '05-reopened'
} finally {
    Shot 'last'
    Get-ChildItem "$data/logs" -File -ErrorAction SilentlyContinue | ForEach-Object {
        Copy-Item $_.FullName $evidence
        Get-Content $_.FullName -Tail 15
    }
}
if (Select-String -Path "$evidence/*.log" -Pattern 'ERROR:|SCRIPT ERROR|WARNING:|crash handler') { throw 'Review Godot logs' }
Write-Host 'PASS Windows upgrade, backup, load, exit, reopen'
