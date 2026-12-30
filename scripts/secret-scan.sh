#!/usr/bin/env bash
# Secret scan. CI runs this; by hand: `bash scripts/secret-scan.sh`.
#
#   1. Prove the scanner works: with this repo's own .gitleaks.toml it must find
#      a planted fake token and a planted database password. A config with no
#      rules reports "no leaks found" over anything, so a broken scan looks
#      exactly like a clean one.
#   2. Scan every file git tracks, as staged. Ignored files such as .env.local
#      are left out: they are meant to hold secrets. Gitleaks itself skips
#      images, fonts, lockfiles and its own config.
#   3. On a pull request, scan each of its commits as well: a secret added in
#      one commit and deleted in the next is still on GitHub.
#
# Older history is not scanned, so an old, already rotated key cannot turn every
# pull request red. The version is pinned: new rules in a release would
# otherwise fail an unrelated change.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
CONFIG="$PWD/.gitleaks.toml"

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

curl -sSfL --retry 3 --retry-all-errors --connect-timeout 15 --max-time 120 -o "$WORK/gitleaks.tar.gz" \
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
  "$WORK/gitleaks" "$@" --config "$CONFIG" --redact --verbose --no-banner --exit-code "$FOUND"
}

# A `paths` entry stops matching files from being opened at all, whatever they
# hold, and the planted secrets below cannot notice every such folder.
if grep -Eq '^[[:space:]]*paths[[:space:]]*=' "$CONFIG"; then
  echo "secret-scan: .gitleaks.toml has a 'paths' entry, which hides whole files." >&2
  echo "Allow the one exact fake value with 'regexes' instead." >&2
  exit 1
fi

# Written in halves so that this file does not trip the scan.
plant() {
  mkdir -p "$WORK/planted/$1"
  printf '%s%s\n' "$2" "$3" >"$WORK/planted/$1/planted.txt"
  local code=0
  (cd "$WORK/planted/$1" && scan dir .) >/dev/null 2>&1 || code=$?
  if [[ "$code" != "$FOUND" ]]; then
    echo "secret-scan: the scanner missed a planted fake $1 (exit $code)." >&2
    echo "Check .gitleaks.toml: it needs [extend] useDefault = true and its own [[rules]]." >&2
    exit 1
  fi
}
plant token 'value: ghp_' 'R7kQ2mX9vB4nT6wL1zC8pF3sH5jD0gYaEuKi'
plant database-password 'postgresql://app:' 'vR7kQ2mX9vB4nT6wL1zC8pF3@db.example.com:5432/app'
echo "secret-scan: the scanner found the planted fake token and database password."

echo "secret-scan: every tracked file"
git checkout-index --all --prefix="$WORK/tree/"
(cd "$WORK/tree" && scan dir .)

if [[ "${GITHUB_EVENT_NAME:-}" == "pull_request" ]]; then
  # CI checks out the merge commit, so HEAD^1 is the base branch.
  if ! git rev-parse --quiet --verify 'HEAD^2' >/dev/null; then
    echo "secret-scan: HEAD is not the merge commit; check out with fetch-depth: 0." >&2
    exit 1
  fi
  echo "secret-scan: each commit in this pull request"
  # --remerge-diff: git shows no changes for a merge commit by default, so a
  # secret typed while resolving a conflict would be missed. Checked first,
  # because an older git (before 2.35) does not know the option.
  git log -1 --remerge-diff --format= HEAD >/dev/null
  scan git . --log-opts='--remerge-diff HEAD^1..HEAD'
fi
