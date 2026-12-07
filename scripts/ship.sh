#!/bin/bash
# Build, tag, push, and publish a GitHub Release DMG.
# Run on the MacBook (has CLVXPad signing). Mini should use mini-verify.sh only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TOKEN="$(gh auth token --user hailports 2>/dev/null || true)"
if [ -z "$TOKEN" ]; then
  echo "no hailports token; run: gh auth login --user hailports" >&2
  exit 1
fi
export GH_TOKEN="$TOKEN"
export GH_USER="hailports"
if ! gh api user --jq .login 2>/dev/null | grep -qx hailports; then
  echo "hailports token rejected; re-auth: gh auth login --user hailports" >&2
  exit 1
fi

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  CUR="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
  # bump minor: 1.0 -> 1.1, 1.1.0 -> 1.2
  MAJOR="${CUR%%.*}"
  REST="${CUR#*.}"
  MINOR="${REST%%.*}"
  VERSION="${MAJOR}.$((MINOR + 1))"
fi
BUILD="$(git rev-list --count HEAD)"
BUILD=$((BUILD + 1))

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" Info.plist

./build.sh
./Arrange.app/Contents/MacOS/Arrange --self-test
DMG="$("$ROOT/scripts/make-dmg.sh")"
"$ROOT/scripts/install-local.sh"

# Never commit DMGs or the built app — Releases hold the binary.
git add Info.plist Sources build.sh scripts .github README.md .gitignore docs/release-notes
git reset HEAD -- 'Arrange-*.dmg' 'Arrange.app' 2>/dev/null || true
if ! git diff --cached --quiet; then
  git commit -m "Arrange $VERSION"
fi
git push origin HEAD

TAG="v${VERSION}"
if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" "$DMG" --clobber
else
  git tag -f "$TAG"
  git push -f origin "$TAG"
  # Release notes: docs/release-notes/<version>.md, one "- " line per change, in plain public wording.
  # hailports.com/changelog lists them (tools/build_changelog.py in hailports-site), so write the file
  # before shipping. Nothing private in it: no names, hostnames, paths, or workplace details.
  NOTES_FILE="$ROOT/docs/release-notes/${VERSION}.md"
  BODY="Apple silicon. Signed for Accessibility continuity when possible."
  if [ -s "$NOTES_FILE" ]; then
    BODY="$(cat "$NOTES_FILE")

$BODY"
  else
    echo "warning: no docs/release-notes/${VERSION}.md; the changelog will only say this version shipped" >&2
  fi
  gh release create "$TAG" "$DMG" \
    --title "Arrange $VERSION" \
    --notes "$BODY

SHA-256: $(shasum -a 256 "$DMG" | awk '{print $1}')"
fi

echo "shipped $TAG → $DMG"
echo "installed ~/Applications/Arrange.app (enable login with scripts/enable-login.sh)"
