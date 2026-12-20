import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";

import {
  parseSiteStage,
  REQUIRED_SECURITY_HEADERS,
  SITE_PRIMARY_ZONE,
  SITE_REDIRECT_ZONE,
  siteStageConfig,
} from "../infra/config.ts";
import { buildDynamicRedirectRulePayload } from "../infra/redirect-rule.ts";

describe("apps/site Alchemy stage config", () => {
  test("parses preview and prod stages and rejects unknown stages", () => {
    expect(parseSiteStage(["bun", "alchemy.run.ts"])).toBe("preview");
    expect(parseSiteStage(["bun", "alchemy.run.ts", "--stage", "preview"])).toBe("preview");
    expect(parseSiteStage(["bun", "alchemy.run.ts", "--stage", "prod"])).toBe("prod");
    expect(() => parseSiteStage(["bun", "alchemy.run.ts", "--stage", "staging"])).toThrow(
      /--stage must be preview or prod/,
    );
  });

  test("preview stage uses isolated workers.dev worker without touching production domains", () => {
    const cfg = siteStageConfig("preview");
    expect(cfg.workerName).toBe("tamok-site-preview");
    expect(cfg.workersDevUrl).toBe(true);
    expect(cfg.domains).toEqual([]);
    expect(cfg.redirects).toEqual([]);
    expect(cfg.stateWorkerName).toBe("tamok-alchemy-state");
  });

  test("prod stage binds tamok.dev custom domains and dynamic 301 tamok.app redirect", () => {
    const cfg = siteStageConfig("prod");
    expect(cfg.workerName).toBe("tamok-site-prod");
    expect(cfg.workersDevUrl).toBe(false);
    expect(cfg.domains).toEqual(["tamok.dev", "www.tamok.dev"]);
    expect(cfg.primaryZone).toEqual(SITE_PRIMARY_ZONE);
    expect(cfg.redirectZone).toEqual(SITE_REDIRECT_ZONE);
    expect(cfg.redirects).toHaveLength(1);
    const rule = cfg.redirects[0];
    expect(rule).toBeDefined();
    expect(rule?.expression).toBe('(http.host eq "tamok.app") or (http.host eq "www.tamok.app")');
    expect(rule?.targetExpression).toBe('concat("https://tamok.dev", http.request.uri.path)');
    expect(rule?.statusCode).toBe(301);
    expect(buildDynamicRedirectRulePayload(rule!)).toEqual({
      action: "redirect",
      description: "tamok.app to tamok.dev",
      expression: '(http.host eq "tamok.app") or (http.host eq "www.tamok.app")',
      enabled: true,
      action_parameters: {
        from_value: {
          target_url: { expression: 'concat("https://tamok.dev", http.request.uri.path)' },
          status_code: 301,
          preserve_query_string: true,
        },
      },
    });
  });

  test("public/_headers declares every required security header", () => {
    const headersPath = new URL("../public/_headers", import.meta.url);
    const content = readFileSync(headersPath, "utf8");
    for (const header of REQUIRED_SECURITY_HEADERS) {
      expect(content).toContain(header);
    }
  });
});
