#!/bin/bash
# Post the `agent-review` commit status on a pull request's head commit.
# Branch protection requires only `Gate`; the squad's Leader enables auto-merge
# once this status is green too. The maintainer's own PRs do not need it.
#
#   agent-review.sh PR approve "summary"   the squad's Reviewer, after review
#   agent-review.sh PR reject  "summary"   changes needed (status: failure)
#   agent-review.sh PR maintainer "note"   the maintainer, for a risky change
#
# `approve` posts success only when .github/scripts/agent-risk.py finds no
# risky path in the pull request; otherwise it posts pending, naming the
# paths, and the change waits for the maintainer. The status belongs to the
# head commit, so a new push needs a new review.
#
# Needs gh signed in with a token that may write commit statuses on this
# repository (AGENT_REVIEW_TOKEN, or GH_TOKEN as usual). `maintainer` refuses
# to run under AGENT_REVIEW_TOKEN, so the Reviewer cannot use it.
set -euo pipefail
cd "$(dirname "$0")/../.."

pr="${1:?usage: agent-review.sh PR approve|reject|maintainer SUMMARY}"
verdict="${2:?usage: agent-review.sh PR approve|reject|maintainer SUMMARY}"
summary="${3:-}"
if [[ -n "${AGENT_REVIEW_TOKEN:-}" ]]; then
    if [[ "$verdict" == "maintainer" ]]; then
        echo "maintainer approval needs the maintainer's own gh login" >&2
        exit 2
    fi
    export GH_TOKEN="$AGENT_REVIEW_TOKEN"
fi

repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
head="$(gh pr view "$pr" --json headRefOid -q .headRefOid)"
paths="$(gh pr diff "$pr" --name-only)"

target_url="$(gh pr view "$pr" --json url -q .url)"
case "$verdict" in
    approve)
        if found="$(printf '%s\n' "$paths" | python3 .github/scripts/agent-risk.py)"; then
            state=success
            description="${summary:-Reviewed by the squad}"
        else
            state=pending
            description="Needs the maintainer: $(printf '%s' "$found" | cut -d: -f1 | head -3 | paste -sd, -)"
            printf 'Risky paths, left to the maintainer:\n%s\n' "$found" >&2
        fi
        ;;
    reject)
        state=failure
        description="${summary:-Changes requested by the squad}"
        ;;
    maintainer)
        state=success
        description="${summary:-Approved by the maintainer}"
        ;;
    *)
        echo "unknown verdict: $verdict" >&2
        exit 2
        ;;
esac

# GitHub keeps 140 characters of a status description.
description="${description:0:140}"
gh api --silent "repos/$repo/statuses/$head" \
    -f state="$state" -f context=agent-review \
    -f description="$description" -f target_url="$target_url"
echo "agent-review: $state on ${head:0:7} ($description)"
