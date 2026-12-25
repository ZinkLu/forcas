#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "Release failed: $*" >&2; exit 1; }
check_source() {
  local changes
  changes="$(git status --porcelain --untracked-files=all)"
  [[ -z "$changes" ]] || fail "Commit or stash all changes first."
  [[ "$(git rev-parse HEAD)" == "$commit" ]] || fail "Check out TARGET before releasing."
}

commit="$(git rev-parse --verify --end-of-options "${TARGET:-HEAD}^{commit}")"
check_source
TAG="${TAG:-}"
version="${VERSION:-${FORCAS_VERSION:-${TAG#v}}}"
version="${version:-$(tr -d '[:space:]' < VERSION)}"
tag="${TAG:-v$version}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$tag" == "v$version" ]] ||
  fail "Use VERSION=x.y.z and a matching TAG=vx.y.z."
for flag in "${DRAFT:-0}" "${PRERELEASE:-0}" "${DRY_RUN:-0}" "${SKIP_TESTS:-0}"; do
  [[ "$flag" == 0 || "$flag" == 1 ]] || fail "DRAFT, PRERELEASE, DRY_RUN and SKIP_TESTS accept 0 or 1."
done

# Keep the GitHub write token out of the build and test subprocesses.
token="${GH_TOKEN:-}"
unset GH_TOKEN
export FORCAS_VERSION="$version"
./Scripts/build-canvas.sh --check
./Scripts/build-editor.sh --check
# shellcheck source=Scripts/resolve-developer-dir.sh
source Scripts/resolve-developer-dir.sh
make lint
if [[ "${SKIP_TESTS:-0}" == 0 ]]; then
  make test
else
  echo "WARNING: SKIP_TESTS=1 set; skipping Swift test suite." >&2
fi
make dmg

arch="$(uname -m)"
app=dist/Forcas.app
bin="$app/Contents/MacOS/Forcas"
image="Forcas-$version-$arch.dmg"
dmg="dist/$image"
sums=dist/SHA256SUMS.txt
temp="$(mktemp -d "${TMPDIR:-/tmp}/forcas-release.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT

codesign --verify --deep --strict "$app"
[[ "$(lipo -archs "$bin")" == "$arch" ]] || fail "Unexpected binary architecture."
nm -a "$bin" > "$temp/symbols"
otool -L "$bin" > "$temp/libraries"
reject_match() {
  if LC_ALL=C grep -Eairl "$1" "$2" >/dev/null; then
    fail "Forbidden release reference: $1"
  else
    [[ $? == 1 ]] || fail "Could not inspect $2."
  fi
}
reject_match 'SecItem|Keychain' "$temp/symbols"
reject_match '/Security\.framework/' "$temp/libraries"
reject_match 'FORCAS_DEV_' "$app"
echo "Verified $arch signature, symbols, linked frameworks and development markers."

if [[ "${DRY_RUN:-0}" != 1 && -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --keychain "$NOTARY_KEYCHAIN" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
elif [[ "${DRY_RUN:-0}" == 1 && -n "${NOTARY_PROFILE:-}" ]]; then
  echo "Dry run: skipping external Apple notarization."
fi
hdiutil verify "$dmg" >/dev/null
(cd dist && shasum -a 256 "$image" | tee SHA256SUMS.txt)
check_source
if [[ "${DRY_RUN:-0}" == 1 ]]; then
  echo "Dry run complete for $tag at $commit. No GitHub changes."
  exit 0
fi

if [[ -n "$token" ]]; then export GH_TOKEN="$token"; fi
# An existing lightweight or annotated tag takes precedence over gh --target.
refs="$(git ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}")"
remote="$(awk '/\^\{\}$/ { peeled=$1 } { ref=$1 } END { print peeled ? peeled : ref }' <<< "$refs")"
[[ -z "$remote" || "$remote" == "$commit" ]] || fail "$tag already points to $remote."

cat > "$temp/notes" <<'NOTES'
Forcas is a native macOS client for local and paired Orca servers.

- Follow Bots and agent sessions, answer requests, and check worker status from the menu bar or notch.
- Open standalone terminals, manage port forwards, and edit local or remote files.

## Install

On macOS 14 or later, open the DMG for your Mac and drag Forcas to Applications. Start Orca Desktop or `orca serve` before connecting.
NOTES
if [[ -z "${NOTARY_PROFILE:-}" ]]; then
  cat >> "$temp/notes" <<'NOTES'

> **First launch** — This build is not notarized by Apple. If macOS blocks it, verify the DMG against `SHA256SUMS.txt` and confirm you trust the download before clearing quarantine in Terminal.
>
> `xattr -cr /Applications/Forcas.app`
NOTES
fi

options=(--target "$commit" --title "Forcas $tag" --notes-file "$temp/notes"
         --draft="${DRAFT:-0}" --prerelease="${PRERELEASE:-0}")
if gh release view "$tag" --json assets --jq '.assets[] | [.name, .digest] | @tsv' > "$temp/assets" 2>"$temp/error"; then
  # A tag push can race a local release. Never replace the local DMG in that case.
  while read -r name digest; do
    if [[ "$name" == "$image" && "${GITHUB_EVENT_NAME:-}" == push ]]; then
      echo "Already published $image. Skipping upload."
      exit 0
    fi
    if [[ "$name" != "$image" && "$name" =~ ^Forcas-[0-9.]+-(arm64|x86_64)\.dmg$ ]]; then
      [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "Missing digest for $name."
      printf '%s  %s\n' "${digest#sha256:}" "$name" >> "$sums"
    fi
  done < "$temp/assets"
  gh release upload "$tag" "$dmg" "$sums" --clobber
  gh release edit "$tag" "${options[@]}"
elif grep -q 'release not found' "$temp/error"; then
  gh release create "$tag" "$dmg" "$sums" "${options[@]}"
else
  cat "$temp/error" >&2
  exit 1
fi
gh release view "$tag" --json url,assets --jq '.url, (.assets[] | "\(.name)  \(.size) bytes")'
