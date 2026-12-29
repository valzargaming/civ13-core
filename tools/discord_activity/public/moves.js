// A dance as the page shows it before it is danced: a list of poses, and the player's own picture cut into limbs. Where
// each limb goes for a pose is worked out as the game does it (core/modules/limbs/limb_poses.dm). It is one small drawing
// on the player's own device, so it asks nothing of the server once the dance is known. No page here, so tests can run it.
import { chain, EAST, NORTH, SOUTH, WEST } from './limbs.js';

/** /datum/limb_joints, for a game that names none of its own. */
const JOINTS = { neck: 6.5, shoulder: 3.5, elbow: -0.5, waist: -4, hip: -5, hand: -7, fist: -4, knee: -10, foot: -16, crown: 14, middle: -0.5, shoulderOut: 6, elbowOut: 6.5, hipOut: 2.5, shoulderBack: 3, hipBack: 0.5, fill: 4, size: 32 };
/** The pieces from the back to the front, for each way to face. */
export const ORDER = {
  [NORTH]: ['r_fore', 'l_fore', 'r_upper', 'l_upper', 'r_thigh', 'l_thigh', 'r_shin', 'l_shin', 'r_skirt', 'fill', 'torso', 'head', 'gear'],
  [EAST]: ['l_thigh', 'l_shin', 'l_upper', 'l_fore', 'r_thigh', 'r_shin', 'r_skirt', 'fill', 'torso', 'head', 'gear', 'r_upper', 'r_fore'],
  [WEST]: ['r_thigh', 'r_shin', 'r_upper', 'r_fore', 'l_thigh', 'l_shin', 'r_skirt', 'fill', 'torso', 'head', 'gear', 'l_upper', 'l_fore'],
  [SOUTH]: ['r_thigh', 'l_thigh', 'r_shin', 'l_shin', 'r_skirt', 'fill', 'torso', 'head', 'gear', 'r_upper', 'l_upper', 'r_fore', 'l_fore'],
};
const R = Math.PI / 180, cos = d => Math.cos(d * R), sin = d => Math.sin(d * R), clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const turned = (x, y, d) => [x * cos(d) + y * sin(d), y * cos(d) - x * sin(d)];
/** Turns a picture by d degrees and stretches it, with its point x,y going to `at`. */
function joint(x, y, at, d, sx = 1, sy = 1) {
  const c = cos(d), s = sin(d), a = sx * c, b = sy * s, g = -sx * s, e = sy * c;
  return [a, b, at[0] - a * x - b * y, g, e, at[1] - g * x - e * y];
}
/** How an arm that reaches forward looks from the front or the back: [upper arm, forearm, their lengths]. */
function armSeen(out, bent, ahead, bend, front) {
  const down = front ? -0.35 : 0.35, along = cos(ahead) - down * sin(ahead), across = -0.42 * sin(bend), ux = sin(out), uy = -cos(out) * along;
  const fx = across * cos(out + bent) + cos(bend) * sin(out + bent), fy = (across * sin(out + bent) - cos(bend) * cos(out + bent)) * along + 0.91 * sin(bend) * (sin(ahead) + down * cos(ahead));
  return [Math.atan2(ux, -uy) / R, Math.atan2(fx, -fy) / R, Math.max(0.45, Math.hypot(ux, uy)), Math.max(0.6, Math.hypot(fx, fy))];
}

/** Where every piece goes for a pose: {part: [a, b, c, d, e, f]} with y going up from the middle of the picture, and `body` for all of them. */
export function place(pose, facing, joints = {}) {
  const J = { ...JOINTS, ...joints }, P = k => pose[k] ?? 0, side = facing & (EAST | WEST), m = facing === NORTH || facing === WEST ? -1 : 1, mid = side ? 0 : J.middle;
  const sign = side ? { r: -m, l: -m } : { r: m, l: -m }, out = {}, legs = {}, spin = P('spin'), ends = [];
  const sway = P('hip'), swayTurn = Math.asin(clamp(sway / (J.hip - J.foot), -0.9, 0.9)) / R;
  let low = 1000;
  for (const s of 'rl') {
    const hip = side ? -J.hipBack * m : mid + (s === 'r' ? -J.hipOut : J.hipOut) * m, thigh = sign[s] * P(`${s}_leg`) + swayTurn, shin = thigh + sign[s] * P(`${s}_knee`);
    let length = 1 - P(`${s}_short`) / (J.hip - J.foot);
    if (P('steady') === 1) length *= Math.min(1.12, 1 / Math.max(0.8, cos(thigh)));
    const upper = side ? length : length + P(`${s}_lift`) / (J.knee - J.hip), knee = turned(0, (J.knee - J.hip) * upper, thigh);
    knee[0] += hip + sway;
    knee[1] += J.hip;
    const foot = turned(0, (J.foot - J.knee) * length, shin);
    low = Math.min(low, knee[1] + foot[1]);
    legs[s] = { hip, thigh, shin, knee, foot: [knee[0] + foot[0], knee[1] + foot[1]], length, upper: Math.max(0.2, upper) };
  }
  const drop = P('steady') ? 0 : (J.foot - low) * (1 - P('float'));
  for (const s of 'rl') {
    const leg = legs[s];
    ends.push([leg.foot[0], leg.foot[1] + drop], [leg.knee[0], leg.knee[1] + drop]);
    out[`${s}_thigh`] = joint(leg.hip, J.hip, [leg.hip + sway, J.hip + drop], leg.thigh, 1, leg.upper);
    out[`${s}_shin`] = joint(leg.hip, J.knee, [leg.knee[0], leg.knee[1] + drop], leg.shin, P(`${s}_lift`) && !side ? Math.max(1, leg.length) : 1, leg.length);
  }
  const waist = [mid + sway, J.waist + drop], lean = P('lean');
  out.fill = out.torso = out.r_skirt = joint(mid, J.waist, waist, lean);
  const neck = turned(0, J.neck - J.waist, lean), crown = turned(0, J.crown - J.neck, lean + P('head'));
  ends.push([neck[0] + waist[0] + crown[0], neck[1] + waist[1] + crown[1]]);
  out.head = out.gear = joint(mid, J.neck, [neck[0] + waist[0], neck[1] + waist[1] - P('nod')], lean + P('head'));
  const twist = P('twist'), ahead = side ? J.shoulderOut * sin(twist) * m : 0, wide = side ? 1 : cos(twist);
  for (const s of 'rl') {
    const at = side ? -J.shoulderBack * m : mid + (s === 'r' ? -J.shoulderOut : J.shoulderOut) * m, below = side ? -J.shoulderBack * m : J.middle + (s === 'r' ? -J.elbowOut : J.elbowOut) * m;
    let length = 1 - P(`${s}_ashort`) / (J.shoulder - J.hand), reach = length, upper = lean + sign[s] * P(`${s}_arm`), fore = upper + sign[s] * P(`${s}_elbow`);
    if (!side && (P(`${s}_ahead`) || P(`${s}_bend`))) {
      let seen = armSeen(P(`${s}_arm`), P(`${s}_elbow`), P(`${s}_ahead`), P(`${s}_bend`), facing === SOUTH);
      if (facing === NORTH && cos(seen[1]) < 0 && P(`${s}_elbow`) < 20 && !P('r_aim') && !P('l_aim') && !P('x') && !P('y')) {
        // From behind, a hand held before the body is hidden by it: keep the elbow in sight.
        const u = (J.elbow - J.shoulder) * seen[2], h = ((J.fist + J.hand) / 2 - J.elbow) * seen[3], up = u * cos(seen[0]) + h * cos(seen[1]);
        if (up > -2.2 && up < 1.5 && -u * sin(seen[0]) - h * sin(seen[1]) < 2.5) {
          const near = Math.min(P(`${s}_ahead`), 45);
          seen = armSeen(P(`${s}_arm`), P(`${s}_elbow`), near, Math.min(P(`${s}_bend`), 72 - near), false);
        }
      }
      upper = lean + sign[s] * seen[0];
      fore = lean + sign[s] * seen[1];
      length *= seen[2];
      reach *= seen[3];
    }
    const shoulder = turned((at - mid) * wide + (s === 'l' ? ahead : -ahead), J.shoulder - J.waist, lean);
    shoulder[0] += waist[0];
    shoulder[1] += waist[1];
    out[`${s}_upper`] = joint(at, J.shoulder, shoulder, upper, 1, length);
    const elbow = turned(below - at, (J.elbow - J.shoulder) * length, upper);
    elbow[0] += shoulder[0];
    elbow[1] += shoulder[1];
    out[`${s}_fore`] = joint(below, J.elbow, elbow, fore, 1, reach);
    const hand = turned(0, (J.hand - J.elbow) * reach, fore);
    ends.push(shoulder, [hand[0] + elbow[0], hand[1] + elbow[1]]);
  }
  let ground = J.foot;
  if (spin % 360) ground = Math.min(...ends.map(([x, y]) => turned(x - waist[0], y - waist[1], spin)[1] + waist[1]));
  ground += (J.foot - ground) * P('float');
  const w = joint(waist[0], waist[1], [waist[0], waist[1] - ground], spin), k = 1 + P('squash') * 0.6, l = 1 - P('squash');
  out.body = [w[0] * k, w[1] * k, w[2] * k + P('x'), w[3] * l, w[4] * l, w[5] * l + J.foot + P('hop') + P('y')];
  return out;
}

const ease = (t, kind) => kind === 'in' ? t * t : kind === 'out' ? 1 - (1 - t) * (1 - t) : kind === 'line' ? t : (1 - Math.cos(t * Math.PI)) / 2;
const upright = pose => Math.abs(pose?.spin ?? 0) >= 360 ? { ...pose, spin: pose.spin % 360 } : pose;
/** The pose and the facing so many beats after a dance began. steps: [beats, how it eases, way to face or 0, pose or null], each taking on what it leaves out. */
export function poseAt(steps, beats) {
  const n = steps.length, all = steps.reduce((sum, step) => sum + step[0], 0);
  let left = all > 0 ? beats % all : 0, i = 0;
  while (i < n - 1 && left >= steps[i][0]) left -= steps[i++][0];
  const last = (k, at, none) => { for (let j = at; j > at - n; j--) { const step = steps[(j + n) % n]; if (step[k]) return step[k]; } return none; };
  const from = upright(last(3, i - 1, {})), to = last(3, i, {}), t = ease(Math.min(1, left / (steps[i][0] || 1)), steps[i][1]), pose = {};
  for (const k of new Set([...Object.keys(from), ...Object.keys(to)])) pose[k] = k === 'steady' ? to[k] : (from[k] ?? 0) + ((to[k] ?? 0) - (from[k] ?? 0)) * t;
  return { pose, facing: last(2, i, SOUTH) };
}

/** Draws one moment of a dance. pieces: {part: canvas} of the body seen from that side; `wide` of its own pixels fit across, its feet 6 above the lower edge. */
export function paintDance(canvas, pieces, { pose, facing }, wide, joints = {}) {
  const g = canvas.getContext('2d'), k = canvas.width / wide, at = place(pose, facing, joints), size = joints.size ?? JOINTS.size, m = size / 2, foot = -(joints.foot ?? JOINTS.foot);
  g.setTransform(1, 0, 0, 1, 0, 0);
  g.clearRect(0, 0, canvas.width, canvas.height);
  g.imageSmoothingEnabled = false;
  const x = canvas.width / 2, y = canvas.height - (foot + 6) * k;
  g.fillStyle = '#0004';
  g.beginPath();
  g.ellipse(x + (pose.x ?? 0) * k, canvas.height - 6 * k, size * 0.28 * k, size * 0.08 * k, 0, 0, 7);
  g.fill();
  for (const part of ORDER[facing] ?? ORDER[SOUTH]) {
    if (!pieces[part] || !at[part]) continue;
    const [a, b, c, d, e, f] = chain(at[part], at.body);
    g.setTransform(k * a, -k * d, -k * b, k * e, x + k * (-m * a + m * b + c), y - k * (-m * d + m * e + f));
    g.drawImage(pieces[part], 0, 0);
  }
}
