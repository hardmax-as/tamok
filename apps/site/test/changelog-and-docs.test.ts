import { describe, expect, test } from "bun:test";
import {
  buildChangelogReleases,
  buildChangelogRssXml,
  categorizeBullets,
  deriveFallbackTitle,
  parseChangelogMarkdown,
  renderInlineMarkdown,
} from "../src/lib/changelog.ts";
import {
  adjacentDocs,
  docHref,
  docRawHref,
  groupDocItems,
  stripMarkdownForSearch,
  type DocNavItem,
} from "../src/lib/docs-nav.ts";

describe("changelog parser and auto-sync engine", () => {
  test("parses real macOS and iOS repository changelogs cleanly", () => {
    const releases = buildChangelogReleases({ skipGitLookup: true });
    expect(releases.length).toBeGreaterThanOrEqual(20);
    const mac0215 = releases.find((r) => r.id === "workspace-0.2.15");
    expect(mac0215).toBeDefined();
    expect(mac0215?.slug).toBe("workspace-0-2-15");
    expect(mac0215?.date).toBe("2026-12-15");
    expect(mac0215?.bullets.length).toBeGreaterThanOrEqual(5);

    const ios103 = releases.find((r) => r.id === "iphone-1.0.3");
    expect(ios103).toBeDefined();
    expect(ios103?.slug).toBe("iphone-1-0-3");
    expect(ios103?.platform).toBe("iphone");
  });

  test("skips Unreleased sections and derives titles automatically without release-meta overrides", () => {
    const sample = [
      "# Workspace Changelog",
      "",
      "## Unreleased",
      "",
      "- Draft item that must not publish yet.",
      "",
      "## 0.3.0",
      "",
      "- Added **Split Layout Sync** across paired Macs (`rosta layout`).",
      "- Fixed crash when resizing detached window under @octocat.",
    ].join("\n");

    const parsed = parseChangelogMarkdown(sample);
    expect(parsed).toHaveLength(1);
    expect(parsed[0]?.version).toBe("0.3.0");

    const releases = buildChangelogReleases({
      macosMarkdown: sample,
      iosMarkdown: "",
      meta: {},
      skipGitLookup: true,
    });
    expect(releases).toHaveLength(1);
    expect(releases[0]?.title).toBe("Split Layout Sync and more");
    expect(releases[0]?.categories.features).toHaveLength(1);
    expect(releases[0]?.categories.fixes).toHaveLength(1);
  });

  test("escapes HTML, formats inline markdown, and links GitHub mentions outside code spans", () => {
    const rendered = renderInlineMarkdown(
      "Added **Zoom** (`<script>@ignored</script>`) with help from @octocat and [Docs](/docs).",
    );
    expect(rendered).toContain("<strong>Zoom</strong>");
    expect(rendered).toContain("<code>&lt;script&gt;@ignored&lt;/script&gt;</code>");
    expect(rendered).toContain('<a href="https://github.com/octocat" rel="noopener noreferrer">@octocat</a>');
    expect(rendered).toContain('<a href="/docs" rel="noopener noreferrer">Docs</a>');
    expect(rendered).not.toContain("<script>");
  });

  test("categorizes bullets and renders valid RSS 2.0 XML", () => {
    const cats = categorizeBullets([
      "Added Find Bar.",
      "Improved sidebar contrast.",
      "Fixed Cmd+W closing the window.",
    ]);
    expect(cats.features).toHaveLength(1);
    expect(cats.improvements).toHaveLength(1);
    expect(cats.fixes).toHaveLength(1);
    expect(deriveFallbackTitle("workspace", "0.2.99", ["Plain note."])).toBe("Plain note");

    const releases = buildChangelogReleases({ skipGitLookup: true }).slice(0, 3);
    const rss = buildChangelogRssXml(releases, "https://tamok.dev");
    expect(rss).toContain('<rss version="2.0"');
    expect(rss).toContain("https://tamok.dev/changelog.xml");
    expect(rss).toContain("<item>");
  });
});

describe("docs navigation and search helpers", () => {
  const sampleItems: DocNavItem[] = [
    {
      id: "architecture.md",
      slug: "architecture",
      href: docHref("architecture"),
      rawHref: docRawHref("architecture"),
      title: "Architecture",
      description: "Three layers",
      section: "workspace",
      order: 1,
    },
    {
      id: "index.md",
      slug: "index",
      href: docHref("index"),
      rawHref: docRawHref("index"),
      title: "What is Tamok?",
      description: "Overview",
      section: "start-here",
      order: 1,
    },
    {
      id: "installation.md",
      slug: "installation",
      href: docHref("installation"),
      rawHref: docRawHref("installation"),
      title: "Installation",
      description: "Download",
      section: "start-here",
      order: 2,
    },
  ];

  test("groups docs by section order and computes prev/next links", () => {
    expect(docHref("index")).toBe("/docs");
    expect(docRawHref("index")).toBe("/docs/index.md");
    expect(docHref("shortcuts")).toBe("/docs/shortcuts");
    expect(docRawHref("shortcuts")).toBe("/docs/shortcuts.md");

    const groups = groupDocItems(sampleItems);
    expect(groups.map((g) => g.id)).toEqual(["start-here", "workspace"]);
    expect(groups[0]?.items.map((i) => i.slug)).toEqual(["index", "installation"]);

    const adj = adjacentDocs(sampleItems, "installation");
    expect(adj.prev?.slug).toBe("index");
    expect(adj.next?.slug).toBe("architecture");
  });

  test("strips markdown syntax cleanly for search indexing", () => {
    const clean = stripMarkdownForSearch(
      "## Heading\n\nUse `⌘K` and **[Shortcuts](/docs/shortcuts)**.\n```sh\necho secret\n```",
    );
    expect(clean).toBe("Heading Use ⌘K and Shortcuts .");
  });
});
