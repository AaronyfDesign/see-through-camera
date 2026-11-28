/* Nikon PictureControlData (MakerNotes tag 0x0023 / 0x00bd).
 * Layouts: https://exiftool.org/TagNames/Nikon.html#PictureControl
 * exifr exposes the raw MakerNote; no photograph is sent to a server.
 */
'use strict';

(function (root) {
  function normalizeName(value) {
    if (typeof value !== 'string') return '';
    return Array.from(value.replace(/[\x00-\x1f\x7f-\x9f]/g, ' ')
      .replace(/\s+/g, ' ').trim()).slice(0, 80).join('');
  }

  function readNikonPictureControl(raw) {
    const empty = { name: '', base: '', version: '' };
    if (!(raw instanceof Uint8Array)) return empty;
    const bytes = raw;
    if (bytes.length < 18 || String.fromCharCode(...bytes.subarray(0, 6)) !== 'Nikon\0' ||
        bytes[6] !== 2) return empty;
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const tiff = 10;
    const order = String.fromCharCode(bytes[tiff], bytes[tiff + 1]);
    if (order !== 'II' && order !== 'MM') return empty;
    const le = order === 'II';
    if (view.getUint16(tiff + 2, le) !== 42) return empty;
    const ifdOffset = view.getUint32(tiff + 4, le);
    if (ifdOffset < 8 || ifdOffset > bytes.length - tiff - 2) return empty;
    const ifd = tiff + ifdOffset;
    const count = view.getUint16(ifd, le);
    if (count > Math.floor((bytes.length - ifd - 2) / 12)) return empty;
    for (let i = 0; i < count; i++) {
      const entry = ifd + 2 + i * 12;
      const tag = view.getUint16(entry, le);
      if (tag !== 0x0023 && tag !== 0x00bd) continue;
      const type = view.getUint16(entry + 2, le);
      if (type !== 7 && type !== 1) continue;
      const size = view.getUint32(entry + 4, le);
      const offset = view.getUint32(entry + 8, le);
      const start = tiff + offset;
      if (offset < 8 || size < 24 || start > bytes.length || size > bytes.length - start) continue;
      const version = String.fromCharCode(...bytes.subarray(start, start + 4));
      if (!/^0[123]\d{2}$/.test(version)) continue;
      const nameOffset = version.startsWith('03') ? 8 : 4;
      if (size < nameOffset + 20) continue;
      const readName = at => {
        const field = bytes.subarray(at, at + 20);
        const nul = field.indexOf(0);
        const text = String.fromCharCode(...field.subarray(0, nul < 0 ? 20 : nul));
        return /^[\x20-\x7e]*$/.test(text) ? normalizeName(text) : '';
      };
      const name = readName(start + nameOffset);
      if (!name) continue;
      const base = size >= nameOffset + 40 ? readName(start + nameOffset + 20) : '';
      return { name, base, version };
    }
    return empty;
  }

  const api = { normalizeName, readNikonPictureControl };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.PictureControl = api;
})(globalThis);
