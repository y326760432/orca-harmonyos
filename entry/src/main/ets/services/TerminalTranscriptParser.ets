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
      // Trim trailing spaces
      resolved.push(line.replace(/[ \t]+$/g, ''));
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
}
