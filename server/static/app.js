/* VibeSpend PWA: expenses + incomes on the iPhone through the VPN tunnel. */
(() => {
  'use strict';

  const TOKEN_KEY = 'vibespend.token';
  const CACHE_KEY = 'vibespend.cache.v1';
  const POLL_MS = 10000;

  const el = (id) => document.getElementById(id);
  const ui = {
    authScreen: el('auth-screen'),
    authToken: el('auth-token'),
    authSubmit: el('auth-submit'),
    authError: el('auth-error'),
    mainScreen: el('main-screen'),
    settingsScreen: el('settings-screen'),
    settingsBtn: el('settings-btn'),
    syncNow: el('sync-now'),
    settingsBack: el('settings-back'),
    settingsCurrency: el('settings-currency'),
    settingsCurrencySave: el('settings-currency-save'),
    settingsCurrencyError: el('settings-currency-error'),
    settingsBudgets: el('settings-budgets'),
    settingsBudgetsSave: el('settings-budgets-save'),
    settingsBudgetsError: el('settings-budgets-error'),
    settingsExpenseCategories: el('settings-expense-categories'),
    settingsCategoryEmoji: el('settings-category-emoji'),
    settingsCategoryName: el('settings-category-name'),
    settingsCategoryAdd: el('settings-category-add'),
    settingsCategoryError: el('settings-category-error'),
    settingsIncomeCategories: el('settings-income-categories'),
    settingsSourceEmoji: el('settings-source-emoji'),
    settingsSourceName: el('settings-source-name'),
    settingsSourceAdd: el('settings-source-add'),
    settingsSourceError: el('settings-source-error'),
    settingsToken: el('settings-token'),
    settingsTokenSave: el('settings-token-save'),
    settingsTokenError: el('settings-token-error'),
    settingsSyncNow: el('settings-sync-now'),
    statusBar: el('statusbar'),
    kindExpense: el('kind-expense'),
    kindIncome: el('kind-income'),
    amount: el('amount'),
    currency: el('currency'),
    chips: el('chips'),
    note: el('note'),
    add: el('add'),
    cancelEdit: el('cancel-edit'),
    formError: el('form-error'),
    totals: el('totals'),
    history: el('history'),
    historyEmpty: el('history-empty'),
    statusDot: el('status-dot'),
    statusText: el('status-text'),
  };

  let token = localStorage.getItem(TOKEN_KEY) || '';
  let rev = 0;
  let meta = { currencySymbol: '₽', categories: [], incomeCategories: [], updatedAt: 0 };
  let entries = new Map(); // id -> wire entry (latest known, includes tombstones)
  let pending = new Map(); // id -> wire entry waiting to be pushed
  let kind = 'expense';
  const selectedCategory = { expense: null, income: null };
  let editingId = null; // id of the entry being edited in the form, or null
  let metaDirty = false; // true when currency / categories / budgets were edited on the phone
  let syncInFlight = false;
  let syncQueued = false;

  // ---------------------------------------------------------------- helpers

  function uuid() {
    if (window.crypto && typeof crypto.randomUUID === 'function') {
      try { return crypto.randomUUID(); } catch (_) { /* insecure context */ }
    }
    const bytes = new Uint8Array(16);
    if (window.crypto && crypto.getRandomValues) crypto.getRandomValues(bytes);
    else for (let i = 0; i < 16; i++) bytes[i] = Math.floor(Math.random() * 256);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0'));
    return hex.slice(0, 4).join('') + '-' + hex.slice(4, 6).join('') + '-' +
      hex.slice(6, 8).join('') + '-' + hex.slice(8, 10).join('') + '-' + hex.slice(10, 16).join('');
  }

  function esc(value) {
    return String(value).replace(/[&<>"']/g, (ch) => ({
      '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
    }[ch]));
  }

  function pad(value) {
    return String(value).padStart(2, '0');
  }

  function parseAmount(raw) {
    const cleaned = String(raw).trim().replace(/\s+/g, '').replace(',', '.');
    if (!cleaned) return null;
    if (!/^(\d+)?(\.\d{1,2})?$/.test(cleaned) || cleaned === '.') return null;
    const parts = cleaned.split('.');
    const whole = parseInt(parts[0] || '0', 10);
    const fraction = parseInt(((parts[1] || '') + '00').slice(0, 2), 10);
    const minor = whole * 100 + fraction;
    return minor > 0 ? minor : null;
  }

  /** formatMinor(45000, '−') -> "−450 ₽"; sign '' | '−' | '+' */
  function formatMinor(minor, sign) {
    const absolute = Math.abs(minor);
    const whole = Math.floor(absolute / 100);
    const fraction = absolute % 100;
    const grouped = String(whole).replace(/\B(?=(\d{3})+(?!\d))/g, ' ');
    const symbol = meta.currencySymbol || '';
    const text = grouped + (fraction ? ',' + pad(fraction) : '') + (symbol ? ' ' + symbol : '');
    if (minor < 0) return '−' + text;
    if (minor > 0 && sign === '−') return '−' + text;
    if (minor > 0 && sign === '+') return '+' + text;
    return text;
  }

  function timeHM(date) {
    return pad(date.getHours()) + ':' + pad(date.getMinutes());
  }

  function sameDay(a, b) {
    return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
  }

  function dayLabel(seconds) {
    const date = new Date(seconds * 1000);
    const today = new Date();
    const yesterday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1);
    if (sameDay(date, today)) return 'Сегодня';
    if (sameDay(date, yesterday)) return 'Вчера';
    return new Intl.DateTimeFormat('ru-RU', { day: 'numeric', month: 'long' }).format(date);
  }

  function monthLabel(seconds) {
    const text = new Intl.DateTimeFormat('ru-RU', { month: 'long', year: 'numeric' }).format(new Date(seconds * 1000));
    return text.charAt(0).toUpperCase() + text.slice(1);
  }

  function normalizeMeta(raw) {
    const source = raw && typeof raw === 'object' ? raw : {};
    return {
      currencySymbol: typeof source.currencySymbol === 'string' && source.currencySymbol ? source.currencySymbol : '₽',
      categories: Array.isArray(source.categories) ? source.categories : [],
      incomeCategories: Array.isArray(source.incomeCategories) ? source.incomeCategories : [],
      budgets: Array.isArray(source.budgets) ? source.budgets : [],
      updatedAt: Number(source.updatedAt) || 0,
    };
  }

  // ---------------------------------------------------------------- cache

  function saveCache() {
    try {
      localStorage.setItem(CACHE_KEY, JSON.stringify({
        rev,
        meta,
        metaDirty,
        entries: Array.from(entries.values()),
        pending: Array.from(pending.values()),
      }));
    } catch (_) { /* private mode / quota */ }
  }

  function loadCache() {
    try {
      const raw = localStorage.getItem(CACHE_KEY);
      if (!raw) return;
      const data = JSON.parse(raw);
      if (typeof data.rev === 'number') rev = data.rev;
      if (data.meta && typeof data.meta === 'object') meta = normalizeMeta(data.meta);
      metaDirty = Boolean(data.metaDirty);
      if (Array.isArray(data.entries)) {
        for (const entry of data.entries) if (entry && entry.id) entries.set(entry.id, entry);
      }
      if (Array.isArray(data.pending)) {
        for (const entry of data.pending) {
          if (entry && entry.id) { pending.set(entry.id, entry); entries.set(entry.id, entry); }
        }
      }
    } catch (_) { /* ignore broken cache */ }
    meta = normalizeMeta(meta);
  }

  // ---------------------------------------------------------------- API

  async function api(path, options = {}) {
    let response;
    try {
      response = await fetch(path, {
        method: options.method || 'GET',
        headers: {
          'Authorization': 'Bearer ' + token,
          'Content-Type': 'application/json',
        },
        body: options.body,
        cache: 'no-store',
      });
    } catch (_) {
      const error = new Error('network');
      error.code = 0;
      throw error;
    }
    if (response.status === 401) {
      const error = new Error('unauthorized');
      error.code = 401;
      throw error;
    }
    if (!response.ok) {
      let message = 'HTTP ' + response.status;
      try {
        const data = await response.json();
        if (data && data.error) message = data.error;
      } catch (_) { /* not JSON */ }
      const error = new Error(message);
      error.code = response.status;
      throw error;
    }
    return response.json();
  }

  function applyResponse(response, sentPending, sentMeta) {
    let metaAdopted = false;
    if (response.meta) {
      const incoming = normalizeMeta(response.meta);
      if (!metaDirty) {
        // Nothing edited locally: always take the server copy (categories, budgets, currency).
        meta = incoming;
        metaAdopted = true;
      } else if (incoming.updatedAt >= meta.updatedAt) {
        // Server accepted our meta (echo) or has a newer one from another device.
        meta = incoming;
        metaAdopted = true;
        // Keep the dirty flag if the user edited settings again while the request was in flight.
        if (sentMeta && incoming.updatedAt >= sentMeta.updatedAt) metaDirty = false;
      }
    }
    for (const incoming of response.entries || []) {
      const local = pending.get(incoming.id) || entries.get(incoming.id);
      if (local && local.updatedAt > incoming.updatedAt) continue; // local pending is newer
      entries.set(incoming.id, incoming);
      pending.delete(incoming.id);
    }
    for (const [id, sent] of sentPending) {
      if (pending.get(id) !== sent) continue; // edited locally while syncing
      const stored = entries.get(id);
      if (stored && stored.updatedAt >= sent.updatedAt) pending.delete(id);
    }
    if (typeof response.rev === 'number') rev = Math.max(rev, response.rev);
    if (metaAdopted) renderSettings(false);
  }

  function setSyncState(state, text) {
    ui.statusDot.className = 'dot ' + state;
    ui.statusText.textContent = text;
  }

  async function sync(options = {}) {
    if (!token) { showAuth(''); return; }
    if (syncInFlight) { syncQueued = true; return; }
    syncInFlight = true;
    if (!options.silent) setSyncState('syncing', 'Синхронизация…');
    const sentPending = new Map(pending);
    const sentMeta = metaDirty ? normalizeMeta(JSON.parse(JSON.stringify(meta))) : null;
    try {
      const response = await api('/api/sync', {
        method: 'POST',
        body: JSON.stringify({
          since: rev,
          entries: Array.from(sentPending.values()),
          meta: sentMeta,
        }),
      });
      applyResponse(response, sentPending, sentMeta);
      saveCache();
      renderAll();
      setSyncState('ok', 'Синхронизировано ' + timeHM(new Date()));
    } catch (error) {
      if (error && error.code === 401) {
        setSyncState('unauthorized', 'Неверный токен');
        showAuth('Токен не подошёл. Проверь его в настройках Mac: Настройки → Синхронизация.');
      } else if (error && error.code === 0) {
        setSyncState('offline', 'Нет связи — включи Amnezia VPN');
      } else {
        setSyncState('error', 'Ошибка: ' + (error && error.message ? error.message : 'неизвестно'));
      }
    } finally {
      syncInFlight = false;
      if (syncQueued) {
        syncQueued = false;
        sync({ silent: true });
      }
    }
  }

  // ---------------------------------------------------------------- actions

  function showAuth(message) {
    ui.authScreen.classList.remove('hidden');
    ui.mainScreen.classList.add('hidden');
    ui.settingsScreen.classList.add('hidden');
    ui.statusBar.classList.add('hidden');
    if (message) {
      ui.authError.textContent = message;
      ui.authError.classList.remove('hidden');
    } else {
      ui.authError.classList.add('hidden');
    }
  }

  function showMain() {
    ui.authScreen.classList.add('hidden');
    ui.settingsScreen.classList.add('hidden');
    ui.mainScreen.classList.remove('hidden');
    ui.statusBar.classList.remove('hidden');
  }

  function showSettings() {
    ui.authScreen.classList.add('hidden');
    ui.mainScreen.classList.add('hidden');
    ui.settingsScreen.classList.remove('hidden');
    ui.statusBar.classList.remove('hidden');
    ui.settingsToken.value = token;
    renderSettings(true);
    window.scrollTo({ top: 0 });
  }

  function submitAuth() {
    const value = ui.authToken.value.trim();
    if (!value) {
      ui.authError.textContent = 'Вставь токен';
      ui.authError.classList.remove('hidden');
      return;
    }
    token = value;
    localStorage.setItem(TOKEN_KEY, token);
    ui.authToken.value = '';
    showMain();
    renderAll();
    sync();
  }

  function amountInputText(minor) {
    const whole = Math.floor(minor / 100);
    const fraction = minor % 100;
    return fraction ? whole + ',' + pad(fraction) : String(whole);
  }

  function setKind(nextKind) {
    if (editingId) return; // kind is fixed while editing an entry
    kind = nextKind;
    ui.formError.classList.add('hidden');
    renderAll();
  }

  function startEdit(id) {
    const entry = entries.get(id) || pending.get(id);
    if (!entry || entry.deletedAt != null) return;
    editingId = id;
    kind = entry.kind;
    selectedCategory[kind] = entry.categoryID;
    ui.amount.value = amountInputText(entry.amountMinor);
    ui.note.value = entry.note || '';
    ui.formError.classList.add('hidden');
    renderAll();
    window.scrollTo({ top: 0, behavior: 'smooth' });
    ui.amount.focus();
  }

  function endEdit() {
    editingId = null;
    ui.amount.value = '';
    ui.note.value = '';
    ui.formError.classList.add('hidden');
    renderAll();
  }

  function addEntry() {
    const amountMinor = parseAmount(ui.amount.value);
    if (!amountMinor) {
      ui.formError.textContent = ui.amount.value.trim()
        ? 'Некорректная сумма — например, 450 или 1 234,50'
        : 'Введи сумму';
      ui.formError.classList.remove('hidden');
      return;
    }
    const categories = currentCategories();
    let categoryID = selectedCategory[kind];
    if (!categories.some((c) => c.id === categoryID)) categoryID = categories.length ? categories[0].id : null;
    const now = Date.now() / 1000;

    if (editingId) {
      const current = entries.get(editingId) || pending.get(editingId);
      if (!current || current.deletedAt != null) {
        ui.formError.textContent = 'Запись уже удалена';
        ui.formError.classList.remove('hidden');
        endEdit();
        return;
      }
      const edited = Object.assign({}, current, {
        amountMinor,
        categoryID,
        note: ui.note.value.trim(),
        updatedAt: Math.max(now, current.updatedAt + 0.001),
      });
      entries.set(editingId, edited);
      pending.set(editingId, edited);
      saveCache();
      endEdit();
      sync();
      return;
    }

    const entry = {
      id: uuid(),
      kind,
      amountMinor,
      categoryID,
      note: ui.note.value.trim(),
      date: now,
      updatedAt: now,
      deletedAt: null,
    };
    entries.set(entry.id, entry);
    pending.set(entry.id, entry);
    ui.amount.value = '';
    ui.note.value = '';
    ui.formError.classList.add('hidden');
    saveCache();
    renderAll();
    sync();
    ui.amount.focus();
  }

  function deleteEntry(id) {
    const current = entries.get(id) || pending.get(id);
    if (!current) return;
    if (!window.confirm('Удалить запись?')) return;
    const now = Date.now() / 1000;
    const tombstone = Object.assign({}, current, {
      updatedAt: Math.max(now, current.updatedAt + 0.001),
      deletedAt: now,
    });
    entries.set(id, tombstone);
    pending.set(id, tombstone);
    saveCache();
    if (editingId === id) endEdit();
    else renderAll();
    sync();
  }

  // ---------------------------------------------------------------- settings

  function setFieldError(element, message) {
    element.textContent = message || '';
    element.classList.toggle('hidden', !message);
  }

  function firstGrapheme(text, fallback) {
    const trimmed = String(text || '').trim();
    if (!trimmed) return fallback;
    try {
      const segmenter = new Intl.Segmenter('ru', { granularity: 'grapheme' });
      const first = segmenter.segment(trimmed)[Symbol.iterator]().next();
      if (!first.done && first.value.segment) return first.value.segment;
    } catch (_) { /* Intl.Segmenter is unavailable on old browsers */ }
    return Array.from(trimmed)[0] || fallback;
  }

  /** Applies a local settings change: bumps updatedAt strictly, marks meta dirty and syncs. */
  function clearSettingsErrors() {
    setFieldError(ui.settingsCurrencyError, '');
    setFieldError(ui.settingsBudgetsError, '');
    setFieldError(ui.settingsCategoryError, '');
    setFieldError(ui.settingsSourceError, '');
    setFieldError(ui.settingsTokenError, '');
  }

  function commitMeta() {
    const now = Date.now() / 1000;
    meta.updatedAt = Math.max(now, (Number(meta.updatedAt) || 0) + 0.001);
    metaDirty = true;
    clearSettingsErrors();
    saveCache();
    renderAll();
    if (!ui.settingsScreen.classList.contains('hidden')) renderSettings(true);
    sync();
  }

  /** Rebuilds the settings screen fields from `meta`. Skips while the user is typing unless forced. */
  function renderSettings(force) {
    if (!force && ui.settingsScreen.classList.contains('hidden')) return;
    const active = document.activeElement;
    if (!force && active && active.tagName === 'INPUT' && active.closest('#settings-screen')) return;

    ui.settingsCurrency.value = meta.currencySymbol || '';

    const categories = meta.categories || [];
    const budgets = meta.budgets || [];
    const limitFor = (categoryID) => {
      const found = budgets.find((b) => (b.categoryID || null) === categoryID);
      return found ? found.limitMinor : null;
    };
    const budgetRow = (key, emoji, name, limit) =>
      '<div class="settings-budget-row">' +
      '<span class="settings-row-label">' + esc(emoji) + ' ' + esc(name) + '</span>' +
      '<input class="settings-input budget-input" type="text" inputmode="decimal" autocomplete="off" data-key="' + esc(key) + '" placeholder="без лимита" aria-label="Лимит: ' + esc(name) + '" value="' + (limit ? amountInputText(limit) : '') + '">' +
      '<span class="settings-currency">' + esc(meta.currencySymbol || '') + '</span>' +
      '</div>';
    let budgetsHtml = budgetRow('overall', '📊', 'Все расходы', limitFor(null));
    for (const category of categories) {
      budgetsHtml += budgetRow(category.id, category.emoji || '🏷️', category.name, limitFor(category.id));
    }
    ui.settingsBudgets.innerHTML = budgetsHtml;

    const listRow = (item) =>
      '<div class="settings-list-row">' +
      '<span class="settings-row-emoji">' + esc(item.emoji || '🏷️') + '</span>' +
      '<span class="settings-row-label">' + esc(item.name) + '</span>' +
      '<button type="button" class="settings-delete" data-id="' + esc(item.id) + '" aria-label="Удалить">✕</button>' +
      '</div>';
    ui.settingsExpenseCategories.innerHTML = categories.map(listRow).join('') ||
      '<p class="muted small">Категорий пока нет — добавь первую ниже</p>';
    ui.settingsIncomeCategories.innerHTML = (meta.incomeCategories || []).map(listRow).join('') ||
      '<p class="muted small">Источников пока нет — добавь первый ниже</p>';
  }

  function saveCurrency() {
    const value = ui.settingsCurrency.value.trim();
    if (!value) {
      setFieldError(ui.settingsCurrencyError, 'Введи символ валюты');
      return;
    }
    setFieldError(ui.settingsCurrencyError, '');
    const symbol = value.slice(0, 4);
    if (symbol === meta.currencySymbol) return;
    meta = Object.assign({}, meta, { currencySymbol: symbol });
    commitMeta();
  }

  function budgetsSignature(list) {
    return JSON.stringify(
      (Array.isArray(list) ? list : [])
        .map((b) => ({ categoryID: b.categoryID || null, limitMinor: b.limitMinor }))
        .sort((a, b) => String(a.categoryID).localeCompare(String(b.categoryID)))
    );
  }

  function saveBudgets() {
    const inputs = ui.settingsBudgets.querySelectorAll('.budget-input');
    const next = [];
    for (const input of inputs) {
      const raw = input.value.trim();
      if (!raw) continue;
      const minor = parseAmount(raw);
      if (!minor) {
        setFieldError(ui.settingsBudgetsError, 'Проверь суммы лимитов — например, 15000 или 15 000,50');
        return;
      }
      next.push({ categoryID: input.dataset.key === 'overall' ? null : input.dataset.key, limitMinor: minor });
    }
    setFieldError(ui.settingsBudgetsError, '');
    if (budgetsSignature(next) === budgetsSignature(meta.budgets)) {
      renderSettings(true);
      return;
    }
    meta = Object.assign({}, meta, { budgets: next });
    commitMeta();
  }

  function addCategory(kind) {
    const isIncome = kind === 'income';
    const emojiInput = isIncome ? ui.settingsSourceEmoji : ui.settingsCategoryEmoji;
    const nameInput = isIncome ? ui.settingsSourceName : ui.settingsCategoryName;
    const errorEl = isIncome ? ui.settingsSourceError : ui.settingsCategoryError;
    const name = nameInput.value.trim();
    if (!name) {
      setFieldError(errorEl, 'Введи название');
      nameInput.focus();
      return;
    }
    setFieldError(errorEl, '');
    const emoji = firstGrapheme(emojiInput.value, '🏷️');
    const listKey = isIncome ? 'incomeCategories' : 'categories';
    const updated = (meta[listKey] || []).concat([{ id: uuid(), name: name.slice(0, 100), emoji }]);
    meta = Object.assign({}, meta, { [listKey]: updated });
    emojiInput.value = '';
    nameInput.value = '';
    commitMeta();
    nameInput.focus();
  }

  function deleteCategory(kind, id) {
    const listKey = kind === 'income' ? 'incomeCategories' : 'categories';
    const list = meta[listKey] || [];
    const target = list.find((c) => c.id === id);
    if (!target) return;
    const fallback = kind === 'income' ? 'Без источника' : 'Без категории';
    if (!window.confirm('Удалить «' + target.name + '»? Старые записи останутся как «' + fallback + '».')) return;
    const nextMeta = Object.assign({}, meta, { [listKey]: list.filter((c) => c.id !== id) });
    if (kind === 'expense') {
      nextMeta.budgets = (meta.budgets || []).filter((b) => b.categoryID !== id);
    }
    meta = nextMeta;
    if (selectedCategory[kind] === id) selectedCategory[kind] = null;
    commitMeta();
  }

  function saveToken() {
    const value = ui.settingsToken.value.trim();
    if (!value) {
      setFieldError(ui.settingsTokenError, 'Введи токен');
      return;
    }
    setFieldError(ui.settingsTokenError, '');
    if (value === token) return;
    token = value;
    localStorage.setItem(TOKEN_KEY, token);
    sync();
  }

  // ---------------------------------------------------------------- render

  function activeEntries() {
    return Array.from(entries.values()).filter((entry) => entry.deletedAt == null);
  }

  function currentCategories() {
    const list = kind === 'income' ? meta.incomeCategories : meta.categories;
    return Array.isArray(list) ? list : [];
  }

  function labelFor(entry) {
    if (entry.kind === 'income') {
      const source = (meta.incomeCategories || []).find((c) => c.id === entry.categoryID);
      return source ? { emoji: source.emoji, name: source.name } : { emoji: '❔', name: 'Без источника' };
    }
    const category = (meta.categories || []).find((c) => c.id === entry.categoryID);
    return category ? { emoji: category.emoji, name: category.name } : { emoji: '❔', name: 'Без категории' };
  }

  function renderKindButtons() {
    const editing = editingId != null;
    ui.kindExpense.className = 'kind expense' + (kind === 'expense' ? ' active' : '');
    ui.kindIncome.className = 'kind income' + (kind === 'income' ? ' active' : '');
    ui.kindExpense.disabled = editing;
    ui.kindIncome.disabled = editing;
    ui.add.className = 'primary add-btn' + (kind === 'income' ? ' income' : '');
    ui.add.textContent = editing ? 'Сохранить изменения' : 'Добавить';
    ui.cancelEdit.classList.toggle('hidden', !editing);
  }

  function renderChips() {
    const categories = currentCategories();
    let selected = selectedCategory[kind];
    if (!categories.some((c) => c.id === selected)) {
      selected = categories.length ? categories[0].id : null;
      selectedCategory[kind] = selected;
    }
    if (!categories.length) {
      ui.chips.innerHTML = '<span class="muted small">Категорий нет — добавь их в настройках Mac</span>';
      return;
    }
    ui.chips.innerHTML = categories.map((category) =>
      '<button type="button" class="chip' + (category.id === selected ? ' active ' + kind : '') +
      '" data-id="' + esc(category.id) + '"><span class="chip-emoji">' + esc(category.emoji) + '</span>' +
      esc(category.name) + '</button>'
    ).join('');
  }

  function computeTotals() {
    const now = new Date();
    const dayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime() / 1000;
    const monthStart = new Date(now.getFullYear(), now.getMonth(), 1).getTime() / 1000;
    const result = { todayExpense: 0, todayIncome: 0, monthExpense: 0, monthIncome: 0 };
    for (const entry of activeEntries()) {
      if (entry.date >= dayStart) {
        if (entry.kind === 'income') result.todayIncome += entry.amountMinor;
        else result.todayExpense += entry.amountMinor;
      }
      if (entry.date >= monthStart) {
        if (entry.kind === 'income') result.monthIncome += entry.amountMinor;
        else result.monthExpense += entry.amountMinor;
      }
    }
    return result;
  }

  function totalsCard(title, expense, income) {
    const net = income - expense;
    const netClass = net > 0 ? 'income' : '';
    return '<div class="card totals-card">' +
      '<div class="totals-title">' + esc(title) + '</div>' +
      '<div class="totals-row"><span>Расходы</span><span class="num">' + formatMinor(expense, '−') + '</span></div>' +
      '<div class="totals-row"><span>Доходы</span><span class="num income">' + formatMinor(income, '+') + '</span></div>' +
      '<div class="totals-row total-net"><span>Баланс</span><span class="num ' + netClass + '">' + formatMinor(net, '+') + '</span></div>' +
      '</div>';
  }

  function budgetRowsHtml() {
    const budgets = Array.isArray(meta.budgets) ? meta.budgets : [];
    if (!budgets.length) return '';
    const now = new Date();
    const monthStart = new Date(now.getFullYear(), now.getMonth(), 1).getTime() / 1000;
    const monthExpenses = activeEntries().filter((e) => e.kind === 'expense' && e.date >= monthStart);
    const spentFor = (categoryID) => monthExpenses
      .filter((e) => categoryID == null || e.categoryID === categoryID)
      .reduce((sum, e) => sum + e.amountMinor, 0);

    const rowHtml = (emoji, title, spent, limit) => {
      const ratio = spent / limit;
      const fraction = Math.min(Math.max(ratio, 0), 1);
      const over = spent > limit;
      const color = over ? 'var(--danger)' : (ratio >= 0.8 ? 'var(--warning)' : 'var(--income)');
      const remaining = limit - spent;
      const percent = Math.round(ratio * 100);
      return '<div class="budget-row">' +
        '<div class="budget-head"><span class="budget-title">' + esc(emoji) + ' ' + esc(title) + '</span>' +
        '<span class="num budget-nums">' + formatMinor(spent, '') + ' / ' + formatMinor(limit, '') + '</span></div>' +
        '<div class="budget-bar"><span style="width:' + (fraction * 100).toFixed(1) + '%;background:' + color + '"></span></div>' +
        '<div class="budget-foot"' + (over ? ' style="color:var(--danger)"' : '') + '>' +
        '<span>' + (over ? 'Перерасход ' + formatMinor(-remaining, '') : 'Осталось ' + formatMinor(remaining, '')) + '</span>' +
        '<span>' + percent + '%</span></div></div>';
    };

    const rows = [];
    const overall = budgets.find((b) => b.categoryID == null);
    if (overall) rows.push(rowHtml('📊', 'Все расходы', spentFor(null), overall.limitMinor));
    for (const category of (meta.categories || [])) {
      const budget = budgets.find((b) => b.categoryID === category.id);
      if (budget) rows.push(rowHtml(category.emoji || '🏷️', category.name, spentFor(category.id), budget.limitMinor));
    }
    if (!rows.length) return '';
    return '<div class="card budgets-card"><div class="totals-title">Бюджет на месяц</div>' + rows.join('') + '</div>';
  }

  function categoryBreakdownHtml() {
    const now = new Date();
    const monthStart = new Date(now.getFullYear(), now.getMonth(), 1).getTime() / 1000;
    const monthExpenses = activeEntries().filter((e) => e.kind === 'expense' && e.date >= monthStart);
    if (!monthExpenses.length) return '';
    const totals = new Map();
    for (const entry of monthExpenses) {
      const key = entry.categoryID || 'none';
      totals.set(key, (totals.get(key) || 0) + entry.amountMinor);
    }
    const categories = new Map((meta.categories || []).map((c) => [c.id, c]));
    const rows = Array.from(totals.entries())
      .map(([id, amount]) => {
        const category = categories.get(id);
        return { emoji: category ? category.emoji : '❔', name: category ? category.name : 'Без категории', amount };
      })
      .sort((a, b) => b.amount - a.amount);
    const grand = rows.reduce((sum, row) => sum + row.amount, 0);
    const palette = ['#4d84f2', '#ef7059', '#4db87a', '#edaa3f', '#9e78e6', '#40b3cc', '#e06bad', '#8c9a4c'];
    const html = rows.map((row, index) => {
      const share = row.amount / grand;
      const color = palette[index % palette.length];
      return '<div class="budget-row">' +
        '<div class="budget-head"><span class="budget-title">' + esc(row.emoji) + ' ' + esc(row.name) + '</span>' +
        '<span class="num budget-nums">' + formatMinor(row.amount, '') + ' · ' + Math.round(share * 100) + '%</span></div>' +
        '<div class="budget-bar"><span style="width:' + (share * 100).toFixed(1) + '%;background:' + color + '"></span></div></div>';
    }).join('');
    return '<div class="card budgets-card"><div class="totals-title">Расходы по категориям</div>' + html + '</div>';
  }

  function renderTotals() {
    const totals = computeTotals();
    ui.totals.innerHTML =
      totalsCard('Сегодня', totals.todayExpense, totals.todayIncome) +
      totalsCard('В этом месяце', totals.monthExpense, totals.monthIncome) +
      budgetRowsHtml() +
      categoryBreakdownHtml();
  }

  function renderHistory() {
    const items = activeEntries().sort((a, b) => b.date - a.date);
    if (!items.length) {
      ui.history.innerHTML = '';
      ui.historyEmpty.classList.remove('hidden');
      return;
    }
    ui.historyEmpty.classList.add('hidden');

    const months = new Map();
    for (const entry of items) {
      const date = new Date(entry.date * 1000);
      const monthKey = date.getFullYear() + '-' + pad(date.getMonth() + 1);
      if (!months.has(monthKey)) months.set(monthKey, new Map());
      const days = months.get(monthKey);
      const dayKey = date.getFullYear() + '-' + pad(date.getMonth() + 1) + '-' + pad(date.getDate());
      if (!days.has(dayKey)) days.set(dayKey, []);
      days.get(dayKey).push(entry);
    }

    let html = '';
    for (const days of months.values()) {
      let monthExpense = 0;
      let monthIncome = 0;
      let monthFirstDate = null;
      for (const dayItems of days.values()) {
        for (const entry of dayItems) {
          if (entry.kind === 'income') monthIncome += entry.amountMinor;
          else monthExpense += entry.amountMinor;
          if (monthFirstDate === null || entry.date < monthFirstDate) monthFirstDate = entry.date;
        }
      }
      const monthNet = monthIncome - monthExpense;
      html += '<div class="month-block"><div class="month-head"><span class="month-title">' +
        esc(monthLabel(monthFirstDate)) + '</span><span class="num ' + (monthNet > 0 ? 'income' : '') + '">' +
        formatMinor(monthNet, '+') + '</span></div>';

      for (const dayItems of days.values()) {
        let dayExpense = 0;
        let dayIncome = 0;
        for (const entry of dayItems) {
          if (entry.kind === 'income') dayIncome += entry.amountMinor;
          else dayExpense += entry.amountMinor;
        }
        const dayNet = dayIncome - dayExpense;
        html += '<div class="day-head"><span>' + esc(dayLabel(dayItems[0].date)) +
          '</span><span class="num ' + (dayNet > 0 ? 'income' : '') + '">' + formatMinor(dayNet, '+') + '</span></div>';

        for (const entry of dayItems) {
          const label = labelFor(entry);
          const amount = entry.kind === 'income'
            ? formatMinor(entry.amountMinor, '+')
            : '−' + formatMinor(entry.amountMinor);
          html += '<div class="row" data-id="' + esc(entry.id) + '">' +
            '<span class="row-emoji">' + esc(label.emoji) + '</span>' +
            '<span class="row-main"><span class="row-title">' + esc(label.name) + '</span>' +
            (entry.note ? '<span class="row-note">' + esc(entry.note) + '</span>' : '') + '</span>' +
            '<span class="row-amount"><span class="num ' + (entry.kind === 'income' ? 'income' : '') + '">' +
            amount + '</span><span class="row-time">' + timeHM(new Date(entry.date * 1000)) + '</span></span>' +
            '<button type="button" class="row-delete" data-id="' + esc(entry.id) + '" aria-label="Удалить">✕</button>' +
            '</div>';
        }
      }
      html += '</div>';
    }
    ui.history.innerHTML = html;
  }

  function renderAll() {
    ui.currency.textContent = meta.currencySymbol || '';
    renderKindButtons();
    renderChips();
    renderTotals();
    renderHistory();
    if (token && pending.size > 0 && ui.statusDot.classList.contains('ok')) {
      setSyncState('ok', 'Есть неотправленные изменения');
    }
  }

  // ---------------------------------------------------------------- events

  function bindEvents() {
    ui.authSubmit.addEventListener('click', submitAuth);
    ui.authToken.addEventListener('keydown', (event) => { if (event.key === 'Enter') submitAuth(); });

    ui.kindExpense.addEventListener('click', () => setKind('expense'));
    ui.kindIncome.addEventListener('click', () => setKind('income'));

    ui.chips.addEventListener('click', (event) => {
      const chip = event.target.closest('.chip');
      if (!chip) return;
      selectedCategory[kind] = chip.dataset.id;
      renderChips();
    });

    ui.add.addEventListener('click', addEntry);
    ui.amount.addEventListener('keydown', (event) => { if (event.key === 'Enter') addEntry(); });
    ui.note.addEventListener('keydown', (event) => { if (event.key === 'Enter') addEntry(); });
    ui.amount.addEventListener('input', () => ui.formError.classList.add('hidden'));

    ui.cancelEdit.addEventListener('click', endEdit);

    ui.history.addEventListener('click', (event) => {
      const button = event.target.closest('.row-delete');
      if (button) {
        deleteEntry(button.dataset.id);
        return;
      }
      const row = event.target.closest('.row');
      if (row) startEdit(row.dataset.id);
    });

    ui.syncNow.addEventListener('click', () => sync());

    // Settings screen
    ui.settingsBtn.addEventListener('click', showSettings);
    ui.settingsBack.addEventListener('click', () => {
      showMain();
      renderAll();
    });
    ui.settingsCurrencySave.addEventListener('click', saveCurrency);
    ui.settingsCurrency.addEventListener('keydown', (event) => { if (event.key === 'Enter') saveCurrency(); });
    ui.settingsCurrency.addEventListener('input', () => setFieldError(ui.settingsCurrencyError, ''));
    ui.settingsBudgets.addEventListener('input', () => setFieldError(ui.settingsBudgetsError, ''));
    ui.settingsBudgetsSave.addEventListener('click', saveBudgets);
    ui.settingsCategoryAdd.addEventListener('click', () => addCategory('expense'));
    ui.settingsCategoryName.addEventListener('keydown', (event) => { if (event.key === 'Enter') addCategory('expense'); });
    ui.settingsCategoryEmoji.addEventListener('keydown', (event) => { if (event.key === 'Enter') addCategory('expense'); });
    ui.settingsCategoryName.addEventListener('input', () => setFieldError(ui.settingsCategoryError, ''));
    ui.settingsCategoryEmoji.addEventListener('input', () => setFieldError(ui.settingsCategoryError, ''));
    ui.settingsSourceAdd.addEventListener('click', () => addCategory('income'));
    ui.settingsSourceName.addEventListener('keydown', (event) => { if (event.key === 'Enter') addCategory('income'); });
    ui.settingsSourceEmoji.addEventListener('keydown', (event) => { if (event.key === 'Enter') addCategory('income'); });
    ui.settingsSourceName.addEventListener('input', () => setFieldError(ui.settingsSourceError, ''));
    ui.settingsSourceEmoji.addEventListener('input', () => setFieldError(ui.settingsSourceError, ''));
    ui.settingsExpenseCategories.addEventListener('click', (event) => {
      const button = event.target.closest('.settings-delete');
      if (button) deleteCategory('expense', button.dataset.id);
    });
    ui.settingsIncomeCategories.addEventListener('click', (event) => {
      const button = event.target.closest('.settings-delete');
      if (button) deleteCategory('income', button.dataset.id);
    });
    ui.settingsTokenSave.addEventListener('click', saveToken);
    ui.settingsToken.addEventListener('keydown', (event) => { if (event.key === 'Enter') saveToken(); });
    ui.settingsToken.addEventListener('input', () => setFieldError(ui.settingsTokenError, ''));
    ui.settingsSyncNow.addEventListener('click', () => sync());

    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible' && token) sync({ silent: true });
    });
    window.addEventListener('online', () => { if (token) sync({ silent: true }); });
    setInterval(() => {
      if (document.visibilityState === 'visible' && token) sync({ silent: true });
    }, POLL_MS);
  }

  function init() {
    loadCache();
    bindEvents();
    if (!token) {
      showAuth('');
      return;
    }
    showMain();
    renderAll();
    sync();
  }

  document.addEventListener('DOMContentLoaded', init);
})();
