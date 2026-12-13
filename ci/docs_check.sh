#!/usr/bin/env bash
# docs_check.sh — relative Markdown links in manager/README.md must resolve,
# and the repo paths the README references must exist. Pure bash/grep, no
# Python (adapted from feralos scripts/docs_check.sh, scoped to this repo's
# own docs — the upstream llama.cpp README tree is out of scope).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail=0
README="manager/README.md"

# Relative links: ](target) where target is not http(s):, mailto:, #anchor
# or an absolute path. Anchors (#...) are stripped before the existence test.
# Extracted to a temp file first: a failing extraction pipeline inside
# process substitution would otherwise pass silently with zero links.
links_tmp="$(mktemp)"
trap 'rm -f "$links_tmp"' EXIT
# grep exits 1 when there are simply no links (legit); any other failure
# (missing tool, unreadable file) aborts via pipefail + set -e.
{ grep -oE '\]\([^)[:space:]]+' "$README" || [ $? -eq 1 ]; } |
  sed 's/^](//' | grep -vE '^(https?://|mailto:|#|/)' >"$links_tmp" || [ $? -eq 1 ]
if [ ! -s "$links_tmp" ]; then
  echo "docs_check: no relative links in $README (path checks still run)"
else
  while IFS= read -r link; do
    target="${link%%#*}"
    [ -z "$target" ] && continue
    if [ ! -e "manager/$target" ]; then
      echo "docs_check: broken relative link in $README -> $link" >&2
      fail=1
    fi
  done <"$links_tmp"
fi

# Paths the README names as load-bearing references.
for p in harness/fetch-model.sh .devops/nix/rdna2.nix manager/manifest.go manager/go.mod manager/.golangci.yml; do
  if [ ! -e "$p" ]; then
    echo "docs_check: referenced path missing: $p" >&2
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "docs_check: manager/README.md links and referenced paths ok"
