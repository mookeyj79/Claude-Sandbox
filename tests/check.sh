#!/usr/bin/env bash
# The repo's checks, the same ones CI runs. From the repo root:
#   tests/check.sh          lint, then tests
#   tests/check.sh lint     ShellCheck, plus the text checks
#   tests/check.sh text     .ps1 files must be ASCII, SKILL.md frontmatter quoted (grep and awk only)
#   tests/check.sh test     bats, then the OpenCode plugin tests
#   tests/check.sh plugins  the OpenCode plugin tests (bun test); skipped when bun isn't installed
# PowerShell (Pester, PSScriptAnalyzer) runs only in CI, on Windows.
set -u
cd "$(dirname "$0")/.." || exit 1
what="${1:-all}"

need() {
    command -v "$1" >/dev/null 2>&1 && return 0
    if command -v apt-get >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        echo "check: installing $1" >&2
        { sudo apt-get install -y "$1" || { sudo apt-get update && sudo apt-get install -y "$1"; }; } >/dev/null 2>&1
    fi
    command -v "$1" >/dev/null 2>&1 || { echo "check: $1 is missing; install it first" >&2; exit 1; }
}

lint() {
    need shellcheck
    shellcheck -x agent-sandbox.sh claude-sandbox.sh install.sh tests/fake-tools/* sandbox/setup.sh sandbox/launch.sh sandbox/statusline.sh tests/helpers.bash tests/check.sh .githooks/pre-commit || return 1
    text
}

text() {
    # Windows PowerShell 5.1 reads a .ps1 without a BOM as ANSI, so any non-ASCII byte is garbled.
    if LC_ALL=C grep -n "$(printf '[\200-\377]')" ./*.ps1 tests/*.ps1; then
        echo "check: the lines above have non-ASCII characters; .ps1 files must be ASCII" >&2
        return 1
    fi
    # sbx parses SKILL.md frontmatter as strict YAML: an unquoted value with ": " or " #" in it
    # is rejected and the skill is skipped. Quote such values.
    if awk 'FNR == 1 { fm = ($0 == "---"); next }
            fm && $0 == "---" { fm = 0 }
            fm && match($0, /^[A-Za-z_-]+: /) {
                v = substr($0, RLENGTH + 1)
                if (v !~ /^["\047]/ && (v ~ /: / || v ~ / #/)) { print FILENAME ":" FNR ": " $0; bad = 1 }
            }
            END { exit !bad }' skills/*/SKILL.md; then
        echo "check: quote the value on the SKILL.md frontmatter lines above" >&2
        return 1
    fi
}

tests() {
    need bats
    bats tests/ && plugins
}

# OpenCode runs its plugins with Bun; each test calls a plugin's hook with fake inputs. CI always
# has bun, so a missing one fails there; here it's optional (Debian: apt-get install bun from the
# DHI repository).
plugins() {
    if ! command -v bun >/dev/null 2>&1; then
        [ -z "${CI:-}" ] || { echo "check: bun is missing; install it first" >&2; return 1; }
        echo "check: bun isn't installed, so the OpenCode plugin tests were skipped (CI runs them)" >&2
        return 0
    fi
    bun test tests/
}

case "$what" in
    lint) lint ;;
    text) text ;;
    test) tests ;;
    plugins) plugins ;;
    all)  lint && tests ;;
    *)    echo "usage: tests/check.sh [lint|text|test|plugins]" >&2; exit 2 ;;
esac
