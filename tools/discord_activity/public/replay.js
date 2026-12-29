// CSP-safe interactive replay & moderation evidence viewer for civ13-core recordings.
// Supports local file loading (manifest.json + stream.jsonl) with WebCrypto SHA-256
// chain verification, variable-speed playback, timeline event markers, and tile inspection.

const viewport = document.getElementById('viewport');
const ctx = viewport.getContext('2d');
const fileInput = document.getElementById('fileInput');
const verifyBadge = document.getElementById('verifyBadge');
const frameLabel = document.getElementById('frameLabel');
const scrubber = document.getElementById('scrubber');
const markersEl = document.getElementById('markers');
const playBtn = document.getElementById('playBtn');
const prevBtn = document.getElementById('prevBtn');
const nextBtn = document.getElementById('nextBtn');
const speedSelect = document.getElementById('speedSelect');
const metaBox = document.getElementById('metaBox');
const inspectorBox = document.getElementById('inspectorBox');
const eventList = document.getElementById('eventList');
const downloadManifestBtn = document.getElementById('downloadManifestBtn');

const state = {
  manifest: null,
  snapshots: [],
  events: [],
  index: 0,
  playing: false,
  timer: null,
  tilePx: 28,
};

function palette(id, entity = false) {
  const n = Math.abs(Number(id) || 0);
  if (!n) return entity ? '#d2d6e0' : '#1b2029';
  const r = (n * 73 + (entity ? 90 : 30)) % 180 + (entity ? 65 : 25);
  const g = (n * 137 + (entity ? 70 : 40)) % 180 + (entity ? 60 : 25);
  const b = (n * 199 + (entity ? 50 : 50)) % 180 + (entity ? 60 : 30);
  return `rgb(${r},${g},${b})`;
}

async function sha256Hex(text) {
  const bytes = new TextEncoder().encode(text);
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest)).map(b => b.toString(16).padStart(2, '0')).join('');
}

async function verifyChain(manifest, lines) {
  const alg = manifest?.hash_algorithm || 'sha256';
  let prev = manifest?.genesis_hash || '';
  if (alg !== 'sha256' || !crypto?.subtle) {
    let ok = true;
    for (const line of lines) {
      const rec = JSON.parse(line);
      if (rec.prev_hash !== prev) ok = false;
      prev = rec.hash || '';
    }
    if (manifest && prev !== manifest.head_hash) ok = false;
    return { status: ok ? 'warn' : 'bad', label: ok ? `Chain linked (${alg})` : 'Chain broken' };
  }
  for (const line of lines) {
    const rec = JSON.parse(line);
    if (rec.prev_hash !== prev) return { status: 'bad', label: 'Tampered (prev_hash)' };
    const pjson = JSON.stringify(rec.payload ?? {});
    const canonical = `${rec.seq}|${rec.kind}|${rec.world_time}|${rec.realtime}|${rec.prev_hash}|${pjson}`;
    const computed = await sha256Hex(canonical);
    if (computed !== rec.hash) return { status: 'bad', label: `Tampered at seq ${rec.seq}` };
    prev = rec.hash;
  }
  if (manifest && prev !== manifest.head_hash) return { status: 'bad', label: 'Head hash mismatch' };
  return { status: 'ok', label: 'SHA-256 Verified' };
}

function buildSnapshots(lines) {
  const cells = new Map();
  const snapshots = [];
  const events = [];
  let meta = { center: [1, 1], radius: 7, me: 0 };
  for (const line of lines) {
    const rec = JSON.parse(line);
    if (rec.kind === 'event') {
      events.push({ frameIndex: Math.max(0, snapshots.length - 1), seq: rec.seq, world_time: rec.world_time, ...(rec.payload || {}) });
      continue;
    }
    if (rec.kind !== 'frame') continue;
    const p = rec.payload || {};
    if (p.reset) cells.clear();
    if (Array.isArray(p.gone)) for (const g of p.gone) cells.delete(g);
    if (Array.isArray(p.cells)) for (const c of p.cells) if (Array.isArray(c) && c.length >= 4) cells.set(`${c[0]},${c[1]}`, c);
    if (Array.isArray(p.center)) meta.center = p.center;
    if (Number.isFinite(p.radius)) meta.radius = p.radius;
    if (Number.isFinite(p.me)) meta.me = p.me;
    snapshots.push({ seq: rec.seq, world_time: rec.world_time, realtime: rec.realtime, center: [...meta.center], radius: meta.radius, me: meta.me, cells: new Map(cells) });
  }
  return { snapshots, events };
}

function renderFrame(index) {
  if (!state.snapshots.length) return;
  state.index = Math.max(0, Math.min(state.snapshots.length - 1, index));
  const snap = state.snapshots[state.index];
  const radius = Math.max(1, Math.min(9, snap.radius || 7));
  const tiles = radius * 2 + 1;
  const px = state.tilePx;
  if (viewport.width !== tiles * px || viewport.height !== tiles * px) {
    viewport.width = tiles * px;
    viewport.height = tiles * px;
  }
  ctx.fillStyle = '#0e1117';
  ctx.fillRect(0, 0, viewport.width, viewport.height);
  const [cx, cy] = snap.center;
  const minX = cx - radius;
  const minY = cy - radius;

  for (const cell of snap.cells.values()) {
    const gx = (cell[0] - minX) * px;
    const gy = (tiles - 1 - (cell[1] - minY)) * px;
    ctx.fillStyle = palette(cell[3], false);
    ctx.fillRect(gx, gy, px - 1, px - 1);
    for (let i = 4; i + 3 < cell.length; i += 5) {
      const pad = Math.max(2, Math.floor(px * 0.18));
      const ox = gx + pad + Math.round(((Number(cell[i + 1]) || 0) / 32) * px);
      const oy = gy + pad - Math.round(((Number(cell[i + 2]) || 0) / 32) * px);
      ctx.fillStyle = palette(cell[i], true);
      ctx.fillRect(ox, oy, px - pad * 2, px - pad * 2);
      if (snap.me && cell[i + 3] === snap.me) {
        ctx.strokeStyle = '#ffdc40';
        ctx.lineWidth = 2;
        ctx.strokeRect(gx + 1, gy + 1, px - 2, px - 2);
      }
    }
  }
  scrubber.value = String(state.index);
  frameLabel.textContent = `Frame ${state.index + 1} / ${state.snapshots.length} (t=${snap.world_time})`;
}

function renderEvents() {
  eventList.innerHTML = '';
  markersEl.innerHTML = '';
  const total = Math.max(1, state.snapshots.length - 1);
  for (const ev of state.events) {
    const dot = document.createElement('div');
    dot.className = 'marker-dot';
    dot.style.left = `${Math.min(99, (ev.frameIndex / total) * 100)}%`;
    dot.style.background = ev.category === 'anomaly' ? '#f85149' : ev.category === 'combat' ? '#d29922' : ev.category === 'chat' ? '#58a6ff' : '#3fb950';
    markersEl.appendChild(dot);

    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = `ev-row ${ev.category || ''}`;
    btn.textContent = `[t=${ev.world_time}] ${ev.category} (${ev.actor || 'unknown'}) ${JSON.stringify(ev.data || {})}`;
    btn.addEventListener('click', () => { stopPlay(); renderFrame(ev.frameIndex); });
    eventList.appendChild(btn);
  }
}

function stopPlay() {
  state.playing = false;
  playBtn.textContent = 'Play';
  if (state.timer) { clearInterval(state.timer); state.timer = null; }
}

function togglePlay() {
  if (state.playing) { stopPlay(); return; }
  if (!state.snapshots.length) return;
  state.playing = true;
  playBtn.textContent = 'Pause';
  const speed = Number(speedSelect.value) || 1;
  state.timer = setInterval(() => {
    if (state.index + 1 >= state.snapshots.length) { stopPlay(); return; }
    renderFrame(state.index + 1);
  }, Math.max(40, Math.round(250 / speed)));
}

async function loadFiles(files) {
  stopPlay();
  let manifestText = null;
  let streamText = null;
  for (const f of files) {
    if (f.name.endsWith('.jsonl')) streamText = await f.text();
    else if (f.name.endsWith('.json')) manifestText = await f.text();
  }
  if (!streamText) return;
  const manifest = manifestText ? JSON.parse(manifestText) : null;
  const lines = streamText.split(/\r?\n/).filter(l => l.trim().length > 0);
  const verdict = await verifyChain(manifest, lines);
  verifyBadge.className = `badge ${verdict.status}`;
  verifyBadge.textContent = verdict.label;

  const built = buildSnapshots(lines);
  state.manifest = manifest;
  state.snapshots = built.snapshots;
  state.events = built.events;
  scrubber.max = String(Math.max(0, state.snapshots.length - 1));

  metaBox.textContent = manifest
    ? `ID: ${manifest.id} | Mode: ${manifest.mode} | Target: ${manifest.target_ckey || manifest.target_name || '-'} | Frames: ${manifest.frame_count} | Events: ${manifest.event_count} | Anomalies: ${manifest.anomaly_count}`
    : `Loaded ${state.snapshots.length} frames, ${state.events.length} events (no manifest.json)`;
  renderEvents();
  renderFrame(0);
}

fileInput.addEventListener('change', () => { if (fileInput.files?.length) loadFiles(fileInput.files); });
playBtn.addEventListener('click', togglePlay);
prevBtn.addEventListener('click', () => { stopPlay(); renderFrame(state.index - 1); });
nextBtn.addEventListener('click', () => { stopPlay(); renderFrame(state.index + 1); });
scrubber.addEventListener('input', () => { stopPlay(); renderFrame(Number(scrubber.value)); });
speedSelect.addEventListener('change', () => { if (state.playing) { stopPlay(); togglePlay(); } });

viewport.addEventListener('click', evt => {
  if (!state.snapshots.length) return;
  const snap = state.snapshots[state.index];
  const rect = viewport.getBoundingClientRect();
  const radius = Math.max(1, Math.min(9, snap.radius || 7));
  const tiles = radius * 2 + 1;
  const gx = Math.floor(((evt.clientX - rect.left) / rect.width) * tiles);
  const gy = Math.floor(((evt.clientY - rect.top) / rect.height) * tiles);
  const tx = (snap.center[0] - radius) + gx;
  const ty = (snap.center[1] - radius) + (tiles - 1 - gy);
  const cell = snap.cells.get(`${tx},${ty}`);
  const count = cell ? Math.floor((cell.length - 4) / 5) : 0;
  inspectorBox.textContent = `Tile (${tx}, ${ty}) | turf_app=${cell ? cell[3] : '-'} | entities=${count}`;
});

downloadManifestBtn.addEventListener('click', () => {
  if (!state.manifest) return;
  const blob = new Blob([JSON.stringify(state.manifest, null, 2)], { type: 'application/json' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = `${state.manifest.id || 'recording'}-manifest.json`;
  a.click();
});
