/**
 * Pure deployment configuration for `apps/site` (`tamok.dev` and `tamok.app`), shared between
 * `alchemy.run.ts` and `test/config.test.ts`.
 */

export type SiteStage = "preview" | "prod";

export interface SiteRedirectConfig {
  id: string;
  zone: string;
  zoneId: string;
  expression: string;
  targetExpression: string;
  statusCode: 301;
  preserveQueryString: true;
  description: string;
}

export interface SiteStageConfig {
  stage: SiteStage;
  workerName: string;
  workersDevUrl: boolean;
  domains: readonly string[];
  redirects: readonly SiteRedirectConfig[];
  primaryZone: { name: string; id: string };
  redirectZone: { name: string; id: string };
  compatibilityDate: string;
  stateWorkerName: string;
}

export const SITE_PRIMARY_ZONE = {
  name: "tamok.dev",
  id: "d32684b23a7a80b7adda5d442da36563",
} as const;

export const SITE_REDIRECT_ZONE = {
  name: "tamok.app",
  id: "211602ac87870767b07f75a36c3bf7e0",
} as const;

export const REQUIRED_SECURITY_HEADERS = [
  "X-Content-Type-Options: nosniff",
  "Referrer-Policy: strict-origin-when-cross-origin",
  "X-Frame-Options: DENY",
  "Permissions-Policy: camera=(), microphone=(), geolocation=()",
] as const;

export function parseSiteStage(argv: readonly string[]): SiteStage {
  const index = argv.indexOf("--stage");
  const raw = index >= 0 ? argv[index + 1] : "preview";
  if (raw === "preview" || raw === "prod") return raw;
  throw new Error(`--stage must be preview or prod (got ${raw ?? "missing"})`);
}

export function siteStageConfig(stage: SiteStage): SiteStageConfig {
  if (stage === "preview") {
    return {
      stage,
      workerName: "tamok-site-preview",
      workersDevUrl: true,
      domains: [],
      redirects: [],
      primaryZone: SITE_PRIMARY_ZONE,
      redirectZone: SITE_REDIRECT_ZONE,
      compatibilityDate: "2026-11-01",
      stateWorkerName: "tamok-alchemy-state",
    };
  }
  return {
    stage,
    workerName: "tamok-site-prod",
    workersDevUrl: false,
    domains: ["tamok.dev", "www.tamok.dev"],
    redirects: [
      {
        id: "tamok-app-redirect",
        zone: SITE_REDIRECT_ZONE.name,
        zoneId: SITE_REDIRECT_ZONE.id,
        expression: '(http.host eq "tamok.app") or (http.host eq "www.tamok.app")',
        targetExpression: 'concat("https://tamok.dev", http.request.uri.path)',
        statusCode: 301,
        preserveQueryString: true,
        description: "tamok.app to tamok.dev",
      },
    ],
    primaryZone: SITE_PRIMARY_ZONE,
    redirectZone: SITE_REDIRECT_ZONE,
    compatibilityDate: "2026-11-01",
    stateWorkerName: "tamok-alchemy-state",
  };
}
