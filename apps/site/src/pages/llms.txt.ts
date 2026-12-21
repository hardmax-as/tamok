import type { APIRoute } from "astro";
import { buildChangelogReleases } from "../lib/changelog";
import { loadAllDocs } from "../lib/docs-collection";

export const GET: APIRoute = async () => {
  const { groups } = await loadAllDocs();
  const releases = buildChangelogReleases().slice(0, 8);

  const lines: string[] = [
    "# Tamok",
    "",
    "> Your agents, your machines, your network: native macOS Workspace, iPhone companion app, `tamok-host`, and rosta (Zig) for watching and steering Claude Code, Codex, Google Antigravity (`agy`), OpenCode, Pi, and Kimi Code over your own Tailscale network. Free and Apache-2.0.",
    "",
    "- Full documentation bundle: https://tamok.dev/llms-full.txt",
    "- Changelog RSS: https://tamok.dev/changelog.xml",
    "- macOS DMG: https://tamok-notify.hardmax.no/v1/download/macos/latest?source=llms",
    "- iPhone App Store: https://apps.apple.com/app/id6840112966",
    "",
  ];

  for (const group of groups) {
    lines.push(`## ${group.label}`);
    lines.push("");
    for (const item of group.items) {
      lines.push(`- [${item.title}](https://tamok.dev${item.rawHref}): ${item.description}`);
    }
    lines.push("");
  }

  lines.push("## Recent Releases");
  lines.push("");
  for (const r of releases) {
    lines.push(
      `- [${r.platformLabel} ${r.version} — ${r.title}](https://tamok.dev/changelog/${r.slug}) (${r.date}): ${r.summary}`,
    );
  }
  lines.push("");

  return new Response(lines.join("\n"), {
    headers: { "content-type": "text/plain; charset=utf-8" },
  });
};
