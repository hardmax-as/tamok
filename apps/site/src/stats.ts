// Progressive enhancement: live GitHub star count (once public & >= 10) and macOS download count (>= 100).
// Fails silently offline, while the repo is private, or below public display thresholds.

const STAR_THRESHOLD = 10;
const DOWNLOAD_THRESHOLD = 100;

function formatCompact(n: number): string {
  if (n >= 10_000) return `${(n / 1000).toFixed(1).replace(/\.0$/, "")}k`;
  return n.toLocaleString("en-US");
}

async function loadGitHubStars() {
  const badges = Array.from(
    document.querySelectorAll<HTMLElement>("[data-gh-stars]"),
  );
  if (badges.length === 0) return;
  try {
    const res = await fetch("https://api.github.com/repos/hardmax-as/tamok", {
      headers: { accept: "application/vnd.github+json" },
    });
    if (!res.ok) return;
    const data = (await res.json()) as { stargazers_count?: unknown };
    const count =
      typeof data.stargazers_count === "number" ? data.stargazers_count : 0;
    if (count < STAR_THRESHOLD) return;
    const label = formatCompact(count);
    for (const badge of badges) {
      badge.textContent = label;
      badge.hidden = false;
    }
  } catch {
    // Offline or private repo: keep Star button clean without a counter.
  }
}

async function loadDownloadStats() {
  const badges = Array.from(
    document.querySelectorAll<HTMLElement>("[data-dl-count]"),
  );
  if (badges.length === 0) return;
  try {
    const res = await fetch("https://tamok-notify.hardmax.no/v1/stats");
    if (!res.ok) return;
    const data = (await res.json()) as { macosDownloads?: unknown };
    const count =
      typeof data.macosDownloads === "number" ? data.macosDownloads : 0;
    if (count < DOWNLOAD_THRESHOLD) return;
    const label = `${formatCompact(count)}+`;
    for (const badge of badges) {
      badge.textContent = label;
      badge.hidden = false;
    }
  } catch {
    // Offline or below threshold: keep Download button clean.
  }
}

if (typeof window !== "undefined") {
  void loadGitHubStars();
  void loadDownloadStats();
}
