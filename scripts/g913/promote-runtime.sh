#!/usr/bin/env bash
set -euo pipefail

source_repo=jefflouisma/mw4-linux-fix
package=mw4-runtime
workflow=mw4-runtime.yml
image=ghcr.io/jefflouisma/mw4-runtime
homelab=${HOMELAB_CHECKOUT:-/Volumes/4TB_Drive/Documents/homelab}
checkout=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)

for command in gh git perl; do
    command -v "$command" >/dev/null || { printf '%s is required\n' "$command" >&2; exit 2; }
done
[[ -d $homelab/.git ]] || { printf 'Homelab checkout not found at %s\n' "$homelab" >&2; exit 2; }

git -C "$checkout" fetch jefflouisma master
source_sha=$(git -C "$checkout" rev-parse HEAD)
main_sha=$(git -C "$checkout" rev-parse jefflouisma/master)
default_tag=source-${source_sha:0:7}
tag=${1:-$default_tag}
if [[ $# -gt 1 || ! $tag =~ ^source-[0-9a-f]{7,40}$ ]]; then
    printf 'Usage: %s [source-<commit>]\n' "$0" >&2
    exit 2
fi

package_digest() {
    gh api --paginate "/user/packages/container/$package/versions?per_page=100" \
        --jq ".[] | select(.metadata.container.tags | index(\"$tag\")) | .name"
}

digest=
if package_metadata=$(gh api "/user/packages/container/$package" 2>&1); then
    digest=$(package_digest)
elif [[ $package_metadata != *"HTTP 404"* ]]; then
    printf 'Could not inspect GHCR package %s: %s\n' "$package" "$package_metadata" >&2
    exit 1
fi
if [[ -z $digest ]]; then
    if [[ $tag != "$default_tag" || $source_sha != "$main_sha" ]]; then
        printf '%s is not published, and only the current fork master can be built\n' "$tag" >&2
        exit 1
    fi
    dispatched=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    gh workflow run "$workflow" --repo "$source_repo" --ref master -f "tag=$tag"
    run_id=
    for ((attempt = 0; attempt < 60; attempt++)); do
        run_id=$(gh run list --repo "$source_repo" --workflow "$workflow" \
            --event workflow_dispatch --limit 20 --json databaseId,headSha,createdAt \
            --jq "[.[] | select(.headSha == \"$source_sha\" and .createdAt >= \"$dispatched\")][0].databaseId // empty")
        [[ -n $run_id ]] && break
        sleep 2
    done
    [[ -n $run_id ]] || { printf 'Publish workflow was dispatched but not found\n' >&2; exit 1; }
    gh run watch "$run_id" --repo "$source_repo" --exit-status
    digest=$(package_digest)
fi

[[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || { printf 'Invalid digest for %s: %s\n' "$tag" "$digest" >&2; exit 1; }
visibility=$(gh api "/user/packages/container/$package" --jq .visibility)
[[ $visibility == public ]] || {
  printf 'Refusing to promote a %s package without a registry pull secret\n' "$visibility" >&2
  exit 1
}
printf 'Promoting public game-free runtime package %s\n' "$package"

git -C "$homelab" fetch origin main
worktree=$(mktemp -d /tmp/mw4-homelab.XXXXXXXX)
branch=mw4-promote-${tag#source-}-$$
added=false
cleanup() {
    if $added; then
        git -C "$homelab" worktree remove --force "$worktree" >/dev/null 2>&1 || true
        git -C "$homelab" branch -D "$branch" >/dev/null 2>&1 || true
    else
        rmdir "$worktree" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
git -C "$homelab" worktree add -b "$branch" "$worktree" origin/main
added=true

manifest=$worktree/barleta/apps/house/fenrir/mw4-app.yaml
install -m 0644 "$checkout/deploy/fenrir/app.yaml" "$manifest"
reference=$image@$digest
IMAGE_REFERENCE=$reference perl -0pi -e \
    's{(?m)^(\s*image:\s*)ghcr\.io/jefflouisma/mw4-runtime(?:[:@][^\s]+)?$}{$1$ENV{IMAGE_REFERENCE}}' \
    "$manifest"
grep -Fq "image: $reference" "$manifest"
git -C "$worktree" diff --check

git -C "$worktree" add barleta/apps/house/fenrir/mw4-app.yaml
if git -C "$worktree" diff --cached --quiet; then
    printf 'Homelab already pins %s (%s)\n' "$tag" "$digest"
    exit 0
fi
git -C "$worktree" commit -m "Deploy MW4 runtime $tag"
git -C "$worktree" push origin HEAD:main
printf 'Promoted %s as %s; Argo CD will reconcile homelab/main.\n' "$tag" "$reference"
