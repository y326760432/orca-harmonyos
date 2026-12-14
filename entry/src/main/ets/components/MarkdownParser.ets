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
  | 'table';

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
}

export class MarkdownParser {
  /**
   * Parses inline Markdown (**bold**, *italic*, `code`, ~~strike~~, [label](url))
   * into an ordered array of styled spans for HarmonyOS native Text + Span rendering.
   */
  static parseInline(input: string): MarkdownInlineSpan[] {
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
          const closeParen = input.indexOf(')', closeBracket + 2);
          if (closeParen > closeBracket + 2) {
            const label = input.slice(i + 1, closeBracket);
            let url = input.slice(closeBracket + 2, closeParen).trim();
            if (url.startsWith('<') && url.endsWith('>') && url.length > 2) {
              url = url.slice(1, url.length - 1).trim();
            }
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
          if (' \t\r\n)]}>"\'，。；、！？）'.indexOf(c) >= 0) {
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

  /**
   * Parses a Markdown document into structured blocks ready for native ArkUI rendering.
   */
  static parseBlocks(markdown: string): MarkdownBlock[] {
    const blocks: MarkdownBlock[] = [];
    if (!markdown || markdown.length === 0) {
      return blocks;
    }

    const lines = markdown.replace(/\r\n/g, '\n').split('\n');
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

      // 1. Fenced code block (```lang ... ```)
      if (trimmed.startsWith('```')) {
        const lang = trimmed.slice(3).trim();
        const codeLines: string[] = [];
        i += 1;
        while (i < total) {
          if (lines[i].trim().startsWith('```')) {
            i += 1;
            break;
          }
          codeLines.push(lines[i]);
          i += 1;
        }
        blocks.push({
          kind: 'code',
          level: 0,
          ordered: false,
          marker: '',
          language: lang,
          rawText: codeLines.join('\n'),
          spans: [],
          tableHeaders: [],
          tableRows: []
        });
        continue;
      }

      // 2. Horizontal rule (---, ***, ___)
      if (/^([-*_])\1{2,}$/.test(trimmed.replace(/\s+/g, ''))) {
        blocks.push({
          kind: 'hr',
          level: 0,
          ordered: false,
          marker: '',
          language: '',
          rawText: '',
          spans: [],
          tableHeaders: [],
          tableRows: []
        });
        i += 1;
        continue;
      }

      // 3. Heading (# .. ######)
      const headingMatch = /^(#{1,6})\s+(.*)$/.exec(trimmed);
      if (headingMatch) {
        const level = headingMatch[1].length;
        const content = headingMatch[2].trim();
        blocks.push({
          kind: 'heading',
          level,
          ordered: false,
          marker: '',
          language: '',
          rawText: content,
          spans: MarkdownParser.parseInline(content),
          tableHeaders: [],
          tableRows: []
        });
        i += 1;
        continue;
      }

      // 4. Table (| header | + | --- |)
      if (trimmed.indexOf('|') >= 0 && i + 1 < total && MarkdownParser.isTableSeparator(lines[i + 1])) {
        const headers = MarkdownParser.parseTableRow(line);
        const rows: string[][] = [];
        i += 2;
        while (i < total) {
          const rLine = lines[i].trim();
          if (rLine.length === 0 || rLine.indexOf('|') < 0) {
            break;
          }
          rows.push(MarkdownParser.parseTableRow(rLine));
          i += 1;
        }
        blocks.push({
          kind: 'table',
          level: 0,
          ordered: false,
          marker: '',
          language: '',
          rawText: '',
          spans: [],
          tableHeaders: headers,
          tableRows: rows
        });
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
        blocks.push({
          kind: 'quote',
          level: 0,
          ordered: false,
          marker: '',
          language: '',
          rawText: quoteText,
          spans: MarkdownParser.parseInline(quoteText),
          tableHeaders: [],
          tableRows: []
        });
        continue;
      }

      // 6. Unordered list item (- / * / + / •)
      const ulMatch = /^(\s*)([-*+•])\s+(.*)$/.exec(line);
      if (ulMatch) {
        const leadingSpaces = ulMatch[1].replace(/\t/g, '  ').length;
        const indentLevel = Math.min(3, Math.floor(leadingSpaces / 2));
        const itemText = ulMatch[3].trim();
        const bullet = indentLevel === 0 ? '•' : (indentLevel === 1 ? '◦' : '▪');
        blocks.push({
          kind: 'list-item',
          level: indentLevel,
          ordered: false,
          marker: bullet,
          language: '',
          rawText: itemText,
          spans: MarkdownParser.parseInline(itemText),
          tableHeaders: [],
          tableRows: []
        });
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
        blocks.push({
          kind: 'list-item',
          level: indentLevel,
          ordered: true,
          marker,
          language: '',
          rawText: itemText,
          spans: MarkdownParser.parseInline(itemText),
          tableHeaders: [],
          tableRows: []
        });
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
          nextTrim.startsWith('```') ||
          nextTrim.startsWith('>') ||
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
      blocks.push({
        kind: 'paragraph',
        level: 0,
        ordered: false,
        marker: '',
        language: '',
        rawText: paraText,
        spans: MarkdownParser.parseInline(paraText),
        tableHeaders: [],
        tableRows: []
      });
    }

    return blocks;
  }
}
