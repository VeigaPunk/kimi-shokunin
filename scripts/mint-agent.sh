#!/usr/bin/env bash
# mint-agent.sh — non-interactive lane mint using the canonical
# sibling-mint mechanic. Scaffolds <fleet-root>/<id>-shokunin/ from the
# canonical seed kit, wires git identity + shokunin.conf, prints probation.
#
#   scripts/mint-agent.sh [--check | --dry-run] --id <id> --domain "<domain>" --fleet-root <dir>
#
# Without a mode it mints (idempotent: an already-minted lane exits 0 without
# writing). --dry-run prints what would be done and writes nothing; --check
# reports state only (exit 3 when not minted or minted without its conf row).
# Exit: 0 minted, already minted, or dry-run would succeed · 1 refused or
# failed · 2 usage · 3 (--check) not minted, or minted dir without its conf row.
#
# Placeholders substituted in every seed file (sed): the templates/mint kit
# ships <name>, <lane> and <DOMAIN> tokens; {{LANE}}/{{DOMAIN}} are also
# honored for forward compatibility. <YYYY-MM-DD> is stamped with today.
# Other <...> fill-ins (evidence basis, integrator session, ...) stay in
# MINT.md for the minting orchestrator to complete — this script cannot
# fabricate the mint-bar evidence.
# The mint bar (two documented unplaceable demand instances or an operator
# directive) is enforced by the /shokunin orchestrator BEFORE this script
# runs; MINT.md in the seed kit carries the evidence record.
set -eu

PLUGIN_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TEMPLATES=${MINT_TEMPLATES:-"$PLUGIN_ROOT/templates/mint"}

usage() {
  cat <<'EOF'
Usage: mint-agent.sh [--check | --dry-run] --id <id> --domain "<domain>" --fleet-root <dir>

  --id          lowercase lane id (^[a-z0-9]+(-[a-z0-9]+)*$), unique vs the
                shokunin.conf roster and existing <id>-shokunin/ dirs
  --domain      the province the lane owns (one domain per shokunin)
  --fleet-root  fleet root holding shokunin.conf + MANIFEST.json + lanes
  --check       report state only (minted / not minted / incomplete)
  --dry-run     run preflight and print planned changes; writes nothing
  -h, --help    print this help

Exit: 0 minted, already minted, or dry-run would succeed; 1 refused or failed;
      2 usage error; 3 (--check) not minted, or minted dir without its conf row.
EOF
}

die() { echo "ERROR: $*" >&2; exit 1; }
die_usage() { echo "ERROR: $*" >&2; exit 2; }
usage_error() { echo "ERROR: $*" >&2; usage >&2; exit 2; }

ID=""; DOMAIN=""; FLEET_ROOT=""
ID_SET=0; DOMAIN_SET=0; FLEET_SET=0
CHECK=0; DRY_RUN=0
if [ "$#" -eq 1 ] && { [ "$1" = "--help" ] || [ "$1" = "-h" ]; }; then
  usage; exit 0
fi
while [ "$#" -gt 0 ]; do
  case "$1" in
    --id)
      [ "$ID_SET" -eq 0 ] || usage_error "duplicate option: --id"
      if [ "$#" -lt 2 ] || [ -z "$2" ] || [[ "$2" == --* ]]; then
        usage_error "option requires a value: --id"
      fi
      ID=$2; ID_SET=1; shift 2 ;;
    --domain)
      [ "$DOMAIN_SET" -eq 0 ] || usage_error "duplicate option: --domain"
      if [ "$#" -lt 2 ] || [ -z "$2" ] || [[ "$2" == --* ]]; then
        usage_error "option requires a value: --domain"
      fi
      DOMAIN=$2; DOMAIN_SET=1; shift 2 ;;
    --fleet-root)
      [ "$FLEET_SET" -eq 0 ] || usage_error "duplicate option: --fleet-root"
      if [ "$#" -lt 2 ] || [ -z "$2" ] || [[ "$2" == --* ]]; then
        usage_error "option requires a value: --fleet-root"
      fi
      FLEET_ROOT=$2; FLEET_SET=1; shift 2 ;;
    --check)
      [ "$CHECK" -eq 0 ] || usage_error "duplicate option: --check"
      CHECK=1; shift ;;
    --dry-run)
      [ "$DRY_RUN" -eq 0 ] || usage_error "duplicate option: --dry-run"
      DRY_RUN=1; shift ;;
    --help|-h) usage_error "$1 cannot be combined with other arguments" ;;
    --*) usage_error "unknown option: $1" ;;
    *) usage_error "unexpected argument: $1" ;;
  esac
done
if [ "$ID_SET" -eq 0 ] || [ "$DOMAIN_SET" -eq 0 ] || [ "$FLEET_SET" -eq 0 ]; then
  usage_error "missing required option: --id, --domain and --fleet-root are required"
fi
if [ "$CHECK" -eq 1 ] && [ "$DRY_RUN" -eq 1 ]; then
  usage_error "--check and --dry-run cannot be combined"
fi

# --- validate ----------------------------------------------------------------
[[ "$ID" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die_usage "id must match ^[a-z0-9]+(-[a-z0-9]+)*$: $ID"
case "$DOMAIN" in
  *[[:cntrl:]]*) die_usage "domain must not contain control characters or newlines" ;;
esac
# The commit subject and the conf reader both drop surrounding blanks.
DOMAIN=${DOMAIN#"${DOMAIN%%[![:space:]]*}"}; DOMAIN=${DOMAIN%"${DOMAIN##*[![:space:]]}"}
[ -n "$DOMAIN" ] || die_usage "domain must not be blank"
[ -d "$FLEET_ROOT" ] || die "fleet root not found: $FLEET_ROOT"

CONF="$FLEET_ROOT/shokunin.conf"
REPO="${ID}-shokunin"
LANE_DIR="$FLEET_ROOT/$REPO"
ID_RE="^[[:space:]]*(LANES=[\"'])?[[:space:]]*${ID}[[:space:]]*[|]"

STAGING=""; CONF_TMP=""
cleanup() {
  [ -z "$STAGING" ] || rm -rf -- "$STAGING" || true
  [ -z "$CONF_TMP" ] || rm -f -- "$CONF_TMP" || true
}
trap cleanup EXIT

LOCKFD=""
exec {LOCKFD}<"$FLEET_ROOT" || die "cannot open lock on fleet root: $FLEET_ROOT"
flock -w 30 "$LOCKFD" || die "timed out waiting for fleet lock: $FLEET_ROOT"
[ -f "$CONF" ] || die "roster config not found: $CONF"

gitc() { git "$@" {LOCKFD}>&-; }

dir_minted_by_us() {
  [ -d "$LANE_DIR" ] || return 1
  [ -d "$LANE_DIR/.git" ] || return 1
  local email roots subject
  email=$(gitc -C "$LANE_DIR" config --local --get user.email 2>/dev/null) || return 1
  [ "$email" = "${ID}@shokunin.local" ] || return 1
  roots=$(gitc -C "$LANE_DIR" rev-list --max-parents=0 HEAD 2>/dev/null) || return 1
  [ -n "$roots" ] || return 1
  [[ "$roots" != *$'\n'* ]] || return 1
  subject=$(gitc -C "$LANE_DIR" show -s --format=%s "$roots" 2>/dev/null) || return 1
  [ "$subject" = "mint: seed ${REPO} (${DOMAIN})" ] || return 1
}

# --- evaluate state under the lock -------------------------------------------
is_minted=0
if [ -e "$LANE_DIR" ] || [ -L "$LANE_DIR" ]; then
  dir_minted_by_us || die "lane dir exists but was not minted by this command for this domain: $LANE_DIR"
  is_minted=1
fi

row_present=0
while IFS= read -r line || [ -n "$line" ]; do
  if [[ "$line" =~ $ID_RE ]]; then
    rest=${line#"${BASH_REMATCH[0]}"}
    repo_part=${rest%%|*}
    repo_part=${repo_part#"${repo_part%%[![:space:]]*}"}
    repo_part=${repo_part%"${repo_part##*[![:space:]]}"}
    [ "$repo_part" = "$REPO" ] || die "conf row for '$ID' names another repo: $repo_part"
    row_present=1
  fi
done < "$CONF"

if [ "$is_minted" -eq 1 ] && [ "$row_present" -eq 1 ]; then
  if [ "$CHECK" -eq 1 ]; then
    echo "minted $LANE_DIR"
  else
    echo "already minted $LANE_DIR"
  fi
  exit 0
fi
if [ "$is_minted" -eq 0 ] && [ "$row_present" -eq 1 ]; then
  die "id '$ID' already present in $CONF"
fi
if [ "$CHECK" -eq 1 ]; then
  if [ "$is_minted" -eq 1 ]; then
    echo "incomplete: $LANE_DIR exists without its conf row"
  else
    echo "not minted: $ID"
  fi
  exit 3
fi

# --- register lane in shokunin.conf (LANES pipe-table row) --------------------
# The watchdog sources the conf: escape the domain so it stays data.
DOMAIN_CONF=$(printf '%s' "$DOMAIN" | sed -e 's/[\\"$`]/\\&/g')
print_row_block() {
  printf '\n# minted %s by mint-agent.sh\n' "$(date -Is)"
  # shellcheck disable=SC2016  # emit literal $LANES for expansion by the sourced conf
  printf 'LANES="$LANES\n%s|%s|%s"\n' "$ID" "$REPO" "$DOMAIN_CONF"
}

append_conf_row() {
  local real tmp
  real=$(realpath -- "$CONF") || return 1
  tmp="${real}.tmp.$$"
  CONF_TMP=$tmp
  cp -p -- "$real" "$tmp" || return 1
  print_row_block >> "$tmp" || return 1
  mv -fT -- "$tmp" "$real" || return 1
  CONF_TMP=""
}

probation_checklist() {
  cat <<EOF

Probation (shonen) checklist for ${REPO}:
  [ ] MINT.md names the cause, demand instances + evidence pointers, rejected roster fit, domain boundary
  [ ] round 1: verified 1–3-claim round + frontier step (source census, mistake lesson, sourced claim)
  [ ] round 2: verified 1–3-claim round + frontier step
  [ ] round 3: verified 1–3-claim round + frontier step
  [ ] probation recorded as a MANIFEST.json rounds[] entry of type "mint" — NO roster row before this
  [ ] every SHONEN.md box checked by a NAMED NON-AUTHOR verifier ([x] <verifier-id> + evidence pointer); self-marks are [~]
Only the operator adds the MANIFEST.json roster row after probation completes.
EOF
}

# --- finish an interrupted mint: dir present, row missing ---------------------
if [ "$is_minted" -eq 1 ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'would append to %s:\n' "$CONF"
    print_row_block
    exit 0
  fi
  append_conf_row || die "failed to update $CONF"
  echo "minted $LANE_DIR (seed commit: $(gitc -C "$LANE_DIR" rev-parse --short HEAD))"
  probation_checklist
  exit 0
fi

# --- fresh mint: preflight ----------------------------------------------------
[ -d "$TEMPLATES" ] || die "seed kit not found: $TEMPLATES"
kit_files=$(find "$TEMPLATES" -maxdepth 1 -type f | wc -l)
[ "$kit_files" -gt 0 ] || die "seed kit is empty: $TEMPLATES"
if [ -f "$FLEET_ROOT/MANIFEST.json" ] && grep -q "\"$ID\"" "$FLEET_ROOT/MANIFEST.json"; then
  die "id '$ID' already present in MANIFEST.json roster"
fi
if grep -qF -- "$DOMAIN" "$CONF"; then
  echo "WARN: domain '$DOMAIN' already appears in $CONF — contested scope needs an integrator ruling" >&2
fi

if [ "$DRY_RUN" -eq 1 ]; then
  printf 'would create %s:\n' "$LANE_DIR"
  find "$TEMPLATES" -type f -printf '  %P\n' | LC_ALL=C sort
  printf 'would append to %s:\n' "$CONF"
  print_row_block
  exit 0
fi

# --- fresh mint: build in staging, move into place, then add the row ----------
STAGING="$FLEET_ROOT/.${REPO}.mint-staging"
rm -rf -- "$STAGING"
mkdir -p -- "$STAGING"
cp -R "$TEMPLATES/." "$STAGING/"
dom_esc=$(printf '%s' "$DOMAIN" | sed -e 's/[\\&|/]/\\&/g')
today=$(date +%F)
find "$STAGING" -type f -exec sed -i \
  -e "s/{{LANE}}/$ID/g" -e "s/{{DOMAIN}}/$dom_esc/g" \
  -e "s/<name>/$ID/g" -e "s/<lane>/$ID/g" \
  -e "s/<DOMAIN>/$dom_esc/g" -e "s/<YYYY-MM-DD>/$today/g" {} +
gitc -C "$STAGING" init -q
gitc -C "$STAGING" config user.name "${REPO}"
gitc -C "$STAGING" config user.email "${ID}@shokunin.local"
gitc -C "$STAGING" add -A
gitc -C "$STAGING" commit -q -m "mint: seed ${REPO} (${DOMAIN})"
mv -T -- "$STAGING" "$LANE_DIR"
STAGING=""
append_conf_row || die "failed to update $CONF"

echo "minted $LANE_DIR (seed commit: $(gitc -C "$LANE_DIR" rev-parse --short HEAD))"
probation_checklist
