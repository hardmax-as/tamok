# Tamok Website (`tamok.dev`)

Static Astro marketing, App Store support (`/support`), and privacy (`/privacy`) site deployed to
Cloudflare Workers with Static Assets via **Alchemy 0.94.0** (sharing the `tamok-alchemy-state`
remote state Worker).

## Local development & checks

```sh
cd apps/site
bun install --frozen-lockfile
bun run dev      # local Astro preview
bun run check    # lint, typecheck, unit tests, Astro static build
bun run plan     # Alchemy dry run (preview stage; reads Keychain if env.sh is sourced)
```

## Deploy with Alchemy IaC

```sh
source apps/site/env.sh
bun apps/site/alchemy.run.ts --stage preview                   # dry run: plan + zone permission check
TAMOK_SITE_LIVE=1 bun apps/site/alchemy.run.ts --stage preview # deploy isolated workers.dev preview
TAMOK_SITE_LIVE=1 bun apps/site/alchemy.run.ts --stage prod    # deploy tamok.dev + tamok.app 301 redirects
```

### Cutover note from legacy Cloudflare Pages (`tamok-site`)

Production `tamok.dev` was originally published as a Cloudflare Pages Direct Upload project. Before
running `--stage prod` live for the first time:

1. Extend the Cloudflare `tamok-deploy` token (`tamok-cloudflare-token` in Keychain) with Zone
   permissions on `tamok.dev` and `tamok.app`: **DNS: Edit**, **Workers Routes: Edit**, and
   **Single Redirects: Edit**.
2. Detach `tamok.dev` / `www.tamok.dev` from the legacy Pages project right before applying
   `TAMOK_SITE_LIVE=1 bun apps/site/alchemy.run.ts --stage prod` (and verify the existing manual
   `tamok.app` redirect rule is superseded cleanly).
3. Run `bun apps/site/alchemy.run.ts --stage prod` (dry run) first to confirm every zone and DNS
   check passes.
