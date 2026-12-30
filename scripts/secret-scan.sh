#!/usr/bin/env bash
# Secret scan. CI runs this; by hand: `bash scripts/secret-scan.sh`.
#
#   1. Prove the scanner works: with this repo's own .gitleaks.toml it must find
#      a planted fake token. A config with no rules reports "no leaks found"
#      over anything, so a broken scan looks exactly like a clean one.
#   2. Scan every file in the checkout.
#   3. On a pull request, scan each of its commits as well: a secret added in
#      one commit and deleted in the next is still on GitHub.
#
# Older history is not scanned, so an old, already rotated key cannot turn every
# pull request red. The version is pinned: new rules in a release would
# otherwise fail an unrelated change.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

VERSION=8.30.1
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    ASSET=linux_x64
    SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
    ;;
  Linux-aarch64 | Linux-arm64)
    ASSET=linux_arm64
    SHA256=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080
    ;;
  Darwin-arm64)
    ASSET=darwin_arm64
    SHA256=b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5
    ;;
  *)
    echo "secret-scan: no pinned gitleaks build for $(uname -s)-$(uname -m)" >&2
    exit 1
    ;;
esac

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

curl -sSfL --retry 3 -o "$WORK/gitleaks.tar.gz" \
  "https://github.com/gitleaks/gitleaks/releases/download/v${VERSION}/gitleaks_${VERSION}_${ASSET}.tar.gz"
if command -v sha256sum >/dev/null 2>&1; then
  echo "$SHA256  $WORK/gitleaks.tar.gz" | sha256sum -c - >/dev/null
else
  echo "$SHA256  $WORK/gitleaks.tar.gz" | shasum -a 256 -c - >/dev/null
fi
tar -xzf "$WORK/gitleaks.tar.gz" -C "$WORK" gitleaks

# 42 means "found something", so a crash (exit 1) is never read as a finding.
FOUND=42
scan() {
  "$WORK/gitleaks" "$@" --config .gitleaks.toml --redact --no-banner --exit-code "$FOUND"
}

# `docs` as well as `src`: a `paths` allowlist can hide a whole folder.
for dir in src docs; do
  mkdir -p "$WORK/planted/$dir"
  printf 'value: %s%s\n' 'ghp_' 'R7kQ2mX9vB4nT6wL1zC8pF3sH5jD0gYaEuKi' >"$WORK/planted/$dir/planted.txt"
  code=0
  scan dir "$WORK/planted/$dir" >/dev/null 2>&1 || code=$?
  if [[ "$code" != "$FOUND" ]]; then
    echo "secret-scan: the scanner missed a planted fake token in $dir/ (exit $code)." >&2
    echo "Check .gitleaks.toml: it needs [extend] useDefault = true and no broad 'paths'." >&2
    exit 1
  fi
done
echo "secret-scan: the scanner found the planted fake token."

echo "secret-scan: every file in the checkout"
scan dir .

if [[ "${GITHUB_EVENT_NAME:-}" == "pull_request" ]]; then
  # CI checks out the merge commit, so HEAD^1 is the base branch.
  if ! git rev-parse --quiet --verify 'HEAD^2' >/dev/null; then
    echo "secret-scan: HEAD is not the merge commit; check out with fetch-depth: 0." >&2
    exit 1
  fi
  echo "secret-scan: each commit in this pull request"
  scan git . --log-opts='HEAD^1..HEAD'
fi
