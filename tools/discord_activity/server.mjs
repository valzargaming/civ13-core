/**
 * Discord Activity proxy and web client for BYOND games: live view, play, and optional plugins
 * (such as planners or hotel).
 *
 *   node tools/discord_activity/server.mjs --config D:/private/discord-activity.json
 *
 * See README.md. It binds 127.0.0.1 and is reached through Discord's proxy and an HTTPS
 * tunnel. Inside Discord the proxy signs who is asking; in a browser the visitor signs in
 * with Discord over OAuth2 (PKCE, no client secret) and gets a signed session cookie.
 * Standard library only, plus byond-devtools' icon reader and renderer.
 */
import { createHash, createHmac, createPublicKey, randomBytes, timingSafeEqual, verify } from 'node:crypto';
import { readFile, readdir, realpath, stat } from 'node:fs/promises';
import http from 'node:http';
import https from 'node:https';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { gzipSync } from 'node:zlib';
import { Game, GameError } from './topic.mjs';
import { IconFiles, pngOf, spriteOf } from './sprites.mjs';
import { BrowserVoiceGateway, checkVoiceGatewayConfig, parseHostPort } from './voice_gateway.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const FRAME_MS = 50;      // twenty frames a second for one viewer
const QUIET_MS = 200;     // between looks while nothing has moved for LIVELY_MS and nobody plays
const LIVELY_MS = 3000;
const UNREAD = 40;        // frames kept for a page that has not confirmed them
const HOLD_MS = 15000;    // how long a request waits for something to change
const IDLE_MS = 60000;
const MAX_VIEWERS = 20;
const SLOTS = [1, 2, 3, 4]; // character_slots_max in the game
const GAME_ID = /^[a-z0-9_-]{1,24}$/;
const COOKIE_NAME = /^[A-Za-z0-9_-]{1,64}$/;
export const DEFAULT_GAME_ID = process.env.DISCORD_ACTIVITY_GAME_ID || 'civ13';
export const DEFAULT_GAME_NAME = process.env.DISCORD_ACTIVITY_GAME_NAME || 'Civ13';
export const DEFAULT_TGUI_DIR = process.env.DISCORD_ACTIVITY_TGUI_DIR || 'UI/tgui';
export const DEFAULT_TGUI_REGEX = process.env.DISCORD_ACTIVITY_TGUI_REGEX || '^(civ13-tgui(?:-bootstrap)?)(?:\\.[0-9a-f]{1,32})?\\.(js|css)$';
export const DEFAULT_ICON_DIRS = ['icons'];
export const DEFAULT_SOUND_DIRS = ['sound'];
const REJOIN_MS = 10000;  // how often a view of a saved character looks for one being played
const MAX_BODY = 1024, MAX_DESIGN = 32768, MAX_PLAY = 32768;
const MAX_TRANSLATE_BODY = 2048, MAX_TRANSLATE_TEXT = 500, MAX_TRANSLATE_REPLY = 16384, TRANSLATE_TIMEOUT_MS = 5000;
const LANG_CODE = /^[a-z]{2}$/;
const FONT_TYPES = { '.woff': 'font/woff', '.woff2': 'font/woff2' };
/** The icon fonts of a tgui window, by the names its styles call them, and where a tg game keeps them. */
const WINDOW_FONTS = {
  'font-awesome.css': 'html/font-awesome/css/all.min.css',
  'v4shim.css': 'html/font-awesome/css/v4-shims.min.css',
  'fa-regular-400.woff': 'html/font-awesome/webfonts/fa-regular-400.woff',
  'fa-solid-900.woff': 'html/font-awesome/webfonts/fa-solid-900.woff',
  'tgfont.css': 'tgui/packages/tgfont/static/tgfont.css',
  'tgfont.woff2': 'tgui/packages/tgfont/static/tgfont.woff2',
};
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8' };
export const PROFILE_ORIGIN = process.env.DISCORD_ACTIVITY_PROFILE_ORIGIN !== undefined
  ? (process.env.DISCORD_ACTIVITY_PROFILE_ORIGIN || null)
  : 'https://civ13.com';
const PROFILE_PATHS = /^\/(?:profile|card)(?:\/|$)/;
const PROFILE_ASK = ['accept', 'accept-encoding', 'accept-language', 'user-agent', 'if-none-match', 'if-modified-since'];
const PROFILE_GIVE = ['content-type', 'content-length', 'content-encoding', 'content-security-policy', 'cache-control', 'etag', 'last-modified', 'vary', 'location', 'accept-ranges', 'x-content-type-options', 'referrer-policy']; // headers passed through
export const RADIO_MUSIC_ORIGIN = process.env.DISCORD_ACTIVITY_RADIO_MUSIC_ORIGIN !== undefined
  ? (process.env.DISCORD_ACTIVITY_RADIO_MUSIC_ORIGIN || null)
  : 'https://civ13.github.io';
const RADIO_MUSIC_ROUTE = /^\/radio-music\/([A-Za-z0-9][A-Za-z0-9._-]{0,127}\.mp3)$/;
const RADIO_MUSIC_ASK = ['accept', 'range', 'if-none-match', 'if-modified-since', 'user-agent'];
const RADIO_MUSIC_GIVE = ['content-type', 'content-length', 'content-range', 'accept-ranges', 'cache-control', 'etag', 'last-modified'];
const MESSAGES = {
  absent: "None of your characters is in the open in a world that is awake now.",
  absent_slot: "That character isn't in the open in a world that is awake now. They may be inside something, away or dead.",
  absent_new: 'No world that is awake takes new characters now. Try again later.',
  not_found: 'Discord did not say who you are. Close this and open it again.',
  asleep: 'Your next character starts in a world that is asleep now. Try again later.',
  waking: 'That world is starting up. Connecting shortly...',
  offline: "The game isn't answering right now.",
  no_reply: "The game isn't answering right now.",
  unconfigured: "The game isn't set up for Discord yet.",
  unauthorized: "The game isn't letting this app in right now. It will try again in a few minutes.",
  locked_out: "The game isn't letting this app in right now. It will try again in a few minutes.",
  bad_design: "That design code couldn't be read.",
  too_large: 'There is too much in view to show here.',
  not_playing: 'You are not playing this character now.',
  watch_gone: 'The view was started again. Try once more.',
  forbidden: "This world can't be played from here yet.",
  unknown_action: "This world can't be played from here yet.",
};
const SAID = new Set(['refused', 'banned', 'review', 'closed', 'wait', 'died']); // the world says why in words a player can read
const VERIFY_MS = 30000;  // how long the bot may take to look at a BYOND profile
const DEVICE_DAYS = 400;  // the longest a browser keeps a cookie
const DISCORD_API = 'https://discord.com/api/v10';
const DISCORD_AUTHORIZE = 'https://discord.com/oauth2/authorize';
const OAUTH_TIMEOUT_MS = 15000;
const OAUTH_STATE_MS = 10 * 60 * 1000;
const SESSION_DAYS = 7;
export const SESSION_COOKIE = process.env.DISCORD_ACTIVITY_SESSION_COOKIE || 'civ13_session';
export const STATE_COOKIE = process.env.DISCORD_ACTIVITY_STATE_COOKIE || 'civ13_oauth_state';
export const DEVICE_COOKIE = process.env.DISCORD_ACTIVITY_DEVICE_COOKIE || 'civ13_device';
const DEFAULT_USER_AGENT = process.env.DISCORD_ACTIVITY_USER_AGENT || 'Civ13DiscordActivity (civ13, 1)';
const isId = v => typeof v === 'string' && /^[1-9]\d{16,19}$/.test(v);
const safeNext = value => typeof value === 'string' && value.startsWith('/') && !value.startsWith('//') &&
  !/[\u0000-\u001f\\]/.test(value) && value.length <= 512 ? value : '/';
const escapeHtml = text => String(text).replace(/[&<>"']/g, ch => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch]));

/**
 * Prepares a game-window HTML document for a sandboxed iframe: routes location assignments
 * to the bridge, neutralizes inline scripts for CSP via page-shim.js, and sets `<base>`.
 */
export function pageForFrame(html, base, script) {
  const page = html
    .replace(/\b(?:window\.)?location(?:\.href)?\s*=(?!=)/g, 'civ13.go=')
    .replace(/\blocation\.hostname\s*===?\s*(['"])127\.0\.0\.1\1/g, '(location.hostname === $1127.0.0.1$1 || Boolean(window.cef_to_byond))');
  // Discord runs no script written inside a page, so page-shim.js runs these.
  const still = page.replace(/<script(?:\s+type=(['"])text\/javascript\1)?\s*>/gi, '<script type="text/game">');
  const head = `<head><base href="${base}"><script src="/page-shim.js"></script><script src="${script}"></script>`;
  return /<head>/i.test(still) ? still.replace(/<head>/i, () => head) : `${head}</head>${still}`;
}

function checkRelativeDir(dir, label) {
  if (typeof dir !== 'string' || !dir || dir.includes('\0') || path.isAbsolute(dir) || /^[A-Za-z]:/.test(dir)) {
    throw new Error(`${label} must be a relative folder inside the game root`);
  }
  const parts = dir.replace(/[\\/]+$/, '').split(/[\\/]+/);
  if (parts.some(part => !part || part === '.' || part === '..')) {
    throw new Error(`${label} must be a relative folder without .. segments`);
  }
  return parts.join('/');
}

const checkTguiDir = dir => checkRelativeDir(dir, 'tgui_dir');

function checkDirList(value, fallback, label) {
  if (value === undefined) return [...fallback];
  if (!Array.isArray(value) || !value.length || value.length > 16) {
    throw new Error(`${label} must be a non-empty list of relative folders`);
  }
  const seen = new Set(), out = [];
  for (const dir of value) {
    const clean = checkRelativeDir(dir, label);
    if (!seen.has(clean)) { seen.add(clean); out.push(clean); }
  }
  return out;
}

function checkTguiRegex(pattern) {
  if (typeof pattern !== 'string' || !pattern || pattern.length > 200) {
    throw new Error('tgui_regex must be a pattern up to 200 characters');
  }
  if (!pattern.startsWith('^') || !pattern.endsWith('$')) {
    throw new Error('tgui_regex must be anchored with ^ and $');
  }
  if (/\(\?[=!<>]/.test(pattern) || /\\[1-9]/.test(pattern) || /\([^)]*[+*][^)]*\)\s*[+*{]/.test(pattern) || /[+*]\s*[+*?{]/.test(pattern)) {
    throw new Error('tgui_regex contains an unsafe pattern');
  }
  try { new RegExp(pattern); } catch { throw new Error('tgui_regex must be a valid regular expression'); }
  return pattern;
}

function checkMetaText(value, maxLen, label) {
  if (value === undefined || value === null) return '';
  if (typeof value !== 'string' || value.length > maxLen) throw new Error(`${label} must be text up to ${maxLen} characters`);
  return value.trim();
}

function checkJoinUrl(value, label) {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string' || value.length > 200 || !/^(?:byond|https):\/\/\S+$/i.test(value)) {
    throw new Error(`${label} must be a byond:// or https:// address`);
  }
  return value;
}

function checkHttpsUrl(value, label) {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string' || value.length > 300 || !/^https:\/\/\S+$/i.test(value)) {
    throw new Error(`${label} must be an https:// address`);
  }
  let parsed;
  try { parsed = new URL(value); } catch { throw new Error(`${label} must be an https:// address`); }
  if (parsed.protocol !== 'https:') throw new Error(`${label} must be an https:// address`);
  return parsed.href;
}

async function loadByondClient(config, repoRoot) {
  if (config.byond_download_url) {
    return {
      version: config.byond_version || null,
      url: config.byond_download_url,
      download_page: 'https://www.byond.com/download/',
    };
  }
  const candidates = [
    config.byond_pin_file ? path.resolve(config.byond_pin_file) : null,
    path.join(path.resolve(config.repo_root ?? repoRoot), 'tools', 'byond', 'version.json'),
    path.join(HERE, '..', 'byond', 'version.json'),
  ].filter(Boolean);
  const seen = new Set();
  for (const filePath of candidates) {
    if (seen.has(filePath)) continue;
    seen.add(filePath);
    try {
      const raw = JSON.parse((await readFile(filePath, 'utf8')).replace(/^\ufeff/, ''));
      const url = checkHttpsUrl(raw?.url, 'byond.url');
      if (!url) continue;
      const version = typeof raw?.version === 'string' && raw.version.trim() && raw.version.length <= 32 ? raw.version.trim() : null;
      const downloadPage = checkHttpsUrl(raw?.downloadPage ?? raw?.download_page, 'byond.downloadPage') ?? 'https://www.byond.com/download/';
      return { version, url, download_page: downloadPage };
    } catch {
      // Try the next pin candidate.
    }
  }
  return null;
}

function checkGameEntry(id, entry, { defaultTguiDir = DEFAULT_TGUI_DIR, defaultTguiRegex = DEFAULT_TGUI_REGEX } = {}) {
  if (!GAME_ID.test(id)) throw new Error(`game id "${id}" must match ${GAME_ID}`);
  if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw new Error(`games.${id} must be an object`);
  const name = entry.name === undefined ? id : entry.name;
  if (typeof name !== 'string' || !name.trim() || name.length > 64) throw new Error(`games.${id}.name must be a short string`);
  if (typeof entry.group_root !== 'string' || !entry.group_root) throw new Error(`games.${id}.group_root must be a folder`);
  const tokenFile = entry.token_file ?? null;
  if (tokenFile !== null && (typeof tokenFile !== 'string' || !tokenFile || tokenFile.includes('\0'))) {
    throw new Error(`games.${id}.token_file must be a file path`);
  }
  const repoRoot = entry.repo_root ?? null;
  if (repoRoot !== null && (typeof repoRoot !== 'string' || !repoRoot || repoRoot.includes('\0'))) {
    throw new Error(`games.${id}.repo_root must be a folder`);
  }
  const tguiDir = checkTguiDir(entry.tgui_dir ?? defaultTguiDir);
  const tguiRegex = checkTguiRegex(entry.tgui_regex ?? defaultTguiRegex);
  const iconDirs = checkDirList(entry.icon_dirs, DEFAULT_ICON_DIRS, `games.${id}.icon_dirs`);
  const soundDirs = checkDirList(entry.sound_dirs, DEFAULT_SOUND_DIRS, `games.${id}.sound_dirs`);
  const lobbyLand = entry.lobby_land ?? null;
  if (lobbyLand !== null && (typeof lobbyLand !== 'string' || !GAME_ID.test(lobbyLand))) {
    throw new Error(`games.${id}.lobby_land must match ${GAME_ID}`);
  }
  const slots = entry.slots === undefined ? [...SLOTS] : entry.slots;
  if (!Array.isArray(slots) || !slots.every(s => Number.isInteger(s) && s >= 1 && s <= 16)) {
    throw new Error(`games.${id}.slots must be a list of slot numbers (1-16)`);
  }
  const planners = entry.planners === undefined ? true : entry.planners;
  if (typeof planners !== 'boolean') throw new Error(`games.${id}.planners must be true or false`);
  let singleWorld = null;
  if (entry.single_world !== undefined && entry.single_world !== null) {
    const sw = entry.single_world;
    if (typeof sw !== 'object' || Array.isArray(sw)) throw new Error(`games.${id}.single_world must be { id, port }`);
    if (typeof sw.id !== 'string' || !GAME_ID.test(sw.id)) throw new Error(`games.${id}.single_world.id must match ${GAME_ID}`);
    if (!Number.isInteger(sw.port) || sw.port < 1 || sw.port > 65535) throw new Error(`games.${id}.single_world.port must be a port number (1-65535)`);
    singleWorld = { id: sw.id, port: sw.port };
  }
  const description = checkMetaText(entry.description, 240, `games.${id}.description`);
  const category = checkMetaText(entry.category, 40, `games.${id}.category`);
  const joinUrl = checkJoinUrl(entry.join_url, `games.${id}.join_url`);
  return { name, description, category, join_url: joinUrl, group_root: entry.group_root, token_file: tokenFile, repo_root: repoRoot, tgui_dir: tguiDir, tgui_regex: tguiRegex, icon_dirs: iconDirs, sound_dirs: soundDirs, lobby_land: lobbyLand, slots: [...slots], planners, single_world: singleWorld };
}

function checkModeEntry(id, entry, defaults = {}) {
  if (!GAME_ID.test(id)) throw new Error(`mode id "${id}" must match ${GAME_ID}`);
  if (!entry || typeof entry !== 'object' || Array.isArray(entry)) throw new Error(`modes.${id} must be an object`);
  const kind = entry.kind ?? 'live';
  if (!['live', 'page', 'external'].includes(kind)) throw new Error(`modes.${id}.kind must be live, page, or external`);
  if (kind === 'live') {
    return { ...checkGameEntry(id, entry, defaults), kind: 'live', href: null };
  }
  const name = entry.name === undefined ? id : entry.name;
  if (typeof name !== 'string' || !name.trim() || name.length > 64) throw new Error(`modes.${id}.name must be a short string`);
  const description = checkMetaText(entry.description, 240, `modes.${id}.description`);
  const category = checkMetaText(entry.category, 40, `modes.${id}.category`);
  const joinUrl = checkJoinUrl(entry.join_url, `modes.${id}.join_url`);
  const groupRoot = entry.group_root ?? null;
  if (groupRoot !== null && (typeof groupRoot !== 'string' || !groupRoot || groupRoot.includes('\0'))) {
    throw new Error(`modes.${id}.group_root must be a folder`);
  }
  let href = null;
  if (kind === 'page') {
    if (typeof entry.href !== 'string' || !/^\/[a-z0-9/_-]*\/?$/i.test(entry.href) || entry.href.includes('..') || entry.href.startsWith('//')) {
      throw new Error(`modes.${id}.href must be a safe site path like /hotel/`);
    }
    href = entry.href;
  }
  return { name, description, category, kind, href, group_root: groupRoot, join_url: joinUrl, slots: [], planners: false };
}

function checkOrigin(value, label) {
  if (value === null || value === '') return null;
  if (typeof value !== 'string') throw new Error(`${label} must be an http(s) address`);
  let url;
  try { url = new URL(value); } catch { throw new Error(`${label} must be an http(s) address`); }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash || (url.pathname !== '/' && url.pathname !== '')) {
    throw new Error(`${label} must be an http(s) address like https://discord-app.example.com`);
  }
  return url.origin;
}

function checkTranslatorUrl(value) {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string') throw new Error('translator_url must be a loopback http URL');
  let url;
  try { url = new URL(value); } catch { throw new Error('translator_url must be a loopback http URL'); }
  const port = Number(url.port);
  const isLoopback = url.hostname === '127.0.0.1' || url.hostname === 'localhost';
  if (url.protocol !== 'http:' || !isLoopback || !Number.isInteger(port) || port < 1 || port > 65535 || url.username || url.password || url.search || url.hash || (url.pathname !== '/' && url.pathname !== '')) {
    throw new Error('translator_url must be http://127.0.0.1:<port> or http://localhost:<port>');
  }
  return url.origin;
}

function checkCookieName(value, label) {
  if (typeof value !== 'string' || !COOKIE_NAME.test(value)) throw new Error(`${label} must be a valid cookie name`);
  return value;
}

function checkPluginPath(value, label) {
  if (value === undefined) return undefined;
  if (value === null || value === false) return false;
  if (typeof value !== 'string' || !value || value.includes('\0')) throw new Error(`${label} must be a module path or false/null`);
  return value;
}

/** Checks a config object and fills its defaults. */
export function checkConfig(raw, defaults = {}) {
  const c = { port: 47302, everyone: false, servers: [], players: [], hotel: null, hotel_root: null, modes_file: null, public_url: null, mtgpocket: null, voice_gateway: null, ...raw };
  if (!Number.isInteger(c.port) || c.port < 0 || c.port > 65535) throw new Error('port must be a port number');
  if (!isId(c.application_id)) throw new Error('application_id must be the Discord application ID');
  if (!/^[0-9a-f]{64}$/i.test(c.public_key ?? '')) throw new Error("public_key must be the application's public key (64 hex characters)");
  if (typeof c.devtools !== 'string' || !c.devtools) throw new Error('devtools must be a folder');
  const defaultGameId = c.default_game_id ?? defaults.defaultGameId ?? DEFAULT_GAME_ID;
  if (typeof defaultGameId !== 'string' || !GAME_ID.test(defaultGameId)) throw new Error(`default_game_id must match ${GAME_ID}`);
  const defaultGameName = c.default_game_name ?? defaults.defaultGameName ?? DEFAULT_GAME_NAME;
  if (typeof defaultGameName !== 'string' || !defaultGameName.trim() || defaultGameName.length > 64) throw new Error('default_game_name must be a short string');
  const defaultGameDescription = checkMetaText(c.default_game_description ?? defaults.defaultGameDescription ?? '', 240, 'default_game_description');
  const defaultGameCategory = checkMetaText(c.default_game_category ?? defaults.defaultGameCategory ?? '', 40, 'default_game_category');
  const defaultGameJoinUrl = checkJoinUrl(c.default_game_join_url ?? defaults.defaultGameJoinUrl ?? null, 'default_game_join_url');
  const hotelName = c.hotel_name ?? defaults.hotelName ?? 'Social Lounge';
  if (typeof hotelName !== 'string' || !hotelName.trim() || hotelName.length > 64) throw new Error('hotel_name must be a short string');
  const hotelDescription = checkMetaText(c.hotel_description ?? defaults.hotelDescription ?? '', 240, 'hotel_description');
  const hotelCategory = checkMetaText(c.hotel_category ?? defaults.hotelCategory ?? 'Social', 40, 'hotel_category');
  const defaultTguiDir = checkTguiDir(c.default_tgui_dir ?? defaults.defaultTguiDir ?? DEFAULT_TGUI_DIR);
  const defaultTguiRegex = checkTguiRegex(c.default_tgui_regex ?? defaults.defaultTguiRegex ?? DEFAULT_TGUI_REGEX);
  c.default_game_id = defaultGameId;
  c.default_game_name = defaultGameName;
  c.default_game_description = defaultGameDescription;
  c.default_game_category = defaultGameCategory;
  c.default_game_join_url = defaultGameJoinUrl;
  c.hotel_name = hotelName;
  c.hotel_description = hotelDescription;
  c.hotel_category = hotelCategory;
  c.default_tgui_dir = defaultTguiDir;
  c.default_tgui_regex = defaultTguiRegex;
  if (c.app_name !== undefined && c.app_name !== null && (typeof c.app_name !== 'string' || !c.app_name.trim() || c.app_name.length > 64)) {
    throw new Error('app_name must be a short string');
  }
  if (c.games === undefined) {
    if (typeof c.group_root !== 'string' || !c.group_root) throw new Error('group_root must be a folder');
    c.games = {
      [defaultGameId]: checkGameEntry(defaultGameId, {
        name: defaultGameName,
        description: defaultGameDescription,
        category: defaultGameCategory,
        ...(defaultGameJoinUrl && { join_url: defaultGameJoinUrl }),
        group_root: c.group_root,
        ...(c.repo_root && { repo_root: c.repo_root }),
        tgui_dir: defaultTguiDir,
        tgui_regex: defaultTguiRegex,
        slots: [...SLOTS],
        planners: c.planners ?? true,
      }, { defaultTguiDir, defaultTguiRegex }),
    };
  } else {
    if (!c.games || typeof c.games !== 'object' || Array.isArray(c.games)) throw new Error('games must be an object mapping game ids to settings');
    const entries = Object.entries(c.games);
    if (!entries.length) throw new Error('games must contain at least one game');
    const normalized = {};
    for (const [id, entry] of entries) {
      const parsed = checkGameEntry(id, entry, { defaultTguiDir, defaultTguiRegex });
      if (id === defaultGameId) {
        if (!parsed.description && defaultGameDescription) parsed.description = defaultGameDescription;
        if (!parsed.category && defaultGameCategory) parsed.category = defaultGameCategory;
        if (!parsed.join_url && defaultGameJoinUrl) parsed.join_url = defaultGameJoinUrl;
      }
      normalized[id] = parsed;
    }
    c.games = normalized;
    if (c.group_root === undefined) c.group_root = normalized[entries[0][0]].group_root;
    else if (typeof c.group_root !== 'string' || !c.group_root) throw new Error('group_root must be a folder');
  }
  if (c.modes_file !== null && (typeof c.modes_file !== 'string' || !c.modes_file || c.modes_file.includes('\0'))) {
    throw new Error('modes_file must be a file path');
  }
  if (c.modes !== undefined) {
    if (!c.modes || typeof c.modes !== 'object' || Array.isArray(c.modes)) throw new Error('modes must be an object mapping mode ids to settings');
    const normalizedModes = {};
    for (const [id, entry] of Object.entries(c.modes)) normalizedModes[id] = checkModeEntry(id, entry, { defaultTguiDir, defaultTguiRegex });
    c.modes = normalizedModes;
  } else {
    c.modes = {};
  }
  if (typeof c.everyone !== 'boolean') throw new Error('everyone must be true or false');
  for (const key of ['servers', 'players']) if (!Array.isArray(c[key]) || !c[key].every(isId)) throw new Error(`${key} must be a list of Discord IDs`);
  if (c.hotel !== null && !(typeof c.hotel === 'string' && GAME_ID.test(c.hotel))) throw new Error('hotel must be the id of the land the hotel is in');
  if (c.hotel_root !== null && (typeof c.hotel_root !== 'string' || !c.hotel_root)) throw new Error('hotel_root must be a folder');
  c.public_url = c.public_url !== null ? checkOrigin(c.public_url, 'public_url') : null;
  c.translator_url = checkTranslatorUrl(c.translator_url ?? defaults.translatorUrl ?? null);
  c.profile_origin = c.profile_origin !== undefined ? checkOrigin(c.profile_origin, 'profile_origin') : (defaults.profileOrigin !== undefined ? checkOrigin(defaults.profileOrigin, 'profile_origin') : PROFILE_ORIGIN);
  c.radio_music_origin = c.radio_music_origin !== undefined ? checkOrigin(c.radio_music_origin, 'radio_music_origin') : (defaults.radioMusicOrigin !== undefined ? checkOrigin(defaults.radioMusicOrigin, 'radio_music_origin') : RADIO_MUSIC_ORIGIN);
  c.session_cookie = checkCookieName(c.session_cookie ?? defaults.sessionCookie ?? SESSION_COOKIE, 'session_cookie');
  c.state_cookie = checkCookieName(c.state_cookie ?? defaults.stateCookie ?? STATE_COOKIE, 'state_cookie');
  c.device_cookie = checkCookieName(c.device_cookie ?? defaults.deviceCookie ?? DEVICE_COOKIE, 'device_cookie');
  c.user_agent = c.user_agent ?? defaults.userAgent ?? DEFAULT_USER_AGENT;
  if (typeof c.user_agent !== 'string' || !c.user_agent.trim() || c.user_agent.length > 200) throw new Error('user_agent must be a short string');
  c.plugin_dir = checkPluginPath(c.plugin_dir ?? defaults.pluginDir ?? process.env.DISCORD_ACTIVITY_PLUGIN_DIR ?? null, 'plugin_dir');
  c.planners_module = checkPluginPath(c.planners_module ?? defaults.plannersModule ?? process.env.DISCORD_ACTIVITY_PLANNERS_MODULE, 'planners_module');
  c.hotel_module = checkPluginPath(c.hotel_module ?? defaults.hotelModule ?? process.env.DISCORD_ACTIVITY_HOTEL_MODULE, 'hotel_module');
  c.hotel_dir = checkPluginPath(c.hotel_dir ?? defaults.hotelDir ?? process.env.DISCORD_ACTIVITY_HOTEL_DIR, 'hotel_dir');
  c.mtgpocket_module = checkPluginPath(c.mtgpocket_module ?? defaults.mtgpocketModule ?? process.env.DISCORD_ACTIVITY_MTGPOCKET_MODULE, 'mtgpocket_module');
  if (c.mtgpocket !== null && c.mtgpocket !== false) {
    if (typeof c.mtgpocket !== 'object' || Array.isArray(c.mtgpocket)) throw new Error('mtgpocket must be an object or null');
    const m = { enabled: true, sidecar_url: 'http://127.0.0.1:45304', sidecar_token: '', sidecar_token_file: null, cache_dir: null, name: 'MTGPocket Arena', description: 'Magic: The Gathering tabletop inside Civ13 and the browser.', category: 'Card Game', ...c.mtgpocket };
    if (typeof m.enabled !== 'boolean') throw new Error('mtgpocket.enabled must be true or false');
    if (typeof m.sidecar_url !== 'string' || !/^https?:\/\/(127\.0\.0\.1|localhost|\[::1\])(?::\d+)?(?:\/.*)?$/i.test(m.sidecar_url)) {
      throw new Error('mtgpocket.sidecar_url must be a loopback http(s) URL');
    }
    if (m.sidecar_token_file !== null && (typeof m.sidecar_token_file !== 'string' || !m.sidecar_token_file || m.sidecar_token_file.includes('\0'))) {
      throw new Error('mtgpocket.sidecar_token_file must be a file path');
    }
    if (m.cache_dir !== null && (typeof m.cache_dir !== 'string' || !m.cache_dir || m.cache_dir.includes('\0'))) {
      throw new Error('mtgpocket.cache_dir must be a folder path');
    }
    c.mtgpocket = m.enabled ? m : null;
  } else {
    c.mtgpocket = null;
  }
  const envPublicDirs = process.env.DISCORD_ACTIVITY_PUBLIC_DIRS ? process.env.DISCORD_ACTIVITY_PUBLIC_DIRS.split(path.delimiter).filter(Boolean) : [];
  const publicDirs = c.public_dirs ?? defaults.publicDirs ?? envPublicDirs;
  if (!Array.isArray(publicDirs) || !publicDirs.every(d => typeof d === 'string' && d && !d.includes('\0'))) {
    throw new Error('public_dirs must be a list of folders');
  }
  c.public_dirs = [...publicDirs];
  c.byond_pin_file = c.byond_pin_file ?? defaults.byondPinFile ?? null;
  if (c.byond_pin_file !== null && (typeof c.byond_pin_file !== 'string' || !c.byond_pin_file || c.byond_pin_file.includes('\0'))) {
    throw new Error('byond_pin_file must be a file path');
  }
  c.byond_download_url = checkHttpsUrl(c.byond_download_url ?? defaults.byondDownloadUrl ?? null, 'byond_download_url');
  c.byond_version = checkMetaText(c.byond_version ?? defaults.byondVersion ?? null, 32, 'byond_version') || null;
  c.voice_gateway = checkVoiceGatewayConfig(c.voice_gateway ?? defaults.voiceGateway ?? null);
  return c;
}

/** Who Discord's proxy vouches for in these headers, {user, server} (server null outside one), or null. */
export function signedUser(headers, applicationId, key, now = Date.now() / 1000) {
  const signature = headers['x-signature-ed25519'], stamp = headers['x-signature-timestamp'], sealed = headers['x-discord-proxy-payload'];
  if (![signature, stamp, sealed].every(v => typeof v === 'string' && v.length < 4096)) return null;
  try {
    const bytes = Buffer.from(sealed, 'base64');
    if (!verify(null, bytes, key, Buffer.from(signature, 'base64'))) return null;
    const who = JSON.parse(bytes.toString('utf8'));
    if (String(who.created_at) !== stamp || !(who.expires_at > now) || who.application_id !== applicationId || !isId(who.user_id)) return null;
    return { user: who.user_id, server: isId(who.guild_id) ? who.guild_id : null };
  } catch { return null; }
}

/** The device id a page's cookie holds, or null. A ban follows it, as it follows a computer in the game. */
export const deviceOf = (headers, cookieName = DEVICE_COOKIE) => {
  const value = cookieOf(headers, cookieName);
  return value && /^[0-9a-f]{32}$/.test(value) ? value : null;
};

/** One cookie's value from a request's Cookie header, or null. */
export function cookieOf(headers, name) {
  for (const part of String(headers.cookie ?? '').split(';')) {
    const at = part.indexOf('=');
    if (at > 0 && part.slice(0, at).trim() === name) return part.slice(at + 1).trim();
  }
  return null;
}

/** The Discord OAuth2 calls browser sign-in makes: PKCE code exchange, then the user and their servers. */
export class DiscordOAuth {
  constructor(applicationId, { apiBase = DISCORD_API, authorizeBase = DISCORD_AUTHORIZE, fetch: fetchImpl = globalThis.fetch, userAgent = DEFAULT_USER_AGENT } = {}) {
    this.applicationId = applicationId;
    this.apiBase = apiBase.replace(/\/+$/, '');
    this.authorizeBase = authorizeBase;
    this.fetch = fetchImpl;
    this.userAgent = userAgent;
  }

  /** The URL the browser is sent to so Discord can sign the visitor in. */
  authorizeUrl({ redirectUri, state, challenge, guilds = false }) {
    const url = new URL(this.authorizeBase);
    const query = {
      response_type: 'code', client_id: this.applicationId, scope: guilds ? 'identify guilds' : 'identify',
      redirect_uri: redirectUri, state, code_challenge: challenge, code_challenge_method: 'S256',
    };
    for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value);
    return url.href.replace(/\+/g, '%20');
  }

  async #json(url, options = {}, maxChars = 65536) {
    const response = await this.fetch(url, { ...options, signal: AbortSignal.timeout(OAUTH_TIMEOUT_MS) });
    const text = await response.text();
    if (text.length > maxChars) throw new Error('Discord answer too large');
    let body = null;
    try { body = JSON.parse(text); } catch { /* not JSON */ }
    return { ok: response.ok, status: response.status, body };
  }

  /** Trades the one-time code for an access token, or null when Discord refuses it. */
  async exchange({ code, redirectUri, verifier }) {
    const form = new URLSearchParams({ client_id: this.applicationId, grant_type: 'authorization_code', code, redirect_uri: redirectUri, code_verifier: verifier });
    const answer = await this.#json(`${this.apiBase}/oauth2/token`, {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json', 'User-Agent': this.userAgent }, body: form.toString(),
    });
    return answer.ok && typeof answer.body?.access_token === 'string' && answer.body.access_token.length > 0 && answer.body.access_token.length <= 512 ? answer.body.access_token : null;
  }

  /** The Discord user behind an access token, or null. */
  async user(accessToken) {
    const answer = await this.#json(`${this.apiBase}/users/@me`, { headers: { Authorization: `Bearer ${accessToken}`, Accept: 'application/json', 'User-Agent': this.userAgent } });
    return answer.ok && isId(answer.body?.id) ? answer.body.id : null;
  }

  /** The IDs of the Discord servers the user is in, or null when Discord does not answer. */
  async guilds(accessToken) {
    const answer = await this.#json(`${this.apiBase}/users/@me/guilds`, { headers: { Authorization: `Bearer ${accessToken}`, Accept: 'application/json', 'User-Agent': this.userAgent } }, 1024 * 1024);
    return answer.ok && Array.isArray(answer.body) ? answer.body.map(row => row?.id).filter(isId) : null;
  }
}

/** An ed25519 public key object from its 32 bytes in hex. */
export const publicKey = hex => createPublicKey({ key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), Buffer.from(hex, 'hex')]), format: 'der', type: 'spki' });

const INPUTS = {
  walk: ['dir', 'steps'], say: ['text'], emote: ['text'], press: ['key'], answer: ['ask', 'value'], close: ['window'], link: ['window', 'href'],
  click: ['id', 'x', 'y', 'button', 'shift', 'ctrl', 'alt', 'stay', 'ix', 'iy', 'sx', 'sy'], double: ['id', 'x', 'y', 'button', 'ix', 'iy', 'sx', 'sy'],
  walkto: ['id', 'x', 'y', 'storey'],
  trade: ['act', 'id', 'rev'],
  drag: ['id', 'x', 'y', 'to', 'tx', 'ty'], verb: ['verb', 'id', 'x', 'y', 'own', 'onto'],
  panel: ['panel'], set: ['part', 'value'], wide: ['on'],
  voice_talk: ['held'], voice_team: ['held'], voice_radio: ['held'],
};
const VOICE_KEY = /^[A-Za-z0-9_-]{32,64}$/;
/** What a body is cut along when its limbs move (public/limbs.js). */
const MASKS = 'icons/effects/dance_masks.dmi';
const WALLS = 'icons/effects/tilt_walls.dmi'; // what raised walls are built of, for the tilted view
const MASK_STATES = ['torso', 'lower', 'lower_wide', 'head', 'r_upper', 'r_fore', 'l_upper', 'l_fore', 'r_thigh', 'r_shin', 'l_thigh', 'l_shin', 'fill', 'shadow'];
const plain = v => v === null || (typeof v === 'number' && Number.isFinite(v)) || (typeof v === 'string' && v.length <= 20000);
/** Only the fields the world knows, or null when `from` holds anything else than text and numbers. */
function pick(from, keys) {
  const out = {};
  for (const key of keys) if (from[key] !== undefined) { if (!plain(from[key])) return null; out[key] = from[key]; }
  return out;
}

function voiceUrlFor(joinUrl, land) {
  const port = Number.isInteger(land?.port) && land.port >= 1 && land.port <= 65535 ? land.port : null;
  if (typeof joinUrl === 'string' && /^byond:\/\/[^/\s]+:\d+$/i.test(joinUrl)) {
    try {
      const u = new URL(joinUrl);
      const fallbackPort = Number(u.port);
      const chosenPort = port ?? (Number.isInteger(fallbackPort) && fallbackPort >= 1 && fallbackPort <= 65535 ? fallbackPort : null);
      if (u.hostname && chosenPort) return `byond://${u.hostname}:${chosenPort}`;
    } catch { /* fall through */ }
  }
  return port ? `byond://127.0.0.1:${port}` : null;
}

/** The world's arguments for what a player sent, or null when it isn't a play request. */
export function playRequest(body) {
  const { op, inputs } = body ?? {};
  if (op === 'join') {
    if (body?.job !== undefined && (typeof body.job !== 'string' || !body.job.trim() || body.job.length > 64)) return null;
    return body?.job ? { op, job: body.job.trim() } : { op };
  }
  if (['start', 'stop', 'setup', 'commands', 'carried', 'voice_detach'].includes(op)) return { op };
  if (op === 'voice_attach') {
    if (typeof body?.key !== 'string' || !VOICE_KEY.test(body.key) || body?.age !== 1) return null;
    return { op, key: body.key, age: 1 };
  }
  if (op === 'dances') return typeof body.name === 'string' && body.name && body.name.length <= 64 ? { op, name: body.name } : { op };
  if (op === 'menu') { const at = pick(body, ['id', 'x', 'y']); return at && { op, ...at }; }
  if (op !== 'input' || !Array.isArray(inputs) || !inputs.length || inputs.length > 12) return null;
  const rows = inputs.map(row => {
    const keys = typeof row?.do === 'string' && Object.hasOwn(INPUTS, row.do) ? INPUTS[row.do] : null, fields = keys && pick(row, keys);
    return fields && { do: row.do, ...fields };
  });
  return rows.every(Boolean) ? { op, inputs: rows, ...(body.wait === 1 && { wait: 1 }) } : null;
}

/** Milliseconds between two looks for each of `busy` viewers of a land that takes `rate` requests a second: the rest is for what they do. */
export const spacing = (busy, rate = 200) => Math.max(FRAME_MS, busy * 1000 / (0.6 * rate));

/** What a land is asked for a person's choice of the tilted view: nothing while they have made none, so the map decides. */
const tiltArg = tilt => tilt === null ? {} : { tilt: tilt ? 1 : 0 };

/**
 * One person's live view. The page keeps several requests open, and each is answered with one
 * frame, so frames keep coming however long an answer travels. A frame is only read from the
 * world while a request waits for it: a slow connection gets fewer, never late ones.
 */
class Viewer {
  constructor(app, gameEntry, user, slot, before, { device = null, fresh = false, ask = false, tilt = null } = {}) {
    // The world keeps one watch for each person, so their last view has to finish first.
    Object.assign(this, { app, gameId: gameEntry.id, gameConfig: gameEntry.config, game: gameEntry.game,
      before: before?.ran, ran: null, user, slot, device, fresh, tilt, asks: ask, at: slot, tried: 0, id: randomBytes(16).toString('hex'), number: 0, unread: new Map(), waiting: [], running: false,
      playing: false, moved: Date.now(), land: null, watch: null, icons: [], sent: new Set(), maskSource: null, sentMaskSets: new Set(), polled: 0, used: Date.now(), closed: false });
  }

  /** Orders awake lands so active gameplay worlds are probed ahead of a lobby land. */
  #orderedLands(lands) {
    const lobbyId = this.gameConfig.lobby_land;
    const isLobby = l => (lobbyId && l.id === lobbyId) || (typeof l.kind === 'string' && /_LOBBY$/i.test(l.kind));
    const front = [], back = [];
    for (const land of lands) (isLobby(land) ? back : front).push(land);
    return back.length ? [...front, ...back] : lands;
  }

  /** Resolves an `elsewhere` target (region id or loopback port) against awake or declared group lands. */
  async #resolveRedirect(dest, awake, tried) {
    if (dest === null || dest === undefined) return null;
    const wanted = String(dest).trim();
    if (!wanted) return null;
    const match = l => !tried.has(l.id) && (l.id === wanted || String(l.port) === wanted);
    const live = awake.find(match);
    if (live) return live;
    if (typeof this.game.allLands === 'function') {
      const all = await this.game.allLands();
      return all.find(match) ?? null;
    }
    return null;
  }

  /** The character in one slot, or with none the one being played, in whichever land holds them. */
  async #look(slot, prefer = null) {
    const baseArgs = { discord: this.user, ...(this.device && { device: this.device }), ...(slot ? { slot } : {}), ...tiltArg(this.tilt) };
    const awake = this.#orderedLands(await this.game.lands()), tried = new Set();
    let last = new GameError('absent');
    let target = null, transfer = false, idx = 0;
    if (prefer !== null) {
      target = await this.#resolveRedirect(prefer, awake, tried);
      if (!target) throw new GameError('waking');
      transfer = true;
    }
    while (!this.closed) {
      let land = target;
      target = null;
      if (!land) {
        transfer = false;
        while (idx < awake.length && tried.has(awake[idx].id)) idx++;
        if (idx >= awake.length) break;
        land = awake[idx++];
      }
      tried.add(land.id);
      const args = transfer ? { ...baseArgs, transfer: 1 } : baseArgs;
      try {
        const got = await this.game.frame(land.port, args);
        this.land = land; this.watch = got.watch; this.at = slot;
        return got.frame;
      } catch (error) {
        if (['not_found', 'unconfigured', 'banned'].includes(error.code)) throw error;
        if (error.code === 'elsewhere') {
          const next = await this.#resolveRedirect(error.message, awake, tried);
          if (next) { target = next; transfer = true; continue; }
          throw new GameError('waking');
        }
        if (transfer && ['offline', 'no_reply'].includes(error.code)) throw new GameError('waking');
        // One land that doesn't answer must not hide a character who is in another.
        if (error.code !== 'absent' && last.code === 'absent') last = error;
      }
    }
    throw last;
  }

  /** Character setup for a new character, in the land the world directory names for it. */
  async #enter(prefer = null) {
    const args = { discord: this.user, new: 1, ...(this.device && { device: this.device }), ...(this.asks && { ask: 1 }) };
    const lands = await this.game.lands(), tried = new Set();
    const matchAwake = dest => {
      const wanted = String(dest ?? '').trim();
      return wanted ? lands.find(l => !tried.has(l.id) && (l.id === wanted || String(l.port) === wanted)) : null;
    };
    let last = new GameError('offline');
    let next = prefer ? matchAwake(prefer) : lands[0];
    if (prefer && !next) throw new GameError('asleep');
    while (next && !this.closed) {
      tried.add(next.id);
      const land = next;
      next = lands.find(l => !tried.has(l.id));
      try {
        const got = await this.game.frame(land.port, args);
        this.land = land; this.watch = got.watch;
        return got.frame;
      } catch (error) {
        if (error.code === 'elsewhere') {
          next = matchAwake(error.message);
          last = new GameError('asleep');
        } else if (SAID.has(error.code) || error.code === 'unconfigured') throw error;
        else if (error.code !== 'absent' || last.code === 'offline') last = error;
      }
    }
    throw last;
  }

  /** The slot that was picked. With none, the character being played, or else the first saved one. */
  async #find(prefer = null) {
    this.tried = Date.now();
    if (this.slot) return this.#look(this.slot, prefer);
    if (prefer !== null) return this.#look(null, prefer);
    let last = new GameError('absent');
    const slots = this.gameConfig.slots.length ? [null, ...this.gameConfig.slots] : [null];
    for (const slot of slots) {
      try { return await this.#look(slot); } catch (error) {
        if (['not_found', 'unconfigured', 'banned', 'waking'].includes(error.code)) throw error;
        if (last.code === 'absent') last = error;
      }
    }
    throw last;
  }

  /** Milliseconds between two looks. Everyone watching one land shares what it can spare. */
  #pace() {
    if (!this.playing && Date.now() - this.moved > LIVELY_MS) return QUIET_MS;
    let busy = 0;
    for (const v of this.app.viewers.values()) if (v.running && v.gameId === this.gameId && v.land?.id === this.land?.id) busy++;
    return spacing(busy, this.game.rate?.(this.land?.port));
  }

  async #read() {
    const wait = this.polled + this.#pace() - Date.now();
    if (wait > 0) await new Promise(r => setTimeout(r, wait));
    this.polled = Date.now();
    if (!this.land) return this.fresh ? this.#enter() : this.#find();
    if (!this.slot && this.at && Date.now() - this.tried > REJOIN_MS) {
      this.tried = Date.now();
      try { return await this.#look(null); } catch { /* still playing none: keep watching this one */ }
    }
    try {
      return (await this.game.frame(this.land.port, { discord: this.user, watch: this.watch, ...(this.at ? { slot: this.at } : {}), ...tiltArg(this.tilt) })).frame;
    } catch (error) {
      // Travelled, logged off, or the land restarted: look for them again.
      this.land = this.watch = null;
      if (error.code === 'elsewhere') {
        return this.fresh ? this.#enter(error.message) : this.#find(error.message);
      }
      if (this.fresh) throw error;
      // Another of their characters takes the view. With none left, the page says who died.
      return this.#find().catch(e => { throw error.code === 'died' && e.code === 'absent' ? error : e; });
    }
  }

  async #landRoot() {
    const nested = path.join(this.gameConfig.group_root, this.land.id);
    if (!this.gameConfig.single_world) return nested;
    try { if ((await stat(nested)).isDirectory()) return nested; } catch { /* single checkout directly at group_root */ }
    return this.gameConfig.group_root;
  }

  async #assetRoots() {
    const primary = await this.#landRoot();
    const fallbackRoot = this.gameConfig.repo_root ?? (this.gameId === this.app.defaultGameId ? this.app.repoRoot : null);
    const out = [primary];
    if (this.gameConfig.single_world && !out.includes(this.gameConfig.group_root)) out.push(this.gameConfig.group_root);
    if (fallbackRoot && !out.includes(fallbackRoot)) out.push(fallbackRoot);
    return out;
  }

  async #loadIcon(roots, row) {
    if (row?.base64) return this.app.files.load(roots[0], row, this.gameConfig.icon_dirs);
    for (const root of roots) {
      const icon = await this.app.files.load(root, row, this.gameConfig.icon_dirs);
      if (icon) return icon;
    }
    return null;
  }

  async #answer(frame) {
    if (frame.reset) { this.icons = []; this.sent.clear(); this.sentMaskSets.clear(); }
    const roots = await this.#assetRoots(), sprites = [];
    for (const row of frame.icons) this.icons.push(await this.#loadIcon(roots, row));
    const wanted = frame.appearances.map(a => [a?.icon, a?.icon_state]);
    for (const set of frame.particles ?? []) for (const [icon] of set.icons ?? []) for (const [state] of set.states ?? []) wanted.push([icon, state]);
    for (const [number, state] of wanted) {
      const icon = number && this.icons[number - 1], key = `${number}\n${state}`;
      if (!icon || this.sent.has(key)) continue;
      this.sent.add(key);
      const sprite = spriteOf(icon, number, state);
      if (sprite) sprites.push(sprite);
    }
    if (frame.reset) { this.masked = this.built = false; this.maskSource = null; }
    let masks;
    const wantMaskSource = typeof frame.limb_masks === 'string' && frame.limb_masks ? frame.limb_masks : MASKS;
    if (frame.limbs && (!this.masked || this.maskSource !== wantMaskSource)) {
      const icon = await this.#loadIcon(roots, { source: wantMaskSource });
      this.masked = true;
      this.maskSource = wantMaskSource;
      if (icon) masks = MASK_STATES.map(state => icon.findState(state) && spriteOf(icon, 0, state)).filter(Boolean);
    }
    let maskSets;
    if (frame.mask_sets && typeof frame.mask_sets === 'object' && !Array.isArray(frame.mask_sets)) {
      for (const [setKey, source] of Object.entries(frame.mask_sets)) {
        if (this.sentMaskSets.has(setKey) || typeof source !== 'string' || !source) continue;
        const icon = await this.#loadIcon(roots, { source });
        this.sentMaskSets.add(setKey);
        if (!icon) continue;
        const list = MASK_STATES.map(state => icon.findState(state) && spriteOf(icon, 0, state)).filter(Boolean);
        if (list.length) (maskSets ??= {})[setKey] = list;
      }
    }
    let bricks;
    if (frame.walls && !this.built) {
      const icon = await this.#loadIcon(roots, { source: WALLS });
      this.built = true;
      if (icon) bricks = icon.states.map(({ name }) => spriteOf(icon, 0, name)).filter(Boolean);
    }
    const { icons, limb_masks: _lm, mask_sets: _ms, ...scene } = frame, { play } = scene, land = this.land.id;
    this.playing = Boolean(frame.playing);
    if (!frame.lobby) this.fresh = false; // the character is made: from now on it is watched like any other
    for (const [name, [source, state]] of Object.entries(play?.pictures ?? {})) {
      this.app.pictures.set(`${this.gameId}/${land}/${name}`, { roots, source, state, iconDirs: this.gameConfig.icon_dirs });
    }
    delete play?.pictures;
    const windowBase = this.gameId === this.app.defaultGameId ? `/window/${land}/` : `/window/${this.gameId}/${land}/`;
    for (const page of Object.values(play?.pages ?? {})) page.html = pageForFrame(page.html, windowBase, '/game-page.js');
    return { number: ++this.number, game: this.gameId, land, ...scene, sprites, ...(masks && { masks }), ...(maskSets && { mask_sets: maskSets }), ...(bricks && { bricks }) };
  }

  /** Reads frames for as long as a request waits for one. */
  async #run() {
    this.running = true;
    try {
      await this.before;
      this.before = null;
      while (this.waiting.length && !this.closed) {
        const frame = await this.#read();
        if (!frame) continue;
        this.moved = Date.now();
        const answer = await this.#answer(frame);
        this.unread.set(answer.number, answer);
        this.unread.delete(answer.number - UNREAD);
        this.waiting.shift()?.(answer);
      }
    } catch (error) {
      for (const give of this.waiting.splice(0)) give(error);
    } finally { this.running = false; }
  }

  /** The answer to a page that has every frame up to `got`: the one it says it lost, or the next one that is new. */
  async next(got, lost, res) {
    this.used = Date.now();
    for (const number of this.unread.keys()) if (number <= got) this.unread.delete(number);
    if (lost && this.unread.has(lost)) return this.unread.get(lost);
    if (lost && lost <= this.number) return { restart: true }; // too old: the page starts again
    const answer = await new Promise(resolve => {
      const leave = () => { this.waiting = this.waiting.filter(w => w !== give); resolve({ same: true }); };
      const timer = setTimeout(leave, HOLD_MS), give = value => { clearTimeout(timer); res.off('close', leave); resolve(value); };
      res.on('close', leave);
      this.waiting.push(give);
      if (!this.running) this.ran = this.#run();
    });
    this.used = Date.now();
    if (answer instanceof Error) throw answer;
    return answer;
  }

  /** Ends the view, and every request still waiting on it. */
  close() {
    this.closed = true;
    this.app.voiceGateway?.closeForView(this.id);
    for (const give of this.waiting.splice(0)) give({ same: true });
  }

  /** Passes what a player did to the land their character is in. */
  async play(ask) {
    this.used = Date.now();
    if (!this.land) throw new GameError('absent');
    return this.game.play(this.land.port, { discord: this.user, watch: this.watch, ...ask });
  }
}

async function loadOptionalPlugin(spec, fallbackPath) {
  if (spec === false || spec === null) return null;
  const target = typeof spec === 'string' && spec.trim() ? spec.trim() : fallbackPath;
  if (!target) return null;
  if (target.startsWith('file://')) {
    try { await stat(fileURLToPath(target)); } catch (err) { if (err?.code === 'ENOENT' || err?.code === 'ENOTDIR') return null; throw err; }
    return import(target);
  }
  const resolved = path.resolve(target);
  try { await stat(resolved); } catch (err) { if (err?.code === 'ENOENT' || err?.code === 'ENOTDIR') return null; throw err; }
  return import(pathToFileURL(resolved).href);
}

async function readStaticDir(dir) {
  const names = await readdir(dir);
  const out = [];
  for (const name of names) {
    const file = path.join(dir, name);
    const info = await stat(file);
    if (info.isFile()) out.push([name, await readFile(file), path.extname(name)]);
  }
  return out;
}

export async function createApp(raw, options = {}) {
  const {
    game,
    profileOrigin,
    discord = null,
    decodeDmi: customDecodeDmi = null,
    ingameRender = null,
    planners: customPlanners = undefined,
    hotel: customHotel = undefined,
    mtgpocket: customMtgpocket = undefined,
    voiceTokenResolver = null,
    voiceFetch = undefined,
    repoRoot = path.join(HERE, '..', '..'),
    ...configDefaults
  } = options;
  const rawInput = customDecodeDmi && raw?.devtools === undefined ? { ...raw, devtools: 'devtools' } : raw;
  const config = checkConfig(rawInput, { ...configDefaults, ...(profileOrigin !== undefined && { profileOrigin }) });
  const key = publicKey(config.public_key);
  const oauth = discord ?? new DiscordOAuth(config.application_id, { userAgent: config.user_agent });
  const profileBase = config.profile_origin;
  const radioMusicBase = config.radio_music_origin;
  const devtools = path.resolve(config.devtools);
  const decodeDmi = customDecodeDmi ?? (await import(pathToFileURL(path.join(devtools, 'src', 'dmi.js')))).decodeDmi;
  const pluginBase = config.plugin_dir ? path.resolve(config.plugin_dir) : HERE;
  const modeDefaults = { defaultTguiDir: config.default_tgui_dir, defaultTguiRegex: config.default_tgui_regex };
  const fileModes = {};
  if (config.modes_file) {
    let rawModesText = null;
    try { rawModesText = await readFile(path.resolve(config.modes_file), 'utf8'); } catch (err) {
      if (err?.code !== 'ENOENT' && err?.code !== 'ENOTDIR') throw err;
    }
    if (rawModesText !== null) {
      const parsedFile = JSON.parse(rawModesText.replace(/^\ufeff/, ''));
      const source = parsedFile && typeof parsedFile === 'object' && !Array.isArray(parsedFile)
        ? (parsedFile.modes && typeof parsedFile.modes === 'object' && !Array.isArray(parsedFile.modes) ? parsedFile.modes : parsedFile)
        : null;
      if (!source) throw new Error('modes_file must contain a JSON object');
      for (const [id, entry] of Object.entries(source)) fileModes[id] = checkModeEntry(id, entry, modeDefaults);
    }
  }
  const mergedConfigs = new Map();
  for (const [id, gameConfig] of Object.entries(config.games)) {
    mergedConfigs.set(id, { ...gameConfig, kind: 'live', href: null });
  }
  for (const [id, modeConfig] of Object.entries(config.modes)) {
    if (!mergedConfigs.has(id)) mergedConfigs.set(id, modeConfig);
  }
  for (const [id, modeConfig] of Object.entries(fileModes)) {
    if (!mergedConfigs.has(id)) mergedConfigs.set(id, modeConfig);
  }
  const wantsPlanners = [...mergedConfigs.values()].some(g => g.kind === 'live' && g.planners);
  const plannersPlugin = customPlanners === false || customPlanners === null
    ? null
    : customPlanners ?? (wantsPlanners ? await loadOptionalPlugin(config.planners_module, path.join(pluginBase, 'planners.mjs')) : null);
  const games = new Map();
  const modes = new Map();
  for (const [id, entryConfig] of mergedConfigs) {
    if (entryConfig.kind === 'live') {
      const instance = game ?? new Game(entryConfig.group_root, { singleWorld: entryConfig.single_world, tokenFile: entryConfig.token_file });
      const planners = entryConfig.planners && plannersPlugin?.Planners && plannersPlugin?.planRequest
        ? new plannersPlugin.Planners(instance, entryConfig.group_root)
        : null;
      const entry = { id, config: entryConfig, game: instance, planners, tguiRegex: new RegExp(entryConfig.tgui_regex) };
      games.set(id, entry);
      modes.set(id, entry);
    } else {
      const statusReader = entryConfig.group_root ? (game ?? new Game(entryConfig.group_root)) : null;
      modes.set(id, { id, config: entryConfig, game: statusReader, planners: null });
    }
  }
  const defaultGameId = Object.keys(config.games)[0];
  const defaultEntry = games.get(defaultGameId);
  const byondClient = await loadByondClient(config, repoRoot);
  const appTitle = config.app_name ?? defaultEntry.config.name ?? DEFAULT_GAME_NAME;
  const app = { config, games, modes, defaultGameId, repoRoot, game: defaultEntry.game, files: new IconFiles(decodeDmi),
    viewers: new Map(), // `${user}:${gameId}` -> their one view for that game
    pictures: new Map() }; // `${gameId}/${land}/${name}` -> {roots, source, state, iconDirs}
  const { viewers } = app;
  const viewerKey = (user, gameId) => `${user}:${gameId}`;
  const viewerFor = (user, viewId) => {
    if (!viewId) return null;
    for (const v of viewers.values()) if (v.user === user && v.id === viewId) return v;
    return null;
  };
  const planning = new Set(), verifying = new Set();
  const signInHtml = next => `<div id="signin" class="notice" hidden><h2>Sign in with Discord</h2><p id="signin-said">Sign in with your Discord account to use this page in a browser.</p><p><a id="signin-link" href="/auth/login?next=${encodeURIComponent(next)}">Sign in with Discord</a></p></div>`;
  const renderBody = ingameRender !== null
    ? (Buffer.isBuffer(ingameRender) ? ingameRender : Buffer.from(String(ingameRender)))
    : await readFile(path.join(devtools, 'src', 'ingame-render.js'));
  const statics = { '/ingame-render.js': { body: renderBody, type: '.js' } };
  for (const dir of [path.join(HERE, 'public'), ...config.public_dirs.map(d => path.resolve(d))]) {
    let entries;
    try { entries = await readStaticDir(dir); } catch (err) { if (err?.code === 'ENOENT' || err?.code === 'ENOTDIR') continue; throw err; }
    for (const [name, body, ext] of entries) statics['/' + (name === 'index.html' ? '' : name)] = { body, type: ext };
  }
  const hotelPlugin = !config.hotel || customHotel === false || customHotel === null
    ? null
    : typeof customHotel === 'function'
      ? { Hotel: customHotel }
      : (customHotel ?? await loadOptionalPlugin(config.hotel_module, path.join(pluginBase, 'hotel.mjs')));
  const hotelDirPath = config.hotel_dir ? path.resolve(config.hotel_dir) : path.join(pluginBase, 'hotel');
  let hotelEntries = null;
  if (config.hotel && hotelPlugin?.Hotel) {
    try { hotelEntries = await readStaticDir(hotelDirPath); } catch (err) { if (err?.code !== 'ENOENT' && err?.code !== 'ENOTDIR') throw err; }
  }
  const hotelRoot = config.hotel_root ?? config.group_root;
  const hotelGame = config.hotel && hotelPlugin?.Hotel && hotelEntries
    ? (game ?? (hotelRoot === config.group_root ? app.game : new Game(hotelRoot)))
    : null;
  const hotel = hotelGame
    ? new hotelPlugin.Hotel(hotelGame, app.files, config.hotel, path.join(hotelRoot, config.hotel))
    : null;
  if (hotel && hotelEntries) {
    for (const [name, body, ext] of hotelEntries) statics['/hotel/' + (name === 'index.html' ? '' : name)] = { body, type: ext };
    if (!modes.has('hotel')) {
      modes.set('hotel', {
        id: 'hotel',
        config: {
          name: config.hotel_name,
          description: config.hotel_description,
          category: config.hotel_category,
          kind: 'page',
          href: '/hotel/',
          group_root: hotelRoot,
          join_url: null,
          slots: [],
          planners: false,
        },
        game: hotelGame,
        planners: null,
      });
    }
  }
  const mtgPlugin = !config.mtgpocket || customMtgpocket === false || customMtgpocket === null
    ? null
    : typeof customMtgpocket === 'function'
      ? { MtgGateway: customMtgpocket }
      : (customMtgpocket ?? await loadOptionalPlugin(config.mtgpocket_module, path.join(pluginBase, 'mtg.mjs')));
  let mtgGateway = null;
  if (config.mtgpocket && mtgPlugin?.MtgGateway) {
    let sidecarToken = config.mtgpocket.sidecar_token || '';
    if (!sidecarToken && config.mtgpocket.sidecar_token_file) {
      sidecarToken = (await readFile(config.mtgpocket.sidecar_token_file, 'utf8')).trim();
    }
    const cacheDir = config.mtgpocket.cache_dir ?? path.join(config.group_root, 'mtgpocket-card-cache');
    mtgGateway = new mtgPlugin.MtgGateway({
      sidecarUrl: config.mtgpocket.sidecar_url,
      sidecarToken,
      cacheDir,
      repoRoot,
      appName: config.mtgpocket.name,
      authResolver: req => {
        const who = signedUser(req.headers, config.application_id, key) ?? browserUser(req.headers);
        if (!who) return null;
        if (!config.everyone && !config.servers.includes(who.server) && !config.players.includes(who.user)) return null;
        return { provider: 'discord', user: who.user, server: who.server };
      },
    });
    if (!modes.has('mtgpocket')) {
      modes.set('mtgpocket', {
        id: 'mtgpocket',
        config: {
          name: config.mtgpocket.name,
          description: config.mtgpocket.description,
          category: config.mtgpocket.category,
          kind: 'page',
          href: '/mtg',
          group_root: config.group_root,
          join_url: null,
          slots: [],
          planners: false,
        },
        game: null,
        planners: null,
      });
    }
  }
  for (const at of hotel ? ['/', '/hotel/'] : ['/']) {
    if (!statics[at]) continue;
    let html = statics[at].body.toString('utf8')
      .replace('APPLICATION_ID', config.application_id)
      .replace('<!-- hotel -->', '')
      .replace('<!-- signin -->', signInHtml(at === '/hotel/' ? '/hotel/' : '/'));
    if (at === '/') html = html.replace(/<title>[^<]*<\/title>/i, () => `<title>${escapeHtml(appTitle)}</title>`);
    statics[at].body = Buffer.from(html);
  }

  const send = (req, res, status, body, type = 'application/json; charset=utf-8', keep = 'no-store', extraHeaders = null) => {
    let bytes = Buffer.isBuffer(body) ? body : Buffer.from(JSON.stringify(body));
    const headers = { 'Content-Type': type, 'Cache-Control': keep, 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer', ...extraHeaders };
    if (bytes.length > 1024 && !type.startsWith('audio/') && /\bgzip\b/.test(req.headers['accept-encoding'] ?? '')) { bytes = gzipSync(bytes, { level: 4 }); headers['Content-Encoding'] = 'gzip'; }
    res.writeHead(status, { ...headers, 'Content-Length': bytes.length });
    res.end(bytes);
  };

  const redirect = (res, location, setCookie = null) => {
    const headers = { Location: location, 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer', 'Content-Length': 0 };
    if (setCookie) headers['Set-Cookie'] = setCookie;
    res.writeHead(302, headers);
    res.end();
  };

  // Browser sign-in. The session key is only in memory and the Discord token is used once,
  // then forgotten: a restart asks visitors to sign in again.
  const sessionKey = randomBytes(32), oauthStates = new Map(); // state -> { verifier, next, redirectUri, expires }
  const pruneStates = () => { const now = Date.now(); for (const [state, row] of oauthStates) if (row.expires <= now) oauthStates.delete(state); };
  const signSession = data => {
    const body = Buffer.from(JSON.stringify(data)).toString('base64url');
    return `${body}.${createHmac('sha256', sessionKey).update(body).digest('base64url')}`;
  };
  const readSession = headers => {
    const raw = cookieOf(headers, config.session_cookie);
    if (!raw || raw.length > 1024) return null;
    const [body, signature, ...rest] = raw.split('.');
    if (!body || !signature || rest.length) return null;
    const want = createHmac('sha256', sessionKey).update(body).digest('base64url');
    const a = Buffer.from(signature), b = Buffer.from(want);
    if (a.length !== b.length || !timingSafeEqual(a, b)) return null;
    try {
      const data = JSON.parse(Buffer.from(body, 'base64url').toString('utf8'));
      if (data?.v !== 1 || !isId(data.user) || (data.server !== null && !isId(data.server)) || !(data.exp > Date.now() / 1000)) return null;
      return { user: data.user, server: data.server };
    } catch { return null; }
  };
  const browserUser = headers => readSession(headers);
  const oauthOrigin = req => {
    if (config.public_url) return config.public_url;
    const first = value => String(Array.isArray(value) ? value[0] : value ?? '').split(',')[0].trim();
    const host = first(req.headers['x-forwarded-host']) || first(req.headers.host);
    const local = /^(?:localhost|127(?:\.\d{1,3}){3}|\[::1\])(?::\d+)?$/i.test(host);
    const proto = first(req.headers['x-forwarded-proto']).toLowerCase() || (req.socket.encrypted || !local ? 'https' : 'http');
    if (!['http', 'https'].includes(proto) || !/^(?:\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+)(?::\d{1,5})?$/.test(host)) return null;
    try { const url = new URL(`${proto}://${host}`); return url.username || url.password || url.pathname !== '/' ? null : url.origin; } catch { return null; }
  };

  function authLogin(req, res, url) {
    if (req.method !== 'GET') return send(req, res, 405, { error: 'method_not_allowed' });
    const origin = oauthOrigin(req);
    if (!origin) return redirect(res, '/?auth=failed');
    pruneStates();
    if (oauthStates.size >= 1000) return send(req, res, 503, { error: 'busy', message: 'Too many Discord sign-ins are waiting. Try again shortly.' });
    const state = randomBytes(32).toString('base64url'), verifier = randomBytes(48).toString('base64url');
    const challenge = createHash('sha256').update(verifier).digest('base64url');
    const redirectUri = `${origin}/auth/callback`, next = safeNext(url.searchParams.get('next'));
    oauthStates.set(state, { verifier, next, redirectUri, expires: Date.now() + OAUTH_STATE_MS });
    const location = oauth.authorizeUrl({ redirectUri, state, challenge, guilds: !config.everyone && config.servers.length > 0 });
    redirect(res, location, `${config.state_cookie}=${state}; Path=/; Max-Age=${Math.floor(OAUTH_STATE_MS / 1000)}; HttpOnly; Secure; SameSite=Lax`);
  }

  async function authCallback(req, res, url) {
    if (req.method !== 'GET') return send(req, res, 405, { error: 'method_not_allowed' });
    const clear = `${config.state_cookie}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax`;
    const fail = reason => redirect(res, `/?auth=${reason}`, clear);
    const state = url.searchParams.get('state'), cookieState = cookieOf(req.headers, config.state_cookie);
    if (!state || !cookieState) return fail('failed');
    const a = Buffer.from(state), b = Buffer.from(cookieState);
    if (a.length !== b.length || !timingSafeEqual(a, b)) return fail('failed');
    const row = oauthStates.get(state);
    oauthStates.delete(state);
    if (!row || row.expires <= Date.now()) return fail('failed');
    const iss = url.searchParams.get('iss');
    if (iss !== null && iss !== 'https://discord.com') return fail('failed');
    if (url.searchParams.get('error')) return fail(url.searchParams.get('error') === 'access_denied' ? 'cancelled' : 'failed');
    const code = url.searchParams.get('code');
    if (typeof code !== 'string' || !code || code.length > 512) return fail('failed');
    try {
      const token = await oauth.exchange({ code, redirectUri: row.redirectUri, verifier: row.verifier });
      if (!token) return fail('failed');
      const user = await oauth.user(token);
      if (!user) return fail('failed');
      let server = null;
      if (!config.everyone && !config.players.includes(user)) {
        if (!config.servers.length) return fail('not_invited');
        const guilds = await oauth.guilds(token);
        if (!guilds) return fail('failed');
        server = config.servers.find(id => guilds.includes(id)) ?? null;
        if (!server) return fail('not_invited');
      }
      const session = signSession({ v: 1, user, server, exp: Math.floor(Date.now() / 1000) + SESSION_DAYS * 86400 });
      const cookies = [`${config.state_cookie}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax`, `${config.session_cookie}=${session}; Path=/; Max-Age=${SESSION_DAYS * 86400}; HttpOnly; Secure; SameSite=Lax`];
      return redirect(res, row.next, cookies);
    } catch (error) {
      console.error('Discord sign-in failed:', error?.message ?? error);
      return fail('failed');
    }
  }

  function authLogout(req, res) {
    if (req.method !== 'GET' && req.method !== 'POST') return send(req, res, 405, { error: 'method_not_allowed' });
    const who = browserUser(req.headers);
    if (who) voiceGateway?.closeForUser(who.user);
    res.setHeader('Set-Cookie', `${config.session_cookie}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax`);
    if (req.method === 'POST') return send(req, res, 200, { ok: true });
    return redirect(res, '/');
  }

  const nominated = headers => new Set(
    (Array.isArray(headers.connection) ? headers.connection : [headers.connection ?? ''])
      .flatMap(value => String(value).split(','))
      .map(name => name.trim().toLowerCase())
      .filter(Boolean));

  const profilePath = pathname => {
    if (!profileBase) return null;
    const parts = [];
    for (const part of pathname.split('/')) {
      let decoded;
      try { decoded = decodeURIComponent(part); } catch { return null; }
      if (decoded === '.' || decoded === '..') return null;
      parts.push(encodeURIComponent(decoded));
    }
    const safe = parts.join('/');
    return PROFILE_PATHS.test(new URL(safe, profileBase).pathname) ? safe : null;
  };

  /** Public player-record pages and their assets, passed through from configured profileOrigin. */
  function profileProxy(req, res, url) {
    if (!profileBase) return send(req, res, 404, { error: 'not_found' });
    if (req.method !== 'GET' && req.method !== 'HEAD') return send(req, res, 405, { error: 'method_not_allowed' });
    const safePath = profilePath(url.pathname);
    if (safePath === null) return send(req, res, 404, { error: 'not_found' });
    const query = [...url.searchParams].map(([key, value]) =>
      `${encodeURIComponent(key)}=${encodeURIComponent(value)}`).join('&');
    const target = new URL(`${safePath}${query ? `?${query}` : ''}`, profileBase);
    const headers = { host: target.host };
    const skipAsk = nominated(req.headers);
    for (const name of PROFILE_ASK) if (!skipAsk.has(name) && typeof req.headers[name] === 'string') headers[name] = req.headers[name];
    const client = target.protocol === 'https:' ? https : http;
    const upstream = client.request(target, { method: req.method, headers, timeout: 15000 }, answer => {
      const out = {};
      const skipGive = nominated(answer.headers);
      for (const name of PROFILE_GIVE) if (!skipGive.has(name) && answer.headers[name] !== undefined) out[name] = answer.headers[name];
      if (typeof out.location === 'string' && out.location.startsWith(profileBase + '/')) out.location = out.location.slice(profileBase.length);
      answer.on('error', () => res.destroy());
      res.writeHead(answer.statusCode ?? 502, out);
      if (req.method === 'HEAD') { answer.resume(); res.end(); } else answer.pipe(res);
    });
    upstream.on('timeout', () => upstream.destroy(new Error('timed out')));
    upstream.on('error', () => {
      if (!res.headersSent) send(req, res, 502, { error: 'upstream', message: "The player records site isn't answering right now." });
      else res.destroy();
    });
    res.on('close', () => { if (!res.writableEnded) upstream.destroy(); });
    upstream.end();
  }

  /** Allowlisted MP3 radio music proxy locked to /civ13-radio/<file>.mp3 on configured radio_music_origin. */
  function radioMusicProxy(req, res, url) {
    if (!radioMusicBase) return send(req, res, 404, { error: 'not_found' });
    if (req.method !== 'GET' && req.method !== 'HEAD') return send(req, res, 405, { error: 'method_not_allowed' });
    const match = RADIO_MUSIC_ROUTE.exec(url.pathname);
    const file = match ? match[1] : null;
    if (!file || file.includes('..')) return send(req, res, 404, { error: 'not_found' });
    const target = new URL(`/civ13-radio/${file}`, radioMusicBase);
    const headers = { host: target.host };
    const skipAsk = nominated(req.headers);
    for (const name of RADIO_MUSIC_ASK) if (!skipAsk.has(name) && typeof req.headers[name] === 'string') headers[name] = req.headers[name];
    const client = target.protocol === 'https:' ? https : http;
    const upstream = client.request(target, { method: req.method, headers, timeout: 15000 }, answer => {
      const out = { 'x-content-type-options': 'nosniff', 'referrer-policy': 'no-referrer' };
      const skipGive = nominated(answer.headers);
      for (const name of RADIO_MUSIC_GIVE) if (!skipGive.has(name) && answer.headers[name] !== undefined) out[name] = answer.headers[name];
      if (!out['content-type']) out['content-type'] = 'audio/mpeg';
      answer.on('error', () => res.destroy());
      res.writeHead(answer.statusCode ?? 502, out);
      if (req.method === 'HEAD') { answer.resume(); res.end(); } else answer.pipe(res);
    });
    upstream.on('timeout', () => upstream.destroy(new Error('timed out')));
    upstream.on('error', () => {
      if (!res.headersSent) send(req, res, 502, { error: 'upstream', message: "The radio music stream isn't answering right now." });
      else res.destroy();
    });
    res.on('close', () => { if (!res.writableEnded) upstream.destroy(); });
    upstream.end();
  }

  /** A file a game window asks for: a picture it was given, or its own game's allowlisted scripts and styles. */
  async function windowFile(url) {
    const three = /^\/window\/([a-z0-9_-]{1,24})\/([a-z0-9_-]{1,24})\/([\w.-]{1,80})$/.exec(url);
    const two = three ? null : /^\/window\/([a-z0-9_-]{1,24})\/([\w.-]{1,80})$/.exec(url);
    const gameId = three ? three[1] : two ? defaultGameId : null;
    const land = three ? three[2] : two ? two[1] : null;
    const name = three ? three[3] : two ? two[2] : null;
    if (!gameId || !land || !name || name === '.' || name === '..' || name.includes('..')) return null;
    const gameEntry = games.get(gameId);
    if (!gameEntry) return null;
    const picture = app.pictures.get(`${gameId}/${land}/${name}`);
    if (picture) {
      for (const root of picture.roots) {
        const icon = await app.files.load(root, { source: picture.source }, picture.iconDirs);
        if (icon) return { body: pngOf(icon, picture.state), type: 'image/png' };
      }
      return null;
    }
    const fallbackRoot = gameEntry.config.repo_root ?? (gameId === defaultGameId ? repoRoot : null);
    const roots = [
      path.join(gameEntry.config.group_root, land),
      ...(gameEntry.config.single_world ? [gameEntry.config.group_root] : []),
      ...(fallbackRoot ? [fallbackRoot] : []),
    ];
    if (Object.hasOwn(WINDOW_FONTS, name)) {
      for (const root of roots) {
        try { return { body: await readFile(path.join(root, ...WINDOW_FONTS[name].split('/'))), type: { ...TYPES, ...FONT_TYPES }[path.extname(name)] }; } catch { /* not kept there */ }
      }
      return null;
    }
    const match = gameEntry.tguiRegex.exec(name);
    if (!match) return null;
    const fileName = match[1] && match[2] ? `${match[1]}.${match[2]}` : match[0];
    if (!/^[\w.-]{1,80}\.(?:js|css)$/i.test(fileName) || fileName.includes('..')) return null;
    const ext = path.extname(fileName).toLowerCase();
    if (!TYPES[ext]) return null;
    for (const root of roots) {
      try {
        const base = await realpath(path.join(root, ...gameEntry.config.tgui_dir.split('/')));
        const at = await realpath(path.join(base, fileName));
        const rel = path.relative(base, at);
        if (!rel || rel.startsWith('..') || path.isAbsolute(rel) || rel.includes('/') || rel.includes('\\')) continue;
        return { body: await readFile(at), type: TYPES[ext] };
      } catch { /* not kept there */ }
    }
    return null;
  }

  const SOUND_TYPES = { '.ogg': 'audio/ogg', '.mp3': 'audio/mpeg', '.wav': 'audio/wav' };
  const SPRITE_DIRS = new Set([1, 2, 4, 8, 5, 6, 9, 10]);

  /** One state/direction frame of an allowlisted icon file as PNG: /sprite/<game>/<land>?source=...&state=...&dir=... or /sprite/<land>?... */
  async function spriteFile(pathname, searchParams) {
    const three = /^\/sprite\/([a-z0-9_-]{1,24})\/([a-z0-9_-]{1,24})$/.exec(pathname);
    const useThree = three && games.has(three[1]);
    const two = useThree ? null : /^\/sprite\/([a-z0-9_-]{1,24})$/.exec(pathname);
    const gameId = useThree ? three[1] : two ? defaultGameId : null;
    const land = useThree ? three[2] : two ? two[1] : null;
    const source = (searchParams.get('source') ?? '').replaceAll('\\', '/');
    const state = searchParams.get('state') ?? '';
    const rawDir = Number(searchParams.get('dir') ?? 2);
    const dir = SPRITE_DIRS.has(rawDir) ? rawDir : 2;
    if (!gameId || !land || !source || source.length > 160 || source.includes('\0') || !/\.(?:dmi|png)$/i.test(source) || state.length > 64) return null;
    if (source.startsWith('/') || /^[A-Za-z]:/.test(source) || source.split('/').some(part => !part || part === '.' || part === '..')) return null;
    const gameEntry = games.get(gameId);
    if (!gameEntry) return null;
    const lowerSource = source.toLowerCase();
    const allowedIcon = gameEntry.config.icon_dirs.some(prefix => lowerSource.startsWith(`${prefix.toLowerCase()}/`));
    if (!allowedIcon) return null;
    const fallbackRoot = gameEntry.config.repo_root ?? (gameId === defaultGameId ? repoRoot : null);
    const roots = [
      path.join(gameEntry.config.group_root, land),
      ...(gameEntry.config.single_world ? [gameEntry.config.group_root] : []),
      ...(fallbackRoot ? [fallbackRoot] : []),
    ];
    for (const root of roots) {
      const icon = await app.files.load(root, { source }, gameEntry.config.icon_dirs);
      if (!icon) continue;
      const body = pngOf(icon, state, dir);
      if (body) return { body, type: 'image/png' };
    }
    return null;
  }

  /** One of a game's sound files: /sound/<game>/<land>/<path> or legacy /sound/<land>/<path>. */
  async function soundFile(url) {
    let name;
    try { name = decodeURIComponent(url); } catch { return null; }
    const three = /^\/sound\/([a-z0-9_-]{1,24})\/([a-z0-9_-]{1,24})\/([^\\\0]{1,160}\.(?:ogg|mp3|wav))$/i.exec(name);
    const useThree = three && games.has(three[1]);
    const two = useThree ? null : /^\/sound\/([a-z0-9_-]{1,24})\/([^\\\0]{1,160}\.(?:ogg|mp3|wav))$/i.exec(name);
    const gameId = useThree ? three[1] : two ? defaultGameId : null;
    const land = useThree ? three[2] : two ? two[1] : null;
    const file = useThree ? three[3] : two ? two[2] : null;
    if (!gameId || !land || !file || file.startsWith('/') || /^[A-Za-z]:/.test(file) || file.split('/').some(part => !part || part === '.' || part === '..')) return null;
    const gameEntry = games.get(gameId);
    if (!gameEntry) return null;
    const type = SOUND_TYPES[path.extname(file).toLowerCase()] ?? 'application/octet-stream';
    const fallbackRoot = gameEntry.config.repo_root ?? (gameId === defaultGameId ? repoRoot : null);
    const roots = [
      path.join(gameEntry.config.group_root, land),
      ...(gameEntry.config.single_world ? [gameEntry.config.group_root] : []),
      ...(fallbackRoot ? [fallbackRoot] : []),
    ];
    const soundDirs = gameEntry.config.sound_dirs;
    const lowerFile = file.toLowerCase();
    for (const root of roots) {
      for (const dir of soundDirs) {
        const prefix = `${dir.toLowerCase()}/`;
        const rel = lowerFile.startsWith(prefix) ? file.slice(prefix.length) : file;
        if (!rel) continue;
        try {
          const base = await realpath(path.join(root, ...dir.split('/'))), at = await realpath(path.join(base, rel));
          if (at.startsWith(base + path.sep)) return { body: await readFile(at), type };
        } catch { /* not kept there */ }
      }
    }
    return null;
  }

  /** Asks the first land that answers about a player's BYOND account, and waits there for the bot's word. */
  async function verified(who, ask, targetGame = app.game) {
    let last = new GameError('offline');
    for (const { port } of await targetGame.lands()) {
      let got;
      try { got = await targetGame.play(port, { ...who, ...ask }); } catch (error) {
        if (error.code === 'refused' || error.code === 'banned') throw error;
        last = error;
        continue;
      }
      for (const until = Date.now() + VERIFY_MS; got.busy && Date.now() < until;) {
        await new Promise(r => setTimeout(r, 500));
        got = await targetGame.play(port, who);
      }
      return got;
    }
    throw last;
  }

  async function readBody(req, max = MAX_BODY) {
    let text = '';
    for await (const chunk of req) { text += chunk; if (text.length > max) throw new RangeError('body'); }
    return JSON.parse(text || '{}');
  }

  const voiceGateway = config.voice_gateway
    ? new BrowserVoiceGateway(config.voice_gateway, {
      publicUrl: config.public_url,
      authResolver: req => {
        const who = signedUser(req.headers, config.application_id, key) ?? browserUser(req.headers);
        if (!who) return { ok: false, status: 401 };
        if (!config.everyone && !config.servers.includes(who.server) && !config.players.includes(who.user)) {
          return { ok: false, status: 403 };
        }
        return { ok: true, user: who.user, server: who.server };
      },
      viewerResolver: (user, viewId) => viewerFor(user, viewId),
      tokenResolver: voiceTokenResolver,
      ...(voiceFetch && { fetchImpl: voiceFetch }),
    })
    : null;
  app.voiceGateway = voiceGateway;

  async function api(req, res, url) {
    if (req.method === 'GET' && url.pathname === '/api/auth/me') {
      const who = signedUser(req.headers, config.application_id, key) ?? browserUser(req.headers);
      return send(req, res, 200, { signed_in: Boolean(who), user: who?.user ?? null, login: '/auth/login' });
    }
    if (req.method === 'POST' && url.pathname === '/api/auth/logout') {
      const who = browserUser(req.headers);
      if (who) voiceGateway?.closeForUser(who.user);
      res.setHeader('Set-Cookie', `${config.session_cookie}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax`);
      return send(req, res, 200, { ok: true });
    }
    const who = signedUser(req.headers, config.application_id, key) ?? browserUser(req.headers);
    if (!who) return send(req, res, 401, { error: 'signed_out', message: 'Sign in with Discord to use this page, or open it from Discord.', login: '/auth/login' });
    const { user, server } = who;
    if (!config.everyone && !config.servers.includes(server) && !config.players.includes(user)) return send(req, res, 403, { error: 'not_invited', message: "This app isn't open here yet." });
    if (req.method === 'GET' && url.pathname === '/api/voice/config') {
      return send(req, res, 200, voiceGateway ? voiceGateway.publicConfig() : { voice_enabled: false });
    }
    if (req.method === 'GET' && url.pathname === '/api/games') {
      const list = [...games.values()].map(({ id, config: g, planners }) => ({ id, name: g.name, slots: g.slots, planners: Boolean(planners) }));
      return send(req, res, 200, { games: list });
    }
    if (req.method === 'GET' && url.pathname === '/api/modes') {
      const list = await Promise.all([...modes.values()].map(async ({ id, config: m, game: reader, planners }) => {
        const empty = { status: 'unknown', worlds: 0, awake_worlds: 0, players: null };
        const info = reader && typeof reader.summary === 'function' ? await reader.summary().catch(() => empty) : empty;
        return {
          id,
          name: m.name,
          description: m.description ?? '',
          category: m.category ?? '',
          kind: m.kind,
          slots: m.kind === 'live' ? m.slots : [],
          planners: m.kind === 'live' && Boolean(planners),
          href: m.kind === 'page' ? m.href : null,
          join_url: m.join_url ?? null,
          status: info.status ?? 'unknown',
          worlds: Number.isInteger(info.worlds) ? info.worlds : 0,
          awake_worlds: Number.isInteger(info.awake_worlds) ? info.awake_worlds : 0,
          players: Number.isInteger(info.players) ? info.players : null,
          primary: id === defaultGameId,
        };
      }));
      return send(req, res, 200, { app_name: appTitle, default_mode: defaultGameId, voice_enabled: Boolean(voiceGateway), byond_client: byondClient, modes: list });
    }
    if (hotel && url.pathname.startsWith('/api/hotel/')) {
      return send(req, res, ...await hotel.answer(user, req.method, url, max => readBody(req, max), res));
    }
    if (req.method === 'POST' && url.pathname === '/api/watch') {
      let slot, fresh, ask, tilt, gameId;
      try { ({ slot = null, fresh = false, ask = false, tilt = null, game: gameId = defaultGameId } = await readBody(req)); } catch { return send(req, res, 400, { error: 'bad_request' }); }
      if (typeof gameId !== 'string' || !games.has(gameId)) return send(req, res, 400, { error: 'bad_request' });
      if (slot !== null && !(Number.isInteger(slot) && slot >= 1 && slot <= 16)) return send(req, res, 400, { error: 'bad_request' });
      const gameEntry = games.get(gameId), key_ = viewerKey(user, gameId);
      for (const [id, v] of viewers) if (Date.now() - v.used > IDLE_MS) { v.close(); viewers.delete(id); }
      if (!viewers.has(key_) && viewers.size >= MAX_VIEWERS) return send(req, res, 503, { error: 'full', message: 'Too many people are watching. Try again later.' });
      const before = viewers.get(key_), viewer = new Viewer(app, gameEntry, user, slot, before, { device: deviceOf(req.headers, config.device_cookie), fresh: fresh === true, ask: ask === true, tilt: typeof tilt === 'boolean' ? tilt : null });
      before?.close(); // opened again somewhere else
      viewers.set(key_, viewer);
      return send(req, res, 200, { view: viewer.id, game: gameId });
    }
    if (req.method === 'GET' && url.pathname === '/api/frame') {
      const viewer = viewerFor(user, url.searchParams.get('view'));
      if (!viewer) return send(req, res, 410, { error: 'ended', message: 'This view was opened somewhere else or timed out.' });
      try {
        return send(req, res, 200, await viewer.next(Number(url.searchParams.get('got')) || 0, Number(url.searchParams.get('lost')) || 0, res));
      } catch (error) {
        if (!(error instanceof GameError)) throw error;
        return send(req, res, 200, { waiting: error.code, message: (SAID.has(error.code) && error.message) || (MESSAGES[error.code !== 'absent' ? error.code : viewer.fresh ? 'absent_new' : viewer.slot ? 'absent_slot' : 'absent'] ?? MESSAGES.offline) });
      }
    }
    if (req.method === 'POST' && url.pathname === '/api/tilt') {
      let body;
      try { body = await readBody(req); } catch { return send(req, res, 400, { error: 'bad_request' }); }
      const viewer = viewerFor(user, body?.view);
      if (!viewer) return send(req, res, 410, { error: 'ended', message: 'This view was opened somewhere else or timed out.' });
      viewer.tilt = body.tilt === true;
      return send(req, res, 200, { tilt: viewer.tilt });
    }
    if (req.method === 'POST' && url.pathname === '/api/play') {
      let body, ask = null;
      try { body = await readBody(req, MAX_PLAY); ask = playRequest(body); } catch { /* refused below */ }
      if (!ask) return send(req, res, 400, { error: 'bad_request' });
      const viewer = viewerFor(user, body.view);
      if (!viewer) return send(req, res, 410, { error: 'ended', message: 'This view was opened somewhere else or timed out.' });
      try {
        const answer = await viewer.play(ask);
        if (ask.op === 'voice_attach' && answer && !answer.error) {
          const voiceUrl = voiceUrlFor(viewer.gameConfig.join_url, viewer.land);
          return send(req, res, 200, { ...answer, ...(voiceUrl && { voice_url: voiceUrl }) });
        }
        return send(req, res, 200, answer);
      } catch (error) {
        if (!(error instanceof GameError)) throw error;
        return send(req, res, 200, { error: error.code, message: SAID.has(error.code) && error.message || MESSAGES[error.code] || MESSAGES.offline });
      }
    }
    if (req.method === 'POST' && url.pathname === '/api/verify') {
      let name, check, gameId;
      try { ({ name = null, check = false, game: gameId = defaultGameId } = await readBody(req)); } catch { return send(req, res, 400, { error: 'bad_request' }); }
      if (typeof gameId !== 'string' || !games.has(gameId)) return send(req, res, 400, { error: 'bad_request' });
      if (name !== null && !(typeof name === 'string' && name.length <= 64)) return send(req, res, 400, { error: 'bad_request' });
      if (verifying.has(user)) return send(req, res, 409, { error: 'busy', message: 'Your last request is still running.' });
      if (name !== null) verifying.add(user);
      try {
        const device = deviceOf(req.headers, config.device_cookie);
        return send(req, res, 200, await verified({ discord: user, op: 'verify' }, name === null ? {} : { name, check: check ? 1 : 0, ...(device && { device }) }, games.get(gameId).game));
      } catch (error) {
        if (!(error instanceof GameError)) throw error;
        return send(req, res, 200, { error: error.code, message: SAID.has(error.code) && error.message || MESSAGES.offline });
      } finally { if (name !== null) verifying.delete(user); }
    }
    if (req.method === 'POST' && url.pathname === '/api/translate') {
      if (!config.translator_url) return send(req, res, 503, { error: 'unconfigured', message: 'Translation is not configured for this server.' });
      let rawText = '';
      try {
        for await (const chunk of req) {
          rawText += chunk;
          if (Buffer.byteLength(rawText, 'utf8') > MAX_TRANSLATE_BODY) return send(req, res, 413, { error: 'too_large', message: 'Translation request is too large.' });
        }
      } catch {
        return send(req, res, 400, { error: 'bad_request' });
      }
      let body;
      try { body = JSON.parse(rawText || '{}'); } catch { return send(req, res, 400, { error: 'bad_request' }); }
      const text = typeof body?.text === 'string' ? body.text.trim() : '';
      const target = typeof body?.target === 'string' ? body.target.trim().toLowerCase() : '';
      const rawSource = typeof body?.source === 'string' ? body.source.trim().toLowerCase() : '';
      if (!text || !LANG_CODE.test(target)) return send(req, res, 400, { error: 'bad_request' });
      if (text.length > MAX_TRANSLATE_TEXT) return send(req, res, 413, { error: 'too_large', message: 'Text is too long to translate.' });
      if (rawSource && rawSource !== 'auto' && !LANG_CODE.test(rawSource)) return send(req, res, 400, { error: 'bad_request' });
      const payload = { text, target, ...(rawSource && rawSource !== 'auto' ? { source: rawSource } : {}) };
      try {
        const upstream = await fetch(`${config.translator_url}/translate`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
          signal: AbortSignal.timeout(TRANSLATE_TIMEOUT_MS),
        });
        if (!upstream.ok) return send(req, res, 502, { error: 'upstream', message: 'The translator service refused the request.' });
        const replyText = await upstream.text();
        if (replyText.length > MAX_TRANSLATE_REPLY) return send(req, res, 502, { error: 'upstream', message: 'The translator reply was too large.' });
        let parsed;
        try { parsed = JSON.parse(replyText); } catch { return send(req, res, 502, { error: 'upstream', message: 'Invalid translator reply.' }); }
        if (!parsed || typeof parsed.translation !== 'string') return send(req, res, 502, { error: 'upstream', message: 'Invalid translator reply.' });
        const source = typeof parsed.source === 'string' && LANG_CODE.test(parsed.source.toLowerCase()) ? parsed.source.toLowerCase() : (rawSource && rawSource !== 'auto' ? rawSource : 'und');
        return send(req, res, 200, { source, translation: parsed.translation });
      } catch {
        return send(req, res, 502, { error: 'upstream', message: "The translator service isn't answering right now." });
      }
    }
    if (req.method === 'POST' && url.pathname === '/api/plan') {
      let rawBody;
      try { rawBody = await readBody(req, MAX_DESIGN); } catch { return send(req, res, 400, { error: 'bad_request', message: 'That design is too big for one sheet.' }); }
      const gameId = rawBody?.game ?? defaultGameId;
      if (typeof gameId !== 'string' || !games.has(gameId)) return send(req, res, 400, { error: 'bad_request' });
      const planners = games.get(gameId).planners;
      if (!planners || !plannersPlugin?.planRequest) return send(req, res, 403, { error: 'forbidden', message: "Planners aren't available for this game." });
      const ask = plannersPlugin.planRequest(rawBody);
      if (!ask) return send(req, res, 400, { error: 'bad_request', message: 'That design is too big for one sheet.' });
      if (planning.has(user)) return send(req, res, 409, { error: 'busy' });
      planning.add(user);
      try {
        return send(req, res, 200, await planners.answer(ask));
      } catch (error) {
        if (!(error instanceof GameError)) throw error;
        return send(req, res, 200, { error: error.code, message: error.code !== 'absent' && MESSAGES[error.code] || MESSAGES.offline });
      } finally { planning.delete(user); }
    }
    return send(req, res, 404, { error: 'not_found' });
  }

  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://localhost');
    if (url.pathname === '/auth/login') return authLogin(req, res, url);
    if (url.pathname === '/auth/callback') return authCallback(req, res, url).catch(error => {
      console.error('Discord sign-in failed:', error?.message ?? error);
      if (!res.headersSent) redirect(res, '/?auth=failed');
      else res.destroy();
    });
    if (url.pathname === '/auth/logout') return authLogout(req, res);
    const file = req.method === 'GET' && Object.hasOwn(statics, url.pathname) ? statics[url.pathname] : null;
    if (file && url.pathname === '/' && !deviceOf(req.headers, config.device_cookie)) {
      res.setHeader('Set-Cookie', `${config.device_cookie}=${randomBytes(16).toString('hex')}; Path=/; Max-Age=${DEVICE_DAYS * 86400}; HttpOnly; Secure; SameSite=None; Partitioned`);
    }
    if (file) return send(req, res, 200, file.body, TYPES[file.type]);
    if (PROFILE_PATHS.test(url.pathname)) return profileProxy(req, res, url);
    if (url.pathname.startsWith('/radio-music/')) return radioMusicProxy(req, res, url);
    if (req.method === 'GET' && url.pathname.startsWith('/plan/')) {
      return (async () => {
        for (const entry of games.values()) {
          if (!entry.planners) continue;
          const png = await entry.planners.picture(url.pathname);
          if (png) return send(req, res, 200, png, 'image/png');
        }
        return send(req, res, 404, { error: 'not_found' });
      })();
    }
    if (req.method === 'GET' && url.pathname.startsWith('/window/')) {
      return windowFile(url.pathname).then(file => file ? send(req, res, 200, file.body, file.type, 'no-store', { 'Access-Control-Allow-Origin': '*' }) : send(req, res, 404, { error: 'not_found' }, undefined, undefined, { 'Access-Control-Allow-Origin': '*' }));
    }
    if (req.method === 'GET' && url.pathname.startsWith('/sound/')) {
      return soundFile(url.pathname).then(file => file ? send(req, res, 200, file.body, file.type, 'public, max-age=86400') : send(req, res, 404, { error: 'not_found' }));
    }
    if (req.method === 'GET' && url.pathname.startsWith('/sprite/')) {
      return spriteFile(url.pathname, url.searchParams).then(file => file ? send(req, res, 200, file.body, file.type, 'public, max-age=86400') : send(req, res, 404, { error: 'not_found' }));
    }
    if (mtgGateway && (url.pathname === '/mtg' || url.pathname.startsWith('/mtg/') || url.pathname === '/api/v1/matches' || url.pathname.startsWith('/api/v1/matches/') || url.pathname === '/api/v1/sessions/mint')) {
      return mtgGateway.handleHttp(req, res, url).then(handled => {
        if (!handled && !res.headersSent) send(req, res, 404, { error: 'not_found' });
      }).catch(error => {
        console.error('MTGPocket request failed:', error?.stack ?? error);
        if (!res.headersSent) send(req, res, 500, { error: 'failed', message: 'Something went wrong here.' });
      });
    }
    if (!url.pathname.startsWith('/api/')) return send(req, res, 404, { error: 'not_found' });
    api(req, res, url).catch(error => {
      console.error('Request failed:', error?.stack ?? error); // never holds a token or who asked
      if (!res.headersSent) send(req, res, 500, { error: 'failed', message: 'Something went wrong here.' });
    });
  });
  if (voiceGateway) {
    server.on('close', () => voiceGateway.closeAll());
  }
  const hasMtgUpgrade = Boolean(mtgGateway && typeof mtgGateway.handleUpgrade === 'function');
  if (voiceGateway || hasMtgUpgrade) {
    server.on('upgrade', (req, socket, head) => {
      let url;
      try { url = new URL(req.url, 'http://localhost'); } catch { socket.destroy(); return; }
      if (voiceGateway && url.pathname === '/api/voice') {
        voiceGateway.handleUpgrade(req, socket, head).catch(() => {
          if (!socket.destroyed) socket.destroy();
        });
        return;
      }
      if (hasMtgUpgrade && url.pathname.startsWith('/ws/v1/matches/')) {
        mtgGateway.handleUpgrade(req, socket, head).catch(() => {
          if (!socket.destroyed) socket.destroy();
        });
        return;
      }
      socket.destroy();
    });
  }
  return { server, config, viewers, hotel: Boolean(hotel), mtgpocket: Boolean(mtgGateway), voiceGateway };
}

/** Parses CLI flags for `server.mjs`. */
export function parseCliArgs(argv) {
  const value = flag => {
    const idx = argv.indexOf(flag);
    return idx >= 0 && idx + 1 < argv.length ? argv[idx + 1] : null;
  };
  const values = flag => {
    const out = [];
    for (let i = 0; i < argv.length - 1; i++) if (argv[i] === flag) out.push(argv[i + 1]);
    return out;
  };
  const overrides = {};
  const hotel = value('--hotel'); if (hotel) overrides.hotel = hotel;
  const hotelRoot = value('--hotel-root'); if (hotelRoot) overrides.hotel_root = hotelRoot;
  const modesFile = value('--modes-file'); if (modesFile) overrides.modes_file = modesFile;
  const port = value('--port'); if (port !== null) overrides.port = Number(port);
  const gameId = value('--game-id'); if (gameId) overrides.default_game_id = gameId;
  const gameName = value('--game-name'); if (gameName) overrides.default_game_name = gameName;
  const gameJoinUrl = value('--game-join-url'); if (gameJoinUrl) overrides.default_game_join_url = gameJoinUrl;
  const appName = value('--app-name'); if (appName) overrides.app_name = appName;
  const tguiDir = value('--tgui-dir'); if (tguiDir) overrides.default_tgui_dir = tguiDir;
  const tguiRegex = value('--tgui-regex'); if (tguiRegex) overrides.default_tgui_regex = tguiRegex;
  if (argv.includes('--no-profile')) overrides.profile_origin = null;
  else { const profileOrigin = value('--profile-origin'); if (profileOrigin) overrides.profile_origin = profileOrigin; }
  if (argv.includes('--no-radio-music')) overrides.radio_music_origin = null;
  else { const radioMusicOrigin = value('--radio-music-origin'); if (radioMusicOrigin) overrides.radio_music_origin = radioMusicOrigin; }
  const sessionCookie = value('--session-cookie'); if (sessionCookie) overrides.session_cookie = sessionCookie;
  const stateCookie = value('--state-cookie'); if (stateCookie) overrides.state_cookie = stateCookie;
  const deviceCookie = value('--device-cookie'); if (deviceCookie) overrides.device_cookie = deviceCookie;
  const pluginDir = value('--plugin-dir'); if (pluginDir) overrides.plugin_dir = pluginDir;
  if (argv.includes('--no-planners')) overrides.planners_module = false;
  else { const plannersModule = value('--planners-module'); if (plannersModule) overrides.planners_module = plannersModule; }
  const hotelModule = value('--hotel-module'); if (hotelModule) overrides.hotel_module = hotelModule;
  const hotelDir = value('--hotel-dir'); if (hotelDir) overrides.hotel_dir = hotelDir;
  const publicDirs = values('--public-dir'); if (publicDirs.length) overrides.public_dirs = publicDirs;
  const repoRoot = value('--repo-root'); if (repoRoot) overrides.repo_root = repoRoot;
  const translatorUrl = value('--translator-url'); if (translatorUrl) overrides.translator_url = translatorUrl;
  const voiceRouter = value('--voice-router');
  const voiceTokenUrl = value('--voice-token-url');
  const voiceWorld = value('--voice-world');
  const voiceCodec = value('--voice-codec');
  if (voiceRouter || voiceTokenUrl || voiceWorld || voiceCodec) {
    overrides.voice_gateway = {
      ...(voiceRouter ? parseHostPort(voiceRouter) : {}),
      ...(voiceTokenUrl ? { token_url: voiceTokenUrl } : {}),
      ...(voiceWorld ? { world: voiceWorld } : {}),
      ...(voiceCodec ? { codec: voiceCodec } : {}),
    };
  }
  return { configPath: value('--config'), overrides };
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const { configPath, overrides } = parseCliArgs(process.argv.slice(2));
  if (!configPath) {
    console.error('Usage: node server.mjs --config <file> [--modes-file <file>] [--hotel <land id>] [--hotel-root <folder>] [--port <n>] [--game-id <id>] [--tgui-dir <dir>] [--tgui-regex <regex>] [--profile-origin <url>|--no-profile] [--translator-url <url>] [--voice-router <host:port>] [--voice-token-url <url>] [--voice-world <id>] [--voice-codec ima_adpcm|s16le] [--session-cookie <name>] [--planners-module <path>|--no-planners] [--hotel-module <path>] [--hotel-dir <dir>] [--public-dir <dir>]');
    process.exit(2);
  }
  const rawConfig = JSON.parse((await readFile(configPath, 'utf8')).replace(/^\ufeff/, ''));
  const mergedConfig = { ...rawConfig, ...overrides };
  if (rawConfig.voice_gateway && overrides.voice_gateway) {
    mergedConfig.voice_gateway = { ...rawConfig.voice_gateway, ...overrides.voice_gateway };
  }
  const { server, config } = await createApp(mergedConfig);
  const label = config.app_name ?? Object.values(config.games)[0]?.name ?? DEFAULT_GAME_NAME;
  server.listen(config.port, '127.0.0.1', () => console.log(`${label} in Discord: listening on 127.0.0.1:${server.address().port}`));
}
