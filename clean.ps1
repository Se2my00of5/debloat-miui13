#requires -Version 5.1
<#
    Очистка POCO X3 Pro (vayu) на MIUI 13 через ADB, без root.
    По умолчанию применяется профиль Safe: реклама, телеметрия, промо-приложения и заглушки.
    Профиль Extended дополнительно отключает стоковые медиа/утилиты и Google-приложения
    (только если вы ими не пользуетесь).

    Все действия обратимы: пакеты либо отключаются (pm disable-user), либо удаляются
    для текущего пользователя (pm uninstall -k --user 0). Системный раздел не трогается.
    Перед изменениями создаётся файл backups\backup-*.txt для restore.ps1.
#>
[CmdletBinding()]
param(
    [ValidateSet('Safe', 'Extended')]
    [string]$Profile = 'Safe',
    [switch]$DryRun,
    [switch]$Yes,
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

$script:LogFile = Join-Path $logDir ("debloat-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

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
    Write-Host 'ADB не найден. Ожидался platform-tools1\adb.exe в корне папки с базой или adb в PATH.' -ForegroundColor Red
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

function T {
    param([string]$Package, [string]$Description)
    [pscustomobject]@{ Package = $Package; Description = $Description }
}

# ---------------------------------------------------------------------------
# Профиль Safe: реклама, аналитика, рекомендации, промо и заглушки.
# Проверено по UAD-ng (removal: Recommended) и базе fadeltd/xiaomi-debloater (risk: safe/caution).
# ---------------------------------------------------------------------------
$safeTargets = @(
    # Реклама и телеметрия
    (T 'com.miui.msa.global'              'MSA — системная рекламная служба Xiaomi')
    (T 'com.miui.systemAdSolution'        'рекламный движок (обычно только China ROM)')
    (T 'com.miui.analytics'               'Xiaomi Analytics — телеметрия')
    (T 'com.miui.daemon'                  'MIUI Daemon — сбор данных о системе')
    (T 'com.miui.spock'                   'фоновая аналитика, отправка данных в Xiaomi')
    (T 'com.miui.uireporter'              'отчёты об использовании интерфейса')
    (T 'com.miui.misightservice'          'диагностика/телеметрия MiSight')
    (T 'com.miui.klo.bugreport'           'автоотправка отчётов о сбоях')
    (T 'com.miui.bugreport'               '«Отзывы» / багрепорты в Xiaomi')

    # Магазин и рекомендации
    (T 'com.xiaomi.mipicks'               'GetApps — магазин Xiaomi с рекомендациями и автообновлениями')
    (T 'com.miui.hybrid'                  'Quick Apps — мини-приложения с рекламой')
    (T 'com.miui.hybrid.accessory'        'дополнение Quick Apps')
    (T 'com.mi.android.globalminusscreen' 'App Vault — лента рекомендаций на минус-экране')
    (T 'com.miui.android.fashiongallery'  'Wallpaper Carousel — реклама/обои на экране блокировки')
    (T 'com.miui.yellowpage'              'Yellow Pages — справочник организаций в звонках')
    (T 'com.mi.globalbrowser'             'Mi Browser — реклама и сомнительная приватность')
    (T 'com.miui.cleaner'                 'Mi Cleaner — «чистильщик» с рекламой')
    (T 'com.miui.cleanmaster'             'старый Mi Cleaner (если присутствует)')

    # Промо-приложения и заглушки
    (T 'com.xiaomi.glgm'                  'Xiaomi Games — игровой хаб')
    (T 'com.xiaomi.gamecenter.sdk.service' 'сервис Game Center (не нужен для Game Turbo)')
    (T 'com.xiaomi.mirecycle'             'Mi Recycle — трейд-ин')
    (T 'com.mi.global.shop'               'Xiaomi Store')
    (T 'com.mi.global.pocostore'          'POCO Store')
    (T 'com.mi.global.bbs'                'Mi Community')
    (T 'com.mi.global.pocobbs'            'POCO Community')
    (T 'com.xiaomi.payment'               'Mi Credit / платёжный компонент')
    (T 'com.mipay.wallet'                 'Mi Wallet')
    (T 'com.mipay.wallet.in'              'Mi Pay (Индия)')
    (T 'com.micredit.in'                  'Mi Credit (Индия)')
    (T 'com.facebook.system'              'установщик Facebook (заглушка)')
    (T 'com.netflix.partner.activation'   'активационная заглушка Netflix')
    (T 'com.android.providers.partnerbookmarks' 'партнёрские закладки в браузере')
)

# ---------------------------------------------------------------------------
# Профиль Extended: всё из Safe + стоковые медиа с онлайн-лентами, Google-приложения
# и автообновление системных приложений Xiaomi. Ставьте осознанно.
# Базовые утилиты MIUI (Калькулятор, Заметки, Компас, FM-радио, Запись экрана,
# Сканер, Погода, ShareMe) сюда НЕ входят: рекламы и телеметрии в них нет,
# а отключение ломает привычные функции и виджеты. Если всё же нужно — добавьте
# вручную строкой вида (T 'com.miui.calculator' 'Калькулятор').
# ---------------------------------------------------------------------------
$extendedOnlyTargets = @(
    (T 'com.xiaomi.discover'              'автообновление системных приложений Xiaomi (не прошивки)')
    (T 'com.facebook.katana'              'Facebook — приложение (только если не пользуетесь)')
    (T 'com.facebook.appmanager'          'Facebook App Manager — только если не пользуетесь Facebook')
    (T 'com.facebook.services'            'Facebook Services — только если не пользуетесь Facebook')

    # Доп. сервисы и заглушки (из списков 4PDA; на основные функции не влияют)
    (T 'com.android.bookmarkprovider'     'Bookmark Provider — системный провайдер закладок')
    (T 'com.google.android.partnersetup'  'Google Partner Setup')
    (T 'com.google.android.printservice.recommendation' 'Print Service Recommendation Service')
    (T 'com.google.android.apps.turbo'    'Device Health Services (прогноз батареи)')
    (T 'com.android.wallpaperbackup'      'резервное копирование обоев')
    (T 'com.android.bluetoothmidiservice' 'Bluetooth MIDI (музыкальные клавиатуры)')
    (T 'com.google.android.projection.gearhead' 'Android Auto (заглушка)')
    (T 'com.miui.touchassistant'          'Сенсорный помощник (Quick Ball)')
    (T 'com.miui.mishare.connectivity'    'Mi Share (обмен с Xiaomi/OPPO/vivo; не ShareMe)')
    (T 'com.qualcomm.atfwd'               'Qualcomm AT / Wi-Fi Display (Miracast)')

    # Предустановленные/скачанные при первой настройке (RU): Яндекс (кроме Yandex Browser —
    # его предлагает 2-я стадия, apps.ps1), VK, видео, промо-заглушки и лишняя клавиатура
    (T 'com.yandex.searchapp'             'Яндекс')
    (T 'ru.yandex.searchplugin'           'Яндекс (второй пакет)')
    (T 'com.yandex.zen'                   'Яндекс Дзен')
    (T 'com.yandex.aliceapp'              'Алиса AI')
    (T 'ru.yandex.weatherplugin'          'Яндекс Погода')
    (T 'com.yandex.preinstallsatellite'   'yandex satellite (заглушка)')
    (T 'com.yandex.zenkitpartnerconfig'   'ZenkitPartnerConfig (заглушка)')
    (T 'com.vk.vkvideo'                   'VK Video')
    (T 'com.vk.love'                      'VK Dating')
    (T 'ru.ivi.client'                    'ivi')
    (T 'ru.more.play'                     'Okko')
    (T 'com.netflix.mediaclient'          'Netflix')
    (T 'com.booking'                      'Booking.com')
    (T 'com.ebay.mobile'                  'eBay')
    (T 'com.ebay.carrier'                 'eBay Partner Attribution (заглушка)')
    (T 'com.tencent.igxiaomi'             'PUBG MOBILE Gift Box (промо)')
    (T 'com.facemoji.lite.xiaomi'         'Keyboard for Xiaomi (Facemoji)')

    # Стоковые медиа с онлайн-контентом/рекламой (не базовые утилиты)
    (T 'com.miui.videoplayer'             'Mi Video')
    (T 'com.miui.player'                  'Mi Music')

    # Google-приложения (Play Store, GMS, Gboard, звонилка/СМС/контакты НЕ трогаем).
    # По просьбе владельца НЕ отключаем: YouTube, Google Фото, Gmail, Google Диск,
    # приложение Google (googlequicksearchbox) — они исключены из списка ниже.
    (T 'com.google.android.apps.youtube.music' 'YouTube Music')
    (T 'com.google.android.apps.maps'     'Google Карты')
    (T 'com.google.android.apps.tachyon'  'Google Meet')
    (T 'com.google.android.videos'        'Google TV (Play Фильмы)')
    (T 'com.google.android.apps.magazines' 'Google Новости')
    (T 'com.google.android.apps.podcasts' 'Google Подкасты')
    (T 'com.google.android.music'         'Play Музыка (сервис закрыт)')
    (T 'com.google.android.apps.books'    'Play Книги')
    (T 'com.google.android.apps.subscriptions.red' 'Google One')
    (T 'com.google.android.apps.googleassistant' 'Google Assistant')
    (T 'com.google.android.apps.wellbeing' 'Digital Wellbeing')
    (T 'com.google.android.calendar'      'Google Календарь')
    (T 'com.google.android.feedback'      'Market Feedback Agent')
    (T 'com.google.android.gms.location.history' 'История местоположений')
    (T 'com.google.android.federatedcompute' 'Federated Compute (телеметрия/персонализация)')
    (T 'com.google.android.ondevicepersonalization.services' 'On-device personalization (реклама/персонализация)')
    (T 'com.google.ar.lens'               'Google Lens')
    (T 'com.google.vr.vrcore'             'Google VR Services (сервис закрыт)')
)

$targets = @($safeTargets)
if ($Profile -eq 'Extended') { $targets = @($safeTargets + $extendedOnlyTargets) }

$profileTitle = if ($Profile -eq 'Safe') { 'Safe — реклама, телеметрия, промо' } else { 'Extended — Safe + стоковые приложения и Google-мусор' }

Write-Run ''
Write-Run '==============================================================' Cyan
Write-Run '  Очистка POCO X3 Pro / MIUI 13 по ADB (без root)' Cyan
Write-Run "  Профиль: $profileTitle" Cyan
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

# 2. Собираем список установленных и уже отключённых пакетов
$installed = Get-PackageSet @('shell', 'pm', 'list', 'packages')
if ($installed.Count -lt 50) {
    Write-Run "Не удалось получить список пакетов (получено $($installed.Count)). Проверьте ADB/драйверы." Red
    exit 1
}
$disabled = Get-PackageSet @('shell', 'pm', 'list', 'packages', '-d')

$present   = @()
$already   = @()
$absent    = @()
foreach ($t in $targets) {
    if ($disabled.Contains($t.Package)) { $already += $t }
    elseif ($installed.Contains($t.Package)) { $present += $t }
    else { $absent += $t }
}

Write-Run ''
Write-Run ("Найдено в системе: {0} пакетов к обработке; уже отключено: {1}; отсутствует: {2}" -f $present.Count, $already.Count, $absent.Count) White
if ($present.Count -eq 0) {
    Write-Run 'Все пакеты профиля уже отключены или отсутствуют — делать нечего.' Green
    exit 0
}

Write-Run ''
Write-Run 'Будут отключены (для текущего пользователя, обратимо):' Cyan
foreach ($t in $present) {
    Write-Run ("  - {0}  —  {1}" -f $t.Package, $t.Description)
}

Write-Run ''
Write-Run 'НЕ трогаем (можно получить bootloop/сломанные функции):' DarkYellow
Write-Run '  com.miui.securitycenter, com.miui.securityadd, com.miui.securitycore, com.lbe.security.miui,'
Write-Run '  com.xiaomi.finddevice, com.xiaomi.account, com.xiaomi.micloud.sdk, com.miui.cloudservice,'
Write-Run '  com.miui.miwallpaper, com.miui.home, com.android.updater, com.xiaomi.joyose и др.' DarkYellow

if ($DryRun) {
    Write-Run ''
    Write-Run '[DryRun] Изменения не вносились.' Yellow
    exit 0
}

if (-not $Yes) {
    Write-Run ''
    $answer = Read-Host 'Применить? Введите y для продолжения'
    if ($answer -notmatch '^(y|yes|д|да)$') {
        Write-Run 'Отменено, ничего не изменено.' Yellow
        exit 0
    }
}

# 3. Бэкап и применение
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$script:BackupFile   = Join-Path $backupDir ("backup-$timestamp.txt")
$script:BackupHeader = @(
    '# MIUI debloat backup (Poco X3 Pro / MIUI 13)',
    ("# date=" + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')),
    ("# profile=" + $Profile),
    "# format: package|method   (method: disabled = pm enable, uninstalled = cmd package install-existing)"
)

function Add-BackupEntry {
    param([string]$Package, [string]$Method)
    if (-not (Test-Path -LiteralPath $script:BackupFile)) {
        Set-Content -LiteralPath $script:BackupFile -Value $script:BackupHeader -Encoding UTF8
    }
    Add-Content -LiteralPath $script:BackupFile -Value ("{0}|{1}" -f $Package, $Method) -Encoding UTF8
}

Write-Run ''
Write-Run 'Применяю...' Cyan
$results = @()
foreach ($t in $present) {
    $pkg    = $t.Package
    $method = $null
    $r      = Invoke-Adb shell pm disable-user --user 0 $pkg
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
Write-Run ("Готово: успешно {0}, ошибок {1}, предупреждений {2}" -f $okCount, $failedCount, $warnings) Cyan
if (Test-Path -LiteralPath $script:BackupFile) {
    Write-Run "Бэкап для отката: $($script:BackupFile)" White
    Write-Run "Откат: запустите «Откат MIUI 13.bat» или restore.ps1 -BackupFile `"$($script:BackupFile)`"" White
} else {
    Write-Run 'Изменений нет, бэкап не создавался.' DarkGray
}
Write-Run "Лог: $script:LogFile" DarkGray
Write-Run ''
Write-Run 'Что ещё осталось (вручную на телефоне — ADB не может менять эти настройки):' Cyan
Write-Run '  1) Настройки → Конфиденциальность → Реклама → «Рекламный идентификатор» (отключить/удалить).'
Write-Run '  2) В поиске «Настроек» набери «реклам» и выключи всё, что найдёшь.'
Write-Run '  3) Для разработчиков → «Буфер журнала»: «Отключен», «Уровень журнала»: «Off»,'
Write-Run '     «Трассировка системы»: выключить запись — затем перезагрузить телефон.'
Write-Run ''
