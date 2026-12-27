#!/usr/bin/env bash
# =============================================================================
# Telemon -- Enforce the GitHub Actions pinning policy
# =============================================================================
# CONTRIBUTING.md requires every third-party action to be pinned to a full
# commit SHA, with the version in a trailing comment; only GitHub-maintained
# actions (actions/*) may use a major version tag.
#
# Why this exists: the first pinning fix covered the one action that broke CI
# and nothing enforced the rule, so two more actions (the release publisher and
# the markdown linter) kept using mutable tags. A retagged or compromised action
# runs arbitrary code in CI, and the release job runs with contents: write, so
# the compromise path ends in what users download (GH #30). CI runs this script
# on every push/PR.
#
# Usage: bash scripts/check-actions-pinned.sh [workflows-dir]
# Exit: 0 all pinned, 1 at least one unpinned reference, 2 no workflow dir
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKFLOWS_DIR="${1:-${SCRIPT_DIR}/../.github/workflows}"

# Check one workflow file. Prints every offending reference and returns 1 when
# at least one was found.
check_workflow() {
    local file="$1"
    local line_no=0
    local line ref failures=0

    local uses_re='(^|[[:space:]{,-])["'"'"']?uses["'"'"']?[[:space:]]*:[[:space:]]*([^[:space:],}]+)'
    while IFS= read -r line; do
        line_no=$((line_no + 1))
        # Strip a YAML comment before looking for uses. A line can hold more
        # than one reference in flow style, and uses may be indented inside a
        # flow mapping, a compact sequence, have spaces before the colon, or
        # quote the key (#95). Skip run: values so embedded text is not read
        # as a real action reference.
        line="${line%%#*}"
        local trimmed="${line#"${line%%[![:space:]]*}"}"
        case "$trimmed" in
            run:*) continue ;;
        esac
        local scan="$line"
        while [[ "$scan" =~ $uses_re ]]; do
            ref="${BASH_REMATCH[2]}"
            scan="${scan#*"${BASH_REMATCH[0]}"}"
            ref="${ref//[[:space:]]/}"
            ref="${ref%]}"
            ref="${ref//\"/}"
            ref="${ref//\'/}"

            case "$ref" in
                # Reusable workflows/actions inside this repository
                ./*) continue ;;
                # Container images are pinned by the workflow author, not a tag we can check
                docker://*) continue ;;
                # GitHub-maintained actions may use a major version tag or a
                # full commit SHA, never a mutable branch name (CONTRIBUTING.md)
                actions/*)
                    if [[ "$ref" =~ ^actions/[^@]+@(v[0-9]+|[0-9a-f]{40})$ ]]; then
                        continue
                    fi
                    ;;
            esac

            if [[ ! "$ref" =~ ^[^@]+@[0-9a-f]{40}$ ]]; then
                printf 'UNPINNED: %s:%s: %s (pin to a 40-character commit SHA)\n' \
                    "$file" "$line_no" "$ref" >&2
                failures=$((failures + 1))
            fi
        done
    done < "$file"

    [[ "$failures" -eq 0 ]]
}

main() {
    if [[ ! -d "$WORKFLOWS_DIR" ]]; then
        echo "check-actions-pinned: no workflows directory at '${WORKFLOWS_DIR}'" >&2
        exit 2
    fi

    local file files=0 failures=0
    for file in "$WORKFLOWS_DIR"/*.yml "$WORKFLOWS_DIR"/*.yaml; do
        [[ -f "$file" ]] || continue
        files=$((files + 1))
        check_workflow "$file" || failures=$((failures + 1))
    done

    if [[ "$failures" -gt 0 ]]; then
        echo "check-actions-pinned: ${failures} workflow file(s) reference a mutable action tag — see CONTRIBUTING.md" >&2
        exit 1
    fi

    echo "check-actions-pinned: OK (${files} workflow file(s), every third-party action pinned to a commit SHA)"
}

main "$@"
