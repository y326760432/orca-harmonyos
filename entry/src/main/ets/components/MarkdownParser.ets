import { ImagePreviewCache } from '../services/ImagePreviewCache';
import { InlineVisualCache } from '../services/InlineVisualCache';

export type InlineSpanKind = 'text' | 'bold' | 'italic' | 'bold-italic' | 'code' | 'strike' | 'link';

export interface MarkdownInlineSpan {
  kind: InlineSpanKind;
  text: string;
  url: string;
}

export type MarkdownBlockKind =
  | 'paragraph'
  | 'heading'
  | 'code'
  | 'quote'
  | 'list-item'
  | 'hr'
  | 'table'
  | 'image'
  | 'svg'
  | 'visual';

export interface MarkdownBlock {
  kind: MarkdownBlockKind;
  level: number;
  ordered: boolean;
  marker: string;
  language: string;
  rawText: string;
  spans: MarkdownInlineSpan[];
  tableHeaders: string[];
  tableRows: string[][];
  imageUrl: string;
  imageAlt: string;
  visualFile: string;
  visualTitle: string;
}

export interface ExtractedImageRef {
  url: string;
  alt: string;
}

export interface ExtractedVisualRef {
  file: string;
  title: string;
}

interface ParsedImageMatch {
  start: number;
  end: number;
  url: string;
  alt: string;
}

function stripOptionalMarkdownUrlTitle(rawInner: string): string {
  let s = rawInner.trim();
  if (s.startsWith('<')) {
    const closeAngle = s.indexOf('>');
    if (closeAngle > 1) {
      return s.slice(1, closeAngle).trim();
    }
  }
  // Handle optional title: url "title" or url 'title'
  const titleQuote = /\s+["'][^"']*["']\s*$/.exec(s);
  if (titleQuote && titleQuote.index !== undefined && titleQuote.index > 0) {
    s = s.slice(0, titleQuote.index).trim();
  }
  return s;
}

function findMatchingCloseParen(input: string, openParenIdx: number): number {
  let depth = 0;
  let inAngle = false;
  for (let i = openParenIdx + 1; i < input.length; i++) {
    const ch = input.charAt(i);
    if (ch === '\\' && i + 1 < input.length) {
      i += 1;
      continue;
    }
    if (ch === '<' && i === openParenIdx + 1) {
      inAngle = true;
      continue;
    }
    if (inAngle) {
      if (ch === '>') {
        inAngle = false;
      }
      continue;
    }
    if (ch === '(') {
      depth += 1;
    } else if (ch === ')') {
      if (depth === 0) {
        return i;
      }
      depth -= 1;
    } else if (ch === '\n' || ch === '\r') {
      return -1;
    }
  }
  return -1;
}

function findInlineImageMatches(text: string): ParsedImageMatch[] {
  const matches: ParsedImageMatch[] = [];
  const len = text.length;
  let i = 0;

  while (i < len) {
    const ch = text.charAt(i);

    // Skip inline code spans `...`
    if (ch === '`') {
      const closeTick = text.indexOf('`', i + 1);
      if (closeTick > i) {
        i = closeTick + 1;
        continue;
      }
    }

    // Markdown image: ![alt](url)
    if (ch === '!' && i + 1 < len && text.charAt(i + 1) === '[') {
      const closeBracket = text.indexOf(']', i + 2);
      if (closeBracket >= i + 2 && closeBracket + 1 < len && text.charAt(closeBracket + 1) === '(') {
        const closeParen = findMatchingCloseParen(text, closeBracket + 1);
        if (closeParen > closeBracket + 2) {
          const alt = text.slice(i + 2, closeBracket).trim();
          const url = stripOptionalMarkdownUrlTitle(text.slice(closeBracket + 2, closeParen));
          if (url.length > 0) {
            matches.push({ start: i, end: closeParen + 1, url, alt });
            i = closeParen + 1;
            continue;
          }
        }
      }
    }

    // HTML <img ... src="..." ...>
    if (ch === '<' && text.slice(i, i + 4).toLowerCase() === '<img') {
      const closeTag = text.indexOf('>', i + 4);
      if (closeTag > i + 4) {
        const tag = text.slice(i, closeTag + 1);
        const srcMatch = /\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))/i.exec(tag);
        if (srcMatch) {
          const url = (srcMatch[1] || srcMatch[2] || srcMatch[3] || '').trim();
          const altMatch = /\balt\s*=\s*(?:"([^"]*)"|'([^']*)')/i.exec(tag);
          const alt = altMatch ? (altMatch[1] || altMatch[2] || '').trim() : '';
          if (url.length > 0) {
            matches.push({ start: i, end: closeTag + 1, url, alt });
            i = closeTag + 1;
            continue;
          }
        }
      }
    }

    i += 1;
  }

  return matches;
}

function parseVisualDirective(rawDirective: string): ExtractedVisualRef | null {
  const m = /^::orca-visual\{([\s\S]*?)\}\s*$/i.exec(rawDirective.trim());
  if (!m) {
    return null;
  }
  const attrs = m[1];
  const fileMatch = /\bfile\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s}]+))/i.exec(attrs);
  const file = fileMatch ? (fileMatch[1] || fileMatch[2] || fileMatch[3] || '').trim() : '';
  if (file.length === 0) {
    return null;
  }
  const titleMatch = /\btitle\s*=\s*(?:"([^"]*)"|'([^']*)')/i.exec(attrs);
  const title = titleMatch ? (titleMatch[1] || titleMatch[2] || '').trim() : '';
  return { file, title };
}

function makeEmptyBlock(kind: MarkdownBlockKind): MarkdownBlock {
  return {
    kind,
    level: 0,
    ordered: false,
    marker: '',
    language: '',
    rawText: '',
    spans: [],
    tableHeaders: [],
    tableRows: [],
    imageUrl: '',
    imageAlt: '',
    visualFile: '',
    visualTitle: ''
  };
}

export class MarkdownParser {
  /**
   * Parses inline Markdown (**bold**, *italic*, `code`, ~~strike~~, [label](url))
   * into an ordered array of styled spans for HarmonyOS native Text + Span rendering.
   */
  static parseInline(input: string, tableCell: boolean = false): MarkdownInlineSpan[] {
    const out: MarkdownInlineSpan[] = [];
    if (!input || input.length === 0) {
      return out;
    }
    const len = input.length;
    let i = 0;
    let plainBuf = '';

    const flushPlain = (): void => {
      if (plainBuf.length > 0) {
        out.push({ kind: 'text', text: plainBuf, url: '' });
        plainBuf = '';
      }
    };

    while (i < len) {
      const ch = input.charAt(i);

      // Escaped markdown punctuation (e.g., \* or \`)
      if (ch === '\\' && i + 1 < len) {
        const nextCh = input.charAt(i + 1);
        if ('\\`*_{}[]()#+-.!~|'.indexOf(nextCh) >= 0) {
          plainBuf += nextCh;
          i += 2;
          continue;
        }
      }

      // Inline code: `...`
      if (ch === '`') {
        const closeIdx = input.indexOf('`', i + 1);
        if (closeIdx > i + 1) {
          flushPlain();
          out.push({ kind: 'code', text: input.slice(i + 1, closeIdx), url: '' });
          i = closeIdx + 1;
          continue;
        }
      }

      // Bold-italic: ***...***
      if (ch === '*' && i + 2 < len && input.charAt(i + 1) === '*' && input.charAt(i + 2) === '*') {
        const closeIdx = input.indexOf('***', i + 3);
        if (closeIdx > i + 3) {
          flushPlain();
          out.push({ kind: 'bold-italic', text: input.slice(i + 3, closeIdx), url: '' });
          i = closeIdx + 3;
          continue;
        }
      }

      // Bold: **...**
      if (ch === '*' && i + 1 < len && input.charAt(i + 1) === '*') {
        const closeIdx = input.indexOf('**', i + 2);
        if (closeIdx > i + 2) {
          flushPlain();
          out.push({ kind: 'bold', text: input.slice(i + 2, closeIdx), url: '' });
          i = closeIdx + 2;
          continue;
        }
      }

      // Bold: __...__
      if (ch === '_' && i + 1 < len && input.charAt(i + 1) === '_') {
        const closeIdx = input.indexOf('__', i + 2);
        if (closeIdx > i + 2) {
          flushPlain();
          out.push({ kind: 'bold', text: input.slice(i + 2, closeIdx), url: '' });
          i = closeIdx + 2;
          continue;
        }
      }

      // Strikethrough: ~~...~~
      if (ch === '~' && i + 1 < len && input.charAt(i + 1) === '~') {
        const closeIdx = input.indexOf('~~', i + 2);
        if (closeIdx > i + 2) {
          flushPlain();
          out.push({ kind: 'strike', text: input.slice(i + 2, closeIdx), url: '' });
          i = closeIdx + 2;
          continue;
        }
      }

      // Italic: *...* (avoid matching standalone bullet or math `* `)
      if (ch === '*' && i + 1 < len && input.charAt(i + 1) !== ' ' && input.charAt(i + 1) !== '*') {
        const closeIdx = input.indexOf('*', i + 1);
        if (closeIdx > i + 1 && input.charAt(closeIdx - 1) !== ' ') {
          flushPlain();
          out.push({ kind: 'italic', text: input.slice(i + 1, closeIdx), url: '' });
          i = closeIdx + 1;
          continue;
        }
      }

      // Link: [label](url)
      if (ch === '[') {
        const closeBracket = input.indexOf(']', i + 1);
        if (closeBracket > i + 1 && closeBracket + 1 < len && input.charAt(closeBracket + 1) === '(') {
          const closeParen = findMatchingCloseParen(input, closeBracket + 1);
          if (closeParen > closeBracket + 2) {
            const label = input.slice(i + 1, closeBracket);
            const url = stripOptionalMarkdownUrlTitle(input.slice(closeBracket + 2, closeParen));
            flushPlain();
            out.push({ kind: 'link', text: label, url });
            i = closeParen + 1;
            continue;
          }
        }
      }

      // Bare file:// URL (e.g. file:///C:/path/to/report.html)
      if (ch === 'f' && input.slice(i, i + 7).toLowerCase() === 'file://') {
        let end = i + 7;
        while (end < len) {
          const c = input.charAt(end);
          if (' \t\r\n)]}>"\'，。；、！？）'.indexOf(c) >= 0 ||
            (tableCell && c === '<' && /^<br[ \t]*\/?>/i.test(input.slice(end)))) {
            break;
          }
          end += 1;
        }
        if (end > i + 7) {
          const rawFileUrl = input.slice(i, end);
          const cleanPart = rawFileUrl.split('#')[0].split('?')[0];
          const slashIdx = Math.max(cleanPart.lastIndexOf('/'), cleanPart.lastIndexOf('\\'));
          const shortLabel = slashIdx >= 0 && slashIdx + 1 < cleanPart.length
            ? cleanPart.slice(slashIdx + 1)
            : rawFileUrl;
          flushPlain();
          out.push({ kind: 'link', text: shortLabel, url: rawFileUrl });
          i = end;
          continue;
        }
      }

      plainBuf += ch;
      i += 1;
    }

    flushPlain();
    if (tableCell) {
      for (const span of out) {
        if (span.kind !== 'code') {
          span.text = span.text.replace(/<br[ \t]*\/?>/gi, '\n');
        }
      }
    }
    return out;
  }

  /**
   * Extracts all image URLs/paths referenced inline via `![alt](url)` or `<img src="...">`
   * (skipping fenced code blocks).
   */
  static extractInlineImageRefs(markdown: string): ExtractedImageRef[] {
    const out: ExtractedImageRef[] = [];
    if (!markdown || markdown.length === 0) {
      return out;
    }
    const seen = new Set<string>();
    const blocks = MarkdownParser.parseBlocks(markdown);
    for (let i = 0; i < blocks.length; i++) {
      const b = blocks[i];
      if (b.kind === 'image' && b.imageUrl.length > 0 && !seen.has(b.imageUrl)) {
        seen.add(b.imageUrl);
        out.push({ url: b.imageUrl, alt: b.imageAlt });
      }
    }
    return out;
  }

  /**
   * Extracts image links (`[label](url)` or bare `file:///.../xxx.png`) that are NOT already
   * embedded as inline `![alt](url)` / `<img ...>` blocks.
   */
  static extractLinkedOnlyImageRefs(markdown: string): ExtractedImageRef[] {
    const out: ExtractedImageRef[] = [];
    if (!markdown || markdown.length === 0) {
      return out;
    }
    const blocks = MarkdownParser.parseBlocks(markdown);
    const alreadyInline = new Set<string>();
    for (let i = 0; i < blocks.length; i++) {
      if (blocks[i].kind === 'image' && blocks[i].imageUrl.length > 0) {
        alreadyInline.add(ImagePreviewCache.normalizeImageTarget(blocks[i].imageUrl));
      }
    }
    const seen = new Set<string>();
    for (let i = 0; i < blocks.length; i++) {
      const b = blocks[i];
      if (b.kind === 'code' || b.kind === 'image') {
        continue;
      }
      for (let j = 0; j < b.spans.length; j++) {
        const sp = b.spans[j];
        if (sp.kind === 'link' && sp.url.length > 0 && ImagePreviewCache.isImageUrlOrPath(sp.url)) {
          const norm = ImagePreviewCache.normalizeImageTarget(sp.url);
          if (norm.length > 0 && !alreadyInline.has(norm) && !seen.has(norm)) {
            seen.add(norm);
            out.push({ url: sp.url, alt: sp.text });
          }
        }
      }
    }
    return out;
  }

  /**
   * Extracts all `::orca-visual{file="..." title="..."}` directives in a markdown message.
   */
  static extractVisualRefs(markdown: string): ExtractedVisualRef[] {
    const out: ExtractedVisualRef[] = [];
    if (!markdown || markdown.length === 0) {
      return out;
    }
    const seen = new Set<string>();
    const blocks = MarkdownParser.parseBlocks(markdown);
    for (let i = 0; i < blocks.length; i++) {
      const b = blocks[i];
      if (b.kind === 'visual' && b.visualFile.length > 0 && !seen.has(b.visualFile)) {
        seen.add(b.visualFile);
        out.push({ file: b.visualFile, title: b.visualTitle });
      }
    }
    return out;
  }

  /**
   * Extracts all inline & linked `.svg` references emitted as `svg` blocks in a markdown message.
   */
  static extractSvgRefs(markdown: string): ExtractedImageRef[] {
    const out: ExtractedImageRef[] = [];
    if (!markdown || markdown.length === 0) {
      return out;
    }
    const seen = new Set<string>();
    const blocks = MarkdownParser.parseBlocks(markdown);
    for (let i = 0; i < blocks.length; i++) {
      const b = blocks[i];
      if (b.kind === 'svg' && b.imageUrl.length > 0) {
        const norm = ImagePreviewCache.normalizeImageTarget(b.imageUrl);
        if (norm.length > 0 && !seen.has(norm)) {
          seen.add(norm);
          out.push({ url: b.imageUrl, alt: b.imageAlt });
        }
      }
    }
    return out;
  }

  private static parseTableRow(line: string): string[] {
    let trimmed = line.trim();
    if (trimmed.startsWith('|')) {
      trimmed = trimmed.slice(1);
    }
    if (trimmed.endsWith('|')) {
      trimmed = trimmed.slice(0, trimmed.length - 1);
    }
    const rawCells = trimmed.split('|');
    const cells: string[] = [];
    for (let i = 0; i < rawCells.length; i++) {
      cells.push(rawCells[i].trim());
    }
    return cells;
  }

  private static isTableSeparator(line: string): boolean {
    const trimmed = line.trim();
    if (trimmed.indexOf('-') < 0 || trimmed.indexOf('|') < 0) {
      return false;
    }
    return /^\|?[\s:\-|]+\|?$/.test(trimmed);
  }

  private static appendLinkedSvgBlocks(
    blocks: MarkdownBlock[],
    spans: MarkdownInlineSpan[],
    indentLevel: number,
    seenSvgKeys: Set<string>
  ): void {
    for (let j = 0; j < spans.length; j++) {
      const sp = spans[j];
      if (sp.kind === 'link' && sp.url.length > 0 && InlineVisualCache.isSvgUrlOrPath(sp.url)) {
        const norm = ImagePreviewCache.normalizeImageTarget(sp.url);
        if (norm.length > 0 && !seenSvgKeys.has(norm)) {
          seenSvgKeys.add(norm);
          const sb = makeEmptyBlock('svg');
          sb.level = indentLevel;
          sb.rawText = sp.url;
          sb.imageUrl = sp.url;
          sb.imageAlt = sp.text;
          blocks.push(sb);
        }
      }
    }
  }

  private static pushParagraphWithImages(blocks: MarkdownBlock[], paraText: string, seenSvgKeys: Set<string>): void {
    const imgMatches = findInlineImageMatches(paraText);
    if (imgMatches.length === 0) {
      const b = makeEmptyBlock('paragraph');
      b.rawText = paraText;
      b.spans = MarkdownParser.parseInline(paraText);
      blocks.push(b);
      MarkdownParser.appendLinkedSvgBlocks(blocks, b.spans, 0, seenSvgKeys);
      return;
    }

    let cursor = 0;
    for (let m = 0; m < imgMatches.length; m++) {
      const hit = imgMatches[m];
      const before = paraText.slice(cursor, hit.start).trim();
      if (before.length > 0) {
        const pb = makeEmptyBlock('paragraph');
        pb.rawText = before;
        pb.spans = MarkdownParser.parseInline(before);
        blocks.push(pb);
        MarkdownParser.appendLinkedSvgBlocks(blocks, pb.spans, 0, seenSvgKeys);
      }
      const isSvg = InlineVisualCache.isSvgUrlOrPath(hit.url);
      if (isSvg) {
        const norm = ImagePreviewCache.normalizeImageTarget(hit.url);
        if (norm.length > 0) {
          seenSvgKeys.add(norm);
        }
      }
      const ib = makeEmptyBlock(isSvg ? 'svg' : 'image');
      ib.rawText = hit.url;
      ib.imageUrl = hit.url;
      ib.imageAlt = hit.alt;
      blocks.push(ib);
      cursor = hit.end;
    }
    const tail = paraText.slice(cursor).trim();
    if (tail.length > 0) {
      const pb = makeEmptyBlock('paragraph');
      pb.rawText = tail;
      pb.spans = MarkdownParser.parseInline(tail);
      blocks.push(pb);
      MarkdownParser.appendLinkedSvgBlocks(blocks, pb.spans, 0, seenSvgKeys);
    }
  }

  private static pushListItemWithImages(
    blocks: MarkdownBlock[],
    indentLevel: number,
    ordered: boolean,
    marker: string,
    itemText: string,
    seenSvgKeys: Set<string>
  ): void {
    const imgMatches = findInlineImageMatches(itemText);
    if (imgMatches.length === 0) {
      const b = makeEmptyBlock('list-item');
      b.level = indentLevel;
      b.ordered = ordered;
      b.marker = marker;
      b.rawText = itemText;
      b.spans = MarkdownParser.parseInline(itemText);
      blocks.push(b);
      MarkdownParser.appendLinkedSvgBlocks(blocks, b.spans, indentLevel, seenSvgKeys);
      return;
    }

    // Strip embedded image tags from list item text line, then emit each image directly below
    let textOnly = '';
    let cursor = 0;
    for (let m = 0; m < imgMatches.length; m++) {
      textOnly += itemText.slice(cursor, imgMatches[m].start);
      cursor = imgMatches[m].end;
    }
    textOnly += itemText.slice(cursor);
    const cleaned = textOnly.trim();
    if (cleaned.length > 0) {
      const b = makeEmptyBlock('list-item');
      b.level = indentLevel;
      b.ordered = ordered;
      b.marker = marker;
      b.rawText = cleaned;
      b.spans = MarkdownParser.parseInline(cleaned);
      blocks.push(b);
      MarkdownParser.appendLinkedSvgBlocks(blocks, b.spans, indentLevel, seenSvgKeys);
    }
    for (let m = 0; m < imgMatches.length; m++) {
      const isSvg = InlineVisualCache.isSvgUrlOrPath(imgMatches[m].url);
      if (isSvg) {
        const norm = ImagePreviewCache.normalizeImageTarget(imgMatches[m].url);
        if (norm.length > 0) {
          seenSvgKeys.add(norm);
        }
      }
      const ib = makeEmptyBlock(isSvg ? 'svg' : 'image');
      ib.level = indentLevel;
      ib.rawText = imgMatches[m].url;
      ib.imageUrl = imgMatches[m].url;
      ib.imageAlt = imgMatches[m].alt;
      blocks.push(ib);
    }
  }

  /**
   * Parses a Markdown document into structured blocks ready for native ArkUI rendering.
   */
  static parseBlocks(markdown: string): MarkdownBlock[] {
    const blocks: MarkdownBlock[] = [];
    if (!markdown || markdown.length === 0) {
      return blocks;
    }

    const lines = markdown.replace(/\r\n/g, '\n').split('\n');
    const seenSvgKeys = new Set<string>();
    let i = 0;
    const total = lines.length;

    while (i < total) {
      const line = lines[i];
      const trimmed = line.trim();

      // Skip blank lines
      if (trimmed.length === 0) {
        i += 1;
        continue;
      }

      // 0. Orca inline visual directive: ::orca-visual{file="..." title="..."} (single or multi-line)
      if (trimmed.toLowerCase().startsWith('::orca-visual{')) {
        let combined = trimmed;
        let endIdx = i;
        while (!combined.includes('}') && endIdx + 1 < total && endIdx - i < 4) {
          endIdx += 1;
          combined += ' ' + lines[endIdx].trim();
        }
        const parsedVisual = parseVisualDirective(combined);
        if (parsedVisual) {
          const vb = makeEmptyBlock('visual');
          vb.rawText = combined;
          vb.visualFile = parsedVisual.file;
          vb.visualTitle = parsedVisual.title;
          blocks.push(vb);
          i = endIdx + 1;
          continue;
        }
      }

      // 1. Fenced code block (```lang ... ``` or ~~~lang ... ~~~, supporting nested 4+ fence lengths)
      const fenceMatch = /^(`{3,}|~{3,})(.*)$/.exec(trimmed);
      if (fenceMatch) {
        const fenceSeq = fenceMatch[1];
        const fenceChar = fenceSeq.charAt(0);
        const fenceLen = fenceSeq.length;
        const lang = fenceMatch[2].trim();
        const codeLines: string[] = [];
        i += 1;
        while (i < total) {
          const closeTrim = lines[i].trim();
          let isClosingFence = closeTrim.length >= fenceLen;
          if (isClosingFence) {
            for (let k = 0; k < closeTrim.length; k++) {
              if (closeTrim.charAt(k) !== fenceChar) {
                isClosingFence = false;
                break;
              }
            }
          }
          if (isClosingFence) {
            i += 1;
            break;
          }
          codeLines.push(lines[i]);
          i += 1;
        }
        const cb = makeEmptyBlock('code');
        cb.language = lang;
        cb.rawText = codeLines.join('\n');
        blocks.push(cb);
        continue;
      }

      // 2. Horizontal rule (---, ***, ___)
      if (/^([-*_])\1{2,}$/.test(trimmed.replace(/\s+/g, ''))) {
        blocks.push(makeEmptyBlock('hr'));
        i += 1;
        continue;
      }

      // 3. Heading (# .. ######)
      const headingMatch = /^(#{1,6})\s+(.*)$/.exec(trimmed);
      if (headingMatch) {
        const hb = makeEmptyBlock('heading');
        hb.level = headingMatch[1].length;
        hb.rawText = headingMatch[2].trim();
        hb.spans = MarkdownParser.parseInline(hb.rawText);
        blocks.push(hb);
        i += 1;
        continue;
      }

      // 4. Table (| header | + | --- |)
      if (trimmed.indexOf('|') >= 0 && i + 1 < total && MarkdownParser.isTableSeparator(lines[i + 1])) {
        const tableStart = i;
        const headers = MarkdownParser.parseTableRow(line);
        const rows: string[][] = [];
        let columnCount = headers.length;
        i += 2;
        while (i < total) {
          const rLine = lines[i].trim();
          if (rLine.length === 0 || rLine.indexOf('|') < 0) {
            break;
          }
          const row = MarkdownParser.parseTableRow(rLine);
          columnCount = Math.max(columnCount, row.length);
          rows.push(row);
          i += 1;
        }
        for (const row of [headers, ...rows]) {
          while (row.length < columnCount) {
            row.push('');
          }
        }
        const tb = makeEmptyBlock('table');
        tb.rawText = lines.slice(tableStart, i).join('\n');
        tb.tableHeaders = headers;
        tb.tableRows = rows;
        blocks.push(tb);
        continue;
      }

      // 5. Blockquote (> ...)
      if (trimmed.startsWith('>')) {
        const quoteLines: string[] = [];
        while (i < total && lines[i].trim().startsWith('>')) {
          const stripped = lines[i].trim().replace(/^>\s?/, '');
          quoteLines.push(stripped);
          i += 1;
        }
        const quoteText = quoteLines.join('\n').trim();
        const qb = makeEmptyBlock('quote');
        qb.rawText = quoteText;
        qb.spans = MarkdownParser.parseInline(quoteText);
        blocks.push(qb);
        continue;
      }

      // 6. Unordered list item (- / * / + / •)
      const ulMatch = /^(\s*)([-*+•])\s+(.*)$/.exec(line);
      if (ulMatch) {
        const leadingSpaces = ulMatch[1].replace(/\t/g, '  ').length;
        const indentLevel = Math.min(3, Math.floor(leadingSpaces / 2));
        const itemText = ulMatch[3].trim();
        const bullet = indentLevel === 0 ? '•' : (indentLevel === 1 ? '◦' : '▪');
        MarkdownParser.pushListItemWithImages(blocks, indentLevel, false, bullet, itemText, seenSvgKeys);
        i += 1;
        continue;
      }

      // 7. Ordered list item (1. / 2) )
      const olMatch = /^(\s*)(\d+[.)])\s+(.*)$/.exec(line);
      if (olMatch) {
        const leadingSpaces = olMatch[1].replace(/\t/g, '  ').length;
        const indentLevel = Math.min(3, Math.floor(leadingSpaces / 2));
        const marker = olMatch[2];
        const itemText = olMatch[3].trim();
        MarkdownParser.pushListItemWithImages(blocks, indentLevel, true, marker, itemText, seenSvgKeys);
        i += 1;
        continue;
      }

      // 8. Normal paragraph (merge contiguous plain lines until blank or block start)
      const paraLines: string[] = [trimmed];
      i += 1;
      while (i < total) {
        const nextLine = lines[i];
        const nextTrim = nextLine.trim();
        if (
          nextTrim.length === 0 ||
          /^(`{3,}|~{3,})/.test(nextTrim) ||
          nextTrim.startsWith('>') ||
          nextTrim.toLowerCase().startsWith('::orca-visual{') ||
          /^(#{1,6})\s+/.test(nextTrim) ||
          /^(\s*)([-*+•])\s+/.test(nextLine) ||
          /^(\s*)(\d+[.)])\s+/.test(nextLine) ||
          /^([-*_])\1{2,}$/.test(nextTrim.replace(/\s+/g, '')) ||
          (nextTrim.indexOf('|') >= 0 && i + 1 < total && MarkdownParser.isTableSeparator(lines[i + 1]))
        ) {
          break;
        }
        paraLines.push(nextTrim);
        i += 1;
      }
      const paraText = paraLines.join('\n');
      MarkdownParser.pushParagraphWithImages(blocks, paraText, seenSvgKeys);
    }

    return blocks;
  }
}
