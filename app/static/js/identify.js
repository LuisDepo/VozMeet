const Identify = (() => {
  const COLORS = ['spk-color-0','spk-color-1','spk-color-2','spk-color-3',
                  'spk-color-4','spk-color-5','spk-color-6','spk-color-7'];
  const TEXT_COLORS = ['spk-text-0','spk-text-1','spk-text-2','spk-text-3',
                       'spk-text-4','spk-text-5','spk-text-6','spk-text-7'];

  let speakersData = [];
  let assignments = {};
  let knownSpeakers = [];
  let currentAudio = null;
  let recordingId = null;
  let onDoneCb = null;

  async function load(recId, onDone) {
    recordingId = recId;
    onDoneCb = onDone;
    assignments = {};

    try {
      [speakersData, knownSpeakers] = await Promise.all([
        API.getRecordingSpeakers(recId),
        API.getSpeakers(),
      ]);
    } catch (err) {
      showToast('Error al cargar hablantes: ' + err.message, 'error');
      return;
    }

    const container = document.getElementById('speakers-container');
    container.innerHTML = '';

    speakersData.forEach((spk, idx) => {
      const colorIdx = idx % COLORS.length;
      const card = buildSpeakerCard(spk, idx, colorIdx);
      container.appendChild(card);

      const conf = spk.match_confidence || 0;
      // Auto-confirm high-confidence matches that have a real name (not generic)
      if (spk.speaker_id && spk.display_name && conf >= 0.85) {
        assignments[spk.raw_label] = {
          raw_label: spk.raw_label,
          speaker_id: spk.speaker_id,
          display_name: spk.display_name,
        };
        markConfirmed(spk.raw_label, spk.display_name);
      }
    });

    updateGenerateBtn();
  }

  function buildSpeakerCard(spk, idx, colorIdx) {
    const conf = spk.match_confidence || 0;
    const confPct = Math.round(conf * 100);
    const talkMin = Math.floor(spk.talk_time / 60);
    const talkSec = Math.round(spk.talk_time % 60);
    const pct = spk.talk_percent || 0;

    const card = document.createElement('div');
    card.className = 'card speaker-card';
    card.dataset.rawLabel = spk.raw_label;

    const initial = spk.display_name ? spk.display_name[0].toUpperCase() : (idx + 1).toString();

    let suggestionHTML = '';
    if (spk.speaker_id && spk.display_name && conf >= 0.75 && conf < 0.85) {
      suggestionHTML = `
        <div class="suggestion-box">
          <span>💡 ¿Es <strong>${escHtml(spk.display_name)}</strong>?</span>
          <span class="confidence-med">${confPct}% confianza</span>
          <button class="btn btn-sm btn-primary" onclick="Identify.confirmSuggestion('${spk.raw_label}', ${spk.speaker_id}, '${escHtml(spk.display_name)}')">
            Confirmar
          </button>
        </div>`;
    }

    card.innerHTML = `
      <div class="speaker-card-header">
        <div class="speaker-avatar ${COLORS[colorIdx]}">${escHtml(initial)}</div>
        <div class="speaker-info">
          <div class="speaker-label">Voz ${idx + 1}</div>
          <div class="speaker-stats">Habla el ${pct}% del tiempo (${talkMin}m ${talkSec}s)</div>
        </div>
        ${spk.sample_filename
          ? `<button class="play-btn" id="play-${spk.raw_label}"
               onclick="Identify.togglePlay('${spk.raw_label}', '${spk.sample_filename}')"
               aria-label="Reproducir muestra de voz">▶</button>`
          : ''}
      </div>
      ${suggestionHTML}
      <div class="identity-area" id="identity-area-${spk.raw_label}">
        <div class="identity-input-row">
          <div class="identity-search-wrap">
            <input type="text" class="identity-input"
              id="identity-input-${spk.raw_label}"
              placeholder="Buscar o escribir nombre..."
              autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"
              aria-label="Nombre del hablante"
              oninput="Identify.onSearch('${spk.raw_label}', this.value)"
              onkeydown="Identify.onKeyDown(event, '${spk.raw_label}')">
            <div class="identity-dropdown hidden" id="dropdown-${spk.raw_label}"></div>
          </div>
          <button class="btn btn-sm btn-ghost" style="white-space:nowrap;color:var(--text-tertiary)"
            onclick="Identify.skipSpeaker('${spk.raw_label}')"
            aria-label="Dejar sin identificar">Sin ID</button>
        </div>
      </div>`;

    return card;
  }

  function onSearch(rawLabel, query) {
    const dropdown = document.getElementById(`dropdown-${rawLabel}`);
    if (!query.trim()) {
      dropdown.classList.add('hidden');
      return;
    }

    // Accent-insensitive match ("Gomez" finds "Gómez"); names starting with
    // the text go first.
    const fold = (t) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
    const q = fold(query.trim());
    const matches = knownSpeakers
      .filter(s => fold(s.display_name).includes(q))
      .sort((a, b) => (fold(b.display_name).startsWith(q) ? 1 : 0) - (fold(a.display_name).startsWith(q) ? 1 : 0)
                      || a.display_name.localeCompare(b.display_name, 'es'));

    dropdown.innerHTML = '';
    matches.slice(0, 8).forEach((s, i) => {
      const item = document.createElement('div');
      item.className = 'identity-dropdown-item' + (i === 0 ? ' highlighted' : '');
      item.innerHTML = `<span class="idd-avatar">${escHtml(s.display_name.charAt(0).toUpperCase())}</span>` +
                       `<span>${highlight(s.display_name, q)}</span>`;
      item.dataset.speakerId = s.id;
      item.dataset.name = s.display_name;
      item.addEventListener('mousedown', (e) => {
        e.preventDefault();
        selectSpeaker(rawLabel, s.id, s.display_name);
      });
      dropdown.appendChild(item);
    });

    const exact = matches.some(s => fold(s.display_name) === q);
    if (!exact) {
      const newItem = document.createElement('div');
      newItem.className = 'identity-dropdown-item new-profile' + (matches.length ? '' : ' highlighted');
      newItem.textContent = `➕ Crear perfil nuevo "${query.trim()}"`;
      newItem.dataset.name = query.trim();
      newItem.addEventListener('mousedown', (e) => {
        e.preventDefault();
        selectSpeaker(rawLabel, null, query.trim());
      });
      dropdown.appendChild(newItem);
    }

    dropdown.classList.remove('hidden');
  }

  function highlight(name, foldedQuery) {
    const fold = (t) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
    const i = fold(name).indexOf(foldedQuery);
    if (i < 0 || !foldedQuery) return escHtml(name);
    return escHtml(name.slice(0, i)) + '<strong>' + escHtml(name.slice(i, i + foldedQuery.length)) +
           '</strong>' + escHtml(name.slice(i + foldedQuery.length));
  }

  function onKeyDown(event, rawLabel) {
    const dropdown = document.getElementById(`dropdown-${rawLabel}`);
    const items = [...dropdown.querySelectorAll('.identity-dropdown-item')];
    const open = !dropdown.classList.contains('hidden') && items.length;
    let idx = items.findIndex(el => el.classList.contains('highlighted'));

    if ((event.key === 'ArrowDown' || event.key === 'ArrowUp') && open) {
      event.preventDefault();
      idx = event.key === 'ArrowDown' ? Math.min(idx + 1, items.length - 1) : Math.max(idx - 1, 0);
      items.forEach((el, i) => el.classList.toggle('highlighted', i === idx));
      if (items[idx].scrollIntoView) items[idx].scrollIntoView({ block: 'nearest' });
      return;
    }
    if (event.key === 'Enter') {
      event.preventDefault();
      // Enter picks the highlighted option (an existing profile when there is
      // one) instead of always creating a new profile from the typed text.
      if (open && idx >= 0) {
        const el = items[idx];
        selectSpeaker(rawLabel, el.dataset.speakerId ? Number(el.dataset.speakerId) : null, el.dataset.name);
        return;
      }
      const val = document.getElementById(`identity-input-${rawLabel}`).value.trim();
      if (val) selectSpeaker(rawLabel, null, val);
    }
    if (event.key === 'Escape') {
      dropdown.classList.add('hidden');
    }
  }

  function selectSpeaker(rawLabel, speakerId, displayName) {
    assignments[rawLabel] = { raw_label: rawLabel, speaker_id: speakerId, display_name: displayName };
    document.getElementById(`dropdown-${rawLabel}`).classList.add('hidden');
    markConfirmed(rawLabel, displayName);
    updateGenerateBtn();
  }

  function skipSpeaker(rawLabel) {
    // Mark as "Sin identificar" — will be saved with speaker_id=NULL
    assignments[rawLabel] = { raw_label: rawLabel, speaker_id: null, display_name: null };
    markConfirmed(rawLabel, 'Sin identificar');
    updateGenerateBtn();
  }

  function markConfirmed(rawLabel, displayName) {
    const area = document.getElementById(`identity-area-${rawLabel}`);
    if (!area) return;
    const label = displayName || 'Sin identificar';
    area.innerHTML = `
      <div class="identity-confirmed">
        <span>${displayName ? '✅' : '⬜'}</span>
        <span>${escHtml(label)}</span>
        <button class="btn btn-sm btn-ghost" onclick="Identify.clearAssignment('${rawLabel}')"
          aria-label="Cambiar nombre">Cambiar</button>
      </div>`;
  }

  function clearAssignment(rawLabel) {
    delete assignments[rawLabel];
    const spk = speakersData.find(s => s.raw_label === rawLabel);
    if (!spk) return;
    const idx = speakersData.indexOf(spk);
    const area = document.getElementById(`identity-area-${rawLabel}`);
    area.innerHTML = `
      <div class="identity-input-row">
        <div class="identity-search-wrap">
          <input type="text" class="identity-input"
            id="identity-input-${rawLabel}"
            placeholder="Buscar o escribir nombre..."
            autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"
            aria-label="Nombre del hablante"
            oninput="Identify.onSearch('${rawLabel}', this.value)"
            onkeydown="Identify.onKeyDown(event, '${rawLabel}')">
          <div class="identity-dropdown hidden" id="dropdown-${rawLabel}"></div>
        </div>
        <button class="btn btn-sm btn-ghost" style="white-space:nowrap;color:var(--text-tertiary)"
          onclick="Identify.skipSpeaker('${rawLabel}')"
          aria-label="Dejar sin identificar">Sin ID</button>
      </div>`;
    updateGenerateBtn();
  }

  function confirmSuggestion(rawLabel, speakerId, displayName) {
    selectSpeaker(rawLabel, speakerId, displayName);
  }

  function togglePlay(rawLabel, filename) {
    const btn = document.getElementById(`play-${rawLabel}`);
    if (currentAudio && !currentAudio.paused) {
      currentAudio.pause();
      document.querySelectorAll('.play-btn').forEach(b => {
        b.textContent = '▶';
        b.classList.remove('playing');
      });
      if (btn.dataset.playing === rawLabel) {
        btn.dataset.playing = '';
        return;
      }
    }

    const audio = new Audio(API.sampleUrl(filename));
    currentAudio = audio;
    btn.textContent = '⏹';
    btn.classList.add('playing');
    btn.dataset.playing = rawLabel;

    audio.addEventListener('ended', () => {
      btn.textContent = '▶';
      btn.classList.remove('playing');
    });
    audio.play().catch(() => showToast('No se pudo reproducir la muestra.', 'error'));
  }

  function updateGenerateBtn() {
    const total = speakersData.length;
    const confirmed = Object.keys(assignments).length;
    const btn = document.getElementById('generate-transcript-btn');
    // Always enabled — partial identification is allowed
    btn.disabled = false;
    if (confirmed === 0) {
      btn.textContent = 'Generar Transcripción →';
    } else if (confirmed < total) {
      btn.textContent = `Generar Transcripción (${confirmed}/${total} identificadas) →`;
    } else {
      btn.textContent = 'Generar Transcripción →';
    }
  }

  async function generate() {
    const btn = document.getElementById('generate-transcript-btn');
    btn.disabled = true;
    btn.textContent = 'Generando...';
    try {
      // Include ALL speakers — unassigned ones will have display_name: null
      const allAssignments = speakersData.map(spk =>
        assignments[spk.raw_label] || { raw_label: spk.raw_label, speaker_id: null, display_name: null }
      );
      const payload = { assignments: allAssignments };
      const res = await API.identifySpeakers(recordingId, payload);
      if (res && res.output_path) {
        showToast('Archivo actualizado con los nombres: ' + res.output_path.split('/').pop(), 'success', 5000);
      }
      if (typeof Queue !== 'undefined') Queue.refresh();
      onDoneCb(recordingId);
    } catch (err) {
      showToast('Error al generar transcripción: ' + err.message, 'error');
      btn.disabled = false;
      updateGenerateBtn();
    }
  }

  function escHtml(str) {
    if (!str) return '';
    return str.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
  }

  return { load, onSearch, onKeyDown, clearAssignment, confirmSuggestion, skipSpeaker, togglePlay, generate };
})();
