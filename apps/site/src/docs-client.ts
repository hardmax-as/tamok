interface SearchIndexEntry {
  title: string;
  href: string;
  section: string;
  description: string;
  headings: Array<{ text: string; slug: string }>;
  body: string;
  popular?: boolean;
  popularDesc?: string;
  kind: "doc" | "changelog";
}

interface SearchHit {
  title: string;
  href: string;
  crumb: string;
  description: string;
  score: number;
}

const LEGACY_HASH_ROUTES: Record<string, string> = {
  "#architecture": "/docs/architecture",
  "#setup": "/docs/quickstart",
  "#shortcuts": "/docs/shortcuts",
  "#agents": "/docs/agents",
  "#security": "/docs/security",
  "#benchmarks": "/docs/benchmarks",
};

function handleLegacyDocsHash(): void {
  if (window.location.pathname !== "/docs" && window.location.pathname !== "/docs/") return;
  const target = LEGACY_HASH_ROUTES[window.location.hash.toLowerCase()];
  if (target) {
    window.location.replace(target);
  }
}

function initThemeToggle(): void {
  const buttons = document.querySelectorAll<HTMLButtonElement>("[data-theme-toggle]");
  const updateLabels = (theme: string) => {
    for (const btn of buttons) {
      btn.setAttribute(
        "aria-label",
        theme === "light" ? "Switch to Polar Night dark theme" : "Switch to Dawn light theme",
      );
      btn.setAttribute("aria-pressed", String(theme === "light"));
      btn.dataset["themeCurrent"] = theme;
    }
  };
  const current = document.documentElement.dataset["theme"] === "light" ? "light" : "dark";
  updateLabels(current);

  for (const btn of buttons) {
    btn.addEventListener("click", () => {
      const next = document.documentElement.dataset["theme"] === "light" ? "dark" : "light";
      document.documentElement.dataset["theme"] = next;
      try {
        window.localStorage.setItem("tamok-docs-theme", next);
      } catch {
        // Ignore private browsing storage restriction.
      }
      updateLabels(next);
    });
  }
}

function initCodeBlocks(): void {
  const pres = document.querySelectorAll<HTMLPreElement>(".docs-content pre");
  for (const pre of pres) {
    if (pre.classList.contains("docs-wrapped")) continue;
    pre.classList.add("docs-wrapped");

    const wrapper = document.createElement("div");
    wrapper.className = "docs-code-wrap";

    const header = document.createElement("div");
    header.className = "docs-code-header";

    const lang = pre.dataset["language"] || pre.getAttribute("data-language") || "text";
    const label = document.createElement("span");
    label.textContent = lang === "plaintext" ? "text" : lang;

    const copyBtn = document.createElement("button");
    copyBtn.type = "button";
    copyBtn.className = "docs-copy-btn";
    copyBtn.textContent = "Copy";
    copyBtn.addEventListener("click", async () => {
      const text = pre.textContent ?? "";
      try {
        await navigator.clipboard.writeText(text.trimEnd());
        copyBtn.textContent = "Copied";
        copyBtn.dataset["copied"] = "true";
        window.setTimeout(() => {
          copyBtn.textContent = "Copy";
          delete copyBtn.dataset["copied"];
        }, 1600);
      } catch {
        copyBtn.textContent = "Failed";
      }
    });

    header.append(label, copyBtn);
    pre.parentNode?.insertBefore(wrapper, pre);
    wrapper.append(header, pre);
  }
}

function initTables(): void {
  const tables = document.querySelectorAll<HTMLTableElement>(".docs-content table");
  for (const table of tables) {
    if (table.parentElement?.classList.contains("docs-table-wrap")) continue;
    const wrap = document.createElement("div");
    wrap.className = "docs-table-wrap";
    table.parentNode?.insertBefore(wrap, table);
    wrap.append(table);
  }
}

function initCodeTabs(): void {
  const groups = document.querySelectorAll<HTMLElement>("[data-code-tabs]");
  for (const group of groups) {
    const buttons = Array.from(
      group.querySelectorAll<HTMLButtonElement>(".code-tabs-bar [role='tab']"),
    );
    const panels = Array.from(
      group.querySelectorAll<HTMLElement>(".code-tabs-panel[role='tabpanel']"),
    );
    const syncKey = group.dataset["syncKey"];

    const activate = (tabKey: string, propagate: boolean) => {
      for (const btn of buttons) {
        const active = btn.dataset["tab"] === tabKey;
        btn.setAttribute("aria-selected", String(active));
        btn.tabIndex = active ? 0 : -1;
      }
      for (const panel of panels) {
        panel.hidden = panel.dataset["tab"] !== tabKey;
      }
      if (propagate && syncKey) {
        const peers = document.querySelectorAll<HTMLElement>(
          `[data-code-tabs][data-sync-key="${CSS.escape(syncKey)}"]`,
        );
        for (const peer of peers) {
          if (peer === group) continue;
          const matchingBtn = peer.querySelector<HTMLButtonElement>(
            `.code-tabs-bar [role='tab'][data-tab="${CSS.escape(tabKey)}"]`,
          );
          if (matchingBtn) matchingBtn.click();
        }
      }
    };

    for (const btn of buttons) {
      btn.addEventListener("click", (ev) => {
        const key = btn.dataset["tab"];
        if (key) activate(key, ev.isTrusted);
      });
    }
  }
}

function initHeadingAnchors(): void {
  const headings = document.querySelectorAll<HTMLElement>(".docs-content h2[id], .docs-content h3[id]");
  for (const heading of headings) {
    if (heading.querySelector(".docs-heading-anchor")) continue;
    const anchor = document.createElement("a");
    anchor.className = "docs-heading-anchor";
    anchor.href = `#${heading.id}`;
    anchor.textContent = "#";
    anchor.setAttribute("aria-label", `Link to ${heading.textContent ?? "section"}`);
    heading.prepend(anchor);
  }
}

function initTocScrollSpy(): void {
  const tocLinks = Array.from(document.querySelectorAll<HTMLAnchorElement>(".docs-toc-list a"));
  if (tocLinks.length === 0) return;

  const map = new Map<string, HTMLAnchorElement>();
  const targets: HTMLElement[] = [];
  for (const link of tocLinks) {
    const id = link.getAttribute("href")?.replace(/^#/, "");
    if (!id) continue;
    const el = document.getElementById(id);
    if (el) {
      map.set(id, link);
      targets.push(el);
    }
  }
  if (targets.length === 0) return;

  const setActive = (id: string) => {
    for (const [key, link] of map) {
      if (key === id) link.dataset["active"] = "true";
      else delete link.dataset["active"];
    }
  };

  setActive(targets[0]!.id);

  const observer = new IntersectionObserver(
    (entries) => {
      const visible = entries
        .filter((e) => e.isIntersecting)
        .sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
      if (visible[0]?.target.id) {
        setActive(visible[0].target.id);
      }
    },
    { rootMargin: "-76px 0px -68% 0px", threshold: 0 },
  );

  for (const el of targets) observer.observe(el);
}

function initCopyMarkdown(): void {
  const btn = document.querySelector<HTMLButtonElement>("[data-copy-markdown]");
  if (!btn) return;
  const rawUrl = btn.dataset["copyMarkdown"];
  if (!rawUrl) return;
  const label = btn.querySelector("span") ?? btn;
  const originalText = label.textContent ?? "Copy as Markdown";

  btn.addEventListener("click", async () => {
    try {
      const resp = await fetch(rawUrl);
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      const md = await resp.text();
      await navigator.clipboard.writeText(md);
      label.textContent = "Copied Markdown";
      btn.dataset["copied"] = "true";
      window.setTimeout(() => {
        label.textContent = originalText;
        delete btn.dataset["copied"];
      }, 1800);
    } catch {
      label.textContent = "Copy failed";
    }
  });
}

function initMobileDrawer(): void {
  const sidebar = document.getElementById("docs-sidebar");
  const scrim = document.getElementById("docs-drawer-scrim");
  const toggles = document.querySelectorAll<HTMLButtonElement>("[data-mobile-menu]");
  if (!sidebar || !scrim || toggles.length === 0) return;

  const setOpen = (open: boolean) => {
    sidebar.dataset["open"] = String(open);
    scrim.hidden = !open;
    for (const btn of toggles) btn.setAttribute("aria-expanded", String(open));
  };

  for (const btn of toggles) {
    btn.addEventListener("click", () => {
      setOpen(sidebar.dataset["open"] !== "true");
    });
  }
  scrim.addEventListener("click", () => setOpen(false));
  window.addEventListener("keydown", (ev) => {
    if (ev.key === "Escape" && sidebar.dataset["open"] === "true") {
      setOpen(false);
    }
  });
}

function initSearchModal(): void {
  const backdrop = document.getElementById("docs-search-backdrop");
  const input = document.getElementById("docs-search-input") as HTMLInputElement | null;
  const resultsEl = document.getElementById("docs-search-results");
  if (!backdrop || !input || !resultsEl) return;

  let indexPromise: Promise<SearchIndexEntry[]> | null = null;
  let activeIdx = 0;

  const loadIndex = (): Promise<SearchIndexEntry[]> => {
    if (!indexPromise) {
      indexPromise = fetch("/search-index.json")
        .then((r) => (r.ok ? (r.json() as Promise<SearchIndexEntry[]>) : []))
        .catch(() => []);
    }
    return indexPromise;
  };

  const renderHits = (label: string, hits: SearchHit[]) => {
    resultsEl.innerHTML = "";
    activeIdx = 0;
    if (hits.length === 0) {
      const empty = document.createElement("div");
      empty.className = "search-empty";
      empty.textContent = "No matching docs or releases found.";
      resultsEl.append(empty);
      return;
    }

    const heading = document.createElement("div");
    heading.className = "search-group-label";
    heading.textContent = label;
    resultsEl.append(heading);

    hits.forEach((hit, idx) => {
      const a = document.createElement("a");
      a.className = "search-item";
      a.href = hit.href;
      if (idx === 0) a.dataset["selected"] = "true";

      const crumb = document.createElement("span");
      crumb.className = "search-item-crumb";
      crumb.textContent = hit.crumb;

      const title = document.createElement("span");
      title.className = "search-item-title";
      const hash = document.createElement("span");
      hash.className = "search-item-hash";
      hash.textContent = "#";
      title.append(hash, document.createTextNode(hit.title));

      const desc = document.createElement("span");
      desc.className = "search-item-desc";
      desc.textContent = hit.description;

      a.append(crumb, title, desc);
      a.addEventListener("mouseenter", () => selectIndex(idx));
      a.addEventListener("click", () => closeModal());
      resultsEl.append(a);
    });
  };

  const selectIndex = (nextIdx: number) => {
    const items = Array.from(resultsEl.querySelectorAll<HTMLAnchorElement>(".search-item"));
    if (items.length === 0) return;
    activeIdx = (nextIdx + items.length) % items.length;
    items.forEach((item, i) => {
      if (i === activeIdx) {
        item.dataset["selected"] = "true";
        item.scrollIntoView({ block: "nearest" });
      } else {
        delete item.dataset["selected"];
      }
    });
  };

  const search = async (rawQuery: string) => {
    const entries = await loadIndex();
    const query = rawQuery.trim().toLowerCase();

    if (!query) {
      const popular = entries
        .filter((e) => e.popular)
        .slice(0, 7)
        .map((e) => ({
          title: e.title,
          href: e.href,
          crumb: `Docs › ${e.section}`,
          description: e.popularDesc ?? e.description,
          score: 1,
        }));
      renderHits("Popular pages", popular);
      return;
    }

    const tokens = query.split(/\s+/).filter(Boolean);
    const hits: SearchHit[] = [];

    for (const entry of entries) {
      const titleLower = entry.title.toLowerCase();
      const descLower = entry.description.toLowerCase();
      const bodyLower = entry.body.toLowerCase();
      const sectionLower = entry.section.toLowerCase();

      let score = 0;
      let matchedAll = true;
      for (const token of tokens) {
        let tokenScore = 0;
        if (titleLower.includes(token)) tokenScore += 12;
        if (titleLower.startsWith(token)) tokenScore += 6;
        if (sectionLower.includes(token)) tokenScore += 4;
        if (descLower.includes(token)) tokenScore += 6;
        if (bodyLower.includes(token)) tokenScore += 2;
        if (tokenScore === 0) {
          matchedAll = false;
          break;
        }
        score += tokenScore;
      }

      if (matchedAll && score > 0) {
        hits.push({
          title: entry.title,
          href: entry.href,
          crumb:
            entry.kind === "changelog"
              ? `Changelog › ${entry.section}`
              : `Docs › ${entry.section}`,
          description: entry.description,
          score: entry.kind === "doc" ? score + 3 : score,
        });
      }

      for (const h of entry.headings) {
        const hLower = h.text.toLowerCase();
        if (tokens.every((t) => hLower.includes(t) || titleLower.includes(t))) {
          const directHeadingHits = tokens.filter((t) => hLower.includes(t)).length;
          if (directHeadingHits > 0) {
            hits.push({
              title: h.text,
              href: `${entry.href}#${h.slug}`,
              crumb: `Docs › ${entry.section} › ${entry.title}`,
              description: entry.description,
              score: directHeadingHits * 9,
            });
          }
        }
      }
    }

    const dedup = new Map<string, SearchHit>();
    for (const hit of hits.sort((a, b) => b.score - a.score)) {
      if (!dedup.has(hit.href)) dedup.set(hit.href, hit);
    }

    renderHits("Results", Array.from(dedup.values()).slice(0, 12));
  };

  const openModal = () => {
    backdrop.hidden = false;
    input.focus();
    input.select();
    void search(input.value);
  };

  const closeModal = () => {
    backdrop.hidden = true;
  };

  for (const trigger of document.querySelectorAll<HTMLButtonElement>("[data-open-search]")) {
    trigger.addEventListener("click", openModal);
  }
  for (const closeBtn of backdrop.querySelectorAll<HTMLButtonElement>("[data-close-search]")) {
    closeBtn.addEventListener("click", closeModal);
  }
  backdrop.addEventListener("click", (ev) => {
    if (ev.target === backdrop) closeModal();
  });

  input.addEventListener("input", () => {
    void search(input.value);
  });

  window.addEventListener("keydown", (ev) => {
    if ((ev.metaKey || ev.ctrlKey) && ev.key.toLowerCase() === "k") {
      ev.preventDefault();
      if (backdrop.hidden) openModal();
      else closeModal();
      return;
    }
    if (backdrop.hidden) return;
    if (ev.key === "Escape") {
      ev.preventDefault();
      closeModal();
    } else if (ev.key === "ArrowDown") {
      ev.preventDefault();
      selectIndex(activeIdx + 1);
    } else if (ev.key === "ArrowUp") {
      ev.preventDefault();
      selectIndex(activeIdx - 1);
    } else if (ev.key === "Enter") {
      const selected = resultsEl.querySelector<HTMLAnchorElement>(".search-item[data-selected='true']");
      if (selected) {
        ev.preventDefault();
        window.location.href = selected.href;
      }
    }
  });
}

function initChangelogFilter(): void {
  const buttons = Array.from(
    document.querySelectorAll<HTMLButtonElement>("[data-changelog-filter]"),
  );
  const entries = Array.from(document.querySelectorAll<HTMLElement>("[data-release-platform]"));
  if (buttons.length === 0 || entries.length === 0) return;

  const apply = (filter: string) => {
    for (const btn of buttons) {
      btn.setAttribute("aria-pressed", String(btn.dataset["changelogFilter"] === filter));
    }
    for (const entry of entries) {
      entry.hidden = filter !== "all" && entry.dataset["releasePlatform"] !== filter;
    }
  };

  for (const btn of buttons) {
    btn.addEventListener("click", () => {
      apply(btn.dataset["changelogFilter"] ?? "all");
    });
  }
}

handleLegacyDocsHash();
initThemeToggle();
initCodeBlocks();
initTables();
initCodeTabs();
initHeadingAnchors();
initTocScrollSpy();
initCopyMarkdown();
initMobileDrawer();
initSearchModal();
initChangelogFilter();
