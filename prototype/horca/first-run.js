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
  location.href = `horca.html?theme=${root.dataset.theme}&scenario=empty`;
};
for (const link of document.querySelectorAll('[data-doc]')) {
  link.onclick = () => showDoc(link.dataset.doc);
}
dialog.querySelector('header button').onclick = () => dialog.close();
dialog.onclick = e => { if (e.target === dialog) dialog.close(); };
