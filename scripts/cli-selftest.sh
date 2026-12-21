#!/usr/bin/env bash
# cli-selftest.sh — sandboxed tests of the plugin's command-line tools: argument
# errors, mint-agent idempotence and conf safety, watchdog round advancement and
# census --out. Census rules have their own `sources-census.sh selftest`.
# Works in a temporary directory only. Exit: 0 ok · 2 usage · 3 a test failed.
set -u

if [ "$#" -gt 0 ]; then
  case "$*" in
    --help|-h) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "ERROR: cli-selftest.sh takes no arguments" >&2; exit 2 ;;
  esac
fi

REPO=$(realpath -- "$(dirname -- "$0")/..")
MINT="$REPO/scripts/mint-agent.sh"
CENSUS="$REPO/scripts/sources-census.sh"
WATCHDOG="$REPO/scripts/shokunin-watchdog.sh"
base=${TMPDIR:-${XDG_CACHE_HOME:-$HOME/.cache}/kimi-shokunin}
mkdir -p -- "$base" && T=$(mktemp -d "$base/cli-selftest.XXXXXX") || exit 3

cleanup() {
  local f pid
  for f in "$T"/*/.ufo/state/*.mission; do
    [ -f "$f" ] || continue
    pid=$(cat "$f")
    if tr '\0' '\n' 2>/dev/null < "/proc/$pid/environ" | grep -q '^SHOKUNIN_LANE='; then
      kill -KILL -- "-$pid" 2>/dev/null
    fi
  done
  rm -rf -- "$T"
}
trap cleanup EXIT

fail=0
ok() { # <label> <cmd...> — the command must succeed
  local label=$1; shift
  if "$@"; then printf 'killed\t%s\n' "$label"
  else printf 'SURVIVED\t%s\n' "$label"; fail=1; fi
}
exits() { # <label> <expected-exit> <cmd...> — output kept in $T/out and $T/err
  local label=$1 want=$2 rc; shift 2
  timeout 20 "$@" > "$T/out" 2> "$T/err"; rc=$?
  if [ "$rc" = "$want" ]; then printf 'killed\t%s\n' "$label"
  else printf 'SURVIVED\t%s (exit %s, want %s)\n' "$label" "$rc" "$want"; fail=1; fi
}
usage_error() { # <label> <cmd...> — exit 2, one ERROR line, nothing on stdout
  local label=$1; shift
  exits "$label" 2 "$@"
  ok "$label-message" test "$(grep -c '^ERROR: ' "$T/err")" = 1 -a ! -s "$T/out"
}
snapshot() { (cd "$1" && find . -printf '%p %y %m %T@ %s\n' | LC_ALL=C sort); }
new_fleet() { mkdir -p "$1" && printf 'LANES=""\n' > "$1/shokunin.conf"; }

# ------------------------------------------------------------ arguments -----
F="$T/args"; new_fleet "$F"
usage_error install-unknown     "$REPO/install.sh" --bogus
usage_error install-help-extra  "$REPO/install.sh" --help --bogus
usage_error mint-no-arguments   "$MINT"
usage_error mint-unknown        "$MINT" --bogus
usage_error mint-duplicate      "$MINT" --id a --id b --domain d --fleet-root "$F"
usage_error mint-valueless      "$MINT" --id
usage_error mint-option-as-value "$MINT" --id --domain d --fleet-root "$F"
usage_error mint-help-extra     "$MINT" --help extra
usage_error mint-two-modes      "$MINT" --check --dry-run --id a --domain d --fleet-root "$F"
usage_error mint-bad-id         "$MINT" --id A_b --domain d --fleet-root "$F"
usage_error mint-newline-domain "$MINT" --id a --domain $'d\ne' --fleet-root "$F"
usage_error watchdog-unknown    "$WATCHDOG" --bogus
usage_error watchdog-help-extra "$WATCHDOG" --help extra
usage_error watchdog-duplicate  "$WATCHDOG" --check --check
usage_error census-unknown      "$CENSUS" --bogus
usage_error census-duplicate    "$CENSUS" --root "$F" --root "$F"
usage_error census-two-modes    "$CENSUS" validate census --root "$F"
usage_error census-same-lane    "$CENSUS" validate --root "$F" a a
usage_error census-valueless    "$CENSUS" --out --verbose
usage_error census-file-and-lane "$CENSUS" validate --file "$F/shokunin.conf" a
usage_error census-selftest-extra "$CENSUS" selftest extra
usage_error census-missing-conf "$CENSUS" --root "$T"
ok mint-usage-errors-write-nothing test "$(ls -A "$F")" = shokunin.conf
exits watchdog-help-without-conf 0 env SHOKUNIN_CONF="$T/none" "$WATCHDOG" --help

# ----------------------------------------------------------------- mint -----
F="$T/fleet"; new_fleet "$F"; chmod 640 "$F/shokunin.conf"
mint=("$MINT" --fleet-root "$F")
before=$(snapshot "$F")
exits mint-dry-run 0 "${mint[@]}" --dry-run --id demo --domain 'rust embedded'
exits mint-check-absent 3 "${mint[@]}" --check --id demo --domain 'rust embedded'
ok mint-dry-run-writes-nothing test "$before" = "$(snapshot "$F")"
exits mint-fresh 0 "${mint[@]}" --id demo --domain 'rust embedded'
ok mint-seed-commit test "$(git -C "$F/demo-shokunin" log --format='%s|%ae')" \
  = 'mint: seed demo-shokunin (rust embedded)|demo@shokunin.local'
ok mint-no-leftovers test "$(find "$F" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort)" \
  = $'demo-shokunin\nshokunin.conf'
ok mint-conf-mode-kept test "$(stat -c %a "$F/shokunin.conf")" = 640
ok mint-registry-valid "$CENSUS" validate --root "$F" --out "$T/census.out" demo
before=$(snapshot "$F")
exits mint-repeat 0 "${mint[@]}" --id demo --domain 'rust embedded'
exits mint-check-present 0 "${mint[@]}" --check --id demo --domain 'rust embedded'
exits mint-other-domain-refused 1 "${mint[@]}" --id demo --domain 'other'
ok mint-repeat-writes-nothing test "$before" = "$(snapshot "$F")"
printf 'LANES=""\n' > "$F/shokunin.conf"
exits mint-check-interrupted 3 "${mint[@]}" --check --id demo --domain 'rust embedded'
exits mint-finishes-interrupted 0 "${mint[@]}" --id demo --domain 'rust embedded'
ok mint-one-row test "$(grep -c '^demo|demo-shokunin|' "$F/shokunin.conf")" = 1
mkdir "$F/foreign-shokunin"
exits mint-foreign-dir-refused 1 "${mint[@]}" --id foreign --domain d
ok mint-foreign-dir-untouched test -z "$(ls -A "$F/foreign-shokunin")"
exits mint-id-word-in-other-axes 0 "${mint[@]}" --id rust --domain 'compilers'
# shellcheck disable=SC2016  # the domain must stay literal
hostile='x $(touch PWNED) "q" `touch PWNED` \ & | $HOME'
exits mint-hostile-domain 0 "${mint[@]}" --id hostile --domain "$hostile"
# shellcheck disable=SC2016  # expands in the inner shell
row=$(cd "$T" && bash -c '. "$1"; printf %s "$LANES"' _ "$F/shokunin.conf" | grep '^hostile|')
ok mint-domain-is-data test "$row" = "hostile|hostile-shokunin|$hostile" -a ! -e "$T/PWNED"
"${mint[@]}" --id par-a --domain a > /dev/null 2>&1 & p1=$!
"${mint[@]}" --id par-b --domain b > /dev/null 2>&1 & p2=$!
wait "$p1"; wait "$p2"
ok mint-concurrent-rows-kept test "$(grep -c '^par-[ab]|' "$F/shokunin.conf")" = 2

# --------------------------------------------------------------- census -----
printf 'old\n' > "$T/link-target"; ln -s link-target "$T/link"
SOURCES_CENSUS_SELFTEST_BAD_GAWK=1 exits census-failed-run 2 \
  "$CENSUS" validate --root "$F" --out "$T/link" demo
ok census-failure-keeps-old-out test "$(cat "$T/link")" = old
exits census-out 0 "$CENSUS" validate --root "$F" --out "$T/link" demo
ok census-out-replaced test "$(cut -f1,2 "$T/link")" = $'demo\tok' -a -L "$T/link"
ok census-no-leftovers test -z "$(find "$T" -maxdepth 1 -name '*.tmp.*')"

# ------------------------------------------------------------- watchdog -----
cat > "$T/agent" <<'EOF'
#!/usr/bin/env bash
[ "$PWD" = "$1" ] && [ -s "$2" ] || exit 1
printf '## SHONEN\nround %s of %s, %s\n' "$SHOKUNIN_ROUND" "$SHOKUNIN_LANE" "$PWD" \
  > "$SHOKUNIN_ROOT/.ufo/reports/round-$SHOKUNIN_ROUND/$SHOKUNIN_LANE.md"
EOF
chmod +x "$T/agent"
drive() { # <label> <fleet dir> <launcher conf line>
  local label=$1 W=$2
  mkdir -p "$W/templates" "$W/demo-shokunin"
  cp "$REPO/templates/round-prompt.md" "$W/templates/"
  printf '%s\n' 'TICK_SECONDS=1' 'ROUND_CAP=2' 'MIN_REPORT_BYTES=20' \
    'LANES="demo|demo-shokunin|speed & a/b"' "$3" > "$W/shokunin.conf"
  exits "$label-check" 0 env SHOKUNIN_ROOT="$W" "$WATCHDOG" --check
  ok "$label-check-output" test "$(cat "$T/out")" = $'demo\t1\t'"$W/demo-shokunin" -a ! -e "$W/.ufo"
  SHOKUNIN_ROOT="$W" timeout 4 "$WATCHDOG" > /dev/null 2>&1
  ok "$label-advances" test "$(cat "$W/.ufo/state/demo.round")" = 2
  ok "$label-reports" test -s "$W/.ufo/reports/round-2/demo.md"
  ok "$label-prompt-literal-axes" grep -qF 'speed & a/b' "$W/.ufo/prompts/demo-round-2.md"
  ok "$label-no-leftovers" test -z "$(find "$W/.ufo" -name '*.tmp.*')"
}
drive watchdog-argv "$T/fleet \$(argv) \"q\"" "SUBSTRATE_CMD=('$T/agent' %C %P)"
drive watchdog-cmd "$T/fleet cmd" "SUBSTRATE_CMD='\"$T/agent\" \"%C\" \"%P\"'"
W="$T/fleet \$(cmd)"
mkdir -p "$W/templates" "$W/demo-shokunin"
cp "$REPO/templates/round-prompt.md" "$W/templates/"
cp "$T/fleet cmd/shokunin.conf" "$W/"
SHOKUNIN_ROOT="$W" timeout 2 "$WATCHDOG" > /dev/null 2>&1
ok watchdog-cmd-unsafe-path-refused grep -q 'launch-fail demo round=1' "$W/.ufo/watchdog.log"
ok watchdog-cmd-unsafe-path-not-run test ! -e "$W/.ufo/state/demo.mission"

if [ "$fail" = 0 ]; then echo "selftest ok"; else echo "selftest FAILED" >&2; exit 3; fi
