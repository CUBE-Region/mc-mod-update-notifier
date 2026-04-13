#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_FILE="${STATE_FILE:-$ROOT_DIR/state/releases.json}"
DISCORD_WEBHOOK_URL="${DISCORD_WEBHOOK_URL:-}"
DRY_RUN="${DRY_RUN:-false}"
NOTIFY_ON_FIRST_RUN="${NOTIFY_ON_FIRST_RUN:-true}"

readonly MINIATURIA_URL="https://miniaturia.club/mt1122"
readonly COCRICOT_URL="https://cocricot.pics/ja/download"
readonly COCRICOT_BASE_URL="https://cocricot.pics"
readonly -a TRACKED_KEYS=("miniaturia_mt1122" "cocricot_1122")

is_true() {
  case "${1,,}" in
    1|true|yes|on) return 0 ;;
    *) return 1 ;;
  esac
}

require_command() {
  local command_name="$1"

  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "Missing required command: $command_name" >&2
    exit 1
  fi
}

fetch_html() {
  local url="$1"

  curl \
    --fail \
    --location \
    --silent \
    --show-error \
    --retry 3 \
    --retry-delay 2 \
    "$url"
}

absolute_url() {
  local base_url="$1"
  local value="$2"

  case "$value" in
    http://*|https://*)
      printf '%s\n' "$value"
      ;;
    /*)
      printf '%s%s\n' "$base_url" "$value"
      ;;
    *)
      printf '%s/%s\n' "$base_url" "$value"
      ;;
  esac
}

extract_miniaturia_release() {
  local html="$1"
  local raw_match
  local -a parts
  local release_url version release_date

  if ! raw_match="$(
    printf '%s' "$html" | perl -0ne '
      if (
        m{<a id="terms1"[^>]*href="([^"]+)"[^>]*>.*?<span>\s*MiniaTuria 1\.12\.2 (v[^<\s]+)\s*</span>\s*<time datetime="([^"]+)"}s
      ) {
        print "$1\n$2\n$3\n";
      } else {
        exit 1;
      }
    '
  )"; then
    echo "Failed to parse MiniaTuria 1.12.2 release info." >&2
    exit 1
  fi

  mapfile -t parts < <(printf '%s\n' "$raw_match")
  release_url="${parts[0]}"
  version="${parts[1]}"
  release_date="${parts[2]}"

  jq -n \
    --arg label "MiniaTuria Mod 1.12.2" \
    --arg version "$version" \
    --arg date "$release_date" \
    --arg page_url "$MINIATURIA_URL" \
    --arg release_url "$release_url" \
    --arg notify_url "$MINIATURIA_URL" \
    '{
      label: $label,
      version: $version,
      date: $date,
      page_url: $page_url,
      release_url: $release_url,
      notify_url: $notify_url
    }'
}

extract_cocricot_release() {
  local html="$1"
  local raw_match
  local -a parts
  local release_path release_url version

  if ! raw_match="$(
    printf '%s' "$html" | perl -0ne '
      if (
        m{<h2 class="title common-max">1\.12\.2<span>Java Edition</span></h2>\s*<div class="common-max common-padding">\s*<a class="common-button download" href="([^"]+)"><span>Resourcepack & MOD.*?<span class="ver">(v[^<]+)</span>}s
      ) {
        print "$1\n$2\n";
      } else {
        exit 1;
      }
    '
  )"; then
    echo "Failed to parse cocricot 1.12.2 release info." >&2
    exit 1
  fi

  mapfile -t parts < <(printf '%s\n' "$raw_match")
  release_path="${parts[0]}"
  version="${parts[1]}"
  release_url="$(absolute_url "$COCRICOT_BASE_URL" "$release_path")"

  jq -n \
    --arg label "cocricot 1.12.2" \
    --arg version "$version" \
    --arg page_url "$COCRICOT_URL" \
    --arg release_url "$release_url" \
    --arg notify_url "$release_url" \
    '{
      label: $label,
      version: $version,
      page_url: $page_url,
      release_url: $release_url,
      notify_url: $notify_url
    }'
}

build_state_file() {
  local output_file="$1"
  local miniaturia_json="$2"
  local cocricot_json="$3"

  jq -n \
    --argjson miniaturia "$miniaturia_json" \
    --argjson cocricot "$cocricot_json" \
    '{
      sources: {
        miniaturia_mt1122: $miniaturia,
        cocricot_1122: $cocricot
      }
    }' | jq -S . >"$output_file"
}

state_is_initialized() {
  local state_file="$1"
  local source_key

  if [[ ! -f "$state_file" ]]; then
    return 1
  fi

  jq -e . "$state_file" >/dev/null 2>&1

  for source_key in "${TRACKED_KEYS[@]}"; do
    if ! jq -e --arg key "$source_key" '.sources[$key]' "$state_file" >/dev/null 2>&1; then
      return 1
    fi
  done

  return 0
}

state_differs() {
  local current_file="$1"
  local next_file="$2"
  local current_json next_json

  if [[ ! -f "$current_file" ]]; then
    return 0
  fi

  current_json="$(jq -cS . "$current_file")"
  next_json="$(jq -cS . "$next_file")"

  [[ "$current_json" != "$next_json" ]]
}

source_signature() {
  local state_file="$1"
  local source_key="$2"

  jq -r \
    --arg key "$source_key" \
    '.sources[$key] | [ .version, (.date // ""), (.release_url // "") ] | @tsv' \
    "$state_file"
}

build_notification_message() {
  local current_state_file="$1"
  local next_state_file="$2"
  shift 2

  {
    printf 'Minecraft 1.12.2 release update detected\n\n'

    local source_key label old_version new_version new_date notify_url
    for source_key in "$@"; do
      label="$(jq -r --arg key "$source_key" '.sources[$key].label' "$next_state_file")"
      old_version="$(jq -r --arg key "$source_key" '.sources[$key].version // "unknown"' "$current_state_file" 2>/dev/null || printf 'unknown')"
      new_version="$(jq -r --arg key "$source_key" '.sources[$key].version' "$next_state_file")"
      new_date="$(jq -r --arg key "$source_key" '.sources[$key].date // empty' "$next_state_file")"
      notify_url="$(jq -r --arg key "$source_key" '.sources[$key].notify_url // .sources[$key].release_url // .sources[$key].page_url' "$next_state_file")"

      printf -- '- %s: `%s` -> `%s`' "$label" "$old_version" "$new_version"
      if [[ -n "$new_date" ]]; then
        printf ' (%s)' "$new_date"
      fi
      printf '\n%s\n\n' "$notify_url"
    done
  } | sed '$d'
}

send_discord_notification() {
  local message="$1"

  if [[ -z "$DISCORD_WEBHOOK_URL" ]]; then
    echo "DISCORD_WEBHOOK_URL is required to send Discord notifications." >&2
    exit 1
  fi

  curl \
    --fail \
    --silent \
    --show-error \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg content "$message" '{content: $content}')" \
    "$DISCORD_WEBHOOK_URL" >/dev/null
}

write_state() {
  local next_file="$1"

  mkdir -p "$(dirname "$STATE_FILE")"
  cp "$next_file" "$STATE_FILE"
}

main() {
  local tmp_dir miniaturia_html cocricot_html miniaturia_json cocricot_json
  local next_state_file initialized
  local -a changed_keys=()
  local source_key notification_message

  require_command curl
  require_command jq
  require_command perl

  tmp_dir="$(mktemp -d)"
  trap "rm -rf -- '$tmp_dir'" EXIT
  next_state_file="$tmp_dir/releases.json"

  miniaturia_html="$(fetch_html "$MINIATURIA_URL")"
  cocricot_html="$(fetch_html "$COCRICOT_URL")"
  miniaturia_json="$(extract_miniaturia_release "$miniaturia_html")"
  cocricot_json="$(extract_cocricot_release "$cocricot_html")"

  build_state_file "$next_state_file" "$miniaturia_json" "$cocricot_json"

  if state_is_initialized "$STATE_FILE"; then
    initialized=true
  else
    initialized=false
  fi

  if ! is_true "$initialized"; then
    echo "Initializing release state."
    if is_true "$NOTIFY_ON_FIRST_RUN"; then
      changed_keys=("${TRACKED_KEYS[@]}")
    else
      if ! is_true "$DRY_RUN" && state_differs "$STATE_FILE" "$next_state_file"; then
        write_state "$next_state_file"
      fi
      if is_true "$DRY_RUN"; then
        echo "State initialization skipped because DRY_RUN=true."
      else
        echo "State initialized without notification."
      fi
      exit 0
    fi
  else
    for source_key in "${TRACKED_KEYS[@]}"; do
      if [[ "$(source_signature "$STATE_FILE" "$source_key")" != "$(source_signature "$next_state_file" "$source_key")" ]]; then
        changed_keys+=("$source_key")
      fi
    done
  fi

  if (( ${#changed_keys[@]} == 0 )); then
    echo "No release updates detected."
    exit 0
  fi

  notification_message="$(build_notification_message "$STATE_FILE" "$next_state_file" "${changed_keys[@]}")"

  if is_true "$DRY_RUN"; then
    printf '%s\n' "$notification_message"
    exit 0
  fi

  send_discord_notification "$notification_message"

  if state_differs "$STATE_FILE" "$next_state_file"; then
    write_state "$next_state_file"
  fi

  echo "Notification sent and state updated."
}

main "$@"
