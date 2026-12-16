'use strict';
const params = new URLSearchParams(location.search);
const root = document.documentElement;
const dialog = document.querySelector('dialog');
const el = id => document.getElementById(id);
const pages = ['icon', 'launch', 'privacy', 'declined'];
let unavailable = params.get('doc') === 'error';

function show(page) {
  root.dataset.page = page;
  for (const id of pages) el(id).hidden = id !== page;
  document.querySelector('main').scrollTop = 0;
}

function showDoc(id) {
  el(id).innerHTML = window.horcaAgreements(id);
  el('title').textContent = id === 'terms' ? '用户协议' : '隐私政策';
  el('terms').hidden = unavailable || id !== 'terms';
  el('policy').hidden = unavailable || id !== 'policy';
  el('unavailable').hidden = !unavailable;
  el('retry').onclick = () => {
    unavailable = false;
    showDoc(id);
  };
  if (!dialog.open) dialog.showModal();
  dialog.querySelector('.sheet').scrollTop = 0;
}

root.dataset.theme = params.get('theme') === 'dark' ? 'dark' : 'light';
show(pages.includes(params.get('start')) ? params.get('start') : 'launch');
if (params.get('start') === 'withdrawn') {
  el('declined').querySelector('h1').textContent = '已撤回同意';
  el('declined').querySelector('p').textContent = '连接和后台监听已停止。配对记录仍保留在本机，电脑上已开始的任务可能继续运行。';
  el('return').textContent = '重新查看协议';
  show('declined');
}
if (['policy','terms'].includes(params.get('doc'))) showDoc(params.get('doc'));
window.addEventListener('message', event => {
  const data = event.data;
  if (event.source === parent && data?.type === 'horca-theme' && ['light','dark'].includes(data.mode)) {
    root.dataset.theme = data.mode;
  }
});
el('launch').onclick = () => show('privacy');
el('refuse').onclick = () => show('declined');
el('return').onclick = () => show('privacy');
el('accept').onclick = () => {
  if (unavailable) return showDoc('policy');
  const destination = params.get('start') === 'withdrawn' ? 'start=welcome' : 'scenario=empty';
  location.href = `horca.html?theme=${root.dataset.theme}&${destination}`;
};
for (const link of document.querySelectorAll('[data-doc]')) {
  link.onclick = () => showDoc(link.dataset.doc);
}
dialog.querySelector('header button').onclick = () => dialog.close();
dialog.onclick = e => { if (e.target === dialog) dialog.close(); };
