'use strict';
// Drives the real popup (extension/popup.html + popup.js + shared.js) in
// headless Chrome with a scripted browser API (popup/mock.js) and one
// scenario per page load (popup/driver.js).
const assert = require('assert/strict');
const EXT = process.env.EXT || require('path').resolve(__dirname, '../../extension');
const runner = require('./popup/runner');

// One scenario per page load, in WebKit or headless Chrome (popup/runner.js).
function run(cfg) {
  return runner.run(cfg, { ext: EXT });
}

const engineNone = { configured: 'auto', active: null, provider: 'anthropic', providerName: 'Anthropic Claude', model: 'claude-haiku-5-5', hasKey: false,
  localModelId: 'mlx-community/gemma-4-e4b-it-4bit', localModelDownloaded: false, localModelLoaded: false };
const engineCloud = Object.assign({}, engineNone, { configured: 'cloud', active: 'cloud', hasKey: true });
const translateSettings = { settings: { enabled: true, mode: 'translate', targetLang: 'zh-TW', annotateLevel: 'B1', fontScale: 1, bottomOffset: 10, prefsUpdatedAt: 5 } };
const base = (scenario, extra) => Object.assign({ scenario, engine: engineNone, store: translateSettings,
  tabUrl: 'https://www.netflix.com/watch/81', status: { onWatchPage: true, status: 'error', errorCode: 'engine-not-ready', tracks: [], totalCues: 10, translatedCount: 0 } }, extra || {});

let passed = 0;
function test(name, fn) {
  try { fn(); passed++; console.log('ok   ' + name); }
  catch (e) { console.log('FAIL ' + name + '\n     ' + (e.stack || e.message).split('\n').slice(0, 4).join('\n     ')); process.exitCode = 1; }
}

const engineHosted = Object.assign({}, engineNone, { configured: 'hosted', active: 'hosted', hostedConsent: true });
const engineNeedsConsent = Object.assign({}, engineNone, { configured: 'hosted', active: null, hostedConsent: false });
const watchingDone = { onWatchPage: true, status: 'done', tracks: [], totalCues: 10, translatedCount: 10 };

test('engine working: nothing said about it (no name, no 已就緒), no status line, no form', () => {
  const r = run(base('engine-banner', { engine: engineCloud, status: watchingDone }));
  assert.equal(r.before.banner, '');
  assert.equal(r.before.statusShown, false);
  assert.equal(r.before.meter, false, 'no free-quota meter for your own key');
  assert.ok(!/已就緒|運作中|Anthropic Claude/.test(r.before.body), r.before.body);
  assert.deepEqual(r.before.formFields, []);
  assert.deepEqual(r.sent, []);
});

test('no AI engine yet: the banner says how to fix it and opens the app, which may fail to open', () => {
  const r = run(base('engine-banner'));
  assert.equal(r.before.banner, '還沒設定 AI 引擎：同意內建 AI，或在 App 填入自己的金鑰');
  assert.equal(r.before.action, '打開 App');
  assert.equal(r.before.status, '', 'the status line leaves it to the banner');
  assert.deepEqual(r.sent, [{ type: 'open-app', destination: 'general' }]);
  const notDownloaded = run(base('engine-banner', { engine: Object.assign({}, engineNone, { configured: 'local' }) }));
  assert.equal(notDownloaded.before.banner, '本機模型還沒下載，到 MultiSub App 下載後就能用');
  const fails = run(base('quota-meter', { replies: { 'open-app': { ok: false, error: 'open-failed' } } }));
  assert.equal(fails.banner, '還沒設定 AI 引擎：同意內建 AI，或在 App 填入自己的金鑰');
});

test('built-in AI not agreed to: 需要先同意使用條款 opens the data-use notice; 同意 turns it on, 不同意 closes it', () => {
  const agree = run(base('engine-banner', { engine: engineNeedsConsent, consentAction: 'agree',
    replies: { 'hosted-consent': { ok: true, engine: engineHosted, quota: { limit: 6, used: 1, remaining: 5 } } } }));
  assert.equal(agree.before.banner, '內建 AI 還沒啟用');
  assert.equal(agree.before.action, '需要先同意使用條款');
  assert.equal(agree.dialogOpen, true);
  assert.equal(agree.focused, 'consentAgreeBtn');
  assert.match(agree.dialogText, /使用內建 AI 前，先看資料怎麼處理/);
  assert.match(agree.dialogText, /multisub-api\.ncchen99\.workers\.dev/);
  assert.match(agree.dialogText, /30 天/);
  assert.deepEqual(agree.sent, [{ type: 'hosted-consent', accepted: true }]);
  assert.deepEqual(agree.after, { dialogOpen: false, banner: '', meter: true, meterText: '已用 17%' });
  const decline = run(base('engine-banner', { engine: engineNeedsConsent, consentAction: 'decline' }));
  assert.equal(decline.dialogOpen, true);
  assert.deepEqual(decline.sent, [], 'nothing is sent on 不同意');
  assert.equal(decline.after.dialogOpen, false);
  assert.equal(decline.after.banner, '內建 AI 還沒啟用', 'still locked, the button stays');
});

test('free quota meter: 已用 N% as a progressbar, red at 100%; 「用完」 only after a real refusal', () => {
  const some = run(base('quota-meter', { engine: engineHosted, quota: { limit: 6, used: 2, remaining: 4 }, status: watchingDone }));
  assert.equal(some.shown, true);
  assert.equal(some.text, '已用 33%');
  assert.deepEqual([some.role, some.now, some.max, some.width, some.full], ['progressbar', '33', '100', '33%', false]);
  assert.equal(some.alert, '');
  assert.ok(!/已就緒|運作中/.test(some.body));
  // All credits used, but this title is already unlocked and still going: no alarm.
  const full = run(base('quota-meter', { engine: engineHosted, quota: { limit: 6, used: 6, remaining: 0 },
    status: { onWatchPage: true, status: 'translating', tracks: [], totalCues: 10, translatedCount: 4 } }));
  assert.deepEqual([full.text, full.now, full.full], ['已用 100%', '100', true]);
  assert.equal(full.alert, '', 'no 額度用完 while the unlocked title is being processed');
  assert.equal(full.status, '翻譯中 4 / 10');
  // The next title is refused: now it says so, with what to do.
  const refused = run(base('quota-meter', { engine: engineHosted, quota: { limit: 6, used: 6, remaining: 0 },
    status: { onWatchPage: true, status: 'error', errorCode: 'quota-exceeded', tracks: [], totalCues: 10, translatedCount: 0 } }));
  assert.match(refused.alert, /^今日免費額度已用完/);
  assert.equal(refused.status, '');
  // Netflix mode needs no AI: no meter.
  const netflix = run(base('quota-meter', { engine: engineHosted, quota: { limit: 6, used: 2, remaining: 4 },
    store: { settings: Object.assign({}, translateSettings.settings, { mode: 'netflix' }) } }));
  assert.equal(netflix.shown, false);
});

test('Netflix tab without access (URL hidden): 允許存取 banner, no "open Netflix" status or button', () => {
  const r = run(base('perm', { permission: false, tabUrl: undefined, status: null }));
  assert.equal(r.banner, 'MultiSub 還沒有 Netflix 的存取權限');
  assert.equal(r.action, '允許存取');
  assert.equal(r.status, '');
  assert.equal(r.openNetflixShown, false);
});

// An English episode playing in the tab, so 整理本集單字 is enabled.
const watchingEnglish = { onWatchPage: true, movieId: '81', status: 'ready', secondState: 'ready', totalCues: 10, translatedCount: 0,
  tracks: [{ id: 'en1', language: 'en', label: 'English', trackType: 'PRIMARY' }], activeTrackId: 'en1' };
// 整理本集單字 needs an engine, so these run with one set up.
const vocabBase = (scenario, extra) => base(scenario, Object.assign({ status: watchingEnglish, engine: engineCloud }, extra || {}));
const distinct = (list) => list.filter((x, i) => i === 0 || x !== list[i - 1]);

test('整理本集單字: handed off, then the app\'s progress, polled until done; 打開生詞本 opens the app', () => {
  const r = run(vocabBase('vocab-handoff', { vocabAfter: [
    { ok: true, state: 'queued', accepted: false, done: 0, total: 0 },
    { ok: true, state: 'running', accepted: true, done: 0, total: 12 },
    { ok: true, state: 'running', accepted: true, done: 3, total: 12 },
    { ok: true, state: 'running', accepted: true, done: 7, total: 12 },
    { ok: true, state: 'done', accepted: true, done: 12, total: 12, wordCount: 48 }
  ] }));
  assert.deepEqual(r.before, { shown: false, calls: 1 }); // asked once for this episode; nothing to show
  assert.equal(r.organizeSent, 1);
  const shown = r.seen.filter((s) => s.shown);
  assert.deepEqual(distinct(shown.map((s) => s.text)),
    ['正在交給 MultiSub App…', '已交給 MultiSub App，稍後開始整理', '準備中…', '整理中（3/12）', '整理中（7/12）', '整理好了：48 個單字']);
  const running = shown.find((s) => s.text === '整理中（3/12）');
  assert.equal(running.spinner, true);
  assert.equal(running.disabled, true); // pressing it again would change nothing
  assert.equal(running.open, false);
  assert.equal(running.sub, '約需幾分鐘，可以繼續看片');
  const done = shown[shown.length - 1];
  assert.deepEqual(done, { shown: true, text: '整理好了：48 個單字', sub: '',
    cls: 'vocab-status-text ok', spinner: false, open: true, disabled: false });
  assert.equal(r.callsAfter, r.callsAtDone, 'no more polling once done');
  assert.ok(r.movieIds.every((id) => id === '81'));
  assert.deepEqual(r.openApp, [{ type: 'open-app', destination: 'vocab' }]);
  assert.equal(r.sub, '沒看到的話，請切到 MultiSub App 的「生詞本」');
  // 打開生詞本 when the app can't be opened
  const r2 = run(vocabBase('vocab-handoff', { replies: { 'open-app': { ok: false, error: 'open-failed' } },
    vocabAfter: [{ ok: true, state: 'done', accepted: true, done: 3, total: 3, wordCount: 5 }] }));
  assert.equal(r2.sub, '打不開 MultiSub App，請確認已安裝');
  assert.match(r2.subCls, /err/);
});

test('opening on an episode with a recent status shows it; polls only while queued or running', () => {
  const done = run(vocabBase('vocab-on-open', { vocabInitial: { ok: true, state: 'done', done: 4, total: 4, wordCount: 21 } }));
  assert.equal(done.first.text, '整理好了：21 個單字');
  assert.equal(done.first.open, true);
  assert.equal(done.calls, 1);
  const running = run(vocabBase('vocab-on-open', { vocabInitial: { ok: true, state: 'running', accepted: true, done: 2, total: 9 } }));
  assert.equal(running.first.text, '整理中（2/9）');
  assert.equal(running.first.spinner, true);
  assert.equal(running.first.disabled, true);
  assert.ok(running.calls >= 3, 'polled about every 2 s, got ' + running.calls);
  const none = run(vocabBase('vocab-on-open'));
  assert.equal(none.first.shown, false);
  assert.equal(none.first.disabled, false);
  assert.equal(none.calls, 1);
});

test('a failed run shows the reason and what to do, from the code (or the app\'s message for an unknown one)', () => {
  const text = (status) => run(vocabBase('vocab-on-open', { vocabInitial: Object.assign({ ok: true, state: 'failed', accepted: true }, status) })).first;
  const engine = text({ code: 'engine-not-ready', message: '尚未設定 AI 引擎' });
  assert.equal(engine.text, '還沒設定 AI 引擎。在 MultiSub App 設定好後再整理一次');
  assert.equal(engine.cls, 'vocab-status-text err');
  assert.equal(engine.disabled, false); // pressing it again is the retry
  assert.equal(engine.open, false);
  // The app writes this when it quits mid-run: no spinner, and the button is free again.
  const interrupted = text({ code: 'vocab-interrupted' });
  assert.equal(interrupted.text, '整理到一半停了，可能是 App 被關掉，再整理一次就好');
  assert.equal(interrupted.spinner, false);
  assert.equal(interrupted.disabled, false);
  // The appex writes this when it staged the transcript but couldn't open the app.
  const openFailed = text({ accepted: false, code: 'open-failed' });
  assert.equal(openFailed.text, '打不開 MultiSub App，請確認已安裝');
  assert.equal(openFailed.spinner, false);
  assert.equal(openFailed.disabled, false);
  assert.equal(text({ code: 'auth-failed' }).text, '整理失敗：API Key 無效或已過期，請到 MultiSub App 重新貼上');
  assert.equal(text({ code: 'vocab-failed', message: '整理失敗：伺服器沒有回應。' }).text, '整理失敗：伺服器沒有回應。');
});

test('整理本集單字 that never reaches the app: the error under the button, no status', () => {
  const r = run(vocabBase('vocab-click-error', { organizeReply: { ok: false, error: 'open-failed' } }));
  assert.equal(r.hint, '打不開 MultiSub App，請確認已安裝');
  assert.match(r.cls, /err/);
  assert.equal(r.shown, false);
  assert.equal(r.disabled, false);
  const r2 = run(vocabBase('vocab-click-error', { organizeThrows: true }));
  assert.equal(r2.hint, '連不到 Netflix 分頁');
});

test('slow first ping: neutral loading state, then the real view', () => {
  const r = run(base('slow-ping', { pingDelay: 2000 }));
  assert.equal(r.snaps[0].loading, true);
  assert.equal(r.snaps[1].mainShown, true);
  assert.equal(r.snaps[1].banner, '還沒設定 AI 引擎：同意內建 AI，或在 App 填入自己的金鑰');
});

test('no settings yet: everyday view in Netflix mode with the system language, nothing stamped or pushed', () => {
  const r = run(base('defaults', { store: {}, languages: ['ja-JP', 'en-US'], status: { onWatchPage: true, status: 'ready', secondState: 'ready', tracks: [] } }));
  assert.deepEqual(r.checked, ['netflix']);
  assert.equal(r.targetLang, 'ja');
  assert.equal(r.targetLabel, '日本語', 'the custom dropdown shows the choice');
  assert.equal(r.nativeSelects, 0);
  assert.equal(r.status, '', 'nothing to say while it works');
  assert.equal(r.banner, false); // Netflix mode needs no engine
  assert.ok(!/已就緒|運作中|Netflix 字幕已載入/.test(r.body));
  assert.equal(r.mainShown, true);
  assert.equal(r.meter, false);
  assert.equal(r.displaySettings, true);
  assert.equal(r.vocabShown, true);
  assert.equal(r.chooser, false);
  assert.deepEqual(r.sentPrefs, []);
  assert.ok(!r.stored || !r.stored.prefsUpdatedAt);
  // zh-Hant system language, and one the extension doesn't offer
  assert.equal(run(base('defaults', { store: {}, languages: ['zh-Hant-TW'] })).targetLang, 'zh-TW');
  assert.equal(run(base('defaults', { store: {}, languages: ['zh-CN'] })).targetLang, 'zh-CN');
  assert.equal(run(base('defaults', { store: {}, languages: ['fi-FI', 'ja-JP'] })).targetLang, 'zh-TW');
  // a mode chosen in the app is what shows, not the default
  const app = run(base('defaults', { store: {}, languages: ['ja-JP'], prefs: { mode: 'annotate', targetLang: 'ko', updatedAt: 3 } }));
  assert.deepEqual(app.checked, ['annotate']);
  assert.equal(app.targetLang, 'ko');
  assert.deepEqual(app.sentPrefs, []);
  assert.equal(app.stored.prefsUpdatedAt, 3);
});

test('a display change with nothing chosen stores neither mode, language nor level; 還原預設 resets it', () => {
  const r = run(base('display-change', { store: {}, languages: ['ja-JP'] }));
  assert.equal(r.stored.bottomOffset, 25);
  assert.deepEqual(r.preview, { bottom: '25%', shown: '25%' });
  assert.equal(r.reset, 10);
  assert.equal(r.merged || r.drag, false, 'merged and drag settings are gone');
  assert.ok(!('mergedMode' in r.stored));
  assert.equal(r.stored.prefsUpdatedAt, 0);
  for (const k of ['mode', 'targetLang', 'annotateLevel']) assert.ok(!(k in r.stored), k);
  assert.deepEqual(r.sentPrefs, []);
});

test('picking a mode in the switch is an explicit choice: stamped and sent to the app', () => {
  const r = run(base('pick-mode', { store: {}, languages: ['ko-KR'] }));
  assert.equal(r.sentPrefs.length, 1);
  assert.equal(r.sentPrefs[0].prefs.mode, 'translate');
  assert.equal(r.sentPrefs[0].prefs.targetLang, 'ko');
  assert.ok(r.sentPrefs[0].prefs.updatedAt > 0);
  assert.equal(r.stored.mode, 'translate');
  assert.ok(r.stored.prefsUpdatedAt > 0);
  assert.equal(r.banner, '還沒設定 AI 引擎：同意內建 AI，或在 App 填入自己的金鑰'); // an AI mode needs an engine
});

test('a size slider shows each step on the video while it moves, and is stored when let go', () => {
  const r = run(base('slider-drag'));
  assert.deepEqual(r.previews.map((m) => m.fontScale), [1.1, 1.2, 1.3]);
  assert.ok(r.previews.every((m) => m.bottomOffset === 10));
  assert.deepEqual(r.storedDuring, [1, 1, 1]); // nothing written mid-drag
  assert.equal(r.storedAfter, 1.3);
  assert.equal(r.shown, '130%');
  assert.equal(r.previewSize, '14.3px', 'the preview follows the slider');
});

console.log('\n' + passed + ' tests passed' + (process.exitCode ? ', some FAILED' : ''));
