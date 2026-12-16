'use strict';
// Builds the Swift files in MultiSub/Shared that the checks need (the app
// and the extension both compile them), the app's StreamingDownloadDelegate
// (Foundation only), and tests/native/main.swift, and runs the result. The
// checks cover what decides, on disk alone, whether a local model is
// downloaded, which model folders the app lists and what an unfinished
// download left, partial folders included (MultiSubPaths), how a download
// writes its file (a write that fails, as on a full disk, ends it with an
// error instead of quitting the app, and keeps what can be resumed), which
// custom server addresses can be saved (CloudSettings.baseURLProblem), and
// how consent is keyed per custom address, older "custom" records included
// (CloudSettings.normalizedBaseURL, MultiSubConfig.consentKey). For each
// address it accepts, this file then checks that the WHATWG URL parser finds
// the host and port Foundation sends to.
// Skips (exit 0) when not on macOS or when there is no Swift compiler.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const HERE = __dirname;
const SHARED = path.resolve(HERE, '../../MultiSub/Shared');
// Paths.swift needs AppIdentity.swift; Config.swift needs CloudLLM.swift
// (CloudProvider) and LanguageNames.swift.
const SOURCES = ['AppIdentity.swift', 'CloudLLM.swift', 'Config.swift', 'HostedLLM.swift', 'LanguageNames.swift', 'Lexicon.swift', 'Paths.swift', 'Prompts.swift']
  .map((f) => path.join(SHARED, f))
  .concat(path.resolve(HERE, '../../MultiSub/MultiSub/StreamingDownloadDelegate.swift'));
const OUT = path.join(HERE, '.build', 'checks');

function skip(why) {
  console.log('skipped: ' + why);
  process.exit(0);
}

if (process.platform !== 'darwin') skip('the Swift checks need macOS');
if (spawnSync('xcrun', ['--find', 'swiftc'], { encoding: 'utf8' }).status !== 0) {
  skip('no Swift compiler (Xcode or the Command Line Tools are needed)');
}

fs.mkdirSync(path.dirname(OUT), { recursive: true });
// Same language mode and deployment target as the Xcode project.
const arch = os.arch() === 'arm64' ? 'arm64' : 'x86_64';
const build = spawnSync('xcrun', ['swiftc', '-swift-version', '5', '-target', arch + '-apple-macos15.0',
  ...SOURCES, path.join(HERE, 'main.swift'), '-o', OUT], { encoding: 'utf8' });
if (build.status !== 0) {
  console.log('FAIL the checks did not build\n' + String(build.stderr || build.error || '').trim());
  process.exit(1);
}

const run = spawnSync(OUT, [], { encoding: 'utf8', timeout: 60000 });
const probes = [];
let result = null;
for (const line of String(run.stdout || '').split('\n')) {
  if (line.startsWith('PROBE ')) probes.push(JSON.parse(line.slice(6)));
  else if (line.startsWith('RESULT ')) result = JSON.parse(line.slice(7));
  else if (line) console.log(line);
}
if (run.stderr) console.log(String(run.stderr).trim());
if (!result) {
  console.log('FAIL the checks stopped early' + (run.signal ? ' (killed by ' + run.signal + ')' : ''));
  process.exit(1);
}

let { passed, failed } = result;
function test(name, fn) {
  try { fn(); passed++; console.log('ok   ' + name); }
  catch (e) { failed++; console.log('FAIL ' + name + '\n     ' + e.message); }
}

test('every accepted address names the same server in the popup (WHATWG) and in Foundation', () => {
  if (probes.length === 0) throw new Error('no addresses came back from the Swift checks');
  const defaultPort = (u) => (u.protocol === 'https:' ? 443 : 80);
  const mismatches = [];
  for (const p of probes) {
    let u;
    try { u = new URL(p.url.trim()); } catch (e) { mismatches.push(p.url + ': WHATWG cannot parse it'); continue; }
    // WHATWG keeps IPv6 brackets in hostname; Foundation's host has none.
    const host = u.hostname.replace(/^\[(.*)\]$/, '$1');
    const port = u.port ? Number(u.port) : defaultPort(u);
    const foundationPort = p.port == null ? defaultPort(u) : p.port;
    if (host !== p.host || port !== foundationPort) {
      mismatches.push(`${JSON.stringify(p.url)}: WHATWG ${host}:${port}, Foundation ${p.host}:${foundationPort}`);
    }
  }
  if (mismatches.length) throw new Error(mismatches.join('\n     '));
});

// MARK: - App Store StoreKit 2 Tip Jar checks (-D APP_STORE)

const TIPJAR_OUT = path.join(HERE, '.build', 'tipjar-checks');
const TIPJAR_SOURCES = [
  path.join(SHARED, 'AppIdentity.swift'),
  path.resolve(HERE, '../../MultiSub/MultiSub/UI/TipJarStore.swift'),
  path.join(HERE, 'tipjar.swift'),
];
const tipBuild = spawnSync('xcrun', ['swiftc', '-swift-version', '5', '-target', arch + '-apple-macos15.0',
  '-D', 'APP_STORE', ...TIPJAR_SOURCES, '-o', TIPJAR_OUT], { encoding: 'utf8' });
if (tipBuild.status !== 0) {
  failed++;
  console.log('FAIL tip jar checks did not build under -D APP_STORE\n' + String(tipBuild.stderr || tipBuild.error || '').trim());
} else {
  const tipRun = spawnSync(TIPJAR_OUT, [], { encoding: 'utf8', timeout: 60000 });
  let tipResult = null;
  for (const line of String(tipRun.stdout || '').split('\n')) {
    if (line.startsWith('RESULT ')) tipResult = JSON.parse(line.slice(7));
    else if (line) console.log(line);
  }
  if (tipRun.stderr) console.log(String(tipRun.stderr).trim());
  if (!tipResult) {
    failed++;
    console.log('FAIL tip jar checks stopped early' + (tipRun.signal ? ' (killed by ' + tipRun.signal + ')' : ''));
  } else {
    passed += tipResult.passed;
    failed += tipResult.failed;
  }
}

// Strips `#if !APP_STORE` branches (keeping their `#else` branch, if any) so we
// can verify what survives under `-D APP_STORE`.
function activeAppStoreCode(src) {
  const lines = src.split('\n');
  const out = [];
  const stack = [];
  for (const line of lines) {
    const trimmed = line.trim();
    if (/^#if\s+!APP_STORE\b/.test(trimmed)) {
      stack.push({ active: false, isNotAppStore: true });
      continue;
    }
    if (/^#if\b/.test(trimmed)) {
      stack.push({ active: true, isNotAppStore: false });
      out.push(line);
      continue;
    }
    if (/^#else\b/.test(trimmed) && stack.length > 0) {
      const top = stack[stack.length - 1];
      if (top.isNotAppStore) {
        top.active = true;
        continue;
      }
      out.push(line);
      continue;
    }
    if (/^#endif\b/.test(trimmed) && stack.length > 0) {
      const top = stack.pop();
      if (!top.isNotAppStore) out.push(line);
      continue;
    }
    if (stack.every((s) => s.active)) out.push(line);
  }
  return out.join('\n');
}

test('Guideline 3.1.1: #if APP_STORE compiles out all external donation links and Buy Me a Coffee references', () => {
  const files = [
    path.resolve(HERE, '../../MultiSub/Shared/AppIdentity.swift'),
    path.resolve(HERE, '../../MultiSub/MultiSub/UI/AboutSupportView.swift'),
    path.resolve(HERE, '../../MultiSub/MultiSub/UI/TipJarStore.swift'),
  ];
  const forbidden = [/buymeacoffee/i, /buy\s+me\s+a\s+coffee/i, /supportCoffeeURL/, /patreon|ko-fi|paypal/i];
  for (const file of files) {
    const raw = fs.readFileSync(file, 'utf8');
    // Strip comments so explanatory doc comments mentioning compliance don't false-positive.
    const active = activeAppStoreCode(raw).replace(/\/\/.*$/gm, '');
    for (const re of forbidden) {
      if (re.test(active)) {
        throw new Error(`${path.basename(file)} still matches ${re} under APP_STORE`);
      }
    }
  }
});

test('MultiSub.storekit defines the 3 consumable tip products and is excluded from Release resources', () => {
  const storekitPath = path.resolve(HERE, '../../MultiSub/MultiSub/MultiSub.storekit');
  const config = JSON.parse(fs.readFileSync(storekitPath, 'utf8'));
  const ids = (config.products || []).map((p) => p.productID);
  const expected = [
    'com.ncchen.multisub.tip.small',
    'com.ncchen.multisub.tip.medium',
    'com.ncchen.multisub.tip.large',
  ];
  if (JSON.stringify(ids) !== JSON.stringify(expected)) {
    throw new Error(`unexpected .storekit product IDs: ${JSON.stringify(ids)}`);
  }
  for (const p of config.products) {
    if (p.type !== 'Consumable') throw new Error(`${p.productID} type is ${p.type}, want Consumable`);
    const zh = (p.localizations || []).find((l) => l.locale === 'zh_Hant');
    if (!zh || !zh.displayName || !zh.description) {
      throw new Error(`${p.productID} missing zh_Hant localization`);
    }
  }
  if (config.settings && config.settings._developerTeamID) {
    throw new Error('_developerTeamID must stay empty in tracked .storekit file');
  }
  const pbxproj = fs.readFileSync(path.resolve(HERE, '../../MultiSub/MultiSub.xcodeproj/project.pbxproj'), 'utf8');
  if (/MultiSub\.storekit in Resources/.test(pbxproj)) {
    throw new Error('MultiSub.storekit must NOT be in PBXResourcesBuildPhase');
  }
});

console.log('\n' + passed + ' tests passed' + (failed ? ', ' + failed + ' FAILED' : ''));
process.exit(failed ? 1 : 0);
