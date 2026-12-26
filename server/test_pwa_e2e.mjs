#!/usr/bin/env node
// End-to-end UI test for the VibeSpend PWA.
//
// Starts the real server/server.py on a free localhost port, launches headless
// Chrome (DevTools protocol over WebSocket, no npm dependencies) with a mobile
// viewport and drives the app like a user: login, settings, adding a category
// and an income source, budgets, currency, validation errors, deleting a
// category (and its budget), wrong token -> login screen -> recovery.
//
// Usage:
//   node server/test_pwa_e2e.mjs [screenshot-dir]
//   CHROME_BIN=/path/to/chrome node server/test_pwa_e2e.mjs
//
// Requires Node 22+ (global WebSocket/fetch) and Chrome/Chromium. If no browser
// is found the script prints SKIP and exits 0 (the rest of the tests still run
// in CI without a browser).
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import net from 'node:net';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const TOKEN = 'pwa-e2e-token-0123456789';

function findChrome() {
  const candidates = [
    process.env.CHROME_BIN,
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
    '/usr/bin/google-chrome',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
  ].filter(Boolean);
  return candidates.find((candidate) => existsSync(candidate)) || null;
}

function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitFor(fn, timeout = 8000, label = 'condition') {
  const start = Date.now();
  let lastError;
  while (Date.now() - start < timeout) {
    try {
      const value = await fn();
      if (value) return value;
    } catch (error) {
      lastError = error;
    }
    await sleep(100);
  }
  throw new Error('timeout waiting for ' + label + (lastError ? ': ' + lastError.message : ''));
}

const chromePath = findChrome();
if (!chromePath) {
  console.log('SKIP: Chrome/Chromium not found (set CHROME_BIN to run the PWA e2e test)');
  process.exit(0);
}

const shotsDir = process.argv[2]
  ? path.resolve(process.argv[2])
  : mkdtempSync(path.join(tmpdir(), 'vibespend-pwa-shots-'));
mkdirSync(shotsDir, { recursive: true });
const work = mkdtempSync(path.join(tmpdir(), 'vibespend-pwa-e2e-'));
const PORT = await freePort();
const CDP_PORT = await freePort();
const BASE = `http://127.0.0.1:${PORT}`;

const server = spawn('python3', [
  path.join(REPO, 'server/server.py'),
  '--host', '127.0.0.1', '--port', String(PORT),
  '--data-dir', path.join(work, 'data'),
  '--static', path.join(REPO, 'server/static'),
], {
  env: { ...process.env, VIBESPEND_TOKEN: TOKEN, PYTHONDONTWRITEBYTECODE: '1' },
  stdio: 'ignore',
});

const chrome = spawn(chromePath, [
  '--headless=new',
  `--remote-debugging-port=${CDP_PORT}`,
  `--user-data-dir=${path.join(work, 'chrome-profile')}`,
  '--no-first-run', '--no-default-browser-check', '--disable-gpu', '--hide-scrollbars',
  'about:blank',
], { stdio: 'ignore' });

let ws;
let nextId = 0;
const pending = new Map();
const jsErrors = [];
const checks = [];

function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    const id = ++nextId;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
}

async function evaluate(expression, awaitPromise = true) {
  const result = await send('Runtime.evaluate', { expression, awaitPromise, returnByValue: true });
  if (result.exceptionDetails) {
    throw new Error('JS exception: ' + (result.exceptionDetails.exception?.description || result.exceptionDetails.text));
  }
  return result.result?.value;
}

async function setInput(selector, value) {
  await evaluate(`(() => { const el = document.querySelector(${JSON.stringify(selector)}); el.value = ${JSON.stringify(value)}; el.dispatchEvent(new Event('input', { bubbles: true })); })()`);
}

async function click(selector) {
  await evaluate(`document.querySelector(${JSON.stringify(selector)}).click()`);
}

async function shot(name, fullHeight) {
  if (fullHeight) {
    await send('Emulation.setDeviceMetricsOverride', { width: 390, height: fullHeight, deviceScaleFactor: 2, mobile: true });
  }
  const result = await send('Page.captureScreenshot', { format: 'png' });
  writeFileSync(path.join(shotsDir, name), Buffer.from(result.data, 'base64'));
  if (fullHeight) {
    await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 2, mobile: true });
  }
}

async function serverState() {
  const response = await fetch(`${BASE}/api/state?since=0`, { headers: { Authorization: 'Bearer ' + TOKEN } });
  return response.json();
}

function check(name, ok, detail = '') {
  checks.push({ name, ok });
  console.log((ok ? 'PASS ' : 'FAIL ') + name + (ok || !detail ? '' : ' -> ' + detail));
}

// The Mac app uploads defaults into an empty server; seed the same meta here.
async function seedDefaults() {
  await waitFor(async () => (await fetch(`${BASE}/health`)).ok, 8000, 'local server');
  const meta = {
    currencySymbol: '₽',
    categories: [['Еда', '🍽️'], ['Транспорт', '🚇'], ['Дом', '🏠'], ['Развлечения', '🎮'], ['Здоровье', '💊'], ['Прочее', '📦']]
      .map(([name, emoji]) => ({ id: randomUUID(), name, emoji })),
    incomeCategories: [['Зарплата', '💼'], ['Фриланс', '💻'], ['Подарки', '🎁'], ['Прочее', '📦']]
      .map(([name, emoji]) => ({ id: randomUUID(), name, emoji })),
    budgets: [],
    updatedAt: 1000,
  };
  const response = await fetch(`${BASE}/api/sync`, {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + TOKEN, 'Content-Type': 'application/json' },
    body: JSON.stringify({ since: 0, entries: [], meta }),
  });
  if (!response.ok) throw new Error('seed failed: ' + (await response.text()));
}

try {
  await seedDefaults();
  await waitFor(async () => (await fetch(`http://127.0.0.1:${CDP_PORT}/json/version`)).ok, 12000, 'chrome');

  const targets = await (await fetch(`http://127.0.0.1:${CDP_PORT}/json/list`)).json();
  const page = targets.find((target) => target.type === 'page');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = reject; });
  ws.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      const entry = pending.get(message.id);
      pending.delete(message.id);
      message.error ? entry.reject(new Error(message.error.message)) : entry.resolve(message.result);
    } else if (message.method === 'Runtime.exceptionThrown') {
      jsErrors.push('exception: ' + (message.params.exceptionDetails.exception?.description || message.params.exceptionDetails.text));
    } else if (message.method === 'Runtime.consoleAPICalled' && message.params.type === 'error') {
      jsErrors.push('console.error: ' + message.params.args.map((argument) => argument.value ?? argument.description).join(' '));
    }
  };
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 2, mobile: true });
  await send('Page.navigate', { url: `${BASE}/` });
  await waitFor(() => evaluate(`document.readyState === 'complete' && !!document.getElementById('auth-submit')`), 8000, 'page load');

  // --- login
  check('auth screen visible first', await evaluate(`!document.getElementById('auth-screen').classList.contains('hidden')`));
  check('status bar hidden on auth', await evaluate(`document.getElementById('statusbar').classList.contains('hidden')`));
  await shot('01-auth.png');
  await setInput('#auth-token', TOKEN);
  await click('#auth-submit');
  await waitFor(() => evaluate(`!document.getElementById('main-screen').classList.contains('hidden')`), 5000, 'main screen');
  await waitFor(() => evaluate(`document.getElementById('status-text').textContent.includes('Синхронизировано')`), 6000, 'first sync');
  check('main visible after login', true);
  check('status bar visible on main', await evaluate(`!document.getElementById('statusbar').classList.contains('hidden')`));
  check('6 default chips rendered', (await evaluate(`document.querySelectorAll('#chips .chip').length`)) === 6);
  await shot('02-main.png');

  // --- settings screen
  await click('#settings-btn');
  await waitFor(() => evaluate(`!document.getElementById('settings-screen').classList.contains('hidden')`), 3000, 'settings screen');
  check('settings: 7 budget inputs (overall + 6 categories)', (await evaluate(`document.querySelectorAll('#settings-budgets .budget-input').length`)) === 7);
  check('settings: 6 expense categories listed', (await evaluate(`document.querySelectorAll('#settings-expense-categories .settings-list-row').length`)) === 6);
  check('settings: 4 income sources listed', (await evaluate(`document.querySelectorAll('#settings-income-categories .settings-list-row').length`)) === 4);
  check('settings: currency prefilled', (await evaluate(`document.getElementById('settings-currency').value`)) === '₽');
  await shot('03-settings.png', 1900);

  // --- add expense category
  await setInput('#settings-category-emoji', '🧪');
  await setInput('#settings-category-name', 'Тесты PWA');
  await click('#settings-category-add');
  await waitFor(async () => (await serverState()).meta.categories.length === 7, 6000, 'server categories 7');
  let state = await serverState();
  const added = state.meta.categories.find((category) => category.name === 'Тесты PWA');
  check('category added and synced to server', !!added && added.emoji === '🧪', JSON.stringify(added));
  check('new category row appears with budget field', (await evaluate(`document.querySelectorAll('#settings-budgets .budget-input').length`)) === 8);
  check('add-category inputs cleared', (await evaluate(`document.getElementById('settings-category-name').value`)) === '');

  // --- empty name validation
  await setInput('#settings-category-name', '   ');
  await click('#settings-category-add');
  check('empty category name shows error', await evaluate(`!document.getElementById('settings-category-error').classList.contains('hidden')`));
  await setInput('#settings-category-name', '');

  // --- budgets: overall 50000 + new category 2500
  await setInput('#settings-budgets .budget-input[data-key="overall"]', '50000');
  await evaluate(`(() => { const row = [...document.querySelectorAll('#settings-budgets .settings-budget-row')].find((r) => r.textContent.includes('Тесты PWA')); row.querySelector('.budget-input').value = '2500'; })()`);
  await click('#settings-budgets-save');
  await waitFor(async () => { const s = await serverState(); return s.meta.budgets.length === 2; }, 6000, 'server budgets 2');
  state = await serverState();
  check('overall budget saved', state.meta.budgets.some((b) => b.categoryID === null && b.limitMinor === 5000000), JSON.stringify(state.meta.budgets));
  check('category budget saved', state.meta.budgets.some((b) => b.categoryID === added.id && b.limitMinor === 250000), JSON.stringify(state.meta.budgets));

  // --- invalid budget
  await setInput('#settings-budgets .budget-input[data-key="overall"]', 'abc');
  await click('#settings-budgets-save');
  check('invalid budget shows error', await evaluate(`!document.getElementById('settings-budgets-error').classList.contains('hidden')`));

  // --- income source
  await setInput('#settings-source-emoji', '₿');
  await setInput('#settings-source-name', 'Крипта');
  await click('#settings-source-add');
  await waitFor(async () => (await serverState()).meta.incomeCategories.length === 5, 6000, 'server sources 5');
  state = await serverState();
  check('income source added and synced', state.meta.incomeCategories.some((c) => c.name === 'Крипта' && c.emoji === '₿'));
  check('income source row rendered', (await evaluate(`document.querySelectorAll('#settings-income-categories .settings-list-row').length`)) === 5);

  // --- currency
  await setInput('#settings-currency', '€');
  await click('#settings-currency-save');
  await waitFor(async () => (await serverState()).meta.currencySymbol === '€', 6000, 'server currency');
  check('currency saved to server', true);
  await waitFor(() => evaluate(`document.getElementById('currency').textContent === '€'`), 4000, 'main currency updated');
  check('budget inputs keep limits after re-render', (await evaluate(`document.querySelector('#settings-budgets .budget-input[data-key="overall"]').value`)) === '50000');
  check('stale validation errors cleared after a successful save', await evaluate(`document.getElementById('settings-budgets-error').classList.contains('hidden')`));
  await shot('04-settings-changed.png', 1900);

  // --- delete category removes its budget
  await evaluate(`window.confirm = () => true`);
  await evaluate(`(() => { const row = [...document.querySelectorAll('#settings-expense-categories .settings-list-row')].find((r) => r.textContent.includes('Тесты PWA')); row.querySelector('.settings-delete').click(); })()`);
  await waitFor(async () => { const s = await serverState(); return s.meta.categories.length === 6 && s.meta.budgets.length === 1; }, 6000, 'category deleted with budget');
  state = await serverState();
  check('deleted category removed from server', !state.meta.categories.some((c) => c.name === 'Тесты PWA'));
  check('its budget removed too', state.meta.budgets.length === 1 && state.meta.budgets[0].categoryID === null);
  check('budget rows back to 7', (await evaluate(`document.querySelectorAll('#settings-budgets .budget-input').length`)) === 7);

  // --- back to main, state persisted locally
  await click('#settings-back');
  await waitFor(() => evaluate(`!document.getElementById('main-screen').classList.contains('hidden')`), 3000, 'back to main');
  await evaluate(`document.getElementById('kind-income').click()`);
  check('income chips include new source', await evaluate(`document.getElementById('chips').textContent.includes('Крипта')`));
  check('main currency is € after back', (await evaluate(`document.getElementById('currency').textContent`)) === '€');
  check('metaDirty cleared after sync', (await evaluate(`JSON.parse(localStorage.getItem('vibespend.cache.v1')).metaDirty`)) === false);
  await shot('05-main-after.png');

  // --- wrong token -> auth screen -> recovery
  await click('#settings-btn');
  await waitFor(() => evaluate(`!document.getElementById('settings-screen').classList.contains('hidden')`), 3000, 'settings again');
  await setInput('#settings-token', 'wrong-token-000');
  await click('#settings-token-save');
  await waitFor(() => evaluate(`!document.getElementById('auth-screen').classList.contains('hidden')`), 5000, 'auth screen after wrong token');
  check('wrong token leads to auth screen', true);
  check('status bar hidden on auth after 401', await evaluate(`document.getElementById('statusbar').classList.contains('hidden')`));
  await setInput('#auth-token', TOKEN);
  await click('#auth-submit');
  await waitFor(() => evaluate(`!document.getElementById('main-screen').classList.contains('hidden')`), 5000, 'main after relogin');
  await waitFor(() => evaluate(`document.getElementById('status-text').textContent.includes('Синхронизировано')`), 6000, 'sync after relogin');
  check('recovered with correct token', true);

  await sleep(300);
  check('no JS errors in console', jsErrors.length === 0, jsErrors.join(' | '));
} catch (error) {
  console.log('E2E FAILED:', error.message);
  if (jsErrors.length) console.log('JS errors:', jsErrors.join(' | '));
  checks.push({ name: 'e2e completed', ok: false });
} finally {
  try { if (ws) ws.close(); } catch { /* ignore */ }
  chrome.kill('SIGKILL');
  server.kill('SIGKILL');
  await sleep(300);
  try { rmSync(work, { recursive: true, force: true }); } catch { /* ignore */ }
  const failed = checks.filter((entry) => !entry.ok);
  console.log(`Screenshots: ${shotsDir}`);
  console.log(`\nRESULT: ${checks.length - failed.length}/${checks.length} checks passed`);
  process.exit(failed.length ? 1 : 0);
}
