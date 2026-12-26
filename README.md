# VibeSpend

Трекер расходов и доходов в строке меню macOS. Нативный SwiftUI, без Electron и аккаунтов. Синхронизируется с iPhone или Android через **свой** сервер (API + PWA в браузере) поверх VPN AmneziaWG — без App Store, платного Apple Developer и подписок.

<table>
<tr>
<td><img src="docs/screenshots/today.png" width="230" alt="Сегодня"></td>
<td><img src="docs/screenshots/income.png" width="230" alt="Доходы"></td>
<td><img src="docs/screenshots/history.png" width="230" alt="История"></td>
</tr>
<tr>
<td><img src="docs/screenshots/analytics.png" width="230" alt="Аналитика"></td>
<td><img src="docs/screenshots/settings.png" width="230" alt="Настройки"></td>
</tr>
</table>

## Возможности

- **Menu bar**: сегодняшние траты (`−1 240 ₽`) или баланс за день (`+500 ₽` / `−1 240 ₽`) — переключается в настройках.
- **Панель 340×470, четыре вкладки**:
  - **Сегодня** — сумма (автофокус, Enter добавляет), чипсы категорий, необязательный комментарий, список трат за день с удалением, итоги за сегодня и месяц.
  - **Доходы** — то же для доходов: источники (Зарплата, Фриланс, Подарки, Прочее), итоги за сегодня и месяц.
  - **История** — переключатель «Список | Аналитика». Список: траты и доходы вместе по месяцам и дням (у месяца доходы/расходы/баланс, у дня — баланс; редактировать и удалять можно здесь же). Аналитика: месяц с `‹ ›`, сводка (расходы, доходы, баланс), сравнение расходов с прошлым месяцем, среднее в день и прогноз до конца месяца для текущего месяца, кольцевая диаграмма расходов по категориям с суммами и долями, доходы по источникам с полосами.
  - **Настройки** — валюта, режим строки меню, синхронизация (адрес, токен, статус), бюджеты на месяц, категории расходов и источники дохода.
- **Редактирование записей**: карандаш у строки на Mac (форма над списком: сумма, категория/источник, комментарий; «Сохранить»/«Отмена»), тап по строке в PWA — форма наверху заполняется, тип записи фиксирован. Дата записи сохраняется, `updatedAt` обновляется, правка уезжает синком.
- **Бюджеты на месяц**: общий лимит и лимиты по категориям расходов (Настройки → «Бюджеты на месяц», пустое поле = без лимита). Прогресс: карточка в «Истории» (полоса, `потрачено / лимит`, остаток или перерасход, процент; зелёный → оранжевый с 80% → красный при превышении) и строка общего бюджета в «Сегодня». В PWA — карточка «Бюджет на месяц». Лимиты синкаются вместе с `meta`.
- **iPhone** — PWA в Safari: расход/доход, категории, итоги, бюджеты, расходы по категориям за месяц, история с редактированием и удалением; **настройки прямо с телефона** (⚙): валюта, бюджеты на месяц, добавление/удаление категорий расходов и источников дохода, токен и ручная синхронизация. Устанавливается на домашний экран; работает, пока включён VPN.
- **Синхронизация**: свой сервер на VPS, слушает только внутренний адрес VPN; токен; опрос каждые 15 с и по кнопке. Без VPN Mac-приложение работает локально и дошлёт очередь, когда VPN включён.
- **Надёжность данных**: суммы в копейках (`Int`), атомарная запись JSON, удаления — tombstones, LWW-конфликты по `updatedAt`, ночные бэкапы SQLite на сервере.
- Файлы `store.json` старых версий (v1–v3) мигрируют автоматически: записи и настройки, существовавшие до появления синка, загружаются на сервер при первом успешном синке.

## Как это работает

```
┌────────────────────┐
│ iPhone / Android   │  PWA в браузере: http://<BRIDGE_IP>:8787
└─────────┬──────────┘
          │  AmneziaWG VPN
┌─────────┴──────────┐
│  VPS: AmneziaVPN   │  контейнер AmneziaWG (awg), NAT в docker-сеть
│  хост, бридж amn*  │  адрес хоста в этой сети = <BRIDGE_IP>
│  vibespend.service │  слушает <BRIDGE_IP>:8787  →  SQLite
└─────────▲──────────┘
          │  AmneziaWG VPN (тот же сервер)
┌─────────┴──────────┐
│  Mac: VibeSpend    │  MenuBarExtra-приложение, локальный store.json
└────────────────────┘
```

- Вне VPN порт `8787` недоступен: он привязан к адресу VPN-бриджа на хосте, а не к публичному интерфейсу. Трафик и так шифруется WireGuard, поэтому HTTPS и домен не нужны.
- Сервер не хранит ничего, кроме ваших записей и настроек; наружу ходит только он сам (к нему — нет).
- На iPhone не нужно ни iOS-приложения, ни Apple Developer Account: Safari открывает PWA, «На экран „Домой“» делает из неё иконку.

## Что понадобится

- **VPS** (любой провайдер) с установленным сервером **AmneziaVPN** (протокол **AmneziaWG**) и root-доступом по SSH. Подойдёт Ubuntu 22.04+/Debian 12+ с Python 3.9+ (Docker ставится вместе с Amnezia).
  - Нужен именно AmneziaWG (или OpenVPN/WireGuard с tun-интерфейсом). Если у вас в Amnezia настроен только XRay (прокси без tun-интерфейса), этот сценарий не подойдёт: клиентам некуда маршрутизировать `<BRIDGE_IP>`.
- **Mac** с macOS 14+ и Xcode / Command Line Tools (`xcode-select --install`).
- **Телефон** — iPhone (Safari) или Android (Chrome) с приложением AmneziaVPN и тем же конфигом (на Android лучше завести отдельного клиента в Amnezia, а не использовать ключ iPhone).

## Развёртывание сервера

### Шаг 1. Узнать `<BRIDGE_IP>` — адрес хоста в сети Amnezia

AmneziaWG работает в Docker-контейнере (обычно `amnezia-awg2`). У контейнера есть интерфейс в отдельной docker-сети (`amnezia-dns-net`), и на хосте этому соответствует бридж-интерфейс вида `amn0`/`amn1`. Трафик VPN-клиентов NAT-ится в эту сеть, поэтому с iPhone и Mac виден адрес хоста на этом бридже (обычно первый адрес подсети, заканчивается на `.1`).

```bash
# 1. Имя контейнера Amnezia
docker ps --format '{{.Names}}\t{{.Image}}'          # например: amnezia-awg2  amnezia-awg2

# 2. Интерфейсы хоста: ищем бридж подсети Amnezia
ip -br addr                                          # например: amn0  UP  172.x.x.1/24  ← это <BRIDGE_IP>

# 3. Для сверки — адреса контейнера (один из них в той же /24)
docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' amnezia-awg2
```

Возьмите адрес хоста на этом бридже — дальше он везде обозначается `<BRIDGE_IP>`. Если Amnezia у вас запущена иначе (например, в `network_mode: host`), используйте любой адрес хоста, который виден VPN-клиентам, и укажите его в `VIBESPEND_HOST`.

### Шаг 2. Запустить установщик

Скопируйте каталог `server/` на VPS и запустите `deploy/install.sh` от root:

```bash
scp -r server root@<PUBLIC_SERVER_IP>:/root/vibespend
ssh root@<PUBLIC_SERVER_IP>
cd /root/vibespend
VIBESPEND_HOST=<BRIDGE_IP> bash deploy/install.sh
cat /etc/vibespend/env        # здесь VIBESPEND_TOKEN=... — это токен для Mac и iPhone
```

Что делает установщик:

- создаёт системного пользователя `vibespend` и каталоги `/opt/vibespend` (код + PWA) и `/var/lib/vibespend` (база `vibespend.db`, бэкапы);
- при первом запуске генерирует токен (`secrets.token_urlsafe(32)`) в `/etc/vibespend/env` (root:vibespend, 0640). При повторном запуске токен **не меняется**;
- ставит и запускает `vibespend.service` (systemd, `Restart=always`, слушает `--host <BRIDGE_IP> --port 8787`, порт меняется через `VIBESPEND_PORT`);
- включает `vibespend-backup.timer`: ежедневно в 04:30 UTC копия базы через SQLite Backup API в `/var/lib/vibespend/backups`, хранятся 7 последних.

Зависимостей нет: только системный `python3` (stdlib: `http.server`, `sqlite3`, `json`).

### Шаг 3. Проверить

```bash
systemctl status vibespend --no-pager
ss -tlnp | grep 8787                    # LISTEN только на <BRIDGE_IP>:8787
curl -s http://<BRIDGE_IP>:8787/health  # {"ok": true, "service": "vibespend"}
systemctl is-active vibespend-backup.timer
```

Снаружи порт отвечать не должен (проверьте с Mac **без** включённого VPN):

```bash
curl -m 3 http://<PUBLIC_SERVER_IP>:8787/health     # не должно соединиться
```

Если на VPS включён `ufw` с политикой deny, разрешите входящие на порт только с VPN-бриджа и перезапустите сервис:

```bash
ufw allow in on <bridge-iface> to <BRIDGE_IP> port 8787 proto tcp
```

### Обновление, бэкапы, смена токена

```bash
# обновление кода (токен и база сохраняются)
scp -r server root@<PUBLIC_SERVER_IP>:/root/vibespend
ssh root@<PUBLIC_SERVER_IP> 'cd /root/vibespend && VIBESPEND_HOST=<BRIDGE_IP> bash deploy/install.sh'

# бэкапы
ls -la /var/lib/vibespend/backups
systemctl start vibespend-backup.service       # сделать копию прямо сейчас

# восстановление
systemctl stop vibespend
cp /var/lib/vibespend/backups/vibespend-YYYYMMDD-HHMMSS.db /var/lib/vibespend/vibespend.db
rm -f /var/lib/vibespend/vibespend.db-wal /var/lib/vibespend/vibespend.db-shm
systemctl start vibespend

# смена токена
nano /etc/vibespend/env                         # новый VIBESPEND_TOKEN=...
systemctl restart vibespend                     # и обновите токен на Mac и iPhone
```

## Приложение для Mac

```bash
git clone https://github.com/<ваш-аккаунт>/VibeSpend.git
cd VibeSpend
./scripts/make_app.sh        # release-сборка + dist/VibeSpend.app (ad-hoc подпись)
open dist/VibeSpend.app      # иконка в Dock не появляется — сумма в строке меню
cp -R dist/VibeSpend.app /Applications/     # по желанию
```

`make_app.sh` собирает Swift Package в release, заворачивает бинарник в `.app` с `LSUIElement = 1` (только menu bar) и подписывает ad-hoc. Установщик не нужен.

### Настроить синхронизацию на Mac

Приложение работает локально сразу; синхронизация включается вручную.

**Через интерфейс**: `Настройки → Синхронизация` → адрес `http://<BRIDGE_IP>:8787`, токен из `/etc/vibespend/env`, галочка «Включить синхронизацию» → «Сохранить». Адрес и ревизия хранятся в `~/Library/Application Support/VibeSpend/sync.json`, токен — рядом в файле `token` с правами `0600` (только ваш пользователь; в отличие от Keychain, файл переживает пересборки ad-hoc подписанного приложения без запросов доступа).

**Одной командой** (сохраняет токен, включает синк, загружает существующие локальные записи на сервер и выходит):

```bash
dist/VibeSpend.app/Contents/MacOS/VibeSpend --configure-sync http://<BRIDGE_IP>:8787 <ТОКЕН>
```

Важно:

- На Mac должен быть включён AmneziaVPN с доступом к этому серверу. Пока VPN выключен, приложение работает как обычно, а в настройках показывается «Сервер недоступен — включи VPN?»; очередь отправится при следующем успешном синке (опрос раз в 15 с, плюс синк при добавлении/удалении и открытии панели).
- Данные: `~/Library/Application Support/VibeSpend/store.json` (записи, категории, бюджеты, настройки), рядом `sync.json` и `token`. Старый файл несовместимого формата сохраняется как `store.json.corrupt`.

## Телефон (iPhone / Android)

1. Установите AmneziaVPN, импортируйте конфиг этого же сервера (AmneziaWG; для второго телефона удобно добавить в Amnezia отдельного клиента) и **включите VPN**.
2. Откройте в браузере `http://<BRIDGE_IP>:8787`.
3. Вставьте токен из `/etc/vibespend/env` → «Войти».
4. **iPhone (Safari)**: «Поделиться → На экран „Домой“» — появится иконка VibeSpend, приложение откроется в полноэкранном режиме без адресной строки.
   **Android (Chrome)**: меню ⋮ → «Добавить на главный экран» — появится ярлык, который открывает приложение во вкладке Chrome. Полноценный устанавливаемый PWA (WebAPK, без адресной строки, офлайн) Chrome разрешает только по HTTPS — см. раздел «Особенности платформ» в [документации для разработчиков](docs/DEVELOPMENT.md).

В PWA: переключатель Расход/Доход, сумма (десятичная клавиатура), чипсы категорий/источников, комментарий, итоги за сегодня и месяц (расходы/доходы/баланс), бюджеты, расходы по категориям, история по дням с редактированием (тап по строке) и удалением. Кнопка ⚙ открывает «Настройки»: валюта, бюджеты на месяц (общий и по категориям), добавление и удаление категорий расходов и источников дохода, токен и «Синхронизировать сейчас». Изменения настроек уходят в `meta` и синкаются с Mac по last-write-wins (при удалении категории её бюджет удаляется и на телефоне, и на Mac). Категории и источники можно добавлять и удалять; переименования нет — старые записи удалённых категорий остаются как «Без категории» / «Без источника».

- Работает только при включённом VPN; без него внизу статус «Нет связи — включи Amnezia VPN», а на экране остаются закэшированные данные.
- «Неверный токен» — токен не совпадает с `/etc/vibespend/env`; поменяйте его через ⚙.

## API

Все `/api/*` требуют `Authorization: Bearer <ТОКЕН>`. `GET /health` — без авторизации. Время — Unix-секунды (float), суммы — в копейках/центах (целое > 0), идентификаторы — UUID.

| Метод | Путь | Назначение |
|---|---|---|
| `GET` | `/health` | проверка живости |
| `POST` | `/api/sync` | основной двусторонний синк: `{since, entries[], meta?}` → `{rev, entries[], meta}` |
| `GET` | `/api/state?since=N` | дельта без записи: всё с `rev > N` + текущая `meta` |
| `POST` | `/api/entries` | создать/обновить одну запись (удобно для шорткатов) |
| `DELETE` | `/api/entries/{id}` | пометить запись удалённой (tombstone) |

Формат записи:

```json
{
  "id": "0b6f1c3e-6a1d-4c3b-9f6e-2f5b8c1d9a10",
  "kind": "expense",
  "amountMinor": 45000,
  "categoryID": "a1000000-0000-4000-8000-000000000001",
  "note": "Обед",
  "date": 1798291800.0,
  "updatedAt": 1798291800.0,
  "deletedAt": null
}
```

`kind`: `expense` (категория из `meta.categories`) или `income` (источник из `meta.incomeCategories`); `categoryID` может быть `null`. `deletedAt` — метка tombstone, `updatedAt` — версия записи для last-write-wins.

Формат `meta`:

```json
{
  "currencySymbol": "₽",
  "categories": [{"id": "a1000000-0000-4000-8000-000000000001", "name": "Еда", "emoji": "🍽️"}],
  "incomeCategories": [{"id": "a2000000-0000-4000-8000-000000000001", "name": "Зарплата", "emoji": "💼"}],
  "budgets": [
    {"categoryID": null, "limitMinor": 6000000},
    {"categoryID": "a1000000-0000-4000-8000-000000000001", "limitMinor": 1500000}
  ],
  "updatedAt": 1798291800.0
}
```

`budgets` — месячные лимиты: `categoryID: null` — общий лимит на все расходы, иначе лимит категории расходов; суммы в копейках/центах. Сервер валидирует и хранит их вместе с `meta`; если ключа `budgets` в `meta` нет, считается пустым списком.

Как устроен синк:

- Сервер ведёт монотонный счётчик `rev`; каждый принятый апдейт получает новый `rev`. Клиент присылает `since = свой последний rev` и получает только изменения после него.
- Записи сливаются по last-write-wins (`updatedAt`): более старая версия игнорируется, более новая заменяет локальную; при равенстве на сервере остаётся уже сохранённая.
- `meta` (категории, источники, валюта, бюджеты) шлёт только устройство, которое реально её меняло (`metaDirty`); новый клиент с дефолтами ничего не затирает, а принимает серверную копию. При равных `updatedAt` побеждает сервер.
- Дефолтные категории и источники имеют одинаковые для всех устройств UUID — поэтому «свежие» устройства не осиротят записи друг друга.
- Удаление на любом устройстве создаёт tombstone, который доезжает до остальных; в интерфейсе такие записи скрыты из списков, итогов и истории.

Пример ручного вызова:

```bash
TOKEN=<ТОКЕН>
curl -s -H "Authorization: Bearer $TOKEN" http://<BRIDGE_IP>:8787/api/state?since=0

curl -s -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"since":0,"entries":[],"meta":null}' \
  http://<BRIDGE_IP>:8787/api/sync
```

## Шорткаты и Siri (опционально)

Тот же API можно дёргать из приложения «Команды» на iPhone (при включённом VPN), например для Action Button или «Эй Сири»:

- «Добавить трату»: `Ask for Input` (число) → `Get Contents of URL`: URL `http://<BRIDGE_IP>:8787/api/entries`, метод `POST`, заголовок `Authorization: Bearer <ТОКЕН>`, тело JSON:

  ```json
  {
    "id": "<UUID>",
    "kind": "expense",
    "amountMinor": 45000,
    "categoryID": null,
    "note": "Обед",
    "date": 1798291800,
    "updatedAt": 1798291800,
    "deletedAt": null
  }
  ```

  (`id` — действие `UUID`, `amountMinor` — сумма × 100, `date`/`updatedAt` — текущее время в Unix-секундах.)
- «Итоги»: `Get Contents of URL` → `GET http://<BRIDGE_IP>:8787/api/state?since=0` с тем же заголовком → посчитать суммы и показать через «Показать результат».

## Разработка и тесты

Подробное устройство проекта (архитектура, модель данных, протокол синхронизации, сервер, PWA, Mac-приложение, рецепты расширения, отладка) — в **[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)**.

```bash
swift build                     # debug-сборка
swift test                      # ядро, SyncEngine (mock-сеть) и интеграция с настоящим server.py на localhost
python3 server/test_server.py   # HTTP-тесты сервера (stdlib unittest, поднимает сервер на свободном порту)
node --check server/static/app.js
node server/test_pwa_e2e.mjs /tmp/vibespend-pwa-shots   # PWA в headless Chrome (нужны Node 22+ и Chrome/Chromium)
./scripts/make_app.sh           # release .app в dist/
```

В debug-сборке есть dev-хук для проверки вёрстки без снимков экрана (в release не попадает):

```bash
swift run VibeSpend --snapshot /tmp/vibespend-snapshots
```

Он рендерит все вкладки в светлой и тёмной теме в PNG через offscreen `NSHostingView` и выходит. Для локальной отладки PWA удобно поднять сервер на localhost (`VIBESPEND_TOKEN=... python3 server/server.py --host 127.0.0.1 --port 8787 --data-dir /tmp/vibespend-data --static server/static`) и открыть `http://127.0.0.1:8787` в браузере.

## Структура репозитория

```
Sources/VibeSpendCore/     # модели, парсер/форматтер сумм, ExpenseStore (JSON, tombstones, очередь),
                           # SyncEngine + файловое хранилище токена — без SwiftUI
Sources/VibeSpend/         # MenuBarExtra-приложение: вкладки (сегодня, доходы, история + аналитика,
                           # настройки), редактор записей, бюджеты, SyncBootstrap, DevSnapshot
Tests/VibeSpendCoreTests/  # Amounts, ExpenseStore, FileTokenStore, SyncEngine (mock), интеграция с server.py
server/
  server.py                # API + раздача PWA, Python stdlib
  backup.py                # бэкап SQLite (Backup API), ротация
  static/                  # PWA: index.html, app.js, style.css, manifest, иконки
  deploy/install.sh        # установка/обновление systemd-сервиса и таймера бэкапа
  test_server.py           # HTTP-тесты сервера
  test_pwa_e2e.mjs         # e2e-тест PWA в headless Chrome (Node, без зависимостей)
scripts/make_app.sh        # сборка .app-бандла (LSUIElement = 1, ATS local networking)
docs/DEVELOPMENT.md        # документация для разработчиков
docs/screenshots/          # скриншоты для README
```

## Документация

- **[README.md](README.md)** — этот файл: обзор, развёртывание сервера, сборка и настройка Mac-приложения, телефон, API, шорткаты.
- **[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)** — документация для разработчиков: архитектура и потоки данных, модель данных и миграции, `ExpenseStore`, протокол синхронизации и правила LWW, устройство сервера и SQLite, PWA (состояние, синк, настройки, особенности HTTP/HTTPS), Mac-приложение (экраны, файлы, как добавить экран), тесты, рецепты расширения, релиз и отладка.
- Комментарии в коде (`server/server.py`, `Sources/VibeSpendCore/*.swift`, `Sources/VibeSpend/*.swift`) и doc-комментарии у публичных типов `VibeSpendCore`.

## Безопасность

- Сервис слушает **только** адрес VPN-бриджа; порт не публикуется в интернет. Даже если публичный IP известен, `8787` снаружи закрыт.
- Авторизация — случайный bearer-токен (32 байта, `token_urlsafe`), сравнение за постоянное время.
- Трафик между устройствами и сервером идёт внутри WireGuard-туннеля AmneziaWG.
- На сервере нет сторонних зависимостей и облаков; данные лежат в SQLite на вашем VPS, бэкапы — там же (7 копий).
- Не коммитьте в репозиторий свои реальные IP, токены и `store.json`.
- Рекомендуется закрыть парольный SSH (`PasswordAuthentication no`), оставив вход по ключу.

## Лицензия

[MIT](LICENSE)
