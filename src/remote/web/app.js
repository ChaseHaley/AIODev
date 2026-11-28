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
    railSub: $('rail-sub'),
    connDot: $('conn-dot'),
    paneConnDot: $('pane-conn-dot'),
    btnPush: $('btn-push'),
    btnPushPane: $('btn-push-pane'),
    railTabs: $('rail-tabs'),
    badgeNeeds: $('badge-needs'),
    badgeNeedsMobile: $('badge-needs-mobile'),
    badgePanes: $('badge-panes'),
    viewActivity: $('view-activity'),
    viewWorkspaces: $('view-workspaces'),
    stageEmpty: $('stage-empty'),
    paneCard: $('pane-card'),
    btnBack: $('btn-back'),
    paneShellBadge: $('pane-shell-badge'),
    paneTitle: $('pane-title'),
    paneSub: $('pane-sub'),
    btnPaneMode: $('btn-pane-mode'),
    termScroll: $('term-scroll'),
    termHistory: $('term-history'),
    termScreen: $('term-screen'),
    btnJump: $('btn-jump-bottom'),
    quickKeys: $('quick-keys'),
    composer: $('composer'),
    composerInput: $('composer-input'),
    tabbar: $('tabbar'),
    toast: $('toast'),
  };

  let toastTimer = 0;
  function showToast(msg) {
    els.toast.textContent = msg;
    els.toast.classList.remove('hidden');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => els.toast.classList.add('hidden'), 2400);
  }

  function isDesktop() {
    return window.matchMedia('(min-width: 860px)').matches;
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
    const root = document.documentElement;
    root.dataset.light = theme.light ? 'true' : 'false';
    const r = root.style;
    const map = {
      window: '--window', chrome: '--chrome', pane: '--pane', surface: '--surface',
      hover: '--hover', pressed: '--pressed', border: '--border',
      paneBorder: '--pane-border', paneFocus: '--pane-focus',
      fg: '--fg', muted: '--muted', faint: '--faint',
      accent: '--accent', accentText: '--accent-text', accentSoft: '--accent-soft',
      tabActive: '--tab-active', tabActiveText: '--tab-active-text', tabIndicator: '--tab-indicator',
      success: '--success', warning: '--warning', error: '--error', info: '--info',
      termBg: '--term-bg', termFg: '--term-fg',
    };
    for (const [k, cssVar] of Object.entries(map)) {
      if (theme[k]) r.setProperty(cssVar, theme[k]);
    }
    if (theme.chrome) {
      const meta = $('meta-theme-color');
      if (meta) meta.setAttribute('content', theme.chrome);
    }
  }

  function shellBadgeText(proc, title) {
    const s = ((proc || '') + ' ' + (title || '')).toLowerCase();
    if (s.includes('pwsh') || s.includes('powershell')) return '>_';
    if (s.includes('cmd')) return 'C:';
    if (s.includes('wsl') || s.includes('bash') || s.includes('zsh') || s.includes('fish') || s.includes('sh')) return '$';
    if (s.includes('claude')) return 'C';
    if (s.includes('codex')) return 'X';
    if (s.includes('agy')) return 'A';
    return '>_';
  }

  function statusSvg(st) {
    switch (st) {
      case 'blocked':
        return '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><line x1="8" y1="5" x2="8" y2="8.5"/><circle cx="8" cy="11.2" r="0.6" fill="currentColor"/></svg>';
      case 'error':
        return '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><line x1="5.8" y1="5.8" x2="10.2" y2="10.2"/><line x1="10.2" y1="5.8" x2="5.8" y2="10.2"/></svg>';
      case 'done':
        return '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><polyline points="5.5 8.2 7.2 10 10.7 6.2"/></svg>';
      case 'working':
        return '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><circle cx="4.5" cy="4.5" r="1.2" fill="currentColor"/><circle cx="11.5" cy="5.5" r="1.2" fill="currentColor"/><circle cx="10.5" cy="11.5" r="1.2" fill="currentColor"/><circle cx="5" cy="11" r="1.2" fill="currentColor"/><path d="M5.5 4.8L10.3 5.4M11.3 6.7L10.7 10.3M9.3 11.4L6.2 11.1"/></svg>';
      default:
        return '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.4"><circle cx="8" cy="8" r="4"/></svg>';
    }
  }

  function setConnClass(cls) {
    els.connDot.className = 'conn-dot ' + cls;
    els.paneConnDot.className = 'conn-dot mobile-only ' + cls;
  }

  function setPushActive(active) {
    els.btnPush.classList.toggle('active', active);
    els.btnPushPane.classList.toggle('active', active);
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
    // On desktop, automatically open the focused/first pane if none is selected yet.
    const panes = data.panes || [];
    if (isDesktop() && !state.activePane && panes.length) {
      const pref = panes.find((p) => p.focused) || panes[0];
      if (pref) openPane(pref.id, { skipHash: true });
    } else if (state.activePane && !panes.some((p) => p.id === state.activePane)) {
      state.activePane = 0;
      els.app.classList.remove('pane-open');
    }
    updateBadges();
    renderAll();
  }

  function updateBadges() {
    const needs = state.activity.filter((a) => a.section === 'needs_you' && !a.quiet).length;
    const panes = (state.data && state.data.panes) ? state.data.panes.length : 0;
    for (const el of [els.badgeNeeds, els.badgeNeedsMobile]) {
      if (needs > 0) {
        el.textContent = String(needs);
        el.classList.remove('hidden');
      } else {
        el.classList.add('hidden');
      }
    }
    if (panes > 0) {
      els.badgePanes.textContent = String(panes);
      els.badgePanes.classList.remove('hidden');
    } else {
      els.badgePanes.classList.add('hidden');
    }
    if (state.activity.length) {
      els.railSub.textContent = needs > 0
        ? (needs + ' needing attention')
        : (state.activity.length + ' reporting · ' + panes + (panes === 1 ? ' pane' : ' panes'));
    } else {
      els.railSub.textContent = panes + (panes === 1 ? ' open pane' : ' open panes');
    }
  }

  function setActiveTab(tab) {
    state.tab = tab;
    for (const b of els.railTabs.querySelectorAll('.seg-tab')) {
      b.classList.toggle('active', b.dataset.tab === tab);
    }
    for (const b of els.tabbar.querySelectorAll('.tabbar-btn')) {
      b.classList.toggle('active', b.dataset.tab === tab);
    }
    renderRail();
  }

  function renderAll() {
    renderRail();
    renderStage();
  }

  function renderRail() {
    if (state.tab === 'activity') {
      els.viewActivity.classList.remove('hidden');
      els.viewWorkspaces.classList.add('hidden');
      renderActivity();
    } else {
      els.viewActivity.classList.add('hidden');
      els.viewWorkspaces.classList.remove('hidden');
      renderWorkspaces();
    }
  }

  function renderStage() {
    if (!state.activePane) {
      els.app.classList.remove('pane-open');
      els.paneCard.classList.add('hidden');
      els.stageEmpty.classList.remove('hidden');
      return;
    }
    els.app.classList.add('pane-open');
    els.stageEmpty.classList.add('hidden');
    els.paneCard.classList.remove('hidden');
    renderPaneHeader();
  }

  function renderActivity() {
    const root = els.viewActivity;
    root.innerHTML = '';
    if (!state.activity.length) {
      const panes = (state.data && state.data.panes) || [];
      const countText = panes.length === 1 ? 'your open pane' : ('any of your ' + panes.length + ' panes');
      root.innerHTML = `<div class="empty-state"><h2>Nothing is reporting status</h2><p>${
        panes.length
          ? 'Agents appear here when they report work. Browse Workspaces to open ' + countText + '.'
          : 'No open panes.'
      }</p>${panes.length ? '<button class="chip-btn" id="btn-go-workspaces">Browse workspaces</button>' : ''}</div>`;
      const goBtn = $('btn-go-workspaces');
      if (goBtn) goBtn.addEventListener('click', () => setActiveTab('workspaces'));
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
      hdr.innerHTML = `<span>${g.label}</span><span class="section-count">${items.length}</span>`;
      root.appendChild(hdr);
      const list = document.createElement('div');
      list.className = 'row-list';
      for (const item of items) {
        const row = document.createElement('button');
        row.className = 'row-item'
          + (item.pane === state.activePane ? ' selected' : '')
          + (g.urgent ? ' urgent' : '')
          + (item.quiet ? ' quiet' : '');
        row.innerHTML = `
          <span class="status-icon ${esc(item.state)}">${statusSvg(item.state)}</span>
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
        row.addEventListener('click', () => openPane(item.pane));
        list.appendChild(row);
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
    const toolbar = document.createElement('div');
    toolbar.className = 'ws-toolbar';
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
    toolbar.appendChild(pills);

    const newTabBtn = document.createElement('button');
    newTabBtn.className = 'chip-btn';
    newTabBtn.title = 'New tab';
    newTabBtn.textContent = '+ Tab';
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
    toolbar.appendChild(newTabBtn);
    root.appendChild(toolbar);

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
      hdr.innerHTML = `<span>${esc(tabName)}</span><span class="section-count">${tabPanes.length}</span>`;
      root.appendChild(hdr);
      const list = document.createElement('div');
      list.className = 'row-list';
      for (const p of tabPanes) {
        const act = state.activity.find((a) => a.pane === p.id);
        const row = document.createElement('button');
        row.className = 'row-item' + (p.id === state.activePane ? ' selected' : '');
        const title = p.name || p.title || p.process || ('Pane ' + p.id);
        row.innerHTML = `
          <span class="shell-badge">${esc(shellBadgeText(p.process, title))}</span>
          <div class="row-main">
            <div class="row-top">
              <span class="row-name">${esc(title)}</span>
              <span class="row-age">#${p.id}</span>
            </div>
            <div class="row-meta">${esc([p.process, p.directory].filter(Boolean).join(' · '))}</div>
          </div>
          ${act ? `<span class="status-icon ${esc(act.state)}">${statusSvg(act.state)}</span>` : ''}
        `;
        row.addEventListener('click', () => openPane(p.id));
        list.appendChild(row);
      }
      root.appendChild(list);
    }
  }

  function renderPaneHeader() {
    const panes = (state.data && state.data.panes) || [];
    const p = panes.find((x) => x.id === state.activePane);
    const title = p ? (p.name || p.title || p.process || ('Pane ' + p.id)) : ('Pane ' + state.activePane);
    els.paneShellBadge.textContent = shellBadgeText(p && p.process, title);
    els.paneTitle.textContent = title;
    els.paneSub.textContent = p ? [p.workspace_name, p.directory].filter(Boolean).join(' · ') : '';
    els.btnPaneMode.textContent = state.showScrollback ? 'Scrollback' : 'Live only';
    els.btnPaneMode.classList.toggle('active', state.showScrollback);
  }

  async function openPane(paneId, opts = {}) {
    state.activePane = Number(paneId);
    state.followBottom = true;
    state.paneSnapshot = null;
    els.termHistory.textContent = '';
    els.termScreen.innerHTML = '';
    if (!opts.skipHash && location.hash !== '#pane=' + state.activePane) {
      history.replaceState(null, '', '#pane=' + state.activePane);
    }
    renderAll();
    sendWs({ type: 'watch', pane: state.activePane });
    await fetchPane(state.activePane);
    api('/api/pane/' + state.activePane + '/read', { method: 'POST' }).catch(() => {});
  }

  function closePaneView() {
    state.activePane = 0;
    sendWs({ type: 'unwatch' });
    if (location.hash) history.replaceState(null, '', '/');
    renderAll();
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
      setConnClass('online');
      if (state.activePane) sendWs({ type: 'watch', pane: state.activePane });
    };
    ws.onclose = () => {
      setConnClass('offline');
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

  async function initPush() {
    if (!('serviceWorker' in navigator)) {
      els.btnPush.classList.add('hidden');
      els.btnPushPane.classList.add('hidden');
      return;
    }
    try {
      const reg = await navigator.serviceWorker.register('/sw.js');
      state.pushSupported = 'PushManager' in window && 'Notification' in window;
      if (!state.pushSupported) return;
      const sub = await reg.pushManager.getSubscription();
      state.pushSubscribed = Boolean(sub);
      setPushActive(state.pushSubscribed);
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
      showToast('On iOS, Add to Home Screen first to enable push alerts.');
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
        setPushActive(false);
        showToast('Push alerts off');
        return;
      }
      const keyRes = await api('/api/push/vapid-key');
      if (!keyRes || !keyRes.publicKey) {
        showToast('Push notifications are unavailable.');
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
      setPushActive(true);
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
  els.btnPushPane.addEventListener('click', togglePush);
  els.btnPaneMode.addEventListener('click', () => {
    state.showScrollback = !state.showScrollback;
    renderPaneHeader();
    if (state.activePane) fetchPane(state.activePane);
  });

  els.railTabs.addEventListener('click', (e) => {
    const btn = e.target.closest('.seg-tab');
    if (btn) setActiveTab(btn.dataset.tab);
  });

  els.tabbar.addEventListener('click', (e) => {
    const btn = e.target.closest('.tabbar-btn');
    if (btn) setActiveTab(btn.dataset.tab);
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
    const next = Math.min(els.composerInput.scrollHeight, 128);
    els.composerInput.style.height = next + 'px';
    els.composerInput.style.overflowY = els.composerInput.scrollHeight > 128 ? 'auto' : 'hidden';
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
