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
# No monitor is attached to this runner. Drive the actual menu in both releases.
$driver = (Resolve-Path "$PSScriptRoot/check.gd").Path.Replace('\','/')
@"
[display]
display_server/driver.windows="headless"
[audio]
driver/driver="Dummy"
[accessibility]
general/accessibility_driver="dummy"
[autoload]
UpgradeCheck="*$driver"
"@ | Set-Content -LiteralPath "$game/override.cfg" -Encoding utf8NoBOM
function Wait-For($label,[scriptblock]$condition,$seconds=60) {
    $until=(Get-Date).AddSeconds($seconds)
    do {
        if (Test-Path "$work/error.txt") { throw (Get-Content "$work/error.txt" -Raw) }
        if (& $condition) { Write-Host "OK $label"; return }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $until)
    throw "Timeout waiting for $label"
}
function Start-TestGame {
    Start-Process "$game/Nyosia.exe" -WorkingDirectory $game -PassThru
}
function Check-Install {
    foreach ($f in Get-ChildItem $reference -File) { Check-File "$game/$($f.Name)" (Get-FileHash $f.FullName).Hash }
    Write-Host 'All installed files match the published 0.1.9 ZIP'
}
try {
    $old = Start-TestGame
    if (!$old.WaitForExit(100000) -or $old.ExitCode -ne 0) { throw 'Original build failed' }
    Wait-For 'in-game download and installer' { Test-Path "$work/install.exe" } 8
    Wait-For 'automatic restart' { Test-Path "$work/started" }
    if ((Get-Content "$work/started" -Raw).Trim() -ne '0.1.9') { throw 'Incorrect version' }
    Check-Install
    Check-Profile 'After restart'
    Wait-For 'Load Game and town after update' { Test-Path "$data/restart.ok" }
    Wait-For 'normal close' { !(Get-Process Nyosia -ErrorAction SilentlyContinue) }
    Check-Profile 'First close'
    $cold = Start-TestGame
    if (!$cold.WaitForExit(55000) -or $cold.ExitCode -ne 0 -or !(Test-Path "$data/reopen.ok")) { throw 'Cold launch or load failed' }
    Check-Profile 'Cold launch and second close'
    Check-Install
} finally {
    Get-ChildItem "$data/logs" -File -ErrorAction SilentlyContinue | ForEach-Object {
        Copy-Item $_.FullName $evidence
        Get-Content $_.FullName -Tail 22
    }
}
$logs = Get-ChildItem "$evidence/*.log"
if ($logs.Count -lt 3) { throw 'Missing startup logs' }
if (Select-String -Path "$evidence/*.log" -Pattern 'ERROR:|SCRIPT ERROR|WARNING:|crash handler') { throw 'Review Godot logs' }
Write-Host 'PASS Windows upgrade, backup, load, exit, reopen'
