#!/usr/bin/env bash
set -euo pipefail

CONFIG="config/repos.yml"
BACKUP_REPO="${GITHUB_REPOSITORY:-}"
TOKEN="${GITHUB_TOKEN:-}"
BACKUP_URL="https://x-access-token:${TOKEN}@github.com/${BACKUP_REPO}.git"

log() { echo "[backup] $*"; }

[ -n "$BACKUP_REPO" ] || { echo "[backup] ERROR: GITHUB_REPOSITORY not set"; exit 1; }
[ -n "$TOKEN" ]       || { echo "[backup] ERROR: GITHUB_TOKEN not set"; exit 1; }
[ -f "$CONFIG" ]      || { echo "[backup] ERROR: missing $CONFIG"; exit 1; }

sync_repo() (
  set -euo pipefail
  local name="$1" source="$2"
  local upstream dest oid ref target old archive saved fetched tmp
  local -A current=() changes=()

  log "== $name <= $source"
  if ! upstream=$(git ls-remote --refs --heads --tags "$source"); then
    log "ERROR: upstream unavailable; backup untouched"
    return 1
  fi
  dest=$(git ls-remote --refs "$BACKUP_URL") || return 1

  while IFS=$'\t' read -r oid ref; do
    [[ -n "$ref" ]] && current["$ref"]="$oid"
  done <<< "$dest"

  while IFS=$'\t' read -r oid ref; do
    case "$ref" in
      refs/heads/*) target="refs/heads/upstream/$name/${ref#refs/heads/}" ;;
      refs/tags/*)  target="refs/tags/upstream/$name/${ref#refs/tags/}" ;;
      *) continue ;;
    esac
    if [[ "${current[$target]-}" != "$oid" ]]; then
      changes["$ref"]="$oid"
    fi
  done <<< "$upstream"

  if (( ${#changes[@]} == 0 )); then
    log "no changes, skipped"
    return 0
  fi

  tmp=$(mktemp -d)
  trap 'rm -rf -- "$tmp"' EXIT
  git clone --mirror "$source" "$tmp/mirror.git"
  cd "$tmp/mirror.git"

  for ref in "${!changes[@]}"; do
    oid="${changes[$ref]}"
    if [[ "$(git rev-parse --verify "$ref")" != "$oid" ]]; then
      log "ERROR: upstream changed during this run: $ref"
      return 1
    fi
    case "$ref" in
      refs/heads/*) target="refs/heads/upstream/$name/${ref#refs/heads/}" ;;
      refs/tags/*)  target="refs/tags/upstream/$name/${ref#refs/tags/}" ;;
    esac
    old="${current[$target]-}"
    if [[ -n "$old" ]]; then
      archive="refs/tags/archive/$name/$old"
      saved=$(git ls-remote --refs "$BACKUP_URL" "$archive" |
        awk -v ref="$archive" '$2 == ref {print $1}')
      if [[ -z "$saved" ]]; then
        git fetch --no-tags "$BACKUP_URL" "$target"
        fetched=$(git rev-parse --verify FETCH_HEAD)
        if [[ "$fetched" != "$old" ]]; then
          log "ERROR: destination changed during this run: $target"
          return 1
        fi
        git push --force-with-lease="$archive:" "$BACKUP_URL" "$old:$archive"
        saved=$(git ls-remote --refs "$BACKUP_URL" "$archive" |
          awk -v ref="$archive" '$2 == ref {print $1}')
      fi
      if [[ "$saved" != "$old" ]]; then
        log "ERROR: archive verification failed: $archive"
        return 1
      fi
      log "archived $old -> $archive"
    fi
    git push --force-with-lease="$target:$old" "$BACKUP_URL" "$oid:$target"
    log "synced $target -> $oid"
  done
)

parse_config() {
  awk '
    /^[[:space:]]*-[[:space:]]*name:/   { name=$3 }
    /^[[:space:]]*source:/              { if (name != "") print name "\t" $2; name="" }
  ' "$CONFIG"
}

ran_any=0
while IFS=$'\t' read -r name source; do
  [ -n "$name" ] || continue
  sync_repo "$name" "$source"
  ran_any=1
done < <(parse_config)

if [ "$ran_any" -eq 1 ]; then
  log "done"
else
  log "no repositories configured in $CONFIG"
  exit 1
fi
