# Очистка POCO X3 Pro (vayu) на MIUI 13 без root

> Актуально на декабрь 2026. Всё делается по ADB, загрузчик остаётся заблокированным,
> аккаунт Xiaomi и «USB debugging (Security settings)» не нужны.

## 1. Коротко: что использовать

| Вариант | Что это | Кому |
|---|---|---|
| **`Очистка MIUI 13.bat`** (в этой папке) | Мой скрипт: профиль **Safe** — реклама, телеметрия, промо-заглушки. Сам ждёт телефон, делает бэкап, отключает пакеты, пишет лог. Откат — `Откат MIUI 13.bat`. | «нажать одну кнопку и всё» |
| [Xiaomi Debloater](https://github.com/fadeltd/xiaomi-debloater/releases/latest) (v1.1.4, Windows x64 `.exe`) | Открытый GUI только для Xiaomi: 640+ пакетов с оценкой safe/caution/danger, удаление для user 0, вкладка Removed с кнопкой Restore, встроенный гайд. | если хочется мышкой и видеть описание каждого пакета |
| [UAD-NG](https://github.com/Universal-Debloater-Alliance/universal-android-debloater-next-generation/releases/latest) (v1.3.1) | Классический открытый деблоатер для любых Android, подробные описания пакетов, disable/uninstall, экспорт выбора. Есть CLI. | если нужен максимальный контроль и перекрёстная проверка |
| Canta + Shizuku | Деблоат прямо на телефоне, без ПК. | менее безопасно: если сломать лаунчер/систему, откатывать нечем |

**Чего избегать:** старый `XiaomiADBFastbootTools.jar` от Szaki (проект заброшен, список 2020 года,
на HyperOS/MIUI 13 часто врёт), случайные «оптимизаторы» и скрипты из YouTube, Magisk-модули
(нужен root, которого нет). Все «твики» без root — это только `pm disable-user`/`pm uninstall --user 0`
и переключатели в настройках.

> Важно: **не существует безопасной кнопки «удалить всё»**. Списки из интернета противоречат
> друг другу, а на MIUI 13 удаление `com.miui.securitycenter`, `com.miui.securityadd`,
> `com.xiaomi.finddevice`, `com.xiaomi.micloud.sdk` и др. даёт bootloop. Мой скрипт использует
> только консервативный пересечённый список (UAD-ng `Recommended` + база Xiaomi Debloater
> `safe`), а всё рискованное оставляет выключенным по умолчанию.

## 2. Быстрый старт

1. На телефоне: **Настройки → О телефоне → Все параметры → 7 раз нажать на «MIUI 13»**
   (если ещё не включено), затем **Дополнительные настройки → Для разработчиков → Отладка по USB**.
   Галочку «USB debugging (Security settings)» включать **не нужно** (она требует Mi-аккаунт,
   а наши команды `pm disable-user` / `pm uninstall` / `pm enable` / `cmd package install-existing`
   работают с обычной отладкой). «Установка через USB» тоже не нужна.
2. Подключить телефон кабелем к ПК, разблокировать экран, нажать **«Разрешить отладку по USB»**
   (поставить «Всегда разрешать»).
3. Дважды кликнуть **`Очистка MIUI 13.bat`** в этой папке. Скрипт покажет список найденных
   пакетов и попросит `y`. Для расширенного профиля — **`Очистка MIUI 13 (расширенная).bat`**.
4. Перезагрузить телефон.
5. Если после первой настройки остались случайные приложения (игры, Яндекс, VK и т.п.) —
   запустить **`Дополнительная очистка приложений.bat`** (2-я стадия, см. ниже): скрипт
   покажет каждый кандидат по одному и спросит `y/n`.

Требования к ПК: Windows + PowerShell 5.1 (есть по умолчанию). **ADB уже в комплекте** —
`adb\adb.exe` (+ `AdbWinApi.dll`, `AdbWinUsbApi.dll`, `NOTICE.txt`; platform-tools 37.0.3).
Папку `debloat-miui13` можно целиком заархивировать и передать: скрипты сначала ищут
`adb\adb.exe` рядом с собой, затем `adb.exe` рядом, потом `platform-tools1` в корне базы и `PATH`.
Права администратора не нужны, интернет для работы скрипта тоже не нужен.

### Что делает скрипт

- ждёт, пока телефон появится в состоянии `device` (подсказывает, если `unauthorized`);
- читает `pm list packages` и `pm list packages -d`, трогает только реально установленные и включённые пакеты;
- создаёт `backups\backup-ГГГГММДД-ЧЧММСС.txt` (пакет + метод) **до** первых изменений;
- отключает пакет командой `pm disable-user --user 0 <пакет>`; если MIUI запрещает disable —
  fallback на `pm uninstall -k --user 0 <пакет>`;
- проверяет результат по `pm list packages` / `-d`, пишет лог в `logs\`;
- **не трогает** пользовательские данные, системный раздел и опасные пакеты;
- откат: `Откат MIUI 13.bat` (берёт последний бэкап) или
  `powershell -File restore.ps1 -BackupFile backups\backup-....txt`);
  вручную: `adb shell pm enable --user 0 <пакет>` или
  `adb shell cmd package install-existing --user 0 <пакет>`.

Dry-run без изменений: `powershell -File clean.ps1 -DryRun`.

## 3. Что именно отключается

### Профиль Safe (по умолчанию)

**Реклама и телеметрия:**

| Пакет | Что это |
|---|---|
| `com.miui.msa.global` | MSA — системная рекламная служба Xiaomi |
| `com.miui.systemAdSolution` | рекламный движок (обычно только China ROM) |
| `com.miui.analytics` | Xiaomi Analytics |
| `com.miui.daemon` | MIUI Daemon, сбор статистики |
| `com.miui.spock` | фоновая аналитика |
| `com.miui.uireporter` | отчёты об использовании UI |
| `com.miui.misightservice` | диагностика/телеметрия MiSight |
| `com.miui.klo.bugreport`, `com.miui.bugreport` | автоотчёты о сбоях и «Отзывы» |

**Магазин, рекомендации, рекламный контент:**

| Пакет | Что это |
|---|---|
| `com.xiaomi.mipicks` | GetApps — магазин Xiaomi (рекомендации + автообновления приложений) |
| `com.miui.hybrid`, `com.miui.hybrid.accessory` | Quick Apps — мини-приложения с рекламой |
| `com.mi.android.globalminusscreen` | App Vault — минус-экран с рекомендациями |
| `com.miui.android.fashiongallery` | Wallpaper Carousel (Glance) на локскрине |
| `com.miui.yellowpage` | Yellow Pages в звонках |
| `com.mi.globalbrowser` | Mi Browser |
| `com.miui.cleaner`, `com.miui.cleanmaster` | «чистильщики» с рекламой |

**Промо и заглушки:** `com.xiaomi.glgm`, `com.xiaomi.gamecenter.sdk.service`,
`com.xiaomi.mirecycle`, `com.mi.global.shop`, `com.mi.global.pocostore`,
`com.mi.global.bbs`, `com.mi.global.pocobbs`, `com.xiaomi.payment`, `com.mipay.wallet`,
`com.mipay.wallet.in`, `com.micredit.in`, `com.facebook.system`,
`com.netflix.partner.activation`, `com.android.providers.partnerbookmarks`.

### Профиль Extended (дополнительно, только осознанно)

- `com.xiaomi.discover` — автообновление **системных приложений** Xiaomi (не прошивки!).
  UAD-ng ставит `Expert`; после отключения перестают «дозагружаться» приложения Xiaomi.
- `com.facebook.katana` (приложение Facebook), `com.facebook.appmanager`,
  `com.facebook.services` — только если не пользуетесь Facebook.
- Доп. сервисы и заглушки (из списков 4PDA, на основные функции не влияют):
  `com.android.bookmarkprovider` (системный провайдер закладок),
  `com.google.android.partnersetup`, `com.google.android.printservice.recommendation`
  (рекомендации принтеров), `com.google.android.apps.turbo` (Device Health Services),
  `com.android.wallpaperbackup`, `com.android.bluetoothmidiservice` (Bluetooth MIDI),
  `com.google.android.projection.gearhead` (заглушка Android Auto),
  `com.miui.touchassistant` (Сенсорный помощник / Quick Ball — вернуть, если нужен),
  `com.miui.mishare.connectivity` (Mi Share; **не** ShareMe), `com.qualcomm.atfwd`
  (Wi-Fi Display / Miracast). Сознательно не входят: `com.bsp.catchlog`,
  `com.qti.xdivert`, `com.miui.face`.
- Предустановленные/скачанные при первой настройке (RU): Яндекс (`com.yandex.searchapp`,
  `ru.yandex.searchplugin`, Дзен, Алиса, Погода, `preinstallsatellite`, `zenkitpartnerconfig`),
  VK Video и VK Dating, ivi, Okko, Netflix, Booking.com, eBay (+ `ebay.carrier`),
  PUBG MOBILE Gift Box (`com.tencent.igxiaomi`), клавиатура Facemoji
  (`com.facemoji.lite.xiaomi`). **Yandex Browser** (`com.yandex.browser`) сюда не входит —
  его предлагает 2-я стадия (`apps.ps1`).
- Стоковые медиа с онлайн-лентами/рекламой: `com.miui.videoplayer` (Mi Video),
  `com.miui.player` (Mi Music) — отключайте, если пользуетесь другими плеерами.
- **Базовые утилиты MIUI в Extended не входят:** `com.miui.calculator` (Калькулятор),
  `com.miui.notes` (Заметки), `com.miui.compass` (Компас), `com.miui.fm` (FM-радио),
  `com.miui.screenrecorder` (Запись экрана), `com.xiaomi.scanner` (Сканер),
  `com.miui.weather2` (Погода), `com.xiaomi.midrop` (ShareMe). Рекламы и телеметрии в них
  нет (нужны только MSA/аналитика, которые отключает Safe), а без них ломаются виджеты
  и привычные функции. Если нужна замена — добавьте пакет в `$extendedOnlyTargets` вручную.
- Google-приложения: YouTube Music, Карты, Meet, Google TV, Новости, Подкасты,
  Play Музыка, Play Книги, Google One, Assistant, Digital Wellbeing, Календарь, Lens,
  VR Services, а также телеметрия/персонализация (`federatedcompute`,
  `ondevicepersonalization`, `feedback`, `location.history`).
  **Не отключаются:** Play Маркет, Google Play Services, Gboard, звонилка, СМС, контакты,
  WebView, Speech Services — иначе сломаются звонки/ввод/аккаунт Google; а также
  **YouTube, Google Фото, Gmail, Google Диск и приложение Google** (`googlequicksearchbox`) —
  исключены по просьбе владельца.

### Чего скрипт не трогает (и вам не советую)

- `com.miui.securitycenter`, `com.miui.securityadd`, `com.miui.securitycore`, `com.lbe.security.miui` —
  безопасность, разрешения, «Безопасность»; классический bootloop на MIUI.
- `com.xiaomi.finddevice` — Find Device (блокировка/сброс через аккаунт).
- `com.xiaomi.account` — аккаунт Xiaomi; без него ломается часть системных приложений (галерея и т.п.).
  У вас аккаунт и так не работает — просто оставьте пакет в покое.
- `com.xiaomi.micloud.sdk` — по отзывам на MIUI 13 способен вызвать перезагрузки/bootloop.
- `com.miui.cloudservice`, `com.miui.miwallpaper`, `com.miui.home`, `com.android.updater`,
  `com.xiaomi.xmsf`, `com.xiaomi.joyose`, `com.miui.miservice` — риск сломать OTA/обои/лаунчер/Bluetooth/троттлинг.
- `com.miui.gallery`, `com.mi.android.globalFileexplorer` — нужны для скриншотов/файлов,
  поэтому оставлены включёнными.
- Базовые утилиты MIUI (`calculator`, `notes`, `compass`, `fm`, `screenrecorder`, `scanner`,
  `weather2`, `midrop`) — не реклама и не телеметрия; в профили не входят.
- `com.android.providers.downloads` — **не** удалять; можно только `...downloads.ui` (интерфейс загрузок),
  но в скрипте этого нет.

### 2-я стадия: случайные приложения (`apps.ps1`)

`Дополнительная очистка приложений.bat` берёт включённые сторонние приложения
(`pm list packages -3 -e`) и исключает из них:
- системные пакеты (`-s`) — скрипт их не видит и не предлагает;
- базовые/оставляемые (список `$keepApps` в `apps.ps1`): Google Диск, Google Фото,
  Gallery Editor, Mi Remote, Mi Doc Viewer (WPS);
- все пакеты из `clean.ps1` (Safe + Extended) — список читается оттуда автоматически.

Остаток показывается по одному: `y` — отключить (`disable-user`, fallback
`uninstall -k --user 0`), `n`/Enter — пропустить, `q` — выход. Выбранное пишется в отдельный
`backups\backup-*.txt` (откат — `Откат MIUI 13.bat` или `restore.ps1 -BackupFile ...`),
лог — `logs\apps-*.log`. `powershell -File apps.ps1 -DryRun` — только показать кандидатов.
Запускать можно повторно: после сброса/обновления или новых случайных установок появятся
новые кандидаты.

## 4. Ручные настройки (необязательно)

Через ADB без root их не изменить: `adb shell settings put ...` блокируется
(`SecurityException: writing to settings requires android.permission.WRITE_SECURE_SETTINGS`),
а запись в `settings` разрешает только тумблер «Отладка по USB (настройки безопасности)»,
который требует рабочий аккаунт Xiaomi.

- **Настройки → Конфиденциальность → Реклама → «Рекламный идентификатор»** — отключить
  персонализацию рекламы / удалить рекламный идентификатор.
- **В поиске «Настроек» набрать «реклам»** — пройтись по всем найденным пунктам и
  выключить всё, что есть (рекламные службы, персонализация рекламы и т.п.).
- **Настройки → Расширенные настройки → Для разработчиков** (или «О телефоне» → несколько
  раз нажать на «Версия MIUI»): «Буфер журнала» → *Отключен*, «Уровень журнала» → *Off*,
  «Трассировка системы» → выключить запись. Затем перезагрузить телефон. Отключает фоновое
  логирование (`logd`), которое на MIUI может расходовать батарею.

Остальное (MSA, аналитика, GetApps и т.п.) уже отключается скриптом.

### Почему скрипт не отключает `com.android.updater`

Официальный `pm disable-user --user 0 com.android.updater` на MIUI 13/14 иногда работает
(и возвращается `pm enable`), но:
- на части сборок MIUI отвечает `SecurityException: Cannot disable miui core packages`;
- `pm uninstall` апдейтера — риск bootloop (XDA/4PDA это подтверждают, особенно на старых MIUI);
- на Poco X3 Pro прошивка давно не обновляется, так что трогать его смысла нет.

Если всё же нужно заморозить апдейтер — делайте это отдельно и с готовностью прошить телефон:
`adb shell pm disable-user --user 0 com.android.updater` (проверить: `adb shell pm list packages -d`).

## 5. Ограничения и риски

- Это **не удаление из `/system`** (раздел только для чтения без разблокировки загрузчика).
  APK остаются в прошивке, место освобождается в основном за счёт данных/обновлений приложений.
- **Сброс до заводских настроек возвращает всё.** Крупное OTA-обновление тоже может вернуть
  пакеты — после обновления проверьте список заново (`clean.ps1 -DryRun`).
- Изменения только для пользователя 0 (основной профиль). Второй профиль/гостевой не затрагиваются.
- Все действия обратимы, пока цел `backups\backup-*.txt` или пока не сделан сброс.
- Отключение `com.miui.daemon` в профиле Safe — спорное место (UAD-ng: Recommended,
  fadeltd/Xiaomi Debloater: caution, «OTA может зависеть»). Если после очистки что-то
  странно с OTA/производительностью — верните его: `pm enable --user 0 com.miui.daemon`.
- После очистки не нажимайте «Очистка/Ускорение» в «Безопасности» — MIUI может вернуть
  часть настроек рекомендаций.

## 6. Источники и ссылки

- [Xiaomi Debloater (fadeltd) — GitHub](https://github.com/fadeltd/xiaomi-debloater) ·
  [последний релиз](https://github.com/fadeltd/xiaomi-debloater/releases/latest) ·
  [база bloatware.json](https://raw.githubusercontent.com/fadeltd/xiaomi-debloater/main/bloatware.json)
- [UAD-NG — GitHub](https://github.com/Universal-Debloater-Alliance/universal-android-debloater-next-generation) ·
  [FAQ](https://uad.ng/faq/) ·
  [uad_lists.json](https://github.com/Universal-Debloater-Alliance/universal-android-debloater-next-generation/blob/main/resources/assets/uad_lists.json)
- [XDA: safe debloating MIUI13 на POCO X3 Pro EEA](https://xdaforums.com/t/safe-debloating-mui13.4429841)
  (именно там предупреждают про `com.xiaomi.micloud.sdk`, `securitycenter`, `securityadd`, `finddevice`)
- [XDA: How to uninstall bloatware from POCO X3 Pro](https://xdaforums.com/t/how-to-uninstall-bloatware-from-poco-x3-pro.4261647)
- [4PDA: POCO X3 Pro — энергопотребление (список disable-user для MIUI 13/14)](https://4pda.to/forum/index.php?showtopic=1025271&st=5740)
- [4PDA: оптимизация автономности POCO X3 Pro без root](https://4pda.to/forum/index.php?showtopic=1025271&view=findpost&p=111558048) ·
  [пост про отключение `logd`](https://4pda.to/forum/index.php?showtopic=1019673&view=findpost&p=111458863)
- [Xiaomi Debloater — guide.md (uninstall vs disable)](https://github.com/fadeltd/xiaomi-debloater/blob/main/frontend/src/guide.md)
- [Xiaomi Firmware: какие системные приложения Xiaomi безопасно удалять (2026)](https://xiaomifirmware.com/guides-and-tips/xiaomi-system-apps-explained-hyperos-packages)
- [Xiaomi Firmware: как отключить обновления (2026), почему не советуют трогать updater по ADB](https://xiaomifirmware.com/guides-and-tips/disable-updates-xiaomi-mi-phones)
- [MIUI: путь к рекламным службам и MSA](https://www.mi.com/global/support/article/KA-12885)

_Дата подготовки: декабрь 2026. Список пакетов может отличаться между Global/EEA/India ROM;
скрипт сам пропускает отсутствующие пакеты._
