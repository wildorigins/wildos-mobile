// The Wild OS web installer (docs/installer.md). Talks fastboot to the
// phone over WebUSB with fastboot.js, and runs the install steps from the
// release's signed manifest.json: the same list flash-all.sh and
// flash-all.bat run, so the three never drift apart.
import { FastbootDevice, setDebugLevel } from './vendor/fastboot.mjs';
import { Sha256 } from './sha256.js';

setDebugLevel(0);
const CONFIG = window.WILD_INSTALLER || {};
// The phones this page installs on, by Wild OS device (installer/build.sh
// writes them from each release's manifest): name, codename, fastboot
// product, the key that reaches fastboot, and where the release is.
const PHONES = CONFIG.phones || {};
const phoneInfo = () => PHONES[state.device] || {};
const release = () => (phoneInfo().release || `release/${state.device}/`).replace(/\/?$/, '/');
// The OnePlus 6 answers fastboot like the 6T: the person confirms the model.
const needsModelCheck = () => state.device === 'oneplus-fajita';
const LABELS = ['Before you start', 'OEM unlocking', 'Connect', 'Unlock', 'Firmware check',
  'Download', 'Install', 'Start Wild OS'];
// Steps up to and including the helper run in step 5, the rest in step 7.
const FIRMWARE_STEPS = (steps) => steps.slice(0, steps.findIndex((s) => s[0] === 'helper') + 1);
const INSTALL_STEPS = (steps) => steps.slice(steps.findIndex((s) => s[0] === 'helper') + 1);
// The helper restarts into fastboot when its copy checks out; it takes about
// a minute. Past this the page stops waiting and points at the phone's screen.
const HELPER_TIMEOUT_MS = 6 * 60 * 1000;

const $ = (sel) => document.querySelector(sel);
const state = { step: 1, reached: 1, done: new Set(), fb: null, phone: null, manifest: null, device: '' };

function esc(s) {
  return String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
}

function status(id, cls, text) {
  $(id).innerHTML = `<i class="dot ${cls}"></i>${esc(text)}`;
}

function showError(id, err) {
  const box = $(id);
  box.querySelector('span').textContent = typeof err === 'string' ? err : explain(err);
  box.hidden = false;
}

function clearError(id) {
  $(id).hidden = true;
}

// Turns WebUSB and fastboot failures into something a person can act on.
function explain(err) {
  let msg = (err && (err.message || err.toString())) || '';
  if (!msg || msg === 'null' || msg === 'undefined') msg = 'The phone stopped answering. Unplug it, put it back in fastboot mode and press Connect phone again.';
  if (err && err.name === 'NotFoundError') return 'No phone was chosen. Press Connect phone again and pick the phone in fastboot mode.';
  if (/Access denied|Unable to claim|SecurityError/i.test(msg)) {
    return 'The browser could not open the phone. Close any other program using it (Android Studio, adb, another installer tab) and connect again.';
  }
  if (/Failed to load\/authenticate boot image/i.test(msg)) {
    return 'The phone’s bootloader would not start the helper. Hold Power until the phone turns off, start it in fastboot mode again (Volume up and Power), connect and run the check again. If it says the same, open an issue with what fastboot getvar all prints.';
  }
  if (/disconnected|device was|NetworkError|transferIn|transferOut/i.test(msg)) {
    return 'The phone disconnected. Check the cable, put the phone back in fastboot mode and press the button again.';
  }
  return msg;
}

function renderSteps() {
  const nav = $('#steps');
  nav.innerHTML = '';
  LABELS.forEach((label, i) => {
    const n = i + 1;
    const b = document.createElement('button');
    const done = state.done.has(n) && n !== state.step;
    b.className = 'stp' + (n === state.step ? ' on' : '') + (done ? ' done' : '') + (n > state.reached ? ' off' : '');
    b.innerHTML = `<span class="n">${done ? '<svg aria-hidden="true" width="14" height="14"><use href="#i-tick"/></svg>' : n}</span><span class="t">${esc(label)}</span>`;
    if (n === state.step) b.setAttribute('aria-current', 'step');
    if (n <= state.reached) b.addEventListener('click', () => go(n));
    else b.setAttribute('aria-disabled', 'true');
    nav.appendChild(b);
  });
}

function go(n) {
  state.step = n;
  state.reached = Math.max(state.reached, n);
  document.querySelectorAll('.page').forEach((p) => { p.hidden = Number(p.dataset.step) !== n; });
  renderSteps();
  // However step 4 is reached (Continue, the step list, Back), a phone that
  // is unlocked already skips the unlock and its wipe.
  if (n === 4) skipUnlockIfDone();
}

async function skipUnlockIfDone() {
  if (!state.phone || !state.fb) return;
  if (!state.phone.unlocked) {
    try { state.phone.unlocked = await isUnlocked(); } catch { return; }
  }
  if (state.phone.unlocked && state.step === 4) {
    $('#dev-lock').textContent = 'Unlocked';
    showUnlocked();
  }
}

function finish(n) {
  state.done.add(n);
  renderSteps();
}

// Connecting -------------------------------------------------------------

// Some 6T bootloaders answer getvar product with OnePlus6T rather than
// sdm845. The person still confirms the model with the tick at Connect.
const PRODUCT_ALIASES = { OnePlus6T: 'sdm845' };

// The 6T's bootloader can leave getvar unlocked empty; oem device-info
// then says it in words ("Device unlocked: true").
async function isUnlocked() {
  const fb = state.fb;
  const v = ((await fb.getVariable('unlocked')) || '').toLowerCase();
  if (v === 'yes' || v === 'true') return true;
  if (v === 'no' || v === 'false') return false;
  try {
    const info = (await fb.runCommand('oem device-info')).text || '';
    return /device unlocked:\s*true/i.test(info);
  } catch {
    return false;
  }
}

async function readPhone() {
  const fb = state.fb;
  const v = async (name) => (await fb.getVariable(name)) || '';
  // A phone with LineageOS or another custom recovery can be in fastbootd,
  // the recovery's own fastboot, which can't boot the install helper and
  // names the phone differently. The bootloader's fastboot is the one the
  // installer needs, so the phone is sent there and read again.
  if ((await v('is-userspace')) === 'yes') {
    status('#st-phone', 'wait', 'Restarting into the bootloader');
    await fb.runCommand('reboot-bootloader');
    await waitForPhone(3 * 60 * 1000);
  }
  const phone = {
    product: await v('product'),
    unlocked: await isUnlocked(),
    slot: await v('current-slot'),
    serial: await v('serialno'),
  };
  const product = PRODUCT_ALIASES[phone.product] || phone.product;
  const match = Object.keys(PHONES).find((d) => PHONES[d].product === product);
  if (!match) {
    const names = Object.values(PHONES).map((p) => p.phone).join(' and the ');
    throw new Error(`This phone (${phone.product || 'unknown'}) isn’t one Wild OS installs on yet. Supported: the ${names}.`);
  }
  if (match !== state.device) choose(match, true);
  if (state.step > 3 && needsModelCheck() && !$('#model-ok').checked) {
    throw new Error('Go back to step 3 and confirm the phone is a OnePlus 6T.');
  }
  if (phone.slot !== 'a' && phone.slot !== 'b') throw new Error('The phone did not say which slot it runs from. Restart it into fastboot and connect again.');
  state.phone = phone;
  status('#st-phone', 'ok', `${phoneInfo().phone} in fastboot`);
  $('#dev-lock').textContent = phone.unlocked ? 'Unlocked' : 'Locked';
  $('#dev-slot').textContent = phone.slot;
  $('#devbox').hidden = false;
  return phone;
}

// fastboot.js reads max-download-size as hex, as AOSP's bootloaders send
// it; the 6T's sends decimal ("805306368", 768 MiB), which read as hex is
// far past the limit, and the phone refuses the first large chunk. Both
// forms are read here, capped so a chunk stays easy on the tab's memory.
const DOWNLOAD_CAP = 512 * 1024 * 1024;
async function downloadSize() {
  const v = ((await state.fb.getVariable('max-download-size')) || '').trim().toLowerCase();
  const n = v.startsWith('0x') ? parseInt(v, 16) : /^[0-9]+$/.test(v) ? parseInt(v, 10) : parseInt(v, 16);
  return Number.isFinite(n) && n > 0 ? Math.min(n, DOWNLOAD_CAP) : 256 * 1024 * 1024;
}

async function connect() {
  clearError('#connect-err');
  try {
    if (!state.fb) {
      state.fb = new FastbootDevice();
      state.fb._getDownloadSize = downloadSize;
    }
    await state.fb.connect();
    await readPhone();
    $('#connect').hidden = true;
    connected();
  } catch (err) {
    status('#st-phone', 'bad', 'Not connected');
    showError('#connect-err', err);
  }
}

// Continue only once the phone is connected and, for a 6T, its model is
// confirmed.
function connected() {
  if (!state.phone) return;
  const ok = !needsModelCheck() || $('#model-ok').checked;
  $('#connect-next').hidden = !ok;
  if (ok) {
    clearError('#connect-err');
    finish(3);
  } else {
    showError('#connect-err', 'This is a OnePlus 6T or a OnePlus 6, which the installer can’t tell apart. Tick the box above if it’s a 6T: the OnePlus 6 can’t run this release.');
  }
}

// The connected phone decides the rest: its words on the page, its release,
// its steps. The page cannot know it before Connect (the browser sees no
// phone until it is in fastboot and the person has picked it).
function choose(device, detected) {
  if (!PHONES[device]) return;
  const changed = state.device !== device;
  state.device = device;
  const info = phoneInfo();
  document.querySelectorAll('[data-only]').forEach((e) => { e.hidden = !e.dataset.only.split(' ').includes(device); });
  document.querySelectorAll('[data-fill]').forEach((e) => { e.textContent = info[e.dataset.fill] || ''; });
  $('#pkg').href = release() + (info.package || '');
  // The Pixel has no firmware check: step 5 is only a Continue.
  $('#fw').hidden = !info.firmwareCheck;
  $('#fw-log').hidden = !info.firmwareCheck;
  $('#fw-next').hidden = info.firmwareCheck;
  if (changed) {
    state.manifest = null;
    status('#st-release', 'wait', 'Not checked yet');
  }
  if (detected && changed && state.reached > 3) {
    const note = $('#connect-note');
    note.querySelector('span').textContent = `Connected phone is a ${info.phone}: the installer has switched to it.`;
    note.hidden = false;
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Waits for the phone to leave and come back in fastboot after a restart.
// fastboot.js reconnects once, on the USB connect event, but on Windows the
// first open of a device that has just re-enumerated is often refused; so
// the page keeps trying the paired phone (same serial) until it opens.
async function waitForPhone(ms) {
  const fb = state.fb;
  const serial = state.phone && state.phone.serial;
  const end = Date.now() + ms;
  // First it has to go: a phone still answering is not back yet.
  while (Date.now() < end) {
    const there = (await navigator.usb.getDevices()).some((d) => d === fb.device && d.opened);
    if (!there) break;
    try { await fb.getVariable('product'); } catch { break; }
    await sleep(1000);
  }
  while (Date.now() < end) {
    await sleep(1500);
    const devices = await navigator.usb.getDevices();
    const d = devices.find((x) => !serial || x.serialNumber === serial) || devices[0];
    if (!d) continue;
    try {
      if (fb.isConnected && fb.device === d) {
        await fb.getVariable('product');
        return;
      }
      fb.device = d;
      await fb._validateAndConnectDevice();
      await fb.getVariable('product');
      return;
    } catch {
      try { await d.close(); } catch { /* not open */ }
    }
  }
  throw new Error('timeout');
}

function row(container, label, value, cls) {
  const r = document.createElement('div');
  r.innerHTML = `<span>${label}</span><span class="st ${cls || ''}">${value}</span>`;
  container.appendChild(r);
  return r.lastElementChild;
}

const TICK = '<svg aria-hidden="true" width="14" height="14"><use href="#i-tick"/></svg>';

// Unlocking ---------------------------------------------------------------

function showUnlocked() {
  $('#unlock-ask').hidden = true;
  $('#unlock').hidden = true;
  const rows = $('#unlock-rows');
  rows.innerHTML = '';
  row(rows, 'Bootloader', TICK + 'Unlocked', 'ok');
  $('#unlock-next').hidden = false;
  finish(4);
}

async function unlock() {
  clearError('#unlock-err');
  const btn = $('#unlock');
  btn.disabled = true;
  const rows = $('#unlock-rows');
  rows.innerHTML = '';
  const st = row(rows, 'Confirm on the phone with the volume keys and Power', 'Waiting');
  try {
    // The command returns once the phone has its confirmation screen up; the
    // phone then wipes itself and restarts into its old system.
    try {
      await state.fb.runCommand('flashing unlock');
    } catch (err) {
      // A bootloader that is unlocked already refuses the command; the
      // phone is ready, so there is nothing to wait for.
      if (/already/i.test((err && err.message) || '') || (await isUnlocked())) {
        state.phone.unlocked = true;
        $('#dev-lock').textContent = 'Unlocked';
        showUnlocked();
        return;
      }
      throw err;
    }
    st.innerHTML = 'Waiting for the phone in fastboot';
    row(rows, `When the phone has started, turn it off and hold ${phoneInfo().key} and Power`, '');
    await waitForPhone(30 * 60 * 1000);
    const phone = await readPhone();
    if (!phone.unlocked) throw new Error('The bootloader is still locked. Was the unlock confirmed on the phone? Press Unlock again to retry.');
    showUnlocked();
  } catch (err) {
    showError('#unlock-err', err.message === 'timeout' ? 'The phone did not come back in fastboot. Put it in fastboot mode and connect again.' : err);
    btn.disabled = !$('#backed').checked;
  }
}

// The release -------------------------------------------------------------

// ECDSA signatures from openssl are DER; WebCrypto takes the raw r and s.
function derToRaw(der) {
  let i = 2;
  if (der[1] & 0x80) i += der[1] & 0x7f;
  const read = () => {
    if (der[i] !== 0x02) throw new Error('bad signature');
    const len = der[i + 1];
    let v = der.subarray(i + 2, i + 2 + len);
    i += 2 + len;
    while (v.length > 32 && v[0] === 0) v = v.subarray(1);
    const out = new Uint8Array(32);
    out.set(v, 32 - v.length);
    return out;
  };
  const r = read(), s = read();
  const raw = new Uint8Array(64);
  raw.set(r, 0);
  raw.set(s, 32);
  return raw;
}

async function loadManifest() {
  if (state.manifest) return state.manifest;
  if (!CONFIG.key) throw new Error('This page has no release key built in, so it cannot check a release.');
  const [body, sig] = await Promise.all([
    fetch(release() + 'manifest.json', { cache: 'no-store' }).then((r) => { if (!r.ok) throw new Error(`Could not fetch the release (${r.status}).`); return r.arrayBuffer(); }),
    fetch(release() + 'manifest.json.sig', { cache: 'no-store' }).then((r) => { if (!r.ok) throw new Error(`Could not fetch the release signature (${r.status}).`); return r.arrayBuffer(); }),
  ]);
  const spki = Uint8Array.from(atob(CONFIG.key), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('spki', spki, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
  const ok = await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, derToRaw(new Uint8Array(sig)), body);
  if (!ok) throw new Error('The release is not signed by Wild OS. Nothing was written.');
  const m = JSON.parse(new TextDecoder().decode(body));
  if (m.product !== phoneInfo().product || m.device !== state.device) throw new Error('This release is for a different phone.');
  state.manifest = m;
  status('#st-release', 'ok', `${m.version}, signed`);
  return m;
}

// Images are kept in the browser's private storage (OPFS): a 2 GB image
// never sits in memory, and a second attempt does not download it again.
async function cacheDir() {
  const root = await navigator.storage.getDirectory();
  return root.getDirectoryHandle('wildos-release', { create: true });
}

async function cached(dir, name, sha) {
  try {
    const mark = await (await (await dir.getFileHandle(name + '.sha256')).getFile()).text();
    if (mark !== sha) return null;
    return await (await dir.getFileHandle(name)).getFile();
  } catch {
    return null;
  }
}

async function fetchImage(name, info, onBytes) {
  const dir = await cacheDir();
  const have = await cached(dir, name, info.sha256);
  if (have && have.size === info.size) { onBytes(info.size); return have; }
  const handle = await dir.getFileHandle(name, { create: true });
  const out = await handle.createWritable();
  const hash = new Sha256();
  // A dropped connection on a slow or busy line is picked up where it
  // stopped (Range), rather than failing a 1 GB download near the end.
  let got = 0;
  let tries = 0;
  while (got < info.size) {
    try {
      const res = await fetch(release() + name, got ? { headers: { Range: `bytes=${got}-` } } : {});
      if (!res.ok || !res.body || (got && res.status !== 206)) throw new Error(`Could not download ${name} (${res.status}).`);
      const reader = res.body.getReader();
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        hash.update(value);
        await out.write(value);
        got += value.length;
        onBytes(value.length);
        tries = 0;
      }
      if (got < info.size) throw new Error('short read');
    } catch (err) {
      if (++tries > 8) {
        await out.close().catch(() => {});
        throw new Error(`The download of ${name} kept stopping. Check the connection and press Download again.`);
      }
      await sleep(Math.min(30000, 2000 * tries));
    }
  }
  await out.close();
  const sha = hash.hex();
  if (sha !== info.sha256) {
    await dir.removeEntry(name).catch(() => {});
    throw new Error(`${name} does not match the signed release. Nothing was written.`);
  }
  const mark = await (await dir.getFileHandle(name + '.sha256', { create: true })).createWritable();
  await mark.write(sha);
  await mark.close();
  return (await dir.getFileHandle(name)).getFile();
}

function bar(id, fraction, caption) {
  const b = $(id);
  b.hidden = false;
  b.firstElementChild.style.transform = `scaleX(${Math.max(0, Math.min(1, fraction))})`;
  if (caption !== undefined) $(id.replace('-bar', '-cap')).textContent = caption;
}

const MB = (n) => `${(n / 1048576).toFixed(0)} MB`;

// Firmware check ------------------------------------------------------------

function logLine(text, cls) {
  const log = $('#fw-log');
  const line = document.createElement('span');
  if (cls) line.className = cls;
  line.innerHTML = `<i>helper</i>  ${esc(text)}\n`;
  log.appendChild(line);
}

// The 6T's bootloader starts an image sent with fastboot boot only from a
// slot it would start anyway. A slot marked unbootable, or one that used
// up its tries without ever starting fully (a first start that kept
// restarting does both), fails with "Failed to load/authenticate boot
// image: Load Error", and the bootloader only falls back to the other slot
// when that one has started before, which on a phone mid-install it never
// has. set_active on the slot the phone already runs gives it its tries
// back and clears the mark without switching anything, and step 7 ends
// with set_active a regardless.
async function readySlot(fb, slot) {
  const v = async (name) => ((await fb.getVariable(name)) || '').toLowerCase();
  const stuck = (await v(`slot-unbootable:${slot}`)) === 'yes'
    || ((await v(`slot-successful:${slot}`)) !== 'yes' && (await v(`slot-retry-count:${slot}`)) === '0');
  await fb.runCommand(`set_active:${slot}`);
  return stuck;
}

async function firmware() {
  clearError('#fw-err');
  const btn = $('#fw');
  btn.disabled = true;
  $('#fw-log').innerHTML = '';
  try {
    const m = await loadManifest();
    const phone = await readPhone();
    if (!phone.unlocked) throw new Error('The bootloader is locked. Go back to step 4.');
    const name = `helper-${phone.slot}.img`;
    if (!m.images[name]) throw new Error('This release has no firmware helper.');
    const helper = await fetchImage(name, m.images[name], () => {});
    for (const s of FIRMWARE_STEPS(m.steps)) {
      if (s[0] === 'erase') {
        await state.fb.runCommand(`erase:${s[1]}`);
      } else if (s[0] === 'helper') {
        if (await readySlot(state.fb, phone.slot)) {
          logLine(`slot ${phone.slot} had stopped starting after earlier attempts, the bootloader may start it again`);
        }
        await state.fb.bootBlob(helper);
        logLine('started in memory, nothing installed');
        logLine(`copying slot ${phone.slot} firmware to the other slot, the phone shows its progress`);
        try {
          await waitForPhone(HELPER_TIMEOUT_MS);
        } catch {
          throw new Error('The helper stopped before it finished. Its message is on the phone’s screen. The slot your phone was running is untouched.');
        }
        await readPhone();
        logLine('the other slot matches, checked byte for byte', 'ok');
        logLine('back in fastboot');
      }
    }
    btn.hidden = true;
    $('#fw-next').hidden = false;
    finish(5);
  } catch (err) {
    logLine('stopped', 'bad');
    showError('#fw-err', err);
    btn.disabled = false;
  }
}

// Download ------------------------------------------------------------------

async function download() {
  clearError('#dl-err');
  const btn = $('#dl');
  btn.disabled = true;
  const rows = $('#dl-rows');
  rows.innerHTML = '';
  try {
    const m = await loadManifest();
    row(rows, '<code>manifest</code>', TICK + 'Signature valid', 'ok');
    const names = Object.keys(m.images).filter((n) => !n.startsWith('helper-'));
    const total = names.reduce((a, n) => a + m.images[n].size, 0);
    let got = 0;
    for (const n of names) {
      const st = row(rows, `<code>${esc(n)}</code>`, 'Downloading');
      await fetchImage(n, m.images[n], (b) => {
        got += b;
        bar('#dl-bar', got / total, `${MB(got)} of ${MB(total)}`);
      });
      st.className = 'st ok';
      st.innerHTML = TICK + 'Checked';
    }
    bar('#dl-bar', 1, `${MB(total)}, every image checked`);
    btn.hidden = true;
    $('#dl-next').hidden = false;
    finish(6);
  } catch (err) {
    showError('#dl-err', err);
    btn.disabled = false;
  }
}

// Install -------------------------------------------------------------------

function describe(s) {
  if (s[0] === 'flash' && s[1] === 'userdata') return 'Wild OS, into the data partition';
  if (s[0] === 'flash') {
    const [part, slot] = s[1].split(/_(?=[ab]$)/);
    const what = s[2].startsWith('u-boot') ? 'Start-up loader'
      : part === 'vbmeta' ? 'Verification settings'
      : part === 'boot' ? 'Boot' : part === 'system' ? 'System' : part;
    return slot ? `${what}, slot ${slot}` : what;
  }
  if (s[0] === 'erase' && s[1] === 'userdata') return 'Old user data';
  if (s[0] === 'erase') return `Erase ${s[1]}`;
  if (s[0] === 'set_active') return `Start from slot ${s[1]}`;
  return s.join(' ');
}

async function install() {
  clearError('#in-err');
  const btn = $('#install');
  btn.disabled = true;
  const rows = $('#in-rows');
  rows.innerHTML = '';
  try {
    const m = await loadManifest();
    const phone = await readPhone();
    if (!phone.unlocked) throw new Error('The bootloader is locked. Go back to step 4.');
    const dir = await cacheDir();
    const steps = INSTALL_STEPS(m.steps);
    const files = {};
    for (const s of steps) {
      if (s[0] === 'flash' && !files[s[2]]) {
        files[s[2]] = await cached(dir, s[2], m.images[s[2]].sha256);
        if (!files[s[2]]) throw new Error(`${s[2]} is not downloaded yet. Go back to step 6.`);
      }
    }
    const weight = (s) => (s[0] === 'flash' ? m.images[s[2]].size : 1);
    const total = steps.reduce((a, s) => a + weight(s), 0);
    let done = 0;
    for (const s of steps) {
      const st = row(rows, esc(describe(s)), 'Writing');
      if (s[0] === 'flash') {
        await state.fb.flashBlob(s[1], files[s[2]], (p) => bar('#in-bar', (done + p * weight(s)) / total, describe(s)));
        st.innerHTML = TICK + 'Written';
      } else if (s[0] === 'erase') {
        await state.fb.runCommand(`erase:${s[1]}`);
        st.innerHTML = TICK + 'Erased';
      } else if (s[0] === 'set_active') {
        await state.fb.runCommand(`set_active:${s[1]}`);
        st.innerHTML = TICK + 'Done';
      } else {
        throw new Error(`This release has a step this page does not know: ${s.join(' ')}`);
      }
      st.className = 'st ok';
      done += weight(s);
      bar('#in-bar', done / total);
    }
    bar('#in-bar', 1, 'Wild OS is written');
    btn.hidden = true;
    $('#in-next').hidden = false;
    finish(7);
  } catch (err) {
    showError('#in-err', err);
    btn.disabled = false;
  }
}

async function start() {
  clearError('#start-err');
  try {
    await state.fb.runCommand('reboot');
  } catch (err) {
    // The phone may drop the connection as it restarts; that is success.
    if (!/disconnected|transferIn|NetworkError/i.test(err.message || '')) { showError('#start-err', err); return; }
  }
  $('#all-done').hidden = false;
  $('#start').hidden = true;
  $('#start-back').hidden = true;
  $('#explore').hidden = false;
  $('#again').hidden = false;
  status('#st-phone', 'ok', 'Starting Wild OS');
  finish(8);
}

function init() {
  const usb = 'usb' in navigator;
  status('#st-browser', usb ? 'ok' : 'bad', usb ? 'USB access available' : 'No USB access');
  $('#no-usb').hidden = usb;
  if (!usb) $('#connect').disabled = true;
  document.querySelectorAll('[data-next]').forEach((b) => b.addEventListener('click', () => { finish(state.step); go(state.step + 1); }));
  document.querySelectorAll('[data-back]').forEach((b) => b.addEventListener('click', () => go(state.step - 1)));
  $('#connect').addEventListener('click', connect);
  $('#model-ok').addEventListener('change', connected);
  // Until a phone is connected: no phone's steps, and both phones' notes
  // below the installer.
  document.querySelectorAll('#installer [data-only]').forEach((e) => { e.hidden = true; });
  $('#backed').addEventListener('change', (e) => { $('#unlock').disabled = !e.target.checked; });
  $('#unlock').addEventListener('click', unlock);
  $('#fw').addEventListener('click', firmware);
  $('#dl').addEventListener('click', download);
  $('#install').addEventListener('click', install);
  $('#start').addEventListener('click', start);
  $('#again').addEventListener('click', () => location.reload());
  go(1);
}

init();
