// v1.7 — multi-file selection + staging list. Files picked with the native
// dialog (or dropped, when native drop is available) are read IN PLACE by
// path: no copy, no upload. Plain browser File objects (fallback) are uploaded.
const Upload = (() => {
  const ALLOWED = ['.mp3', '.mp4', '.m4a', '.wav'];
  const MAX_MB = 1000;
  const MAX_ITEMS = 12;

  let staged = [];   // [{key, name, size, path?, file?}]

  const $ = (id) => document.getElementById(id);
  const hasNative = () => !!(window.pywebview && window.pywebview.api && window.pywebview.api.pick_files);

  function init() {
    const zone = $('drop-zone');
    const input = $('file-input');
    const btn = $('select-file-btn');

    btn.addEventListener('click', (e) => { e.stopPropagation(); pick(); });
    zone.addEventListener('click', () => pick());
    input.addEventListener('change', () => { addFiles(input.files); input.value = ''; });

    zone.addEventListener('dragover', (e) => { e.preventDefault(); zone.classList.add('drag-over'); });
    zone.addEventListener('dragleave', () => zone.classList.remove('drag-over'));
    zone.addEventListener('drop', (e) => {
      e.preventDefault();
      zone.classList.remove('drag-over');
      // With native drop the launcher sends real paths via Upload.addPaths().
      if (window.__vmNativeDrop) return;
      addFiles(e.dataTransfer.files);
    });

    $('process-btn').addEventListener('click', start);
    $('format-select').addEventListener('change', (e) => {
      API.saveSettings({ export_format: e.target.value }).catch(() => {});
    });
    $('language-select').addEventListener('change', (e) => {
      API.saveSettings({ language: e.target.value }).catch(() => {});
    });
    API.getSettings().then(st => {
      if (st && st.export_format) $('format-select').value = st.export_format;
      if (st && st.language) $('language-select').value = st.language;
    }).catch(() => {});
    render();
  }

  async function pick() {
    if (hasNative()) {
      try {
        const r = await window.pywebview.api.pick_files();
        if (r && r.ok) addPaths(r.files || []);
        else if (r && r.error) showToast('No se pudo abrir el selector: ' + r.error, 'error');
      } catch (err) {
        showToast('No se pudo abrir el selector: ' + err, 'error');
      }
    } else {
      $('file-input').click();
    }
  }

  function validate(name, size) {
    const ext = '.' + name.split('.').pop().toLowerCase();
    if (!ALLOWED.includes(ext)) return `Formato no soportado: ${name}. Usa MP3, MP4, M4A o WAV.`;
    if (size > MAX_MB * 1024 * 1024) return `${name} supera los ${MAX_MB} MB.`;
    return null;
  }

  function add(item) {
    const err = validate(item.name, item.size);
    if (err) { showToast(err, 'error', 5000); return false; }
    const key = item.path || `${item.name}:${item.size}`;
    if (staged.some(s => s.key === key)) return false;
    const room = MAX_ITEMS - Queue.activeCount() - staged.length;
    if (room <= 0) {
      showToast(`La cola admite máximo ${MAX_ITEMS} grabaciones pendientes.`, 'error', 5000);
      return false;
    }
    staged.push({ ...item, key });
    return true;
  }

  function addPaths(infos) {
    (infos || []).forEach(f => add({ name: f.name, size: f.size, path: f.path }));
    render();
  }

  function addFiles(fileList) {
    Array.from(fileList || []).forEach(f => add({ name: f.name, size: f.size, file: f }));
    render();
  }

  function removeStaged(key) {
    staged = staged.filter(s => s.key !== key);
    render();
  }

  function render() {
    const panel = $('staging');
    const list = $('staging-list');
    panel.classList.toggle('hidden', staged.length === 0);
    $('staging-count').textContent = staged.length ? `${staged.length} archivo${staged.length > 1 ? 's' : ''}` : '';
    list.innerHTML = '';
    staged.forEach(s => {
      const li = document.createElement('li');
      li.className = 'vm-row';
      li.innerHTML = `
        <span aria-hidden="true">🎵</span>
        <div class="vm-row-main">
          <div class="vm-row-name">${escHtml(s.name)}</div>
          <div class="vm-row-sub">${formatBytes(s.size)}${s.path ? ' · ' + escHtml(s.path) : ' · se copiará a VozMeet'}</div>
        </div>
        <button class="vm-x" title="Quitar" aria-label="Quitar ${escHtml(s.name)}">✕</button>`;
      li.querySelector('.vm-x').addEventListener('click', () => removeStaged(s.key));
      list.appendChild(li);
    });
    const btn = $('process-btn');
    const n = staged.length;
    btn.textContent = Queue.isRunning()
      ? `Agregar ${n} a la cola →`
      : `Procesar ${n} grabaci${n === 1 ? 'ón' : 'ones'} →`;
    const hint = $('process-hint');
    if (hint) {
      const dir = Queue.lastOutputDir();
      hint.textContent = Queue.isRunning() && dir
        ? `Hay una cola en curso: se agregarán a ella y se guardarán en ${dir}`
        : 'Al procesar te preguntaré en qué carpeta guardar las transcripciones.';
    }
  }

  async function start() {
    if (!staged.length) return;
    const btn = $('process-btn');
    btn.disabled = true;
    try {
      // Ask for the output folder every time a new run starts. If the queue is
      // already running, new files go to the last chosen folder (no prompt).
      let outputDir = null;
      if (!Queue.isRunning()) {
        if (!hasNative()) {
          showToast('Abre VozMeet desde la app para elegir la carpeta de salida.', 'error');
          return;
        }
        const r = await window.pywebview.api.pick_output_folder();
        if (!r || !r.ok) {
          if (r && r.error) showToast('No se pudo elegir la carpeta: ' + r.error, 'error');
          return;  // cancelled → nothing queued, files stay staged
        }
        outputDir = r.path;
      }

      const format = $('format-select').value;
      const paths = staged.filter(s => s.path).map(s => s.path);
      const recording_ids = [];
      for (const s of staged.filter(s => s.file)) {
        btn.textContent = `Copiando ${s.name}…`;
        const up = await API.upload(s.file);
        recording_ids.push(up.recording_id);
      }

      const language = $('language-select').value;
      const res = await API.queueAdd({ paths, recording_ids, output_dir: outputDir, format, language });
      if (res.errors && res.errors.length) showToast(res.errors.join(' '), 'error', 7000);
      const n = (res.added || []).length;
      if (n) showToast(`${n} grabaci${n === 1 ? 'ón' : 'ones'} en cola.`, 'success');
      staged = [];
      await Queue.refresh();
      if (n) showView('queue');
    } catch (err) {
      showToast('No se pudo iniciar: ' + err.message, 'error', 6000);
    } finally {
      btn.disabled = false;
      render();
    }
  }

  function formatBytes(b) {
    if (b < 1024) return b + ' B';
    if (b < 1024 * 1024) return (b / 1024).toFixed(1) + ' KB';
    if (b < 1024 * 1024 * 1024) return (b / (1024 * 1024)).toFixed(1) + ' MB';
    return (b / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }

  return { init, addPaths, render };
})();
