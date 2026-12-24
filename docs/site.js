/* Percolation Labs Documentation Interactivity — UFD */
(function () {
  'use strict';

  var THEME_KEY = 'percolation-labs-theme';
  var root = document.documentElement;

  /* 1. Theme Persistence & Toggle */
  function getSavedTheme() {
    try {
      var stored = localStorage.getItem(THEME_KEY);
      if (stored === 'dark' || stored === 'light') return stored;
    } catch (_) {}
    return 'light';
  }

  function applyTheme(theme) {
    if (theme === 'dark') root.setAttribute('data-theme', 'dark');
    else root.removeAttribute('data-theme');
    var btn = document.getElementById('theme-toggle');
    if (btn) {
      var isDark = theme === 'dark';
      btn.setAttribute('aria-pressed', String(isDark));
      btn.setAttribute('aria-label', isDark ? 'Switch to light theme' : 'Switch to dark theme');
      btn.setAttribute('title', isDark ? 'Switch to light theme' : 'Switch to dark theme');
    }
  }

  applyTheme(getSavedTheme());
  var themeBtn = document.getElementById('theme-toggle');
  if (themeBtn) {
    themeBtn.addEventListener('click', function () {
      var next = root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
      applyTheme(next);
      try { localStorage.setItem(THEME_KEY, next); } catch (_) {}
    });
  }

  /* 2. Mobile Sidebar Collapse */
  var menuBtn = document.getElementById('mobile-menu-btn');
  var sidebar = document.getElementById('sidebar-toc');
  function setMenuOpen(open) {
    if (!sidebar || !menuBtn) return;
    sidebar.classList.toggle('is-open', open);
    menuBtn.setAttribute('aria-expanded', String(open));
  }
  if (menuBtn && sidebar) {
    menuBtn.addEventListener('click', function () {
      setMenuOpen(!sidebar.classList.contains('is-open'));
    });
    sidebar.addEventListener('click', function (e) {
      if (e.target && e.target.closest('a')) setMenuOpen(false);
    });
    document.addEventListener('keydown', function (e) {
      if (e.key === 'Escape' && sidebar.classList.contains('is-open')) {
        setMenuOpen(false);
        menuBtn.focus();
      }
    });
  }

  /* 3. Scroll-Spy for Right-Hand On This Page TOC */
  var tocLinks = Array.prototype.slice.call(document.querySelectorAll('.toc-link[href^="#"]'));
  if (tocLinks.length > 0) {
    var sections = tocLinks
      .map(function (link) { return document.getElementById(link.getAttribute('href').slice(1)); })
      .filter(Boolean);

    function setActiveToc(id) {
      if (!id) return;
      tocLinks.forEach(function (link) {
        var match = link.getAttribute('href') === '#' + id;
        link.classList.toggle('is-active', match);
        if (match) link.setAttribute('aria-current', 'location');
        else link.removeAttribute('aria-current');
      });
    }

    if (sections[0]) setActiveToc(sections[0].id);

    if ('IntersectionObserver' in window && sections.length > 0) {
      var visible = new Map();
      var observer = new IntersectionObserver(
        function (entries) {
          entries.forEach(function (entry) { visible.set(entry.target.id, entry.isIntersecting); });
          for (var i = 0; i < sections.length; i++) {
            if (visible.get(sections[i].id)) {
              setActiveToc(sections[i].id);
              return;
            }
          }
        },
        { rootMargin: '-84px 0px -58% 0px', threshold: [0, 0.15, 0.5] }
      );
      sections.forEach(function (sec) { observer.observe(sec); });
    }
  }

  /* 4. Accessible Interactive Tab Panels */
  document.querySelectorAll('[data-tabs]').forEach(function (group) {
    var tabs = Array.prototype.slice.call(group.querySelectorAll('[role="tab"]'));
    var panels = Array.prototype.slice.call(group.querySelectorAll('[role="tabpanel"]'));

    function activateTab(tab, focusTab) {
      var targetId = tab.getAttribute('aria-controls');
      tabs.forEach(function (t) {
        var selected = t === tab;
        t.setAttribute('aria-selected', String(selected));
        t.setAttribute('tabindex', selected ? '0' : '-1');
      });
      panels.forEach(function (p) { p.hidden = p.id !== targetId; });
      if (focusTab) tab.focus();
    }

    tabs.forEach(function (tab, index) {
      tab.addEventListener('click', function () { activateTab(tab, false); });
      tab.addEventListener('keydown', function (e) {
        var nextIndex = null;
        if (e.key === 'ArrowRight') nextIndex = (index + 1) % tabs.length;
        else if (e.key === 'ArrowLeft') nextIndex = (index - 1 + tabs.length) % tabs.length;
        else if (e.key === 'Home') nextIndex = 0;
        else if (e.key === 'End') nextIndex = tabs.length - 1;
        if (nextIndex !== null) {
          e.preventDefault();
          activateTab(tabs[nextIndex], true);
        }
      });
    });
  });

  /* 5. Copy-to-Clipboard */
  var copyIconSvg =
    '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true">' +
    '<rect x="5" y="5" width="8.5" height="8.5" rx="1.5"></rect>' +
    '<path d="M11 5V3.5A1.5 1.5 0 0 0 9.5 2h-6A1.5 1.5 0 0 0 2 3.5v6A1.5 1.5 0 0 0 3.5 11H5"></path>' +
    '</svg>';
  var checkIconSvg =
    '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true">' +
    '<path d="M3.2 8.4 6.4 11.6 12.8 4.8" stroke-linecap="round" stroke-linejoin="round"></path>' +
    '</svg>';

  function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      return navigator.clipboard.writeText(text).catch(function () {});
    }
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand('copy'); } finally { document.body.removeChild(ta); }
    return Promise.resolve();
  }

  function wireCopyButton(btn, getText) {
    btn.innerHTML = copyIconSvg + '<span>Copy</span>';
    btn.addEventListener('click', function () {
      var text = getText().trim();
      if (!text) return;
      copyText(text).then(function () {
        btn.classList.add('is-copied');
        btn.innerHTML = checkIconSvg + '<span>Copied</span>';
        window.clearTimeout(btn._copyTimer);
        btn._copyTimer = window.setTimeout(function () {
          btn.classList.remove('is-copied');
          btn.innerHTML = copyIconSvg + '<span>Copy</span>';
        }, 1800);
      });
    });
  }

  document.querySelectorAll('[data-copy-target]').forEach(function (btn) {
    var targetId = btn.getAttribute('data-copy-target');
    wireCopyButton(btn, function () {
      var el = document.getElementById(targetId);
      return el ? el.textContent : '';
    });
  });

  document.querySelectorAll('.code-block').forEach(function (block) {
    var pre = block.querySelector('pre');
    if (!pre) return;
    var header = block.querySelector('.code-header');
    if (!header || header.querySelector('.copy-btn')) return;
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'copy-btn';
    btn.setAttribute('aria-label', 'Copy code to clipboard');
    header.appendChild(btn);
    wireCopyButton(btn, function () { return pre.textContent || ''; });
  });

  /* 6. BotBoard Artifact Viewer (UFD 14-Library Layered DAG schematic.json + board.html) */
  var bbCanvas = document.getElementById('bb-schematic-canvas');
  var bbInspector = document.getElementById('bb-inspector');
  var bbSourceBadge = document.getElementById('bb-schematic-source');
  var bbStatsBadge = document.getElementById('bb-schematic-stats');
  var bbResetBtn = document.getElementById('bb-reset-selection');
  var bbSnapshotSlot = document.getElementById('bb-snapshot-slot');

  function escapeHtml(str) {
    return String(str)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function svgEl(tag, attrs, text) {
    var el = document.createElementNS('http://www.w3.org/2000/svg', tag);
    if (attrs) {
      Object.keys(attrs).forEach(function (k) { el.setAttribute(k, String(attrs[k])); });
    }
    if (text !== undefined) el.textContent = text;
    return el;
  }

  function renderUfdSchematic(data) {
    if (!bbCanvas || !data || !Array.isArray(data.libraries)) return;
    var libs = data.libraries;
    var layers = data.layers || [];
    var edges = data.edges || [];
    var byName = {};
    var outMap = {};
    var inMap = {};
    libs.forEach(function (l) { byName[l.name] = l; outMap[l.name] = []; inMap[l.name] = []; });
    edges.forEach(function (e) {
      if (outMap[e.from]) outMap[e.from].push(e.to);
      if (inMap[e.to]) inMap[e.to].push(e.from);
    });

    if (bbSourceBadge) bbSourceBadge.textContent = 'docs/botboard/schematic.json';
    if (bbStatsBadge) bbStatsBadge.textContent = libs.length + ' libraries · ' + edges.length + ' internal edges · surfaces.json verified';

    var width = 840;
    var layerH = 88;
    var layerGap = 14;
    var topPad = 14;
    var height = topPad * 2 + layers.length * layerH + Math.max(0, layers.length - 1) * layerGap;

    var svg = svgEl('svg', { class: 'bb-svg', viewBox: '0 0 ' + width + ' ' + height, role: 'img', 'aria-label': data.title || 'UFD Surface Schematic' });
    var defs = svgEl('defs');
    var mk = svgEl('marker', { id: 'bb-arrow', viewBox: '0 0 10 10', refX: '8.5', refY: '5', markerWidth: '6', markerHeight: '6', orient: 'auto-start-reverse' });
    mk.appendChild(svgEl('path', { d: 'M 0 1 L 10 5 L 0 9 z', fill: 'var(--muted)' }));
    var mkA = svgEl('marker', { id: 'bb-arrow-active', viewBox: '0 0 10 10', refX: '8.5', refY: '5', markerWidth: '6', markerHeight: '6', orient: 'auto-start-reverse' });
    mkA.appendChild(svgEl('path', { d: 'M 0 1 L 10 5 L 0 9 z', fill: 'var(--accent)' }));
    defs.appendChild(mk);
    defs.appendChild(mkA);
    svg.appendChild(defs);

    var bandLayer = svgEl('g');
    var edgeLayer = svgEl('g');
    var nodeLayer = svgEl('g');
    svg.appendChild(bandLayer);
    svg.appendChild(edgeLayer);
    svg.appendChild(nodeLayer);

    var coords = {};
    layers.forEach(function (layer, li) {
      var y = topPad + li * (layerH + layerGap);
      bandLayer.appendChild(svgEl('rect', { x: 14, y: y, width: width - 28, height: layerH, rx: 10, fill: 'var(--surface-2)', stroke: 'var(--border)', 'stroke-width': 1 }));
      bandLayer.appendChild(svgEl('text', { x: 26, y: y + 18, fill: 'var(--muted)', 'font-size': '10.5', 'font-weight': '650', class: 'svg-mono' }, 'L' + layer.id + ' · ' + layer.label));

      var rowLibs = libs.filter(function (l) { return l.layer === layer.id; });
      var gap = 12;
      var avail = width - 52;
      var boxW = Math.min(168, Math.floor((avail - gap * Math.max(0, rowLibs.length - 1)) / Math.max(1, rowLibs.length)));
      var totalW = rowLibs.length * boxW + Math.max(0, rowLibs.length - 1) * gap;
      var startX = Math.floor((width - totalW) / 2);

      rowLibs.forEach(function (lib, idx) {
        var bx = startX + idx * (boxW + gap);
        var by = y + 28;
        var bh = 48;
        coords[lib.name] = { x: bx, y: by, w: boxW, h: bh };
      });
    });

    var edgeItems = [];
    edges.forEach(function (e) {
      var s = coords[e.from];
      var d = coords[e.to];
      if (!s || !d) return;
      var x1 = s.x + s.w / 2;
      var y1 = s.y + s.h;
      var x2 = d.x + d.w / 2;
      var y2 = d.y;
      var midY = (y1 + y2) / 2;
      var pathStr = 'M ' + x1 + ' ' + y1 + ' C ' + x1 + ' ' + midY + ', ' + x2 + ' ' + midY + ', ' + x2 + ' ' + y2;
      var g = svgEl('g', { class: 'bb-edge' });
      var p = svgEl('path', { d: pathStr, fill: 'none', stroke: 'var(--border)', 'stroke-width': '1.2', 'marker-end': 'url(#bb-arrow)' });
      g.appendChild(p);
      edgeLayer.appendChild(g);
      edgeItems.push({ edge: e, el: g, path: p });
    });

    var nodeItems = [];
    var selectedName = null;

    function selectLib(name) {
      selectedName = name;
      if (bbResetBtn) bbResetBtn.hidden = !name;
      var connected = {};
      if (name) connected[name] = true;
      edgeItems.forEach(function (it) {
        var rel = !name || it.edge.from === name || it.edge.to === name;
        if (name && rel) { connected[it.edge.from] = true; connected[it.edge.to] = true; }
        it.el.classList.toggle('is-dimmed', Boolean(name && !rel));
        it.el.classList.toggle('is-highlighted', Boolean(name && rel));
        it.path.setAttribute('marker-end', name && rel ? 'url(#bb-arrow-active)' : 'url(#bb-arrow)');
      });
      nodeItems.forEach(function (it) {
        it.el.classList.toggle('is-selected', it.lib.name === name);
        it.el.classList.toggle('is-dimmed', Boolean(name && !connected[it.lib.name]));
      });
      if (!bbInspector) return;
      if (!name || !byName[name]) {
        bbInspector.innerHTML =
          '<div class="bb-inspector-head"><h3 class="bb-inspector-title">Select a library above to inspect its surface boundary</h3><span class="bb-pill">surfaces.json verified</span></div>' +
          '<p class="bb-inspector-desc" style="margin-bottom:0;">Click any library box in the 5-layer DAG to highlight its outgoing <code>requires</code>, incoming dependents, public <code>.mli</code> interfaces, and private modules.</p>';
        return;
      }
      var lib = byName[name];
      var outList = (outMap[name] || []).map(function (n) { return '<li><code>' + escapeHtml(n) + '</code></li>'; }).join('') || '<li>None</li>';
      var inList = (inMap[name] || []).map(function (n) { return '<li><code>' + escapeHtml(n) + '</code></li>'; }).join('') || '<li>None</li>';
      var mliList = (lib.interfaces || []).map(function (f) { return '<li><code>' + escapeHtml(f) + '</code></li>'; }).join('') || '<li>None</li>';
      var privList = (lib.private || []).map(function (f) { return '<li><code>' + escapeHtml(f) + '</code></li>'; }).join('') || '<li>None</li>';
      bbInspector.innerHTML =
        '<div class="bb-inspector-head"><h3 class="bb-inspector-title">' + escapeHtml(lib.name) + '</h3><span class="bb-pill is-accent">' + escapeHtml(lib.path || '') + '</span></div>' +
        '<p class="bb-inspector-desc">' + escapeHtml(lib.contract || '') + '</p>' +
        '<div class="bb-inspector-grid">' +
          '<div class="bb-inspector-box"><p class="bb-inspector-label">Outgoing Internal Requires</p><ul class="bb-inspector-list">' + outList + '</ul></div>' +
          '<div class="bb-inspector-box"><p class="bb-inspector-label">Incoming Dependents</p><ul class="bb-inspector-list">' + inList + '</ul></div>' +
          '<div class="bb-inspector-box"><p class="bb-inspector-label">Public .mli Interfaces</p><ul class="bb-inspector-list">' + mliList + '</ul></div>' +
          '<div class="bb-inspector-box"><p class="bb-inspector-label">Private Modules</p><ul class="bb-inspector-list">' + privList + '</ul></div>' +
        '</div>';
    }

    libs.forEach(function (lib) {
      var c = coords[lib.name];
      if (!c) return;
      var g = svgEl('g', { class: 'bb-node', tabindex: '0', role: 'button', 'aria-label': lib.name });
      g.appendChild(svgEl('rect', {
        class: 'bb-node-box',
        x: c.x, y: c.y, width: c.w, height: c.h, rx: 8,
        fill: lib.layer <= 1 ? 'var(--accent-soft)' : 'var(--surface)',
        stroke: lib.layer <= 1 ? 'var(--accent)' : 'var(--border)',
        'stroke-width': 1.4
      }));
      g.appendChild(svgEl('text', { x: c.x + c.w / 2, y: c.y + 22, 'text-anchor': 'middle', fill: 'var(--ink)', 'font-size': '12.5', 'font-weight': '700', class: 'svg-mono' }, lib.name));
      g.appendChild(svgEl('text', { x: c.x + c.w / 2, y: c.y + 38, 'text-anchor': 'middle', fill: 'var(--muted)', 'font-size': '10', class: 'svg-mono' }, (lib.interfaces || []).length + ' .mli · ' + (lib.private_count || 0) + ' priv'));
      g.addEventListener('click', function () { selectLib(selectedName === lib.name ? null : lib.name); });
      g.addEventListener('keydown', function (e) {
        if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); selectLib(selectedName === lib.name ? null : lib.name); }
      });
      nodeLayer.appendChild(g);
      nodeItems.push({ lib: lib, el: g });
    });

    if (bbResetBtn) bbResetBtn.addEventListener('click', function () { selectLib(null); });
    bbCanvas.innerHTML = '';
    bbCanvas.appendChild(svg);
  }

  if (bbCanvas && typeof fetch === 'function') {
    fetch('botboard/schematic.svg', { cache: 'no-cache' })
      .then(function (r) { if (!r.ok) throw new Error(); return r.text(); })
      .then(function (txt) {
        if (txt.indexOf('<svg') === -1) throw new Error();
        bbCanvas.innerHTML = txt;
        if (bbSourceBadge) bbSourceBadge.textContent = 'docs/botboard/schematic.svg';
      })
      .catch(function () {
        fetch('botboard/schematic.json', { cache: 'no-cache' })
          .then(function (r) { if (!r.ok) throw new Error(); return r.json(); })
          .then(renderUfdSchematic)
          .catch(function () {
            bbCanvas.innerHTML = '<p class="tab-panel-desc" style="margin:0;">Open over HTTP or GitHub Pages to load <code>docs/botboard/schematic.json</code>.</p>';
          });
      });
  }

  if (bbSnapshotSlot && typeof fetch === 'function') {
    fetch('botboard/board.html', { cache: 'no-cache' })
      .then(function (r) { if (!r.ok) throw new Error(); return r.text(); })
      .then(function (txt) {
        if (txt.indexOf('<html') === -1 && txt.indexOf('<!DOCTYPE') === -1) throw new Error();
        bbSnapshotSlot.innerHTML =
          '<div class="bb-toolbar"><span class="bb-pill is-accent">docs/botboard/board.html</span>' +
          '<a class="btn btn-secondary" href="botboard/board.html" target="_blank" rel="noopener noreferrer">Open full screen &nearr;</a></div>' +
          '<div class="bb-snapshot-frame-wrap"><iframe class="bb-snapshot-frame" src="botboard/board.html" sandbox="allow-scripts allow-same-origin" title="BotBoard Snapshot"></iframe></div>';
      })
      .catch(function () {});
  }
})();
