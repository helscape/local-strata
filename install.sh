#!/usr/bin/env bash
# local-strata installer
# Copies Strata launch presets and launchers from this repository onto this machine.
# Usage: ./install.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRESETS="${HOME}/.config/strata/launch-presets"
BIN="${HOME}/.local/bin"

err() { printf 'error: %s\n' "$1" >&2; exit 1; }

command -v python3 >/dev/null 2>&1 || err "python3 is required to edit the preset JSON."

# Strata must already be installed.
STRATA=""
if command -v strata >/dev/null 2>&1; then
  STRATA="$(command -v strata)"
elif [ -x "${BIN}/strata" ]; then
  STRATA="${BIN}/strata"
fi
[ -n "$STRATA" ] || err "Strata was not found. Install Strata first, then run this installer again."

mkdir -p "$PRESETS" "$BIN"

# Discover model version directories: <family>/<version> that hold at least one *.json.
DIRS=()
LABELS=()
while IFS= read -r d; do
  has_json=0
  for f in "$d"/*.json; do [ -e "$f" ] && has_json=1 && break; done
  [ "$has_json" -eq 1 ] || continue
  rel="${d#"$REPO"/}"
  family="${rel%%/*}"
  version="${rel#*/}"
  first="$(ls "$d"/*.json | head -1)"
  label="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("model") or d.get("name") or "?")' "$first" 2>/dev/null || echo '?')"
  DIRS+=("$d")
  LABELS+=("${family}/${version}  [${label}]")
done < <(find "$REPO" -mindepth 2 -maxdepth 2 -type d | sort)

[ "${#DIRS[@]}" -gt 0 ] || err "No model configs found under ${REPO}."

echo "Models in this repository:"
for i in $(seq 1 "${#DIRS[@]}"); do
  printf '  %d) %s\n' "$i" "${LABELS[$((i-1))]}"
done
echo
read -r -p "Install which models? (comma-separated numbers, 'a' for all, empty to quit): " sel
[ -n "$sel" ] || { echo "Nothing selected."; exit 0; }

# Parse the selection into indices.
IDX=()
if [ "$sel" = "a" ] || [ "$sel" = "A" ]; then
  for i in $(seq 1 "${#DIRS[@]}"); do IDX+=("$i"); done
else
  IFS=',' read -ra parts <<< "$sel"
  for p in "${parts[@]}"; do
    p="${p// /}"
    [ -n "$p" ] || continue
    [[ "$p" =~ ^[0-9]+$ ]] || err "invalid selection: '$p'"
    [ "$p" -ge 1 ] && [ "$p" -le "${#DIRS[@]}" ] || err "selection $p is out of range"
    IDX+=("$p")
  done
fi
[ "${#IDX[@]}" -gt 0 ] || err "no models selected"

for k in "${IDX[@]}"; do
  d="${DIRS[$((k-1))]}"
  echo
  printf '== %s ==\n' "${LABELS[$((k-1))]}"
  read -r -p "Directory holding the Strata shards for this model: " mpath
  [ -n "$mpath" ] || err "a model directory is required"
  [ -d "$mpath" ] || err "not a directory: $mpath"
  mpath="${mpath%/}"

  # Install every preset config in this directory.
  for cfg in "$d"/*.json; do
    name="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("name","preset"))' "$cfg")"
    dest="${PRESETS}/${name}.json"
    python3 - "$cfg" "$dest" "$mpath" <<'PY'
import json, sys
src, dst, mpath = sys.argv[1:4]
d = json.load(open(src))
d["model_path"] = mpath
json.dump(d, open(dst, "w"), indent=2)
open(dst, "a").write("\n")
PY
    echo "  preset '${name}' -> ${dest}"
  done

  # Install launcher scripts: executable files and *.sh, skipping configs and docs.
  for f in "$d"/*; do
    base="$(basename "$f")"
    case "$base" in *.json|README*) continue ;; esac
    [ -f "$f" ] || continue
    if [ -x "$f" ] || [[ "$base" == *.sh ]]; then
      cp "$f" "${BIN}/${base}"
      chmod +x "${BIN}/${base}"
      echo "  launcher '${base}' -> ${BIN}/${base}"
    fi
  done
done

echo
echo "Installed. Start a model with its launcher, for example:"
echo "  llm-qwen"
echo "Then confirm it is loaded:"
echo "  curl -s http://127.0.0.1:6769/health"
