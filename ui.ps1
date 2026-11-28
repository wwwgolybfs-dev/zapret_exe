param([switch]$SelfTest, [switch]$Preview, [switch]$SettingsTest, [switch]$NoFirstRun, [switch]$AutoScan)

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$scriptDir = $null
if ($PSScriptRoot) { $scriptDir = $PSScriptRoot }
if (-not $scriptDir -and $MyInvocation.MyCommand.Path) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }

$exeDir = $null
$exeArg = [Environment]::GetCommandLineArgs()[0]
if ($exeArg) { $exeDir = Split-Path -Parent $exeArg }

$root = $null
foreach ($candidate in @($scriptDir, $exeDir, (Get-Location).Path)) {
    if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate 'bin\winws.exe'))) { $root = $candidate; break }
}
if (-not $root) { $root = $scriptDir }
if (-not $root) { $root = (Get-Location).Path }

$serviceBat = Join-Path $root 'service.bat'
$strategyFile = Join-Path $root 'strategy.txt'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Прячем консольное окно, чтобы остался только интерфейс
try {
    Add-Type -Namespace Win32 -Name ConsoleHelper -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
'@
    $consoleHandle = [Win32.ConsoleHelper]::GetConsoleWindow()
    if ($consoleHandle -ne [IntPtr]::Zero) { [Win32.ConsoleHelper]::ShowWindow($consoleHandle, 0) | Out-Null }
} catch { }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $SelfTest) {
    [System.Windows.Forms.MessageBox]::Show('Нужны права администратора. Запустите service.bat.', 'Zapret', 'OK', 'Warning') | Out-Null
    exit 1
}

function Get-ZapretState {
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    $proc = Get-Process -Name 'winws' -ErrorAction SilentlyContinue
    $wd = Get-Service -Name 'WinDivert' -ErrorAction SilentlyContinue
    if (-not $wd) { $wd = Get-Service -Name 'WinDivert14' -ErrorAction SilentlyContinue }
    $regStrategy = $null
    try {
        $regStrategy = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction Stop).'zapret-discord-youtube'
    } catch { }
    [pscustomobject]@{
        Service     = $svc
        Process     = $proc
        WinDivert   = $wd
        RegStrategy = $regStrategy
    }
}

function Invoke-Hidden {
    param([string]$Arguments)
    $cmdLine = '"{0}" {1}' -f $serviceBat, $Arguments
    try {
        $null = & $env:ComSpec /c $cmdLine 2>&1
        return $LASTEXITCODE
    } catch {
        return -1
    }
}

function Stop-WinDivert {
    foreach ($name in @('WinDivert', 'WinDivert14')) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -eq 'Running') {
            Start-Process -FilePath 'sc.exe' -ArgumentList 'stop', $name -WindowStyle Hidden -Wait
        }
    }
}

function Test-Https {
    param([string]$Url, [int]$TimeoutMs = 7000)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $req.UserAgent = 'Mozilla/5.0 ZapretUI'
        $resp = $req.GetResponse()
        $code = [int]$resp.StatusCode
        $resp.Close()
        $sw.Stop()
        return [pscustomobject]@{ Ok = ($code -ge 200 -and $code -lt 400); Ms = [int]$sw.ElapsedMilliseconds }
    } catch {
        $sw.Stop()
        return [pscustomobject]@{ Ok = $false; Ms = [int]$sw.ElapsedMilliseconds }
    }
}

function Start-TestScan {
    $targetDefs = @(
        @{ Name = 'YouTube'; Url = 'https://www.youtube.com/' },
        @{ Name = 'Discord'; Url = 'https://discord.com/' },
        @{ Name = 'YouTubeImage'; Url = 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg' }
    )

    $buttons = @($btnStart, $btnStop, $btnInstall, $btnRemove, $btnTest, $btnSettings, $btnResults)
    foreach ($b in $buttons) { $b.Enabled = $false }
    $form.UseWaitCursor = $true

    $results = @()
    $total = $names.Count
    $overall = [Diagnostics.Stopwatch]::StartNew()
    $logLines = New-Object 'System.Collections.Generic.List[string]'

    try {
        Add-Log ("Запускаю тесты: $total стратегий, ~2 минуты. Обход временно останавливается.") '#94A3B8'

        for ($i = 0; $i -lt $total; $i++) {
            $name = $names[$i]
            $done = [int]$overall.Elapsed.TotalSeconds
            $remain = if ($i -gt 0) { [int](($overall.Elapsed.TotalSeconds / $i) * ($total - $i)) } else { [int]($total * 5) }
            $lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#2563EB')
            $lblHint.Text = "тест $($i + 1)/$total`: $name · осталось ~$remain с"
            [System.Windows.Forms.Application]::DoEvents()

            Stop-Process -Name 'winws' -Force -ErrorAction SilentlyContinue
            $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                Start-Process -FilePath 'sc.exe' -ArgumentList 'stop', 'zapret' -WindowStyle Hidden -Wait
            }
            Start-Sleep -Milliseconds 150

            $bat = Join-Path $root $name
            $env:NO_UPDATE_CHECK = '1'
            try {
                Start-Process -FilePath $env:ComSpec -ArgumentList ('/c ""{0}""' -f $bat) -WorkingDirectory $root -WindowStyle Hidden | Out-Null
            } catch { }
            Remove-Item Env:NO_UPDATE_CHECK -ErrorAction SilentlyContinue

            $deadline = (Get-Date).AddSeconds(6)
            while ((Get-Date) -lt $deadline -and -not (Get-Process -Name 'winws' -ErrorAction SilentlyContinue)) {
                Start-Sleep -Milliseconds 250
            }

            $ok = 0
            $ms = 0
            $details = @()
            foreach ($t in $targetDefs) {
                $r = Test-Https -Url $t.Url
                if ($r.Ok) { $ok++ }
                $ms += $r.Ms
                $details += [pscustomobject]@{ Name = $t.Name; Ok = $r.Ok; Ms = $r.Ms }
            }
            Stop-Process -Name 'winws' -Force -ErrorAction SilentlyContinue

            $results += [pscustomobject]@{ Name = $name; Ok = $ok; Max = $targetDefs.Count; Ms = $ms; Details = $details }
            $logLines.Add("Config: $name (Type: standard)")
            foreach ($d in $details) {
                $state = if ($d.Ok) { 'OK' } else { 'ERROR' }
                $logLines.Add("  $($d.Name) : HTTP:$state | Ping: $($d.Ms) ms")
            }
            $logLines.Add('')

            $mark = if ($ok -eq $targetDefs.Count) { 'OK' } else { "ошибок $($targetDefs.Count - $ok)" }
            Add-Log ("{0}: {1}/{2}, {3} мс ({4})" -f $name, $ok, $targetDefs.Count, $ms, $mark) $(if ($ok -eq $targetDefs.Count) { '#94A3B8' } else { '#F87171' })
        }
    } finally {
        Stop-WinDivert
        $overall.Stop()
        foreach ($b in $buttons) { $b.Enabled = $true }
        $form.UseWaitCursor = $false
    }

    if ($results.Count -eq 0) {
        if ($combo.SelectedItem) {
            Set-Content -LiteralPath $strategyFile -Value ([string]$combo.SelectedItem) -Encoding UTF8
        }
        return
    }

    # --- сохраняем отчёт в utils\test results
    $resultsDir = Join-Path $root 'utils\test results'
    New-Item -ItemType Directory -Path $resultsDir -Force | Out-Null
    $fileName = 'test_results_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + '.txt'
    $outFile = Join-Path $resultsDir $fileName
    Set-Content -LiteralPath $outFile -Value $logLines.ToArray() -Encoding UTF8
    Add-Log ("Результаты сохранены: utils\test results\$fileName") '#94A3B8'

    $sorted = @($results | Sort-Object -Property @{ Expression = { $_.Ok }; Descending = $true }, @{ Expression = { $_.Ms }; Ascending = $true })
    $best = $sorted[0]
    $top = @($sorted | Select-Object -First 5)
    $summary = ($top | ForEach-Object { '  {0} — {1}/{2}, {3} мс' -f $_.Name, $_.Ok, $_.Max, $_.Ms }) -join "`r`n"
    Add-Log ("Лучшая: {0} — {1}/{2}, {3} мс." -f $best.Name, $best.Ok, $best.Max, $best.Ms) '#22C55E'

    $apply = $false
    if ($AutoScan) {
        $apply = $true
    } else {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            ("Тесты завершены.`r`n`r`n" + $summary + "`r`n`r`nПрименить лучшую: " + $best.Name + '?'),
            'Тесты', 'YesNo', 'Question')
        $apply = ($ans -eq 'Yes')
    }

    if ($apply) {
        Set-Content -LiteralPath $strategyFile -Value $best.Name -Encoding UTF8
        $combo.SelectedItem = $best.Name
        $short = $best.Name -replace '^general \(', '' -replace '\)\.bat$', ''
        if ($best.Name -eq 'general.bat') { $short = 'general' }
        $lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
        $lblHint.Text = "текущая: $short — проверена тестами ✓"
    } else {
        $lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
        $lblHint.Text = 'тесты завершены — выберите стратегию в списке'
    }
}

function Show-FirstRunPrompt {
    $ans = [System.Windows.Forms.MessageBox]::Show(
        ("Похоже, это первый запуск.`r`n`r`n" +
         "Прогнать тесты всех стратегий и выбрать лучшую автоматически?`r`n" +
         "Проверка занимает около 2 минут, идёт в журнале приложения, результаты сохраняются в utils\test results."),
        'Первый запуск', 'YesNo', 'Question')
    if ($ans -eq 'Yes') {
        Start-TestScan
    } else {
        if ($combo.SelectedItem) {
            Set-Content -LiteralPath $strategyFile -Value ([string]$combo.SelectedItem) -Encoding UTF8
        }
        Add-Log 'Тесты пропущены — выберите стратегию в списке вручную.' '#94A3B8'
    }
}

function Get-TestStats {
    $dir = Join-Path $root 'utils\test results'
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    $file = Get-ChildItem -LiteralPath $dir -Filter '*.txt' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $file) { return @() }
    try {
        $txt = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
        $blocks = [regex]::Matches($txt, '(?ms)^Config: (.+?) \(Type: [^\)]+\)\r?\n(.*?)(?=^Config: |^=== ANALYTICS ===)')
        $rows = foreach ($b in $blocks) {
            $name = $b.Groups[1].Value.Trim()
            $body = $b.Groups[2].Value
            $ok = ([regex]::Matches($body, 'HTTP:OK')).Count
            $err = ([regex]::Matches($body, 'HTTP:ERROR')).Count
            $pings = @([regex]::Matches($body, 'Ping:\s*(\d+)\s*ms') | ForEach-Object { [int]$_.Groups[1].Value })
            if ($pings.Count -eq 0) { continue }
            $avg = [math]::Round((($pings | Measure-Object -Average).Average), 1)
            $videoMatch = [regex]::Match($body, 'YouTubeVideoRedirect.*?Ping:\s*(\d+)')
            $video = if ($videoMatch.Success) { [int]$videoMatch.Groups[1].Value } else { 999 }
            [pscustomobject]@{
                Name  = $name
                OK    = $ok
                ERR   = $err
                Max   = ($ok + $err)
                Avg   = $avg
                Video = $video
                File  = $file.FullName
                Date  = $file.LastWriteTime
            }
        }
        return @($rows)
    } catch {
        return @()
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Zapret 1.10.4 — обход блокировок'
$form.ClientSize = New-Object System.Drawing.Size(900, 650)
$form.MinimumSize = New-Object System.Drawing.Size(900, 650)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F1F5F9')
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

$iconFile = Join-Path $root 'Zapret_icon.ico'
if (Test-Path -LiteralPath $iconFile) {
    try { $form.Icon = New-Object System.Drawing.Icon($iconFile) } catch { }
} else {
    try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon([Environment]::GetCommandLineArgs()[0]) } catch { }
}

# ---------------------------------------------------------------- заголовок
$header = New-Object System.Windows.Forms.Panel
$header.Dock = 'Top'
$header.Height = 84
$header.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')

$title = New-Object System.Windows.Forms.Label
$title.Text = 'ZAPRET'
$title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 21)
$title.ForeColor = [System.Drawing.Color]::White
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(22, 12)
$header.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = '1.10.4   ·   обход блокировок YouTube и Discord   ·   winws + WinDivert'
$subtitle.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$subtitle.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#94A3B8')
$subtitle.AutoSize = $true
$subtitle.Location = New-Object System.Drawing.Point(24, 53)
$header.Controls.Add($subtitle)

# ---------------------------------------------------------------- статус
$statusPanel = New-Object System.Windows.Forms.Panel
$statusPanel.Dock = 'Top'
$statusPanel.Height = 104
$statusPanel.BackColor = [System.Drawing.Color]::White

$lblBypass = New-Object System.Windows.Forms.Label
$lblBypass.AutoSize = $true
$lblBypass.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11)
$lblBypass.Location = New-Object System.Drawing.Point(24, 12)
$statusPanel.Controls.Add($lblBypass)

$lblService = New-Object System.Windows.Forms.Label
$lblService.AutoSize = $true
$lblService.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$lblService.Location = New-Object System.Drawing.Point(24, 44)
$statusPanel.Controls.Add($lblService)

$lblDriver = New-Object System.Windows.Forms.Label
$lblDriver.AutoSize = $true
$lblDriver.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$lblDriver.Location = New-Object System.Drawing.Point(24, 72)
$statusPanel.Controls.Add($lblDriver)

# ---------------------------------------------------------------- стратегия
$stratPanel = New-Object System.Windows.Forms.Panel
$stratPanel.Dock = 'Top'
$stratPanel.Height = 56
$stratPanel.BackColor = [System.Drawing.Color]::White

$lblStrat = New-Object System.Windows.Forms.Label
$lblStrat.Text = 'Стратегия:'
$lblStrat.AutoSize = $true
$lblStrat.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
$lblStrat.Location = New-Object System.Drawing.Point(24, 19)
$stratPanel.Controls.Add($lblStrat)

$combo = New-Object System.Windows.Forms.ComboBox
$combo.Location = New-Object System.Drawing.Point(112, 15)
$combo.Width = 470
$combo.DropDownStyle = 'DropDownList'
$combo.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$stratPanel.Controls.Add($combo)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = 'применяется при запуске и установке службы'
$lblHint.AutoSize = $true
$lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
$lblHint.Location = New-Object System.Drawing.Point(596, 19)
$stratPanel.Controls.Add($lblHint)

# ---------------------------------------------------------------- кнопки
$flow = New-Object System.Windows.Forms.FlowLayoutPanel
$flow.Dock = 'Top'
$flow.Height = 112
$flow.Padding = New-Object System.Windows.Forms.Padding(18, 8, 18, 8)
$flow.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F1F5F9')

function New-Button {
    param([string]$Text, [int]$Width, [string]$BackColor)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Width = $Width
    $b.Height = 42
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    $b.BackColor = [System.Drawing.ColorTranslator]::FromHtml($BackColor)
    $b.ForeColor = [System.Drawing.Color]::White
    $b.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $b.Margin = New-Object System.Windows.Forms.Padding(4, 4, 0, 0)
    return $b
}

$btnStart = New-Button '▶  Включить' 140 '#16A34A'
$btnStop = New-Button '■  Выключить' 140 '#DC2626'
$btnInstall = New-Button 'Установить службу' 165 '#2563EB'
$btnRemove = New-Button 'Удалить службу' 155 '#64748B'
$btnTest = New-Button 'Тесты' 100 '#7C3AED'
$btnSettings = New-Button 'Настройки' 115 '#475569'
$btnResults = New-Button 'Результаты' 115 '#0F766E'
$btnFolder = New-Button 'Папка' 90 '#0891B2'
$btnRefresh = New-Button 'Обновить' 110 '#334155'

foreach ($b in @($btnStart, $btnStop, $btnInstall, $btnRemove, $btnTest, $btnSettings, $btnResults, $btnFolder, $btnRefresh)) {
    $flow.Controls.Add($b)
}

# ---------------------------------------------------------------- журнал
$logPanel = New-Object System.Windows.Forms.Panel
$logPanel.Dock = 'Fill'
$logPanel.Padding = New-Object System.Windows.Forms.Padding(22, 8, 22, 18)
$logPanel.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F1F5F9')

$log = New-Object System.Windows.Forms.RichTextBox
$log.Dock = 'Fill'
$log.ReadOnly = $true
$log.BorderStyle = 'FixedSingle'
$log.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#0B1220')
$log.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#E2E8F0')
$log.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$log.HideSelection = $false
$logPanel.Controls.Add($log)

$form.Controls.Add($logPanel)
$form.Controls.Add($flow)
$form.Controls.Add($stratPanel)
$form.Controls.Add($statusPanel)
$form.Controls.Add($header)

function Add-Log {
    param([string]$Text, [string]$Color = '#E2E8F0')
    $log.SelectionStart = $log.TextLength
    $log.SelectionLength = 0
    $log.SelectionColor = [System.Drawing.ColorTranslator]::FromHtml($Color)
    $log.AppendText(('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text) + "`r`n")
    $log.ScrollToCaret()
}

function Update-Status {
    try {
        $st = Get-ZapretState

        if ($st.Process) {
            $lblBypass.Text = '●  Обход: работает'
            $lblBypass.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
        } else {
            $lblBypass.Text = '●  Обход: выключен'
            $lblBypass.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#94A3B8')
        }

        if ($st.Service) {
            if ($st.Service.Status -eq 'Running') {
                $lblService.Text = '●  Служба: работает, автозапуск' + $(if ($st.RegStrategy) { "  ·  $($st.RegStrategy)" } else { '' })
                $lblService.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
            } else {
                $lblService.Text = '●  Служба: установлена, остановлена'
                $lblService.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#D97706')
            }
        } else {
            $lblService.Text = '●  Служба: не установлена'
            $lblService.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#94A3B8')
        }

        if ($st.WinDivert -and $st.WinDivert.Status -eq 'Running') {
            $lblDriver.Text = '●  WinDivert: активен'
            $lblDriver.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
        } else {
            $lblDriver.Text = '●  WinDivert: не активен'
            $lblDriver.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#94A3B8')
        }
    } catch {
        Add-Log ('Ошибка обновления статуса: ' + $_.Exception.Message) '#F87171'
    }
}

function Test-PortRange {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    foreach ($part in ($Text -split ',')) {
        if ($part -notmatch '^(\d{1,5})(-(\d{1,5}))?$') { return $false }
        $a = [int]$Matches[1]
        $b = if ($Matches[3]) { [int]$Matches[3] } else { $a }
        if ($a -lt 1 -or $b -gt 65535 -or $a -gt $b) { return $false }
    }
    return $true
}

function Get-IpsetState {
    $list = Join-Path $root 'lists\ipset-all.txt'
    if (-not (Test-Path -LiteralPath $list)) { return 'any' }
    $lines = @(Get-Content -LiteralPath $list -ErrorAction SilentlyContinue)
    if ($lines.Count -eq 0) { return 'any' }
    if ($lines -match '203\.0\.113\.113/32') { return 'none' }
    return 'loaded'
}

function Show-Settings {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Настройки — Zapret'
    $dlg.ClientSize = New-Object System.Drawing.Size(620, 430)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F8FAFC')
    $dlg.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    if ($form.Icon) { $dlg.Icon = $form.Icon }

    $head = New-Object System.Windows.Forms.Panel
    $head.Dock = 'Top'
    $head.Height = 56
    $head.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#0F172A')
    $headTitle = New-Object System.Windows.Forms.Label
    $headTitle.Text = 'Настройки'
    $headTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14)
    $headTitle.ForeColor = [System.Drawing.Color]::White
    $headTitle.AutoSize = $true
    $headTitle.Location = New-Object System.Drawing.Point(18, 14)
    $head.Controls.Add($headTitle)
    $dlg.Controls.Add($head)

    $gf = New-Object System.Windows.Forms.GroupBox
    $gf.Text = 'Игровой фильтр'
    $gf.Location = New-Object System.Drawing.Point(18, 70)
    $gf.Size = New-Object System.Drawing.Size(584, 178)
    $gf.BackColor = [System.Drawing.Color]::White
    $dlg.Controls.Add($gf)

    $lblMode = New-Object System.Windows.Forms.Label
    $lblMode.Text = 'Режим:'
    $lblMode.AutoSize = $true
    $lblMode.Location = New-Object System.Drawing.Point(18, 30)
    $gf.Controls.Add($lblMode)

    $cmbMode = New-Object System.Windows.Forms.ComboBox
    $cmbMode.Location = New-Object System.Drawing.Point(140, 26)
    $cmbMode.Width = 240
    $cmbMode.DropDownStyle = 'DropDownList'
    $cmbMode.Items.AddRange([object[]]@('Выключен', 'TCP', 'UDP', 'TCP и UDP'))
    $gf.Controls.Add($cmbMode)

    $lblTcp = New-Object System.Windows.Forms.Label
    $lblTcp.Text = 'TCP-порты:'
    $lblTcp.AutoSize = $true
    $lblTcp.Location = New-Object System.Drawing.Point(18, 72)
    $gf.Controls.Add($lblTcp)

    $txtTcp = New-Object System.Windows.Forms.TextBox
    $txtTcp.Location = New-Object System.Drawing.Point(140, 68)
    $txtTcp.Width = 240
    $gf.Controls.Add($txtTcp)

    $lblUdp = New-Object System.Windows.Forms.Label
    $lblUdp.Text = 'UDP-порты:'
    $lblUdp.AutoSize = $true
    $lblUdp.Location = New-Object System.Drawing.Point(18, 108)
    $gf.Controls.Add($lblUdp)

    $txtUdp = New-Object System.Windows.Forms.TextBox
    $txtUdp.Location = New-Object System.Drawing.Point(140, 104)
    $txtUdp.Width = 240
    $gf.Controls.Add($txtUdp)

    $lblPorts = New-Object System.Windows.Forms.Label
    $lblPorts.Text = 'диапазоны через запятую, например 1024-65535'
    $lblPorts.AutoSize = $true
    $lblPorts.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
    $lblPorts.Location = New-Object System.Drawing.Point(18, 140)
    $gf.Controls.Add($lblPorts)

    $grpLists = New-Object System.Windows.Forms.GroupBox
    $grpLists.Text = 'Списки и обновления'
    $grpLists.Location = New-Object System.Drawing.Point(18, 258)
    $grpLists.Size = New-Object System.Drawing.Size(584, 106)
    $grpLists.BackColor = [System.Drawing.Color]::White
    $dlg.Controls.Add($grpLists)

    $chkIp = New-Object System.Windows.Forms.CheckBox
    $chkIp.Text = 'Фильтр IPSet (список IP-адресов)'
    $chkIp.AutoSize = $true
    $chkIp.Location = New-Object System.Drawing.Point(18, 26)
    $grpLists.Controls.Add($chkIp)

    $chkUpd = New-Object System.Windows.Forms.CheckBox
    $chkUpd.Text = 'Проверять обновления при запуске'
    $chkUpd.AutoSize = $true
    $chkUpd.Location = New-Object System.Drawing.Point(18, 56)
    $grpLists.Controls.Add($chkUpd)

    $btnIp = New-Object System.Windows.Forms.Button
    $btnIp.Text = 'Обновить IPSet'
    $btnIp.Location = New-Object System.Drawing.Point(400, 22)
    $btnIp.Size = New-Object System.Drawing.Size(160, 32)
    $btnIp.FlatStyle = 'Flat'
    $btnIp.FlatAppearance.BorderSize = 0
    $btnIp.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#0891B2')
    $btnIp.ForeColor = [System.Drawing.Color]::White
    $grpLists.Controls.Add($btnIp)

    $btnUpd = New-Object System.Windows.Forms.Button
    $btnUpd.Text = 'Проверить обновления'
    $btnUpd.Location = New-Object System.Drawing.Point(400, 60)
    $btnUpd.Size = New-Object System.Drawing.Size(160, 32)
    $btnUpd.FlatStyle = 'Flat'
    $btnUpd.FlatAppearance.BorderSize = 0
    $btnUpd.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#2563EB')
    $btnUpd.ForeColor = [System.Drawing.Color]::White
    $grpLists.Controls.Add($btnUpd)

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text = 'Сохранить'
    $btnSave.Location = New-Object System.Drawing.Point(340, 382)
    $btnSave.Size = New-Object System.Drawing.Size(120, 34)
    $btnSave.FlatStyle = 'Flat'
    $btnSave.FlatAppearance.BorderSize = 0
    $btnSave.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
    $btnSave.ForeColor = [System.Drawing.Color]::White
    $btnSave.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
    $dlg.Controls.Add($btnSave)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = 'Отмена'
    $btnCancel.Location = New-Object System.Drawing.Point(470, 382)
    $btnCancel.Size = New-Object System.Drawing.Size(120, 34)
    $btnCancel.FlatStyle = 'Flat'
    $btnCancel.FlatAppearance.BorderSize = 0
    $btnCancel.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#64748B')
    $btnCancel.ForeColor = [System.Drawing.Color]::White
    $dlg.Controls.Add($btnCancel)

    # --- текущие значения
    $mode = 'disabled'
    $tcpRange = '1024-65535'
    $udpRange = '1024-65535'
    $gameFlag = Join-Path $root 'utils\game_filter.enabled'
    if (Test-Path -LiteralPath $gameFlag) {
        foreach ($line in (Get-Content -LiteralPath $gameFlag -ErrorAction SilentlyContinue)) {
            if ($line -match '^\s*mode\s*=\s*(.+)$') { $mode = $Matches[1].Trim() }
            elseif ($line -match '^\s*tcp\s*=\s*(.+)$') { $tcpRange = $Matches[1].Trim() }
            elseif ($line -match '^\s*udp\s*=\s*(.+)$') { $udpRange = $Matches[1].Trim() }
        }
    }
    $modeIndex = switch ($mode) { 'tcp' { 1 } 'udp' { 2 } 'all' { 3 } default { 0 } }
    $cmbMode.SelectedIndex = $modeIndex
    $txtTcp.Text = $tcpRange
    $txtUdp.Text = $udpRange
    $chkIp.Checked = ((Get-IpsetState) -eq 'loaded')
    $chkUpd.Checked = Test-Path -LiteralPath (Join-Path $root 'utils\check_updates.enabled')

    $btnCancel.Add_Click({ $dlg.Close() })

    $btnSave.Add_Click({
        if (-not (Test-PortRange $txtTcp.Text) -or -not (Test-PortRange $txtUdp.Text)) {
            [System.Windows.Forms.MessageBox]::Show('Неверный диапазон портов. Пример: 1024-65535 или 1024-1934,1936-65535', 'Настройки', 'OK', 'Warning') | Out-Null
            return
        }
        $modes = @('disabled', 'tcp', 'udp', 'all')
        $newMode = $modes[$cmbMode.SelectedIndex]
        Set-Content -LiteralPath $gameFlag -Value @("mode=$newMode", "tcp=$($txtTcp.Text.Trim())", "udp=$($txtUdp.Text.Trim())") -Encoding ASCII

        $list = Join-Path $root 'lists\ipset-all.txt'
        $backup = $list + '.backup'
        $state = Get-IpsetState
        if ($chkIp.Checked) {
            if ($state -ne 'loaded') {
                if (Test-Path -LiteralPath $backup) {
                    Copy-Item -LiteralPath $backup -Destination $list -Force
                    Remove-Item -LiteralPath $backup -Force
                    Add-Log 'IPSet: восстановлен из резервной копии.' '#22C55E'
                } else {
                    [System.Windows.Forms.MessageBox]::Show('Сохранённого списка IPSet нет. Нажмите «Обновить IPSet».', 'Настройки', 'OK', 'Warning') | Out-Null
                }
            }
        } else {
            if ($state -eq 'loaded') {
                if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }
                Move-Item -LiteralPath $list -Destination $backup -Force
            }
            Set-Content -LiteralPath $list -Value '203.0.113.113/32' -Encoding ASCII
        }

        $upd = Join-Path $root 'utils\check_updates.enabled'
        if ($chkUpd.Checked) { Set-Content -LiteralPath $upd -Value 'ENABLED' -Encoding ASCII }
        else { Remove-Item -LiteralPath $upd -Force -ErrorAction SilentlyContinue }

        Add-Log 'Настройки сохранены. Изменения применятся после перезапуска обхода.' '#22C55E'
        $dlg.Close()
    })

    $btnIp.Add_Click({
        $url = 'https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/refs/heads/main/.service/ipset-service.txt'
        $list = Join-Path $root 'lists\ipset-all.txt'
        $backup = $list + '.backup'
        $btnIp.Enabled = $false
        try {
            $dlg.UseWaitCursor = $true
            $res = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30
            if ($res.StatusCode -eq 200 -and $res.Content) {
                if (Test-Path -LiteralPath $list) { Copy-Item -LiteralPath $list -Destination $backup -Force }
                Set-Content -LiteralPath $list -Value $res.Content -Encoding UTF8
                $chkIp.Checked = $true
                Add-Log 'IPSet обновлён.' '#22C55E'
                [System.Windows.Forms.MessageBox]::Show('Список IPSet обновлён.', 'Настройки', 'OK', 'Information') | Out-Null
            } else {
                throw 'пустой ответ'
            }
        } catch {
            Add-Log ('Не удалось обновить IPSet: ' + $_.Exception.Message) '#F87171'
            [System.Windows.Forms.MessageBox]::Show('Не удалось скачать список IPSet. Проверьте интернет.', 'Настройки', 'OK', 'Warning') | Out-Null
        } finally {
            $dlg.UseWaitCursor = $false
            $btnIp.Enabled = $true
        }
    })

    $btnUpd.Add_Click({
        $url = 'https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/.service/version.txt'
        $btnUpd.Enabled = $false
        try {
            $dlg.UseWaitCursor = $true
            $latest = (Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 15).Content.Trim()
            if ($latest -eq '1.10.4') {
                [System.Windows.Forms.MessageBox]::Show('Установлена последняя версия: 1.10.4.', 'Обновления', 'OK', 'Information') | Out-Null
            } else {
                $ans = [System.Windows.Forms.MessageBox]::Show("Доступна версия $latest (у вас 1.10.4).`r`n`r`nОткрыть страницу загрузки?", 'Обновления', 'YesNo', 'Question')
                if ($ans -eq 'Yes') { Start-Process 'https://github.com/Flowseal/zapret-discord-youtube/releases/latest' }
            }
        } catch {
            [System.Windows.Forms.MessageBox]::Show('Не удалось проверить обновления. Проверьте интернет.', 'Обновления', 'OK', 'Warning') | Out-Null
        } finally {
            $dlg.UseWaitCursor = $false
            $btnUpd.Enabled = $true
        }
    })

    if ($form.Visible) { $dlg.ShowDialog($form) | Out-Null } else { $dlg.ShowDialog() | Out-Null }
    $dlg.Dispose()
}

# ---------------------------------------------------------------- стратегии
$script:loading = $true
$names = @(Get-ChildItem -LiteralPath $root -Filter 'general*.bat' -File |
    ForEach-Object { $_.Name } |
    Sort-Object { [regex]::Replace($_, '\d+', { param($m) $m.Value.PadLeft(6, '0') }) })

$firstRun = (-not (Test-Path -LiteralPath $strategyFile)) -and (-not $NoFirstRun)

$stats = @(Get-TestStats)
$rec = $null
$cur = $null
$clean = @($stats | Where-Object { $_.ERR -eq 0 -and $_.OK -gt 0 })
if ($clean.Count -gt 0) {
    $rec = @($clean | Sort-Object Video, Avg)[0]
}

if ($names.Count -gt 0) {
    $initial = $null
    if (Test-Path -LiteralPath $strategyFile) {
        $initial = (Get-Content -LiteralPath $strategyFile -TotalCount 1).Trim()
    }
    if (-not $initial) {
        try { $initial = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret' -Name 'zapret-discord-youtube' -ErrorAction Stop).'zapret-discord-youtube' } catch { }
    }
    if (-not $initial -or ($names -notcontains $initial)) {
        if ($firstRun) {
            $initial = $names[0]
        } elseif ($rec -and ($names -contains $rec.Name)) {
            $initial = $rec.Name
        } else {
            $initial = 'general.bat'
        }
    }
    if ($names -notcontains $initial) { $initial = $names[0] }

    $combo.Items.AddRange([object[]]$names)
    $combo.SelectedItem = $initial
} else {
    $btnStart.Enabled = $false
    $btnInstall.Enabled = $false
}
$script:loading = $false

if ($stats.Count -gt 0 -and $combo.SelectedItem) {
    $cur = @($stats | Where-Object { $_.Name -eq [string]$combo.SelectedItem }) | Select-Object -First 1
    if ($cur) {
        $shortCur = $cur.Name -replace '^general \(', '' -replace '\)\.bat$', ''
        if ($cur.Name -eq 'general.bat') { $shortCur = 'general' }
        if ($cur.ERR -eq 0) {
            $isGood = (-not $rec) -or (($cur.Video -le ($rec.Video + 20)) -and ($cur.Avg -le ($rec.Avg + 3)))
            if ($isGood) {
                $lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#16A34A')
                $curVideo = if ($cur.Video -lt 999) { ", видео $($cur.Video) мс" } else { '' }
                $lblHint.Text = "текущая: $shortCur — $($cur.OK)/$($cur.Max)$curVideo ✓"
            } else {
                $shortRec = $rec.Name -replace '^general \(', '' -replace '\)\.bat$', ''
                if ($rec.Name -eq 'general.bat') { $shortRec = 'general' }
                $lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#D97706')
                $recVideo = if ($rec.Video -lt 999) { ", видео $($rec.Video) мс" } else { '' }
                $lblHint.Text = "совет: $shortRec — $($rec.OK)/$($rec.Max)$recVideo"
            }
        } else {
            $lblHint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#DC2626')
            $lblHint.Text = "ошибок: $($cur.ERR) — смените стратегию"
        }
    }
}

$combo.Add_SelectedIndexChanged({
    if ($script:loading) { return }
    if ($combo.SelectedItem) {
        Set-Content -LiteralPath $strategyFile -Value ([string]$combo.SelectedItem) -Encoding UTF8
        Add-Log ('Выбрана стратегия: ' + $combo.SelectedItem) '#94A3B8'
    }
})

# ---------------------------------------------------------------- действия
$btnStart.Add_Click({
    $form.UseWaitCursor = $true
    try {
        $st = Get-ZapretState
        if ($st.Service) {
            if ($st.Service.Status -eq 'Running') {
                Add-Log 'Обход уже работает как служба.' '#94A3B8'
                return
            }
            Add-Log 'Запускаю службу zapret...'
            Start-Process -FilePath 'sc.exe' -ArgumentList 'start', 'zapret' -WindowStyle Hidden -Wait
            Start-Sleep -Seconds 2
            if ((Get-Service -Name 'zapret' -ErrorAction SilentlyContinue).Status -eq 'Running') {
                Add-Log 'Служба запущена.' '#22C55E'
            } else {
                Add-Log 'Служба не запустилась. Откройте «Настройки» → «Диагностика».' '#F87171'
            }
            return
        }

        if ($st.Process) {
            Add-Log 'Обход уже запущен (winws.exe).' '#94A3B8'
            return
        }

        $sel = [string]$combo.SelectedItem
        if (-not $sel) {
            Add-Log 'Не выбрана стратегия.' '#F87171'
            return
        }
        $bat = Join-Path $root $sel
        if (-not (Test-Path -LiteralPath $bat)) {
            Add-Log ('Файл стратегии не найден: ' + $bat) '#F87171'
            return
        }

        Add-Log ('Запускаю стратегию: ' + $sel)
        $env:NO_UPDATE_CHECK = '1'
        try {
            Start-Process -FilePath $env:ComSpec -ArgumentList ('/c ""{0}""' -f $bat) -WorkingDirectory $root -WindowStyle Hidden | Out-Null
        } finally {
            Remove-Item Env:NO_UPDATE_CHECK -ErrorAction SilentlyContinue
        }
        $deadline = (Get-Date).AddSeconds(7)
        while ((Get-Date) -lt $deadline -and -not (Get-Process -Name 'winws' -ErrorAction SilentlyContinue)) {
            Start-Sleep -Milliseconds 250
        }

        if (Get-Process -Name 'winws' -ErrorAction SilentlyContinue) {
            Add-Log 'Обход включён.' '#22C55E'
        } else {
            Add-Log 'winws.exe не запустился. Проверьте «Тесты» и «Настройки» → «Диагностика».' '#F87171'
        }
    } catch {
        Add-Log ('Ошибка запуска: ' + $_.Exception.Message) '#F87171'
    } finally {
        $form.UseWaitCursor = $false
        Update-Status
    }
})

$btnStop.Add_Click({
    $form.UseWaitCursor = $true
    try {
        $st = Get-ZapretState
        if ($st.Service -and $st.Service.Status -eq 'Running') {
            Add-Log 'Останавливаю службу...'
            Start-Process -FilePath 'sc.exe' -ArgumentList 'stop', 'zapret' -WindowStyle Hidden -Wait
        }
        Stop-Process -Name 'winws' -Force -ErrorAction SilentlyContinue
        Stop-WinDivert
        Start-Sleep -Milliseconds 500
        if (Get-Process -Name 'winws' -ErrorAction SilentlyContinue) {
            Add-Log 'Не удалось остановить winws.exe.' '#F87171'
        } else {
            Add-Log 'Обход выключен.' '#22C55E'
        }
    } catch {
        Add-Log ('Ошибка остановки: ' + $_.Exception.Message) '#F87171'
    } finally {
        $form.UseWaitCursor = $false
        Update-Status
    }
})

$btnInstall.Add_Click({
    $sel = [string]$combo.SelectedItem
    if (-not $sel) { Add-Log 'Не выбрана стратегия.' '#F87171'; return }

    $st = Get-ZapretState
    if ($st.Service) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            ('Служба уже установлена. Переустановить её со стратегией "' + $sel + '"?' + "`r`n`r`n" + 'Текущее соединение будет кратко прервано.'),
            'Zapret', 'YesNo', 'Question')
        if ($answer -ne 'Yes') { return }
    }

    $form.UseWaitCursor = $true
    try {
        Add-Log ('Устанавливаю службу: ' + $sel)
        $code = Invoke-Hidden -Arguments ('install_silent "{0}"' -f $sel) -TimeoutSec 150
        $deadline = (Get-Date).AddSeconds(8)
        while ((Get-Date) -lt $deadline) {
            $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') { break }
            Start-Sleep -Milliseconds 300
        }
        $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -eq 'Running') {
            Add-Log 'Служба установлена и запущена (автозапуск).' '#22C55E'
        } elseif ($svc) {
            Add-Log ('Служба установлена, но не запущена (код ' + $code + '). Откройте «Настройки» → «Диагностика».') '#F87171'
        } else {
            Add-Log ('Не удалось установить службу (код ' + $code + ').') '#F87171'
        }
    } catch {
        Add-Log ('Ошибка установки: ' + $_.Exception.Message) '#F87171'
    } finally {
        $form.UseWaitCursor = $false
        Update-Status
    }
})

$btnRemove.Add_Click({
    $st = Get-ZapretState
    if (-not $st.Service) {
        Add-Log 'Служба не установлена.' '#94A3B8'
        return
    }
    $answer = [System.Windows.Forms.MessageBox]::Show('Удалить службу zapret и остановить обход?', 'Zapret', 'YesNo', 'Question')
    if ($answer -ne 'Yes') { return }

    $form.UseWaitCursor = $true
    try {
        Add-Log 'Удаляю службу...'
        $null = Invoke-Hidden -Arguments 'remove_silent' -TimeoutSec 60
        Stop-WinDivert
        Start-Sleep -Seconds 1
        if (Get-Service -Name 'zapret' -ErrorAction SilentlyContinue) {
            Add-Log 'Служба всё ещё установлена. Попробуйте «Настройки» → «Диагностика».' '#F87171'
        } else {
            Add-Log 'Служба удалена.' '#22C55E'
        }
    } catch {
        Add-Log ('Ошибка удаления: ' + $_.Exception.Message) '#F87171'
    } finally {
        $form.UseWaitCursor = $false
        Update-Status
    }
})

$btnTest.Add_Click({
    $ans = [System.Windows.Forms.MessageBox]::Show(
        ("Прогнать тесты всех стратегий?`r`n`r`n" +
         "Это займёт около 2 минут. Обход будет временно остановлен, результаты сохранятся в utils\test results."),
        'Тесты', 'YesNo', 'Question')
    if ($ans -eq 'Yes') { Start-TestScan }
})

$btnSettings.Add_Click({
    Show-Settings
})

$btnFolder.Add_Click({
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $root)
})

$btnRefresh.Add_Click({
    Update-Status
    Add-Log 'Статус обновлён.' '#94A3B8'
})

$btnResults.Add_Click({
    $dir = Join-Path $root 'utils\test results'
    if (Test-Path -LiteralPath $dir) {
        $f = Get-ChildItem -LiteralPath $dir -Filter '*.txt' -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($f) {
            Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $f.FullName)
            Add-Log ('Открываю результаты: ' + $f.Name) '#94A3B8'
        } else {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $dir)
        }
    } else {
        Add-Log 'Результатов тестов пока нет — нажмите «Тесты».' '#F87171'
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 2000
$timer.Add_Tick({ Update-Status })
$timer.Start()

$form.Add_FormClosed({
    $timer.Stop()
    $timer.Dispose()
})

if ($Preview) { $form.TopMost = $true }

$form.Add_Shown({
    try {
        [Win32.ConsoleHelper]::ShowWindow($form.Handle, 9) | Out-Null
        [Win32.ConsoleHelper]::SetForegroundWindow($form.Handle) | Out-Null
    } catch { }
    $form.Activate()
    if ($Preview) {
        $form.TopMost = $true
    } else {
        $form.TopMost = $true
        $form.TopMost = $false
        $form.Activate()
    }

    if ($AutoScan) {
        $form.BeginInvoke([Action]{ Start-TestScan }) | Out-Null
    } elseif ($firstRun) {
        $form.BeginInvoke([Action]{ Show-FirstRunPrompt }) | Out-Null
    }
})

Update-Status
Add-Log 'Готово. Выберите стратегию и нажмите «Включить».'
Add-Log 'Если YouTube или Discord не открываются — попробуйте другую стратегию из списка.' '#94A3B8'
if ($stats.Count -gt 0 -and $cur) {
    $parts = @("Тесты от $($cur.Date.ToString('dd.MM HH:mm'))")
    if ($rec) {
        $recVideo = if ($rec.Video -lt 999) { ", видео $($rec.Video) мс" } else { '' }
        $parts += "лучшая $($rec.Name) — $($rec.OK)/$($rec.Max)$recVideo"
    }
    $parts += "текущая $($cur.Name) — $($cur.OK)/$($cur.Max), ошибок $($cur.ERR)"
    Add-Log ($parts -join '; ') '#94A3B8'
}

if ($SettingsTest) {
    Show-Settings
    $form.Dispose()
    exit 0
}

if ($SelfTest) {
    Write-Host ('SelfTest OK: controls={0}, strategies={1}, selected={2}' -f $form.Controls.Count, $combo.Items.Count, $combo.SelectedItem)
    $form.Dispose()
    exit 0
}

[System.Windows.Forms.Application]::Run($form)
