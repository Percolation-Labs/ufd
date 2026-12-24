(function () {
  "use strict";

  var THEME_KEY = "percolation-labs-theme";

  /* 1. Theme toggle with localStorage persistence */
  function applyTheme(theme) {
    document.documentElement.setAttribute("data-theme", theme);
    var btn = document.getElementById("theme-toggle");
    if (btn) {
      var next = theme === "dark" ? "light" : "dark";
      btn.setAttribute("aria-label", "Switch to " + next + " theme");
      btn.setAttribute("title", "Switch to " + next + " theme");
    }
  }

  function initTheme() {
    var saved = null;
    try {
      saved = localStorage.getItem(THEME_KEY);
    } catch (_) {}
    var preferred =
      saved ||
      (window.matchMedia &&
      window.matchMedia("(prefers-color-scheme: dark)").matches
        ? "dark"
        : "light");
    applyTheme(preferred);

    var btn = document.getElementById("theme-toggle");
    if (btn) {
      btn.addEventListener("click", function () {
        var cur =
          document.documentElement.getAttribute("data-theme") === "dark"
            ? "dark"
            : "light";
        var next = cur === "dark" ? "light" : "dark";
        applyTheme(next);
        try {
          localStorage.setItem(THEME_KEY, next);
        } catch (_) {}
      });
    }
  }

  /* 2. Mobile navigation drawer */
  function initMobileNav() {
    var toggle = document.getElementById("menu-toggle");
    var sidebar = document.getElementById("sidebar");
    var backdrop = document.getElementById("sidebar-backdrop");
    if (!toggle || !sidebar || !backdrop) return;

    function close() {
      sidebar.classList.remove("open");
      backdrop.classList.remove("open");
      toggle.setAttribute("aria-expanded", "false");
    }

    toggle.addEventListener("click", function () {
      var open = !sidebar.classList.contains("open");
      sidebar.classList.toggle("open", open);
      backdrop.classList.toggle("open", open);
      toggle.setAttribute("aria-expanded", String(open));
    });

    backdrop.addEventListener("click", close);
    sidebar.querySelectorAll("a").forEach(function (link) {
      link.addEventListener("click", close);
    });
  }

  /* 3. Scroll-spy TOC via IntersectionObserver */
  function initScrollSpy() {
    var links = Array.prototype.slice.call(
      document.querySelectorAll(".toc-list a[href^='#']")
    );
    if (!links.length || typeof IntersectionObserver === "undefined") return;

    var map = new Map();
    var sections = [];
    links.forEach(function (a) {
      var id = a.getAttribute("href").slice(1);
      var el = document.getElementById(id);
      if (el) {
        map.set(id, a);
        sections.push(el);
      }
    });

    function setActive(id) {
      links.forEach(function (a) {
        a.classList.toggle("active", a.getAttribute("href") === "#" + id);
      });
    }

    var visible = new Set();
    var observer = new IntersectionObserver(
      function (entries) {
        entries.forEach(function (entry) {
          if (entry.isIntersecting) visible.add(entry.target.id);
          else visible.delete(entry.target.id);
        });
        for (var i = 0; i < sections.length; i++) {
          if (visible.has(sections[i].id)) {
            setActive(sections[i].id);
            return;
          }
        }
      },
      { rootMargin: "-15% 0px -65% 0px", threshold: 0.01 }
    );

    sections.forEach(function (sec) {
      observer.observe(sec);
    });

    if (sections.length) setActive(sections[0].id);
  }

  /* 4. Copy-to-clipboard buttons on all code blocks */
  function initCopyButtons() {
    document.querySelectorAll(".code-block").forEach(function (block) {
      var btn = block.querySelector(".copy-btn");
      var code = block.querySelector("pre code");
      if (!btn || !code) return;

      btn.addEventListener("click", function () {
        var text = code.innerText;
        var done = function () {
          var prev = btn.textContent;
          btn.textContent = "Copied";
          btn.classList.add("copied");
          setTimeout(function () {
            btn.textContent = prev;
            btn.classList.remove("copied");
          }, 1600);
        };

        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(text).then(done).catch(function () {});
        } else {
          var ta = document.createElement("textarea");
          ta.value = text;
          ta.style.position = "fixed";
          ta.style.opacity = "0";
          document.body.appendChild(ta);
          ta.select();
          try {
            document.execCommand("copy");
            done();
          } catch (_) {}
          document.body.removeChild(ta);
        }
      });
    });
  }

  /* 5. Interactive Walkthrough Tabs */
  function initTabs() {
    document.querySelectorAll("[data-tabs]").forEach(function (container) {
      var tabs = Array.prototype.slice.call(
        container.querySelectorAll("[role='tab']")
      );
      var panels = Array.prototype.slice.call(
        container.querySelectorAll("[role='tabpanel']")
      );

      function activate(tab) {
        var targetId = tab.getAttribute("aria-controls");
        tabs.forEach(function (t) {
          var on = t === tab;
          t.setAttribute("aria-selected", String(on));
          t.setAttribute("tabindex", on ? "0" : "-1");
        });
        panels.forEach(function (p) {
          p.hidden = p.id !== targetId;
        });
      }

      tabs.forEach(function (tab, idx) {
        tab.addEventListener("click", function () {
          activate(tab);
        });
        tab.addEventListener("keydown", function (e) {
          if (e.key === "ArrowRight") {
            e.preventDefault();
            var next = tabs[(idx + 1) % tabs.length];
            activate(next);
            next.focus();
          } else if (e.key === "ArrowLeft") {
            e.preventDefault();
            var prev = tabs[(idx - 1 + tabs.length) % tabs.length];
            activate(prev);
            prev.focus();
          }
        });
      });
    });
  }

  /* 6. Interactive Ontology-Driven Architecture SVG Diagram */
  var NODE_INFO = {
    agent: {
      title: "UFS Entity: agent (bitemporal root)",
      body: "Stored in Recollect as schema uf.ontology:agent@1. Pins exact skill, tool, and decision_model revisions via typed graph edges (uses_skill, uses_tool, uses_decision_model).",
      chips: ["POST /agents", "uf.ontology:agent@1", "Chat.save"]
    },
    skill: {
      title: "UFS Entity: skill",
      body: "Reusable instruction bundle that pins specific tool contract revisions (uses_tool). Composed into effective_instructions and effective_tools at resolution time.",
      chips: ["POST /skills", "Chat.save_skill", "uses_tool"]
    },
    tool: {
      title: "UFS Entity: tool (contract-hashed)",
      body: "Synced from UF MCP or in-process UF schemas via Chat.sync_tools. Writes a new revision only when the canonical SHA-256 contract digest changes.",
      chips: ["POST /ontology/sync", "Chat.sync_tools", "SHA-256 contract"]
    },
    decision_model: {
      title: "UFS Entity: decision_model",
      body: "Validated format-2 Decision AST stored in UFS. Referenced by agents to gate tool calls automatically (Allow / Approve / Deny) or evaluated standalone.",
      chips: ["POST /decision-models", "Decision.compile", "format: 2"]
    },
    ufs_graph: {
      title: "UFS Graph Traversal & Drift Guard",
      body: "Ontology.resolve queries GET /v1/graph?type=agent&direction=out&depth=3&include_payload=true. Any pinned ref reported as changed, retracted, or unavailable fails closed with ontology_drift.",
      chips: ["GET /v1/graph", "ontology_drift", "direction=in|out"]
    },
    ufd_gate: {
      title: "UFD Policy & Approval Gate",
      body: "Approval.gate combines static auto/approval_tools policy with every decision_model attached to the agent. Evaluates typed ASTs locally or via Jev System One, producing Allow, Approve (AG-UI interrupt), or Deny.",
      chips: ["Approval.gate", "Decision.evaluate", "Allow | Approve | Deny"]
    },
    uf_exec: {
      title: "UF Scoped Tool Execution & SSE Transport",
      body: "UF executes tools under authenticated scopes (in-process in single-process uf serve mode or over scoped MCP via UF_URL + UF_TOKEN) and streams AG-UI events over native Accept: text/event-stream SSE.",
      chips: ["[@@execution Stream]", "Accept: text/event-stream", "uf serve"]
    },
    ufs_store: {
      title: "UFS Conversations, Runs & Messages",
      body: "Every conversation, run, message, and tool_result is persisted back to UFS via atomic CAS batches (POST /v1/append-batch with expected_rev) and indexed prefix reads (GET /v1/keys + GET /v1/entity).",
      chips: ["POST /v1/append-batch", "GET /v1/keys", "CAS expected_rev"]
    }
  };

  function initDiagram() {
    var svg = document.getElementById("arch-svg");
    var titleEl = document.getElementById("inspector-title");
    var bodyEl = document.getElementById("inspector-body");
    var metaEl = document.getElementById("inspector-meta");
    if (!svg || !titleEl || !bodyEl || !metaEl) return;

    function selectNode(id) {
      var info = NODE_INFO[id];
      if (!info) return;
      svg.querySelectorAll(".node").forEach(function (n) {
        n.classList.toggle("selected", n.getAttribute("data-node") === id);
      });
      titleEl.textContent = info.title;
      bodyEl.textContent = info.body;
      metaEl.innerHTML = "";
      info.chips.forEach(function (c, i) {
        var span = document.createElement("span");
        span.className = i === 0 ? "chip accent" : "chip";
        span.textContent = c;
        metaEl.appendChild(span);
      });
    }

    svg.querySelectorAll(".node").forEach(function (node) {
      node.addEventListener("click", function () {
        selectNode(node.getAttribute("data-node"));
      });
      node.addEventListener("keydown", function (e) {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          selectNode(node.getAttribute("data-node"));
        }
      });
    });

    document.querySelectorAll(".filter-pill").forEach(function (pill) {
      pill.addEventListener("click", function () {
        var flow = pill.getAttribute("data-flow");
        document.querySelectorAll(".filter-pill").forEach(function (p) {
          p.classList.toggle("active", p === pill);
        });
        if (flow === "all") {
          svg.classList.remove("dim-mode");
          svg
            .querySelectorAll(".highlighted")
            .forEach(function (el) {
              el.classList.remove("highlighted");
            });
          return;
        }
        svg.classList.add("dim-mode");
        svg
          .querySelectorAll("[data-flows]")
          .forEach(function (el) {
            var list = (el.getAttribute("data-flows") || "").split(/\s+/);
            el.classList.toggle("highlighted", list.indexOf(flow) !== -1);
          });
      });
    });

    selectNode("ufs_graph");
  }

  /* 7. Filterable 14-Library Surface Map */
  function initSurfaceFilter() {
    var input = document.getElementById("surface-search");
    var countEl = document.getElementById("surface-count");
    var cards = Array.prototype.slice.call(
      document.querySelectorAll(".lib-card")
    );
    if (!input || !cards.length) return;

    function update() {
      var q = input.value.trim().toLowerCase();
      var shown = 0;
      cards.forEach(function (card) {
        var text = card.textContent.toLowerCase();
        var match = !q || text.indexOf(q) !== -1;
        card.hidden = !match;
        if (match) shown++;
      });
      if (countEl) {
        countEl.textContent =
          shown === cards.length
            ? cards.length + " libraries verified by @architecture"
            : "Showing " + shown + " of " + cards.length + " libraries";
      }
    }

    input.addEventListener("input", update);
  }

  /* 8. BotBoard Artifact Viewer (schematic.svg auto-detect -> schematic.json interactive DAG + board.html snapshot slot) */
  function initBotBoard() {
    var stage = document.getElementById("bb-schematic-stage");
    var badge = document.getElementById("bb-source-badge");
    var resetBtn = document.getElementById("bb-reset-btn");
    var nameEl = document.getElementById("bb-lib-name");
    var pathEl = document.getElementById("bb-lib-path");
    var contractEl = document.getElementById("bb-lib-contract");
    var countsEl = document.getElementById("bb-lib-counts");
    var detailsEl = document.getElementById("bb-lib-details");
    var snapshotHost = document.getElementById("bb-snapshot-host");

    var SVG_NS = "http://www.w3.org/2000/svg";
    function svgEl(tag, attrs, text) {
      var el = document.createElementNS(SVG_NS, tag);
      if (attrs) {
        Object.keys(attrs).forEach(function (k) {
          el.setAttribute(k, String(attrs[k]));
        });
      }
      if (text !== undefined) el.textContent = text;
      return el;
    }

    function renderSchematicData(data) {
      if (!stage) return;
      var libs = data.libraries || [];
      var edges = data.edges || [];
      var layers = data.layers || [];
      var byName = {};
      var outgoingMap = {};
      var incomingMap = {};
      libs.forEach(function (lib) {
        byName[lib.name] = lib;
        outgoingMap[lib.name] = [];
        incomingMap[lib.name] = [];
      });
      edges.forEach(function (e) {
        if (outgoingMap[e.from]) outgoingMap[e.from].push(e.to);
        if (incomingMap[e.to]) incomingMap[e.to].push(e.from);
      });

      var width = 860;
      var padX = 24;
      var layerH = 92;
      var layerGap = 14;
      var topPad = 14;
      var height = topPad * 2 + layers.length * layerH + (layers.length - 1) * layerGap;

      var svg = svgEl("svg", {
        class: "bb-svg",
        viewBox: "0 0 " + width + " " + height,
        role: "img",
        "aria-label": data.title || "UFD Surface Schematic"
      });

      var defs = svgEl("defs");
      function addMarker(id, colorVar) {
        var m = svgEl("marker", {
          id: id,
          viewBox: "0 0 10 10",
          refX: 8,
          refY: 5,
          markerWidth: 6,
          markerHeight: 6,
          orient: "auto-start-reverse"
        });
        m.appendChild(
          svgEl("path", {
            d: "M 0 1 L 10 5 L 0 9 z",
            fill: "currentColor",
            style: "color: var(" + colorVar + ");"
          })
        );
        defs.appendChild(m);
      }
      addMarker("bb-arr-muted", "--border");
      addMarker("bb-arr-out", "--accent");
      addMarker("bb-arr-in", "--ufs-tone");
      svg.appendChild(defs);

      var coords = {};
      var bandsGroup = svgEl("g");
      var edgesGroup = svgEl("g");
      var nodesGroup = svgEl("g");

      layers.forEach(function (layer, idx) {
        var y = topPad + idx * (layerH + layerGap);
        bandsGroup.appendChild(
          svgEl("rect", {
            class: "bb-layer-band",
            x: 12,
            y: y,
            width: width - 24,
            height: layerH,
            rx: 10
          })
        );
        bandsGroup.appendChild(
          svgEl("text", { class: "bb-layer-label", x: 24, y: y + 18 }, layer.label)
        );

        var rowLibs = libs.filter(function (l) {
          return l.layer === layer.id;
        });
        var count = rowLibs.length;
        var availW = width - padX * 2;
        var gap = 12;
        var nodeW = Math.min(182, Math.floor((availW - gap * (count - 1)) / Math.max(count, 1)));
        var totalW = count * nodeW + Math.max(0, count - 1) * gap;
        var startX = Math.floor((width - totalW) / 2);
        var nodeH = 48;
        var nodeY = y + 30;

        rowLibs.forEach(function (lib, i) {
          var nx = startX + i * (nodeW + gap);
          coords[lib.name] = {
            x: nx,
            y: nodeY,
            w: nodeW,
            h: nodeH,
            cx: nx + nodeW / 2,
            cy: nodeY + nodeH / 2
          };
        });
      });

      var edgeEls = [];
      edges.forEach(function (e) {
        var a = coords[e.from];
        var b = coords[e.to];
        if (!a || !b) return;
        var d;
        if (Math.abs(a.cy - b.cy) < 4) {
          var sx = a.cx > b.cx ? a.x : a.x + a.w;
          var ex = a.cx > b.cx ? b.x + b.w : b.x;
          d = "M " + sx + " " + a.cy + " L " + ex + " " + b.cy;
        } else {
          var x1 = a.cx;
          var y1 = a.y + a.h;
          var x2 = b.cx;
          var y2 = b.y;
          var midY = y1 + (y2 - y1) * 0.5;
          d = "M " + x1 + " " + y1 + " C " + x1 + " " + midY + ", " + x2 + " " + midY + ", " + x2 + " " + y2;
        }
        var path = svgEl("path", {
          class: "bb-edge",
          d: d,
          "data-from": e.from,
          "data-to": e.to,
          "marker-end": "url(#bb-arr-muted)"
        });
        edgesGroup.appendChild(path);
        edgeEls.push(path);
      });

      var nodeEls = {};
      libs.forEach(function (lib) {
        var c = coords[lib.name];
        if (!c) return;
        var g = svgEl("g", {
          class: "bb-node",
          tabindex: "0",
          "data-lib": lib.name,
          role: "button",
          "aria-label": lib.name + " (" + lib.path + ")"
        });
        g.appendChild(svgEl("rect", { x: c.x, y: c.y, width: c.w, height: c.h, rx: 8 }));
        g.appendChild(svgEl("text", { class: "bb-node-title", x: c.x + 10, y: c.y + 20 }, lib.name));
        var meta = lib.private_count > 0 ? lib.path + " · " + lib.private_count + " priv" : lib.path;
        g.appendChild(svgEl("text", { class: "bb-node-sub", x: c.x + 10, y: c.y + 36 }, meta));
        g.addEventListener("click", function () {
          focusLib(lib.name);
        });
        g.addEventListener("keydown", function (ev) {
          if (ev.key === "Enter" || ev.key === " ") {
            ev.preventDefault();
            focusLib(lib.name);
          }
        });
        nodesGroup.appendChild(g);
        nodeEls[lib.name] = g;
      });

      svg.appendChild(bandsGroup);
      svg.appendChild(edgesGroup);
      svg.appendChild(nodesGroup);

      stage.innerHTML = "";
      stage.appendChild(svg);

      function makeDetailBox(label, items, clickable) {
        var box = document.createElement("div");
        box.className = "bb-detail-box";
        var lbl = document.createElement("div");
        lbl.className = "bb-detail-label";
        lbl.textContent = label;
        box.appendChild(lbl);
        var list = document.createElement("div");
        list.className = "bb-chip-list";
        if (!items.length) {
          var empty = document.createElement("span");
          empty.className = "diagram-hint";
          empty.textContent = "None";
          list.appendChild(empty);
        } else {
          items.forEach(function (item) {
            if (clickable && byName[item]) {
              var b = document.createElement("button");
              b.type = "button";
              b.className = "bb-chip-btn";
              b.textContent = item;
              b.addEventListener("click", function () {
                focusLib(item);
              });
              list.appendChild(b);
            } else {
              var s = document.createElement("span");
              s.className = "chip";
              s.textContent = item;
              list.appendChild(s);
            }
          });
        }
        box.appendChild(list);
        return box;
      }

      function clearFocus() {
        svg.classList.remove("has-focus");
        Object.keys(nodeEls).forEach(function (k) {
          nodeEls[k].classList.remove("is-selected", "is-outgoing", "is-incoming");
        });
        edgeEls.forEach(function (p) {
          p.classList.remove("outgoing", "incoming");
          p.setAttribute("marker-end", "url(#bb-arr-muted)");
        });
        if (nameEl) nameEl.textContent = "All 14 bounded libraries";
        if (pathEl) pathEl.textContent = "surfaces.json";
        if (contractEl) {
          contractEl.textContent =
            "Click any library node to highlight its outgoing requires edges, incoming dependents, public .mli interfaces, and private modules.";
        }
        if (countsEl) {
          countsEl.innerHTML = "";
          ["14 libraries", edges.length + " internal edges", "≤300 LOC/file"].forEach(function (t) {
            var sp = document.createElement("span");
            sp.className = "chip";
            sp.textContent = t;
            countsEl.appendChild(sp);
          });
        }
        if (detailsEl) detailsEl.innerHTML = "";
      }

      function focusLib(name) {
        var lib = byName[name];
        if (!lib) return;
        var outSet = new Set(outgoingMap[name] || []);
        var inSet = new Set(incomingMap[name] || []);

        svg.classList.add("has-focus");
        Object.keys(nodeEls).forEach(function (k) {
          var el = nodeEls[k];
          el.classList.toggle("is-selected", k === name);
          el.classList.toggle("is-outgoing", outSet.has(k));
          el.classList.toggle("is-incoming", inSet.has(k));
        });

        edgeEls.forEach(function (p) {
          var f = p.getAttribute("data-from");
          var t = p.getAttribute("data-to");
          var isOut = f === name;
          var isIn = t === name;
          p.classList.toggle("outgoing", isOut);
          p.classList.toggle("incoming", isIn);
          p.setAttribute(
            "marker-end",
            isOut ? "url(#bb-arr-out)" : isIn ? "url(#bb-arr-in)" : "url(#bb-arr-muted)"
          );
        });

        if (nameEl) nameEl.textContent = lib.name;
        if (pathEl) pathEl.textContent = lib.path;
        if (contractEl) contractEl.textContent = lib.contract;
        if (countsEl) {
          countsEl.innerHTML = "";
          [
            (lib.interfaces || []).length + " .mli",
            lib.private_count + " private",
            outSet.size + " requires",
            inSet.size + " dependents"
          ].forEach(function (t, i) {
            var sp = document.createElement("span");
            sp.className = i === 0 ? "chip accent" : "chip";
            sp.textContent = t;
            countsEl.appendChild(sp);
          });
        }
        if (detailsEl) {
          detailsEl.innerHTML = "";
          detailsEl.appendChild(makeDetailBox("Outgoing requires (internal)", outgoingMap[name] || [], true));
          detailsEl.appendChild(makeDetailBox("Incoming dependents", incomingMap[name] || [], true));
          detailsEl.appendChild(makeDetailBox("Public .mli interfaces", lib.interfaces || [], false));
          detailsEl.appendChild(makeDetailBox("Private modules", lib.private || [], false));
        }
      }

      if (resetBtn) {
        resetBtn.addEventListener("click", clearFocus);
      }
      focusLib("chat");
    }

    /* Probe for optional custom botboard/schematic.svg first; otherwise render botboard/schematic.json */
    if (stage && typeof fetch === "function") {
      fetch("botboard/schematic.svg")
        .then(function (res) {
          if (!res.ok) throw new Error("no custom svg");
          return res.text();
        })
        .then(function (svgText) {
          if (svgText.indexOf("<svg") === -1) throw new Error("not svg");
          stage.innerHTML = "";
          var wrap = document.createElement("div");
          wrap.className = "bb-custom-svg-wrap";
          var img = document.createElement("img");
          img.src = "botboard/schematic.svg";
          img.alt = "Custom BotBoard Surface Schematic";
          wrap.appendChild(img);
          stage.appendChild(wrap);
          if (badge) badge.textContent = "botboard/schematic.svg (custom)";
          if (resetBtn) resetBtn.style.display = "none";
          if (nameEl) nameEl.textContent = "Custom BotBoard Schematic";
          if (pathEl) pathEl.textContent = "docs/botboard/schematic.svg";
          if (contractEl) {
            contractEl.textContent =
              "Loaded custom schematic.svg dropped into docs/botboard/. Remove schematic.svg to return to the interactive schematic.json explorer.";
          }
        })
        .catch(function () {
          fetch("botboard/schematic.json")
            .then(function (res) {
              if (!res.ok) throw new Error("failed");
              return res.json();
            })
            .then(renderSchematicData)
            .catch(function () {
              stage.innerHTML =
                '<p class="bb-loading">Serve <code>docs/</code> over HTTP (or GitHub Pages) to load <code>botboard/schematic.json</code> interactively.</p>';
            });
        });
    }

    /* Probe for optional botboard/board.html snapshot */
    if (snapshotHost && typeof fetch === "function") {
      fetch("botboard/board.html", { method: "HEAD" })
        .then(function (res) {
          if (res.status === 405) return fetch("botboard/board.html");
          return res;
        })
        .then(function (res) {
          if (!res.ok) return;
          var ct = (res.headers.get("content-type") || "").toLowerCase();
          if (ct && ct.indexOf("html") === -1) return;
          snapshotHost.innerHTML =
            '<div class="bb-snapshot-bar">' +
            '<span class="chip accent">Live snapshot · docs/botboard/board.html</span>' +
            '<a class="btn" href="botboard/board.html" target="_blank" rel="noopener">Open full screen</a>' +
            "</div>" +
            '<iframe class="bb-snapshot-frame" src="botboard/board.html" title="BotBoard Snapshot" sandbox="allow-scripts allow-same-origin"></iframe>';
        })
        .catch(function () {
          /* Keep styled ready-to-drop fallback card */
        });
    }
  }

  document.addEventListener("DOMContentLoaded", function () {
    initTheme();
    initMobileNav();
    initScrollSpy();
    initCopyButtons();
    initTabs();
    initDiagram();
    initSurfaceFilter();
    initBotBoard();
  });
})();
