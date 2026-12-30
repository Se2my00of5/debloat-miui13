#requires -Version 5.1
<#
    2-я стадия очистки POCO X3 Pro (MIUI 13) по ADB, без root: приложения из пользовательского раздела.
    Кандидаты = включённые сторонние приложения (pm list packages -3 -e), кроме:
      b) базовых/оставляемых приложений из $keepApps (системные пакеты -s сюда не попадают);
      c) всех пакетов из clean.ps1 (Safe + Extended).
    Для каждого кандидата спрашивает y/n (Enter = n, q = выход).
    Выбранные отключает (pm disable-user --user 0, fallback pm uninstall -k --user 0)
    и пишет backups\backup-*.txt в формате restore.ps1. Системный раздел не трогается.

    Параметры:
      -DryRun  — только показать кандидатов, ничего не менять;
      -NoWait  — не ждать телефон;
      -AdbPath — путь к adb.exe.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$NoWait,
    [string]$AdbPath = ''
)

$ErrorActionPreference = 'Stop'

# Консоль Windows: растровый шрифт (Raster Fonts) не умеет UTF-8, и кириллица пропадает.
# Поэтому включаем TrueType-шрифт (Consolas / Lucida Console), а если не вышло — переключаем
# кодовую страницу консоли на 866. Вывод в файл/канал — просто UTF-8.
function Initialize-ConsoleDisplay {
    try {
        if ([Console]::IsOutputRedirected) {
            [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
            $global:OutputEncoding = [System.Text.Encoding]::UTF8
            return
        }
        $fontSrc = @'
using System;
using System.Runtime.InteropServices;

public static class MiuiDebloatConsoleFont
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CONSOLE_FONT_INFO_EX
    {
        public uint cbSize;
        public uint nFont;
        public short dwFontSizeX;
        public short dwFontSizeY;
        public uint FontFamily;
        public uint FontWeight;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string FaceName;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetCurrentConsoleFontEx(IntPtr hConsoleOutput, bool bMaximumWindow, ref CONSOLE_FONT_INFO_EX lpConsoleCurrentFontEx);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SetCurrentConsoleFontEx(IntPtr hConsoleOutput, bool bMaximumWindow, ref CONSOLE_FONT_INFO_EX lpConsoleCurrentFontEx);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int nStdHandle);

    public static bool EnsureTrueTypeFont()
    {
        IntPtr h = GetStdHandle(-11); // STD_OUTPUT_HANDLE
        if (h == IntPtr.Zero || h == new IntPtr(-1)) return false;

        CONSOLE_FONT_INFO_EX info = new CONSOLE_FONT_INFO_EX();
        info.cbSize = (uint)Marshal.SizeOf(typeof(CONSOLE_FONT_INFO_EX));
        if (GetCurrentConsoleFontEx(h, false, ref info) &&
            (info.FontFamily & 0x04) != 0 && // TMPF_TRUETYPE
            !string.IsNullOrEmpty(info.FaceName) && info.FaceName != "Terminal")
        {
            return true; // уже TrueType — шрифт не трогаем
        }

        string[] faces = new string[] { "Consolas", "Lucida Console" };
        foreach (string face in faces)
        {
            CONSOLE_FONT_INFO_EX f = new CONSOLE_FONT_INFO_EX();
            f.cbSize = (uint)Marshal.SizeOf(typeof(CONSOLE_FONT_INFO_EX));
            f.FaceName = face;
            f.dwFontSizeX = 0;
            f.dwFontSizeY = 16;
            f.FontFamily = 54; // FF_MODERN | TMPF_TRUETYPE | TMPF_VECTOR
            f.FontWeight = 400;
            if (SetCurrentConsoleFontEx(h, false, ref f)) return true;
        }
        return false;
    }
}
'@
        if (-not ('MiuiDebloatConsoleFont' -as [type])) {
            Add-Type -TypeDefinition $fontSrc -Language CSharp -ErrorAction Stop
        }
        if ([MiuiDebloatConsoleFont]::EnsureTrueTypeFont()) {
            [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
            $global:OutputEncoding = [System.Text.Encoding]::UTF8
        } elseif ([Console]::OutputEncoding.CodePage -eq 65001) {
            # TrueType включить не удалось, а консоль в UTF-8: растровый шрифт покажет пустоту.
            [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(866)
        }
    } catch { }
}
Initialize-ConsoleDisplay

$scriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$workspaceRoot = Split-Path -Parent (Split-Path -Parent $scriptDir)
$backupDir     = Join-Path $scriptDir 'backups'
$logDir        = Join-Path $scriptDir 'logs'
New-Item -ItemType Directory -Force -Path $backupDir, $logDir | Out-Null

$script:LogFile = Join-Path $logDir ("apps-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

function Write-Run {
    param([string]$Message, [string]$Color = 'Gray')
    Write-Host $Message -ForegroundColor $Color
    try { Add-Content -Path $script:LogFile -Value $Message -Encoding UTF8 } catch { }
}

function Find-Adb {
    if ($AdbPath) {
        if (Test-Path -LiteralPath $AdbPath) { return (Resolve-Path -LiteralPath $AdbPath).Path }
        $custom = Get-Command $AdbPath -ErrorAction SilentlyContinue
        if ($custom) { return $custom.Source }
        return $null
    }
    $candidates = @(
        (Join-Path $scriptDir 'adb\adb.exe'),
        (Join-Path $scriptDir 'adb.exe'),
        (Join-Path $workspaceRoot 'platform-tools1\adb.exe'),
        (Join-Path $workspaceRoot 'platform-tools\adb.exe')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

$script:Adb = Find-Adb
if (-not $script:Adb) {
    Write-Host 'ADB не найден. Ожидался adb\adb.exe в папке скрипта или adb в PATH.' -ForegroundColor Red
    exit 1
}

function Invoke-Adb {
    # stderr от adb (предупреждения, ошибки) не должен считаться исключением PowerShell
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out  = & $script:Adb @args 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    [pscustomobject]@{ Output = (($out | Out-String).Trim()); Code = $code }
}

function Get-Devices {
    $r = Invoke-Adb devices
    $list = @()
    foreach ($line in ($r.Output -split "`r?`n")) {
        if ($line -match '^(\S+)\s+(device|unauthorized|offline|recovery|sideload|bootloader|authorizing|connecting)$') {
            $list += [pscustomobject]@{ Serial = $Matches[1]; State = $Matches[2] }
        }
    }
    return ,$list
}

function Wait-Device {
    $deadline = (Get-Date).AddSeconds(180)
    $lastMsg  = ''
    while ($true) {
        $devs = @(Get-Devices)
        $ready = @($devs | Where-Object { $_.State -eq 'device' })
        if ($ready.Count -eq 1) {
            return $ready[0]
        }
        if ($ready.Count -gt 1) {
            Write-Run 'Подключено несколько устройств. Оставьте только телефон.' Red
            return $null
        }
        $dev = $devs | Select-Object -First 1
        if ($dev -and $dev.State -eq 'unauthorized') {
            $msg = "Телефон $($dev.Serial) виден, но не авторизован. Разблокируйте экран и нажмите «Разрешить отладку по USB» (лучше с галочкой «Всегда разрешать»)."
        } elseif ($dev -and $dev.State -eq 'offline') {
            $msg = "Телефон $($dev.Serial) в состоянии offline. Переподключите кабель / перезапустите отладку."
        } elseif (-not $dev) {
            $msg = 'Телефон не найден. Подключите его кабелем, разблокируйте экран, выберите режим «Передача файлов».'
        } else {
            $msg = "Телефон $($dev.Serial) в состоянии $($dev.State). Дождитесь загрузки системы."
        }
        if ($msg -ne $lastMsg) {
            Write-Run $msg Yellow
            $lastMsg = $msg
        }
        if ($NoWait -or (Get-Date) -gt $deadline) { return $null }
        Start-Sleep -Seconds 2
    }
}

function Get-PackageSet {
    param([string[]]$Arguments)
    $r = Invoke-Adb @Arguments
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($line in ($r.Output -split "`r?`n")) {
        if ($line -match '^package:(.+)$') { [void]$set.Add($Matches[1].Trim()) }
    }
    return ,$set
}

# ---------------------------------------------------------------------------
# b) Базовые/оставляемые приложения — никогда не предлагать к отключению.
# ---------------------------------------------------------------------------
$keepApps = @(
    'com.google.android.apps.docs',       # Drive (Google Диск)
    'com.google.android.apps.photos',     # Google Фото
    'com.miui.mediaeditor',               # Gallery Editor
    'com.duokan.phone.remotecontroller',  # Mi Remote
    'cn.wps.xiaomi.abroad.lite'           # Mi Doc Viewer (WPS)
)

# Человекочитаемые названия для вывода (для незнакомых пакетов покажется только имя пакета).
$appNames = @{
    'cn.wps.xiaomi.abroad.lite'              = 'Mi Doc Viewer (WPS)'
    'com.WalkTalk.FlightMaster'              = 'Epic Plane'
    'com.booking'                            = 'Booking.com'
    'com.duokan.phone.remotecontroller'      = 'Mi Remote'
    'com.ebay.carrier'                       = 'eBay Partner Attribution'
    'com.ebay.mobile'                        = 'eBay'
    'com.facemoji.lite.xiaomi'               = 'Keyboard for Xiaomi (Facemoji)'
    'com.fugo.wow'                           = 'WoW'
    'com.google.android.apps.docs'           = 'Drive (Google Диск)'
    'com.google.android.apps.photos'         = 'Google Фото'
    'com.gtsy.annoying.punch.game'           = 'Annoying Uncle Punch Game'
    'com.igg.android.lordsmobile'            = 'Lords Mobile'
    'com.logame.puzzle.lastbullet'           = 'Last Bullet'
    'com.mad1.stresscrusher.relaxing.games'  = 'Stress Crusher - Relaxing Games'
    'com.miui.mediaeditor'                   = 'Gallery Editor'
    'com.nebula.rotaterings'                 = 'Rotate Rings'
    'com.netflix.mediaclient'                = 'Netflix'
    'com.ordinaryjoy.woodblast'              = 'Wood Blast'
    'com.paget96.batteryguru'                = 'Battery Guru'
    'com.soulcompany.bubbleshooter.relaxing' = 'Bubble Shooter Relaxing'
    'com.tencent.igxiaomi'                   = 'PUBG MOBILE Gift Box'
    'com.vitastudio.mahjong'                 = 'Vita Mahjong'
    'com.vk.love'                            = 'VK Dating'
    'com.vk.vkvideo'                         = 'VK Video'
    'com.yandex.aliceapp'                    = 'Алиса AI'
    'com.yandex.browser'                     = 'Yandex Browser'
    'com.yandex.preinstallsatellite'         = 'yandex satellite'
    'com.yandex.searchapp'                   = 'Яндекс'
    'com.yandex.zen'                         = 'Яндекс Дзен'
    'com.yandex.zenkitpartnerconfig'         = 'ZenkitPartnerConfig'
    'io.voodoo.paper2'                       = 'Paper.io 2'
    'ru.ivi.client'                          = 'ivi'
    'ru.more.play'                           = 'Okko'
    'ru.yandex.searchplugin'                 = 'Яндекс (второй пакет)'
    'ru.yandex.weatherplugin'                = 'Яндекс Погода'
    'skynet.cputhrottlingtest'               = 'CPU Throttling Test'
}

# ---------------------------------------------------------------------------
# c) Пакеты из clean.ps1 (Safe + Extended) — читаем оттуда, чтобы списки не дублировались.
# ---------------------------------------------------------------------------
$cleanFile = Join-Path $scriptDir 'clean.ps1'
$debloatPackages = New-Object 'System.Collections.Generic.HashSet[string]'
if (Test-Path -LiteralPath $cleanFile) {
    $cleanSrc = Get-Content -LiteralPath $cleanFile -Raw -Encoding UTF8
    foreach ($m in [regex]::Matches($cleanSrc, "(?m)^\s*\(\s*T\s+'([^']+)'")) {
        [void]$debloatPackages.Add($m.Groups[1].Value)
    }
}
if ($debloatPackages.Count -eq 0) {
    Write-Host 'Не удалось прочитать список пакетов из clean.ps1 (файл рядом со скриптом).' -ForegroundColor Red
    exit 1
}

Write-Run ''
Write-Run '==============================================================' Cyan
Write-Run '  Дополнительная очистка POCO X3 Pro / MIUI 13 — 2-я стадия' Cyan
Write-Run '  Случайные приложения из пользовательского раздела' Cyan
Write-Run '==============================================================' Cyan
Write-Run "ADB: $script:Adb"

# 1. Ждём устройство
$dev = Wait-Device
if (-not $dev) {
    Write-Run ''
    Write-Run 'Телефон не готов. Подключите его, разрешите отладку и запустите скрипт снова.' Red
    Write-Run "Лог: $script:LogFile" DarkGray
    exit 1
}
Write-Run "Устройство: $($dev.Serial) (online)" Green

# 2. Кандидаты: включённые сторонние приложения минус b и c
$userEnabled = Get-PackageSet @('shell', 'pm', 'list', 'packages', '-3', '-e')
if ($userEnabled.Count -eq 0) {
    Write-Run ''
    Write-Run 'Включённых сторонних приложений не найдено — всё чисто.' Green
    exit 0
}
$candidates = @($userEnabled | Where-Object { ($keepApps -notcontains $_) -and (-not $debloatPackages.Contains($_)) } | Sort-Object)

Write-Run ''
Write-Run ("Включённых сторонних приложений: {0}; из них кандидатов: {1} (базовые и списки clean.ps1 исключены)" -f $userEnabled.Count, $candidates.Count) White
if ($candidates.Count -eq 0) {
    Write-Run 'Новых приложений-кандидатов нет — всё чисто.' Green
    exit 0
}

$idx = 0
Write-Run ''
Write-Run 'Кандидаты:' Cyan
foreach ($pkg in $candidates) {
    $idx++
    if ($appNames.ContainsKey($pkg)) {
        Write-Run ("  {0,2}) {1}  —  {2}" -f $idx, $appNames[$pkg], $pkg)
    } else {
        Write-Run ("  {0,2}) {1}" -f $idx, $pkg)
    }
}

if ($DryRun) {
    Write-Run ''
    Write-Run '[DryRun] Изменения не вносились.' Yellow
    Write-Run "Лог: $($script:LogFile)" DarkGray
    exit 0
}

# 3. Опрос по одному и применение
Write-Run ''
Write-Run 'Для каждого: y — отключить, n или Enter — пропустить, q — выйти.' Cyan

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:BackupFile   = Join-Path $backupDir ("backup-$timestamp.txt")
$script:BackupHeader = @(
    '# MIUI debloat backup (Poco X3 Pro / MIUI 13)',
    ("# date=" + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')),
    '# profile=Apps-stage2',
    "# format: package|method   (method: disabled = pm enable, uninstalled = cmd package install-existing)"
)

function Add-BackupEntry {
    param([string]$Package, [string]$Method)
    if (-not (Test-Path -LiteralPath $script:BackupFile)) {
        Set-Content -LiteralPath $script:BackupFile -Value $script:BackupHeader -Encoding UTF8
    }
    Add-Content -LiteralPath $script:BackupFile -Value ("{0}|{1}" -f $Package, $Method) -Encoding UTF8
}

$results = @()
$skipped = 0
$num = 0
foreach ($pkg in $candidates) {
    $num++
    Write-Run ''
    if ($appNames.ContainsKey($pkg)) {
        Write-Run ("[{0}/{1}] {2}  —  {3}" -f $num, $candidates.Count, $appNames[$pkg], $pkg) Cyan
    } else {
        Write-Run ("[{0}/{1}] {2}" -f $num, $candidates.Count, $pkg) Cyan
    }

    $answer = ''
    $quit = $false
    while ($true) {
        $raw = Read-Host 'Отключить? [y/n] (q — выход)'
        if ($null -eq $raw) { $raw = '' }
        $raw = $raw.Trim()
        if ($raw -match '^(q|quit|exit|й|выход)$') { $quit = $true; break }
        if ($raw -match '^(y|yes|д|да)$') { $answer = 'y'; break }
        if ($raw -match '^(n|no|н|нет)?$') { $answer = 'n'; break }
        Write-Run '  Введите y (да), n (нет) или q (выход).' Yellow
    }
    if ($quit) {
        Write-Run '  выход по q' Yellow
        break
    }
    if ($answer -ne 'y') {
        $skipped++
        Write-Run '  пропущено' DarkGray
        continue
    }

    $method = $null
    $r = Invoke-Adb shell pm disable-user --user 0 $pkg
    if ($r.Output -match 'new state:\s*disabled' -or $r.Output -match 'disabled-user') {
        $method = 'disabled'
    } else {
        $short = (($r.Output -replace "`r?`n", ' ').Trim())
        if ($short.Length -gt 140) { $short = $short.Substring(0, 140) + '...' }
        Write-Run ("  ... {0}: disable не сработал ({1}), пробую uninstall --user 0" -f $pkg, $short) Yellow
        $r2 = Invoke-Adb shell pm uninstall -k --user 0 $pkg
        if ($r2.Output -match 'Success') { $method = 'uninstalled' }
    }
    if ($method) {
        Add-BackupEntry -Package $pkg -Method $method
        $results += [pscustomobject]@{ Package = $pkg; Method = $method; Status = 'ok' }
        Write-Run ("  [OK] {0} ({1})" -f $pkg, $method) Green
    } else {
        $err = (($r.Output -replace "`r?`n", ' ').Trim())
        if ($err.Length -gt 180) { $err = $err.Substring(0, 180) + '...' }
        $results += [pscustomobject]@{ Package = $pkg; Method = ''; Status = 'failed'; Error = $err }
        Write-Run ("  [x]  {0} — не удалось: {1}" -f $pkg, $err) Red
    }
}

# 4. Проверка результата
$afterInstalled = Get-PackageSet @('shell', 'pm', 'list', 'packages')
$afterDisabled  = Get-PackageSet @('shell', 'pm', 'list', 'packages', '-d')
$warnings = 0
foreach ($res in $results) {
    if ($res.Status -ne 'ok') { continue }
    if ($res.Method -eq 'disabled' -and -not $afterDisabled.Contains($res.Package)) {
        $res.Status = 'warn'
        $warnings++
        Write-Run ("  [!] {0}: команда прошла, но пакет не числится отключённым — проверьте после перезагрузки" -f $res.Package) Yellow
    }
    elseif ($res.Method -eq 'uninstalled' -and $afterInstalled.Contains($res.Package)) {
        $res.Status = 'warn'
        $warnings++
        Write-Run ("  [!] {0}: команда прошла, но пакет всё ещё в списке установленных" -f $res.Package) Yellow
    }
}

$okCount     = @($results | Where-Object { $_.Status -eq 'ok' }).Count
$failedCount = @($results | Where-Object { $_.Status -eq 'failed' }).Count

Write-Run ''
Write-Run '==============================================================' Cyan
Write-Run ("Готово: отключено {0}, пропущено {1}, ошибок {2}, предупреждений {3}" -f $okCount, $skipped, $failedCount, $warnings) Cyan
if (Test-Path -LiteralPath $script:BackupFile) {
    Write-Run "Бэкап для отката: $($script:BackupFile)" White
    Write-Run "Откат: запустите «Откат MIUI 13.bat» (возьмёт последний бэкап) или restore.ps1 -BackupFile `"$($script:BackupFile)`"" White
} else {
    Write-Run 'Изменений нет, бэкап не создавался.' DarkGray
}
Write-Run "Лог: $($script:LogFile)" DarkGray
Write-Run ''
