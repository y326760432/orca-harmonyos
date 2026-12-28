'use strict';

const ROW_HEIGHT = 30;
const ROW_INDEX_WIDTH = 35;
const COLUMN_INDEX_HEIGHT = 28;
const DEFAULT_COLUMN_WIDTH = 100;

function makeWorkbookElement(tag, className, parent) {
  const element = document.createElement(tag);
  element.className = className;
  parent.append(element);
  return element;
}

function columnPositions(sheet, count) {
  const positions = [ROW_INDEX_WIDTH];
  for (let column = 0; column < count; column += 1) {
    const metadata = sheet['!cols']?.[column];
    const width = metadata?.wpx ?? (metadata?.wch ? metadata.wch * 8 : DEFAULT_COLUMN_WIDTH);
    positions.push(positions[column] + Math.max(46, Math.min(420, Number.isFinite(width) ? width : DEFAULT_COLUMN_WIDTH)));
  }
  return positions;
}

function columnAt(positions, x) {
  let low = 0;
  let high = positions.length - 1;
  while (low < high) {
    const middle = Math.ceil((low + high) / 2);
    if (positions[middle] <= x) low = middle;
    else high = middle - 1;
  }
  return low;
}

function place(element, x, y, width, height) {
  element.style.left = `${x}px`;
  element.style.top = `${y}px`;
  element.style.width = `${width}px`;
  element.style.height = `${height}px`;
}

function fillColor(value) {
  return typeof value === 'string' && /^(?:[\da-f]{2})?[\da-f]{6}$/i.test(value) ? `#${value.slice(-6)}` : '';
}

function drawSheetCell(layer, sheet, columns, row, column, lastRow = row, lastColumn = column) {
  const address = XLSX.utils.encode_cell({ r: row, c: column });
  const cell = sheet[address];
  const element = makeWorkbookElement('div', 'sheet-cell', layer);
  element.setAttribute('role', 'gridcell');
  element.setAttribute('aria-label', address);
  element.textContent = cell?.w ?? (cell?.v === undefined && cell?.f ? `=${cell.f}` : String(cell?.v ?? ''));
  place(element, columns[column], COLUMN_INDEX_HEIGHT + row * ROW_HEIGHT,
    columns[lastColumn + 1] - columns[column], (lastRow - row + 1) * ROW_HEIGHT);
  if (cell?.t === 'n' || cell?.t === 'd') element.style.justifyContent = 'flex-end';
  const background = fillColor(cell?.s?.fgColor?.rgb);
  if (background) {
    element.style.backgroundColor = background;
    const color = Number.parseInt(background.slice(1), 16);
    const lightness = (color >> 16) * 0.299 + ((color >> 8) & 255) * 0.587 + (color & 255) * 0.114;
    element.style.color = lightness > 140 ? '#17243a' : '#fff';
  }
}

function drawSheetHeading(layer, name, kind, x, y, width, height) {
  const element = makeWorkbookElement('div', `sheet-cell sheet-heading ${kind}`, layer);
  element.textContent = name;
  element.setAttribute('role', kind === 'sheet-row' ? 'rowheader' : 'columnheader');
  place(element, x, y, width, height);
}

function trackVisibleCells(scroller, layer, sheet, grid) {
  let animation = 0;
  const redraw = () => {
    animation = 0;
    if (!layer.isConnected) return;
    const left = scroller.scrollLeft;
    const top = scroller.scrollTop;
    const firstRow = Math.max(0, Math.floor(top / ROW_HEIGHT) - 1);
    const lastRow = Math.min(grid.rowCount - 1, Math.ceil((top + scroller.clientHeight) / ROW_HEIGHT));
    const firstColumn = Math.max(0, columnAt(grid.columns, left) - 1);
    const lastColumn = Math.min(grid.columns.length - 2, columnAt(grid.columns, left + scroller.clientWidth) + 1);
    const merges = (sheet['!merges'] || []).filter(merge =>
      merge.e.r >= firstRow && merge.s.r <= lastRow && merge.e.c >= firstColumn && merge.s.c <= lastColumn);
    const fragment = document.createDocumentFragment();

    for (let row = firstRow; row <= lastRow; row += 1) {
      for (let column = firstColumn; column <= lastColumn; column += 1) {
        if (!merges.some(merge => row >= merge.s.r && row <= merge.e.r && column >= merge.s.c && column <= merge.e.c)) {
          drawSheetCell(fragment, sheet, grid.columns, row, column);
        }
      }
      drawSheetHeading(fragment, String(row + 1), 'sheet-row', left, COLUMN_INDEX_HEIGHT + row * ROW_HEIGHT,
        ROW_INDEX_WIDTH, ROW_HEIGHT);
    }
    for (const merge of merges) {
      if (merge.e.c < grid.columns.length - 1 && merge.e.r < grid.rowCount) {
        drawSheetCell(fragment, sheet, grid.columns, merge.s.r, merge.s.c, merge.e.r, merge.e.c);
      }
    }
    for (let column = firstColumn; column <= lastColumn; column += 1) {
      drawSheetHeading(fragment, XLSX.utils.encode_col(column), 'sheet-column', grid.columns[column], top,
        grid.columns[column + 1] - grid.columns[column], COLUMN_INDEX_HEIGHT);
    }
    drawSheetHeading(fragment, '', 'sheet-corner', left, top, ROW_INDEX_WIDTH, COLUMN_INDEX_HEIGHT);
    layer.replaceChildren(fragment);
  };
  const schedule = () => { if (!animation) animation = requestAnimationFrame(redraw); };
  const resize = new ResizeObserver(schedule);
  resize.observe(scroller);
  scroller.addEventListener('scroll', schedule, { passive: true });
  redraw();
  return () => {
    cancelAnimationFrame(animation);
    resize.disconnect();
    scroller.removeEventListener('scroll', schedule);
  };
}

async function renderWorkbook(file, format, root, loadScript) {
  const workbook = XLSX.read(file, { type: 'array', cellStyles: true, cellText: true });
  const sheets = workbook.SheetNames.filter((_, index) => !workbook.Workbook?.Sheets?.[index]?.Hidden);
  if (sheets.length === 0) {
    const info = makeWorkbookElement('p', 'sheet-message', root);
    info.textContent = '工作簿没有可见工作表';
    return;
  }
  let chartsBySheet = new Map();
  if (format === 'xlsx' && file[0] === 0x50 && file[1] === 0x4b) {
    try {
      await loadScript('/vendor/jszip.min.js');
      await loadScript('/workbook-charts.js');
      chartsBySheet = await readWorkbookCharts(file, workbook);
      if (chartsBySheet.size > 0) await loadScript('/vendor/chart.umd.js');
    } catch {
      // A malformed drawing does not stop the sheet's cell data from being readable.
    }
  }
  const scroll = makeWorkbookElement('div', 'office-scroll sheet-scroll', root);
  scroll.tabIndex = 0;
  const tabs = makeWorkbookElement('div', 'sheet-tabs', root);
  tabs.setAttribute('role', 'group');
  tabs.setAttribute('aria-label', '切换工作表');
  const viewportBySheet = new Map();
  let active = '';
  let disposeCells = () => {};
  let plotInstances = [];

  function selectSheet(name) {
    if (name === active) return;
    if (active) viewportBySheet.set(active, { left: scroll.scrollLeft, top: scroll.scrollTop });
    active = name;
    disposeCells();
    for (const plot of plotInstances) plot.destroy();
    plotInstances = [];
    for (const tab of tabs.children) tab.setAttribute('aria-pressed', String(tab.textContent === name));
    scroll.replaceChildren();
    scroll.setAttribute('aria-label', `${name}工作表`);
    const sheet = workbook.Sheets[name];
    const charts = chartsBySheet.get(name) || [];
    if (charts.length === 0 && !Object.keys(sheet).some(key => !key.startsWith('!'))) {
      makeWorkbookElement('div', 'sheet-message', scroll).textContent = '工作表为空';
      return;
    }
    const end = sheet['!ref'] ? XLSX.utils.decode_range(sheet['!ref']).e : { r: 0, c: 0 };
    const grid = {
      rowCount: Math.min(1048576, Math.max(end.r + 2, ...charts.map(chart => chart.row + 20))),
      columns: columnPositions(sheet, Math.min(16384, Math.max(end.c + 2, ...charts.map(chart => chart.column + 8))))
    };
    const stage = makeWorkbookElement('div', 'sheet-stage', scroll);
    stage.setAttribute('role', 'grid');
    stage.style.width = `${Math.max(grid.columns.at(-1), scroll.clientWidth)}px`;
    stage.style.height = `${COLUMN_INDEX_HEIGHT + grid.rowCount * ROW_HEIGHT}px`;
    const layer = makeWorkbookElement('div', 'sheet-layer', stage);
    const chartWidth = Math.min(418, Math.max(200, scroll.clientWidth - ROW_INDEX_WIDTH - 12));
    for (const chart of charts) {
      const panel = makeWorkbookElement('figure', 'sheet-chart', stage);
      panel.setAttribute('aria-label', chart.title || '工作表图表');
      const x = grid.columns[chart.column] ?? ROW_INDEX_WIDTH;
      const y = COLUMN_INDEX_HEIGHT + chart.row * ROW_HEIGHT;
      place(panel, x + 3, y + 3, chartWidth, 254);
      if (chart.config && typeof Chart !== 'undefined') {
        const canvas = makeWorkbookElement('canvas', '', panel);
        canvas.width = chartWidth - 26;
        canvas.height = 228;
        try {
          plotInstances.push(new Chart(canvas, chart.config));
          continue;
        } catch {
          Chart.getChart(canvas)?.destroy();
        }
      }
      panel.textContent = chart.title
        ? `${chart.title} · 可使用系统预览查看此图表` : '可使用系统预览查看此图表';
    }
    const position = viewportBySheet.get(name) || { left: 0, top: 0 };
    scroll.scrollTo(position);
    disposeCells = trackVisibleCells(scroll, layer, sheet, grid);
  }

  for (const name of sheets) {
    const button = makeWorkbookElement('button', '', tabs);
    button.type = 'button';
    button.textContent = name;
    button.addEventListener('click', () => selectSheet(name));
  }
  selectSheet(sheets[0]);
}
