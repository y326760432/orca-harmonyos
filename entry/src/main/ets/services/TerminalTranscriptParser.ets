export type TerminalSegmentKind = 'text' | 'link' | 'rule';

export interface TerminalTextSegment {
  text: string;
  linkUrl: string;
  kind: TerminalSegmentKind;
}

const TERMINAL_LINK_EXTS: Set<string> = new Set([
  // HTML / Web
  'html', 'htm', 'xhtml', 'svg',
  // Markdown / Docs / Data
  'md', 'mdx', 'markdown', 'mkd', 'txt', 'log', 'csv', 'tsv', 'rst', 'adoc', 'tex',
  // Code & Config
  'ets', 'ts', 'tsx', 'js', 'jsx', 'mjs', 'cjs',
  'json', 'json5', 'jsonc', 'yaml', 'yml', 'toml', 'xml', 'plist',
  'css', 'scss', 'sass', 'less',
  'py', 'pyi', 'go', 'java', 'kt', 'kts', 'scala', 'groovy',
  'c', 'cc', 'cpp', 'cxx', 'h', 'hh', 'hpp', 'hxx', 'm', 'mm',
  'rs', 'swift', 'dart', 'rb', 'php', 'lua', 'r', 'pl', 'cs', 'fs',
  'sh', 'bash', 'zsh', 'fish', 'ps1', 'psm1', 'bat', 'cmd',
  'sql', 'graphql', 'gql', 'proto', 'thrift', 'avsc',
  'vue', 'svelte', 'astro',
  'ini', 'conf', 'cfg', 'env', 'properties', 'gradle', 'cmake', 'mk', 'diff', 'patch',
  // Images
  'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico', 'heic', 'heif', 'avif', 'tiff', 'tif'
]);

function isWordBoundaryChar(ch: string): boolean {
  if (ch.length === 0) {
    return true;
  }
  const code = ch.charCodeAt(0);
  // ASCII letters, digits, _, @
  if (
    (code >= 48 && code <= 57) ||
    (code >= 65 && code <= 90) ||
    (code >= 97 && code <= 122) ||
    code === 95 ||
    code === 64
  ) {
    return false;
  }
  return true;
}

function normalizeTerminalLinkTarget(rawMatch: string): string {
  // Normalize file.ts:42:10 -> file.ts:42 so FilePreviewService parses startLine cleanly
  const lineCol = /^(.*):(\d+):(\d+)$/.exec(rawMatch);
  if (lineCol && lineCol[1].length > 2 && !rawMatch.startsWith('http://') && !rawMatch.startsWith('https://')) {
    return `${lineCol[1]}:${lineCol[2]}`;
  }
  return rawMatch;
}

function pushSegment(out: TerminalTextSegment[], text: string, kind: TerminalSegmentKind, linkUrl: string = ''): void {
  if (text.length === 0) {
    return;
  }
  if (kind !== 'link' && out.length > 0 && out[out.length - 1].kind === kind && out[out.length - 1].linkUrl.length === 0) {
    out[out.length - 1].text += text;
  } else {
    out.push({ text, linkUrl, kind });
  }
}

const MOBILE_RULE_MAX_CHARS = 30;

function clampHorizontalRuleLine(line: string): string {
  const trimmed = line.trim();
  // Pure horizontal rule line (e.g. 80-120 cols of ─ / ━ / ═ / - / _) -> clamp so it never wraps on phone
  if (/^[─━═┄┈╌╍\-_=]{12,}$/.test(trimmed)) {
    const ch = trimmed.charAt(0);
    return ch.repeat(Math.min(trimmed.length, MOBILE_RULE_MAX_CHARS));
  }
  // Box top/bottom borders like ┌──────...┐ or └──────...┘
  const boxMatch = /^([┌╭╔└╰╚├╠])([─━═]{16,})([┐╮╗┘╯╝┤╣])$/.exec(trimmed);
  if (boxMatch) {
    const fillCh = boxMatch[2].charAt(0);
    return `${boxMatch[1]}${fillCh.repeat(Math.min(boxMatch[2].length, MOBILE_RULE_MAX_CHARS - 2))}${boxMatch[3]}`;
  }
  return line;
}

/**
 * Cleans raw PTY/VT100 terminal streams (ANSI CSI/OSC/SGR/DCS sequences, cursor moves,
 * carriage-return redraws, box-drawing chrome) into readable mobile text.
 */
export class TerminalTranscriptParser {
  /**
   * Strips ANSI/VT100 escape sequences and resolves carriage-return overwrites.
   */
  static stripAnsi(raw: string): string {
    if (!raw || raw.length === 0) {
      return '';
    }
    let text = raw;
    // Remove OSC sequences: ESC ] ... (BEL | ESC \)
    text = text.replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, '');
    // Remove DCS / APC / PM / SOS sequences: ESC [P_^X] ... ESC \
    text = text.replace(/\x1b[P_^X][\s\S]*?\x1b\\/g, '');
    // Remove CSI sequences: ESC [ ... final byte 0x40-0x7E
    // Convert cursor-down / next-line CSI sequences into newlines before stripping
    text = text.replace(/\x1b\[\d*[BE]/g, '\n');
    text = text.replace(/\x1b\[\d*;\d*[Hf]/g, '\n');
    text = text.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '');
    // Remove 2-byte ESC sequences and charset designations
    text = text.replace(/\x1b[()][0-9A-Za-z]/g, '');
    text = text.replace(/\x1b[@-Z\\-_]/g, '');
    // Remove remaining C0 control chars except \n, \r, \t
    text = text.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, '');

    // Normalize line endings and resolve single-line \r overwrites (progress bars / spinners)
    const normalized = text.replace(/\r\n/g, '\n');
    const lines = normalized.split('\n');
    const resolved: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      let line = lines[i];
      if (line.indexOf('\r') >= 0) {
        const parts = line.split('\r');
        // Keep the last non-empty overwrite segment
        let lastNonEmpty = '';
        for (let j = parts.length - 1; j >= 0; j--) {
          if (parts[j].trim().length > 0) {
            lastNonEmpty = parts[j];
            break;
          }
        }
        line = lastNonEmpty;
      }
      // Trim trailing spaces and clamp over-wide horizontal rules so they never wrap awkwardly on mobile
      resolved.push(clampHorizontalRuleLine(line.replace(/[ \t]+$/g, '')));
    }

    // Collapse >2 consecutive blank lines
    const compacted: string[] = [];
    let blankRun = 0;
    for (let i = 0; i < resolved.length; i++) {
      const l = resolved[i];
      if (l.trim().length === 0) {
        blankRun += 1;
        if (blankRun <= 1 && compacted.length > 0) {
          compacted.push('');
        }
      } else {
        blankRun = 0;
        compacted.push(l);
      }
    }
    return compacted.join('\n').trim();
  }

  /**
   * Produces a clean conversational display version of terminal output by
   * removing pure decorative TUI borders and spinner frames while preserving
   * all meaningful prose, code, and command output.
   */
  static cleanForConversation(raw: string): string {
    const plain = TerminalTranscriptParser.stripAnsi(raw);
    if (plain.length === 0) {
      return '';
    }
    const lines = plain.split('\n');
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      if (trimmed.length === 0) {
        if (out.length > 0 && out[out.length - 1] !== '') {
          out.push('');
        }
        continue;
      }
      // Skip pure horizontal rule lines made only of box-drawing characters
      if (/^[─━═┄┈╌╍\-_=]{6,}$/.test(trimmed)) {
        continue;
      }
      // Skip single braille spinner frame lines
      if (/^[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⣾⣽⣻⢿⡿⣟⣯⣷]+$/.test(trimmed)) {
        continue;
      }
      out.push(lines[i]);
    }
    while (out.length > 0 && out[out.length - 1] === '') {
      out.pop();
    }
    return out.join('\n');
  }

  /**
   * Returns a short 1-line preview string suitable for session list cards.
   */
  static extractPreview(raw: string, maxChars: number = 96): string {
    const clean = TerminalTranscriptParser.cleanForConversation(raw);
    if (clean.length === 0) {
      return '';
    }
    const lines = clean.split('\n');
    for (let i = lines.length - 1; i >= 0; i--) {
      const t = lines[i].trim();
      if (t.length >= 2) {
        return t.length > maxChars ? `${t.slice(0, maxChars)}…` : t;
      }
    }
    return '';
  }

  /**
   * Splits terminal display text into plain-text and clickable file/URL segments
   * (matching http(s)://, file://, absolute/relative paths, and standalone previewable
   * filenames such as `2048.html`, `pelican-cycling.html`, `src/app.ts:42`).
   */
  static tokenizeWithLinks(text: string): TerminalTextSegment[] {
    if (!text || text.length === 0) {
      return [];
    }
    const out: TerminalTextSegment[] = [];
    const lines = text.split('\n');
    const tokenRe = /(https?:\/\/[^\s<>'"`()[\]{}]+|file:\/\/[^\s<>'"`()[\]{}]+|(?:[A-Za-z]:[\\/]|~\/|\.\.?\/|\/)?(?:[A-Za-z0-9_.+-]+[\\/])*[A-Za-z0-9_][A-Za-z0-9_.+-]*\.([A-Za-z0-9]{1,10})(?::\d+(?::\d+|-\d+)?|#L?\d+(?:-L?\d+)?)?)/g;

    for (let li = 0; li < lines.length; li++) {
      const line = lines[li];
      const suffix = li < lines.length - 1 ? '\n' : '';
      const trimmed = line.trim();

      // Render pure horizontal divider rules in muted color so they don't overpower terminal text
      if (/^[─━═┄┈╌╍\-_=]{6,}$/.test(trimmed)) {
        pushSegment(out, `${line}${suffix}`, 'rule');
        continue;
      }

      tokenRe.lastIndex = 0;
      let cursor = 0;
      let match: RegExpExecArray | null = tokenRe.exec(line);
      while (match !== null) {
        const matchStart = match.index;
        let raw = match[0];
        const extGroup = match[2] ? match[2].toLowerCase() : '';

        if (raw.startsWith('http://') || raw.startsWith('https://') || raw.startsWith('file://')) {
          while (raw.length > 0 && /[.,;:!?'"`>\]\)]$/.test(raw)) {
            raw = raw.slice(0, raw.length - 1);
          }
        }

        const prevChar = matchStart > 0 ? line.charAt(matchStart - 1) : '';
        const nextIdx = matchStart + raw.length;
        const nextChar = nextIdx < line.length ? line.charAt(nextIdx) : '';

        let isValid = false;
        if (raw.startsWith('http://') || raw.startsWith('https://') || raw.startsWith('file://')) {
          isValid = raw.length > 8;
        } else if (extGroup.length > 0 && TERMINAL_LINK_EXTS.has(extGroup)) {
          if (isWordBoundaryChar(prevChar) && isWordBoundaryChar(nextChar)) {
            const withoutSuffix = raw.replace(/(?::\d+(?::\d+|-\d+)?|#L?\d+(?:-L?\d+)?)$/, '');
            const dotIdx = withoutSuffix.lastIndexOf('.');
            const slashIdx = Math.max(withoutSuffix.lastIndexOf('/'), withoutSuffix.lastIndexOf('\\'));
            const stem = dotIdx > slashIdx ? withoutSuffix.slice(slashIdx + 1, dotIdx) : '';
            if (stem.length > 0 && !/^\d+(\.\d+)*$/.test(withoutSuffix)) {
              isValid = true;
            }
          }
        }

        if (isValid) {
          if (matchStart > cursor) {
            pushSegment(out, line.slice(cursor, matchStart), 'text');
          }
          out.push({
            text: raw,
            linkUrl: normalizeTerminalLinkTarget(raw),
            kind: 'link'
          });
          cursor = matchStart + raw.length;
        }
        match = tokenRe.exec(line);
      }

      if (cursor < line.length) {
        pushSegment(out, `${line.slice(cursor)}${suffix}`, 'text');
      } else if (suffix.length > 0) {
        pushSegment(out, suffix, 'text');
      }
    }
    return out;
  }
}
