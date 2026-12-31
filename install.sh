#!/usr/bin/env bash
# kimi-shokunin plugin installer — sanity checks + install instructions.
# Does NOT install the plugin itself; use Kimi Code CLI (see below).
set -eu
STAGE_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
usage() {
  cat <<'EOF'
Usage: install.sh [--help]
Sanity-checks the plugin tree (required files, mint-kit shape, script syntax,
manifest JSON) and gawk, then prints the install instructions. Does not modify
host config. Exit: 0 all checks passed, 1 a check failed, 2 usage error.
  /plugins install https://github.com/VeigaPunk/kimi-shokunin
  /reload
Local dev: /plugins install /path/to/kimi-shokunin, then /reload.
EOF
}

if [ "$#" -gt 0 ]; then
  case "$1" in
    --help|-h)
      [ "$#" -eq 1 ] || { echo "ERROR: $1 takes no other arguments" >&2; usage >&2; exit 2; }
      usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
fi
fail() { echo "ERROR: $*" >&2; exit 1; }
echo "[kimi-shokunin] Sanity checks"
# protocol/ + templates/ have their own owners; gate them here so a partial
# tree fails loudly before install.
for f in kimi.plugin.json README.md LICENSE .gitignore commands/shokunin.md \
         skills/shokunin/SKILL.md scripts/shokunin-watchdog.sh scripts/sources-census.sh \
         scripts/mint-agent.sh scripts/cli-selftest.sh templates/round-prompt.md templates/MANIFEST.schema.json \
         templates/shokunin.conf.example templates/mint/corpus/SOURCES.md; do
  [ -f "$STAGE_DIR/$f" ] || fail "missing required file: $f"
done
for f in scripts/fixtures/sources-census/root/shokunin.conf \
         scripts/fixtures/sources-census/root/a-shokunin/corpus/SOURCES.md \
         scripts/fixtures/sources-census/root/a-shokunin/corpus/knowledge/real.md \
         scripts/fixtures/sources-census/root/b-shokunin/corpus/SOURCES.md \
         scripts/fixtures/sources-census/root/c-shokunin/corpus/SOURCES.md \
         scripts/fixtures/sources-census/root/c-shokunin/corpus/knowledge/real.md \
         scripts/fixtures/sources-census/root/z-shokunin/corpus/SOURCES.md \
         scripts/fixtures/sources-census/injection-shokunin/corpus/SOURCES.md; do
  [ -f "$STAGE_DIR/$f" ] || fail "missing census selftest fixture: $f"
done
[ -d "$STAGE_DIR/templates/mint" ] || fail "missing dir: templates/mint"
kit_files=$(find "$STAGE_DIR/templates/mint" -maxdepth 1 -type f | wc -l)
[ "$kit_files" -eq 7 ] || fail "templates/mint must contain exactly 7 root files (found $kit_files)"
echo "[kimi-shokunin] required files OK (mint kit: 7 root files + corpus seeds; census fixtures OK)"
for s in scripts/shokunin-watchdog.sh scripts/sources-census.sh scripts/mint-agent.sh scripts/cli-selftest.sh; do
  bash -n "$STAGE_DIR/$s" || fail "$s failed bash -n"
done
echo "[kimi-shokunin] script syntax OK"
command -v gawk >/dev/null 2>&1 || fail "gawk (GNU awk) not found: scripts/sources-census.sh requires it"
echo "[kimi-shokunin] gawk OK"
if command -v python3 >/dev/null 2>&1; then
  python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$STAGE_DIR/kimi.plugin.json" \
    || fail "kimi.plugin.json is not valid JSON"
elif command -v node >/dev/null 2>&1; then
  node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$STAGE_DIR/kimi.plugin.json" \
    || fail "kimi.plugin.json is not valid JSON"
else
  fail "python3 or node required for the JSON check"
fi
echo "[kimi-shokunin] manifest JSON OK"
cat <<'EOF'
[kimi-shokunin] Install the plugin from Kimi Code CLI with:
  /plugins install https://github.com/VeigaPunk/kimi-shokunin
  /reload
[kimi-shokunin] Local dev: /plugins install /path/to/kimi-shokunin, then /reload
EOF
