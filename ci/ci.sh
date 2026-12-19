#!/usr/bin/env bash
# ci.sh — the CI gate for the manager Go app + its Nix packaging.
# Adapted from the feralos project pattern (scripts/ci.sh there): one gate
# script, fail-fast steps, warn-only vulnerability scan, blocking secret
# scan + shellcheck + docs check. Differences forced by this repo's rules
# (MISSION.md): tools come from the flake-pinned nixpkgs via `nix shell`
# (cache.nixos.org + nixpkgs are on the download allowlist), no Python
# anywhere (no yamllint — actionlint covers the workflow instead), and the
# scope is manager/ + ci/ + the workflow + .devops/nix/rdna2.nix, never the
# upstream llama.cpp tree.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# gitleaks' allowlist and the shellcheck list below must stay in sync with
# .gitleaks.toml and the shellcheck job in .github/workflows/ci.yml.
COVERAGE_MIN="${COVERAGE_MIN:-70}"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }

# --- toolchain bootstrap -----------------------------------------------------
# Deterministic tools from the flake's locked nixpkgs (go, gcc for -race,
# golangci-lint v2, govulncheck, gitleaks, shellcheck, actionlint). Skipped
# when already inside the nix shell, or when nix is unavailable (then the
# host tools are used as-is — golangci-lint must then be v2 for the config).
if [ "${LLAMA_CI_IN_NIX_SHELL:-0}" != "1" ] && command -v nix >/dev/null 2>&1; then
  echo "=== entering pinned nix shell (flake.lock nixpkgs) ==="
  git config --global --add safe.directory "$ROOT" 2>/dev/null || true
  exec nix --extra-experimental-features "nix-command flakes" shell \
    --inputs-from "$ROOT" \
    nixpkgs#go nixpkgs#gcc nixpkgs#gawk nixpkgs#gnused nixpkgs#gnugrep nixpkgs#golangci-lint nixpkgs#govulncheck \
    nixpkgs#gitleaks nixpkgs#shellcheck nixpkgs#actionlint \
    --command env LLAMA_CI_IN_NIX_SHELL=1 bash ci/ci.sh "$@"
fi

for tool in go golangci-lint shellcheck; do
  command -v "$tool" >/dev/null 2>&1 ||
    fail "$tool not found (install via Nix: nix shell --inputs-from . nixpkgs#go nixpkgs#golangci-lint nixpkgs#shellcheck)"
done

OUT="$(mktemp -d)"
trap 'rm -rf "${OUT:?}"' EXIT

echo "=== CI gate: gofmt + vet + lint + test(-race,coverage) + build/smoke + govulncheck + secrets + shellcheck + docs + actionlint ==="

echo "=== gofmt ==="
FMT_DIRTY="$(gofmt -l manager)"
if [ -n "$FMT_DIRTY" ]; then
  echo "$FMT_DIRTY"
  fail "gofmt: unformatted files (run gofmt -w on the list above)"
fi
ok "gofmt clean"

echo "=== go vet ==="
(cd manager && go vet ./...) || fail "go vet failed"
ok "go vet passed"

echo "=== golangci-lint (v2 config: manager/.golangci.yml) ==="
(cd manager && golangci-lint run ./...) || fail "golangci-lint failed"
ok "golangci-lint passed"

echo "=== go test -race -cover (floor: ${COVERAGE_MIN}%) ==="
COVER_OUT="manager/cover.out"
(cd manager && go test -race -coverprofile="$ROOT/$COVER_OUT" -covermode=atomic ./...) ||
  fail "go test failed"
TOTAL_COVER="$(cd manager && go tool cover -func=cover.out | tail -n 1 | awk '{print $3}' | tr -d '%')"
echo "coverage: ${TOTAL_COVER}% (floor ${COVERAGE_MIN}%)"
awk -v c="$TOTAL_COVER" -v m="$COVERAGE_MIN" 'BEGIN { exit !(c + 0 >= m + 0) }' ||
  fail "coverage ${TOTAL_COVER}% below floor ${COVERAGE_MIN}% (raise tests, never lower the floor without an EVIDENCE entry)"
ok "go test passed with race detector, coverage above floor"

echo "=== builds + smoke ==="
(cd manager && go build -o "$OUT/llama-manager" .) || fail "build failed: llama-manager"
"$OUT/llama-manager" --help >/dev/null || fail "smoke: --help failed"
"$OUT/llama-manager" version >"$OUT/version.txt" || fail "smoke: version command failed"
grep -q "llama-manager 0.1.0" "$OUT/version.txt" || fail "smoke: version output mismatch"
"$OUT/llama-manager" opencode-config >"$OUT/opencode-config.txt" || fail "smoke: opencode-config failed"
grep -q "http://127.0.0.1:8080/v1" "$OUT/opencode-config.txt" || fail "smoke: opencode-config baseURL mismatch"
grep -q "ling-3.0-tiny" "$OUT/opencode-config.txt" || fail "smoke: opencode-config model id missing (default preset alias)"
ok "binary built, smoke checks passed"

echo "=== govulncheck (warning only, feralos pattern) ==="
if command -v govulncheck >/dev/null 2>&1; then
  if ! (cd manager && govulncheck ./...); then
    echo "WARN: govulncheck findings in manager/ (warning only, not blocking; stdlib CVEs track the pinned Go toolchain)"
  else
    ok "govulncheck passed"
  fi
else
  echo "WARN: govulncheck not found — skipping"
fi

echo "=== secret scan (blocking, scoped to this project's own paths) ==="
SCAN_DIRS=(manager ci .github .devops/nix)
if command -v gitleaks >/dev/null 2>&1; then
  for d in "${SCAN_DIRS[@]}"; do
    gitleaks dir "$d" --config .gitleaks.toml --no-banner --redact ||
      fail "gitleaks: secrets found in $d/ (see output above)"
  done
  ok "gitleaks clean"
else
  echo "gitleaks not found — falling back to the pattern scan"
  PATTERNS=(
    'AKIA[0-9A-Z]{16}'
    '-----BEGIN[[:space:]]*(RSA|EC|OPENSSH|DSA)[[:space:]]*PRIVATE KEY-----'
    'ghp_[0-9a-zA-Z]{36}'
    'gho_[0-9a-zA-Z]{36}'
    'sk-[0-9a-zA-Z]{32,}'
    'xox[baprs]-[0-9a-zA-Z]{10,}'
    $'(password|secret|api_key|apikey)[[:space:]]*[:=][[:space:]]*["\'][^"\']{8,}["\']'
  )
  BLOCKED=0
  for d in "${SCAN_DIRS[@]}"; do
    while IFS= read -r FILE; do
      [ -f "$FILE" ] || continue
      case "$FILE" in
        *_test.go) continue ;; # test fixtures only
      esac
      for PATTERN in "${PATTERNS[@]}"; do
        if grep -qiE -- "$PATTERN" "$FILE"; then
          echo "BLOCKED: $FILE matches secret pattern" >&2
          BLOCKED=1
        fi
      done
    done < <(find "$d" -type f ! -name 'cover.out')
  done
  if [ "$BLOCKED" -eq 1 ]; then
    fail "secret scan: remove the secrets above"
  fi
  ok "secret scan passed (grep fallback)"
fi

echo "=== ShellCheck + syntax (same list as the shellcheck job) ==="
SCRIPTS=(ci/ci.sh ci/docs_check.sh .githooks/pre-commit)
for s in "${SCRIPTS[@]}"; do
  shellcheck "$s" || fail "shellcheck failed on $s"
  bash -n "$s" || fail "bash -n failed on $s"
done
ok "shellcheck clean on ${#SCRIPTS[@]} scripts"

echo "=== docs check ==="
bash ci/docs_check.sh || fail "docs check failed"

echo "=== actionlint (workflow validity, blocking when available) ==="
if command -v actionlint >/dev/null 2>&1; then
  actionlint .github/workflows/ci.yml .github/workflows/nix.yml || fail "actionlint failed on the workflow files"
  ok "actionlint passed"
else
  echo "WARN: actionlint not found — skipping (install: nix shell nixpkgs#actionlint)"
fi

echo ""
echo "=== CI gate: ALL GREEN ==="
