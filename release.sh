#!/bin/zsh
# Publish a GitHub release:  ./release.sh 0.2
#   1. needs a clean, committed tree and a "## 0.2" section in CHANGELOG.md
#   2. writes VERSION and commits it as "Release 0.2" (if it changed)
#   3. builds, zips aldente-thing-0.2.zip, tags v0.2, pushes,
#      creates the GitHub release with the zip and the CHANGELOG notes
set -euo pipefail
cd "${0:A:h}"

NAME="aldente-thing"
V="${1:-}"
pattern='^[0-9]+\.[0-9]+(\.[0-9]+)?$'
[[ $V =~ $pattern ]] || { echo "usage: ./release.sh <version>, e.g. ./release.sh 0.2"; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit your changes first (git status is not clean)."; exit 1; }
git rev-parse -q --verify "refs/tags/v$V" >/dev/null && { echo "v$V already exists."; exit 1; }
grep -q "^## $V" CHANGELOG.md || { echo "Add a '## $V' section to CHANGELOG.md and commit it first."; exit 1; }

echo "$V" > VERSION
if ! git diff --quiet -- VERSION; then
  git add VERSION
  git commit -m "Release $V"
fi

./build.sh --no-install
ZIP="build/$NAME-$V.zip"
ditto -c -k --keepParent "build/$NAME.app" "$ZIP"

NOTES="$(awk -v head="## $V" 'index($0, head) == 1 { on = 1; next } /^## / && on { exit } on' CHANGELOG.md)"
NOTES="$NOTES

**Install:** download \`$NAME-$V.zip\`, unzip, move \`$NAME.app\` to Applications. Apple Silicon, macOS 14 or later. The app isn't notarized: on first launch open System Settings › Privacy & Security and click *Open Anyway* (details in the README)."

git tag -a "v$V" -m "$NAME $V"
git push origin HEAD
git push origin "v$V"
gh release create "v$V" "$ZIP" --title "$NAME $V" --notes "$NOTES"
echo "Released $NAME $V"
