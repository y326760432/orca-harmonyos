/* Review data only. These values never reach a desktop host. */
const mediaPath = '../entry/src/main/resources/base/media/';
const demoRoot = '/Users/demo/projects';
const windowsRoot = 'C:\\Users\\demo\\projects';
// Embed the original brand assets so a standalone prototype preview can load them.
const agents = {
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
  },
  qwen: {
    title: 'Qwen Code',
    summary: '通义千问 Qwen Code 助手',
    icon: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAMAAACdt4HsAAAAflBMVEVHcExmV/VqKe5+d/lxXvVmUfRsV/V7cfhnRPJkRfNjUvWWlPuNh/qCfPn///9lTfRkUvVpNO9mO/FpLO5lWPZmR/NmQfJvX/ZzaPeEevj6+v+Ph/mnnvnNyfyhlPjd2v1fIO/u7f5bRvTn5P1YMfL19P+GavRdC+3Ev/u9svmSOzyqAAAADnRSTlMAvOtYEpQ4/lvE51XMmHjob3kAAAQQSURBVFiFnZfrgpowEIV164W1LQkBgtxDAIH3f8HmOgkWtPb4Zxd3vp3MmZno4bCp4/1+f1yv1zz/ddr+i9cKknsmEFeJ+PU/gCQfUWYQ+eXz+DPvwyoBwsfxJ9SEYShSkASB+PEp4EgLAZglQSM+jL/QJZTKksQQfn8GuCEVH7ZcESTiB+in1itvg6HWgLBEQFDFFCqFmqapqhcE+jDx4ZLiZAdR7XfHeehN/EgQfiJcDUEg9rrjREubQEmRIOwkUTY7gO+hK3R8P6RogwCIn5vxF1KNhSZkNHWErXNsAm5p248KUA8CIAnrQnjn8Lvj+G1EmrrtFIEQQqlhmCxsXxlG6aw84lw8ewjhZtYpLNlD62rPrVTqCiofckjhkvDWlp4uNoV36t2Q3RKc2MdzPtf9PwFymLFAnI4v9jla5n9KYb5DK8nyYG5D2kyk0BVvCdkRelcDGvvOo5rb94eoMuvBScUneOjMWx2Z39exw2ewUDmMMbraN5tSVOFNBmV28CsgAZjYNRCSR66m3qkysj81LgFdAglA2AJmFsVakRAhqim5UGlBVZ6c1ilIAHVWRlo6VDW0bOmkBs0YTFBtoACIgJWTjvcJKCVzC+or7DbKTcULgLMyj9cpSALPx85pzG5uB9gMUrBynKL4+RBi03gKax64YTQAxGGfVmxVQUEgVRgW3ivMEwCcLCCFjR6K+Hh1CPpXL3HfSgOgCKycTAoRoZIwzNBnkCV2VmIDSAewMvXagFKS2efLYHdHwT0rLYAOzsrYqyODjcPRHVi+lQaQEjeVXh2jHA7AEYdC+VZaAGVwMU3uEGy0lRvknraA1rfSAghY2UAKcWWfXeWS5vBrjp2VFkAZZMhMClEE/1LdVmiAhHwrLYCA48ZKwsBCpIYKo7ye51q+vG6CDEj8bCWceRnMZYW4FnJDeXYAwtZWTmC8uu3MdScuK3ldwWbEHiBeWRk7CwkAFEEw3Gb0AWTSVhZFL1KYoGLMLAYAJGDCBa8AsbayGLuSMfDsYW5bLwVog9saEE21jm9rxmx8zbztpgHQiIGdxpQMAxOamAL09fxwlqz2oyLAKMA4k6XXakedwELAQvYE8CwUG8UAYLPLCnYiAQQWMthN+qPI8dvFyy5QABh1U4G5coMRW8DtsCW9VPNVvEggBgsn2G7bHxADCYClrCvYzqXrqNgu2O/NeGmkN6XGwiUGCyfYTXsfki8CED4l4Cx0G/q8Ey+amVddD2rF/69SsHCC3bQbL77ncNFFUozpXmJ2KosJNkuwDzicgmdN5nN3yexV//UifkNnPZVyJM1F9ek3QKauE7UUVAp7Fu4qkFNZT7HV59+CvyJpYRzrIuxbuKvLtCwugc/jxReY2OmVhfv6Au1U8A/YaNG9yXx8jwAAAABJRU5ErkJggg=='
  },
  kimi: {
    title: 'Kimi',
    summary: 'Moonshot Kimi 编程助手',
    icon: 'data:image/png;base64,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'
  }
};

const demoHosts = [
  {
    id: 'mac', name: 'Mac-Studio', endpoint: 'ws://192.0.2.10:6768', relay: true, last: '刚刚', root: demoRoot,
    defaultAgentId: 'dsh', defaultModelIds: { dsh: 'deepseek-v4.1-flash' }
  },
  {
    id: 'windows', name: 'DESKTOP-DEV', endpoint: 'ws://192.0.2.20:6768', relay: false, last: '12 分钟前', root: windowsRoot,
    defaultAgentId: 'qwen', defaultModelIds: { qwen: 'qwen3-coder-plus' }
  }
];

const demoUsageSnapshot = {
  hostName: 'DESKTOP-DEV',
  capturedAt: Date.UTC(2026, 11, 16, 1, 45),
  providers: [
    { name: 'DeepSeek', icon: 'dsh', switchScope: '新会话', accounts: [
      { label: '账号 1', current: true, plan: 'API 账号', balances: [{ currency: 'CNY', amount: 8.23 }], groups: [{ windows: [
        { label: '5 小时额度', used: 32, resetsAt: Date.UTC(2026, 11, 16, 5, 12) },
        { label: '每周额度', used: 14, resetsAt: Date.UTC(2026, 11, 23, 12, 5) }
      ] }] },
      { label: '备用账号', message: '用量暂不可用' }
    ] },
    { name: 'Qwen Code', icon: 'qwen', switchScope: '主机登录', accounts: [
      { label: '账号 1', current: true, groups: [
        { label: '代码推理额度', windows: [
          { label: '5 小时额度', used: 58, resetsAt: Date.UTC(2026, 11, 16, 6, 20) },
          { label: '每周额度', used: 86, resetsAt: Date.UTC(2026, 11, 22, 2, 10) }
        ] }
      ] },
      { label: '账号 2', message: '尚未读取用量' }
    ] },
    { name: 'Kimi', icon: 'kimi', accounts: [
      { label: '已登录账号', message: '额度暂不可用' }
    ] }
  ]
};

const demoSessions = {
  'async-question': { title: 'Chinese Greeting', agent: 'DeepSeek Harness', status: 'working', updated: '22:24', preview: '待确认通知跳转的处理方式。' },
  'markdown-table': { title: '早报分析', agent: 'DeepSeek Harness', status: 'idle', updated: '08:15', preview: '已整理示例标的与核对记录。' },
  'svg-demo': { title: '鹈鹕骑车SVG动画设计', agent: 'Qwen Code', status: 'idle', unread: true, updated: '刚刚', preview: '已生成海滨鹈鹕骑车交互画布与独立 SVG 动画文件。' },
  codex: { title: '核对文件预览交互', agent: 'DeepSeek Harness', status: 'idle', updated: '刚刚', preview: '已检查 Markdown、HTML 预览和带行号的代码链接。' },
  review: { title: '确认原型审核范围', agent: 'Qwen Code', status: 'attention', unread: true, updated: '6 分钟前', preview: '需要确认要审核的页面与状态。' },
  terminal: { title: 'Terminal 1', agent: 'Terminal', kind: 'terminal', status: 'idle', updated: '12 分钟前', preview: '构建任务执行完成，等待下一条指令。' },
  running: { title: '整理会话交互状态', agent: 'Kimi', status: 'working', unread: true, updated: '刚刚', preview: '正在阅读会话列表和工作区交互。' },
  failed: { title: '同步工作区会话', agent: 'DeepSeek Harness', status: 'error', updated: '25 分钟前', preview: '连接中断，点击进入后重试。' }
};

const demoAsyncQuestions = [
  {
    title: '找不到通知对应的会话时，保留当前页面并提示「找不到通知对应的会话」。可以按这个方案继续吗？',
    options: ['通过，按原型实现', '先调整交互']
  },
  { title: '还有哪些场景需要一起核对？', options: [] }
];

const demoGroups = [
  { id: 'harmony', name: 'harmonyos-app', branch: 'master', sessions: ['svg-demo', 'codex', 'review', 'terminal'] },
  { id: 'workspace', name: 'dev-workspace', branch: 'main', sessions: ['running', 'failed'] },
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
  '// 原生对话页输入栏与发送按钮控制（默认横向滚动，不自动折行）',
  'import { LengthMetrics, promptAction, router } from "@kit.ArkUI";',
  'import { HostSessionManager } from "../transport/rpc/HostSessionManager";',
  'import { ProxyRoutingPolicy } from "../transport/proxy/ProxyRoutingPolicy";',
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
  '  private async submitDraftMessage(hostId: string, sessionId: string, draftText: string): Promise<boolean> {',
  '    const rpc = await HostSessionManager.getInstance().ensureConnected(hostId, { allowProxyFallback: true });',
  '    const routeDecision = ProxyRoutingPolicy.getInstance().resolveRouteForHost(hostId, rpc.getActiveEndpoint());',
  '    if (!routeDecision.allowed || draftText.trim().length === 0) {',
  '      promptAction.showToast({ message: "当前网络不可用，请检查代理或主机连接状态", duration: 2200 });',
  '      return false;',
  '    }',
  '    return await rpc.sendChatMessage(sessionId, draftText.trim());',
  '  }',
  '',
  '  build() {',
  '    Column() {',
  '      Row({ space: 8 }) {',
  '        Button("+")',
  '        TextArea({ placeholder: "发消息给 Agent...", text: this.inputText })',
  '          .layoutWeight(1)',
  '        Button(this.isWorking && !this.inputText.trim() ? "停止" : "发送")',
  '          .enabled(this.canSubmit())',
  '      }',
  '      .width("100%")',
  '      .padding({ left: 12, right: 12, top: 8, bottom: 8 })',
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
  reportPdf: { name: '月度销售报告.pdf', kind: 'document', label: 'PDF', size: '126 KB', title: '12 月销售报告',
    sections: [['销售概况', '本月签订经销订单 15 笔，销售额合计 118,560 元。制动件是销售额最高的品类。'],
      ['库存与发货', '已完成当月出库核对。下月优先补充常用刹车片和机油滤芯。'],
      ['下月安排', '结合分品类销量更新采购清单，并持续跟踪重点客户的交付进度。']] },
  reportDocx: { name: '月度销售说明.docx', kind: 'document', label: 'Word', size: '24.8 KB', title: '12 月销售说明',
    sections: [['一、统计范围', '本说明适用于 12 月已登记出库的汽车配件订单。金额以订单明细为准。'],
      ['二、核对事项', '按客户汇总订单，逐笔核对品类、数量及应收金额。'],
      ['三、后续安排', '将补货需求同步给采购负责人，并保留本月原始销售表用于对账。']] },
  workbook: { name: '汽车配件销售明细.xlsx', kind: 'workbook', size: '41.0 KB' },
  videoMain: {
    name: '美元指数_5分钟科普_横屏16比9_v01.mp4',
    path: '/Users/yegenchang/Movies/Orca/美元指数/五分钟成片_横屏16比9版/美元指数_5分钟科普_横屏16比9_v01.mp4',
    kind: 'video',
    label: 'MP4',
    size: '30.0 MB',
    totalMb: 30.0,
    durationSec: 300,
    resolution: '1920×1080',
    fps: '30fps',
    silent: true
  },
  videoChapter1: {
    name: '第1章_开场与定义_00-43_横屏_v01.mp4',
    path: '/Users/yegenchang/Movies/Orca/美元指数/五分钟成片_横屏16比9版/第1章_开场与定义_00-43_横屏_v01.mp4',
    kind: 'video',
    label: 'MP4',
    size: '4.5 MB',
    totalMb: 4.5,
    durationSec: 43,
    resolution: '1920×1080',
    fps: '30fps',
    silent: true
  },
  videoEmpty: {
    name: 'empty-clip.mp4',
    path: '/Users/yegenchang/Movies/Orca/exports/empty-clip.mp4',
    kind: 'video',
    label: 'MP4',
    size: '0 B',
    totalMb: 0,
    durationSec: 0,
    resolution: '',
    empty: true
  },
  videoUnsupported: {
    name: 'raw-capture.avi',
    path: '/Users/yegenchang/Movies/Orca/exports/raw-capture.avi',
    kind: 'video',
    label: 'AVI',
    size: '18.4 MB',
    totalMb: 18.4,
    durationSec: 68,
    resolution: '1920×1080',
    unsupported: true
  },
  pelicanSvg: { name: 'pelican-bicycle.svg', path: 'pelican-bicycle.svg', kind: 'svg', source: pelicanSvgSource },
  pelicanVisual: { name: 'pelican-bicycle-a7f2.html', path: 'pelican-bicycle-a7f2.html', kind: 'html', source: pelicanVisualHtml },
  emptySvg: { name: 'empty-diagram.svg', path: 'docs/empty-diagram.svg', kind: 'svg', source: '<!-- empty svg placeholder -->' },
  code: { name: 'NativeChatPage.ets', path: 'entry/src/main/ets/pages/NativeChatPage.ets', kind: 'code', source: codeSource, lines: [18, 22] },
  emptyCode: { name: 'empty.ets', path: 'entry/src/main/ets/pages/empty.ets', kind: 'code', source: '' },
  missing: { name: 'missing.md', path: 'docs/missing.md', kind: 'error' }
};

const sampleImage = { name: 'orca-icon.png', kind: 'image', url: `${mediaPath}startIcon.png`, size: '12 KB' };
const sampleFile = { name: 'README.md', kind: 'file', fileId: 'readme', size: '463 B' };

const workbookExampleSales = [
  ['12-03', '滤清器', '保养件', '安途汽修', 60, 5400],
  ['12-04', '前刹车片', '制动件', '安途汽修', 48, 12480],
  ['12-05', 'LED 大灯', '电气件', '明远汽配', 32, 8960],
  ['12-07', '空气滤芯', '保养件', '顺行汽修', 120, 7200],
  ['12-09', '传感器', '电气件', '合众汽配', 44, 7920],
  ['12-10', '后刹车片', '制动件', '明远汽配', 50, 10500],
  ['12-12', '悬架摆臂', '底盘件', '合众汽配', 22, 5720],
  ['12-14', '雨刷片', '保养件', '顺行汽修', 180, 6300],
  ['12-16', '转向拉杆', '底盘件', '明远汽配', 28, 5460],
  ['12-18', '制动盘', '制动件', '安途汽修', 36, 11520],
  ['12-20', '点火线圈', '电气件', '顺行汽修', 60, 8700],
  ['12-22', '减震器', '底盘件', '合众汽配', 24, 6840],
  ['12-24', '机油滤芯', '保养件', '安途汽修', 150, 6750],
  ['12-26', '前刹车片', '制动件', '合众汽配', 40, 10400],
  ['12-28', '雨刷片', '保养件', '顺行汽修', 126, 4410]
];

const terminalActions = {
  interrupt: ['中止 Ctrl+C', '^C'], escape: ['Esc', '已发送 Esc'], mode: ['切模式 Shift+Tab', '已切换 Agent 模式'],
  enter: ['回车', '$'], refresh: ['刷新屏幕', '终端屏幕已刷新']
};

const demoModelsByAgent = {
  dsh: [
    { id: 'deepseek-v4.1-flash', label: 'DeepSeek-V4.1-Flash', detail: '高速推理与代码编辑', badge: '默认' },
    { id: 'deepseek-v4-pro', label: 'DeepSeek-V4-Pro', detail: '深度规划与复杂调试', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium' },
    { id: 'deepseek-v4-flash', label: 'deepseek-v4-flash', detail: '轻量快速补全与日常开发' }
  ],
  qwen: [
    { id: 'qwen3-coder-plus', label: 'Qwen3 Coder Plus', detail: '高精度代码生成与命令行工具调用', badge: '默认' },
    { id: 'qwen3-max', label: 'Qwen3 Max', detail: '长上下文分析与架构设计', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium' }
  ],
  kimi: [
    { id: 'kimi-k2', label: 'Kimi K2', detail: '多步骤任务与日常开发协作', badge: '默认' },
    { id: 'kimi-k2-thinking', label: 'Kimi K2 Thinking', detail: '复杂排错与深度推理', efforts: ['low', 'medium', 'high', 'xhigh'], defaultEffort: 'high' }
  ]
};

const demoModelPickerReview = {
  dsh: {
    agentTitle: 'DeepSeek Harness',
    currentModelId: '["deepseek-official","deepseek-flash"]',
    models: [
      { id: '["deepseek-official","deepseek-flash"]', label: 'DeepSeek-V4.1-Flash (DeepSeek)' },
      { id: '["deepseek-official","deepseek-v4-pro"]', label: 'DeepSeek-V4-Pro (DeepSeek)' },
      { id: '["deepseek-account","deepseek-flash"]', label: 'DeepSeek-V4.1-Flash (DeepSeek Account)' },
      { id: '["deepseek-account","deepseek-v4-pro"]', label: 'DeepSeek-V4-Pro (DeepSeek Account)' }
    ]
  },
  codex: {
    agentTitle: 'Codex',
    currentModelId: 'gpt-6.3-astra',
    models: [
      { id: 'gpt-6.3-astra', label: 'GPT-6.3-Astra', efforts: ['low', 'medium', 'high', 'xhigh'], defaultEffort: 'high' },
      { id: 'gpt-6.2-astra', label: 'GPT-6.2-Astra', efforts: ['low', 'medium', 'high', 'xhigh'], defaultEffort: 'medium' },
      { id: 'gpt-6.2-sol', label: 'GPT-6.2-Sol', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium' },
      { id: 'gpt-6.1-terra', label: 'GPT-6.1 Terra', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium' },
      { id: 'gpt-6.1-sol', label: 'GPT-6.1-Sol', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium' },
      { id: 'gpt-6.1-fast', label: 'GPT-6.1-Fast' }
    ]
  }
};

const demoVoiceSnippets = [
  '帮我把代码预览页改成带行号和语法高亮的样式',
  '把输入框底部的模型切换和语音输入也核对一下',
  '检查一下重新连接后会话列表会不会保留缓存'
];
