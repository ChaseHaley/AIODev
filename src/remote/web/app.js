(() => {
  'use strict';

  const state = {
    tab: 'activity',
    activePane: 0,
    activeWorkspace: 0,
    showScrollback: true,
    followBottom: true,
    data: null,
    activity: [],
    paneSnapshot: null,
    ws: null,
    wsDelay: 800,
    pushSupported: false,
    pushSubscribed: false,
  };

  const $ = (id) => document.getElementById(id);
  const els = {
    pairScreen: $('pair-screen'),
    pairForm: $('pair-form'),
    pairInput: $('pair-input'),
    pairError: $('pair-error'),
    app: $('app'),
    btnBack: $('btn-back'),
    brandIcon: $('brand-icon'),
    topTitle: $('topbar-title'),
    topSub: $('topbar-sub'),
    connDot: $('conn-dot'),
    btnPush: $('btn-push'),
    btnPaneMode: $('btn-pane-mode'),
    viewActivity: $('view-activity'),
    viewWorkspaces: $('view-workspaces'),
    viewPane: $('view-pane'),
    termScroll: $('term-scroll'),
    termHistory: $('term-history'),
    termScreen: $('term-screen'),
    btnJump: $('btn-jump-bottom'),
    quickKeys: $('quick-keys'),
    composer: $('composer'),
    composerInput: $('composer-input'),
    tabbar: $('tabbar'),
    badgeNeeds: $('badge-needs'),
    toast: $('toast'),
  };

  let toastTimer = 0;
  function showToast(msg) {
    els.toast.textContent = msg;
    els.toast.classList.remove('hidden');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => els.toast.classList.add('hidden'), 2400);
  }

  async function api(path, opts = {}) {
    const res = await fetch(path, Object.assign({ credentials: 'same-origin' }, opts));
    if (res.status === 401) {
      showPairScreen();
      throw new Error('unauthorized');
    }
    const text = await res.text();
    let json = null;
    try { json = text ? JSON.parse(text) : null; } catch (_) {}
    if (!res.ok) throw new Error((json && json.error) || res.statusText);
    return json;
  }

  function showPairScreen() {
    els.app.classList.add('hidden');
    els.pairScreen.classList.remove('hidden');
    if (state.ws) { try { state.ws.close(); } catch (_) {} state.ws = null; }
  }

  function showApp() {
    els.pairScreen.classList.add('hidden');
    els.app.classList.remove('hidden');
  }

  function applyTheme(theme) {
    if (!theme) return;
    const r = document.documentElement.style;
    const map = {
      bg: '--bg', surface: '--surface', surface2: '--surface-2', border: '--border',
      fg: '--fg', muted: '--muted', accent: '--accent',
      success: '--success', warning: '--warning', error: '--error',
      termBg: '--term-bg', termFg: '--term-fg',
    };
    for (const [k, cssVar] of Object.entries(map)) {
      if (theme[k]) r.setProperty(cssVar, theme[k]);
    }
    if (theme.surface) {
      const meta = $('meta-theme-color');
      if (meta) meta.setAttribute('content', theme.surface);
    }
  }

  async function refreshState() {
    const data = await api('/api/state');
    state.data = data;
    state.activity = data.activity || [];
    if (data.theme) applyTheme(data.theme);
    if (!state.activeWorkspace && data.workspaces && data.workspaces.length) {
      const sel = data.workspaces.find((w) => w.selected) || data.workspaces[0];
      state.activeWorkspace = sel.id;
    }
    updateNeedsBadge();
    renderCurrent();
  }

  function updateNeedsBadge() {
    const needs = state.activity.filter((a) => a.section === 'needs_you' && !a.quiet).length;
    if (needs > 0) {
      els.badgeNeeds.textContent = String(needs);
      els.badgeNeeds.classList.remove('hidden');
    } else {
      els.badgeNeeds.classList.add('hidden');
    }
  }

  function renderCurrent() {
    if (state.activePane) {
      renderPaneHeader();
      return;
    }
    els.btnBack.classList.add('hidden');
    els.brandIcon.classList.remove('hidden');
    els.btnPaneMode.classList.add('hidden');
    els.tabbar.classList.remove('hidden');
    els.viewPane.classList.add('hidden');
    if (state.tab === 'activity') {
      els.topTitle.textContent = 'Activity';
      els.topSub.textContent = state.activity.length ? (state.activity.length + ' reporting') : 'Quiet';
      els.viewActivity.classList.remove('hidden');
      els.viewWorkspaces.classList.add('hidden');
      renderActivity();
    } else {
      els.topTitle.textContent = 'Workspaces';
      const paneCount = (state.data && state.data.panes) ? state.data.panes.length : 0;
      els.topSub.textContent = paneCount + (paneCount === 1 ? ' pane' : ' panes');
      els.viewActivity.classList.add('hidden');
      els.viewWorkspaces.classList.remove('hidden');
      renderWorkspaces();
    }
  }

  function renderActivity() {
    const root = els.viewActivity;
    root.innerHTML = '';
    if (!state.activity.length) {
      const panes = (state.data && state.data.panes) || [];
      root.innerHTML = `<div class="empty-state"><h2>All quiet</h2><p>${
        panes.length ? 'No agents are reporting status yet. Switch to Workspaces to view your ' + panes.length + ' open panes.' : 'No open panes.'
      }</p></div>`;
      return;
    }
    const groups = [
      { key: 'needs_you', label: 'Needs you', urgent: true },
      { key: 'working', label: 'Working', urgent: false },
      { key: 'finished', label: 'Finished', urgent: false },
      { key: 'idle', label: 'Idle', urgent: false },
    ];
    for (const g of groups) {
      const items = state.activity.filter((a) => a.section === g.key);
      if (!items.length) continue;
      const hdr = document.createElement('div');
      hdr.className = 'section-header' + (g.urgent ? ' urgent' : '');
      hdr.innerHTML = `<span>${g.label}</span><span>${items.length}</span>`;
      root.appendChild(hdr);
      const list = document.createElement('div');
      list.className = 'card-list';
      for (const item of items) {
        const card = document.createElement('button');
        card.className = 'row-card'
          + (item.state === 'blocked' ? ' urgent' : '')
          + (item.state === 'error' ? ' error' : '')
          + (item.quiet ? ' quiet' : '');
        card.innerHTML = `
          <span class="status-dot ${esc(item.state)}"></span>
          <div class="row-main">
            <div class="row-top">
              <span class="row-name">${esc(item.name || ('Pane ' + item.pane))}</span>
              <span class="row-age">${esc(item.age || '')}</span>
            </div>
            ${item.message ? `<div class="row-msg">${esc(item.message)}</div>` : ''}
            <div class="row-meta">${esc(item.location || '')}</div>
          </div>
          ${!item.read ? '<span class="unread-pip"></span>' : ''}
        `;
        card.addEventListener('click', () => openPane(item.pane));
        list.appendChild(card);
      }
      root.appendChild(list);
    }
  }

  function renderWorkspaces() {
    const root = els.viewWorkspaces;
    root.innerHTML = '';
    const workspaces = (state.data && state.data.workspaces) || [];
    const panes = (state.data && state.data.panes) || [];
    if (!workspaces.length) {
      root.innerHTML = '<div class="empty-state"><h2>No workspaces</h2></div>';
      return;
    }
    const pills = document.createElement('div');
    pills.className = 'ws-pills';
    for (const ws of workspaces) {
      const btn = document.createElement('button');
      btn.className = 'ws-pill' + (ws.id === state.activeWorkspace ? ' active' : '');
      btn.textContent = ws.name || ('Workspace ' + ws.id);
      btn.addEventListener('click', () => {
        state.activeWorkspace = ws.id;
        renderWorkspaces();
      });
      pills.appendChild(btn);
    }
    root.appendChild(pills);

    const actions = document.createElement('div');
    actions.className = 'ws-actions';
    const newTabBtn = document.createElement('button');
    newTabBtn.className = 'action-chip';
    newTabBtn.textContent = '+ New tab';
    newTabBtn.addEventListener('click', async () => {
      try {
        const res = await api('/api/tab/new', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ workspace: state.activeWorkspace }),
        });
        await refreshState();
        if (res && res.pane) openPane(res.pane);
      } catch (err) {
        showToast(err.message);
      }
    });
    actions.appendChild(newTabBtn);
    root.appendChild(actions);

    const wsPanes = panes.filter((p) => p.workspace === state.activeWorkspace);
    const byTab = new Map();
    for (const p of wsPanes) {
      const key = p.tab || 0;
      if (!byTab.has(key)) byTab.set(key, []);
      byTab.get(key).push(p);
    }
    for (const [tabIdx, tabPanes] of byTab.entries()) {
      const tabName = (tabPanes[0] && tabPanes[0].tab_name) || ('Tab ' + tabIdx);
      const hdr = document.createElement('div');
      hdr.className = 'section-header';
      hdr.innerHTML = `<span>${esc(tabName)}</span><span>${tabPanes.length}</span>`;
      root.appendChild(hdr);
      const list = document.createElement('div');
      list.className = 'card-list';
      for (const p of tabPanes) {
        const act = state.activity.find((a) => a.pane === p.id);
        const dotClass = act ? act.state : (p.status === 'running' ? '' : 'error');
        const card = document.createElement('button');
        card.className = 'row-card';
        card.innerHTML = `
          <span class="status-dot ${esc(dotClass)}"></span>
          <div class="row-main">
            <div class="row-top">
              <span class="row-name">${esc(p.name || p.title || p.process || ('Pane ' + p.id))}</span>
              <span class="row-age">#${p.id}</span>
            </div>
            <div class="row-meta">${esc([p.process, p.directory].filter(Boolean).join(' · '))}</div>
          </div>
        `;
        card.addEventListener('click', () => openPane(p.id));
        list.appendChild(card);
      }
      root.appendChild(list);
    }
  }

  function renderPaneHeader() {
    const panes = (state.data && state.data.panes) || [];
    const p = panes.find((x) => x.id === state.activePane);
    els.btnBack.classList.remove('hidden');
    els.brandIcon.classList.add('hidden');
    els.btnPaneMode.classList.remove('hidden');
    els.btnPaneMode.textContent = state.showScrollback ? 'Scrollback' : 'Live only';
    els.tabbar.classList.add('hidden');
    els.viewActivity.classList.add('hidden');
    els.viewWorkspaces.classList.add('hidden');
    els.viewPane.classList.remove('hidden');
    els.topTitle.textContent = p ? (p.name || p.title || p.process || ('Pane ' + p.id)) : ('Pane ' + state.activePane);
    els.topSub.textContent = p ? [p.workspace_name, p.directory].filter(Boolean).join(' · ') : '';
  }

  async function openPane(paneId) {
    state.activePane = Number(paneId);
    state.followBottom = true;
    state.paneSnapshot = null;
    els.termHistory.textContent = '';
    els.termScreen.innerHTML = '';
    if (location.hash !== '#pane=' + state.activePane) {
      history.replaceState(null, '', '#pane=' + state.activePane);
    }
    renderPaneHeader();
    sendWs({ type: 'watch', pane: state.activePane });
    await fetchPane(state.activePane);
    api('/api/pane/' + state.activePane + '/read', { method: 'POST' }).catch(() => {});
  }

  function closePaneView() {
    state.activePane = 0;
    sendWs({ type: 'unwatch' });
    if (location.hash) history.replaceState(null, '', '/');
    renderCurrent();
    refreshState().catch(() => {});
  }

  async function fetchPane(paneId) {
    try {
      const snap = await api('/api/pane/' + paneId + (state.showScrollback ? '?scrollback=1' : ''));
      if (state.activePane !== paneId) return;
      renderPaneSnapshot(snap);
    } catch (err) {
      if (err.message !== 'unauthorized') showToast(err.message);
    }
  }

  function renderPaneSnapshot(snap) {
    state.paneSnapshot = snap;
    if (state.showScrollback && snap.history) {
      els.termHistory.textContent = snap.history;
    } else {
      els.termHistory.textContent = '';
    }
    const frag = document.createDocumentFragment();
    const lines = snap.lines || [];
    for (const line of lines) {
      const div = document.createElement('div');
      div.className = 'term-line';
      if (!line.spans || !line.spans.length) {
        div.textContent = ' ';
      } else {
        for (const sp of line.spans) {
          const span = document.createElement('span');
          span.textContent = sp.t;
          if (sp.fg) span.style.color = sp.fg;
          if (sp.bg) span.style.backgroundColor = sp.bg;
          if (sp.b) span.style.fontWeight = '700';
          if (sp.i) span.style.fontStyle = 'italic';
          if (sp.u) span.style.textDecoration = 'underline';
          if (sp.f) span.style.opacity = '0.6';
          div.appendChild(span);
        }
      }
      frag.appendChild(div);
    }
    els.termScreen.innerHTML = '';
    els.termScreen.appendChild(frag);
    if (state.followBottom) {
      els.termScroll.scrollTop = els.termScroll.scrollHeight;
      els.btnJump.classList.add('hidden');
    }
  }

  function sendWs(obj) {
    if (state.ws && state.ws.readyState === WebSocket.OPEN) {
      state.ws.send(JSON.stringify(obj));
    }
  }

  function connectWs() {
    if (state.ws && (state.ws.readyState === WebSocket.OPEN || state.ws.readyState === WebSocket.CONNECTING)) {
      return;
    }
    const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
    const ws = new WebSocket(proto + '//' + location.host + '/ws');
    state.ws = ws;
    ws.onopen = () => {
      state.wsDelay = 800;
      els.connDot.className = 'conn-dot online';
      if (state.activePane) sendWs({ type: 'watch', pane: state.activePane });
    };
    ws.onclose = () => {
      els.connDot.className = 'conn-dot offline';
      if (!els.app.classList.contains('hidden')) {
        setTimeout(connectWs, state.wsDelay);
        state.wsDelay = Math.min(state.wsDelay * 1.8, 8000);
      }
    };
    ws.onmessage = (ev) => {
      let msg = null;
      try { msg = JSON.parse(ev.data); } catch (_) { return; }
      if (msg.type === 'pane_screen' && msg.pane === state.activePane) {
        renderPaneSnapshot(msg);
      } else if (msg.type === 'state_changed') {
        refreshState().catch(() => {});
      }
    };
  }

  // Push subscription management (Phase 2 backend endpoints)
  async function initPush() {
    if (!('serviceWorker' in navigator)) {
      els.btnPush.classList.add('hidden');
      return;
    }
    try {
      const reg = await navigator.serviceWorker.register('/sw.js');
      state.pushSupported = 'PushManager' in window && 'Notification' in window;
      if (!state.pushSupported) return;
      const sub = await reg.pushManager.getSubscription();
      state.pushSubscribed = Boolean(sub);
      els.btnPush.classList.toggle('active', state.pushSubscribed);
    } catch (_) {}
    navigator.serviceWorker.addEventListener('message', (ev) => {
      if (ev.data && ev.data.type === 'open_pane' && ev.data.pane) {
        openPane(ev.data.pane);
      }
    });
  }

  function urlBase64ToUint8Array(base64String) {
    const padding = '='.repeat((4 - (base64String.length % 4)) % 4);
    const b64 = (base64String + padding).replace(/-/g, '+').replace(/_/g, '/');
    const raw = atob(b64);
    const out = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
    return out;
  }

  async function togglePush() {
    if (!('serviceWorker' in navigator) || !('PushManager' in window)) {
      showToast('On iOS, Add to Home Screen first to enable Push alerts.');
      return;
    }
    try {
      const reg = await navigator.serviceWorker.ready;
      const existing = await reg.pushManager.getSubscription();
      if (existing) {
        await api('/api/push/unsubscribe', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ endpoint: existing.endpoint }),
        }).catch(() => {});
        await existing.unsubscribe();
        state.pushSubscribed = false;
        els.btnPush.classList.remove('active');
        showToast('Push alerts off');
        return;
      }
      const keyRes = await api('/api/push/vapid-key');
      if (!keyRes || !keyRes.publicKey) {
        showToast('Push notifications are not available yet.');
        return;
      }
      const perm = await Notification.requestPermission();
      if (perm !== 'granted') {
        showToast('Notification permission denied');
        return;
      }
      const sub = await reg.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(keyRes.publicKey),
      });
      await api('/api/push/subscribe', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(sub.toJSON()),
      });
      state.pushSubscribed = true;
      els.btnPush.classList.add('active');
      showToast('Push alerts enabled');
    } catch (err) {
      showToast(err.message || 'Push setup failed');
    }
  }

  function esc(s) {
    return String(s || '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  // Event wiring
  els.pairForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    els.pairError.classList.add('hidden');
    const token = els.pairInput.value.trim();
    if (!token) return;
    try {
      await fetch('/api/pair', {
        method: 'POST',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ token }),
      }).then(async (r) => {
        if (!r.ok) throw new Error('Invalid pairing token');
      });
      els.pairInput.value = '';
      showApp();
      await bootAuthenticated();
    } catch (err) {
      els.pairError.textContent = err.message;
      els.pairError.classList.remove('hidden');
    }
  });

  els.btnBack.addEventListener('click', closePaneView);
  els.btnPush.addEventListener('click', togglePush);
  els.btnPaneMode.addEventListener('click', () => {
    state.showScrollback = !state.showScrollback;
    renderPaneHeader();
    if (state.activePane) fetchPane(state.activePane);
  });

  els.tabbar.addEventListener('click', (e) => {
    const btn = e.target.closest('.tabbar-btn');
    if (!btn) return;
    state.tab = btn.dataset.tab;
    for (const b of els.tabbar.querySelectorAll('.tabbar-btn')) {
      b.classList.toggle('active', b === btn);
    }
    renderCurrent();
  });

  els.termScroll.addEventListener('scroll', () => {
    const gap = els.termScroll.scrollHeight - els.termScroll.scrollTop - els.termScroll.clientHeight;
    state.followBottom = gap < 36;
    els.btnJump.classList.toggle('hidden', state.followBottom);
  });

  els.btnJump.addEventListener('click', () => {
    state.followBottom = true;
    els.termScroll.scrollTop = els.termScroll.scrollHeight;
    els.btnJump.classList.add('hidden');
  });

  els.quickKeys.addEventListener('click', async (e) => {
    const btn = e.target.closest('.qkey');
    if (!btn || !state.activePane) return;
    try {
      if (btn.dataset.key) {
        await api('/api/pane/' + state.activePane + '/keys', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ keys: btn.dataset.key }),
        });
      } else if (btn.dataset.text) {
        await api('/api/pane/' + state.activePane + '/send', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ text: btn.dataset.text, enter: btn.dataset.enter === '1' }),
        });
      }
      setTimeout(() => { if (state.activePane) fetchPane(state.activePane); }, 120);
    } catch (err) {
      showToast(err.message);
    }
  });

  els.composerInput.addEventListener('input', () => {
    els.composerInput.style.height = 'auto';
    els.composerInput.style.height = Math.min(els.composerInput.scrollHeight, 128) + 'px';
  });

  els.composerInput.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
      e.preventDefault();
      els.composer.requestSubmit();
    }
  });

  els.composer.addEventListener('submit', async (e) => {
    e.preventDefault();
    if (!state.activePane) return;
    const text = els.composerInput.value;
    els.composerInput.value = '';
    els.composerInput.style.height = 'auto';
    try {
      await api('/api/pane/' + state.activePane + '/send', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ text, enter: true }),
      });
      state.followBottom = true;
      setTimeout(() => { if (state.activePane) fetchPane(state.activePane); }, 120);
    } catch (err) {
      showToast(err.message);
    }
  });

  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && !els.app.classList.contains('hidden')) {
      connectWs();
      refreshState().catch(() => {});
      if (state.activePane) fetchPane(state.activePane);
    }
  });

  function checkHash() {
    const m = /^#pane=(\d+)$/.exec(location.hash);
    if (m) openPane(Number(m[1]));
  }

  window.addEventListener('hashchange', checkHash);

  async function bootAuthenticated() {
    await refreshState();
    connectWs();
    initPush();
    checkHash();
  }

  (async function start() {
    try {
      await api('/api/state');
      showApp();
      await bootAuthenticated();
    } catch (_) {
      showPairScreen();
    }
  })();
})();
