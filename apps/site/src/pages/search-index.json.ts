import type { APIRoute } from "astro";
import { render } from "astro:content";
import { buildChangelogReleases } from "../lib/changelog";
import { docHref, loadAllDocs, sectionLabel } from "../lib/docs-collection";
import { stripMarkdownForSearch } from "../lib/docs-nav";

export const GET: APIRoute = async () => {
  const { entries, items } = await loadAllDocs();
  const bySlug = new Map(entries.map((e) => [e.id.replace(/\.md$/, ""), e]));
  const orderedEntries = items
    .map((item) => bySlug.get(item.slug))
    .filter((entry): entry is NonNullable<typeof entry> => entry !== undefined);
  const docItems = await Promise.all(
    orderedEntries.map(async (entry) => {
      const slug = entry.id.replace(/\.md$/, "");
      const { headings } = await render(entry);
      const bodyText = stripMarkdownForSearch(entry.body ?? "");
      const keywords = entry.data.keywords?.join(" ") ?? "";
      return {
        title: entry.data.title,
        href: docHref(slug),
        section: sectionLabel(entry.data.section),
        description: entry.data.description,
        headings: headings
          .filter((h) => h.depth === 2 || h.depth === 3)
          .map((h) => ({ text: h.text, slug: h.slug })),
        body: `${keywords} ${bodyText}`.slice(0, 1400),
        popular: entry.data.popular ?? false,
        popularDesc: entry.data.popularDesc,
        kind: "doc" as const,
      };
    }),
  );

  const releases = buildChangelogReleases().slice(0, 20);
  const changelogItems = releases.map((r) => ({
    title: `${r.platformLabel} ${r.version} — ${r.title}`,
    href: `/changelog/${r.slug}`,
    section: `${r.platformLabel} · ${r.dateFormatted}`,
    description: r.summary,
    headings: [],
    body: r.bullets.join(" ").slice(0, 900),
    popular: false,
    kind: "changelog" as const,
  }));

  return new Response(JSON.stringify([...docItems, ...changelogItems]), {
    headers: { "content-type": "application/json; charset=utf-8" },
  });
};
