import type { APIRoute } from "astro";
import { buildChangelogReleases, buildChangelogRssXml } from "../lib/changelog";

export const GET: APIRoute = () => {
  const releases = buildChangelogReleases();
  const xml = buildChangelogRssXml(releases, "https://tamok.dev");
  return new Response(xml, {
    headers: { "content-type": "application/rss+xml; charset=utf-8" },
  });
};
