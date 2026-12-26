# VibeSpend — документация для разработчиков

Здесь описано, как устроен проект внутри: архитектура, модель данных, протокол синхронизации, сервер, PWA, Mac-приложение, тесты и рецепты расширения. Пошаговая инструкция по развёртыванию, настройке и API для пользователя — в [README](../README.md).

## Оглавление

1. [Архитектура](#1-архитектура)
2. [Деньги и суммы](#2-деньги-и-суммы)
3. [Модель данных и хранилище](#3-модель-данных-и-хранилище)
4. [ExpenseStore](#4-expensestore)
5. [Синхронизация](#5-синхронизация)
6. [Сервер](#6-сервер)
7. [PWA](#7-pwa)
8. [Mac-приложение](#8-mac-приложение)
9. [Тесты и проверки](#9-тесты-и-проверки)
10. [Рецепты расширения](#10-рецепты-расширения)
11. [Релиз, деплой и соглашения](#11-релиз-деплой-и-соглашения)
12. [Отладка и частые проблемы](#12-отладка-и-частые-проблемы)

---

## 1. Архитектура

```
┌──────────────────────────────┐        ┌──────────────────────────────┐
│ iPhone / Android: браузер    │        │ Mac: VibeSpend.app           │
│ PWA (HTML/CSS/JS, без сборки)│        │ MenuBarExtra (SwiftUI)       │
│ localStorage + fetch         │        │ ExpenseStore (JSON)          │
└──────────────┬───────────────┘        │ SyncEngine (URLSession)      │
               │  HTTP/JSON             └──────────────┬───────────────┘
               │  Authorization: Bearer <token>        │  HTTP/JSON, опрос 15 с
               ▼                                       ▼  и по событиям
┌──────────────────────────────────────────────────────────────────────┐
│ VPS: vibespend.service (Python 3 stdlib, systemd)                    │
│   server.py  ──►  SQLite /var/lib/vibespend/vibespend.db (WAL)       │
│   /api/sync, /api/state, /api/entries, /api/entries/{id}, /health     │
│   / (static: index.html, app.js, style.css, manifest, иконки)        │
│   backup.py + vibespend-backup.timer (ночной бэкап, 7 копий)          │
└──────────────────────────────────────────────────────────────────────┘
        ▲ слушает только адрес VPN-бриджа Amnezia (<BRIDGE_IP>:8787)
        │ трафик клиентов идёт внутри AmneziaWG-туннеля
```

| Компонент | Где | Роль |
|---|---|---|
| `VibeSpendCore` | `Sources/VibeSpendCore/` | Библиотека без SwiftUI: модели, суммы, `ExpenseStore`, `SyncEngine`, файловое хранилище токена. Переиспользуема (например, в будущем iOS-приложении). |
| `VibeSpend` | `Sources/VibeSpend/` | Исполняемый таргет: `@main` App с `MenuBarExtra`, вкладки, настройки, dev-хуки. |
| Сервер | `server/` | `server.py` (stdlib: `http.server`, `sqlite3`, `json`), статика PWA, `backup.py`, `deploy/install.sh`, тесты. |
| PWA | `server/static/` | Один экран приложения + экран настроек, чистый JS/CSS, без сборщика и npm. |
| Тесты | `Tests/VibeSpendCoreTests/`, `server/test_server.py`, `server/test_pwa_e2e.mjs` | Swift Testing, Python `unittest`, headless Chrome по CDP. |

Принципы, которых стоит держаться при изменениях:

- **Local-first**: Mac-приложение полностью работает без сервера; синк — надстройка. PWA без связи показывает кэш из `localStorage` и держит очередь `pending`.
- **Ноль внешних зависимостей**: Swift Package без SPM-зависимостей; сервер — только stdlib Python 3.9+; PWA — без npm.
- **Один JSON на Mac**: `store.json` пишется целиком атомарно (`Data.write(options: .atomic)`), объёмы — личный трекер, не миллионы записей.
- **Деньги — целые копейки** (`Int`), никакой плавающей арифметики.
- **Сервер не знает про Swift** и не хранит ничего, кроме записей и `meta`; вся логика слияния — на клиенте и в правилах LWW сервера.
- **Терпимое декодирование**: файлы и ответы старых версий должны читаться после добавления полей.
- **Никаких секретов в репозитории**: реальные IP, токены и `store.json` — только в примерах-плейсхолдерах (`<BRIDGE_IP>`, `<PUBLIC_SERVER_IP>`, `<ТОКЕН>`).

`Package.swift`: `swift-tools-version: 6.0`, `platforms: [.macOS(.v14)]`, `defaultLocalization: "ru"`. Таргеты: `VibeSpendCore` (library), `VibeSpend` (executable, зависит от core), `VibeSpendCoreTests` (testTarget, зависит от core). Swift 6 language mode: стор и UI-состояние изолированы на `@MainActor`.

---

## 2. Деньги и суммы

`Sources/VibeSpendCore/Amounts.swift`.

- `AmountParser.parseMinor(_:) -> Int?` — парсит пользовательский ввод: убирает любые пробелы (включая NBSP), запятую меняет на точку, допускает не более двух знаков после разделителя, не более 9 цифр целой части, только ASCII-цифры; отрицательные и ноль → `nil`. Примеры: `"1 234,50"` → `123450`, `"99.9"` → `9990`, `",50"` → `50`, `"12,345"` → `nil`.
- `AmountFormatter.string(minor:symbol:showMinus:showPlus:) -> String` — группировка тысяч пробелом, дробная часть через запятую только если не нулевая, символ валюты через пробел.
  - `showMinus` — префикс `−` (U+2212) для положительных (итоги трат, заголовок меню).
  - `showPlus` — префикс `+` для положительных (балансы); отрицательные всегда получают `−`; ноль — без знака.
- В `StoreData` месячные бюджеты `limitMinor` и суммы записей — в минорных единицах; в PWA есть зеркальные `parseAmount`/`formatMinor`.

---

## 3. Модель данных и хранилище

`Sources/VibeSpendCore/Models.swift`.

### Сущности

| Тип | Поля | Комментарий |
|---|---|---|
| `Category` | `id: UUID`, `name`, `emoji` | Категория расходов или источник дохода — одна и та же структура. |
| `Expense` | `id`, `amountMinor`, `categoryID: UUID?`, `note`, `date`, `updatedAt`, `deletedAt: Date?` | `deletedAt != nil` — tombstone. |
| `Income` | `id`, `amountMinor`, `sourceID: UUID?`, `note`, `date`, `updatedAt`, `deletedAt: Date?` | Аналог расхода; на проводе `sourceID` едет как `categoryID`. |
| `Budget` | `categoryID: UUID?`, `limitMinor` | `categoryID == nil` — общий лимит; `id` — `"overall"` или UUID строкой. |
| `BudgetProgress` | `budget`, `spentMinor` + вычисляемые `remainingMinor`, `isOver`, `fraction`, `percent` | Прогресс месяца. |
| `CategorySlice` | `categoryID?`, `name`, `emoji`, `amountMinor`, `share: Double` | Доля для аналитики; `id` — UUID или `"none"`. |
| `MonthSummary` | `monthStart`, `expenseMinor`, `incomeMinor`, `previousExpenseMinor` + `netMinor`, `expenseChangeMinor`, `expenseChangeFraction: Double?` | `expenseChangeFraction == nil`, если в прошлом месяце расходов не было. |
| `EntryKind` | `expense`, `income` | Строковый enum для провода и истории. |
| `HistoryItem` | `id`, `kind`, `amountMinor`, `categoryID?`, `emoji`, `title`, `note`, `date` | Унифицированная строка списка/редактора; `categoryID` — категория или источник. |
| `RemoteEntry` | как запись на проводе | Вход для `ExpenseStore.applyRemote`. |
| `DayGroup` / `MonthGroup` | суммы `expenseMinor`/`incomeMinor`, `items`/`days`, `netMinor` | Группировка истории (только живые записи). |

`Expense` и `Income` имеют кастомный `init(from:)`: `updatedAt` при отсутствии берётся равным `date`, `deletedAt` — `nil` (нужно для файлов v1/v2). `Budget` кодируется синтезированно: при `categoryID == nil` ключ `categoryID` может отсутствовать в JSON — сервер и Swift-декодер это допускают.

### `StoreData` (версия 4)

| Поле | Назначение |
|---|---|
| `version: Int` | `StoreData.currentVersion == 4`; при загрузке старых файлов поднимается в памяти. |
| `currencySymbol: String` | Символ валюты (до 4 символов при редактировании). |
| `menuBarMode: MenuBarMode` | `.spending` / `.balance` — **локальная** настройка Mac, в `meta` не синкается. |
| `metaUpdatedAt: Date` | Штамп последней локальной правки категорий/источников/бюджетов/валюты. Для нового стора — `defaultMetaUpdatedAt` (epoch 0). |
| `metaDirty: Bool` | `true` — есть неотправленные правки `meta`. Новый стор создаётся с `true` (дефолты с epoch 0 уезжают только в пустой сервер; при равенстве побеждает сервер). |
| `categories`, `incomeCategories`, `budgets` | Синкаемая `meta`. |
| `expenses`, `incomes` | Включая tombstones. |
| `dirtyEntryIDs: [UUID]` | Записи, созданные/изменённые/удалённые локально и ещё не принятые сервером. |

Декодер `StoreData` толерантный (`decodeIfPresent`): файлы v1 (нет доходов, источников и режима строки меню), v1/v2 (нет `metaUpdatedAt`, `metaDirty`, `dirtyEntryIDs`) и v1–v3 (нет `budgets`) читаются и получают дефолты. Миграция в `ExpenseStore.init`:

- `version < 3` (до синка): `version = 4`, все существующие записи попадают в `dirtyEntryIDs`, `metaDirty = true` — первый синк загрузит их на сервер;
- `version == 3`: `version = 4`, `budgets = []`; `dirtyEntryIDs` и `metaDirty` не трогаются.

**Детерминированные дефолты.** `StoreData.defaultExpenseCategories` / `defaultIncomeCategories` имеют фиксированные UUID (`A1000000-0000-4000-8000-00000000000X` для расходов, `A2000000-…` для доходов) и одинаковы на всех устройствах. Это важно: два «свежих» устройства, обменявшиеся дефолтной `meta` (одинаковый `updatedAt = 0`), не осиротят записи друг друга. Не заменяйте их на случайные `UUID()`.

### Файлы на Mac

`~/Library/Application Support/VibeSpend/`:

| Файл | Содержимое |
|---|---|
| `store.json` | `StoreData` (JSONEncoder `.prettyPrinted, .sortedKeys`, даты — стандартные Double секунды от 2001-01-01). Нечитаемый файл сохраняется рядом как `store.json.corrupt`, стор стартует с дефолтов. |
| `sync.json` | `SyncState { serverURLString, enabled, rev }`. |
| `token` | Токен синхронизации, права `0600`. |

`FileTokenStore` выбран вместо Keychain осознанно: ad-hoc подпись меняет cdhash при каждой пересборке, и Keychain начинает спрашивать доступ (или отказывать). Файл с правами `0600` переживает пересборки; токен действует только внутри VPN.

---

## 4. ExpenseStore

`Sources/VibeSpendCore/ExpenseStore.swift` — `@MainActor @Observable final class`. В `init` инжектируются `fileURL`, `calendar` и `clock: () -> Date` (тесты используют фиксированный UTC-календарь и фиксированное время).

### Группы API

- **Чтение**: `currencySymbol`, `menuBarMode`, `categories`, `incomeCategories`, `budgets`, `expenses`/`incomes` (**только живые**, без tombstones; для синка движок читает `store.data.expenses` напрямую), `budget(for:)`, `category(for:)`, `incomeSource(for:)`, `categoryLabel(for:)` (фолбэк `("❔", "Без категории")`), `sourceLabel(for:)` (`("❔", "Без источника")`).
- **Итоги**: `todayTotalMinor`, `monthTotalMinor`, `todayIncomeMinor`, `monthIncomeMinor`, `todayBalanceMinor`, `monthBalanceMinor`, `menuBarTitle`, `signedString(minor:)`.
- **Списки/история**: `todayExpenses()`, `todayIncomes()` (новые сверху), `item(for:)` → `HistoryItem`, `history()` → `[MonthGroup]` (месяцы и дни по убыванию; в каждом дне `items` отсортированы по дате вниз, суммы `expenseMinor`/`incomeMinor`).
- **Бюджеты**: `spentMinor(categoryID:inMonthOf:)` (`categoryID == nil` — все расходы месяца), `budgetProgress(inMonthOf:)` (сначала общий, затем категории в порядке списка), `setBudget(categoryID:limitMinor:)` (nil или `<= 0` — удалить), `setBudgets(_:)` (пакетно, один `touchMeta`/`save`).
- **Аналитика**: `monthStart(containing:)`, `shiftMonth(_:by:)`, `incomeMinor(inMonthOf:)`, `totals(inMonthOf:)`, `expensesByCategory(inMonthOf:)`, `incomeBySource(inMonthOf:)`, `monthSummary(forMonthStart:)`. В разбивках записи без категории **и записи удалённых категорий** сливаются в один срез `categoryID == nil`; сортировка — по сумме вниз, затем по имени.
- **Мутации**: `add(amountMinor:categoryID:note:at:)`, `addIncome(amountMinor:sourceID:note:at:)`, `delete(id:)`, `deleteIncome(id:)`, `updateExpense(id:amountMinor:categoryID:note:)`, `updateIncome(id:amountMinor:sourceID:note:)`; `addCategory(name:emoji:)`, `deleteCategory(id:)` (удаляет и бюджет категории), `addIncomeSource(name:emoji:)`, `deleteIncomeSource(id:)`, `setCurrencySymbol(_:)`, `setMenuBarMode(_:)`.
- **Для синка**: `applyRemote(_ incoming: [RemoteEntry]) -> Bool`, `applyRemoteMeta(categories:incomeCategories:budgets:currencySymbol:updatedAt:) -> Bool`, `markEntriesSynced(_ synced: [(id: UUID, updatedAt: Date)])`, `markMetaSynced()`, `markAllDirty(_ ids: [UUID])`, `save()`.

### Инварианты штампов

- `add`/`addIncome`: `date = date ?? clock()`, `updatedAt = clock()`, `id` попадает в `dirtyEntryIDs`.
- `updateExpense`/`updateIncome`: дата записи сохраняется; `updatedAt = max(now, old + 0.001)` (строго новее даже при «замороженных» часах); запись снова помечается dirty; удалённые/несуществующие записи и `amountMinor <= 0` → `false`.
- `delete`/`deleteIncome`: `stamp = max(now, old.updatedAt + 0.001)`, `deletedAt = stamp`, `updatedAt = stamp`, dirty. Повторное удаление — no-op.
- `touchMeta()`: `metaUpdatedAt = max(now, old + 0.001)`, `metaDirty = true`; вызывается при изменении категорий/источников/бюджетов/валюты. `setMenuBarMode` — локальная настройка, `touchMeta` не вызывает.
- `applyRemote`: LWW по `updatedAt` — если локальная запись не старше входящей (`localUpdated >= remote.updatedAt`), входящая игнорируется (локальная остаётся dirty и уедет следующим синком). Если входящая новее — запись заменяется (или появляется), `dirtyEntryIDs` для неё очищается.
- `applyRemoteMeta`: применяет `meta` (категории, источники, бюджеты, валюта, `metaUpdatedAt`), если `updatedAt >= data.metaUpdatedAt` (**равенство — в пользу сервера**, так сходятся устройства на дефолтах с epoch 0).
- `markEntriesSynced`: снимает dirty только если запись не изменилась, пока шёл запрос (`currentUpdated <= отправленный updatedAt`); иначе правка остаётся в очереди.

---

## 5. Синхронизация

`Sources/VibeSpendCore/SyncClient.swift`, `server/server.py`, `server/static/app.js`.

### Провод (JSON)

Время — Unix-секунды (Double, `.secondsSince1970` у `JSONEncoder`/`JSONDecoder` движка), суммы — целые минорные единицы, id — UUID-строки.

```jsonc
// POST /api/sync
{
  "since": 12,
  "entries": [ /* WireEntry: id, kind, amountMinor, categoryID?, note, date, updatedAt, deletedAt? */ ],
  "meta": { /* WireMeta или null */ }
}
// 200 OK
{
  "rev": 15,
  "entries": [ /* все записи (и tombstones) с rev > since, по возрастанию rev */ ],
  "meta": { "currencySymbol": "₽", "categories": [], "incomeCategories": [], "budgets": [], "updatedAt": 0.0 }
}
```

- `WireEntry.categoryID` — категория расходов для `expense` и источник дохода для `income`.
- `WireMeta.budgets` при декодировании опционален (серверы до бюджетов → `[]`); `WireMeta` имеет явный memberwise-init с `budgets = []` для удобства тестов.
- Ошибки: `400 {"error": "…"}`, `401 {"error": "unauthorized"}`, `404 {"error": "not found"}`.

### Правила сервера

- **Ревизия `rev`** — монотонный счётчик в таблице `counters`; каждый принятый апдейт (запись или `meta`) увеличивает его на 1 в той же транзакции.
- **Записи**: входящая принимается, если записи с таким `id` нет или `incoming.updatedAt > existing.updated_at` (строго); равенство — идемпотентный повтор, апдейт пропускается. Upsert идёт с `rev = nextRev()`.
- **`meta`**: принимается, если строки ещё нет или `incoming.updatedAt > existing.updated_at`. Хранится целиком (JSON-строка в `meta.value`) с `updated_at` клиента и `rev`.
- **`DELETE /api/entries/{id}`**: сервер сам ставит `deletedAt = now`, `updatedAt = max(now, existing + 0.001)`, новый `rev`; возвращает `{rev, entries: [tombstone], meta}`.
- **`POST /api/entries`**: upsert одной записи, возвращает `{rev, accepted: Bool}`.

### `SyncEngine` (Mac)

`@MainActor @Observable final class`.

- Состояние: `phase: Phase` (`.disabled`, `.idle`, `.syncing`, `.synced(Date)`, `.failed(String)`), `lastSyncedAt`, `serverURLString`, `enabled`, `rev`, `token`.
- Зависимости: `store`, `stateURL` (по умолчанию `sync.json` рядом со `store.json`), `tokenStore` (по умолчанию `FileTokenStore` рядом `token`), `session` (по умолчанию ephemeral `URLSession`, таймауты 5/10 с, `waitsForConnectivity = false`), `clock`.
- `configure(serverURLString:token:enabled:)`: сохраняет токен (если изменился), адрес, флаг; при смене URL сбрасывает `rev = 0` и вызывает `store.markAllDirty(все id)` (полная перезагрузка на новый сервер); при `enabled` запускает `requestSync()`, иначе `phase = .disabled`.
- `requestSync()`: fire-and-forget; если синк уже идёт — ставит `needsAnotherSync` (коалесцирование).
- `syncNow()`:
  1. Проверки: `enabled`; непустой токен («Укажи токен синхронизации»); непустой и валидный http(s) URL («Укажи адрес сервера» / «Некорректный адрес сервера»).
  2. `pending = pendingEntries()` — записи из `dirtyEntryIDs` (включая tombstones), `sentMeta = currentMeta()` — `nil`, если `!store.data.metaDirty`, иначе `WireMeta` с `store.data.metaUpdatedAt`.
  3. `POST /api/sync` с `Authorization: Bearer <token>`; таймаут/сеть → `.failed("Сервер недоступен — включи VPN?")` (или «Нет связи с сервером»), `401` → «Неверный токен», прочие коды → «Ошибка сервера…».
  4. `apply(decoded, pushed: pending, sentMeta: sentMeta)`:
     - `store.applyRemote(entries)` (LWW);
     - если ответ содержит `meta` — `store.applyRemoteMeta(...)` (применится, если `>=` локального `metaUpdatedAt`);
     - если `sentMeta != nil` и `meta.updatedAt >= sentMeta.updatedAt` — `store.markMetaSynced()`;
     - `store.markEntriesSynced(pushed)`;
     - `rev = max(rev, response.rev)`; `persistState()`; `phase = .synced(now)`.
  5. `finishSync()` — при `needsAnotherSync` запускает ещё один проход.
- `startAutoSync(interval: .seconds(15))` — цикл `Task` на MainActor: спит, затем `syncNow()` (если `enabled`). Дополнительные триггеры в UI: `requestSync()` после add/update/delete (`TodayTabView`, `IncomeTabView`, `EntryRow`, `EntryEditorCard` через `onSaved`), при открытии панели (`MenuBarContentView.onAppear`), кнопка «Синхронизировать» в настройках.

### Сценарии LWW (шпаргалка)

| Локально | Сервер / другое устройство | Результат |
|---|---|---|
| Нет записи | Пришла запись | Добавляется, не dirty. |
| dirty, `T_local > T_remote` | В ответе старая копия | Локальная остаётся, `applyRemote` игнорирует; уедет следующим синком. |
| dirty, `T_local < T_remote` | В ответе более новая | Заменяется на серверную, dirty снимается. |
| Удалено локально (tombstone) | — | Уезжает с `deletedAt != nil`, на других устройствах скрывается из UI. |
| `metaDirty == false` | Любая `meta` | Принимается серверная (в т.ч. с равным `updatedAt`). |
| `metaDirty == true` | Сервер принял нашу | Эхо с нашим `updatedAt` → `metaDirty = false`. |
| `metaDirty == true`, сервер новее | `updatedAt` сервера больше | Применяется серверная, `metaDirty = false`. |
| Правка во время запроса | Эхо старой отправленной | `incoming.updatedAt < meta.updatedAt` → локальная не затирается, dirty остаётся. |

### PWA

PWA повторяет логику движка на JS: `pending: Map` (записи к отправке) и `metaDirty` в `localStorage`; `applyResponse` сравнивает `updatedAt` так же, как `SyncEngine` (см. [PWA](#7-pwa)).

---

## 6. Сервер

`server/server.py` — один файл, Python 3.9+ (проверено на 3.9 и 3.14), без pip-зависимостей.

### CLI и конфигурация

```
python3 server.py --host <ip> --port 8787 --data-dir <dir> --static <dir> [--token <str>]
```

Токен: `--token` или env `VIBESPEND_TOKEN` (минимум 16 символов). По умолчанию `--host 127.0.0.1`, `--port 8787`, `--data-dir ./data`, `--static ./static`.

### SQLite

Файл `<data-dir>/vibespend.db`, WAL, `busy_timeout = 10000`, каждое соединение — на запрос; записи защищены `threading.Lock` + `BEGIN IMMEDIATE`.

```sql
CREATE TABLE entries (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,              -- 'expense' | 'income'
  amount_minor INTEGER NOT NULL,
  category_id TEXT,                -- категория или источник
  note TEXT NOT NULL DEFAULT '',
  date REAL NOT NULL,
  updated_at REAL NOT NULL,
  deleted_at REAL,                 -- tombstone
  rev INTEGER NOT NULL
);
CREATE INDEX idx_entries_rev ON entries(rev);

CREATE TABLE meta (
  key TEXT PRIMARY KEY,            -- всегда 'meta'
  value TEXT NOT NULL,             -- JSON: currencySymbol, categories, incomeCategories, budgets
  updated_at REAL NOT NULL,
  rev INTEGER NOT NULL
);

CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL); -- 'rev'
```

### Класс `Store`

- `state(since)` → `{rev, entries: [rev > since], meta}`; `_row_to_meta` добавляет `budgets: []` для старых строк и `updatedAt`.
- `sync(since, entries, meta)` — в одной транзакции применяет все входящие записи и (если передана) `meta`, затем возвращает `_state(conn, since)` на том же соединении.
- `upsert_single(entry)`, `delete_entry(entry_id)` — см. правила выше.

### HTTP (`Handler`)

- `GET /health` → `{"ok": true, "service": "vibespend"}` без авторизации.
- `GET /api/state?since=N` — `since` целое ≥ 0 (иначе 400).
- `POST /api/sync`, `POST /api/entries`, `DELETE /api/entries/{uuid}`.
- Всё остальное (`GET`) — статика из `--static`: только «плоские» имена (`/` → `index.html`; `/` в имени, `..`, имена с точкой в начале запрещены), `Cache-Control: no-cache` кроме `.png` (`public, max-age=3600`), `X-Content-Type-Options: nosniff`; ответы API — `no-store`.
- Авторизация: `Authorization: Bearer <token>`, сравнение `hmac.compare_digest`; иначе `401 {"error":"unauthorized"}`.
- `Server`-класс — `ThreadingHTTPServer` с `daemon_threads = True`.

### Валидация (всегда возвращает `400 {"error": "…"}`)

| Объект | Правила |
|---|---|
| Запись | `id` — UUID; `kind ∈ {expense, income}`; `amountMinor` — целое > 0 (не bool); `categoryID` — UUID или `null`/отсутствует; `note` — строка ≤ 1000; `date`, `updatedAt` — конечные числа; `deletedAt` — число или `null`. |
| `meta` | `currencySymbol` — непустая строка ≤ 8; `categories`, `incomeCategories` — списки ≤ 200 категорий; категория: `id` UUID, `name` непустая строка ≤ 100, `emoji` строка ≤ 16; `updatedAt` — число. |
| `budgets` (в `meta`, необязательное поле, по умолчанию `[]`) | список ≤ 200; элемент: `categoryID` — UUID или `null`/отсутствует; `limitMinor` — целое > 0 (не bool). |
| `/api/sync` | `since` — целое ≥ 0; `entries` — список (≤ 50 000); `meta` — объект или `null`/отсутствует. |
| Тело запроса | ≤ 2 МБ, валидный JSON. |

### Бэкапы и установка

- `backup.py <source.db> <backup-dir> <keep>`: открывает базу read-only URI, копирует через `sqlite3.Connection.backup()` во временный файл, переименовывает, удаляет старые копии (по умолчанию `keep = 7`). Запускается `vibespend-backup.service` по таймеру `vibespend-backup.timer` (ежедневно 04:30 UTC, `Persistent=true`), бэкапы — `/var/lib/vibespend/backups/vibespend-YYYYMMDD-HHMMSS.db`.
- `deploy/install.sh` (root): создаёт пользователя `vibespend`; раскладывает `/opt/vibespend/{server.py,backup.py,static/*}`; `/var/lib/vibespend` и `backups` (владелец `vibespend`); `/etc/vibespend/env` (root:vibespend, 0640, генерирует `VIBESPEND_TOKEN` при первом запуске, добавляет `PYTHONDONTWRITEBYTECODE=1`; повторный запуск токен не меняет); пишет юниты `vibespend.service` (`Restart=always`, `RestartSec=3`, `NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome=yes`, `PrivateTmp=yes`, `ReadWritePaths=/var/lib/vibespend`, `After=network-online.target docker.service`) и `vibespend-backup.{service,timer}`; `daemon-reload`, `enable --now`, перезапуск сервиса. Обязательная переменная — `VIBESPEND_HOST` (адрес VPN-бриджа), опционально `VIBESPEND_PORT` (8787).
- Если `amn*`-бридж ещё не создан при загрузке, bind падает → systemd перезапускает сервис каждые 3 с, пока сеть не появится.

---

## 7. PWA

`server/static/`: `index.html`, `style.css`, `app.js`, `manifest.webmanifest`, `apple-touch-icon.png` (180), `icon-512.png`. Без сборки; язык — ES2017+, `'use strict'`, один IIFE в `app.js`.

### Экраны (`index.html`)

- `#auth-screen` — ввод токена (первый запуск или 401).
- `#main-screen` — форма добавления/редактирования (`.add-card`), итоги `#totals` (две карточки + `budgetRowsHtml` + `categoryBreakdownHtml`), история `#history`, кнопки в шапке: ⚙ (`#settings-btn`) и ⟳ (`#sync-now`).
- `#settings-screen` — «Настройки»: валюта (`#settings-currency`), бюджеты (`#settings-budgets` + `#settings-budgets-save`), категории расходов (`#settings-expense-categories`, `#settings-category-emoji/-name/-add`), источники дохода (`#settings-income-categories`, `#settings-source-*`), токен (`#settings-token`, `#settings-token-save`), `#settings-sync-now`, подсказки.
- `#statusbar` — фиксированный статус-бар (точка + текст), скрыт на экране авторизации.

CSS: переменные светлой/тёмной темы (`prefers-color-scheme`), `env(safe-area-inset-*)`, шрифт 16px у `input` (чтобы iOS не зумил), touch-targets ≥ 34–44px.

### Состояние

| Что | Где |
|---|---|
| `token` | `localStorage["vibespend.token"]` |
| `rev`, `meta`, `metaDirty`, `entries[]`, `pending[]` | `localStorage["vibespend.cache.v1"]` (JSON; `entries`/`pending` — массивы wire-записей) |
| `entries: Map<id, entry>` | все известные записи, включая tombstones |
| `pending: Map<id, entry>` | записи к отправке (новые, изменённые, tombstones) |
| `kind`, `selectedCategory`, `editingId` | состояние формы |
| `syncInFlight`, `syncQueued` | коалесцирование синка |

`normalizeMeta(raw)` приводит `meta` к `{currencySymbol, categories, incomeCategories, budgets, updatedAt}` и используется при загрузке кэша, из ответа сервера и при отправке.

### Синхронизация

- `sync({silent})`: если `metaDirty`, шлёт `meta` (глубокая копия-снимок), иначе `meta: null`; `entries` — `pending.values()`.
- `applyResponse(response, sentPending, sentMeta)`:
  - `meta`: если `!metaDirty` — принимаем серверную всегда; если `metaDirty` и `incoming.updatedAt >= meta.updatedAt` — принимаем и снимаем `metaDirty` (только если `sentMeta` не старше входящей); если правили во время запроса — локальная остаётся, `metaDirty` остаётся.
  - `entries`: входящая применяется, если локальная (pending или entries) не новее; `pending` очищается для отправленных, если сервер вернул ту же или более новую версию.
  - `rev = max(rev, response.rev)`; `saveCache()`; при принятии `meta` — `renderSettings(false)` (пропускает перерисовку, если фокус в поле ввода настроек).
- Статусы (`setSyncState`): `idle` (серый), `syncing` (синий, пульс), `ok` (зелёный, «Синхронизировано HH:MM»; при непустом `pending` — «Есть неотправленные изменения»), `offline` (оранжевый, «Нет связи — включи Amnezia VPN»), `unauthorized` (красный, «Неверный токен» + экран входа), `error`.
- Автосинк: `setInterval` 10 с при видимой вкладке, `visibilitychange`, `online`, кнопки ⟳ и «Синхронизировать сейчас», а также каждый `commitMeta`/`addEntry`/`deleteEntry`.
- Если при `sync` нет токена — показывается экран входа; после ввода токена (`submitAuth`) — `showMain()`, `renderAll()`, `sync()`.

### Настройки и `meta`

- `commitMeta()`: `meta.updatedAt = max(now, old + 0.001)`, `metaDirty = true`, чистка ошибок полей, `saveCache()`, `renderAll()`, `renderSettings(true)` (если экран открыт), `sync()`.
- `renderSettings(force)`: поля валюты, строки бюджетов (общий `data-key="overall"` + по категории `data-key="<uuid>"`, значения — `amountInputText(limit)`), списки категорий/источников с кнопками `.settings-delete`. Без `force` не перерисовывает DOM, если фокус в `INPUT` внутри настроек.
- `saveCurrency()` — обрезает до 4 символов; пусто → ошибка.
- `saveBudgets()` — читает все `.budget-input`, пустое поле = нет лимита, `parseAmount` (иначе ошибка), сравнивает с текущими по канонической подписи (`budgetsSignature`), при изменении — `commitMeta()` (бюджеты несуществующих категорий при этом отбрасываются).
- `addCategory(kind)` — имя обязательно, эмодзи через `firstGrapheme` (`Intl.Segmenter`, фолбэк `Array.from`), по умолчанию `🏷️`, `id = uuid()`; форма очищается.
- `deleteCategory(kind, id)` — `confirm()`, удаление из списка; для расходов удаляются и бюджеты этой категории; сброс `selectedCategory[kind]`, если он указывал на удалённую.
- `saveToken()` — пусто → ошибка; новый токен в `localStorage`, `sync()`.

### Особенности платформ

- PWA раздаётся по **HTTP** внутри VPN → это не secure context: `crypto.randomUUID` недоступен, поэтому `uuid()` использует `crypto.getRandomValues` + ручную сборку UUID v4; service worker недоступен (поэтому нет офлайн-оболочки — только кэш данных в `localStorage`). При переходе на HTTPS (Caddy + внутренний CA) можно добавить service worker.
- iOS Safari: «Поделиться → На экран „Домой“» даёт standalone-режим и по HTTP; Android Chrome по HTTP установит только ярлык-вкладку — полноценный WebAPK тоже требует HTTPS.
- `Intl.Segmenter` есть в современных Safari/Chrome; фолбэк оставляет первый code point.

### Локальный запуск и отладка

```bash
VIBESPEND_TOKEN=local-dev-token-0123456789 python3 server/server.py \
  --host 127.0.0.1 --port 8787 --data-dir /tmp/vibespend-data --static server/static
# открыть http://127.0.0.1:8787, ввести токен
node --check server/static/app.js
node server/test_pwa_e2e.mjs /tmp/vibespend-pwa-shots   # headless Chrome, 30+ проверок + скриншоты
```

`test_pwa_e2e.mjs` сам поднимает `server.py` на свободном порту, подсевает дефолтную `meta` (как это делает Mac на пустом сервере), запускает Chrome с `--headless=new` и мобильным вьюпортом 390×844, ходит по CDP (`Runtime.evaluate`, `Page.captureScreenshot`), проверяет серверное состояние через `/api/state` и падает при JS-ошибках в консоли. Путь к браузеру можно задать через `CHROME_BIN`; если браузера нет — скрипт печатает `SKIP` и выходит с кодом 0.

---

## 8. Mac-приложение

`Sources/VibeSpend/`, цель — `MenuBarExtra` с фиксированной панелью 340×470 (`.menuBarExtraStyle(.window)`), без иконки в Dock (`LSUIElement`).

### Точка входа и служебное

| Файл | Роль |
|---|---|
| `VibeSpendApp.swift` | `@main @MainActor struct`. В `init`: `SyncBootstrap.configuration(from:)` (если передан `--configure-sync` — настроить и выйти), в `#if DEBUG` — `DevSnapshot.runIfRequested()` и `DevSnapshot.diagnoseIfRequested()`; создаёт `ExpenseStore` и `SyncEngine`, кладёт в `@State`, вызывает `sync.startAutoSync()`. Сцена: `MenuBarExtra { MenuBarContentView(store:sync:) } label: { Text(store.menuBarTitle) }`. |
| `SyncBootstrap.swift` | `VibeSpend --configure-sync <url> <token>`: `configure(..., enabled: true)`, прокачка `RunLoop.main` до 8 с до `.synced`/`.failed`, печать статуса, `exit(0)`. |
| `Formatters.swift` | `@MainActor enum` с `DateFormatter` (ru_RU): `time` (HH:mm), `dayTitle` («Сегодня»/«Вчера»/«d MMMM»), `monthTitle` («Декабрь 2026»). |
| `DevSnapshot.swift` | Только `#if DEBUG`. `--snapshot <dir>`: собирает демо-стор (траты за сегодня/вчера/40 дней назад, доходы, бюджеты с разными состояниями: перерасход/80%+/норма), `SyncEngine` с `InMemoryTokenStore` и документационным URL `http://192.0.2.10:8787` (RFC 5737, без сети), рендерит все вкладки × светлую/тёмную тему + `EntryEditorCard`, `BudgetEditorView`, `AnalyticsView` через offscreen `NSHostingView` в `cacheDisplay`. `VIBESPEND_DIAGNOSE=1`: через 2 с печатает `NSApp.windows` (проверка, что `MenuBarExtra` создал `NSStatusBarWindow`) и выходит. |

`DevSnapshot` компилируется только в debug (`#if DEBUG`), в release-бинарник не попадает (проверяется `strings`).

### Экраны и состояния

| Файл | Что делает |
|---|---|
| `MenuBarContentView.swift` | Вкладки `PanelTab` (`today`, `income`, `history`, `settings`) — капсульные кнопки; контент; `.onAppear { sync.requestSync() }`. `sync` и `store` передаются вниз явно (не через Environment — так проще для снапшотов). |
| `TodayTabView.swift` | Форма быстрого добавления (сумма 26pt, `@FocusState` + фокус через `.task` после 120 мс, чипсы категорий в горизонтальном `ScrollView`, комментарий), список `todayExpenses()` с `EntryRow` и `onEdit`, итоги (строка общего бюджета + «Сегодня» / «В этом месяце»). Валидация: «Введи сумму», «Некорректная сумма — например, 450 или 1 234,50». При `editing != nil` форма заменяется на `EntryEditorCard`; `onSaved`/`onCancel` сбрасывают `editing`; `onChange(of: store.expenses.map(\.id))` закрывает редактор, если запись исчезла. |
| `IncomeTabView.swift` | Зеркально для доходов: источники, `addIncome`, зелёные акценты, итоги доходов. |
| `EntryRow.swift` | Строка списка: эмодзи, название/комментарий, сумма (`−` расход / `+` зелёный доход), время, опциональные карандаш (`onEdit`) и корзина (`store.delete`/`deleteIncome` + `sync?.requestSync()`); hover-подсветка. |
| `EntryEditorCard.swift` | Инлайн-редактор: инициализируется из `HistoryItem` (`amountText = AmountFormatter.string(minor:, symbol: "")`, `noteText`, `selectedCategoryID`), чипсы, «Сохранить» → `updateExpense`/`updateIncome`, «Отмена» (Esc). Ошибка, если запись уже удалена. |
| `HistoryTabView.swift` | Подпереключатель `HistorySection` («Список» / «Аналитика»). В списке: редактор сверху (если `editing != nil`), затем прокрутка: `BudgetCard` (если есть бюджеты) и месяцы `monthSection`: шапка месяца (net + строка «Доходы … · Расходы …», если доходы > 0), дни (net дня), `EntryRow`. Пустое состояние, если нет ни истории, ни бюджетов. |
| `AnalyticsView.swift` | `@State monthStart: Date?` (nil → текущий месяц). Переключатель месяцев `‹ ›` (вперёд запрещён за текущий месяц); `summaryCard` (расходы, доходы, баланс, сравнение с прошлым месяцем, среднее в день, прогноз для текущего месяца), `breakdownCard` расходов (кольцевая диаграмма на `Circle().trim` + легенда с суммой и долей) и доходов (полосы + легенда). Палитра — 8 фиксированных цветов, цвета назначаются по индексу среза. |
| `BudgetCard.swift` | `BudgetCard` (карточка «Бюджет на месяц») и `BudgetRowView`: `потрачено / лимит`, полоса, «Осталось …»/«Перерасход …», процент; цвет: зелёный, оранжевый при `fraction >= 0.8`, красный при `isOver`. |
| `SettingsTabView.swift` | `ScrollView` с секциями: «Валюта» (поле + «Сохранить»), «Строка меню» (`Picker(.segmented)` расходы/баланс), «Синхронизация» (`SyncSettingsView`), «Бюджеты на месяц» (`BudgetEditorView`), «Категории расходов» и «Источники дохода» (`CategoryListEditor` с замыканиями `onDelete`/`onAdd`), ошибка сохранения (`store.lastError`), примечание о локальном хранении. |

`SyncSettingsView` (внутри `SettingsTabView.swift`): чекбокс «Включить синхронизацию» (`onChange` вызывает `sync.configure(...)`, только если значение разошлось с `sync.enabled`), поле URL (плейсхолдер `http://<IP сервера в VPN>:8787`), `SecureField` токена + «Сохранить» (`configure` и синк), строка статуса (цветная точка + текст по `sync.phase`: «Выключено», «Готово к синхронизации», «Синхронизация…», «Синхронизировано в HH:mm», текст ошибки) и кнопка «Синхронизировать» при включённом синке. Поля заполняются в `onAppear` из `sync.serverURLString/token/enabled`.

`BudgetEditorView`: `overallText` + `categoryTexts: [UUID: String]`; `load()` заполняет из `store.budget(for:)`; `save()` парсит все поля через `AmountParser` (пусто → `nil`), ошибка «Проверь суммы лимитов», затем один вызов `store.setBudgets(limits)`; `loadIfIdle()` по `onChange(of: store.budgets)` перерисовывает поля, только если отображаемые значения разошлись с `store.budgets` (не мешает печатать).

### Как добавить экран/деталь

1. Новый View в `Sources/VibeSpend/`, данные берутся из `store` (и `sync`, если нужны действия синка) — без синглтонов.
2. Передайте зависимости явно из `MenuBarContentView` (и из `DevSnapshot`, если хотите снапшот).
3. Добавьте сценарий в `DevSnapshot.renderAll` и проверьте светлую/тёмную тему: `swift run VibeSpend --snapshot /tmp/shots` (или `VIBESPEND_DIAGNOSE=1` для проверки status item).
4. Если меняется `store` — сначала тесты в `VibeSpendCoreTests`.

---

## 9. Тесты и проверки

| Команда | Что проверяет |
|---|---|
| `swift test` | Swift Testing: `Amounts` (парсер/форматтер, знаки), `ExpenseStore` (дефолты, итоги, удаление, редактирование, доходы, источники, бюджеты, tombstones, LWW, мета-штамп, история, аналитика, миграции, corrupt-файл), `FileTokenStore`, `SyncEngine` (mock `URLProtocol`: push/pull, ретрай после сети, 401, ошибки сервера, meta LWW, персистентность конфигурации, правки; сьют `.serialized`, т.к. мок-обработчик общий), `Sync against the real Python server` (запускает настоящий `server/server.py` через `Process` на свободном порту и синкает два «устройства»: доход, удаление, правка с обеих сторон, валюта, категории, бюджеты, неверный токен). Интеграционный сьют автоматически отключается, если `python3` недоступен. |
| `python3 server/test_server.py` | HTTP-тесты сервера (`unittest`): health без авторизации, 401, статика и path traversal, пустое состояние, push/pull со второго устройства, LWW записей и meta, tombstones, валидация (включая `budgets`), персистентность. |
| `node server/test_pwa_e2e.mjs [dir]` | Headless Chrome по CDP: вход, настройки, добавление категории/источника, бюджеты, валюта, ошибки валидации, удаление категории с бюджетом, восстановление после неверного токена, отсутствие JS-ошибок; сохраняет скриншоты 390×844@2x. Нужен Node 22+ и Chrome (или `CHROME_BIN`). |
| `swift run VibeSpend --snapshot <dir>` | Debug-хук: PNG всех вкладок и редакторов в двух темах (см. `DevSnapshot`). |

Полезные фильтры: `swift test --filter ExpenseStore`, `swift test --filter twoDevicesStayInSync`. Swift Testing запускает тесты параллельно — общие статические ресурсы (как `MockURLProtocol.handler`) требуют `.serialized` или блокировок.

---

## 10. Рецепты расширения

### Добавить поле в `meta` (по образцу `budgets`)

1. `Models.swift`: поле в `StoreData` (+ параметр init, `CodingKeys`, `decodeIfPresent` с дефолтом), при необходимости новый тип с `Codable`.
2. `ExpenseStore`: чтение/мутация, мутация обязательно вызывает `touchMeta()` + `save()`; добавьте поле в `applyRemoteMeta(...)`.
3. `SyncClient.swift`: поле в `WireMeta` (с дефолтом в memberwise-init и в кастомном `init(from:)` — `decodeIfPresent`), передайте из `currentMeta()` и в `apply(...)`.
4. `server/server.py`: валидатор + включение поля в `validate_meta`, `_apply_meta` (JSON `value`) и `_row_to_meta` (дефолт для старых строк).
5. `server/static/app.js`: `normalizeMeta`, при необходимости UI в настройках и `render*`.
6. Тесты: стор (CRUD/штамп), `SyncTests` (meta LWW), `server/test_server.py` (round-trip + валидация + отсутствие ключа), интеграция (Mac → телефон), e2e при изменении UI.

### Добавить поле в запись (`Expense`/`Income`)

1. `Models.swift`: поле + терпимый `init(from:)`.
2. `server/server.py`: колонка в `entries` (для существующих баз — `ALTER TABLE` при старте или новая таблица-миграция), `validate_entry`, `_row_to_entry`, `_apply_entry`, SQL upsert.
3. `SyncClient.swift`: `WireEntry`, `pendingEntries()`, `apply(...)`.
4. UI Mac/PWA (форма, строки) + тесты. Помните: сервер отдаёт `entries` с `rev > since`; старые строки должны получать дефолт при чтении.

### Добавить вкладку на Mac

`PanelTab` (кейс + `title`) → `MenuBarContentView` (switch) → новый View, принимающий `store`/`sync`; при необходимости `DevSnapshot` (вкладки рендерятся по `PanelTab.allCases`). Ширина панели 340 — проверяйте, что подписи вкладок помещаются (снапшот `settings`/`today`).

### Добавить категории по умолчанию

Меняйте `StoreData.defaultExpenseCategories` / `defaultIncomeCategories`, сохраняя фиксированные UUID (схема `A1000000-…`/`A2000000-…`) и обновляя тесты, которые считают количество категорий (сейчас 6 и 4).

### Обновить скриншоты для README

`swift run VibeSpend --snapshot /tmp/shots`, затем скопировать `today-light.png` → `docs/screenshots/today.png`, `income-light.png` → `income.png`, `history-dark.png` → `history.png`, `settings-light.png` → `settings.png`, `analytics-light.png` → `analytics.png`.

---

## 11. Релиз, деплой и соглашения

- **Версия Mac-приложения** — в `scripts/make_app.sh` (`CFBundleShortVersionString` / `CFBundleVersion`). Сборка: `./scripts/make_app.sh` → `dist/VibeSpend.app` (Info.plist: `LSUIElement=true`, `LSMinimumSystemVersion=14.0`, `NSAppTransportSecurity/NSAllowsLocalNetworking=true`, `NSPrincipalClass=NSApplication`, ad-hoc `codesign --force --sign -`).
- **Выкладка сервера/PWA**: `scp -r server root@<PUBLIC_SERVER_IP>:/root/vibespend` и `VIBESPEND_HOST=<BRIDGE_IP> bash deploy/install.sh` от root (переменная обязательна). Токен и база сохраняются. После обновления PWA на телефоне может понадобиться перезагрузка страницы (статика отдаётся с `no-cache`, но Safari иногда держит старую вкладку).
- **Перед коммитом**: `swift test`; `python3 server/test_server.py`; `node --check server/static/app.js`; при изменении PWA — `node server/test_pwa_e2e.mjs`; при изменении вёрстки — снапшоты. Проверьте `git grep` на реальные IP/токены/личные данные — в репозитории только плейсхолдеры (`<BRIDGE_IP>`, `<PUBLIC_SERVER_IP>`, `<ТОКЕН>`) и документационные адреса RFC 5737 (`192.0.2.x`).
- **Коммиты**: один коммит на фичу/исправление, сообщения на английском, тело — краткие пункты; после фичи пушить в `main`.
- **Скриншоты** — `docs/screenshots/`; демо-данные в `DevSnapshot` только вымышленные.

---

## 12. Отладка и частые проблемы

| Симптом | Причина / что делать |
|---|---|
| В настройках Mac «Сервер недоступен — включи VPN?» | Выключен AmneziaVPN на Mac, неверный `<BRIDGE_IP>` или порт; проверьте `curl -s http://<BRIDGE_IP>:8787/health` с Mac при включённом VPN и `ss -tlnp \| grep 8787` на сервере. |
| «Неверный токен» | Токен в `~/Library/Application Support/VibeSpend/token` / `localStorage` PWA не совпадает с `/etc/vibespend/env`; поменяйте через настройки или `--configure-sync` заново. |
| «Укажи токен синхронизации» / «Укажи адрес сервера» | Включён синк, но пуст токен/URL (например, синк включили до заполнения полей). |
| `store.json.corrupt` | Файл не прочитался как `StoreData`; приложение стартовало с дефолтов, оригинал сохранён рядом — посмотрите, что сломалось (обычно ручная правка JSON). |
| После пересборки приложения пропал доступ к токену | Так было с Keychain; сейчас токен в файле `token` (0600) — пересборка не влияет. Если файла нет, повторите `--configure-sync`. |
| Синк «висит» / сработал таймаут | Таймаут запроса 5 с; при выключенном VPN это нормальный сценарий (`.failed`), очередь сохраняется в `store.json` (`dirtyEntryIDs`). |
| PWA открывается, но «Нет связи — включи Amnezia VPN» | VPN на телефоне выключен или клиент не из той подсети; данные из кэша видны, очередь `pending` уйдёт при связи. |
| На телефоне старые категории/бюджеты после правки на Mac | Подождите 10 с (автосинк PWA) или нажмите ⟳ / «Синхронизировать сейчас»; при открытых настройках с фокусом в поле списки не перерисовываются, пока вы печатаете. |
| Сервис не стартует после перезагрузки VPS | Бридж `amn*` создаётся позже (Docker/Amnezia); `Restart=always` поднимет сервис через несколько секунд. Смотрите `journalctl -u vibespend -n 50`. |
| Порт 8787 доступен снаружи | Проверьте `ss -tlnp \| grep 8787`: должен быть только `<BRIDGE_IP>:8787`, не `0.0.0.0`. Установщик передаёт `--host` из `VIBESPEND_HOST`. |
| ufw блокирует доступ из VPN | `ufw allow in on <bridge-iface> to <BRIDGE_IP> port 8787 proto tcp`. |
| PWA на Android — только ярлык-вкладка | Без HTTPS Chrome не ставит WebAPK; нужен HTTPS (Caddy с внутренним CA + сертификат на Android) и service worker. |
| Нужно проверить, что `MenuBarExtra` создал status item | `VIBESPEND_DIAGNOSE=1 dist/VibeSpend.app/Contents/MacOS/VibeSpend` (debug-сборка) печатает окна, ищите `NSStatusBarWindow` с `visible=true`. |
