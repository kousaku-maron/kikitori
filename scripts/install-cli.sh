#!/bin/sh
set -eu

# Install the prebuilt Go kikitori CLI binary for macOS or Linux (including WSL).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/kousaku-maron/kikitori/main/scripts/install-cli.sh | sh
#
# Environment variables:
#   KIKITORI_VERSION      Release tag to install (e.g. v0.6.0). Defaults to latest.
#   KIKITORI_INSTALL_DIR  Destination directory. Defaults to ${HOME}/.local/bin.

REPO="kousaku-maron/kikitori"

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

detect_os() {
  case "$(uname -s)" in
    Darwin) printf 'darwin\n' ;;
    Linux) printf 'linux\n' ;;
    *) fail "unsupported OS: $(uname -s) (supported: Darwin, Linux/WSL). For Windows, download kikitori-windows-amd64.exe from GitHub Releases." ;;
  esac
}

detect_arch() {
  case "$(uname -m)" in
    x86_64 | amd64) printf 'amd64\n' ;;
    arm64 | aarch64) printf 'arm64\n' ;;
    *) fail "unsupported architecture: $(uname -m) (supported: amd64/x86_64, arm64/aarch64)." ;;
  esac
}

compute_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    fail "sha256sum or shasum is required to verify the download checksum."
  fi
}

main() {
  command -v curl >/dev/null 2>&1 || fail "curl is required."
  command -v awk >/dev/null 2>&1 || fail "awk is required."

  if [ -z "${HOME:-}" ] && [ -z "${KIKITORI_INSTALL_DIR:-}" ]; then
    fail "HOME is not set; specify KIKITORI_INSTALL_DIR."
  fi

  os="$(detect_os)"
  arch="$(detect_arch)"
  asset="kikitori-${os}-${arch}"
  install_dir="${KIKITORI_INSTALL_DIR:-${HOME}/.local/bin}"
  install_dir="${install_dir%/}"
  [ -n "$install_dir" ] || install_dir="/"

  version="${KIKITORI_VERSION:-latest}"
  if [ -n "${KIKITORI_DOWNLOAD_BASE:-}" ]; then
    base_url="${KIKITORI_DOWNLOAD_BASE%/}"
  elif [ "$version" = "latest" ]; then
    base_url="https://github.com/${REPO}/releases/latest/download"
  else
    case "$version" in
      v*) tag="$version" ;;
      *) tag="v${version}" ;;
    esac
    case "$tag" in
      */* | *..*) fail "invalid KIKITORI_VERSION: ${version}" ;;
    esac
    base_url="https://github.com/${REPO}/releases/download/${tag}"
  fi

  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' EXIT INT TERM

  bin_tmp="${tmp_dir}/${asset}"
  sums_tmp="${tmp_dir}/checksums.txt"

  printf 'Downloading %s (%s)...\n' "$asset" "$version"
  curl -fsSL "${base_url}/${asset}" -o "$bin_tmp"
  curl -fsSL "${base_url}/checksums.txt" -o "$sums_tmp"

  expected="$(awk -v f="$asset" '$2 == f || $2 == "*" f { print $1; exit }' "$sums_tmp")"
  [ -n "$expected" ] || fail "checksum entry for ${asset} not found in checksums.txt."

  actual="$(compute_sha256 "$bin_tmp")"
  if [ "$actual" != "$expected" ]; then
    fail "SHA-256 checksum mismatch for ${asset} (expected ${expected}, got ${actual})."
  fi

  mkdir -p "$install_dir"
  dest="${install_dir}/kikitori"
  staged="${install_dir}/.kikitori.tmp.$$"
  cp "$bin_tmp" "$staged"
  chmod 0755 "$staged"
  mv -f "$staged" "$dest"

  printf 'Installed kikitori to %s\n' "$dest"

  case ":${PATH:-}:" in
    *":${install_dir}:"*) ;;
    *)
      printf 'Add %s to your PATH, e.g.: export PATH="%s:$PATH"\n' "$install_dir" "$install_dir"
      ;;
  esac
}

main "$@"
