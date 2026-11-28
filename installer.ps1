param(
    [string]$InstallDir,
    [switch]$Silent,
    [switch]$NoShortcut,
    [int]$StartPage = 1,
    [switch]$SlowInstall
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem

$defaultDir = 'C:\Users\Анатолий\Desktop\результат сборка'
if (-not $InstallDir) { $InstallDir = $defaultDir }
$script:InstallDir = $InstallDir

$payloadPath = Join-Path $env:TEMP 'zapret_setup_payload.zip'
if (-not (Test-Path -LiteralPath $payloadPath)) { $payloadPath = Join-Path $PSScriptRoot 'payload.zip' }

$iconPath = Join-Path $env:TEMP 'zapret_setup_icon.ico'
if (-not (Test-Path -LiteralPath $iconPath)) { $iconPath = 'C:\Users\Анатолий\Downloads\Zapret_icon.ico' }

$logoPath = Join-Path $env:TEMP 'zapret_setup_logo.png'
if (-not (Test-Path -LiteralPath $logoPath)) { $logoPath = 'C:\Users\Анатолий\Downloads\Zapret_icon.png' }

function Test-Payload {
    if (-not (Test-Path -LiteralPath $payloadPath)) {
        [System.Windows.Forms.MessageBox]::Show('Не найден файл данных установки (payload.zip).', 'Ошибка', 'OK', 'Error') | Out-Null
        return $false
    }
    return $true
}

function Expand-Payload {
    param([string]$Destination, [System.Windows.Forms.ListBox]$ListBox, [System.Windows.Forms.ProgressBar]$Progress, [System.Windows.Forms.Label]$CurrentLabel)

    $root = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
    [IO.Directory]::CreateDirectory($root) | Out-Null
    $rootPrefix = $root + '\'

    $zip = [System.IO.Compression.ZipFile]::OpenRead($payloadPath)
    try {
        $entries = @($zip.Entries | Where-Object { $_.Name -ne '' })
        if ($ListBox) {
            $ListBox.BeginUpdate()
            $ListBox.Items.Clear()
            foreach ($entry in $entries) { [void]$ListBox.Items.Add($entry.FullName) }
            $ListBox.EndUpdate()
        }
        if ($Progress) {
            $Progress.Minimum = 0
            $Progress.Maximum = $entries.Count
            $Progress.Value = 0
        }

        $index = 0
        foreach ($entry in $entries) {
            $relative = $entry.FullName -replace '/', '\'
            $target = [IO.Path]::GetFullPath((Join-Path $root $relative))
            if (-not $target.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) { continue }

            $dir = [IO.Path]::GetDirectoryName($target)
            if ($dir) { [IO.Directory]::CreateDirectory($dir) | Out-Null }

            if ($ListBox) { $ListBox.SelectedIndex = $index }
            if ($CurrentLabel) {
                $CurrentLabel.Text = 'Копирую: ' + $relative
                [System.Windows.Forms.Application]::DoEvents()
            }

            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)

            $index++
            if ($Progress) {
                $Progress.Value = [Math]::Min($index, $Progress.Maximum)
                [System.Windows.Forms.Application]::DoEvents()
            }
            if ($SlowInstall) { Start-Sleep -Milliseconds 45 }
        }
    } finally {
        $zip.Dispose()
    }
}

function New-Shortcut {
    param([string]$Destination)
    $exePath = Join-Path $Destination 'ZapretUI.exe'
    if (-not (Test-Path -LiteralPath $exePath)) { return }
    $desktop = [Environment]::GetFolderPath('Desktop')
    $lnkPath = Join-Path $desktop 'Zapret.lnk'
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($lnkPath)
    $shortcut.TargetPath = $exePath
    $shortcut.WorkingDirectory = $Destination
    $shortcut.IconLocation = $exePath + ',0'
    $shortcut.Description = 'Zapret — обход блокировок YouTube и Discord'
    $shortcut.Save()
}

function Register-Uninstall {
    param([string]$Destination)
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Zapret'
    New-Item -Path $key -Force | Out-Null
    $exePath = Join-Path $Destination 'ZapretUI.exe'
    $uninstallPath = Join-Path $Destination 'Uninstall.exe'
    $size = 0
    try {
        $size = [int]((Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum / 1KB)
    } catch { }
    $values = [ordered]@{
        DisplayName     = 'Zapret 1.10.4'
        DisplayVersion  = '1.10.4'
        Publisher       = 'Анатолий'
        InstallLocation = $Destination
        DisplayIcon     = $exePath + ',0'
        UninstallString = '"' + $uninstallPath + '"'
        QuietUninstallString = '"' + $uninstallPath + '" -S'
        NoModify        = 1
        NoRepair        = 1
        EstimatedSize   = $size
    }
    foreach ($name in $values.Keys) {
        $type = if ($values[$name] -is [int]) { 'DWord' } else { 'String' }
        New-ItemProperty -Path $key -Name $name -Value $values[$name] -PropertyType $type -Force | Out-Null
    }
}

if ($Silent) {
    if (-not (Test-Payload)) { exit 1 }
    try {
        Expand-Payload -Destination $script:InstallDir
        Register-Uninstall -Destination $script:InstallDir
        if (-not $NoShortcut) { New-Shortcut -Destination $script:InstallDir }
        Set-Content -LiteralPath (Join-Path $env:TEMP 'zapret_setup_last.log') -Value ('OK ' + $script:InstallDir) -Encoding UTF8
        exit 0
    } catch {
        Set-Content -LiteralPath (Join-Path $env:TEMP 'zapret_setup_last.log') -Value ('ERROR ' + $_.Exception.Message) -Encoding UTF8
        exit 1
    }
}

if (-not (Test-Payload)) { exit 1 }

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Установка Zapret'
$form.ClientSize = New-Object System.Drawing.Size(760, 610)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $false
$form.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F8FAFC')
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
if (Test-Path -LiteralPath $iconPath) {
    try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch { }
}

$header = New-Object System.Windows.Forms.Panel
$header.Dock = 'Top'
$header.Height = 86
$header.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')
$form.Controls.Add($header)

if (Test-Path -LiteralPath $iconPath) {
    $picIcon = New-Object System.Windows.Forms.PictureBox
    $picIcon.Location = New-Object System.Drawing.Point(18, 18)
    $picIcon.Size = New-Object System.Drawing.Size(50, 50)
    $picIcon.SizeMode = 'Zoom'
    $picIcon.Image = (New-Object System.Drawing.Icon($iconPath)).ToBitmap()
    $header.Controls.Add($picIcon)
}

$headTitle = New-Object System.Windows.Forms.Label
$headTitle.Text = 'Установка Zapret'
$headTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 16)
$headTitle.ForeColor = [System.Drawing.Color]::White
$headTitle.AutoSize = $true
$headTitle.Location = New-Object System.Drawing.Point(82, 16)
$header.Controls.Add($headTitle)

$headSub = New-Object System.Windows.Forms.Label
$headSub.Text = 'Автор: Анатолий   ·   версия 1.10.4'
$headSub.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$headSub.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#94A3B8')
$headSub.AutoSize = $true
$headSub.Location = New-Object System.Drawing.Point(84, 48)
$header.Controls.Add($headSub)

$footer = New-Object System.Windows.Forms.Panel
$footer.Dock = 'Bottom'
$footer.Height = 66
$footer.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($footer)

$btnBack = New-Object System.Windows.Forms.Button
$btnBack.Text = '<  Назад'
$btnBack.Location = New-Object System.Drawing.Point(430, 15)
$btnBack.Size = New-Object System.Drawing.Size(140, 36)
$btnBack.FlatStyle = 'Flat'
$btnBack.FlatAppearance.BorderSize = 0
$btnBack.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
$btnBack.ForeColor = [System.Drawing.Color]::White
$footer.Controls.Add($btnBack)

$btnNext = New-Object System.Windows.Forms.Button
$btnNext.Text = 'Далее >'
$btnNext.Location = New-Object System.Drawing.Point(590, 15)
$btnNext.Size = New-Object System.Drawing.Size(140, 36)
$btnNext.FlatStyle = 'Flat'
$btnNext.FlatAppearance.BorderSize = 0
$btnNext.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
$btnNext.ForeColor = [System.Drawing.Color]::White
$btnNext.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
$footer.Controls.Add($btnNext)

$content = New-Object System.Windows.Forms.Panel
$content.Location = New-Object System.Drawing.Point(0, 86)
$content.Size = New-Object System.Drawing.Size(760, 458)
$content.Anchor = 'Top, Bottom, Left, Right'
$content.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F8FAFC')
$form.Controls.Add($content)

# ---------------- страницы
$pageWelcome = New-Object System.Windows.Forms.Panel
$pageWelcome.Dock = 'Fill'
$content.Controls.Add($pageWelcome)

if (Test-Path -LiteralPath $logoPath) {
    $picLogo = New-Object System.Windows.Forms.PictureBox
    $picLogo.Location = New-Object System.Drawing.Point(28, 22)
    $picLogo.Size = New-Object System.Drawing.Size(150, 178)
    $picLogo.SizeMode = 'Zoom'
    $picLogo.Image = [System.Drawing.Image]::FromFile($logoPath)
    $pageWelcome.Controls.Add($picLogo)
}

$welcomeTitle = New-Object System.Windows.Forms.Label
$welcomeTitle.Text = 'Zapret 1.10.4'
$welcomeTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 20)
$welcomeTitle.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')
$welcomeTitle.AutoSize = $true
$welcomeTitle.Location = New-Object System.Drawing.Point(204, 26)
$pageWelcome.Controls.Add($welcomeTitle)

$welcomeText = New-Object System.Windows.Forms.Label
$welcomeText.Text = ("Обход блокировок YouTube и Discord на уровне DPI.`r`n`r`n" +
    "Установщик скопирует программу в выбранную папку. Внутри уже есть все стратегии, списки и настройки.`r`n`r`n" +
    "При первом запуске приложение предложит прогнать тесты и подобрать стратегию, которая лучше всего работает у вас.`r`n`r`n" +
    "Права администратора нужны для работы WinDivert и службы обхода.")
$welcomeText.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$welcomeText.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#334155')
$welcomeText.Location = New-Object System.Drawing.Point(204, 82)
$welcomeText.Size = New-Object System.Drawing.Size(510, 250)
$pageWelcome.Controls.Add($welcomeText)

$authorLabel = New-Object System.Windows.Forms.Label
$authorLabel.Text = 'Автор: Анатолий'
$authorLabel.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 10)
$authorLabel.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#2563EB')
$authorLabel.AutoSize = $true
$authorLabel.Location = New-Object System.Drawing.Point(204, 350)
$pageWelcome.Controls.Add($authorLabel)

$pageFolder = New-Object System.Windows.Forms.Panel
$pageFolder.Dock = 'Fill'
$pageFolder.Visible = $false
$content.Controls.Add($pageFolder)

$folderTitle = New-Object System.Windows.Forms.Label
$folderTitle.Text = 'Куда установить программу?'
$folderTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14)
$folderTitle.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')
$folderTitle.AutoSize = $true
$folderTitle.Location = New-Object System.Drawing.Point(28, 28)
$pageFolder.Controls.Add($folderTitle)

$folderHint = New-Object System.Windows.Forms.Label
$folderHint.Text = 'Выберите папку или введите путь вручную. Если папки нет, она будет создана.'
$folderHint.AutoSize = $true
$folderHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
$folderHint.Location = New-Object System.Drawing.Point(30, 66)
$pageFolder.Controls.Add($folderHint)

$txtDir = New-Object System.Windows.Forms.TextBox
$txtDir.Location = New-Object System.Drawing.Point(30, 100)
$txtDir.Size = New-Object System.Drawing.Size(560, 28)
$txtDir.Text = $script:InstallDir
$pageFolder.Controls.Add($txtDir)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = 'Обзор...'
$btnBrowse.Location = New-Object System.Drawing.Point(602, 99)
$btnBrowse.Size = New-Object System.Drawing.Size(110, 30)
$btnBrowse.FlatStyle = 'Flat'
$btnBrowse.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#2563EB')
$btnBrowse.ForeColor = [System.Drawing.Color]::White
$pageFolder.Controls.Add($btnBrowse)

$folderNote = New-Object System.Windows.Forms.Label
$folderNote.Text = "В эту папку будут распакованы файлы программы:`r`n  ZapretUI.exe, service.bat, bin, lists, utils, стратегии general*.bat`r`n`r`nЯрлык на рабочем столе создаётся на следующем шаге."
$folderNote.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#334155')
$folderNote.Location = New-Object System.Drawing.Point(30, 160)
$folderNote.Size = New-Object System.Drawing.Size(680, 120)
$pageFolder.Controls.Add($folderNote)

$pageProgress = New-Object System.Windows.Forms.Panel
$pageProgress.Dock = 'Fill'
$pageProgress.Visible = $false
$content.Controls.Add($pageProgress)

$progressTitle = New-Object System.Windows.Forms.Label
$progressTitle.Text = 'Установка...'
$progressTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14)
$progressTitle.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')
$progressTitle.AutoSize = $true
$progressTitle.Location = New-Object System.Drawing.Point(28, 16)
$pageProgress.Controls.Add($progressTitle)

$lblDest = New-Object System.Windows.Forms.Label
$lblDest.AutoSize = $false
$lblDest.Location = New-Object System.Drawing.Point(30, 48)
$lblDest.Size = New-Object System.Drawing.Size(690, 20)
$lblDest.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#475569')
$pageProgress.Controls.Add($lblDest)

$listFiles = New-Object System.Windows.Forms.ListBox
$listFiles.Location = New-Object System.Drawing.Point(30, 76)
$listFiles.Size = New-Object System.Drawing.Size(690, 290)
$listFiles.Font = New-Object System.Drawing.Font('Consolas', 8.5)
$listFiles.IntegralHeight = $false
$pageProgress.Controls.Add($listFiles)

$barInstall = New-Object System.Windows.Forms.ProgressBar
$barInstall.Location = New-Object System.Drawing.Point(30, 380)
$barInstall.Size = New-Object System.Drawing.Size(690, 20)
$pageProgress.Controls.Add($barInstall)

$lblCurrent = New-Object System.Windows.Forms.Label
$lblCurrent.AutoSize = $false
$lblCurrent.Location = New-Object System.Drawing.Point(30, 408)
$lblCurrent.Size = New-Object System.Drawing.Size(690, 20)
$lblCurrent.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
$pageProgress.Controls.Add($lblCurrent)

$pageShortcut = New-Object System.Windows.Forms.Panel
$pageShortcut.Dock = 'Fill'
$pageShortcut.Visible = $false
$content.Controls.Add($pageShortcut)

$shortcutTitle = New-Object System.Windows.Forms.Label
$shortcutTitle.Text = 'Ярлык на рабочем столе'
$shortcutTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14)
$shortcutTitle.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')
$shortcutTitle.AutoSize = $true
$shortcutTitle.Location = New-Object System.Drawing.Point(28, 28)
$pageShortcut.Controls.Add($shortcutTitle)

$shortcutText = New-Object System.Windows.Forms.Label
$shortcutText.Text = 'Создать ярлык для быстрого запуска приложения?'
$shortcutText.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$shortcutText.AutoSize = $true
$shortcutText.Location = New-Object System.Drawing.Point(30, 74)
$pageShortcut.Controls.Add($shortcutText)

$chkShortcut = New-Object System.Windows.Forms.CheckBox
$chkShortcut.Text = 'Создать ярлык «Zapret» на рабочем столе'
$chkShortcut.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$chkShortcut.Checked = $true
$chkShortcut.AutoSize = $true
$chkShortcut.Location = New-Object System.Drawing.Point(30, 106)
$pageShortcut.Controls.Add($chkShortcut)

$shortcutSummary = New-Object System.Windows.Forms.Label
$shortcutSummary.AutoSize = $false
$shortcutSummary.Location = New-Object System.Drawing.Point(30, 160)
$shortcutSummary.Size = New-Object System.Drawing.Size(690, 120)
$shortcutSummary.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#334155')
$pageShortcut.Controls.Add($shortcutSummary)

$script:page = 0
$script:installing = $false

function Show-Page {
    param([int]$Number)
    foreach ($p in @($pageWelcome, $pageFolder, $pageProgress, $pageShortcut)) { $p.Visible = $false }
    switch ($Number) {
        1 { $pageWelcome.Visible = $true }
        2 { $pageFolder.Visible = $true; $txtDir.Text = $script:InstallDir }
        3 { $pageProgress.Visible = $true; $lblDest.Text = 'Папка: ' + $script:InstallDir }
        4 { $pageShortcut.Visible = $true; $shortcutSummary.Text = ("Программа установлена в:`r`n" + $script:InstallDir + "`r`n`r`nЯрлык будет создан на рабочем столе и будет запускать ZapretUI.exe.") }
    }
    $script:page = $Number
    $btnBack.Visible = ($Number -ne 1 -and $Number -ne 3)
    $btnNext.Text = if ($Number -eq 4) { 'Завершить' } else { 'Далее >' }
    $btnNext.Enabled = ($Number -ne 3)
}

function Start-Install {
    $script:installing = $true
    $btnBack.Enabled = $false
    $btnNext.Enabled = $false
    $form.UseWaitCursor = $true
    try {
        Expand-Payload -Destination $script:InstallDir -ListBox $listFiles -Progress $barInstall -CurrentLabel $lblCurrent
        Register-Uninstall -Destination $script:InstallDir
        $lblCurrent.Text = 'Готово.'
        Show-Page 4
    } catch {
        [System.Windows.Forms.MessageBox]::Show(('Не удалось установить: ' + $_.Exception.Message), 'Ошибка', 'OK', 'Error') | Out-Null
        Show-Page 2
    } finally {
        $script:installing = $false
        $form.UseWaitCursor = $false
        $btnBack.Enabled = $true
    }
}

$btnBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Выберите папку для установки Zapret'
    $dialog.SelectedPath = $txtDir.Text
    if ($dialog.ShowDialog() -eq 'OK') { $txtDir.Text = $dialog.SelectedPath }
    $dialog.Dispose()
})

$btnBack.Add_Click({
    if ($script:page -eq 2) { Show-Page 1 }
    elseif ($script:page -eq 4) { Show-Page 2 }
})

$btnNext.Add_Click({
    switch ($script:page) {
        1 { Show-Page 2 }
        2 {
            $entered = $txtDir.Text.Trim()
            if (-not $entered) {
                [System.Windows.Forms.MessageBox]::Show('Укажите папку для установки.', 'Установка', 'OK', 'Warning') | Out-Null
                return
            }
            try { $full = [IO.Path]::GetFullPath($entered) } catch {
                [System.Windows.Forms.MessageBox]::Show('Некорректный путь.', 'Установка', 'OK', 'Warning') | Out-Null
                return
            }
            if (Test-Path -LiteralPath $full -PathType Leaf) {
                [System.Windows.Forms.MessageBox]::Show('Это файл, а не папка.', 'Установка', 'OK', 'Warning') | Out-Null
                return
            }
            $script:InstallDir = $full
            Show-Page 3
            Start-Install
        }
        4 {
            if ($chkShortcut.Checked) { New-Shortcut -Destination $script:InstallDir }
            [System.Windows.Forms.MessageBox]::Show("Установка завершена.`r`n`r`nПапка: $script:InstallDir", 'Zapret', 'OK', 'Information') | Out-Null
            $form.Close()
        }
    }
})

$form.Add_FormClosing({
    param($sender, $e)
    if ($script:installing) { $e.Cancel = $true }
})

Show-Page 1

$form.Add_Shown({
    if ($StartPage -ge 1 -and $StartPage -le 4) {
        if ($StartPage -eq 3) {
            Show-Page 3
            Start-Install
        } else {
            Show-Page $StartPage
        }
    }
})

[System.Windows.Forms.Application]::Run($form)

