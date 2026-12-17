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
  },
  dsh: {
    title: 'DeepSeek Harness',
    summary: 'DeepSeek 原生 Agent Harness',
    icon: 'data:image/png;base64,' +
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAMAAACdt4HsAAAAJFBMVEVHcExNa/5Na/5Nav1Na/5Na/5Na/5Na/5Na/5Na/5Na/5Na/5wJ/S4' +
      'AAAAC3RSTlMAx94TQvSsdluSJwUKMW4AAAIOSURBVFiF7VZJgsQgCHTB/f//najRAGI6mTlOc0pUyqIAVamvfe2l2T/6xJLfOUMypRQz/01J' +
      'n51yhghw7ATelWoO5tTxcx9ETqY7HSvHB2IdKx2GAOgfTBFMXwtCG/BUFT8+rZbcsQIqnUOAIQcAyO6HRcagR2Vj8k2kdIW3s6n83MRPMqWE' +
      'D/u3KM6o7RhwKNxMZjY2MinIZHYTzGBHNBJxbqxL6flwT/ID/8GBlUpX5wmBiUCiPdUVC3CLcCXQ9QzWFnloEVWM8bPAQv9PXn+kkqaOuK39' +
      'ZHfUp3e3CC5atwDUfXFPLkXhQljGMIAruL/U2tYVHRizyADw/5JYH456zxQBGECgAMoSEqaup8lSDMArbqhog2rzuOMNBzALAC4Y3RkiJcnh' +
      '3NgK530qzAEFQUTXRRCBRcG63q07CTGQJtEZK0sl6+JIdxY5qHChg7BszYPaHrWcrt5SWE+gZqzsxoUjASiptxa9rIzbTDrvYVnVMy5fvGnx' +
      'F274k4JeZ9R64IkJP7vvkiEWPYjyE09+IBjGruZP5+v7TgCyzYiiBxUIv73SeBt9MuzanW+Jqxpkmeg2AVEYt+qF4NL2nTYRTMjWJoqHo9Ab' +
      'GXY3XF8fcUlKvV+Nn7yTtk4paDS5VXL3zmpEbA7H3eWM9lv/ynR3u+1YP4Twrx7ZwO5HE96/0SHq0xL85oX/tX9oPzfJQBauYBFiAAAAAElF' +
      'TkSuQmCC'
  }
};

const demoHosts = [
  {
    id: 'mac', name: 'Mac-Studio', endpoint: 'ws://192.0.2.10:6768', relay: true, last: '刚刚', root: demoRoot,
    defaultAgentId: 'codex', defaultModelIds: { codex: 'gpt-5.3-codex-mini' }
  },
  {
    id: 'windows', name: 'DESKTOP-ORCA', endpoint: 'ws://192.0.2.20:6768', relay: false, last: '12 分钟前', root: windowsRoot,
    defaultAgentId: 'antigravity', defaultModelIds: { antigravity: 'gemini-3-pro' }
  }
];

const demoUsageSnapshot = {
  hostName: 'DESKTOP-ORCA',
  capturedAt: Date.UTC(2026, 11, 16, 1, 45),
  providers: [
    { name: 'Codex', icon: 'codex', switchScope: '新会话', accounts: [
      { label: '账号 1', current: true, plan: 'Plus', groups: [{ windows: [
        { label: '5 小时额度', used: 46, resetsAt: Date.UTC(2026, 11, 16, 5, 12) },
        { label: '每周额度', used: 12, resetsAt: Date.UTC(2026, 11, 23, 12, 5) }
      ] }] },
      { label: '系统账号', message: '用量暂不可用' }
    ] },
    { name: 'Antigravity', icon: 'antigravity', switchScope: '主机 agy 登录', accounts: [
      { label: '账号 1', current: true, groups: [
        { label: 'Gemini 模型', windows: [
          { label: '5 小时额度', used: 15, resetsAt: Date.UTC(2026, 11, 16, 6, 20) },
          { label: '每周额度', used: 70, resetsAt: Date.UTC(2026, 11, 22, 2, 10) }
        ] },
        { label: 'Claude 和 GPT 模型', windows: [
          { label: '5 小时额度', used: 0 },
          { label: '每周额度', used: 0 }
        ] }
      ] },
      { label: '账号 2', message: '尚未读取用量' },
      { label: '账号 3', message: '尚未读取用量' }
    ] },
    { name: 'DeepSeek', icon: 'dsh', accounts: [
      { label: 'API 账号', balances: [{ currency: 'CNY', amount: 8.23 }] }
    ] },
    { name: 'GitHub Copilot', accounts: [
      { label: '已登录账号', message: '额度暂不可用' }
    ] }
  ]
};

const demoSessions = {
  'async-question': { title: 'Chinese Greeting', agent: 'Codex', status: 'working', updated: '22:24', preview: '待确认通知跳转的处理方式。' },
  'markdown-table': { title: '早报分析', agent: 'Codex', status: 'idle', updated: '08:15', preview: '已整理示例标的与核对记录。' },
  'svg-demo': { title: '鹈鹕骑车SVG动画设计', agent: 'Antigravity', status: 'idle', unread: true, updated: '刚刚', preview: '已生成海滨鹈鹕骑车交互画布与独立 SVG 动画文件。' },
  codex: { title: '核对文件预览交互', agent: 'Codex', status: 'idle', updated: '刚刚', preview: '已检查 Markdown、HTML 预览和带行号的代码链接。' },
  review: { title: '确认原型审核范围', agent: 'Antigravity', status: 'attention', unread: true, updated: '6 分钟前', preview: '需要确认要审核的页面与状态。' },
  terminal: { title: 'Terminal 1', agent: 'Terminal', kind: 'terminal', status: 'idle', updated: '12 分钟前', preview: '构建任务执行完成，等待下一条指令。' },
  running: { title: '整理会话交互状态', agent: 'Antigravity', status: 'working', unread: true, updated: '刚刚', preview: '正在阅读会话列表和工作区交互。' },
  failed: { title: '同步工作区会话', agent: 'Codex', status: 'error', updated: '25 分钟前', preview: '连接中断，点击进入后重试。' }
};

const demoAsyncQuestions = [
  {
    title: '找不到通知对应的会话时，保留当前页面并提示「找不到通知对应的会话」。可以按这个方案继续吗？',
    options: ['通过，按原型实现', '先调整交互']
  },
  { title: '还有哪些场景需要一起核对？', options: [] }
];

const demoGroups = [
  { id: 'harmony', name: 'orca-harmonyos', branch: 'master', sessions: ['svg-demo', 'codex', 'review', 'terminal'] },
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

const pelicanSvgSource = [
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 420 220" width="420" height="220">',
  '  <defs>',
  '    <linearGradient id="sky" x1="0" y1="0" x2="0" y2="1">',
  '      <stop offset="0%" stop-color="#6CC4FF"/>',
  '      <stop offset="68%" stop-color="#CFEFFF"/>',
  '      <stop offset="100%" stop-color="#FFF2D6"/>',
  '    </linearGradient>',
  '    <linearGradient id="sea" x1="0" y1="0" x2="0" y2="1">',
  '      <stop offset="0%" stop-color="#2D9CDB"/>',
  '      <stop offset="100%" stop-color="#1E6FA8"/>',
  '    </linearGradient>',
  '  </defs>',
  '  <rect width="420" height="220" rx="14" fill="url(#sky)"/>',
  '  <circle cx="352" cy="48" r="22" fill="#FFE082"/>',
  '  <g opacity="0.85" fill="#FFFFFF">',
  '    <ellipse cx="90" cy="44" rx="28" ry="10">',
  '      <animate attributeName="cx" values="90;450;-30;90" dur="14s" repeatCount="indefinite"/>',
  '    </ellipse>',
  '    <ellipse cx="240" cy="34" rx="22" ry="8">',
  '      <animate attributeName="cx" values="240;460;-40;240" dur="18s" repeatCount="indefinite"/>',
  '    </ellipse>',
  '  </g>',
  '  <rect y="128" width="420" height="44" fill="url(#sea)"/>',
  '  <rect y="168" width="420" height="52" fill="#E8DCC8"/>',
  '  <line x1="0" y1="194" x2="420" y2="194" stroke="#FFF8EB" stroke-width="3" stroke-dasharray="22 18">',
  '    <animate attributeName="stroke-dashoffset" from="0" to="40" dur="0.7s" repeatCount="indefinite"/>',
  '  </line>',
  '  <g transform="translate(155, 78)">',
  '    <animateTransform attributeName="transform" type="translate" values="155 78;155 75;155 78" dur="0.9s" repeatCount="indefinite"/>',
  '    <!-- Rear & front wheels -->',
  '    <g transform="translate(24, 96)">',
  '      <circle r="24" fill="none" stroke="#2D3748" stroke-width="5"/>',
  '      <circle r="19" fill="none" stroke="#F8FAFC" stroke-width="2"/>',
  '      <g stroke="#64748B" stroke-width="1.6">',
  '        <line x1="-18" y1="0" x2="18" y2="0"/><line x1="0" y1="-18" x2="0" y2="18"/>',
  '        <line x1="-13" y1="-13" x2="13" y2="13"/><line x1="-13" y1="13" x2="13" y2="-13"/>',
  '        <animateTransform attributeName="transform" type="rotate" from="0" to="360" dur="1.1s" repeatCount="indefinite"/>',
  '      </g>',
  '    </g>',
  '    <g transform="translate(106, 96)">',
  '      <circle r="24" fill="none" stroke="#2D3748" stroke-width="5"/>',
  '      <circle r="19" fill="none" stroke="#F8FAFC" stroke-width="2"/>',
  '      <g stroke="#64748B" stroke-width="1.6">',
  '        <line x1="-18" y1="0" x2="18" y2="0"/><line x1="0" y1="-18" x2="0" y2="18"/>',
  '        <line x1="-13" y1="-13" x2="13" y2="13"/><line x1="-13" y1="13" x2="13" y2="-13"/>',
  '        <animateTransform attributeName="transform" type="rotate" from="0" to="360" dur="1.1s" repeatCount="indefinite"/>',
  '      </g>',
  '    </g>',
  '    <!-- Vintage frame -->',
  '    <path d="M24 96 L58 96 L88 58 L46 58 Z M88 58 L106 96 M46 58 L40 44 M88 58 L94 42 L106 40" fill="none" stroke="#D9534F" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/>',
  '    <!-- Pelican body & scarf -->',
  '    <ellipse cx="48" cy="40" rx="22" ry="15" fill="#FFFFFF" stroke="#CBD5E1" stroke-width="1.5"/>',
  '    <path d="M56 32 Q68 18 72 16" fill="none" stroke="#FFFFFF" stroke-width="11" stroke-linecap="round"/>',
  '    <circle cx="72" cy="14" r="10" fill="#FFFFFF" stroke="#CBD5E1" stroke-width="1.2"/>',
  '    <path d="M80 12 L114 17 Q99 30 78 21 Z" fill="#F59E0B"/>',
  '    <circle cx="74" cy="12" r="2.2" fill="#1E293B"/>',
  '    <path d="M58 28 Q34 22 18 30" fill="none" stroke="#FF6B6B" stroke-width="4.5" stroke-linecap="round">',
  '      <animate attributeName="d" values="M58 28 Q34 22 18 30;M58 28 Q34 32 16 24;M58 28 Q34 22 18 30" dur="0.8s" repeatCount="indefinite"/>',
  '    </path>',
  '  </g>',
  '</svg>'
].join('\n');

const pelicanVisualHtml = [
  '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">',
  '<style>*{box-sizing:border-box}body{margin:0;padding:8px;background:#fff;color:#1e293b;font:12px/1.4 system-ui,-apple-system,sans-serif;display:grid;gap:8px}',
  '.stage{border-radius:10px;overflow:hidden;background:#e0f2fe;transition:filter .3s}.stage.sunset{filter:sepia(.32) saturate(1.45) hue-rotate(-18deg) brightness(.94)}',
  '.stage svg{display:block;width:100%;height:auto}.bar{display:flex;align-items:center;gap:6px;flex-wrap:wrap;padding:6px 8px;border:1px solid #e2e8f0;border-radius:10px;background:#f8fafc}',
  'button{border:1px solid #cbd5e1;background:#fff;color:#1e293b;border-radius:8px;padding:4px 9px;font-size:11px;font-weight:500;cursor:pointer}',
  'button.active{background:#111827;border-color:#111827;color:#fff}.note{margin-left:auto;color:#64748b;font-size:11px}</style></head><body>',
  `<div class="stage" id="stage">${pelicanSvgSource}</div>`,
  '<div class="bar"><button id="toggle" class="active" type="button">❚❚ 暂停</button><button id="day" class="active" type="button">晴朗海风</button><button id="sunset" type="button">落日余晖</button><span class="note" id="note">1.0x</span></div>',
  '<script>const svg=document.querySelector("svg"),stage=document.getElementById("stage"),toggle=document.getElementById("toggle"),note=document.getElementById("note"),day=document.getElementById("day"),sunset=document.getElementById("sunset");let paused=false;',
  'toggle.onclick=()=>{paused=!paused;if(paused){svg.pauseAnimations?.();toggle.textContent="▶ 继续";note.textContent="已暂停";}else{svg.unpauseAnimations?.();toggle.textContent="❚❚ 暂停";note.textContent="1.0x";}};',
  'day.onclick=()=>{stage.classList.remove("sunset");day.classList.add("active");sunset.classList.remove("active");};',
  'sunset.onclick=()=>{stage.classList.add("sunset");sunset.classList.add("active");day.classList.remove("active");};</script></body></html>'
].join('');

const demoFiles = {
  readme: { name: 'README.md', path: 'README.md', kind: 'markdown', source: readmeSource },
  html: { name: 'preview.html', path: 'preview.html', kind: 'html', source: htmlSource },
  pelicanSvg: { name: 'pelican-bicycle.svg', path: 'pelican-bicycle.svg', kind: 'svg', source: pelicanSvgSource },
  pelicanVisual: { name: 'pelican-bicycle-a7f2.html', path: 'pelican-bicycle-a7f2.html', kind: 'html', source: pelicanVisualHtml },
  emptySvg: { name: 'empty-diagram.svg', path: 'docs/empty-diagram.svg', kind: 'svg', source: '<!-- empty svg placeholder -->' },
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
  ],
  dsh: [
    { id: 'deepseek-v4-flash', label: 'DeepSeek V4 Flash', detail: '高速推理与代码编辑', badge: '默认' },
    { id: 'deepseek-v4-reasoner', label: 'DeepSeek V4 Reasoner', detail: '深度规划与复杂调试' }
  ]
};

const demoVoiceSnippets = [
  '帮我把代码预览页改成带行号和语法高亮的样式',
  '把输入框底部的模型切换和语音输入也核对一下',
  '检查一下重新连接后会话列表会不会保留缓存'
];
