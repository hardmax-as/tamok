import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export type ReleasePlatform = "workspace" | "iphone";

export interface ReleaseMetaOverride {
  date?: string;
  title?: string;
  summary?: string;
}

export interface ParsedReleaseSection {
  version: string;
  bullets: string[];
}

export interface CategorizedBullets {
  features: string[];
  improvements: string[];
  fixes: string[];
}

export interface ChangelogRelease {
  id: string;
  slug: string;
  platform: ReleasePlatform;
  platformLabel: string;
  version: string;
  date: string;
  dateFormatted: string;
  title: string;
  summary: string;
  bullets: string[];
  categories: CategorizedBullets;
  downloadUrl: string;
  downloadLabel: string;
}

function findRepoRoot(): string {
  const seeds = [process.cwd(), path.dirname(fileURLToPath(import.meta.url))];
  for (const seed of seeds) {
    let dir = path.resolve(seed);
    for (let depth = 0; depth < 8; depth++) {
      if (existsSync(path.join(dir, "apps/macos/CHANGELOG.md"))) {
        return dir;
      }
      const parent = path.dirname(dir);
      if (parent === dir) break;
      dir = parent;
    }
  }
  throw new Error(
    `Could not locate repository root containing apps/macos/CHANGELOG.md from ${process.cwd()}`,
  );
}

const REPO_ROOT = findRepoRoot();
const MACOS_CHANGELOG_PATH = path.join(REPO_ROOT, "apps/macos/CHANGELOG.md");
const IOS_CHANGELOG_PATH = path.join(REPO_ROOT, "apps/ios/CHANGELOG.md");
const RELEASE_META_PATH = path.join(REPO_ROOT, "apps/site/src/data/release-meta.json");

const GITHUB_MENTION = /(?<![A-Za-z0-9._%+-])@([A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38})\b/g;

export function parseChangelogMarkdown(markdown: string): ParsedReleaseSection[] {
  const parts = markdown.split(/^## (.+)$/m);
  const sections: ParsedReleaseSection[] = [];
  for (let i = 1; i < parts.length; i += 2) {
    const heading = (parts[i] ?? "").trim();
    const body = (parts[i + 1] ?? "").trim();
    if (!heading || heading.toLowerCase() === "unreleased") continue;
    if (!/^[0-9]+(?:\.[0-9]+){1,2}$/.test(heading)) continue;
    const bullets = body
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line.startsWith("- "))
      .map((line) => line.slice(2).trim())
      .filter((line) => line.length > 0);
    if (bullets.length === 0) continue;
    sections.push({ version: heading, bullets });
  }
  return sections;
}

export function categorizeBullets(bullets: readonly string[]): CategorizedBullets {
  const features: string[] = [];
  const improvements: string[] = [];
  const fixes: string[] = [];

  for (const bullet of bullets) {
    if (/^(Fixed|Eliminated|Prevented|Resolved|Restored|Protected|Removed|Gated)\b/i.test(bullet)) {
      fixes.push(bullet);
    } else if (
      /^(Added|Shipped|Introduced|Expanded|Enabled|Launched|First|Native|Explicit|Promoted)\b/i.test(bullet)
    ) {
      features.push(bullet);
    } else {
      improvements.push(bullet);
    }
  }

  return { features, improvements, fixes };
}

export function deriveFallbackTitle(
  platform: ReleasePlatform,
  version: string,
  bullets: readonly string[],
): string {
  const first = bullets[0] ?? "";
  const boldMatch = first.match(/\*\*([^*]{4,68})\*\*/);
  if (boldMatch?.[1]) {
    return `${boldMatch[1]} and more`;
  }
  const plain = first
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\.$/, "")
    .trim();
  if (plain.length > 0) {
    return plain.length > 76 ? `${plain.slice(0, 73).trimEnd()}…` : plain;
  }
  return platform === "workspace" ? `Tamok Workspace ${version}` : `Tamok for iPhone ${version}`;
}

export function deriveFallbackSummary(bullets: readonly string[]): string {
  const first = bullets[0] ?? "";
  const plain = first
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1")
    .trim();
  return plain.length > 180 ? `${plain.slice(0, 177).trimEnd()}…` : plain;
}

export function escapeHtml(input: string): string {
  return input
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function renderInlineMarkdown(text: string): string {
  // Split around backtick code spans first so code is never transformed.
  const segments = text.split(/(`[^`]+`)/g);
  return segments
    .map((segment) => {
      if (segment.startsWith("`") && segment.endsWith("`") && segment.length >= 2) {
        return `<code>${escapeHtml(segment.slice(1, -1))}</code>`;
      }
      let out = escapeHtml(segment);
      // Markdown links [label](https://...)
      out = out.replace(
        /\[([^\]]+)\]\((https?:\/\/[^\s)]+|\/[^\s)]+)\)/g,
        '<a href="$2" rel="noopener noreferrer">$1</a>',
      );
      // Strong **text**
      out = out.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
      // Emphasis *text*
      out = out.replace(/(?<!\*)\*([^*]+)\*(?!\*)/g, "<em>$1</em>");
      // GitHub @username links (matches scripts/workspace-appcast behavior)
      out = out.replace(GITHUB_MENTION, '<a href="https://github.com/$1" rel="noopener noreferrer">@$1</a>');
      return out;
    })
    .join("");
}

export function formatIsoDate(isoDate: string): string {
  const parsed = new Date(`${isoDate}T12:00:00Z`);
  if (Number.isNaN(parsed.getTime())) return isoDate;
  return new Intl.DateTimeFormat("en-US", {
    month: "long",
    day: "numeric",
    year: "numeric",
    timeZone: "UTC",
  }).format(parsed);
}

export function compareVersionsDesc(a: string, b: string): number {
  const pa = a.split(".").map((n) => Number.parseInt(n, 10) || 0);
  const pb = b.split(".").map((n) => Number.parseInt(n, 10) || 0);
  const len = Math.max(pa.length, pb.length);
  for (let i = 0; i < len; i++) {
    const diff = (pb[i] ?? 0) - (pa[i] ?? 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

function lookupGitReleaseDate(relativeFile: string, version: string): string | undefined {
  try {
    const out = execFileSync(
      "git",
      ["log", "-S", `## ${version}`, "--reverse", "--format=%cs", "--", relativeFile],
      { cwd: REPO_ROOT, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] },
    ).trim();
    const firstLine = out.split(/\r?\n/)[0]?.trim();
    if (firstLine && /^\d{4}-\d{2}-\d{2}$/.test(firstLine)) {
      return firstLine;
    }
  } catch {
    // Shallow clone or non-git build environment: fall back cleanly.
  }
  return undefined;
}

function loadReleaseMeta(): Record<string, ReleaseMetaOverride> {
  if (!existsSync(RELEASE_META_PATH)) return {};
  try {
    return JSON.parse(readFileSync(RELEASE_META_PATH, "utf8")) as Record<string, ReleaseMetaOverride>;
  } catch {
    return {};
  }
}

export function buildChangelogReleases(options?: {
  macosMarkdown?: string;
  iosMarkdown?: string;
  meta?: Record<string, ReleaseMetaOverride>;
  skipGitLookup?: boolean;
}): ChangelogRelease[] {
  const meta = options?.meta ?? loadReleaseMeta();
  const skipGit = options?.skipGitLookup ?? false;
  const fallbackToday = new Date().toISOString().slice(0, 10);

  const sources: Array<{
    platform: ReleasePlatform;
    platformLabel: string;
    relPath: string;
    markdown: string;
  }> = [];

  const macosMd =
    options?.macosMarkdown ??
    (existsSync(MACOS_CHANGELOG_PATH) ? readFileSync(MACOS_CHANGELOG_PATH, "utf8") : "");
  if (macosMd) {
    sources.push({
      platform: "workspace",
      platformLabel: "Workspace (macOS)",
      relPath: "apps/macos/CHANGELOG.md",
      markdown: macosMd,
    });
  }

  const iosMd =
    options?.iosMarkdown ?? (existsSync(IOS_CHANGELOG_PATH) ? readFileSync(IOS_CHANGELOG_PATH, "utf8") : "");
  if (iosMd) {
    sources.push({
      platform: "iphone",
      platformLabel: "iPhone (iOS)",
      relPath: "apps/ios/CHANGELOG.md",
      markdown: iosMd,
    });
  }

  const releases: ChangelogRelease[] = [];

  for (const source of sources) {
    const sections = parseChangelogMarkdown(source.markdown);
    for (const section of sections) {
      const id = `${source.platform}-${section.version}`;
      const slug = `${source.platform}-${section.version.replace(/\./g, "-")}`;
      const override = meta[id];
      const isoDate =
        override?.date ??
        (!skipGit ? lookupGitReleaseDate(source.relPath, section.version) : undefined) ??
        fallbackToday;
      const title = override?.title ?? deriveFallbackTitle(source.platform, section.version, section.bullets);
      const summary = override?.summary ?? deriveFallbackSummary(section.bullets);
      const downloadUrl =
        source.platform === "workspace"
          ? `https://tamok-updates.hardmax.no/Tamok-Workspace-${section.version}.dmg`
          : "https://apps.apple.com/app/id6840112966";
      const downloadLabel =
        source.platform === "workspace"
          ? `Download Workspace ${section.version} DMG`
          : "View Tamok on App Store";

      releases.push({
        id,
        slug,
        platform: source.platform,
        platformLabel: source.platformLabel,
        version: section.version,
        date: isoDate,
        dateFormatted: formatIsoDate(isoDate),
        title,
        summary,
        bullets: section.bullets,
        categories: categorizeBullets(section.bullets),
        downloadUrl,
        downloadLabel,
      });
    }
  }

  releases.sort((a, b) => {
    if (a.date !== b.date) return b.date.localeCompare(a.date);
    if (a.platform === b.platform) return compareVersionsDesc(a.version, b.version);
    // On identical dates, list macOS Workspace releases right alongside iPhone deterministically.
    return a.platform === "workspace" ? -1 : 1;
  });

  return releases;
}

export function buildChangelogRssXml(
  releases: readonly ChangelogRelease[],
  siteOrigin = "https://tamok.dev",
): string {
  const origin = siteOrigin.replace(/\/+$/, "");
  const items = releases
    .slice(0, 40)
    .map((release) => {
      const link = `${origin}/changelog/${release.slug}`;
      const pubDate = new Date(`${release.date}T12:00:00Z`).toUTCString();
      const listHtml = `<ul>${release.bullets
        .map((b) => `<li>${renderInlineMarkdown(b)}</li>`)
        .join("")}</ul>`;
      return [
        "    <item>",
        `      <title>${escapeHtml(`${release.platformLabel} ${release.version} — ${release.title}`)}</title>`,
        `      <link>${escapeHtml(link)}</link>`,
        `      <guid isPermaLink="true">${escapeHtml(link)}</guid>`,
        `      <pubDate>${pubDate}</pubDate>`,
        `      <description><![CDATA[${listHtml}]]></description>`,
        "    </item>",
      ].join("\n");
    })
    .join("\n");

  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">',
    "  <channel>",
    "    <title>Tamok Changelog</title>",
    `    <link>${origin}/changelog</link>`,
    `    <atom:link href="${origin}/changelog.xml" rel="self" type="application/rss+xml" />`,
    "    <description>Release notes for Tamok Workspace (macOS) and Tamok for iPhone (iOS).</description>",
    "    <language>en-us</language>",
    items,
    "  </channel>",
    "</rss>",
    "",
  ].join("\n");
}
