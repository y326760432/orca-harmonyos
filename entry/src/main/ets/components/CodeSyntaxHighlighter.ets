import { ThemePalette } from '../theme/AppTheme';

export type SyntaxTokenKind =
  | 'plain'
  | 'keyword'
  | 'decorator'
  | 'type'
  | 'func'
  | 'string'
  | 'number'
  | 'comment'
  | 'tag'
  | 'attr'
  | 'punct';

export interface SyntaxToken {
  kind: SyntaxTokenKind;
  text: string;
}

const CODE_KEYWORDS: Set<string> = new Set([
  'import', 'export', 'from', 'as', 'default', 'struct', 'class', 'interface', 'type', 'enum',
  'extends', 'implements', 'const', 'let', 'var', 'function', 'return', 'if', 'else', 'for',
  'while', 'do', 'switch', 'case', 'break', 'continue', 'try', 'catch', 'finally', 'throw',
  'new', 'this', 'super', 'async', 'await', 'private', 'public', 'protected', 'static',
  'readonly', 'void', 'typeof', 'instanceof', 'in', 'of', 'def', 'elif', 'pass', 'with',
  'lambda', 'yield', 'fn', 'pub', 'mut', 'match', 'impl', 'trait', 'package', 'func',
  'defer', 'go', 'select', 'chan', 'struct', 'val', 'fun', 'when', 'object', 'override'
]);

const CODE_LITERALS: Set<string> = new Set([
  'true', 'false', 'null', 'undefined', 'NaN', 'Infinity', 'None', 'True', 'False'
]);

const CODE_PRIMITIVES: Set<string> = new Set([
  'string', 'number', 'boolean', 'any', 'unknown', 'never', 'object', 'int', 'float',
  'double', 'bool', 'char', 'u8', 'u16', 'u32', 'u64', 'i32', 'i64', 'usize', 'f32', 'f64'
]);

const HASH_COMMENT_EXTS: Set<string> = new Set([
  'py', 'pyi', 'sh', 'bash', 'zsh', 'fish', 'yaml', 'yml', 'toml', 'ps1', 'psm1', 'rb', 'pl', 'r', 'conf', 'ini', 'env', 'dockerfile', 'makefile'
]);

const MARKUP_EXTS: Set<string> = new Set(['html', 'htm', 'xhtml', 'xml', 'svg', 'plist']);
const MARKDOWN_EXTS: Set<string> = new Set(['md', 'mdx', 'markdown', 'mkd']);
const JSON_EXTS: Set<string> = new Set(['json', 'json5', 'jsonc']);

const PUNCT_CHARS = '{}()[];,.:=+-*/<>!&|?';

export class CodeSyntaxHighlighter {
  static languageLabelFor(extOrLang: string): string {
    const k = extOrLang.trim().toLowerCase();
    if (k === 'ets' || k === 'arkts') {
      return 'ArkTS';
    }
    if (k === 'ts' || k === 'typescript') {
      return 'TypeScript';
    }
    if (k === 'tsx') {
      return 'TSX';
    }
    if (k === 'js' || k === 'mjs' || k === 'cjs' || k === 'javascript') {
      return 'JavaScript';
    }
    if (k === 'jsx') {
      return 'JSX';
    }
    if (k === 'html' || k === 'htm' || k === 'xhtml') {
      return 'HTML';
    }
    if (k === 'svg') {
      return 'SVG';
    }
    if (k === 'xml') {
      return 'XML';
    }
    if (k === 'css') {
      return 'CSS';
    }
    if (k === 'scss' || k === 'sass' || k === 'less') {
      return k.toUpperCase();
    }
    if (k === 'json') {
      return 'JSON';
    }
    if (k === 'json5') {
      return 'JSON5';
    }
    if (k === 'md' || k === 'mdx' || k === 'markdown') {
      return 'Markdown';
    }
    if (k === 'py' || k === 'python') {
      return 'Python';
    }
    if (k === 'go' || k === 'golang') {
      return 'Go';
    }
    if (k === 'rs' || k === 'rust') {
      return 'Rust';
    }
    if (k === 'java') {
      return 'Java';
    }
    if (k === 'kt' || k === 'kts' || k === 'kotlin') {
      return 'Kotlin';
    }
    if (k === 'swift') {
      return 'Swift';
    }
    if (k === 'c') {
      return 'C';
    }
    if (k === 'cpp' || k === 'cc' || k === 'cxx' || k === 'hpp') {
      return 'C++';
    }
    if (k === 'sh' || k === 'bash' || k === 'zsh' || k === 'shell') {
      return 'Shell';
    }
    if (k === 'ps1' || k === 'powershell' || k === 'pwsh') {
      return 'PowerShell';
    }
    if (k === 'yaml' || k === 'yml') {
      return 'YAML';
    }
    if (k === 'sql') {
      return 'SQL';
    }
    if (k === 'txt' || k === 'text') {
      return 'Text';
    }
    return k.length > 0 ? k.toUpperCase() : 'Code';
  }

  static colorForToken(kind: SyntaxTokenKind, theme: ThemePalette): string {
    if (kind === 'keyword') {
      return theme.synKeyword;
    }
    if (kind === 'decorator') {
      return theme.synDecorator;
    }
    if (kind === 'type') {
      return theme.synType;
    }
    if (kind === 'func') {
      return theme.synFunc;
    }
    if (kind === 'string') {
      return theme.synString;
    }
    if (kind === 'number') {
      return theme.synNumber;
    }
    if (kind === 'comment') {
      return theme.synComment;
    }
    if (kind === 'tag') {
      return theme.synTag;
    }
    if (kind === 'attr') {
      return theme.synAttr;
    }
    if (kind === 'punct') {
      return theme.synPunct;
    }
    return theme.codeText;
  }

  static tokenizeLine(line: string, extOrLang: string): SyntaxToken[] {
    if (!line || line.length === 0) {
      return [{ kind: 'plain', text: ' ' }];
    }
    // Skip heavy tokenization for ultra-long minified single lines
    if (line.length > 1600) {
      return [{ kind: 'plain', text: line }];
    }
    const lower = extOrLang.trim().toLowerCase();
    if (MARKUP_EXTS.has(lower)) {
      return CodeSyntaxHighlighter.tokenizeMarkupLine(line);
    }
    if (MARKDOWN_EXTS.has(lower)) {
      return CodeSyntaxHighlighter.tokenizeMarkdownLine(line);
    }
    return CodeSyntaxHighlighter.tokenizeCodeLine(line, lower);
  }

  private static pushToken(out: SyntaxToken[], kind: SyntaxTokenKind, text: string): void {
    if (text.length === 0) {
      return;
    }
    if (out.length > 0 && out[out.length - 1].kind === kind) {
      out[out.length - 1].text += text;
      return;
    }
    out.push({ kind, text });
  }

  private static tokenizeMarkdownLine(line: string): SyntaxToken[] {
    const out: SyntaxToken[] = [];
    if (/^\s*#{1,6}\s/.test(line)) {
      out.push({ kind: 'keyword', text: line });
      return out;
    }
    if (/^\s*>/.test(line)) {
      out.push({ kind: 'comment', text: line });
      return out;
    }
    const listMatch = /^(\s*(?:[-*+]|\d+\.)\s)(.*)$/.exec(line);
    if (listMatch) {
      out.push({ kind: 'punct', text: listMatch[1] });
      if (listMatch[2].length > 0) {
        out.push({ kind: 'plain', text: listMatch[2] });
      }
      return out;
    }
    if (/^\s*```/.test(line)) {
      out.push({ kind: 'decorator', text: line });
      return out;
    }
    out.push({ kind: 'plain', text: line });
    return out;
  }

  private static tokenizeMarkupLine(line: string): SyntaxToken[] {
    const out: SyntaxToken[] = [];
    const len = line.length;
    let i = 0;
    while (i < len) {
      if (line.startsWith('<!--', i)) {
        const end = line.indexOf('-->', i + 4);
        const slice = end >= 0 ? line.slice(i, end + 3) : line.slice(i);
        CodeSyntaxHighlighter.pushToken(out, 'comment', slice);
        i += slice.length;
        continue;
      }
      if (line.charAt(i) === '<') {
        const close = line.indexOf('>', i + 1);
        if (close < 0) {
          CodeSyntaxHighlighter.pushToken(out, 'plain', line.slice(i));
          break;
        }
        const tagBody = line.slice(i + 1, close);
        const tagMatch = /^([/!]?[A-Za-z][\w:-]*)([\s\S]*)$/.exec(tagBody);
        if (!tagMatch) {
          CodeSyntaxHighlighter.pushToken(out, 'plain', line.slice(i, close + 1));
        } else {
          CodeSyntaxHighlighter.pushToken(out, 'punct', '<');
          CodeSyntaxHighlighter.pushToken(out, 'tag', tagMatch[1]);
          const rest = tagMatch[2];
          let j = 0;
          while (j < rest.length) {
            const attrMatch = /^(\s+)([A-Za-z_:@][\w:.-]*)(\s*=\s*)?/.exec(rest.slice(j));
            if (attrMatch) {
              CodeSyntaxHighlighter.pushToken(out, 'plain', attrMatch[1]);
              CodeSyntaxHighlighter.pushToken(out, 'attr', attrMatch[2]);
              j += attrMatch[1].length + attrMatch[2].length;
              if (attrMatch[3]) {
                CodeSyntaxHighlighter.pushToken(out, 'punct', attrMatch[3]);
                j += attrMatch[3].length;
                const q = rest.charAt(j);
                if (q === '"' || q === '\'') {
                  const qEnd = rest.indexOf(q, j + 1);
                  const val = qEnd >= 0 ? rest.slice(j, qEnd + 1) : rest.slice(j);
                  CodeSyntaxHighlighter.pushToken(out, 'string', val);
                  j += val.length;
                }
              }
            } else {
              CodeSyntaxHighlighter.pushToken(out, 'plain', rest.charAt(j));
              j += 1;
            }
          }
          CodeSyntaxHighlighter.pushToken(out, 'punct', '>');
        }
        i = close + 1;
        continue;
      }
      const nextTag = line.indexOf('<', i);
      const text = nextTag >= 0 ? line.slice(i, nextTag) : line.slice(i);
      CodeSyntaxHighlighter.pushToken(out, 'plain', text);
      i += text.length;
    }
    return out.length > 0 ? out : [{ kind: 'plain', text: ' ' }];
  }

  private static tokenizeCodeLine(line: string, lowerExt: string): SyntaxToken[] {
    const out: SyntaxToken[] = [];
    const hashComment = HASH_COMMENT_EXTS.has(lowerExt);
    const isJson = JSON_EXTS.has(lowerExt);
    const len = line.length;
    let i = 0;

    while (i < len) {
      const ch = line.charAt(i);
      const next = i + 1 < len ? line.charAt(i + 1) : '';

      if (ch === '/' && next === '/') {
        CodeSyntaxHighlighter.pushToken(out, 'comment', line.slice(i));
        break;
      }
      if (ch === '/' && next === '*') {
        const end = line.indexOf('*/', i + 2);
        const slice = end >= 0 ? line.slice(i, end + 2) : line.slice(i);
        CodeSyntaxHighlighter.pushToken(out, 'comment', slice);
        i += slice.length;
        continue;
      }
      if (hashComment && ch === '#') {
        CodeSyntaxHighlighter.pushToken(out, 'comment', line.slice(i));
        break;
      }
      if (ch === '"' || ch === '\'' || ch === '`') {
        let j = i + 1;
        while (j < len && line.charAt(j) !== ch) {
          if (line.charAt(j) === '\\') {
            j += 1;
          }
          j += 1;
        }
        const slice = line.slice(i, Math.min(len, j + 1));
        const isJsonKey = isJson && /^\s*:/.test(line.slice(j + 1));
        CodeSyntaxHighlighter.pushToken(out, isJsonKey ? 'attr' : 'string', slice);
        i += slice.length;
        continue;
      }
      if (ch === '@' && /[A-Za-z_]/.test(next)) {
        const m = /^@[A-Za-z_]\w*/.exec(line.slice(i));
        if (m) {
          CodeSyntaxHighlighter.pushToken(out, 'decorator', m[0]);
          i += m[0].length;
          continue;
        }
      }
      if (ch >= '0' && ch <= '9') {
        const m = /^(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)/.exec(line.slice(i));
        if (m) {
          CodeSyntaxHighlighter.pushToken(out, 'number', m[0]);
          i += m[0].length;
          continue;
        }
      }
      if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || ch === '_' || ch === '$') {
        const m = /^[A-Za-z_$][\w$]*/.exec(line.slice(i));
        if (m) {
          const word = m[0];
          const after = line.slice(i + word.length);
          let kind: SyntaxTokenKind = 'plain';
          if (CODE_KEYWORDS.has(word)) {
            kind = 'keyword';
          } else if (CODE_LITERALS.has(word)) {
            kind = 'number';
          } else if (CODE_PRIMITIVES.has(word) || /^[A-Z][A-Za-z0-9_]*$/.test(word)) {
            kind = 'type';
          } else if (/^\s*\(/.test(after)) {
            kind = 'func';
          }
          CodeSyntaxHighlighter.pushToken(out, kind, word);
          i += word.length;
          continue;
        }
      }
      if (PUNCT_CHARS.indexOf(ch) >= 0) {
        CodeSyntaxHighlighter.pushToken(out, 'punct', ch);
        i += 1;
        continue;
      }
      CodeSyntaxHighlighter.pushToken(out, 'plain', ch);
      i += 1;
    }

    return out.length > 0 ? out : [{ kind: 'plain', text: ' ' }];
  }
}
