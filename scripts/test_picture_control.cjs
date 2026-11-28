'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const path = require('node:path');
const fs = require('node:fs');
const { normalizeName, readNikonPictureControl } = require('../web/picture-control.js');
const exifr = require('../web/vendor/exifr.full.min.js');

function note(version = '0310', le = true, name = 'HB_Natural_Z7', tag = 0x0023) {
  const bytes = new Uint8Array(112);
  const view = new DataView(bytes.buffer);
  bytes.set(Buffer.from('Nikon\0\x02\x11\0\0', 'binary'));
  bytes.set(Buffer.from(le ? 'II' : 'MM'), 10);
  view.setUint16(12, 42, le);
  view.setUint32(14, 8, le);
  view.setUint16(18, 1, le);
  view.setUint16(20, tag, le);
  view.setUint16(22, 7, le);
  view.setUint32(24, 48, le);
  view.setUint32(28, 30, le);
  bytes.set(Buffer.from(version), 40);
  const at = version.startsWith('03') ? 48 : 44;
  bytes.set(Buffer.from(name).subarray(0, 20), at);
  bytes.set(Buffer.from('STANDARD'), at + 20);
  return bytes;
}

for (const version of ['0100', '0200', '0310']) {
  for (const le of [true, false]) {
    test(`PictureControl ${version}, ${le ? 'II' : 'MM'} byte order`, () => {
      assert.deepEqual(readNikonPictureControl(note(version, le)), {
        name: 'HB_Natural_Z7', base: 'STANDARD', version,
      });
    });
  }
}
test('supports alternate tag and a buffer view with nonzero offset', () => {
  const raw = note('0200', false, 'CUSTOM', 0x00bd);
  const wrapped = new Uint8Array(raw.length + 40);
  wrapped.set(raw, 23);
  assert.equal(readNikonPictureControl(wrapped.subarray(23, 23 + raw.length)).name, 'CUSTOM');
});
test('preserves case and accepts a full 20-byte name without NUL', () => {
  assert.equal(readNikonPictureControl(note('0310', true, 'a'.repeat(20))).name, 'a'.repeat(20));
});
test('missing, unknown-vendor and unknown-version notes yield no guessed name', () => {
  for (const raw of [undefined, null, 'HB_Natural_Z7', [], new Uint8Array(100), note('0410')]) {
    assert.equal(readNikonPictureControl(raw).name, '');
  }
});
test('all truncated inputs are safe and do not return partial names', () => {
  const raw = note();
  for (let length = 0; length < 88; length++) {
    assert.equal(readNikonPictureControl(raw.subarray(0, length)).name, '', `length ${length}`);
  }
});
test('rejects corrupt TIFF headers, counts, offsets and entry types', () => {
  const corruptions = [
    v => v.setUint16(12, 0, true),
    v => v.setUint32(14, 0xffffffff, true),
    v => v.setUint32(14, 2, true),
    v => v.setUint16(18, 65535, true),
    v => v.setUint16(22, 5, true),
    v => v.setUint32(24, 0xffffffff, true),
    v => v.setUint32(28, 0xffffffff, true),
    v => v.setUint8(48, 255),
    v => v.setUint8(48, 0),
  ];
  for (const mutate of corruptions) {
    const raw = note();
    mutate(new DataView(raw.buffer));
    assert.equal(readNikonPictureControl(raw).name, '');
  }
});
test('normalizes manual input, handles Chinese and bounds its length', () => {
  assert.equal(normalizeName('  云创\n 自定义\0 '), '云创 自定义');
  assert.equal(normalizeName(null), '');
  assert.equal(Array.from(normalizeName('🎞'.repeat(90))).length, 80);
});

// Private photographs remain outside the repo. Supply paths to enable real-file checks.
if (process.env.STC_SAMPLE_DIR) {
  for (const [file, expected] of [['AYF_6659.JPG', 'STANDARD'], ['AYF_6668.JPG', 'HB_Natural_Z7']]) {
    test(`exifr integration: ${file}`, async () => {
      const input = path.join(process.env.STC_SAMPLE_DIR, file);
      assert.ok(fs.existsSync(input), `Missing fixture ${input}`);
      const tags = await exifr.parse(input, { pick: ['Model', 'MakerNote'], makerNote: true });
      assert.equal(readNikonPictureControl(tags.makerNote).name, expected);
      assert.match(tags.Model, /NIKON/);
    });
  }
}
if (process.env.STC_LR_SAMPLE) {
  test('LR JPEG without MakerNotes remains readable and has no preset name', async () => {
    const tags = await exifr.parse(process.env.STC_LR_SAMPLE, {
      pick: ['Model', 'ISO', 'MakerNote'], makerNote: true,
    });
    assert.ok(tags.Model);
    assert.ok(tags.ISO);
    assert.equal(readNikonPictureControl(tags.makerNote).name, '');
  });
}
