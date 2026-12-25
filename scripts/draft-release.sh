#!/bin/bash
# Puts every file of a folder in a draft release. Used by .github/workflows/desktop.yml.
# Usage: draft-release.sh <tag> <commit> <folder>. Needs GH_TOKEN and GITHUB_REPOSITORY.
#
# A draft left by an earlier run is replaced once the new one has every file; when an upload fails,
# the new one is removed. A public release is never touched.
set -euo pipefail
cd "$(dirname "$0")/.."
export TAG="$1"
COMMIT="$2"
FOLDER="$3"

# "<id> <draft?>" for each release of this tag. Drafts cannot be looked up by tag, so all are listed.
before=$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases" \
    --jq '.[] | select(.tag_name == env.TAG) | "\(.id) \(.draft)"')
if grep -q ' false$' <<< "$before"; then
    echo "$TAG is already public. Raise the version to release again." >&2
    exit 1
fi

new=$(gh api --method POST "repos/$GITHUB_REPOSITORY/releases" -F draft=true -f tag_name="$TAG" \
    -f target_commitish="$COMMIT" -f name="DocDazi $TAG" -F body=@.github/release-notes.md --jq .id)
trap 'gh api --method DELETE "repos/$GITHUB_REPOSITORY/releases/$new"' EXIT
for file in "$FOLDER"/*; do
    gh api --method POST "https://uploads.github.com/repos/$GITHUB_REPOSITORY/releases/$new/assets?name=$(basename "$file")" \
        -H "Content-Type: application/octet-stream" --input "$file" --jq '"\(.name) \(.size)"'
done
trap - EXIT

while read -r id _; do
    [ -n "$id" ] || continue
    # Someone may have published it since the first look.
    [ "$(gh api "repos/$GITHUB_REPOSITORY/releases/$id" --jq .draft)" = true ] || { echo "$TAG was published during this run." >&2; exit 1; }
    gh api --method DELETE "repos/$GITHUB_REPOSITORY/releases/$id"
    echo "Replaced the earlier draft $id."
done <<< "$before"
