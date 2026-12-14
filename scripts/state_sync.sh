#!/usr/bin/env bash
# Encrypted state persistence over GitHub Releases (supports up to 2 GiB/asset, zero .git bloat).
# Requires: gh, openssl (OpenSSL 3), zstd, tar, STATE_PASSPHRASE, GH_TOKEN.
set -euo pipefail

RELEASE_TAG="${STATE_RELEASE_TAG:-state-cache}"

die() { echo "[state_sync] ERROR: $*" >&2; exit 1; }

require_env() {
  [[ -n "${STATE_PASSPHRASE:-}" ]] || die "STATE_PASSPHRASE secret is empty. Set it in GitHub Actions Secrets."
  [[ -n "${GH_TOKEN:-}" ]] || die "GH_TOKEN is empty."
}

ensure_release() {
  if ! gh release view "$RELEASE_TAG" >/dev/null 2>&1; then
    echo "[state_sync] Creating release tag '$RELEASE_TAG'..."
    gh release create "$RELEASE_TAG" \
      --title "Horizon Encrypted State Cache" \
      --notes "Automated AES-256-CBC (PBKDF2) encrypted world & resource cache. Do not delete."
  fi
}

cmd="${1:-}"
shift || true

case "$cmd" in
  download)
    require_env
    asset="${1:?asset name required}"
    target_dir="${2:?target dir required}"
    enc_name="${asset}.tar.zst.enc"

    if ! gh release view "$RELEASE_TAG" >/dev/null 2>&1; then
      echo "[state_sync] Release '$RELEASE_TAG' does not exist yet (first run)."
      exit 2
    fi

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    if ! gh release download "$RELEASE_TAG" -p "$enc_name" -D "$tmp" 2>/dev/null; then
      echo "[state_sync] Asset '$enc_name' not found in '$RELEASE_TAG' (first run)."
      exit 2
    fi

    mkdir -p "$target_dir"
    echo "[state_sync] Decrypting and extracting '$enc_name' -> $target_dir ..."
    openssl enc -d -aes-256-cbc -pbkdf2 -pass env:STATE_PASSPHRASE -in "$tmp/$enc_name" \
      | tar --zstd -xf - -C "$target_dir"
    echo "[state_sync] Restored '$asset' cleanly."
    ;;

  upload)
    require_env
    asset="${1:?asset name required}"
    source_dir="${2:?source dir required}"
    shift 2

    [[ -d "$source_dir" ]] || die "Source directory '$source_dir' does not exist."
    ensure_release

    existing_items=()
    if [[ $# -eq 0 ]]; then
      existing_items=(".")
    else
      for item in "$@"; do
        if [[ -e "$source_dir/$item" ]]; then
          existing_items+=("$item")
        fi
      done
    fi

    if [[ ${#existing_items[@]} -eq 0 ]]; then
      echo "[state_sync] Nothing to archive in '$source_dir', skipping upload."
      exit 0
    fi

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    enc_path="$tmp/${asset}.tar.zst.enc"

    echo "[state_sync] Compressing (zstd) & encrypting (AES-256-CBC PBKDF2) '${existing_items[*]}'..."
    tar -C "$source_dir" -cf - "${existing_items[@]}" \
      | zstd -T0 -3 -q \
      | openssl enc -aes-256-cbc -pbkdf2 -salt -pass env:STATE_PASSPHRASE -out "$enc_path"

    [[ -s "$enc_path" ]] || die "Encrypted archive is empty."
    size_mb="$(du -m "$enc_path" | cut -f1)"
    echo "[state_sync] Uploading ${asset}.tar.zst.enc (~${size_mb} MiB) to release '$RELEASE_TAG'..."

    attempt=1
    while true; do
      if gh release upload "$RELEASE_TAG" "$enc_path" --clobber; then
        echo "[state_sync] Uploaded '${asset}.tar.zst.enc' cleanly."
        break
      fi
      if [[ $attempt -ge 3 ]]; then
        die "Failed to upload '${asset}.tar.zst.enc' after 3 attempts."
      fi
      echo "[state_sync] Upload attempt $attempt failed, retrying in 5s..."
      sleep 5
      attempt=$((attempt + 1))
    done
    ;;

  *)
    die "Usage: $0 {download <asset> <target_dir> | upload <asset> <source_dir> [items...]}"
    ;;
esac
