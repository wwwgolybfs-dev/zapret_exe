param([switch]$S)

$ErrorActionPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$dir = $PSScriptRoot
if (-not $dir) { $dir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$exeArg = [Environment]::GetCommandLineArgs()[0]
if ($exeArg -and ([IO.Path]::GetFileName($exeArg) -ieq 'Uninstall.exe')) {
    $dir = Split-Path -Parent $exeArg
}

if (-not $S) {
    $answer = [System.Windows.Forms.MessageBox]::Show(
        ("Удалить Zapret?`r`n`r`nБудет удалена папка:`r`n$dir`r`n`r`nСлужба обхода, драйвер и ярлык тоже будут удалены."),
        'Удаление Zapret', 'YesNo', 'Warning')
    if ($answer -ne 'Yes') { exit 0 }
}

Stop-Process -Name 'winws' -Force -ErrorAction SilentlyContinue

Start-Process -FilePath 'sc.exe' -ArgumentList 'stop', 'zapret' -WindowStyle Hidden -Wait
Start-Process -FilePath 'sc.exe' -ArgumentList 'delete', 'zapret' -WindowStyle Hidden -Wait
Start-Process -FilePath 'sc.exe' -ArgumentList 'stop', 'WinDivert' -WindowStyle Hidden -Wait
Start-Process -FilePath 'sc.exe' -ArgumentList 'delete', 'WinDivert' -WindowStyle Hidden -Wait
Start-Process -FilePath 'sc.exe' -ArgumentList 'stop', 'WinDivert14' -WindowStyle Hidden -Wait
Start-Process -FilePath 'sc.exe' -ArgumentList 'delete', 'WinDivert14' -WindowStyle Hidden -Wait

$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Zapret.lnk'
Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue

Remove-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret' -Recurse -Force -ErrorAction SilentlyContinue

$cleanup = "Start-Sleep -Seconds 3; Remove-Item -LiteralPath '$dir' -Recurse -Force -ErrorAction SilentlyContinue"
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cleanup))
Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -WindowStyle Hidden -EncodedCommand ' + $encoded) -WindowStyle Hidden

if (-not $S) {
    [System.Windows.Forms.MessageBox]::Show('Zapret удалён.', 'Удаление Zapret', 'OK', 'Information') | Out-Null
}

exit 0
