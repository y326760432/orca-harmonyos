/* Review data only. These values never reach a desktop host. */
const mediaPath = '../entry/src/main/resources/base/media/';
const demoRoot = '/Users/demo/orca/projects';
const windowsRoot = 'C:\\Users\\demo\\orca\\projects';
// Embed the original brand assets so a standalone prototype preview can load them.
const agents = {
  antigravity: {
    title: 'Antigravity',
    summary: '多步规划推理与全栈开发助手',
    icon: 'data:image/png;base64,' +
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAMAAACdt4HsAAABYlBMVEVHcEw5iPw2i/IziPztaDo3ifeJwGA6iPhkhug3ifjtVEg6' +
      'ivgujO00h/8wivRztHQ0iftrgdLrhy41ifA0iPs+mMJNrp7rWEgwifjgryrcVmJ4wXDiUlmPeMCGxWK3w0FhprPZVmJato0pktxV' +
      'jflCqKqjbqeLxWKQeL/opSZBp6z1Uj3Xuy01ifwwiPg1h/87if8wh/wvivRCiv4vi+8zktxNjPsvjek1ltEwj+Q5nMTwV0BDpK9R' +
      'g+hZifJ5e8tMq6C7ZHk+h/k2h/nOW2lXsJBAn7mGdrx1vG9dgd1Jh/SebZ3lU07meDlitoKuZo1kfszdWlOgvlBWk69wgttBhe/I' +
      'a14/iOTaZ01Cj87gpSxzfbOHdqeVcaxMh9O7uz90loxwiKFah77GelWfrVdToKGSe4uud2+kcIXlky6Sm22+qENyp37Mh0iHq2pf' +
      'po6tmVeuh2LSszGJhonJlkKWi3VeO12PAAAALXRSTlMARBro/o/8f/1lxVMt8q79vAf6/cv6i23YVBo4QcePmg6TzuC5S3QaM6re' +
      '4bufpM1dAAADxklEQVRYhZ2X+T9iURTAXz2VVIQYxowxY4wxM7wShWwVSrIvlchStopR+P/n3O0t3tqcH933/d5zzj339sFxBjE4' +
      '0dOz3dbxwegbI/z09AEE221tsf9STJyC4IEIYh2t83+aTVEAht+t8l+aRPC4TVJoNYfBi4tms3b6+voIhjw2fG1JcAFRq9WwoJxv' +
      '2wdB7GMrBcgE5e18Pr8fy7ZSxPgBRKVSe35+fmyUy2VsiMU+WU8A85UKCBpIcAKCbDZrOYURkkDlqfpcbSDDyUl+HxmspjB84HQ6' +
      'nyCq1epbo3F3d0INVlNwyniIO2RYW0OGbkv8kNOZTnd1ddXr9cvLt5e3WzDEicHanRjGfB3zl5cvL7e39/fxeBwMFmvA/E79LwQI' +
      'rmSGtX0rwzSUTqd3dtYBv7k5PLyCOEOGXWywUEP3MObXAUcCMBSvzs62qMFKDV0if4ji+rpYLIJhaxcbzPlxzK+uLi5ubBz2AS8z' +
      '7MbXzGepX+L7+gqFAjLsIcM5TsL8Un9T8oVSqbS3t7dSTFGDqYDxCwtzc8DnmCGVOscGs4MckvjC3OzsbC6XWyqVNsFAFLs/zFog' +
      '7Y/w+RwyLG1Khs9mLZDx8/PRaDSHFZugoAZjvlvOR6Mzvb29x8fHS0s4CWRInf80FIwp+RlqOMaGoxWkMG5Cv5Kfnp5KJpMJ0QCK' +
      'lHETfsl5wKeQIJkARYYYQGHEj0j8DOGxAAyZDBja25HAqAlj8v0RHgqFiAAZlrHhyGXUAjUPIYiG5XZQGDWhT1F/iPKCMCk3tOs/' +
      'rXbF/qGQz+9wu12dvDAZDCbCCSRACpuuwE3nj/C8h/3dFhCCwWA4HIlEkMGhK+iU56/4zI0F4Qwx6AogAbw/4t3KJRsxkBzsOrxX' +
      'xqvOSm5wa9EQDjpAwHeqV11YgAyR7zqCUfEAfFrLAZZCJKJ9kHapgZoHZReLiHi01jmX2AC/doYu0aBdwyi7QSG9LvvENmiterUn' +
      'QB50GsLaNTjEG6A/6zwzaBXJTlA9AlLYBGYYUa15WAJJfZ7jBphBvcsAK0BvzHB4BWRACtUKK4A34jnOzwzv9/GzBPQvOw67QA3v' +
      'NvIyPmDMw2ERQTCsPMkA8NPoDdObISl8NAdFCh46gkZHyMImCEQh/7aX8gPmPLxbzCBl20l+RKwUwIpACrFfbsZr31JVeAVqoJfG' +
      'y34E9F/bd+GhBgEPg53xGs+YXriYAU0NT/PXeUW0w8EM3Zyr9f3lOTg4fqq1+lm4icDHEd7kBmiFF58mz9n40IDL2r8yqiQCvN/+' +
      'D+aPcPZ+RgT3AAAAAElFTkSuQmCC'
  },
  codex: {
    title: 'Codex',
    summary: '高效代码生成与命令行执行助手',
    icon: 'data:image/svg+xml;base64,' +
      'PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgd2lkdGg9IjY0IiBoZWln' +
      'aHQ9IjY0IiBmaWxsPSIjMUYyOTM3IiBmaWxsLXJ1bGU9ImV2ZW5vZGQiPg0KICA8cGF0aCBkPSJNOS4yMDUgOC42NTh2LTIuMjZj' +
      'MC0uMTkuMDcyLS4zMzMuMjM4LS40MjhsNC41NDMtMi42MTZjLjYxOS0uMzU3IDEuMzU2LS41MjMgMi4xMTctLjUyMyAyLjg1NCAw' +
      'IDQuNjYyIDIuMjEyIDQuNjYyIDQuNTY2IDAgLjE2NyAwIC4zNTctLjAyNC41NDdsLTQuNzEtMi43NTlhLjc5Ny43OTcgMCAwMC0u' +
      'ODU2IDBsLTUuOTcgMy40NzN6bTEwLjYwOSA4LjhWMTIuMDZjMC0uMzMzLS4xNDMtLjU3LS40MjktLjczN2wtNS45Ny0zLjQ3MyAx' +
      'Ljk1LTEuMTE4YS40MzMuNDMzIDAgMDEuNDc2IDBsNC41NDMgMi42MTdjMS4zMDkuNzYgMi4xODkgMi4zNzggMi4xODkgMy45NDgg' +
      'MCAxLjgwOC0xLjA3IDMuNDczLTIuNzYgNC4xNjN6TTcuODAyIDEyLjcwM2wtMS45NS0xLjE0MmMtLjE2Ny0uMDk1LS4yMzktLjIz' +
      'OC0uMjM5LS40MjhWNS44OTljMC0yLjU0NSAxLjk1LTQuNDcyIDQuNTkxLTQuNDcyIDEgMCAxLjkyNy4zMzMgMi43MTIuOTI4TDgu' +
      'MjMgNS4wNjdjLS4yODUuMTY2LS40MjguNDA0LS40MjguNzM3djYuODk4ek0xMiAxNS4xMjhsLTIuNzk1LTEuNTd2LTMuMzNMMTIg' +
      'OC42NThsMi43OTUgMS41N3YzLjMzTDEyIDE1LjEyOHptMS43OTYgNy4yM2MtMSAwLTEuOTI3LS4zMzItMi43MTItLjkyN2w0LjY4' +
      'Ni0yLjcxMmMuMjg1LS4xNjYuNDI4LS40MDQuNDI4LS43Mzd2LTYuODk4bDEuOTc0IDEuMTQyYy4xNjcuMDk1LjIzOC4yMzguMjM4' +
      'LjQyOHY1LjIzM2MwIDIuNTQ1LTEuOTc0IDQuNDcyLTQuNjE0IDQuNDcyem0tNS42MzctNS4zMDNsLTQuNTQ0LTIuNjE3Yy0xLjMw' +
      'OC0uNzYxLTIuMTg4LTIuMzc4LTIuMTg4LTMuOTQ4QTQuNDgyIDQuNDgyIDAgMDE0LjIxIDYuMzI3djUuNDIzYzAgLjMzMy4xNDMu' +
      'NTcxLjQyOC43MzhsNS45NDcgMy40NDktMS45NSAxLjExOGEuNDMyLjQzMiAwIDAxLS40NzYgMHptLS4yNjIgMy45Yy0yLjY4OCAw' +
      'LTQuNjYyLTIuMDIxLTQuNjYyLTQuNTE5IDAtLjE5LjAyNC0uMzguMDQ3LS41N2w0LjY4NiAyLjcxYy4yODYuMTY3LjU3MS4xNjcu' +
      'ODU2IDBsNS45Ny0zLjQ0OHYyLjI2YzAgLjE5LS4wNy4zMzMtLjIzNy40MjhsLTQuNTQzIDIuNjE2Yy0uNjE5LjM1Ny0xLjM1Ni41' +
      'MjMtMi4xMTcuNTIzem01Ljg5OSAyLjgzYTUuOTQ3IDUuOTQ3IDAgMDA1LjgyNy00Ljc1NkMyMi4yODcgMTguMzM5IDI0IDE1Ljg0' +
      'IDI0IDEzLjI5NmMwLTEuNjY1LS43MTMtMy4yODItMS45OTgtNC40NDguMTE5LS41LjE5LS45OTkuMTktMS40OTggMC0zLjQwMS0y' +
      'Ljc1OS01Ljk0Ny01Ljk0Ni01Ljk0Ny0uNjQyIDAtMS4yNi4wOTUtMS44OC4zMUE1Ljk2MiA1Ljk2MiAwIDAwMTAuMjA1IDBhNS45' +
      'NDcgNS45NDcgMCAwMC01LjgyNyA0Ljc1N0MxLjcxMyA1LjQ0NyAwIDcuOTQ1IDAgMTAuNDljMCAxLjY2Ni43MTMgMy4yODMgMS45' +
      'OTggNC40NDgtLjExOS41LS4xOSAxLS4xOSAxLjQ5OSAwIDMuNDAxIDIuNzU5IDUuOTQ2IDUuOTQ2IDUuOTQ2LjY0MiAwIDEuMjYt' +
      'LjA5NSAxLjg4LS4zMDlhNS45NiA1Ljk2IDAgMDA0LjE2MiAxLjcxM3oiLz4NCjwvc3ZnPg0K'
  }
};

const demoHosts = [
  { id: 'mac', name: 'Mac-Studio', endpoint: 'ws://192.0.2.10:6768', relay: true, last: '刚刚', root: demoRoot },
  { id: 'windows', name: 'DESKTOP-ORCA', endpoint: 'ws://192.0.2.20:6768', relay: false, last: '12 分钟前', root: windowsRoot }
];

const demoSessions = {
  codex: { title: '核对文件预览交互', agent: 'Codex', status: 'idle', updated: '刚刚', preview: '已检查 Markdown、HTML 预览和带行号的代码链接。' },
  review: { title: '确认原型审核范围', agent: 'Antigravity', status: 'attention', unread: true, updated: '6 分钟前', preview: '需要确认要审核的页面与状态。' },
  terminal: { title: 'Terminal 1', agent: 'Terminal', kind: 'terminal', status: 'idle', updated: '12 分钟前', preview: '构建任务执行完成，等待下一条指令。' },
  running: { title: '整理会话交互状态', agent: 'Antigravity', status: 'working', unread: true, updated: '刚刚', preview: '正在阅读会话列表和工作区交互。' },
  failed: { title: '同步工作区会话', agent: 'Codex', status: 'error', updated: '25 分钟前', preview: '连接中断，点击进入后重试。' }
};

const demoGroups = [
  { id: 'harmony', name: 'orca-harmonyos', branch: 'master', sessions: ['codex', 'review', 'terminal'] },
  { id: 'workspace', name: 'orca-workspace', branch: 'main', sessions: ['running', 'failed'] },
  { id: 'notes', name: 'notes', branch: 'main', sessions: [], collapsed: true }
];

const readmeSource = [
  '# Orca HarmonyOS Client', '', '这是 Orca 的 HarmonyOS 客户端。', '',
  '## 界面与交互', '', '- 在主机列表配对桌面主机。', '- 在工作区搜索、筛选和打开会话。',
  '- 从会话打开文件预览。', '', '## 文件预览', '',
  '查看 [示例页面](preview.html) 或 [NativeChatPage.ets:12–15](NativeChatPage.ets#L12-L15)。', '',
  '> 此文档用于演示 Markdown 渲染及文件链接。'
].join('\n');

const htmlSource = [
  '<!doctype html>', '<html lang="zh-CN">', '<meta charset="utf-8">',
  '<meta name="viewport" content="width=device-width, initial-scale=1">',
  '<title>工作区预览</title>',
  '<style>body { font: 15px/1.6 system-ui; padding: 16px; color: #111827; background: #f4f6f9 } section { background: #fff; border: 1px solid #e1e6ee; border-radius: 14px; padding: 16px }</style>',
  '<section><h1>工作区预览</h1><p>orca-harmonyos · master</p><p>本文件用于演示 HTML 预览与源码切换。</p></section>',
  '</html>'
].join('\n');

const codeSource = [
  '// 原生对话页输入栏与发送按钮控制',
  'import { router } from "@kit.ArkUI";',
  '',
  '@Entry',
  '@Component',
  'struct NativeChatPage {',
  '  @State inputText: string = "";',
  '  @State isWorking: boolean = false;',
  '  private maxDraftLength: number = 4096;',
  '',
  '  private canSubmit(): boolean {',
  '    const trimmed = this.inputText.trim();',
  '    return this.isWorking || (trimmed.length > 0 && trimmed.length <= this.maxDraftLength);',
  '  }',
  '',
  '  build() {',
  '    Column() {',
  '      Row({ space: 8 }) {',
  '        Button("+")',
  '        TextArea({ placeholder: "发消息给 Agent...", text: this.inputText })',
  '        Button(this.isWorking && !this.inputText.trim() ? "停止" : "发送")',
  '          .enabled(this.canSubmit())',
  '      }',
  '      .width("100%")',
  '    }',
  '  }',
  '}',
  ''
].join('\n');

const demoFiles = {
  readme: { name: 'README.md', path: 'README.md', kind: 'markdown', source: readmeSource },
  html: { name: 'preview.html', path: 'preview.html', kind: 'html', source: htmlSource },
  code: { name: 'NativeChatPage.ets', path: 'entry/src/main/ets/pages/NativeChatPage.ets', kind: 'code', source: codeSource, lines: [18, 22] },
  missing: { name: 'missing.md', path: 'docs/missing.md', kind: 'error' }
};

const sampleImage = { name: 'orca-icon.png', kind: 'image', url: `${mediaPath}startIcon.png`, size: '12 KB' };
const sampleFile = { name: 'README.md', kind: 'file', fileId: 'readme', size: '463 B' };

const terminalActions = {
  interrupt: ['中止 Ctrl+C', '^C'], escape: ['Esc', '已发送 Esc'], mode: ['切模式 Shift+Tab', '已切换 Agent 模式'],
  enter: ['回车', '$'], refresh: ['刷新屏幕', '终端屏幕已刷新']
};

const demoModelsByAgent = {
  antigravity: [
    { id: 'gemini-3-flash', label: '快速', detail: 'Gemini 3 Flash · 响应快，适合日常开发', badge: '默认' },
    { id: 'gemini-3-pro', label: 'Gemini 3 Pro', detail: '强推理与多步骤代码重构' },
    { id: 'claude-sonnet-4', label: 'Claude Sonnet 4', detail: '长上下文分析与架构设计' }
  ],
  codex: [
    { id: 'gpt-5.3-codex', label: 'GPT-5.3 Codex', detail: '高精度代码生成与命令行工具调用', badge: '默认' },
    { id: 'gpt-5.3-codex-mini', label: 'Codex Mini', detail: '轻量快速补全与简单修改' },
    { id: 'o4-mini', label: 'o4-mini', detail: '复杂排错与算法推理' }
  ]
};

const demoVoiceSnippets = [
  '帮我把代码预览页改成带行号和语法高亮的样式',
  '把输入框底部的模型切换和语音输入也核对一下',
  '检查一下重新连接后会话列表会不会保留缓存'
];
