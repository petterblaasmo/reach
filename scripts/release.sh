#!/usr/bin/env bash
# Builds, signs, notarizes and publishes a release on GitHub.
#
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   NOTARY_PROFILE=my-profile \
#   ./scripts/release.sh 1.2.3
#
# NOTARY_PROFILE names credentials saved once with
#   xcrun notarytool store-credentials my-profile
# DRAFT=1 leaves the release as a draft to look over first. See docs/releasing.md.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-}"
tag="v$version"
fail() { echo "release: $1" >&2; exit 1; }

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "give a version like 1.2.3"
[ -n "${SIGN_IDENTITY:-}" ] || fail "set SIGN_IDENTITY to a Developer ID Application certificate"
[ -n "${NOTARY_PROFILE:-}" ] || fail "set NOTARY_PROFILE to a notarytool keychain profile"
[ -z "$(git status --porcelain)" ] || fail "commit or stash your changes first"
commit="$(git rev-parse HEAD)"
[ -n "$(git branch -r --contains "$commit")" ] || fail "push this commit first"
if gh release view "$tag" >/dev/null 2>&1 || git ls-remote --exit-code --tags origin "$tag" >/dev/null 2>&1; then
  fail "$tag already exists"
fi

swift test
VERSION="$version" ./scripts/bundle.sh

# Apple checks the app and issues a ticket, which is then attached to the app, so it
# opens without a warning even on a Mac that's offline.
result="$(mktemp)"
trap 'rm -f "$result"' EXIT
xcrun notarytool submit build/Reach.zip --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$result"
status="$(plutil -extract status raw "$result")"
if [ "$status" != "Accepted" ]; then
  id="$(plutil -extract id raw "$result")"
  fail "notarization came back $status. Details: xcrun notarytool log $id --keychain-profile $NOTARY_PROFILE"
fi
xcrun stapler staple build/Reach.app
spctl --assess --type execute --verbose=2 build/Reach.app

# Zipped again, now that the ticket is attached.
rm build/Reach.zip
ditto -c -k --keepParent build/Reach.app build/Reach.zip
shasum -a 256 build/Reach.zip

gh release create "$tag" build/Reach.zip --target "$commit" --title "Reach $version" \
  --generate-notes ${DRAFT:+--draft}
