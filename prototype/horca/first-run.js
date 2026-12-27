'use strict';
const params = new URLSearchParams(location.search);
const root = document.documentElement;
const dialog = document.querySelector('dialog');
const el = id => document.getElementById(id);
const pages = ['icon', 'launch', 'error'];

function show(page) {
  root.dataset.page = page;
  for (const id of pages) el(id).hidden = id !== page;
  document.querySelector('main').scrollTop = 0;
}

function enterApp() {
  location.href = `horca.html?theme=${root.dataset.theme}&scenario=empty`;
}

root.dataset.theme = params.get('theme') === 'dark' ? 'dark' : 'light';
const initial = params.get('start');
show(pages.includes(initial) ? initial : 'launch');
window.addEventListener('message', event => {
  const data = event.data;
  if (event.source === parent && data?.type === 'horca-theme' && ['light','dark'].includes(data.mode)) {
    root.dataset.theme = data.mode;
  }
});
el('launch').onclick = () => enterApp();
el('retry-launch').onclick = () => {
  show('launch');
  setTimeout(() => enterApp(), 350);
};
dialog.querySelector('header button').onclick = () => dialog.close();
dialog.onclick = e => { if (e.target === dialog) dialog.close(); };
