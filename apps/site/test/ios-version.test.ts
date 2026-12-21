import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { buildChangelogReleases, compareVersionsDesc } from "../src/lib/changelog.ts";

/**
 * `public/ios-version.json` is the oldest version of Tamok for iPhone that may still write to a Mac. Raising it blocks
 * sending on every older phone within a day (README.md, "Require an iPhone version").
 */
describe("required iPhone version", () => {
  const text = readFileSync(new URL("../public/ios-version.json", import.meta.url), "utf8");
  const policy = JSON.parse(text) as Record<string, unknown>;
  const minimum = String(policy["minimum"]);

  test("holds one plain version number, within the size the app reads", () => {
    expect(Object.keys(policy)).toEqual(["minimum"]);
    expect(typeof policy["minimum"]).toBe("string");
    expect(minimum).toMatch(/^\d{1,6}\.\d{1,6}\.\d{1,6}$/);
    expect(Buffer.byteLength(text)).toBeLessThan(4096);
  });

  test("never asks for a version the changelog has not released", () => {
    const newest = buildChangelogReleases({ skipGitLookup: true })
      .filter((release) => release.platform === "iphone")
      .map((release) => release.version)
      .sort(compareVersionsDesc)[0];
    expect(newest).toBeDefined();
    expect(compareVersionsDesc(minimum, String(newest))).toBeGreaterThanOrEqual(0);
  });
});
