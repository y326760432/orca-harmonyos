'use strict';
const groups = {
  'video-preview': ['视频预览', ['会话视频入口', 'videoReview=demo#chat/mac/codex'], ['视频播放页', 'videoReview=demo#preview/mac/codex/videoMain'], ['缓冲与失败态', 'videoReview=loading#preview/mac/codex/videoMain']],
  'code-preview': ['代码预览', ['默认横滚（浅色）', '#preview/mac/codex/code'], ['手动切换行', 'codeWrap=1#preview/mac/codex/code'], ['对话代码块', '#chat/mac/codex']],
  proxy: ['网络代理', ['设置与配置', 'proxy=demo#proxy'], ['分层测试结果', 'proxy=test-ok#proxy'], ['失败引导', 'scenario=offline&proxy=offline-unconfigured']],
  'proxy-release': ['代理收尾', ['已配置（关闭保留）', 'proxy=demo#proxy'], ['加载中锁定', 'proxy=loading#proxy'], ['凭据读取失败', 'proxy=cred-error#proxy']],
  privacy: ['隐私托管', ['设置入口', 'privacy=hub#settings'], ['读取托管政策', 'privacy=ready#settings'], ['读取失败重试', 'privacy=error#settings']],
  brand: ['品牌与启动', ['应用图标', 'start=icon'], ['启动页直入', 'start=launch'], ['启动失败重试', 'start=error']],
  main: ['核心页面', ['空会话', 'start=welcome'], ['配对主机', '#pair'], ['设置', '#settings']],
  manage: ['会话管理', ['会话抽屉', 'start=drawer#chat/mac/codex'], ['选择主机', 'start=hosts#chat/mac/codex'], ['新建会话', 'start=create#chat/mac/codex']],
  bots: ['Bots', ['默认收起', 'start=drawer#chat/mac/codex'], ['展开与直达', 'start=bots#chat/mac/codex'], ['读取失败与重试', 'start=bots&bots=error#chat/mac/codex']],
  hidden: ['隐藏与恢复', ['抽屉入口', 'start=drawer&hidden=demo#chat/mac/chinese-greeting'], ['隐藏的分组', 'start=hidden&hidden=demo#chat/mac/chinese-greeting'], ['隐藏的会话', 'start=hidden&hidden=demo&tab=sessions#chat/mac/chinese-greeting']],
  notification: ['通知跳转', ['后台点开通知', 'review=notification#chat/mac/terminal'], ['冷启动定位', 'review=notification&delivery=cold#chat/mac/terminal'], ['连接失败与重试', 'review=notification&delivery=offline#chat/mac/terminal']],
  chat: ['对话详情', ['会话内容', '#chat/mac/codex'], ['执行中', '#chat/mac/running'], ['文件预览', '#preview/mac/codex/readme']],
  files: ['文档预览与保存', ['Excel 预览', 'fileDownload=demo#preview/mac/codex/workbook'], ['PDF 预览', 'fileDownload=demo#preview/mac/codex/reportPdf'], ['Word 预览', 'fileDownload=demo#preview/mac/codex/reportDocx']],
  models: ['模型与思考', ['支持思考强度', 'start=models&modelReview=codex#chat/mac/codex'], ['不支持思考（隐藏）', 'start=models&modelReview=dsh#chat/mac/codex'], ['新建会话选思考', 'start=create&newModel=deepseek-v4-pro#chat/mac/codex']],
  pair: ['扫码配对', ['有历史会话', 'scenario=empty#pair'], ['没有历史会话', 'scenario=no-sessions#pair'], ['配对失败', 'scenario=empty&pairing=error#pair']],
  connect: ['连接状态', ['首次使用', 'scenario=empty'], ['手动配对', 'start=manual#pair'], ['主机离线', 'scenario=offline']],
  usage: ['账号与用量', ['剩余模式（默认）', 'usageMode=remaining#usage'], ['已用模式', 'usageMode=used#usage'], ['离线缓存态', 'usage=offline&usageMode=remaining#usage']]
};
const query = new URLSearchParams(location.search);
const main = document.querySelector('main');
const root = document.documentElement;
let group = Object.hasOwn(groups,query.get('view')) ? query.get('view') : 'main';
let mode = query.get('theme') === 'dark' ? 'dark' : 'light';

// Keep previous review links valid.
if (location.hash || [...query.keys()].some(k => !['view','theme'].includes(k))) {
  location.replace('index-v1.html' + location.search + location.hash);
} else {
  document.querySelector('nav').innerHTML = Object.entries(groups).map(([id,[title]]) =>
    `<button data-view="${id}">${title}</button>`).join('');
  document.querySelector('header').onclick = e => {
    const b = e.target.closest('button');
    if (!b) return;
    if (b.dataset.mode) setMode(b.dataset.mode);
    else {
      if (b.dataset.view) group = b.dataset.view;
      showGroup();
    }
  };
  window.addEventListener('resize', fit);
  window.addEventListener('message', e => {
    if (![...main.querySelectorAll('iframe')].some(f => f.contentWindow === e.source)) return;
    if (e.data?.type === 'horca-theme' && ['light','dark'].includes(e.data.mode)) setMode(e.data.mode);
  });
  showGroup();
}

function setMode(value) {
  mode = root.dataset.theme = value;
  document.querySelectorAll('[data-mode]').forEach(b => b.setAttribute('aria-pressed', b.dataset.mode === mode));
  for (const frame of main.querySelectorAll('iframe')) {
    frame.contentWindow.postMessage({type:'horca-theme', mode}, '*');
    frame.closest('figure').querySelector('a').href = target(frame.dataset.page);
  }
  history.replaceState(null, '', `?view=${group}&theme=${mode}`);
}

function target(page) {
  const file = group === 'brand' ? 'first-run' : 'horca';
  return `${file}.html?theme=${mode}${page.startsWith('#') ? '' : '&'}${page}`;
}

function showGroup() {
  document.querySelectorAll('[data-view]').forEach(b => b.setAttribute('aria-pressed', b.dataset.view === group));
  main.innerHTML = groups[group].slice(1).map(([title,page]) =>
    `<figure><div class="phone"><iframe title="${title}" data-page="${page}" src="${target(page)}"></iframe></div>
    <figcaption><a target="_blank" rel="noopener" href="${target(page)}" title="单独打开${title}">${title}
    <svg viewBox="0 0 24 24"><path d="M6 18 18 6M7 6h11v11"/></svg></a></figcaption></figure>`).join('');
  main.scrollLeft = 0;
  fit();
  setMode(mode);
}

function fit() {
  const narrow = innerWidth < 800;
  const height = Math.max(440, innerHeight - main.offsetTop - 66);
  const scale = Math.min(1, height / 792, narrow ? (innerWidth - 36)/390 : (innerWidth - 120)/1170);
  root.style.setProperty('--scale', scale);
  root.style.setProperty('--height', Math.min(850, height / scale) + 'px');
}
