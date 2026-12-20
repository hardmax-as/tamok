import type { APIRoute } from "astro";
import { formatRawMarkdown, loadAllDocs } from "../../lib/docs-collection";

export const GET: APIRoute = async () => {
  const { entries } = await loadAllDocs();
  const entry = entries.find((e) => e.id.replace(/\.md$/, "") === "index");
  if (!entry) {
    return new Response("Not found", { status: 404 });
  }
  return new Response(formatRawMarkdown(entry), {
    headers: { "content-type": "text/markdown; charset=utf-8" },
  });
};
