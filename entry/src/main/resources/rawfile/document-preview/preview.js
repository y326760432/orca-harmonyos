'use strict';

const view = document.getElementById('document-view');
const statusText = document.getElementById('preview-status');
const options = new URLSearchParams(location.search);
document.documentElement.dataset.theme = options.get('theme') === 'dark' ? 'dark' : 'light';

function loadScript(path) {
  return new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = path;
    script.onload = resolve;
    script.onerror = () => reject(new Error('文档预览组件加载失败'));
    document.head.append(script);
  });
}

async function readOriginal() {
  const response = await fetch('/original', { cache: 'no-store' });
  if (!response.ok) throw new Error('无法读取原文件');
  return new Uint8Array(await response.arrayBuffer());
}

function wordContainer() {
  const content = document.createElement('article');
  content.className = 'office-scroll word-canvas';
  content.setAttribute('aria-label', 'Word 正文');
  view.append(content);
  return content;
}

async function renderModernWord(file) {
  await loadScript('/vendor/jszip.min.js');
  await loadScript('/vendor/docx-preview.min.js');
  await docx.renderAsync(file, wordContainer(), document.getElementById('document-styles'), {
    className: 'orca-docx',
    ignoreWidth: true,
    ignoreHeight: true,
    renderAltChunks: false,
    useBase64URL: true
  });
}

async function startPreview() {
  const format = options.get('format');
  const file = await readOriginal();
  if (file.length === 0) throw new Error('这个文件没有内容');
  if (format === 'docx') {
    await renderModernWord(file);
  } else if (format === 'doc') {
    await loadScript('/vendor/xlsx.full.min.js');
    await loadScript('/legacy-word.js');
    renderLegacyWord(file, wordContainer());
  } else if (format === 'xls' || format === 'xlsx') {
    await loadScript('/vendor/xlsx.full.min.js');
    await loadScript('/workbook.js');
    await renderWorkbook(file, format, view, loadScript);
  } else {
    throw new Error('此格式暂时无法预览');
  }
  statusText.hidden = true;
}

// Document links are part of the preview. They do not navigate this read-only viewer.
view.addEventListener('click', event => {
  if (event.target.closest('a')) event.preventDefault();
});

startPreview().catch(error => {
  view.replaceChildren();
  statusText.textContent = `${error.message || '此文件暂时无法预览'}。可从右上角尝试系统预览或保存原文件。`;
});
