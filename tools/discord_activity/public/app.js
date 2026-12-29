// The page Discord opens: says hello to the Discord client, follows the character on view and
// draws them, and starts or stops playing them (play.js).
import { Painter, unpack } from './paint.js';
import { connect, covered, hear, isPlaying, join, mayLeave, offeredPresses, openSetup, quiet, setBrowserVoice, setLauncherVoice, start, stop } from './play.js';
import { BrowserVoiceClient } from './voice.js';

let plannersMod = null;
async function loadPlanners() {
  if (plannersMod !== null) return plannersMod || null;
  try { plannersMod = await import('./planners.js'); } catch { plannersMod = false; }
  return plannersMod || null;
}
import { spare } from './keys.js';
import { startVerify } from './verify.js';
import { asDump, Scene, TILE, TILES, VIEW } from './scene.js';

const applicationId = document.querySelector('script[data-application]').dataset.application;
const LINES = 4; // requests kept open, so that frames keep coming however long one travels
const $ = id => document.getElementById(id), canvas = $('view'), note = $('note'), slot = $('slot'), gameSelect = $('game'), gamePicker = $('game-picker'), slotPicker = $('slot-picker');
const signin = $('signin'), signinSaid = $('signin-said'), signinLink = $('signin-link');
const sleep = ms => new Promise(r => setTimeout(r, ms));

// The handshake of Discord's Embedded App SDK, the only part of it needed here: without it
// Discord keeps its loading screen up.
const params = new URLSearchParams(location.search), frame = params.get('frame_id'), inDiscord = Boolean(frame && window.parent !== window);
if (inDiscord) {
  discord([0, { v: 1, encoding: 'json', client_id: applicationId, frame_id: frame, ...(params.get('platform') === 'desktop' ? { sdk_version: '2.5.0' } : {}) }]);
}
for (const link of document.querySelectorAll('nav a')) link.href += location.search; // the hotel's page needs them too
function discord(message) { (window.parent.opener ?? window.parent).postMessage(message, document.referrer || '*'); }
const voiceMixSent = new Map();
/** Syncs per-user voice volume/mute via Discord Embedded App SDK SET_USER_VOICE_SETTINGS when running inside Discord. */
function syncDiscordVoiceMix(voiceMix) {
  if (!inDiscord || !voiceMix || typeof voiceMix !== 'object') return;
  const entries = Array.isArray(voiceMix)
    ? voiceMix.map(row => [row?.user_id, row])
    : Object.entries(voiceMix);
  for (const [uid, raw] of entries) {
    if (typeof uid !== 'string' || !/^[1-9]\d{16,19}$/.test(uid)) continue;
    const rawVol = typeof raw === 'number' ? raw : raw?.volume;
    const volume = Number.isFinite(Number(rawVol)) ? Math.max(0, Math.min(200, Math.round(Number(rawVol)))) : 100;
    const mute = typeof raw === 'object' && raw !== null ? Boolean(raw.mute) : volume === 0;
    const sig = `${volume}:${mute ? 1 : 0}`;
    if (voiceMixSent.get(uid) === sig) continue;
    voiceMixSent.set(uid, sig);
    discord([1, { cmd: 'SET_USER_VOICE_SETTINGS', args: { user_id: uid, volume, mute }, nonce: crypto.randomUUID() }]);
  }
}

/** Opens a web page in the player's browser. Only Discord may leave this page. */
function browse(url) {
  if (inDiscord) discord([1, { cmd: 'OPEN_EXTERNAL_LINK', args: { url }, nonce: crypto.randomUUID() }]);
  else window.open(url, '_blank', 'noopener');
}

const AUTH_SAID = {
  failed: "Discord sign-in didn't finish. Try again.",
  cancelled: 'Discord sign-in was cancelled.',
  not_invited: "This app isn't open here yet.",
};
/** Shows the browser sign-in prompt instead of the Discord Activity message. */
function promptSignIn(message, login = '/auth/login') {
  voiceClient.disconnect();
  if (inDiscord || !signin) return say(message);
  const reason = params.get('auth');
  if (reason && AUTH_SAID[reason]) message = AUTH_SAID[reason];
  signinSaid.textContent = message || 'Sign in with your Discord account to use this page in a browser.';
  signinLink.href = `${login}?next=${encodeURIComponent(location.pathname)}`;
  signin.hidden = false;
  say('');
}
addEventListener('civ13-signin', event => {
  if (!inDiscord && event.detail?.login) promptSignIn(event.detail.message, event.detail.login);
});

// --- Drawing -----------------------------------------------------------------------------

const coarse = matchMedia('(pointer: coarse)');
const scene = new Scene(name => (coarse.matches || covered(name)) && spare(name, offeredPresses()));
const fovCache = new Map(); // url -> decoded sprite
let fovKey = '';
let painter = null, drawer = null, news = [], changed = false, still = false; // still: nothing moved when it was last drawn
try { painter = new Painter(canvas); painter.onRestored = () => { for (const sprite of scene.pictures()) painter.add(sprite); changed = true; }; }
catch {
  // No graphics chip to draw with: a worker draws each picture whole.
  drawer = new Worker('/draw.js', { type: 'module' });
  drawer.onmessage = ({ data }) => { drawer.busy = false; paste(data); };
  drawer.onerror = () => say('The picture could not be drawn on this device.');
}

function paste({ width, height, rgba, region: [x1, , , y2], center: [cx, cy] }) {
  if (canvas.width !== scene.width) Object.assign(canvas, { width: scene.width, height: VIEW });
  const g = canvas.getContext('2d'), half = (TILES - 1) / 2, across = (scene.cols - 1) / 2;
  // Near the edge of the world the picture is cut short: keep the character in the middle.
  g.fillStyle = '#000';
  g.fillRect(0, 0, scene.width, VIEW);
  g.putImageData(new ImageData(new Uint8ClampedArray(rgba.buffer), width, height), (x1 - (cx - across)) * TILE, (cy + half - y2) * TILE);
}

/** Drawings and frames of the last second, for the tests. */
const count = { drawn: 0, told: 0, ms: 0 };
setInterval(() => { Object.assign(canvas.dataset, { drawn: count.drawn, told: count.told, ms: (count.ms / (count.drawn || 1)).toFixed(1) }); count.drawn = count.told = count.ms = 0; }, 1000);

/** How finely the view is drawn: a whole number of canvas pixels to each of the game's, so that none
 * is wider than another. A device that can't keep up gets fewer. */
let finest = 3, late = 0, last = 0;
function fineness(now) {
  const want = Math.max(1, Math.min(finest, Math.ceil(canvas.clientWidth * devicePixelRatio / scene.width - 0.05)));
  late = now - last < 200 ? Math.max(0, late + (now - last > 34 ? 1 : -1)) : late;
  last = now;
  if (late > 20 && want > 1) { finest = want - 1; late = 0; }
  return Math.min(want, finest);
}

function draw(now) {
  requestAnimationFrame(draw);
  if (!scene.center || $('live').hidden || !canvas.clientWidth) return; // the story alone shows no picture
  if (drawer) {
    if (!changed || drawer.busy) return;
    drawer.busy = true;
    drawer.postMessage({ news, dump: asDump(scene, now) });
    news = [];
  } else {
    // Once more after the last movement, so that whoever arrived stands still there.
    const moves = scene.moving(now);
    if (!changed && !moves && still) return;
    still = !moves;
    const began = performance.now();
    painter.paint(scene, now, fineness(now));
    count.ms += performance.now() - began;
  }
  changed = false;
  count.drawn++;
}
requestAnimationFrame(draw);
new ResizeObserver(() => { changed = true; }).observe(canvas);

async function loadFovSprite(url) {
  const res = await fetch(url);
  if (!res.ok) return null;
  const blob = await res.blob();
  const bitmap = await createImageBitmap(blob);
  const w = bitmap.width, h = bitmap.height;
  const off = typeof OffscreenCanvas === 'function' ? new OffscreenCanvas(w, h) : Object.assign(document.createElement('canvas'), { width: w, height: h });
  const g = off.getContext('2d', { willReadFrequently: true });
  g.drawImage(bitmap, 0, 0);
  bitmap.close?.();
  return { width: w, height: h, dirs: { 2: [0] }, delays: [100], loop: 0, since: 0, pixels: [new Uint8Array(g.getImageData(0, 0, w, h).data.buffer)] };
}

function applyFov(body) {
  if (!('fov' in body)) {
    if (body.reset && scene.fovSprite) painter?.add(scene.fovSprite);
    return;
  }
  const spec = body.fov;
  if (!spec || !spec.icon || !spec.mode) {
    fovKey = '';
    scene.fov = null;
    scene.fovSprite = null;
    scene.draws = null;
    return;
  }
  const scope = body.game ? `${body.game}/${body.land}` : body.land;
  const url = `/sprite/${scope}?source=${encodeURIComponent(spec.icon)}&state=${encodeURIComponent(spec.mode)}&dir=${spec.dir || 2}`;
  fovKey = url;
  scene.fov = spec;
  const cached = fovCache.get(url);
  if (cached) {
    if (body.reset || !cached.spots) painter?.add(cached);
    scene.fovSprite = cached;
    scene.draws = null;
    return;
  }
  scene.fovSprite = null;
  scene.draws = null;
  loadFovSprite(url).then(sprite => {
    if (!sprite) return;
    fovCache.set(url, sprite);
    if (fovKey !== url) return;
    painter?.add(sprite);
    scene.fovSprite = sprite;
    scene.draws = null;
    changed = true;
  }).catch(() => {});
}

function take(body) {
  autoHubOnAbsent = false;
  if (body.reset) painter?.clear();
  const maskSetSprites = body.mask_sets ? Object.values(body.mask_sets).flat() : [];
  for (const sprite of [...body.sprites, ...(body.masks ?? []), ...maskSetSprites, ...(body.bricks ?? [])]) { unpack(sprite); painter?.add(sprite); }
  if (drawer) news.push({ reset: body.reset, sprites: body.sprites, appearances: body.appearances });
  scene.apply(body, performance.now());
  if (chosen === null && tilted !== Boolean(scene.bricks)) button.setAttribute('aria-pressed', tilted = Boolean(scene.bricks));
  canvas.style.setProperty('--cols', scene.cols);
  $('live').style.setProperty('--shape', scene.cols);
  applyFov(body);
  changed = true;
  count.told++;
  canvas.dataset.frame = body.number;
  $('who').textContent = body.name;
  hear(body);
  if (body.play?.voice_mix) syncDiscordVoiceMix(body.play.voice_mix);
  $('play').hidden = Boolean(body.playing || body.in_game);
  $('stop').hidden = !body.playing || Boolean(body.lobby);
  if (body.lobby) updateBirthJobs(body.jobs, body.job);
  birth(Boolean(body.lobby));
  if (!body.lobby) made = true;
  say('');
}

function say(text) {
  if (note.firstChild?.textContent !== text) note.textContent = text;
  canvas.classList.toggle('stale', text !== '');
}

// --- Modes & following -----------------------------------------------------------------------

async function ask(url, options) {
  const response = await fetch(url, options), body = await response.json().catch(() => ({}));
  if (response.status === 401 && body.login && !inDiscord) promptSignIn(body.message, body.login);
  return { status: response.status, body };
}
const post = (url, body) => ask(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });

let run = 0, view = null, modes = [], games = [], activeGame = null, activeFilter = 'all', byondClient = null;
let autoHubOnAbsent = false, hubBannerState = null, currentTab = 'live', currentLand = null;
const launcherWebView = typeof window !== 'undefined' ? window.chrome?.webview ?? null : null;
let lastBridgeStateJson = '';

function notifyLauncher(payload) {
  if (!launcherWebView || typeof launcherWebView.postMessage !== 'function') return;
  try { launcherWebView.postMessage(payload); } catch { /* host closed */ }
}

function parseByondVoiceUrl(raw) {
  if (typeof raw !== 'string' || !/^byond:\/\/[^/\s]+:\d+$/i.test(raw)) return null;
  try {
    const u = new URL(raw);
    const port = Number(u.port);
    if (!u.hostname || !Number.isInteger(port) || port < 1 || port > 65535) return null;
    return { host: u.hostname.toLowerCase(), port };
  } catch { return null; }
}

function reportLauncherState(force = false) {
  if (!launcherWebView) return;
  const payload = {
    type: 'state',
    tab: currentTab,
    gameId: activeGame?.id ?? null,
    gameName: activeGame?.name ?? null,
    land: currentLand ?? null,
    playing: Boolean(isPlaying()),
    joinUrl: activeGame?.join_url ?? null,
  };
  const encoded = JSON.stringify(payload);
  if (!force && encoded === lastBridgeStateJson) return;
  lastBridgeStateJson = encoded;
  notifyLauncher(payload);
}

if (launcherWebView && typeof launcherWebView.addEventListener === 'function') {
  launcherWebView.addEventListener('message', async event => {
    const data = event?.data;
    if (!data || typeof data !== 'object') return;
    if (data.type === 'launcher_hello') {
      if (!data.voice) setLauncherVoice(false);
      reportLauncherState(true);
    } else if (data.type === 'voice_attach') {
      if (!view || !isPlaying() || typeof data.key !== 'string' || data.age !== 1) {
        setLauncherVoice(false);
        notifyLauncher({ type: 'voice_state', attached: false, error: 'Not currently playing.' });
        return;
      }
      try {
        const { status, body } = await post('/api/play', { view, op: 'voice_attach', key: data.key, age: 1 });
        if (status !== 200 || body.error) {
          setLauncherVoice(false);
          notifyLauncher({ type: 'voice_state', attached: false, error: body.message || body.error || 'Voice attach failed.' });
          return;
        }
        const endpoint = parseByondVoiceUrl(body.voice_url || activeGame?.join_url || '');
        if (!endpoint) {
          setLauncherVoice(false);
          notifyLauncher({ type: 'voice_state', attached: false, error: 'No public BYOND voice endpoint configured for this mode.' });
          return;
        }
        setLauncherVoice(true);
        notifyLauncher({ type: 'voice_state', attached: true, host: endpoint.host, port: endpoint.port });
      } catch {
        setLauncherVoice(false);
        notifyLauncher({ type: 'voice_state', attached: false, error: 'Voice attach request failed.' });
      }
    } else if (data.type === 'voice_detach') {
      setLauncherVoice(false);
      if (view) { try { await post('/api/play', { view, op: 'voice_detach' }); } catch { /* ignore */ } }
      notifyLauncher({ type: 'voice_state', attached: false });
    }
  });
}
const browserVoiceWrap = $('browser-voice');
const voiceConnectBtn = $('voice-connect'), voiceMuteBtn = $('voice-mute'), voiceDeafenBtn = $('voice-deafen');
const voiceLoud = $('voice-loud'), voiceVolume = $('voice-volume'), voiceStatusEl = $('voice-status');
const voiceAgeDialog = $('voice-age'), voiceAgeOk = $('voice-age-ok'), voiceAgeCancel = $('voice-age-cancel');
const VOICE_AGE_KEY = 'civ13-voice-age-confirmed';
let voiceConfig = null;
const voiceClient = new BrowserVoiceClient({
  onChange(st) {
    setBrowserVoice(st.connected, ch => voiceClient.setPtt(ch));
    if (voiceConnectBtn) {
      voiceConnectBtn.setAttribute('aria-pressed', String(st.connected));
      voiceConnectBtn.textContent = st.connected ? 'Leave voice' : (st.state === 'connecting' || st.state === 'waiting_token' ? 'Connecting...' : 'Voice');
    }
    if (voiceMuteBtn) {
      voiceMuteBtn.hidden = !st.connected;
      voiceMuteBtn.setAttribute('aria-pressed', String(st.muted));
      voiceMuteBtn.textContent = st.muted ? 'Unmute' : 'Mute';
    }
    if (voiceDeafenBtn) {
      voiceDeafenBtn.hidden = !st.connected;
      voiceDeafenBtn.setAttribute('aria-pressed', String(st.deafened));
      voiceDeafenBtn.textContent = st.deafened ? 'Undeafen' : 'Deafen';
    }
    if (voiceLoud) voiceLoud.hidden = !st.connected;
    if (voiceVolume) voiceVolume.value = String(st.volume);
    if (voiceStatusEl) voiceStatusEl.textContent = st.connected ? '' : (st.message || '');
  },
});
function updateBrowserVoiceVisibility() {
  if (!browserVoiceWrap) return;
  const available = Boolean(voiceConfig?.voice_enabled && !inDiscord && !launcherWebView && isPlaying() && view);
  browserVoiceWrap.hidden = !available;
  if (!available && (voiceClient.connected || voiceClient.state === 'connecting' || voiceClient.state === 'waiting_token')) {
    voiceClient.disconnect();
  }
}
async function loadVoiceConfig() {
  if (inDiscord || launcherWebView) return;
  try {
    const res = await ask('/api/voice/config');
    if (res.status === 200 && res.body?.voice_enabled) {
      voiceConfig = res.body;
      updateBrowserVoiceVisibility();
    }
  } catch { /* voice disabled or unavailable */ }
}
async function confirmVoiceAge() {
  try { if (sessionStorage.getItem(VOICE_AGE_KEY) === '1') return true; } catch { /* ignore */ }
  if (!voiceAgeDialog) return false;
  return new Promise(resolve => {
    const finish = ok => {
      voiceAgeDialog.close();
      if (ok) { try { sessionStorage.setItem(VOICE_AGE_KEY, '1'); } catch { /* ignore */ } }
      resolve(ok);
    };
    voiceAgeOk.onclick = () => finish(true);
    voiceAgeCancel.onclick = () => finish(false);
    voiceAgeDialog.oncancel = e => { e.preventDefault(); finish(false); };
    voiceAgeDialog.showModal();
  });
}
if (voiceConnectBtn) {
  voiceConnectBtn.onclick = async () => {
    if (voiceClient.connected || voiceClient.state === 'connecting' || voiceClient.state === 'waiting_token') {
      voiceClient.disconnect();
      return;
    }
    if (!view || !isPlaying() || !voiceConfig?.voice_enabled) return;
    const confirmed = await confirmVoiceAge();
    if (!confirmed) return;
    await voiceClient.connect({ view, wsPath: voiceConfig.ws_path || '/api/voice', age: 1 });
  };
}
if (voiceMuteBtn) voiceMuteBtn.onclick = () => voiceClient.setMuted(!voiceClient.muted);
if (voiceDeafenBtn) voiceDeafenBtn.onclick = () => voiceClient.setDeafened(!voiceClient.deafened);
if (voiceVolume) voiceVolume.oninput = () => voiceClient.setVolume(Number(voiceVolume.value));

const birthJobWrap = $('birth-job-wrap'), birthJob = $('birth-job');
const tabHub = $('tab-hub'), tabLive = $('tab-live'), tabPlan = $('tab-plan');
const hubNotice = $('hub-notice'), hubFilters = $('hub-filters'), hubGrid = $('hub-grid'), hubRefresh = $('hub-refresh'), hubByondDownload = $('hub-byond-download');
if (hubByondDownload) {
  hubByondDownload.addEventListener('click', event => {
    if (!inDiscord || !hubByondDownload.href) return;
    event.preventDefault();
    browse(hubByondDownload.href);
  });
}

function updateBirthJobs(jobs, selectedJob) {
  if (!birthJobWrap || !birthJob) return;
  if (!Array.isArray(jobs) || jobs.length <= 1) {
    birthJobWrap.hidden = true;
    birthJob.replaceChildren();
    return;
  }
  const previous = selectedJob || birthJob.value;
  birthJob.replaceChildren(...jobs.map(name => Object.assign(document.createElement('option'), { value: name, textContent: name })));
  birthJob.value = jobs.includes(previous) ? previous : jobs[0];
  birthJobWrap.hidden = false;
}

function withQuery(href, extra = {}) {
  const merged = new URLSearchParams(location.search);
  for (const [k, v] of Object.entries(extra)) {
    if (v === null || v === undefined) merged.delete(k);
    else merged.set(k, String(v));
  }
  const qs = merged.toString();
  return qs ? `${href}?${qs}` : href;
}

function applyGameFeatures(game) {
  const hasPlanners = Boolean(game?.planners);
  tabPlan.hidden = !hasPlanners;
  if (tabLive) tabLive.textContent = game?.name || 'Live';
  if (!hasPlanners && !$('plan').hidden) show('live');
  const slots = Array.isArray(game?.slots) ? game.slots : [1, 2, 3, 4];
  const current = slot.value;
  slot.replaceChildren(
    Object.assign(document.createElement('option'), { value: '', textContent: 'My character' }),
    ...slots.map(n => Object.assign(document.createElement('option'), { value: String(n), textContent: `Slot ${n}` })),
  );
  slot.value = slots.includes(Number(current)) ? current : '';
  if (slotPicker) slotPicker.hidden = slots.length === 0;
  if (gameSelect && game) gameSelect.value = game.id;
  reportLauncherState();
}

function populateModePicker() {
  if (!gameSelect || !gamePicker) return;
  const pickable = modes.filter(m => m.kind !== 'external');
  gameSelect.replaceChildren(...pickable.map(m => Object.assign(document.createElement('option'), {
    value: m.id,
    textContent: m.kind === 'page' ? `${m.name} (page)` : m.name,
  })));
  if (activeGame) gameSelect.value = activeGame.id;
  gamePicker.hidden = pickable.length <= 1;
}

async function loadModes({ preserveSelection = true } = {}) {
  try {
    let loaded = null;
    const res = await ask('/api/modes');
    if (res.status === 401 || res.status === 403) {
      if (res.status !== 401 || inDiscord || !res.body.login) say(res.body.message ?? "This app isn't open here yet.");
      return false;
    }
    if (res.status === 200 && Array.isArray(res.body.modes) && res.body.modes.length) {
      loaded = res.body.modes;
      byondClient = res.body.byond_client ?? null;
    } else {
      const legacy = await ask('/api/games');
      if (legacy.status === 401 || legacy.status === 403) {
        if (legacy.status !== 401 || inDiscord || !legacy.body.login) say(legacy.body.message ?? "This app isn't open here yet.");
        return false;
      }
      if (legacy.status === 200 && Array.isArray(legacy.body.games) && legacy.body.games.length) {
        loaded = legacy.body.games.map((g, i) => ({
          ...g, description: '', category: '', kind: 'live', href: null, join_url: null,
          status: 'unknown', worlds: 0, awake_worlds: 0, players: null, primary: i === 0,
        }));
      }
    }
    if (!loaded) return true;
    modes = loaded;
    games = modes.filter(m => m.kind === 'live');
    if (tabHub) tabHub.hidden = modes.length <= 1 && params.get('view') !== 'hub';
    const wanted = preserveSelection ? activeGame?.id : null;
    activeGame = games.find(g => g.id === wanted) ?? games[0] ?? null;
    populateModePicker();
    applyGameFeatures(activeGame);
    renderHub();
    loadVoiceConfig();
    return true;
  } catch {
    return true;
  }
}

function el(tag, props = {}, children = []) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null) continue;
    if (k === 'className') node.className = v;
    else if (k === 'textContent') node.textContent = v;
    else if (k.startsWith('on') && typeof v === 'function') node.addEventListener(k.slice(2).toLowerCase(), v);
    else node.setAttribute(k, String(v));
  }
  for (const child of children) {
    if (child !== null && child !== undefined && child !== false) node.append(child);
  }
  return node;
}

function statusLabel(mode) {
  if (mode.status === 'awake') {
    if (Number.isInteger(mode.players)) return `Awake \u00b7 ${mode.players} ${mode.players === 1 ? 'player' : 'players'}`;
    return 'Awake';
  }
  if (mode.status === 'asleep') return 'Sleeping';
  if (mode.status === 'offline') return 'Offline';
  return mode.kind === 'external' ? 'Desktop BYOND' : 'Ready';
}

function sortModes(list) {
  const rank = m => (m.primary ? 0 : m.kind !== 'external' && m.status === 'awake' ? 1 : m.kind !== 'external' ? 2 : 3);
  return [...list].sort((a, b) => rank(a) - rank(b));
}

function renderHubNotice() {
  if (!hubNotice) return;
  const playingNow = isPlaying() && activeGame;
  if (!hubBannerState && !playingNow) {
    hubNotice.hidden = true;
    hubNotice.replaceChildren();
    return;
  }
  const text = playingNow
    ? `You are playing ${$('who').textContent || 'a character'} in ${activeGame.name}.`
    : hubBannerState.text;
  const actions = [];
  if (playingNow) {
    actions.push(el('button', { type: 'button', textContent: `Return to ${$('who').textContent || activeGame.name}`, onClick: () => show('live') }));
  } else if (hubBannerState?.canStart && hubBannerState.gameId) {
    actions.push(el('button', { type: 'button', textContent: 'Start a new character', onClick: () => enterMode(hubBannerState.gameId, { fresh: true }) }));
  }
  if (hubBannerState && !playingNow) {
    actions.push(el('button', { type: 'button', className: 'plain', textContent: 'Dismiss', onClick: () => { hubBannerState = null; renderHubNotice(); } }));
  }
  hubNotice.replaceChildren(
    el('p', { className: 'hub-banner-text', textContent: text }),
    el('div', { className: 'hub-banner-actions' }, actions),
  );
  hubNotice.hidden = false;
}

function renderHubFilters() {
  if (!hubFilters) return;
  const categories = [...new Set(modes.map(m => m.category).filter(Boolean))];
  const hasBrowser = modes.some(m => m.kind !== 'external');
  const hasExternal = modes.some(m => m.kind === 'external');
  if (categories.length <= 1 && !(hasBrowser && hasExternal)) {
    hubFilters.hidden = true;
    hubFilters.replaceChildren();
    return;
  }
  const items = [{ key: 'all', label: 'All' }];
  if (hasBrowser && hasExternal) items.push({ key: 'browser', label: 'In browser' });
  for (const cat of categories) items.push({ key: `cat:${cat}`, label: cat });
  if (!items.some(i => i.key === activeFilter)) activeFilter = 'all';
  hubFilters.replaceChildren(...items.map(item => el('button', {
    type: 'button',
    className: 'hub-filter',
    'aria-pressed': String(activeFilter === item.key),
    textContent: item.label,
    onClick: () => { activeFilter = item.key; renderHub(); },
  })));
  hubFilters.hidden = false;
}

function modeMatchesFilter(mode) {
  if (activeFilter === 'all') return true;
  if (activeFilter === 'browser') return mode.kind !== 'external';
  if (activeFilter.startsWith('cat:')) return mode.category === activeFilter.slice(4);
  return true;
}

async function copyAddress(value, statusEl, buttonEl) {
  let ok = false;
  try {
    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      await navigator.clipboard.writeText(value);
      ok = true;
    }
  } catch { /* fall through to textarea fallback */ }
  if (!ok) {
    try {
      const ta = document.createElement('textarea');
      ta.value = value;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.opacity = '0';
      ta.style.left = '-9999px';
      document.body.append(ta);
      ta.select();
      ok = document.execCommand('copy');
      ta.remove();
    } catch { ok = false; }
  }
  if (ok) {
    statusEl.textContent = 'Copied';
    if (buttonEl) {
      buttonEl.textContent = 'Copied';
      setTimeout(() => { if (buttonEl.textContent === 'Copied') buttonEl.textContent = 'Copy address'; }, 2400);
    }
    setTimeout(() => { if (statusEl.textContent === 'Copied') statusEl.textContent = ''; }, 2400);
  } else {
    statusEl.textContent = 'Select address to copy';
  }
}

function renderByondDownload() {
  if (!hubByondDownload) return;
  const url = byondClient?.url;
  if (typeof url !== 'string' || !/^https:\/\//i.test(url)) {
    hubByondDownload.hidden = true;
    hubByondDownload.removeAttribute('href');
    return;
  }
  const version = typeof byondClient?.version === 'string' && byondClient.version ? ` ${byondClient.version}` : '';
  hubByondDownload.href = url;
  hubByondDownload.textContent = `Download BYOND${version}`;
  hubByondDownload.title = `Download the pinned BYOND${version} client from byond.com`;
  hubByondDownload.hidden = false;
}

function buildByondButton(mode, { primary = false } = {}) {
  return el('a', {
    className: primary ? 'btn-link' : 'btn-link plain',
    href: mode.join_url,
    textContent: 'Play (BYOND)',
    title: `Launch ${mode.name} in BYOND DreamSeeker`,
  });
}

function buildModeCard(mode) {
  const tags = [];
  if (mode.kind === 'live' || mode.kind === 'page') tags.push('Browser & Discord');
  if (mode.kind === 'external') tags.push('Desktop BYOND');
  if (mode.planners) tags.push('Planners');
  if (mode.kind === 'live' && mode.slots?.length) tags.push(`${mode.slots.length} character slots`);
  if (mode.kind === 'live' && mode.worlds > 1) tags.push(`${mode.awake_worlds}/${mode.worlds} worlds awake`);

  const actions = [];
  if (mode.kind === 'live') {
    const label = activeGame?.id === mode.id && isPlaying() ? 'Return' : 'Play';
    actions.push(el('button', { type: 'button', textContent: label, onClick: () => enterMode(mode.id) }));
    if (mode.join_url) {
      actions.push(buildByondButton(mode));
    }
    if (mode.slots?.length > 0 || mode.primary) {
      actions.push(el('button', { type: 'button', className: 'plain', textContent: 'New character', onClick: () => enterMode(mode.id, { fresh: true }) }));
    }
    if (mode.planners) {
      actions.push(el('button', { type: 'button', className: 'plain', textContent: 'Planners', onClick: () => enterMode(mode.id, { tab: 'plan' }) }));
    }
  } else if (mode.kind === 'page') {
    actions.push(el('a', {
      className: 'btn-link',
      href: withQuery(mode.href, { view: null, mode: null, game: null }),
      textContent: 'Play',
      'aria-label': `Play ${mode.name}`,
    }));
    if (mode.join_url) {
      actions.push(buildByondButton(mode));
    }
  } else {
    if (mode.join_url) {
      const status = el('span', { className: 'mode-copy-status', role: 'status', 'aria-live': 'polite' });
      const copyBtn = el('button', { type: 'button', className: 'plain', textContent: 'Copy address' });
      copyBtn.addEventListener('click', () => copyAddress(mode.join_url, status, copyBtn));
      actions.push(buildByondButton(mode, { primary: true }));
      actions.push(copyBtn);
      actions.push(status);
    }
  }

  return el('article', { className: `mode-card${mode.primary ? ' is-primary' : ''}` }, [
    el('div', { className: 'mode-card-top' }, [
      el('span', { className: 'mode-category', textContent: mode.category || (mode.kind === 'external' ? 'Desktop' : mode.kind === 'page' ? 'Lounge' : 'World') }),
      el('span', { className: `mode-status is-${mode.status || 'unknown'}`, textContent: statusLabel(mode) }),
    ]),
    el('h3', { textContent: mode.name }),
    mode.description ? el('p', { textContent: mode.description }) : null,
    mode.kind === 'external' && mode.join_url ? el('p', { className: 'mode-address', textContent: mode.join_url }) : null,
    tags.length ? el('div', { className: 'mode-tags' }, tags.map(t => el('span', { className: 'mode-tag', textContent: t }))) : null,
    el('div', { className: 'mode-actions' }, actions),
  ]);
}

function renderHub() {
  if (!hubGrid) return;
  renderByondDownload();
  renderHubNotice();
  renderHubFilters();
  const visible = sortModes(modes.filter(modeMatchesFilter));
  hubGrid.replaceChildren(...visible.map(buildModeCard));
}

async function enterMode(modeId, { fresh = false, tab = 'live' } = {}) {
  const mode = modes.find(m => m.id === modeId);
  if (!mode) return;
  if (mode.kind === 'page') {
    location.href = withQuery(mode.href, { view: null, mode: null, game: null });
    return;
  }
  if (mode.kind !== 'live') return;
  autoHubOnAbsent = false;
  hubBannerState = null;
  const switched = activeGame?.id !== mode.id;
  if (switched && isPlaying()) await stop();
  activeGame = mode;
  applyGameFeatures(activeGame);
  if (switched || fresh) slot.value = '';
  if (tab === 'plan' && mode.planners) {
    show('plan');
  } else {
    show('live', { skipFollow: true });
    follow({ fresh });
  }
}

// The tilted view is a choice this device remembers; until somebody chooses, the map decides. It needs a graphics chip (tilt.js).
const TILTED = 'civ13-tilted';
let chosen = null; // null: as the map has it
try { chosen = { 1: true, 0: false }[localStorage.getItem(TILTED)] ?? null; } catch { /* storage is off */ }
if (!painter) chosen = false;
let tilted = chosen ?? false;
const button = $('tilt');
button.hidden = !painter;
button.setAttribute('aria-pressed', tilted);
button.onclick = () => {
  chosen = tilted = !tilted;
  button.setAttribute('aria-pressed', tilted);
  try { localStorage.setItem(TILTED, tilted ? '1' : '0'); } catch { /* only for this visit then */ }
  if (view) post('/api/tilt', { view, tilt: tilted });
  canvas.focus({ preventScroll: true });
};
let made = false; // the view shows a character, not character setup
/** Reads the frames of one view until it ends. Returns what stopped it: {status, body}. */
async function read(id, mine) {
  const early = new Map(); // frames that overtook an earlier one
  let got = 0, over = null, missed = 0;
  const one = async () => {
    while (!over && mine === run) {
      const lost = missed;
      missed = 0;
      const { status, body } = await ask(`/api/frame?view=${id}&got=${got}${lost ? `&lost=${lost}` : ''}`);
      if (over || mine !== run) return;
      if (status !== 200 || body.waiting || body.restart) { over = { status, body }; return; }
      if (body.same) { if (early.size) missed = got + 1; continue; }
      if (body.number > got) early.set(body.number, body);
      while (early.has(got + 1)) { const next = early.get(++got); early.delete(got); take(next); }
      if (early.size > LINES) missed = got + 1;
    }
  };
  // One request alone first: it finds the character, and the first frame is the large one.
  await Promise.all(Array.from({ length: LINES }, async (_, i) => { while (i && !got && !over && mine === run) await sleep(20); return one(); }));
  return over;
}

/** Character setup for a new character: shown over the empty view until it is made. */
function birth(on) {
  $('birth').hidden = !on;
  document.body.classList.toggle('lobby', on);
  if (!on) updateBirthJobs(null);
}

/** Follows the character on view, or with `fresh` sets up a new one. `ask` puts the player's case to staff. */
async function follow({ fresh = false, ask = false } = {}) {
  const mine = ++run;
  let wait = 1000;
  quiet();
  fovKey = '';
  scene.fov = null;
  scene.fovSprite = null;
  scene.draws = null;
  birth(false);
  $('play').hidden = $('stop').hidden = true;
  say('Connecting to the game');
  while (mine === run) {
    try {
      const opened = await post('/api/watch', { slot: fresh ? null : Number(slot.value) || null, fresh, ask, tilt: chosen, ...(activeGame && { game: activeGame.id }) });
      if (mine !== run) return;
      if (opened.status !== 200) {
        if (opened.status === 401 && opened.body.login && !inDiscord) promptSignIn(opened.body.message, opened.body.login);
        else say(opened.body.message ?? "The game isn't answering right now.");
        if (opened.status === 401 || opened.status === 403) return;
        if (modes.length > 1) offer('All modes', () => show('hub'), { secondary: true });
        if (activeGame?.planners) offer('Open the planners', () => show('plan'), { secondary: true });
        await sleep(5000);
        continue;
      }
      if (signin) signin.hidden = true;
      view = opened.body.view;
      made = false;
      const ended = await read(view, mine);
      if (mine !== run) return;
      if (made) fresh = ask = false; // the new character is in the game: follow them from here
      const { status, body } = ended;
      wait = 1000;
      if (body.restart) continue;
      if (status === 410) { quiet(); say(body.message); return offer('Watch here', () => follow()); }
      if (status === 401 || status === 403) {
        if (status === 401 && body.login && !inDiscord) return promptSignIn(body.message, body.login);
        return say(body.message);
      }
      if (status !== 200) throw new Error(String(status));
      quiet();
      birth(false);
      $('play').hidden = $('stop').hidden = true;
      if (!fresh && autoHubOnAbsent && ['absent', 'offline', 'asleep'].includes(body.waiting) && modes.length > 1) {
        autoHubOnAbsent = false;
        hubBannerState = { text: body.message, canStart: body.waiting === 'absent' || body.waiting === 'died', gameId: activeGame?.id };
        show('hub');
        return;
      }
      say(body.message);
      if (body.waiting === 'died' && !slot.value) {
        offer('Start a new character', () => follow({ fresh: true }));
        if (modes.length > 1) offer('All modes', () => show('hub'), { secondary: true });
        return;
      }
      if (fresh && body.waiting !== 'wait') {
        // The land said no, or setup was closed: nothing changes until the player does something.
        if (body.waiting === 'review') offer('Ask staff to let me in', () => follow({ fresh, ask: true }));
        else offer('Back', () => follow());
        if (modes.length > 1) offer('All modes', () => show('hub'), { secondary: true });
        return;
      }
      ask = false;
      if (!fresh && body.waiting === 'absent' && !slot.value) offer('Start a new character', () => follow({ fresh: true }));
      else if (activeGame?.planners) offer('Open the planners', () => show('plan'), { secondary: true });
      if (modes.length > 1) offer('All modes', () => show('hub'), { secondary: true });
      await sleep(3000);
    } catch (error) {
      if (mine !== run) return;
      console.warn(error);
      say('The connection dropped. Trying again.');
      if (modes.length > 1) offer('All modes', () => show('hub'), { secondary: true });
      await sleep(wait);
      wait = Math.min(wait * 2, 15000);
    }
  }
}

connect({
  scene,
  browse,
  async post(body) {
    try {
      const { body: answer } = await post('/api/play', { view, ...body });
      return answer.error && !answer.message ? { ...answer, message: 'That did not work. Try again.' } : answer;
    } catch { return { error: 'offline', message: 'The connection dropped. Try again.' }; }
  },
  onState({ land: nextLand }) {
    currentLand = nextLand || null;
    updateBrowserVoiceVisibility();
    reportLauncherState();
  },
});

/** Action buttons under the note. */
function offer(text, action, { secondary = false } = {}) {
  if ([...note.querySelectorAll('button')].some(b => b.textContent === text)) return;
  let row = note.querySelector('.note-actions');
  if (!row) {
    row = document.createElement('div');
    row.className = 'note-actions';
    note.append(row);
  }
  const btn = document.createElement('button');
  btn.type = 'button';
  if (secondary) btn.className = 'plain';
  btn.textContent = text;
  btn.onclick = action;
  row.append(btn);
}

/** Shows one of the three views of the page: 'hub', 'live', or 'plan'. A character being played stays so. */
function show(tab, { skipFollow = false } = {}) {
  if (tab === 'plan' && activeGame && !activeGame.planners) tab = 'live';
  if (tab === 'hub' && modes.length <= 1 && params.get('view') !== 'hub') tab = 'live';
  currentTab = tab;
  const followed = run && isPlaying();
  const isHub = tab === 'hub', isLive = tab === 'live', isPlan = tab === 'plan';
  $('hub').hidden = !isHub;
  $('live').hidden = !isLive;
  $('plan').hidden = !isPlan;
  if (tabHub) tabHub.setAttribute('aria-pressed', String(isHub));
  tabLive.setAttribute('aria-pressed', String(isLive));
  tabPlan.setAttribute('aria-pressed', String(isPlan));
  $('character').hidden = !isLive;
  document.body.classList.toggle('hubbing', isHub);
  document.body.classList.toggle('planning', isPlan);
  changed = true;
  if (isLive) {
    plannersMod && plannersMod.hidePlanners?.();
    if (!followed && !skipFollow) follow();
  } else if (isPlan) {
    if (!followed) run++;
    loadPlanners().then(mod => {
      if (mod?.showPlanners) mod.showPlanners();
      else { tabPlan.hidden = true; show('live'); }
    });
  } else {
    plannersMod && plannersMod.hidePlanners?.();
    if (!followed) run++;
    renderHub();
  }
  reportLauncherState();
}

$('play').onclick = async () => {
  $('play').disabled = true;
  const why = await start();
  $('play').disabled = false;
  if (why) { say(why); offer('Watch', () => say('')); }
};
addEventListener('keydown', event => {
  if (event.key === 'Enter' && !event.repeat && !$('live').hidden && !$('play').hidden && !$('play').disabled && (event.target === document.body || event.target === canvas)) $('play').click();
});
$('stop').onclick = () => { if (!mayLeave()) return; voiceClient.disconnect(); stop(); };
$('join').onclick = async () => {
  $('join').disabled = true;
  $('birth-said').textContent = '';
  const selectedJob = birthJobWrap && !birthJobWrap.hidden && birthJob?.value ? birthJob.value : null;
  $('birth-said').textContent = await join(selectedJob);
  $('join').disabled = false;
};
$('setup').onclick = () => openSetup();
$('leave').onclick = async () => { await stop(); follow(); };
slot.onchange = async () => { if (isPlaying()) await stop(); follow(); };
if (gameSelect) {
  gameSelect.onchange = async () => {
    const next = modes.find(m => m.id === gameSelect.value);
    if (!next) return;
    if (next.kind === 'page') {
      location.href = withQuery(next.href, { view: null, mode: null, game: null });
      return;
    }
    if (next.id === activeGame?.id) return;
    await enterMode(next.id, { tab: currentTab === 'plan' && next.planners ? 'plan' : 'live' });
  };
}
if (hubRefresh) {
  hubRefresh.onclick = async () => {
    hubRefresh.disabled = true;
    await loadModes({ preserveSelection: true });
    hubRefresh.disabled = false;
  };
}
startVerify({ post, browse });
if (tabHub) tabHub.onclick = () => show('hub');
tabLive.onclick = () => show('live');
tabPlan.onclick = () => show('plan');
loadModes({ preserveSelection: false }).then(ok => {
  if (!ok) return;
  const viewParam = params.get('view');
  const requestedMode = params.get('mode') || params.get('game');
  if (viewParam === 'hub') {
    autoHubOnAbsent = false;
    show('hub');
    return;
  }
  if (requestedMode) {
    const match = modes.find(m => m.id === requestedMode);
    if (match?.kind === 'page') {
      location.href = withQuery(match.href, { view: null, mode: null, game: null });
      return;
    }
    if (match?.kind === 'live') {
      autoHubOnAbsent = false;
      activeGame = match;
      applyGameFeatures(activeGame);
      show('live');
      return;
    }
  }
  autoHubOnAbsent = modes.length > 1;
  show('live');
});
