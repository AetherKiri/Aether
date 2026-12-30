#!/usr/bin/env bash
# Publish the Android release APK and its metadata to Cloudflare R2.
#
# Layout:
#   android/<version>/Aether-<version>-android.apk
#   android/<version>/AetherKiri-<version>-android.apk (temporary for older clients)
#   android/<version>/SHA256SUMS.txt
#   android/latest/Aether-android-latest.apk   (stable tags only)
#   android/latest/version.txt                     (stable tags only)
#   android/latest/AetherKiri-android-latest.apk (stable compatibility alias)
#   latest.json                                (stable root and prerelease)
#
# Usage:
#   publish-r2-release.sh <apk-path>
#
# Required environment:
#   R2_ENDPOINT           S3 endpoint, e.g. https://<account>.r2.cloudflarestorage.com
#   R2_BUCKET             Bucket name
#   R2_ACCESS_KEY_ID      R2 access key ID
#   R2_SECRET_ACCESS_KEY  R2 secret access key
#   RELEASE_TAG           Git tag, e.g. 1.1.2 or v1.1.2
#
# Optional environment:
#   R2_PUBLIC_BASE_URL    Public base URL used for absolute links in latest.json
#   R2_PREFIX             Optional key prefix, e.g. staging
#   R2_VERSION_ONLY=1     Only repair versioned files, skipping promotion and pruning
#   R2_RETAIN_VERSIONS    Number of versioned directories to keep (default: 5,
#                         0 disables pruning)
#   GITHUB_REPOSITORY     owner/repo, used for release_url
#   RELEASE_METADATA      Verified gh release view JSON with notes and assets
#   RELEASE_PUBLISHED_AT  ISO-8601 release timestamp
#   DRY_RUN=1             Print the upload plan without calling AWS
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <apk-path>" >&2
  exit 2
fi

apk_path="$1"
[[ -f "$apk_path" ]] || {
  echo "error: APK not found: $apk_path" >&2
  exit 1
}

dry_run="${DRY_RUN:-0}"
retain_versions="${R2_RETAIN_VERSIONS:-5}"
[[ "$retain_versions" =~ ^[0-9]+$ ]] || {
  echo "error: R2_RETAIN_VERSIONS must be a non-negative integer" >&2
  exit 1
}

for required in R2_ENDPOINT R2_BUCKET RELEASE_TAG; do
  value="${!required-}"
  [[ -n "$value" ]] || {
    echo "error: $required is required" >&2
    exit 1
  }
done

if [[ "$dry_run" != "1" ]]; then
  for required in R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY; do
    value="${!required-}"
    [[ -n "$value" ]] || {
      echo "error: $required is required" >&2
      exit 1
    }
  done
  command -v aws >/dev/null 2>&1 || {
    echo "error: the AWS CLI is required to publish to R2" >&2
    exit 1
  }
fi

raw_tag="${RELEASE_TAG#refs/tags/}"
version="${raw_tag#v}"
[[ -n "$version" ]] || {
  echo "error: RELEASE_TAG must contain a version" >&2
  exit 1
}
[[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z._+-]*$ ]] || {
  echo "error: unsupported release tag: $raw_tag" >&2
  exit 1
}
[[ "$version" != *..* ]] || {
  echo "error: unsupported release tag: $raw_tag" >&2
  exit 1
}

manifest_tool="$(dirname "$0")/r2_manifest.py"

prefix="${R2_PREFIX:-}"
prefix="${prefix#/}"
prefix="${prefix%/}"
[[ -n "$prefix" ]] && prefix="${prefix}/"

filename="Aether-${version}-android.apk"
apk_mime="application/vnd.android.package-archive"
immutable_cache="public, max-age=31536000, immutable"
mutable_cache="public, max-age=300, must-revalidate"

if command -v sha256sum >/dev/null 2>&1; then
  sha256="$(sha256sum "$apk_path" | awk '{print $1}')"
else
  sha256="$(shasum -a 256 "$apk_path" | awk '{print $1}')"
fi
size="$(wc -c < "$apk_path" | tr -d '[:space:]')"

generated_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
published_at="${RELEASE_PUBLISHED_AT:-}"
if [[ -z "$published_at" && "$dry_run" != "1" ]] &&
  command -v gh >/dev/null 2>&1 && [[ -n "${GITHUB_REPOSITORY:-}" ]]; then
  published_at="$(
    gh release view "$raw_tag" \
      --repo "$GITHUB_REPOSITORY" \
      --json publishedAt \
      --jq '.publishedAt' 2>/dev/null || true
  )"
fi
published_at="${published_at:-$generated_at}"

release_url="${RELEASE_URL:-}"
if [[ -z "$release_url" && -n "${GITHUB_REPOSITORY:-}" ]]; then
  release_url="https://github.com/${GITHUB_REPOSITORY}/releases/tag/${raw_tag}"
fi

tmp_root="${TMPDIR:-/tmp}"
tmp_root="${tmp_root%/}"
tmp_dir="$(mktemp -d "${tmp_root}/aether-r2.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

printf '%s  %s\n' "$sha256" "$filename" >"$tmp_dir/SHA256SUMS.txt"
printf '%s\n' "$version" >"$tmp_dir/version.txt"

if [[ "$dry_run" != "1" ]]; then
  export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
  export AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
  export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-auto}"
  export AWS_EC2_METADATA_DISABLED=true
  export AWS_MAX_ATTEMPTS="${AWS_MAX_ATTEMPTS:-10}"
  # R2 is S3-compatible but does not need the newer default SDK checksums.
  export AWS_REQUEST_CHECKSUM_CALCULATION="${AWS_REQUEST_CHECKSUM_CALCULATION:-when_required}"
  export AWS_RESPONSE_CHECKSUM_VALIDATION="${AWS_RESPONSE_CHECKSUM_VALIDATION:-when_required}"
fi

aws_base=(aws --endpoint-url "$R2_ENDPOINT")
s3=("${aws_base[@]}" s3)
s3api=("${aws_base[@]}" s3api)

upload_object() {
  local source="$1"
  local key="$2"
  local content_type="$3"
  local cache_control="$4"
  local disposition="${5:-}"
  local metadata="${6:-}"
  local destination="s3://${R2_BUCKET}/${key}"

  if [[ "$dry_run" == "1" ]]; then
    printf '[dry-run] upload %s -> %s (content-type=%s, cache-control=%s)\n' \
      "$source" "$destination" "$content_type" "$cache_control"
    return 0
  fi

  local args=(
    cp "$source" "$destination"
    --only-show-errors
    --content-type "$content_type"
    --cache-control "$cache_control"
  )
  [[ -n "$disposition" ]] && args+=(--content-disposition "$disposition")
  [[ -n "$metadata" ]] && args+=(--metadata "$metadata")

  echo "Uploading ${destination}"
  "${s3[@]}" "${args[@]}"
}

verify_object() {
  local key="$1"
  local expected_size="$2"
  local expected_sha="${3:-}"

  if [[ "$dry_run" == "1" ]]; then
    printf '[dry-run] verify %s (size=%s, sha256=%s)\n' \
      "$key" "$expected_size" "$expected_sha"
    return 0
  fi

  local actual_size
  actual_size="$(
    "${s3api[@]}" head-object \
      --bucket "$R2_BUCKET" \
      --key "$key" \
      --query 'ContentLength' \
      --output text
  )"
  [[ "$actual_size" == "$expected_size" ]] || {
    echo "error: size mismatch for $key: $actual_size != $expected_size" >&2
    exit 1
  }

  if [[ -n "$expected_sha" ]]; then
    local actual_sha
    actual_sha="$(
      "${s3api[@]}" head-object \
        --bucket "$R2_BUCKET" \
        --key "$key" \
        --query 'Metadata.sha256' \
        --output text
    )"
    [[ "$actual_sha" == "$expected_sha" ]] || {
      echo "error: sha256 metadata mismatch for $key: $actual_sha != $expected_sha" >&2
      exit 1
    }
  fi
}

prune_old_versions() {
  local retain="$1"
  local listing="$tmp_dir/version-prefixes.json"
  local deletions="$tmp_dir/prune.txt"

  "${s3api[@]}" list-objects-v2 \
    --bucket "$R2_BUCKET" \
    --prefix "${prefix}android/" \
    --delimiter "/" \
    --output json >"$listing"

  python3 "$manifest_tool" prune "$tmp_dir" "${prefix}android/" "$retain" >"$deletions"

  if [[ -s "$deletions" ]]; then
    while IFS= read -r key; do
      [[ -n "$key" ]] || continue
      echo "Retention: removing s3://${R2_BUCKET}/${key}"
      "${s3[@]}" rm "s3://${R2_BUCKET}/${key}" --recursive --only-show-errors
    done <"$deletions"
  else
    echo "Retention: nothing to prune (keeping up to ${retain} versions)."
  fi
}

echo "Publishing Aether ${version} (${size} bytes, sha256 ${sha256}) to s3://${R2_BUCKET}/${prefix}"

# R2 can drop checksum metadata and Content-Disposition on multipart
# server-side copies. Use the same source and explicit headers for both keys.
publish_versioned_apk() {
  local key="$1"
  upload_object \
    "$apk_path" \
    "$key" \
    "$apk_mime" \
    "$immutable_cache" \
    "attachment; filename=\"${filename}\"" \
    "sha256=${sha256}"
  verify_object "$key" "$size" "$sha256"
}

publish_versioned_apk "${prefix}android/${version}/${filename}"
# Older clients still probe this name during the filename transition.
publish_versioned_apk "${prefix}android/${version}/AetherKiri-${version}-android.apk"
upload_object \
  "$tmp_dir/SHA256SUMS.txt" \
  "${prefix}android/${version}/SHA256SUMS.txt" \
  "text/plain; charset=utf-8" \
  "$immutable_cache"

# A manual repair must never promote an old build or remove newer releases.
if [[ "${R2_VERSION_ONLY:-0}" == "1" ]]; then
  echo "Verified both versioned APKs for ${raw_tag}. Latest pointers and retention left unchanged."
  exit 0
fi

if [[ "$dry_run" != "1" ]]; then
  # A failed listing must abort instead of being mistaken for a missing pointer;
  # otherwise a transient read error could move latest backwards.
  latest_listing="$("${s3[@]}" ls "s3://${R2_BUCKET}/${prefix}")"
  if grep -qE ' latest\.json$' <<<"$latest_listing"; then
    "${s3[@]}" cp \
      "s3://${R2_BUCKET}/${prefix}latest.json" \
      "$tmp_dir/current-latest.json" \
      --only-show-errors
  fi
else
  echo "[dry-run] skip reading the current latest.json"
fi

promotion="$(
  VERSION="$version" TAG="$raw_tag" PREFIX="$prefix" PUBLISHED_AT="$published_at" \
    GENERATED_AT="$generated_at" RELEASE_URL="$release_url" FILENAME="$filename" \
    SIZE="$size" SHA256="$sha256" python3 "$manifest_tool" merge "$tmp_dir"
)"

if [[ "$promotion" == stable ]]; then
  for name in Aether-android-latest.apk AetherKiri-android-latest.apk; do
    key="${prefix}android/latest/${name}"
    upload_object "$apk_path" "$key" "$apk_mime" "$mutable_cache" \
      "attachment; filename=\"${name}\"" "sha256=${sha256}"
    verify_object "$key" "$size" "$sha256"
  done
  upload_object \
    "$tmp_dir/version.txt" \
    "${prefix}android/latest/version.txt" \
    "text/plain; charset=utf-8" \
    "$mutable_cache"
fi

if [[ "$promotion" != unchanged ]]; then
  # Publish the pointer last so it never advertises an incomplete upload.
  upload_object \
    "$tmp_dir/latest.json" \
    "${prefix}latest.json" \
    "application/json; charset=utf-8" \
    "$mutable_cache"
fi

if ((retain_versions > 0)); then
  if [[ "$dry_run" == "1" ]]; then
    echo "[dry-run] retention: keep ${retain_versions} newest versions and both channels"
  else
    prune_old_versions "$retain_versions"
  fi
else
  echo "Retention: disabled (R2_RETAIN_VERSIONS=0)."
fi

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "### Cloudflare R2 release"
    echo
    echo "- Version: \`${version}\`"
    echo "- APK: \`${prefix}android/${version}/${filename}\` (${size} bytes)"
    echo "- SHA256: \`${sha256}\`"
    if [[ "$promotion" != unchanged ]]; then
      echo "- Updated channel: ${promotion}"
      echo "- Pointer: \`${prefix}latest.json\`"
    else
      echo "- Latest pointers: unchanged"
    fi
    if ((retain_versions > 0)); then
      echo "- Retention: keep ${retain_versions} newest versions"
    else
      echo "- Retention: disabled"
    fi
  } >>"$GITHUB_STEP_SUMMARY"
fi

echo "R2 publish complete for ${raw_tag}"
