import type { APIRoute, GetStaticPaths } from "astro";
import { formatRawMarkdown, loadAllDocs, type DocEntry } from "../../lib/docs-collection";

export const getStaticPaths: GetStaticPaths = async () => {
  const { entries } = await loadAllDocs();
  return entries
    .filter((entry) => entry.id.replace(/\.md$/, "") !== "index")
    .map((entry) => ({
      params: { slug: entry.id.replace(/\.md$/, "") },
      props: { entry },
    }));
};

export const GET: APIRoute = async ({ props }) => {
  const entry = (props as { entry: DocEntry }).entry;
  return new Response(formatRawMarkdown(entry), {
    headers: { "content-type": "text/markdown; charset=utf-8" },
  });
};
