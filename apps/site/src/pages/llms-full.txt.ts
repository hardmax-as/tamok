import type { APIRoute } from "astro";
import { formatRawMarkdown, loadAllDocs } from "../lib/docs-collection";

export const GET: APIRoute = async () => {
  const { entries, items } = await loadAllDocs();
  const bySlug = new Map(entries.map((e) => [e.id.replace(/\.md$/, ""), e]));
  const sections: string[] = [
    "# Tamok Complete Documentation",
    "",
    "Source: https://tamok.dev/docs",
    "",
  ];

  for (const item of items) {
    const entry = bySlug.get(item.slug);
    if (!entry) continue;
    sections.push("---", "", formatRawMarkdown(entry));
  }

  return new Response(sections.join("\n"), {
    headers: { "content-type": "text/plain; charset=utf-8" },
  });
};
