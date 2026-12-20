import { getCollection, type CollectionEntry } from "astro:content";
import {
  adjacentDocs,
  docHref,
  docRawHref,
  groupDocItems,
  sectionLabel,
  sortDocItems,
  type DocNavGroup,
  type DocNavItem,
} from "./docs-nav";

export type DocEntry = CollectionEntry<"docs">;

export function toDocNavItem(entry: DocEntry): DocNavItem {
  const slug = entry.id.replace(/\.md$/, "");
  const item: DocNavItem = {
    id: entry.id,
    slug,
    href: docHref(slug),
    rawHref: docRawHref(slug),
    title: entry.data.title,
    description: entry.data.description,
    section: entry.data.section,
    order: entry.data.order,
  };
  if (entry.data.badge !== undefined) item.badge = entry.data.badge;
  if (entry.data.popular !== undefined) item.popular = entry.data.popular;
  if (entry.data.popularDesc !== undefined) item.popularDesc = entry.data.popularDesc;
  if (entry.data.keywords !== undefined) item.keywords = entry.data.keywords;
  return item;
}

export async function loadAllDocs(): Promise<{
  entries: DocEntry[];
  items: DocNavItem[];
  groups: DocNavGroup[];
}> {
  const entries = await getCollection("docs");
  const items = sortDocItems(entries.map(toDocNavItem));
  const groups = groupDocItems(items);
  return { entries, items, groups };
}

export function formatRawMarkdown(entry: DocEntry): string {
  const slug = entry.id.replace(/\.md$/, "");
  const canonical = `https://tamok.dev${docHref(slug)}`;
  const body = (entry.body ?? "").trim();
  return [
    `# ${entry.data.title}`,
    "",
    `> ${entry.data.description}`,
    "",
    `Section: ${sectionLabel(entry.data.section)}`,
    `Source: ${canonical}`,
    "",
    body,
    "",
  ].join("\n");
}

export { adjacentDocs, docHref, docRawHref, sectionLabel };
