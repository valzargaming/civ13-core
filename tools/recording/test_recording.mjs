import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, rm, stat, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { buildTimeline, exportBundleVideo, loadBundle, renderSnapshotRgba } from './export_video.mjs';

async function makeSyntheticBundle(dir) {
  const genesis = '0'.repeat(64);
  let prev = genesis;
  const rows = [
    ['frame', 10, 1000, { center: [5, 5], radius: 3, me: 1, region: [2, 2, 8, 8, 1], reset: 1, cells: [[5, 5, 1, 2, 7, 0, 0, 1, 0], [6, 5, 1, 3]], gone: [] }],
    ['event', 12, 1002, { category: 'combat', actor: 'suspect1', data: { weapon: 'spear' } }],
    ['frame', 15, 1005, { center: [6, 5], radius: 3, me: 1, region: [3, 2, 9, 8, 1], reset: 0, cells: [[6, 5, 1, 3, 7, 4, 0, 1, 0]], gone: ['2,2'] }],
    ['event', 18, 1008, { category: 'anomaly', actor: 'suspect1', data: { kind: 'movement_jump', tiles: 12 } }],
    ['frame', 20, 1010, { center: [6, 5], radius: 3, me: 1, region: [3, 2, 9, 8, 1], reset: 0, cells: [[6, 5, 1, 3, 7, 0, 0, 1, 0]], gone: [] }],
  ];
  const lines = [];
  let seq = 0;
  for (const [kind, wt, rt, payload] of rows) {
    seq++;
    const pjson = JSON.stringify(payload);
    const hash = createHash('sha256').update(`${seq}|${kind}|${wt}|${rt}|${prev}|${pjson}`, 'utf8').digest('hex');
    lines.push(JSON.stringify({ seq, kind, world_time: wt, realtime: rt, prev_hash: prev, hash, payload }));
    prev = hash;
  }
  await writeFile(path.join(dir, 'stream.jsonl'), `${lines.join('\n')}\n`, 'utf8');
  await writeFile(path.join(dir, 'manifest.json'), JSON.stringify({
    schema: 'civ13.core.recording.v1',
    id: 'rec_test_1',
    mode: 'staff',
    target_ckey: 'suspect1',
    stream_file: 'stream.jsonl',
    hash_algorithm: 'sha256',
    genesis_hash: genesis,
    head_hash: prev,
    seq,
    frame_count: 3,
    event_count: 2,
    anomaly_count: 1,
    finalized: true,
  }), 'utf8');
}

test('loadBundle, buildTimeline, and renderSnapshotRgba reconstruct delta frames', async () => {
  const tmp = await mkdtemp(path.join(os.tmpdir(), 'civ13-rec-test-'));
  try {
    await makeSyntheticBundle(tmp);
    const { manifest, records, verified } = await loadBundle(tmp);
    assert.equal(verified, true);
    assert.equal(manifest.id, 'rec_test_1');
    const timeline = buildTimeline(records);
    assert.equal(timeline.length, 3);
    assert.equal(timeline[1].events.length, 1);
    assert.equal(timeline[1].events[0].category, 'combat');
    assert.equal(timeline[2].events[0].category, 'anomaly');
    const rgba = renderSnapshotRgba(timeline[2], { tilePx: 16 });
    assert.equal(rgba.buf.length, rgba.width * rgba.height * 4);
    assert.equal(rgba.width % 2, 0);
    assert.equal(rgba.height % 2, 0);
  } finally {
    await rm(tmp, { recursive: true, force: true });
  }
});

test('exportBundleVideo exports MP4 and PNG still via ffmpeg', async () => {
  const tmp = await mkdtemp(path.join(os.tmpdir(), 'civ13-rec-exp-'));
  try {
    await makeSyntheticBundle(tmp);
    const outMp4 = path.join(tmp, 'evidence.mp4');
    const outPng = path.join(tmp, 'frame.png');
    const mp4Res = await exportBundleVideo(tmp, { out: outMp4, fps: 5, scale: 2, tilePx: 16 });
    assert.equal(mp4Res.kind, 'mp4');
    assert.equal(mp4Res.frames, 3);
    assert.ok((await stat(outMp4)).size > 500);

    const pngRes = await exportBundleVideo(tmp, { stillOut: outPng, stillAt: 0.2, fps: 5, scale: 2, tilePx: 16 });
    assert.equal(pngRes.kind, 'still');
    assert.ok((await stat(outPng)).size > 100);
  } finally {
    await rm(tmp, { recursive: true, force: true });
  }
});
