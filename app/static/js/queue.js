// v1.7 — "En proceso" view: one card per recording with live progress.
// Polls /api/queue every 1.5 s while anything is queued or processing.
const Queue = (() => {
  let state = { items: [], running: false, active: 0 };
  let timer = null;
  let wasBusy = false;
  let lastFetch = Date.now();
  const $ = (id) => document.getElementById(id);
  const hasNative = () => !!(window.pywebview && window.pywebview.api);

  function init() {
    $('queue-clear-btn').addEventListener('click', async () => {
      try { await API.queueClear(); } catch {}
      refresh();
    });
    // Tick elapsed / remaining times every second between polls.
    setInterval(() => { if (activeCount() > 0) render(); }, 1000);
    refresh();
  }

  const activeCount = () => state.active || 0;
  const isRunning = () => !!state.running || activeCount() > 0;
  const lastOutputDir = () => {
    const items = state.items || [];
    return items.length ? items[items.length - 1].output_dir : '';
  };
  const inQueue = (recordingId) =>
    (state.items || []).some(i => i.recording_id === recordingId && (i.status === 'queued' || i.status === 'processing'));

  async function refresh() {
    try { state = await API.getQueue(); lastFetch = Date.now(); } catch { return; }
    render();
    if (typeof Upload !== 'undefined') Upload.render();
    const busy = activeCount() > 0;
    if (busy && !timer) timer = setInterval(refresh, 1500);
    if (!busy && timer) { clearInterval(timer); timer = null; }
    if (wasBusy && !busy && state.items.length) {
      const ok = state.items.filter(i => i.status === 'done').length;
      const bad = state.items.filter(i => i.status === 'error').length;
      showToast(`Cola terminada: ${ok} lista${ok === 1 ? '' : 's'}${bad ? `, ${bad} con error` : ''}.`,
                bad ? 'error' : 'success', 6000);
    }
    wasBusy = busy;
  }

  function fmtTime(sec) {
    sec = Math.max(0, Math.round(sec));
    const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
    if (h) return `${h}h ${String(m).padStart(2, '0')}m`;
    if (m) return `${m}m ${String(s).padStart(2, '0')}s`;
    return `${s}s`;
  }

  // Elapsed for a running item, advanced locally between polls.
  function elapsedOf(it) {
    if (it.elapsed == null) return null;
    return it.status === 'processing' ? it.elapsed + (Date.now() - lastFetch) / 1000 : it.elapsed;
  }

  function remainingOf(it, elapsed) {
    const p = it.percent || 0;
    // Before ~12 % the estimate is noise (model loading, audio extraction).
    if (it.status !== 'processing' || p < 12 || p >= 100 || !elapsed) return null;
    return elapsed * (100 - p) / p;
  }

  function renderBadge() {
    const b = $('nav-queue-badge');
    const n = activeCount();
    b.textContent = n ? String(n) : '';
    b.classList.toggle('hidden', n === 0);
  }

  function render() {
    renderBadge();
    const items = state.items || [];
    $('queue-empty').classList.toggle('hidden', items.length > 0);
    const done = items.filter(i => i.status === 'done' || i.status === 'error').length;
    $('queue-summary').textContent = items.length ? `${done} de ${items.length} terminadas` : '';
    const dir = lastOutputDir();
    $('queue-folder').textContent = dir ? `📁 Se guardan en: ${dir}` : '';

    const list = $('queue-list');
    list.innerHTML = '';
    items.forEach(it => list.appendChild(card(it)));
  }

  function card(it) {
    const el = document.createElement('div');
    el.className = `vm-card vm-card--${it.status}`;
    const elapsed = elapsedOf(it);
    const remaining = remainingOf(it, elapsed);
    const icon = { queued: '⏳', processing: '⚙️', done: '✅', error: '❌' }[it.status] || '•';

    let body = '';
    if (it.status === 'processing') {
      const pct = it.percent || 0;
      body = `
        <div class="vm-card-stage"><strong>${escHtml(it.stage || 'Procesando')}</strong>${it.detail ? ' · ' + escHtml(it.detail) : ''}</div>
        <div class="vm-big-bar"><div class="vm-big-fill" style="width:${pct}%"></div></div>
        <div class="vm-card-times">
          <span class="vm-pct">${pct}%</span>
          <span>⏱ ${elapsed != null ? fmtTime(elapsed) : '—'} transcurrido</span>
          <span>${remaining != null ? '≈ ' + fmtTime(remaining) + ' restante' : 'calculando tiempo restante…'}</span>
        </div>`;
    } else if (it.status === 'queued') {
      body = `<div class="vm-card-stage">En cola · posición ${it.position || '—'}</div>`;
    } else if (it.status === 'done') {
      const name = it.output_path ? it.output_path.split('/').pop() : '';
      body = `<div class="vm-card-stage">${name ? 'Guardado como <strong>' + escHtml(name) + '</strong>' : escHtml(it.stage || 'Listo')}
              ${elapsed != null ? ' · procesado en ' + fmtTime(elapsed) : ''}
              ${it.needs_identify ? ' · <span class="vm-hint">falta identificar las voces</span>' : ''}</div>`;
    } else {
      body = `<div class="vm-card-stage">No se pudo procesar.</div>`;
    }
    const err = (it.error ? `<div class="vm-row-err">${escHtml(it.error)}</div>` : '')
      + (it.warning ? `<div class="vm-row-warn">⚠️ ${escHtml(it.warning)}</div>` : '');

    el.innerHTML = `
      <div class="vm-card-head">
        <span class="vm-card-icon" aria-hidden="true">${icon}</span>
        <div class="vm-card-title">${escHtml(it.filename)}</div>
        <div class="vm-row-actions"></div>
      </div>
      ${body}${err}`;

    const actions = el.querySelector('.vm-row-actions');
    const addBtn = (label, cls, fn) => {
      const b = document.createElement('button');
      b.className = `btn ${cls} btn-sm`;
      b.textContent = label;
      b.addEventListener('click', fn);
      actions.appendChild(b);
    };
    if (it.status === 'queued') {
      addBtn('Quitar', 'btn-ghost', async () => {
        try { await API.queueRemove(it.recording_id); } catch (e) { showToast(e.message, 'error'); }
        refresh();
      });
    }
    if (it.status === 'done' && it.needs_identify) {
      addBtn('Identificar voces', 'btn-primary', () => openRecording(it.recording_id, 'identifying'));
    }
    if (it.status === 'done' && !it.needs_identify) {
      addBtn('Ver', 'btn-secondary', () => openRecording(it.recording_id, 'done'));
    }
    if (it.status === 'done' && it.output_path && hasNative()) {
      addBtn('Mostrar en Finder', 'btn-ghost', async () => {
        const r = await window.pywebview.api.reveal_in_finder(it.output_path);
        if (r && !r.ok) showToast(r.error, 'error');
      });
    }
    if (it.status === 'error') {
      addBtn('Ver error', 'btn-ghost', () => showErrorDetail(it.recording_id));
    }
    return el;
  }

  return { init, refresh, activeCount, isRunning, lastOutputDir, inQueue };
})();
