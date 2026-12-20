#!/usr/bin/env bun
/**
 * Tamok marketing & App Store support/privacy website on Hardmax AS's Cloudflare account
 * (`docs/OPERATIONS.md`, "Marketing site (`tamok.dev`)").
 *
 *   source apps/site/env.sh
 *   bun apps/site/alchemy.run.ts --stage preview                  # dry run (the default)
 *   TAMOK_SITE_LIVE=1 bun apps/site/alchemy.run.ts --stage preview
 *   TAMOK_SITE_LIVE=1 bun apps/site/alchemy.run.ts --stage prod
 *   TAMOK_SITE_LIVE=1 TAMOK_SITE_DESTROY=1 bun apps/site/alchemy.run.ts --stage preview
 *
 * The dry run creates and changes nothing. It prints the plan, reports which inputs are present
 * (names only, never values), and when a Cloudflare token is set, checks read-only access to the
 * `tamok.dev` and `tamok.app` zones and DNS records.
 *
 * One run declares the whole stage: Alchemy deletes whatever a run does not declare, so nothing
 * for a stage may be deployed by another script.
 */

import { parseSiteStage, siteStageConfig } from "./infra/config.ts";

let stage: ReturnType<typeof parseSiteStage>;
try {
  stage = parseSiteStage(process.argv);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(2);
}

const config = siteStageConfig(stage);
const live = process.env["TAMOK_SITE_LIVE"] === "1";
const destroy = process.env["TAMOK_SITE_DESTROY"] === "1";
const siteRoot = new URL(".", import.meta.url).pathname;

async function checkZoneAccess(
  token: string,
  accountId: string,
  zoneName: string,
  zoneId: string,
): Promise<string> {
  try {
    const zoneUrl = `https://api.cloudflare.com/client/v4/zones?name=${encodeURIComponent(zoneName)}&account.id=${encodeURIComponent(accountId)}`;
    const zoneResp = await fetch(zoneUrl, { headers: { authorization: `Bearer ${token}` } });
    const zoneBody = (await zoneResp.json()) as { success?: boolean; result?: Array<{ status?: string }> };
    if (!zoneResp.ok || !zoneBody.success) {
      return `${zoneName}: could not read zone (HTTP ${zoneResp.status}); token needs Zone > Zone > Read`;
    }
    const status = zoneBody.result?.[0]?.status;
    if (!status) return `${zoneName}: NOT found in account`;

    const dnsResp = await fetch(
      `https://api.cloudflare.com/client/v4/zones/${zoneId}/dns_records?per_page=1`,
      {
        headers: { authorization: `Bearer ${token}` },
      },
    );
    const dnsNote = dnsResp.ok
      ? "DNS readable"
      : `DNS HTTP ${dnsResp.status} (prod custom-domain cutover needs Zone > DNS > Edit, Workers Routes > Edit, Single Redirects > Edit)`;
    return `${zoneName}: active (${status}), ${dnsNote}`;
  } catch {
    return `${zoneName}: could not reach Cloudflare API`;
  }
}

if (!live) {
  console.log(
    `dry run: would ${destroy ? "DESTROY" : "deploy"} stage ${stage}. Set TAMOK_SITE_LIVE=1 to apply.`,
  );
  const lines = [
    `Website     ${config.workerName} (Astro static assets in dist/, spa=false, build="bun run build", observability off)`,
    `Workers.dev ${config.workersDevUrl ? "enabled (preview URL)" : "disabled (custom domains only)"}`,
    `Domains     ${config.domains.length > 0 ? config.domains.join(", ") : "(none in preview)"}`,
    `Redirects   ${
      config.redirects.length > 0
        ? config.redirects.map((r) => `${r.expression} -> ${r.targetExpression} (${r.statusCode})`).join("; ")
        : "(none in preview)"
    }`,
    `State       Alchemy state in the ${config.stateWorkerName} Worker (CloudflareStateStore)`,
  ];
  for (const line of lines) console.log(`  ${line}`);
  console.log("inputs:");
  for (const name of [
    "CLOUDFLARE_API_TOKEN",
    "CLOUDFLARE_ACCOUNT_ID",
    "ALCHEMY_PASSWORD",
    "ALCHEMY_STATE_TOKEN",
  ]) {
    console.log(`  ${name.padEnd(26)} ${process.env[name] ? "present" : "missing"}`);
  }
  const token = process.env["CLOUDFLARE_API_TOKEN"];
  const accountId = process.env["CLOUDFLARE_ACCOUNT_ID"];
  if (token && accountId) {
    console.log(
      `zones:\n  ${await checkZoneAccess(token, accountId, config.primaryZone.name, config.primaryZone.id)}\n  ${await checkZoneAccess(token, accountId, config.redirectZone.name, config.redirectZone.id)}`,
    );
  } else {
    console.log("zones:  not checked (no Cloudflare token or account id)");
  }
  process.exit(0);
}

function need(name: string): string {
  const value = process.env[name];
  if (!value) {
    console.error(`${name} is not set (source apps/site/env.sh)`);
    process.exit(2);
  }
  return value;
}

const { default: alchemy } = await import("alchemy");
const { Website } = await import("alchemy/cloudflare");
const { CloudflareStateStore } = await import("alchemy/state");
const { DynamicRedirectRule } = await import("./infra/redirect-rule.ts");

const app = await alchemy("tamok-site", {
  stage,
  phase: destroy ? "destroy" : "up",
  password: need("ALCHEMY_PASSWORD"),
  stateStore: (scope) =>
    new CloudflareStateStore(scope, {
      scriptName: config.stateWorkerName,
      stateToken: alchemy.secret(need("ALCHEMY_STATE_TOKEN")),
    }),
});

const site = await Website("site", {
  name: config.workerName,
  cwd: siteRoot,
  assets: "dist",
  spa: false,
  build: {
    command: "bun run build",
    memoize: false,
  },
  compatibilityDate: config.compatibilityDate,
  url: config.workersDevUrl,
  domains: config.domains.map((domainName) => ({ domainName, adopt: true })),
  adopt: true,
  observability: { enabled: false },
});

for (const rule of config.redirects) {
  await DynamicRedirectRule(rule.id, {
    zoneId: rule.zoneId,
    description: rule.description,
    expression: rule.expression,
    targetExpression: rule.targetExpression,
    statusCode: rule.statusCode,
    preserveQueryString: rule.preserveQueryString,
  });
}

console.log(
  `tamok site (${stage}): ${config.domains[0] ? `https://${config.domains[0]}` : (site.url ?? config.workerName)}`,
);

await app.finalize();
