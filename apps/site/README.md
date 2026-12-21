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

## Require an iPhone version

`public/ios-version.json` holds the oldest version of Tamok for iPhone that may still write to a Mac. Older versions can
read and stop agents, but not send, approve or start anything. Raise it only for a security hole or when old versions no
longer work with the host.

1. Wait until the fixed version is live on the App Store, and unless it is urgent another 24 hours: Apple can need that
   long to offer it in every country. The app ignores a minimum above the version Apple reports for the US store.
2. Set `"minimum"` to the oldest version that is safe, for example `{ "minimum": "1.0.9" }`, and run `bun run check`.
   The test refuses a version that `apps/ios/CHANGELOG.md` has not released.
3. Merge to `main`, which deploys the site. Phones pick it up at their next daily check.
4. To take it back, lower the number the same way. Phones follow at their next daily check. One that cannot reach
   `tamok.dev` and Apple stops requiring the update after seven days.

`1.0.0` requires nothing.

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
