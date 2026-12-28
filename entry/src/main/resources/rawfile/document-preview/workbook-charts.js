'use strict';

const SERIES_COLORS = ['#4f89db', '#e2a343', '#4d9b87', '#ba72b1', '#de786a', '#6588a4'];
const REL_NAMESPACE = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

function child(node, name) {
  return Array.from(node?.children || []).find(item => item.localName === name);
}

function descendants(node, name) {
  return Array.from(node?.getElementsByTagNameNS('*', name) || []);
}

async function xmlPart(zip, path) {
  const value = await zip.file(path)?.async('string');
  if (!value) return null;
  const xml = new DOMParser().parseFromString(value, 'application/xml');
  return xml.getElementsByTagName('parsererror').length ? null : xml;
}

function resolvePart(base, target) {
  if (!target || target.includes('\\')) return null;
  const uri = new URL(target, `https://parts.invalid/${base}`);
  return uri.origin === 'https://parts.invalid' && uri.pathname.startsWith('/xl/')
    ? uri.pathname.slice(1) : null;
}

async function relationships(zip, path) {
  const split = path.lastIndexOf('/') + 1;
  const rels = await xmlPart(zip, `${path.slice(0, split)}_rels/${path.slice(split)}.rels`);
  const mapping = new Map();
  for (const rel of descendants(rels, 'Relationship')) {
    if (rel.getAttribute('TargetMode') === 'External') continue;
    const target = resolvePart(path, rel.getAttribute('Target'));
    if (target) mapping.set(rel.getAttribute('Id'), target);
  }
  return mapping;
}

function linkedPart(map, node, attr = 'id') {
  return map.get(node?.getAttributeNS(REL_NAMESPACE, attr) || node?.getAttribute(`r:${attr}`));
}

function referencedValues(expression, workbook) {
  const range = /^('(?:[^']|'')+'|[^!]+)!([$A-Z]+\$?\d+(?::[$A-Z]+\$?\d+)?)$/i.exec(expression || '');
  if (!range) return [];
  const name = range[1].replace(/^'|'$/g, '').replace(/''/g, "'");
  const sheet = Object.hasOwn(workbook.Sheets, name) ? workbook.Sheets[name] : null;
  if (!sheet) return [];
  const cells = XLSX.utils.decode_range(range[2].replace(/\$/g, ''));
  const size = (cells.e.r - cells.s.r + 1) * (cells.e.c - cells.s.c + 1);
  if (!Number.isSafeInteger(size) || size < 1 || size > 1048576) return [];
  const result = [];
  for (let row = cells.s.r; row <= cells.e.r; row += 1) {
    for (let column = cells.s.c; column <= cells.e.c; column += 1) {
      result.push(sheet[XLSX.utils.encode_cell({ r: row, c: column })]?.v ?? null);
    }
  }
  return result;
}

function seriesValues(node, workbook) {
  const points = descendants(node, 'pt');
  if (!points.length) return referencedValues(descendants(node, 'f')[0]?.textContent, workbook);
  const values = [];
  for (const point of points) {
    const index = Number(point.getAttribute('idx'));
    if (Number.isInteger(index) && index >= 0 && index < 1048576) {
      values[index] = child(point, 'v')?.textContent ?? null;
    }
  }
  return values;
}

function chartPresentation(plot, workbook, title) {
  const kind = plot?.localName;
  const chartTypes = {
    barChart: 'bar', lineChart: 'line', areaChart: 'line',
    pieChart: 'pie', doughnutChart: 'doughnut', scatterChart: 'scatter'
  };
  const type = Object.hasOwn(chartTypes, kind) ? chartTypes[kind] : null;
  const grouping = child(plot, 'grouping')?.getAttribute('val');
  if (!type || grouping === 'percentStacked') return null;
  const circular = type === 'pie' || type === 'doughnut';
  const chartTextColor = getComputedStyle(document.documentElement).getPropertyValue('--ink').trim();
  const chartGrid = getComputedStyle(document.documentElement).getPropertyValue('--grid').trim();
  const series = descendants(plot, 'ser');
  let categories = [];
  const datasets = series.map((item, index) => {
    const scatter = type === 'scatter';
    const x = seriesValues(child(item, scatter ? 'xVal' : 'cat'), workbook);
    if (x.length > categories.length) categories = x;
    const y = seriesValues(child(item, scatter ? 'yVal' : 'val'), workbook);
    const color = SERIES_COLORS[index % SERIES_COLORS.length];
    const name = child(child(item, 'tx'), 'v')?.textContent || seriesValues(child(item, 'tx'), workbook)[0];
    const values = Array.from(y, (value, i) => {
      const number = value === '' || value === null || value === undefined ? NaN : Number(value);
      if (!Number.isFinite(number)) return null;
      if (!scatter) return number;
      const xValue = Number(x[i]);
      return x[i] !== null && Number.isFinite(xValue) ? { x: xValue, y: number } : null;
    });
    return {
      label: name || (series.length > 1 ? `系列 ${index + 1}` : ''),
      data: values, borderColor: color,
      backgroundColor: circular ? Array.from(values, (_, i) => SERIES_COLORS[i % SERIES_COLORS.length]) : color,
      pointRadius: type === 'line' ? 2 : undefined,
      fill: kind === 'areaChart'
    };
  }).filter(dataset => dataset.data.some(value => value !== null));
  if (datasets.length === 0) return null;
  const categoryCount = Math.max(categories.length, ...datasets.map(dataset => dataset.data.length));
  const stacked = grouping === 'stacked';
  return {
    type,
    data: {
      labels: Array.from({ length: categoryCount }, (_, index) => String(categories[index] ?? (index + 1))),
      datasets
    },
    options: {
      responsive: false, animation: false, color: chartTextColor,
      indexAxis: child(plot, 'barDir')?.getAttribute('val') === 'bar' ? 'y' : 'x',
      plugins: {
        title: { display: Boolean(title), text: title, color: chartTextColor },
        legend: { display: circular || datasets.length > 1, labels: { color: chartTextColor } }
      },
      scales: circular ? undefined : {
        x: { stacked, ticks: { color: chartTextColor, maxTicksLimit: 7 }, grid: { color: chartGrid } },
        y: { stacked, ticks: { color: chartTextColor, maxTicksLimit: 6 }, grid: { color: chartGrid } }
      }
    }
  };
}

async function readWorkbookCharts(file, workbook) {
  const zip = await JSZip.loadAsync(file);
  if (!zip.file(/^xl\/charts\/chart\d+\.xml$/).length) return new Map();
  const workbookPath = 'xl/workbook.xml';
  const workbookXml = await xmlPart(zip, workbookPath);
  const sheetRels = await relationships(zip, workbookPath);
  const bySheet = new Map();

  for (const sheetLink of descendants(workbookXml, 'sheet')) {
    const sheetPath = linkedPart(sheetRels, sheetLink);
    if (!sheetPath) continue;
    const sheet = await xmlPart(zip, sheetPath);
    const drawingLinks = descendants(sheet, 'drawing');
    if (drawingLinks.length === 0) continue;
    const sheetRelationships = await relationships(zip, sheetPath);
    const charts = [];
    for (const drawingLink of drawingLinks) {
      const drawingPath = linkedPart(sheetRelationships, drawingLink);
      if (!drawingPath) continue;
      const drawing = await xmlPart(zip, drawingPath);
      const drawingRelationships = await relationships(zip, drawingPath);
      for (const anchor of Array.from(drawing?.documentElement.children || [])) {
        const chartRef = descendants(anchor, 'chart')[0];
        const chartPath = linkedPart(drawingRelationships, chartRef);
        if (!chartPath) continue;
        const xml = await xmlPart(zip, chartPath);
        const chart = descendants(xml, 'chart')[0];
        const title = descendants(child(chart, 'title'), 't').map(node => node.textContent).join('');
        const plotArea = child(chart, 'plotArea');
        const plots = Array.from(plotArea?.children || []).filter(node => node.localName.endsWith('Chart'));
        const from = child(anchor, 'from');
        const row = Math.max(0, Math.min(1048575, Number(child(from, 'row')?.textContent) || 0));
        const column = Math.max(0, Math.min(16383, Number(child(from, 'col')?.textContent) || 0));
        charts.push({ row, column, title, config: plots.length === 1 ? chartPresentation(plots[0], workbook, title) : null });
      }
    }
    if (charts.length) bySheet.set(sheetLink.getAttribute('name'), charts);
  }
  return bySheet;
}
