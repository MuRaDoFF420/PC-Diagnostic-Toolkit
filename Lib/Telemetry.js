// Self-contained report. All series come from the JSON embedded at capture time.
(() => {
  const plot = document.getElementById('telemetry');
  if (!plot) return;
  const test = JSON.parse(document.getElementById('diag-json').textContent).StressTests;
  const samples = test.Samples;
  if (!samples.length) return;
  const chart = document.getElementById('trend');
  const time = document.getElementById('plot-time');
  const choices = document.getElementById('plot-choices');
  const phase = document.getElementById('plot-phase');
  const values = document.getElementById('plot-values');
  const legend = document.getElementById('plot-legend');
  const titles = new Map(test.Stages.map(s => [s.PhaseId || s.Name, s.Title]));
  let rows = samples, last, width;
  const seconds = r => phase.value && Number.isFinite(r.PhaseSec) ? r.PhaseSec : r.ElapsedSec;
  const x = r => 48 + (width - 73) * seconds(r) / last;
  // Some offline Chromium installations have only an English ICU locale.
  const fmt = n => String(Math.round(n * 100) / 100).replace('.', ',');
  const series = [
    ['Temperatur', 'TempC', '°C', 100], ['FPS', 'Fps', 'FPS', 0], ['Yük', 'LoadPct', '%', 100],
    ['Tezlik', 'ClockMHz', 'MHz', 0], ['Güc', 'PowerW', 'W', 0], ['Fan', 'FanRpm', 'RPM', 0]
  ];
  const labels = {Cpu: 'CPU', Gpu: 'GPU', Hotspot: 'Hot Spot', Vram: 'VRAM', Disk: 'Disk', Ram: 'RAM'};
  const field = (device, key) => {
    if (device === 'Ram' && key === 'LoadPct') return 'RamUsedPct';
    if (device === 'Hotspot' && key === 'TempC') return 'GpuHotspotC';
    if (device === 'Vram' && key === 'TempC') return 'GpuMemoryC';
    return device + key;
  };
  const devices = key => Object.keys(labels).filter(device =>
    rows.some(r => Number.isFinite(r[field(device, key)])));
  const available = series.filter(([, key]) => devices(key).length);
  if (!available.length) return;
  plot.hidden = false;
  const svg = (tag, attributes, text) => {
    const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
    Object.entries(attributes).forEach(([k, v]) => node.setAttribute(k, v));
    if (text != null) node.textContent = text;
    chart.appendChild(node);
    return node;
  };
  const line = (x1, y1, x2, y2, cls) => svg('line', { x1, y1, x2, y2, class: cls });
  let cursor, current, visible;
  const select = index => {
    if (!current || !rows[index]) return;
    const item = rows[index];
    const [, key, unit] = current;
    const display = value => Number.isFinite(value) ? `${fmt(value)} ${unit}` : '—';
    cursor.setAttribute('x1', x(item));
    cursor.setAttribute('x2', x(item));
    time.value = index;
    const gauges = visible.map(device => `${labels[device]}: ${display(item[field(device, key)])}`);
    values.textContent = [`${titles.get(item.Phase) || item.Phase} · ${fmt(seconds(item))} s`, ...gauges].join('   |   ');
    time.setAttribute('aria-valuetext', values.textContent);
  };
  const draw = series => {
    current = series;
    const [name, key, unit, base] = series;
    visible = devices(key);
    Array.from(choices.children).forEach(el => el.setAttribute('aria-pressed', String(el.textContent === name)));
    chart.textContent = '';
    width = chart.clientWidth || 960;
    chart.setAttribute('viewBox', `0 0 ${width} 204`);
    chart.setAttribute('aria-label', name === unit ? name : `${name} (${unit})`);
    const highest = rows.reduce((max, r) => Math.max(max, ...visible.map(d => r[field(d, key)] || 0)), base);
    const step = highest > 1000 ? 500 : highest > 200 ? 50 : highest > 100 ? 10 : highest > 20 ? 5 : 1;
    const ceiling = Math.max(1, Math.ceil(highest / (4 * step))) * 4 * step;
    const y = v => 176 - v / ceiling * 155;
    for (let i = 0; i <= 4; i++) {
      const v = ceiling * i / 4;
      line(48, y(v), width - 25, y(v), 'grid-line');
      svg('text', { x: 40, y: y(v) + 4, 'text-anchor': 'end' }, v);
      if (width >= 360 || i % 2 === 0) {
        const t = Math.round(last * i / 4 * 10) / 10;
        svg('text', { x: 48 + (width - 73) * i / 4, y: 197, 'text-anchor': 'middle' }, `${fmt(t)} s`);
      }
    }
    let labelEnd = 0;
    if (!phase.value) rows.forEach((r, i) => {
      if (i && r.Phase === rows[i - 1].Phase) return;
      if (i) line(x(r), 21, x(r), 176, 'phase-line');
      if (/^(?:CPU|GPU|RAM|VRAM|DISK)(?:_\d+p)?$/.test(r.Phase) && x(r) > labelEnd) {
        const label = r.Phase.replace('_', ' ');
        const end = x(r) + 8 * label.length + 10;
        if (end < width) {
          svg('text', { x: x(r) + 3, y: 15 }, label);
          labelEnd = end;
        }
      }
    });
    legend.textContent = '';
    visible.forEach(device => {
      const entry = document.createElement('span');
      entry.className = device;
      entry.textContent = labels[device];
      legend.appendChild(entry);
      let path = '', previous = null;
      for (const r of rows) {
        const value = r[field(device, key)];
        if (!Number.isFinite(value)) { previous = null; continue; }
        const connected = previous && r.ElapsedSec - previous.ElapsedSec < 4 &&
          (key !== 'Fps' || r.Phase === previous.Phase);
        path += `${connected ? 'L' : 'M'}${x(r).toFixed(2)},${y(value).toFixed(2)} `;
        if (!connected) path += 'h0.1 ';
        previous = r;
      }
      if (path) svg('path', { d: path, class: `curve ${device}` });
    });
    cursor = line(48, 21, 48, 176, 'cursor');
    let index = Number(time.value);
    if (!visible.some(d => Number.isFinite(rows[index][field(d, key)]))) {
      index = rows.findIndex(r => visible.some(d => Number.isFinite(r[field(d, key)])));
    }
    select(index);
  };
  available.forEach(series => {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = series[0];
    button.addEventListener('click', () => draw(series));
    choices.appendChild(button);
  });
  // Restrict the chart to fields actually recorded in the selected phase.
  const phases = Array.from(new Set(samples.map(r => r.Phase)));
  if (phases.length > 1) {
    phases.forEach(p => phase.add(new Option(titles.get(p) || p, p)));
    phase.hidden = false;
  }
  const changePhase = () => {
    rows = phase.value ? samples.filter(r => r.Phase === phase.value) : samples;
    last = Math.max(1, seconds(rows[rows.length - 1]));
    time.max = String(rows.length - 1);
    time.value = time.max;
    const options = available.filter((s, i) => {
      const present = devices(s[1]).length > 0;
      choices.children[i].hidden = !present;
      return present;
    });
    time.hidden = !options.length;
    if (options.length) draw(options.includes(current) ? current : options[0]);
    else {
      current = null;
      chart.textContent = legend.textContent = '';
      values.textContent = 'Bu mərhələdə ölçmə yoxdur.';
    }
  };
  phase.addEventListener('change', changePhase);
  time.addEventListener('input', () => select(Number(time.value)));
  chart.addEventListener('pointermove', event => {
    const box = chart.getBoundingClientRect();
    const vx = width * (event.clientX - box.left) / box.width;
    let index = 0;
    for (let i = 1; i < rows.length; ++i) {
      if (Math.abs(x(rows[i]) - vx) < Math.abs(x(rows[index]) - vx)) index = i;
    }
    select(index);
  });
  changePhase();
  // The chart starts inside a closed <details>. Keep text legible when the
  // section opens and when a narrow phone or browser panel changes width.
  const resize = () => {
    if (current && chart.clientWidth && chart.clientWidth !== width) draw(current);
  };
  if (window.ResizeObserver) new ResizeObserver(resize).observe(chart);
  else {
    plot.closest('details').addEventListener('toggle', resize);
    window.addEventListener('resize', resize);
  }
})();
