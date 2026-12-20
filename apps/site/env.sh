# shellcheck shell=bash
# Exports the website's Alchemy deploy inputs from the macOS Keychain for a local
# `bun apps/site/alchemy.run.ts`. Never writes a value to a file.
#
#   source apps/site/env.sh
#
# Keychain items (account `tamok`):
#   tamok-cloudflare-token       Cloudflare API token scoped to Tamok
#   tamok-cloudflare-account-id  Hardmax AS's Cloudflare account id
#   tamok-alchemy-password       encrypts Alchemy's remote state
#   tamok-alchemy-state-token    guards the tamok-alchemy-state Worker

_tamok_site_read() { # service [account]
  security find-generic-password -s "$1" -a "${2:-tamok}" -w 2>/dev/null || {
    echo "env.sh: no Keychain item $1 (account ${2:-tamok})" >&2
    return 1
  }
}

_tamok_site_export() {
  CLOUDFLARE_API_TOKEN="$(_tamok_site_read tamok-cloudflare-token)" || return 1
  CLOUDFLARE_ACCOUNT_ID="$(_tamok_site_read tamok-cloudflare-account-id)" || return 1
  ALCHEMY_PASSWORD="$(_tamok_site_read tamok-alchemy-password)" || return 1
  ALCHEMY_STATE_TOKEN="$(_tamok_site_read tamok-alchemy-state-token)" || return 1
  export CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID ALCHEMY_PASSWORD ALCHEMY_STATE_TOKEN
  return 0
}

_tamok_site_export
set -- "$?"
unset -f _tamok_site_read _tamok_site_export
return "$1"
