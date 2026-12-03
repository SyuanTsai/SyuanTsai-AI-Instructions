#!/usr/bin/env bash
set -euo pipefail

version=7.6.6
case "${RUNNER_OS}:${RUNNER_ARCH}" in
  Linux:X64)
    asset=powershell-7.6.6-linux-x64.tar.gz
    hash=DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC
    ;;
  macOS:ARM64)
    asset=powershell-7.6.6-osx-arm64.tar.gz
    hash=6DF833D094EBAC1C1A74340D7B3437F4AAF5E03CE640484A1C4359F3CE8B3DB1
    ;;
  *) printf 'Provide a Linux x64 or macOS arm64 runner for PowerShell %s.\n' "$version" >&2; exit 1 ;;
esac

failed() {
  printf 'PowerShell %s provisioning failed. Restore the SHA-256 verified archive cache or allow HTTPS downloads from GitHub Releases and provide tar, gzip, curl and a SHA-256 tool.\n' "$version" >&2
}
trap failed ERR

for pair in tar:tar gzip:gzip curl:curl chmod:coreutils; do
  tool=${pair%%:*}
  provisioned=false
  if ! command -v "$tool" >/dev/null; then
    if [[ $RUNNER_OS == Linux ]]; then
      sudo -n apt-get update
      sudo -n apt-get install -y --reinstall "${pair#*:}"
      provisioned=true
    fi
  fi
  if ! command -v "$tool" >/dev/null; then
    printf '%s is unavailable. Restore it from the native runner image or install %s.\n' "$tool" "${pair#*:}" >&2
    exit 1
  fi
  printf '%s available; provisioned=%s\n' "$tool" "$provisioned"
done

if [[ $RUNNER_OS == Linux ]] && ! command -v sha256sum >/dev/null; then
  sudo -n apt-get update
  sudo -n apt-get install -y --reinstall coreutils
fi
verify() {
  if [[ $RUNNER_OS == Linux ]]; then sha256sum -c <<< "$hash  $1"
  else shasum -a 256 -c <<< "$hash  $1"
  fi
}

cache="$RUNNER_TEMP/pwsh-cache"
archive="$cache/$asset"
if command -v pwsh >/dev/null; then
  printf 'Image PowerShell: %s. Selecting the SHA-256-pinned runtime.\n' "$(pwsh --version || printf unusable)"
else
  printf 'Image PowerShell: missing. Selecting the SHA-256-pinned runtime.\n'
fi
if [[ -L "$archive" || ( -e "$archive" && ! -f "$archive" ) ]]; then
  printf 'PowerShell cache must contain a regular archive. Clear the runner PowerShell archive cache.\n' >&2
  exit 1
fi
downloaded=false
if [[ ! -f "$archive" ]] || ! verify "$archive"; then
  mkdir -p "$cache"
  download=$(mktemp "$cache/asset.XXXXXXXX")
  trap 'rm -f "$download"' EXIT
  curl --fail --silent --show-error --location --retry 3 \
    "https://github.com/PowerShell/PowerShell/releases/download/v$version/$asset" --output "$download"
  verify "$download"
  mv -f "$download" "$archive"
  downloaded=true
fi
# A later invocation extracts into a fresh directory without trusting or modifying the previous installation.
install=$(mktemp -d "$RUNNER_TEMP/pwsh-$version.XXXXXXXX")
tar -xzf "$archive" -C "$install"
chmod u+x "$install/pwsh"
observed=$("$install/pwsh" -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')
if [[ "$observed" != "$version" ]]; then
  printf 'Expected verified PowerShell %s, found %s. Check the archive and runner architecture.\n' "$version" "$observed" >&2
  exit 1
fi
printf '%s\n' "$install" >> "$GITHUB_PATH"
printf 'SYP_REQUIRED_PWSH_VERSION=%s\nSYP_REQUIRED_PWSH_SHA256=%s\nSYP_REQUIRED_PWSH_HOME=%s\n' "$version" "$hash" "$install" >> "$GITHUB_ENV"
printf 'PowerShell %s verified and provisioned from the pinned archive; downloaded=%s\n' "$version" "$downloaded"
