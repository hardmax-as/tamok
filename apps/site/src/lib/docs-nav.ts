export type DocsSectionId =
  | "start-here"
  | "workspace"
  | "agents"
  | "terminal-review"
  | "iphone-remote"
  | "security-benchmarks";

export interface DocsSectionMeta {
  id: DocsSectionId;
  label: string;
  order: number;
}

export const DOCS_SECTIONS: readonly DocsSectionMeta[] = [
  { id: "start-here", label: "Start Here", order: 1 },
  { id: "workspace", label: "Workspace & rosta", order: 2 },
  { id: "agents", label: "Agents & Models", order: 3 },
  { id: "terminal-review", label: "Terminal & Review", order: 4 },
  { id: "iphone-remote", label: "iPhone & Remote", order: 5 },
  { id: "security-benchmarks", label: "Security & Benchmarks", order: 6 },
] as const;

export interface DocNavItem {
  id: string;
  slug: string;
  href: string;
  rawHref: string;
  title: string;
  description: string;
  section: DocsSectionId;
  order: number;
  badge?: string;
  popular?: boolean;
  popularDesc?: string;
  keywords?: readonly string[];
}

export interface DocNavGroup {
  id: DocsSectionId;
  label: string;
  items: DocNavItem[];
}

export function docHref(id: string): string {
  const clean = id.replace(/\.md$/, "");
  if (clean === "index") return "/docs";
  return `/docs/${clean}`;
}

export function docRawHref(id: string): string {
  const clean = id.replace(/\.md$/, "");
  if (clean === "index") return "/docs/index.md";
  return `/docs/${clean}.md`;
}

export function sectionLabel(section: DocsSectionId): string {
  return DOCS_SECTIONS.find((s) => s.id === section)?.label ?? "Documentation";
}

export function sortDocItems(items: readonly DocNavItem[]): DocNavItem[] {
  const sectionRank = new Map<DocsSectionId, number>(DOCS_SECTIONS.map((s) => [s.id, s.order]));
  return [...items].sort((a, b) => {
    const sa = sectionRank.get(a.section) ?? 99;
    const sb = sectionRank.get(b.section) ?? 99;
    if (sa !== sb) return sa - sb;
    if (a.order !== b.order) return a.order - b.order;
    return a.title.localeCompare(b.title);
  });
}

export function groupDocItems(items: readonly DocNavItem[]): DocNavGroup[] {
  const sorted = sortDocItems(items);
  return DOCS_SECTIONS.map((section) => ({
    id: section.id,
    label: section.label,
    items: sorted.filter((item) => item.section === section.id),
  })).filter((group) => group.items.length > 0);
}

export function adjacentDocs(
  items: readonly DocNavItem[],
  currentSlug: string,
): { prev?: DocNavItem; next?: DocNavItem } {
  const ordered = sortDocItems(items);
  const idx = ordered.findIndex((item) => item.slug === currentSlug);
  if (idx < 0) return {};
  const result: { prev?: DocNavItem; next?: DocNavItem } = {};
  const prev = ordered[idx - 1];
  const next = ordered[idx + 1];
  if (prev) result.prev = prev;
  if (next) result.next = next;
  return result;
}

export function stripMarkdownForSearch(markdown: string): string {
  return markdown
    .replace(/```[\s\S]*?```/g, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/!\[[^\]]*\]\([^)]*\)/g, " ")
    .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1")
    .replace(/^#{1,6}\s+/gm, "")
    .replace(/[*_~>|]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}
