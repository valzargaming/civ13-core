// Worker for a device without WebGL 2: keeps the pictures and appearances sent so far and draws
// each scene with byond-devtools' renderer, so the page itself stays responsive.
import { renderIngame } from './ingame-render.js';

let icons = [], appearances = [];

/** An icon made of the pictures received, in the shape the renderer reads. */
function icon(sprite) {
  const states = new Map();
  return { width: sprite.width, height: sprite.height, states, findState: name => states.get(name) ?? null, frame: (state, dir) => state.pixels[(state.dirs[dir] ?? state.dirs[2])[0]] };
}

onmessage = ({ data: { news, dump } }) => {
  for (const { reset, sprites, appearances: more } of news) {
    if (reset) { icons = []; appearances = []; }
    for (const sprite of sprites) (icons[sprite.icon - 1] ??= icon(sprite)).states.set(sprite.state, sprite);
    appearances.push(...more);
  }
  const shown = appearances.slice();
  const drawIcons = icons.slice();
  let screen = dump.screen;
  if (dump.fov?.pixels) {
    const fovSprite = { width: dump.fov.width, height: dump.fov.height, dirs: { 2: [0] }, pixels: [dump.fov.pixels] };
    const fovStates = new Map([['fov', fovSprite]]);
    drawIcons.push({ width: fovSprite.width, height: fovSprite.height, states: fovStates, findState: name => fovStates.get(name) ?? null, frame: state => state.pixels[0] });
    shown.push({ icon: drawIcons.length, icon_state: 'fov', dir: 2, layer: dump.fov.layer ?? 18, plane: dump.fov.plane ?? 15, pixel_x: 0, pixel_y: 0, pixel_w: 0, pixel_z: 0, color: null, alpha: 255, blend_mode: 1, appearance_flags: 0, invisibility: 0, filters: 0, maptext: 0, mouse_opacity: 0, overlays: [], underlays: [] });
    screen = [[shown.length, `CENTER:${-Math.floor((dump.fov.width - 32) / 2)},CENTER:${-Math.floor((dump.fov.height - 32) / 2)}`], ...screen];
  }
  for (const id of dump.still) shown[id - 1] = { ...shown[id - 1], alpha: 255 };
  const { width, height, rgba } = renderIngame({ ...dump, screen, appearances: shown, icons: [] }, drawIcons);
  postMessage({ width, height, rgba, region: dump.region, center: dump.center }, [rgba.buffer]);
};
