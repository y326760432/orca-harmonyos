'use strict';

// MS-DOC Word 97–2003 main text stream. Complex layout is available via the system viewer.
function renderLegacyWord(file, container) {
  const content = XLSX.CFB.read(file, { type: 'array' });
  const documentEntry = XLSX.CFB.find(content, '/WordDocument');
  if (!documentEntry?.content?.length) throw new Error('无法读取这个 Word 97–2003 文档');
  const stream = Uint8Array.from(documentEntry.content);
  const word = new DataView(stream.buffer, stream.byteOffset, stream.byteLength);
  const flags = word.getUint16(10, true);
  if (word.getUint16(0, true) !== 0xa5ec || (flags & 0x8100)) {
    throw new Error('此 Word 文档的格式或密码保护需要系统预览');
  }

  const tableName = flags & 0x0200 ? '/1Table' : '/0Table';
  const tableEntry = XLSX.CFB.find(content, tableName);
  if (!tableEntry?.content?.length) throw new Error('无法读取 Word 文档的文本索引');
  const tableBytes = Uint8Array.from(tableEntry.content);
  const table = new DataView(tableBytes.buffer, tableBytes.byteOffset, tableBytes.byteLength);
  const longWordCountOffset = 34 + word.getUint16(32, true) * 2;
  const longWordStart = longWordCountOffset + 2;
  const mainCharacterCount = word.getUint32(longWordStart + 12, true);
  const offsetsCount = longWordStart + word.getUint16(longWordCountOffset, true) * 4;
  const clxEntry = offsetsCount + 2 + 33 * 8;
  if (word.getUint16(offsetsCount, true) <= 33) throw new Error('找不到 Word 文档的文本索引');
  let position = word.getUint32(clxEntry, true);
  const limit = position + word.getUint32(clxEntry + 4, true);
  if (limit > table.byteLength || position >= limit) throw new Error('Word 文本索引不完整');
  while (position < limit && table.getUint8(position) === 1) {
    position += 3 + table.getUint16(position + 1, true);
  }
  if (position + 5 > limit || table.getUint8(position) !== 2) throw new Error('Word 文档缺少文本片段');
  const plcBytes = table.getUint32(position + 1, true);
  position += 5;
  const pieceCount = (plcBytes - 4) / 12;
  if (pieceCount < 0 || !Number.isInteger(pieceCount) || position + plcBytes > limit) throw new Error('Word 文本片段损坏');

  const wide = new TextDecoder('utf-16le');
  const narrow = new TextDecoder('windows-1252');
  const pieces = [];
  for (let i = 0; i < pieceCount; i += 1) {
    const start = table.getUint32(position + i * 4, true);
    if (start >= mainCharacterCount) break;
    const end = Math.min(mainCharacterCount, table.getUint32(position + (i + 1) * 4, true));
    const entry = position + (pieceCount + 1) * 4 + i * 8;
    const location = table.getUint32(entry + 2, true);
    const compressed = (location & 0x40000000) !== 0;
    const offset = (location & 0x3fffffff) / (compressed ? 2 : 1);
    const length = (end - start) * (compressed ? 1 : 2);
    if (length <= 0 || offset + length > stream.byteLength) throw new Error('Word 文本内容不完整');
    pieces.push((compressed ? narrow : wide).decode(stream.subarray(offset, offset + length)));
  }

  const page = document.createElement('section');
  page.className = 'legacy-word';
  const note = document.createElement('p');
  note.className = 'legacy-note';
  note.textContent = '旧版 Word 文档的正文预览。可从右上角使用系统预览查看原版式。';
  page.append(note);
  const text = pieces.join('').replace(/[\u0007\u000b\u000c]/g, '\n').replace(/[\u0000-\u0008\u000e-\u001f]/g, '');
  for (const line of text.trim().split(/[\r\n]+/)) {
    const paragraph = document.createElement('p');
    paragraph.textContent = line;
    page.append(paragraph);
  }
  container.append(page);
}
