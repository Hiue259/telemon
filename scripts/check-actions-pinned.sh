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

# Strip a YAML comment that starts a line or follows whitespace outside quotes.
strip_yaml_comment() {
    local line="$1" out="" quote="" ch i
    for ((i=0; i<${#line}; i++)); do
        ch="${line:i:1}"
        if [[ -z "$quote" ]]; then
            # A YAML quote starts a quoted scalar only at a token boundary;
            # an apostrophe inside an unquoted word (don't) is ordinary text.
            if [[ "$ch" == "'" || "$ch" == '"' ]]; then
                if (( i == 0 )) || [[ "${line:i-1:1}" == " " || "${line:i-1:1}" == $'\t' || "${line:i-1:1}" == "{" || "${line:i-1:1}" == "[" || "${line:i-1:1}" == "," || "${line:i-1:1}" == ":" ]]; then
                    quote="$ch"
                    out+="$ch"
                    continue
                fi
            fi
            if [[ "$ch" == "#" ]]; then
                if (( i == 0 )) || [[ "${line:i-1:1}" == " " || "${line:i-1:1}" == $'\t' ]]; then
                    break
                fi
            fi
            out+="$ch"
        else
            out+="$ch"
            if [[ "$quote" == '"' && "$ch" == '\' ]]; then
                if (( i + 1 < ${#line} )); then
                    i=$((i + 1))
                    out+="${line:i:1}"
                fi
                continue
            fi
            if [[ "$quote" == "'" && "$ch" == "'" && "${line:i+1:1}" == "'" ]]; then
                out+="'"
                i=$((i + 1))
                continue
            fi
            if [[ "$ch" == "$quote" ]]; then
                quote=""
            fi
        fi
    done
    printf '%s' "$out"
}

# Validate one action reference and print UNPINNED when it violates policy.
check_ref() {
    local file="$1" line_no="$2" ref="$3"
    case "$ref" in
        # Reusable workflows/actions inside this repository
        ./*) return 0 ;;
        # Container images are pinned by the workflow author, not a tag we can check
        docker://*) return 0 ;;
        # GitHub-maintained actions may use a major version tag or a full SHA
        actions/*)
            if [[ "$ref" =~ ^actions/[^@]+@(v[0-9]+|[0-9a-f]{40})$ ]]; then
                return 0
            fi
            ;;
    esac
    if [[ ! "$ref" =~ ^[^@]+@[0-9a-f]{40}$ ]]; then
        printf 'UNPINNED: %s:%s: %s (pin to a 40-character commit SHA)\n' \
            "$file" "$line_no" "$ref" >&2
        return 1
    fi
    return 0
}

# Check one workflow file. Prints every offending reference and returns 1 when
# at least one was found.
check_workflow() {
    local file="$1"
    local line_no=0
    local line ref failures=0
    local uses_re='(^|[[:space:]{,\[?-])["'"'"']?uses["'"'"']?[[:space:]]*:[[:space:]]*([^[:space:],}]+)'
    local uses_only_re='(^|[[:space:]{,\[?-])["'"'"']?uses["'"'"']?[[:space:]]*:[[:space:]]*$'
    local block_scalar_indent=""
    local pending_uses=false
    local pending_line=0

    while IFS= read -r line; do
        line_no=$((line_no + 1))

        # Skip the indented body of a run: | / run: > block scalar
        if [[ -n "$block_scalar_indent" ]]; then
            local indent="${line%%[! ]*}"
            indent=${#indent}
            if [[ -z "${line//[[:space:]]/}" ]] || (( indent > block_scalar_indent )); then
                continue
            fi
            block_scalar_indent=""
        fi

        line=$(strip_yaml_comment "$line")
        local trimmed="${line#"${line%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        [[ -z "$trimmed" ]] && continue

        # Start of a block scalar value: skip its indented body. A compact
        # sequence item (`- key: |`) has its sibling keys two columns in, so
        # the scalar content is indented past that column. A uses: block
        # scalar is an action reference, not ordinary script text.
        if [[ "$trimmed" =~ ^(- )?([A-Za-z0-9_-]+):[[:space:]]*[\|\>][0-9+-]*$ ]]; then
            local scalar_key="${BASH_REMATCH[2]}"
            if [[ "$scalar_key" == "uses" ]]; then
                pending_uses=true
                pending_line=$line_no
                continue
            fi
            local lead="${line%%[! ]*}"
            block_scalar_indent=${#lead}
            [[ "$trimmed" == "- "* ]] && block_scalar_indent=$((block_scalar_indent + 2))
            continue
        fi

        # Skip shell/command values that might contain the literal text uses:
        case "$trimmed" in
            run:*|'- run:'*) continue ;;
        esac

        # A uses key whose value is on the next line
        if [[ "$trimmed" =~ $uses_only_re ]]; then
            pending_uses=true
            pending_line=$line_no
            continue
        fi
        if [[ "$pending_uses" == "true" ]]; then
            pending_uses=false
            ref="$trimmed"
            ref="${ref//[[:space:]]/}"
            ref="${ref%]}"
            ref="${ref%,}"
            ref="${ref%\}}"
            ref="${ref//\"/}"
            ref="${ref//\'/}"
            check_ref "$file" "$pending_line" "$ref" || failures=$((failures + 1))
            continue
        fi

        local scan="$trimmed" offset=0
        while [[ "$scan" =~ $uses_re ]]; do
            local match="${BASH_REMATCH[0]}"
            local prefix_local="${scan%%"$match"*}"
            local match_start=$((offset + ${#prefix_local}))
            local prefix="${trimmed:0:match_start}"
            ref="${BASH_REMATCH[2]}"
            scan="${scan#*"$match"}"
            offset=$((match_start + ${#match}))
            ref="${ref//[[:space:]]/}"
            ref="${ref%]}"
            ref="${ref%,}"
            ref="${ref//\"/}"
            ref="${ref//\'/}"
            # Ignore text inside a quoted scalar/value position. Quote state is
            # always computed from the start of the line so skipping one match
            # cannot lose the enclosing quote state (#95).
            local _q="" _esc=false _pch _j=0
            while (( _j < ${#prefix} )); do
                _pch="${prefix:_j:1}"
                if [[ -z "$_q" ]]; then
                    if [[ "$_pch" == "'" || "$_pch" == '"' ]]; then
                        if (( _j == 0 )) || [[ "${prefix:_j-1:1}" == " " || "${prefix:_j-1:1}" == "{" || "${prefix:_j-1:1}" == "[" || "${prefix:_j-1:1}" == "," || "${prefix:_j-1:1}" == ":" ]]; then
                            _q="$_pch"
                        fi
                    fi
                    _j=$((_j + 1))
                elif [[ "$_q" == '"' ]]; then
                    if [[ "$_esc" == "true" ]]; then
                        _esc=false
                        _j=$((_j + 1))
                    elif [[ "$_pch" == '\' ]]; then
                        _esc=true
                        _j=$((_j + 1))
                    elif [[ "$_pch" == '"' ]]; then
                        _q=""
                        _j=$((_j + 1))
                    else
                        _j=$((_j + 1))
                    fi
                else
                    if [[ "$_pch" == "'" && "${prefix:_j+1:1}" == "'" ]]; then
                        _j=$((_j + 2))
                    elif [[ "$_pch" == "'" ]]; then
                        _q=""
                        _j=$((_j + 1))
                    else
                        _j=$((_j + 1))
                    fi
                fi
            done
            [[ -n "$_q" ]] && continue
            if [[ "$prefix" == *:* && "$prefix" != *","* && "$prefix" != *"{"* && "$prefix" != *"["* ]]; then
                continue
            fi
            check_ref "$file" "$line_no" "$ref" || failures=$((failures + 1))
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
