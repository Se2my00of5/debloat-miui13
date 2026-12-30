#requires -Version 5.1
<#
    Откат изменений, сделанных clean.ps1.
    По умолчанию берёт самый свежий backups\backup-*.txt и включает/возвращает пакеты.
#>
[CmdletBinding()]
param(
    [string]$BackupFile = '',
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
$script:LogFile = Join-Path $logDir ("restore-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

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
        $devs  = @(Get-Devices)
        $ready = @($devs | Where-Object { $_.State -eq 'device' })
        if ($ready.Count -eq 1) { return $ready[0] }
        if ($ready.Count -gt 1) {
            Write-Run 'Подключено несколько устройств. Оставьте только телефон.' Red
            return $null
        }
        $dev = $devs | Select-Object -First 1
        if ($dev -and $dev.State -eq 'unauthorized') {
            $msg = "Телефон $($dev.Serial) виден, но не авторизован. Разблокируйте экран и нажмите «Разрешить отладку по USB»."
        } elseif ($dev -and $dev.State -eq 'offline') {
            $msg = "Телефон $($dev.Serial) в состоянии offline. Переподключите кабель."
        } elseif (-not $dev) {
            $msg = 'Телефон не найден. Подключите его кабелем и разблокируйте экран.'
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

Write-Run ''
Write-Run '==============================================================' Cyan
Write-Run '  Откат очистки POCO X3 Pro / MIUI 13' Cyan
Write-Run '==============================================================' Cyan

if (-not $BackupFile) {
    $files = @(Get-ChildItem -LiteralPath $backupDir -Filter 'backup-*.txt' -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    if ($files.Count -eq 0) {
        Write-Run "В папке $backupDir нет файлов backup-*.txt — откатывать нечего." Red
        Write-Run 'Если пакеты удалены без бэкапа, их можно вернуть командой: adb shell cmd package install-existing --user 0 <пакет>' Yellow
        exit 1
    }
    $BackupFile = $files[0].FullName
    Write-Run "Беру последний бэкап: $BackupFile" White
}
if (-not (Test-Path -LiteralPath $BackupFile)) {
    Write-Run "Файл бэкапа не найден: $BackupFile" Red
    exit 1
}

$entries = @()
foreach ($line in (Get-Content -LiteralPath $BackupFile -Encoding UTF8)) {
    if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
    $parts = $line.Split('|')
    if ($parts.Count -ge 2) {
        $entries += [pscustomobject]@{ Package = $parts[0].Trim(); Method = $parts[1].Trim() }
    }
}
if ($entries.Count -eq 0) {
    Write-Run 'В бэкапе нет записей о пакетах.' Yellow
    exit 0
}

Write-Run ''
Write-Run ("К восстановлению: {0} пакетов:" -f $entries.Count) White
foreach ($e in $entries) { Write-Run ("  - {0}  ({1})" -f $e.Package, $e.Method) }

if (-not $Yes) {
    Write-Run ''
    $answer = Read-Host 'Восстановить? Введите y для продолжения'
    if ($answer -notmatch '^(y|yes|д|да)$') {
        Write-Run 'Отменено.' Yellow
        exit 0
    }
}

$dev = Wait-Device
if (-not $dev) {
    Write-Run 'Телефон не готов. Подключите его, разрешите отладку и запустите скрипт снова.' Red
    exit 1
}
Write-Run "Устройство: $($dev.Serial) (online)" Green

$ok = 0
$failed = 0
Write-Run ''
foreach ($e in $entries) {
    $pkg = $e.Package
    if ($e.Method -eq 'disabled') {
        $r = Invoke-Adb shell pm enable --user 0 $pkg
        if ($r.Output -match 'new state:\s*enabled' -or ($r.Code -eq 0 -and $r.Output -notmatch 'Exception|Failure|Error')) {
            $ok++
            Write-Run ("  [OK] {0} — включён обратно" -f $pkg) Green
        } else {
            $failed++
            $err = (($r.Output -replace "`r?`n", ' ').Trim())
            Write-Run ("  [x]  {0} — не удалось включить: {1}" -f $pkg, $err) Red
        }
    }
    elseif ($e.Method -eq 'uninstalled') {
        $r = Invoke-Adb shell cmd package install-existing --user 0 $pkg
        if ($r.Code -eq 0 -and $r.Output -notmatch 'Exception|Failure|Error|Unknown package') {
            $ok++
            Write-Run ("  [OK] {0} — возвращён" -f $pkg) Green
        } else {
            $failed++
            $err = (($r.Output -replace "`r?`n", ' ').Trim())
            Write-Run ("  [x]  {0} — не удалось вернуть: {1}" -f $pkg, $err) Red
        }
    } else {
        Write-Run ("  [?] {0} — неизвестный метод в бэкапе: {1}" -f $pkg, $e.Method) Yellow
    }
}

Write-Run ''
Write-Run ("Итог: восстановлено {0}, ошибок {1}" -f $ok, $failed) Cyan
Write-Run 'Если что-то не вернулось — перезагрузка или сброс до заводских настроек вернут всё.' DarkGray
Write-Run "Лог: $($script:LogFile)" DarkGray
Write-Run ''
