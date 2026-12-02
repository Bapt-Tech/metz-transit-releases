#!/usr/bin/env bash
# Mirrors published releases from the (private) source repo into this repo.
# Only release metadata and assets are copied - never source code.
#
# Env:
#   SRC_REPO      source repository, e.g. bapt-tech/lemetplanner   (required)
#   DST_REPO      this repository, e.g. bapt-tech/lemetplanner-releases (required)
#   SRC_TOKEN     token that can read releases of SRC_REPO         (required)
#   DST_TOKEN     token that can write releases of DST_REPO        (required)
#   KEEP_DEV      how many newest pre-release (dev) builds to keep (default 0 = mirror no dev builds)
#   DRY_RUN       1 = only print what would happen
set -euo pipefail

: "${SRC_REPO:?}" "${DST_REPO:?}" "${SRC_TOKEN:?}" "${DST_TOKEN:?}"
KEEP_DEV="${KEEP_DEV:-0}"
DRY_RUN="${DRY_RUN:-0}"
# Only assets whose name matches this regex are copied; anything else is skipped and removed from earlier copies.
# Default: the Windows, Linux and Android clients (stable and DEV names). The proxy and the web zip stay private.
INCLUDE_ASSETS="${INCLUDE_ASSETS:-^LeMetLive(-DEV)?(-linux-x64|\.apk|\.exe)$}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

src() { GH_TOKEN="$SRC_TOKEN" gh "$@"; }
dst() { GH_TOKEN="$DST_TOKEN" gh "$@"; }

# 1. Wanted releases from the source: published only (no drafts), all stable ones plus the newest KEEP_DEV dev builds.
src api --paginate "repos/$SRC_REPO/releases?per_page=100" --jq '.[]' | jq -s --argjson keep "$KEEP_DEV" '
  map(select(.draft == false)) as $all
  | ($all | map(select(.prerelease == false))) as $stable
  | ($all | map(select(.prerelease == true)) | sort_by(.published_at) | reverse | .[:$keep]) as $dev
  | ($stable + $dev) | sort_by(.published_at)' > "$WORK/wanted.json"

# 2. What this repo already has.
dst api --paginate "repos/$DST_REPO/releases?per_page=100" --jq '.[].tag_name' | sort > "$WORK/existing.txt"

newest_stable="$(jq -r 'map(select(.prerelease == false)) | last | .tag_name // empty' "$WORK/wanted.json")"

# 3. Create the missing ones, oldest first, so the newest stable one ends up as "latest".
jq -c '.[]' "$WORK/wanted.json" | while read -r rel; do
  tag="$(jq -r .tag_name <<<"$rel")"
  if grep -qxF -- "$tag" "$WORK/existing.txt"; then
    # Already mirrored. Refresh any public file whose content changed in the source (for example a release that was
    # rebuilt under the same tag), without touching the release itself. Files are compared by SHA-256 when both
    # sides report one, otherwise by size.
    dst api "repos/$DST_REPO/releases/tags/$tag" > "$WORK/dst-rel.json" 2>/dev/null || continue
    dir="$WORK/sync-$tag"; rm -rf "$dir"; mkdir -p "$dir"; changed=0
    while read -r asset; do
      aname="$(jq -r .name <<<"$asset")"
      [[ "$aname" =~ $INCLUDE_ASSETS ]] || continue
      src_digest="$(jq -r '.digest // ""' <<<"$asset")"; src_size="$(jq -r .size <<<"$asset")"
      dst_asset="$(jq -c --arg n "$aname" '.assets[] | select(.name == $n)' "$WORK/dst-rel.json")"
      if [ -n "$dst_asset" ]; then
        dst_digest="$(jq -r '.digest // ""' <<<"$dst_asset")"; dst_size="$(jq -r .size <<<"$dst_asset")"
        if [ -n "$src_digest" ] && [ -n "$dst_digest" ]; then [ "$src_digest" = "$dst_digest" ] && continue
        else [ "$src_size" = "$dst_size" ] && continue; fi
      fi
      echo "==> $tag: $aname changed in the source, refreshing the public copy"
      changed=1
      [ "$DRY_RUN" = "1" ] && continue
      src api -H "Accept: application/octet-stream" "repos/$SRC_REPO/releases/assets/$(jq -r .id <<<"$asset")" > "$dir/$aname"
    done < <(jq -c '.assets[]' <<<"$rel")
    if [ "$changed" = "1" ] && [ "$DRY_RUN" != "1" ]; then
      shopt -s nullglob
      dst release upload "$tag" "$dir"/* --clobber --repo "$DST_REPO"
    fi
    rm -rf "$dir"
    continue
  fi
  name="$(jq -r '.name // .tag_name' <<<"$rel")"
  pre="$(jq -r .prerelease <<<"$rel")"
  echo "==> mirroring $tag ($(jq '.assets | length' <<<"$rel") assets)"
  if [ "$DRY_RUN" = "1" ]; then continue; fi

  dir="$WORK/$tag"; mkdir -p "$dir/assets"
  # Release notes: drop any link that points at the private source repo (it would be a dead link here).
  jq -r '.body // ""' <<<"$rel" \
    | grep -viE "github\.com/${SRC_REPO}" > "$dir/notes.md" || true
  [ -s "$dir/notes.md" ] || echo "Release $tag." > "$dir/notes.md"

  # Assets are fetched by id so no GraphQL is needed.
  while read -r asset; do
    id="$(jq -r .id <<<"$asset")"; aname="$(jq -r .name <<<"$asset")"
    if [[ ! "$aname" =~ $INCLUDE_ASSETS ]]; then echo "    skipping $aname (not in the public file list)"; continue; fi
    echo "    downloading $aname"
    src api -H "Accept: application/octet-stream" "repos/$SRC_REPO/releases/assets/$id" > "$dir/assets/$aname"
  done < <(jq -c '.assets[]' <<<"$rel")

  flags=(--target main --title "$name" --notes-file "$dir/notes.md")
  if [ "$pre" = "true" ]; then flags+=(--prerelease --latest=false)
  elif [ "$tag" = "$newest_stable" ]; then flags+=(--latest)
  else flags+=(--latest=false); fi

  shopt -s nullglob
  dst release create "$tag" "${flags[@]}" --repo "$DST_REPO" "$dir"/assets/*
  rm -rf "$dir"
done

# 4. Prune dev builds beyond KEEP_DEV so the repo does not grow forever.
dst api --paginate "repos/$DST_REPO/releases?per_page=100" --jq '.[] | select(.prerelease == true) | "\(.published_at) \(.tag_name)"' \
  | sort -r | tail -n +"$((KEEP_DEV + 1))" | awk '{print $2}' | while read -r old; do
    echo "==> pruning old dev build $old"
    [ "$DRY_RUN" = "1" ] || dst release delete "$old" --repo "$DST_REPO" --cleanup-tag --yes
  done

# 5. Remove assets that are not on the public file list from releases that were mirrored earlier.
dst api --paginate "repos/$DST_REPO/releases?per_page=100" --jq '.[] | .tag_name as $t | .assets[] | "\(.id) \($t) \(.name)"' \
  | while read -r id tag aname; do
    if [[ ! "$aname" =~ $INCLUDE_ASSETS ]]; then
      echo "==> removing $aname from $tag (not in the public file list)"
      [ "$DRY_RUN" = "1" ] || dst api -X DELETE "repos/$DST_REPO/releases/assets/$id"
    fi
  done
echo "Done."
