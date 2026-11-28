#!/usr/bin/env bash
# Pull upstream DocuSeal (docusealco/docuseal, branch master) into a review branch
# and open ONE pull request into main. Never pushes to main, never merges.
#
# Env:
#   UPSTREAM_URL     upstream git URL      (default https://github.com/docusealco/docuseal.git)
#   UPSTREAM_BRANCH  upstream branch       (default master)
#   BASE_BRANCH      our branch            (default main)
#   SYNC_BRANCH      review branch         (default upstream-sync)
#   DRY_RUN=true     do the git work locally, print what would be pushed/opened,
#                    touch nothing remote (no push, no gh call that writes)
#   GH_TOKEN, GITHUB_REPOSITORY  required unless DRY_RUN=true
set -euo pipefail

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/docusealco/docuseal.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-master}"
BASE_BRANCH="${BASE_BRANCH:-main}"
SYNC_BRANCH="${SYNC_BRANCH:-upstream-sync}"
DRY_RUN="${DRY_RUN:-false}"
ISSUE_TITLE="Upstream sync has merge conflicts"
PR_TITLE="Sync upstream DocuSeal"

# In a GitHub fork, gh defaults to the PARENT repository (gh pr create would open
# the pull request on docusealco/docuseal). Pin every gh call to this repository.
REPO="${GITHUB_REPOSITORY:-}"
if [ "$DRY_RUN" != true ] && [ -z "$REPO" ]; then echo "GITHUB_REPOSITORY is required" >&2; exit 2; fi
gh() { command gh "$@" --repo "$REPO"; }

say() { printf '%s\n' "$*"; }
run_gh() { if [ "$DRY_RUN" = true ]; then say "[dry-run] gh $*"; else gh "$@"; fi; }

git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

git fetch --quiet origin "$BASE_BRANCH"
git fetch --quiet "$UPSTREAM_URL" "+refs/heads/${UPSTREAM_BRANCH}:refs/remotes/upstream/${UPSTREAM_BRANCH}"
UP="refs/remotes/upstream/${UPSTREAM_BRANCH}"
BASE="refs/remotes/origin/${BASE_BRANCH}"

NEW=$(git rev-list --count "${BASE}..${UP}")
say "upstream commits not yet in ${BASE_BRANCH}: ${NEW}"

MANUAL_TITLE="Upstream sync needs a manual merge"
find_issue() { # title (default: conflicts issue)
  [ "$DRY_RUN" = true ] && return 0
  local t="${1:-$ISSUE_TITLE}"
  gh issue list --state open --search "\"${t}\" in:title" --json number,title \
    --jq "[.[]|select(.title==\"${t}\")][0].number // empty"
}

if [ "$NEW" -eq 0 ]; then
  say "Nothing new upstream. No branch, no pull request."
  exit 0
fi

# Start from the existing review branch if there is one, so a human's conflict
# resolution or fixup commits are never discarded by a force push.
if git ls-remote --exit-code --heads origin "$SYNC_BRANCH" >/dev/null 2>&1; then
  git fetch --quiet origin "$SYNC_BRANCH"
  git checkout -q -B "$SYNC_BRANCH" "refs/remotes/origin/${SYNC_BRANCH}"
else
  git checkout -q -B "$SYNC_BRANCH" "$BASE"
fi

if git merge-base --is-ancestor "$UP" HEAD && git merge-base --is-ancestor "$BASE" HEAD; then
  say "Review branch already contains the latest upstream and ${BASE_BRANCH}. Nothing to push."
  PUSH_NEEDED=false
else
  PUSH_NEEDED=true
  merge_in() { # ref, message
    git merge-base --is-ancestor "$1" HEAD && return 0
    git merge --no-ff -m "$2" "$1"
  }
  CONFLICTS=""
  if ! merge_in "$BASE" "Merge ${BASE_BRANCH} into ${SYNC_BRANCH}" \
     || ! merge_in "$UP" "Merge upstream docusealco/docuseal ${UPSTREAM_BRANCH} (${NEW} commits)"; then
    CONFLICTS=$(git diff --name-only --diff-filter=U)
    git merge --abort || true
  fi

  if [ -n "$CONFLICTS" ]; then
    say "MERGE CONFLICTS in:"; say "$CONFLICTS"
    BODY=$(printf 'The daily upstream sync could not merge `%s` of docusealco/docuseal into `%s` cleanly.\n\nConflicting files:\n\n%s\n\nUpstream commits waiting (%s):\n\n%s\n\nTo resolve: merge upstream locally, fix the files above, push the result to `%s` and open a pull request into `%s`. This issue is updated on every run and closed automatically once a sync merges cleanly.\n' \
      "$UPSTREAM_BRANCH" "$BASE_BRANCH" "$(printf '%s\n' "$CONFLICTS" | sed 's/^/- `/; s/$/`/')" "$NEW" \
      "$(git log --no-merges --format='- %h %s' "${BASE}..${UP}" | head -100)" "$SYNC_BRANCH" "$BASE_BRANCH")
    N=$(find_issue)
    if [ -n "$N" ]; then run_gh issue edit "$N" --body "$BODY"; else run_gh issue create --title "$ISSUE_TITLE" --body "$BODY"; fi
    exit 0
  fi
  # GITHUB_TOKEN can never push a commit that changes .github/workflows; the push
  # would be refused. Detect it first and hand the batch to a human instead.
  if git rev-parse -q --verify "refs/remotes/origin/${SYNC_BRANCH}" >/dev/null; then
    PUSHBASE="refs/remotes/origin/${SYNC_BRANCH}"; else PUSHBASE="$BASE"; fi
  WF=$(git log --no-merges --name-only --format= "${PUSHBASE}..HEAD" -- .github/workflows | sort -u)
  if [ -n "$WF" ]; then
    say "Upstream touches workflow files; GITHUB_TOKEN cannot push them:"; say "$WF"
    BODY=$(printf 'The daily upstream sync merged cleanly, but the batch changes workflow files, and the default Actions token is never allowed to push those, so nothing was pushed.\n\nWorkflow files changed upstream:\n\n%s\n\nUpstream commits waiting (%s):\n\n%s\n\nTo land it: merge `%s` of docusealco/docuseal into `%s` locally (keep our workflow files unless the upstream change is wanted), push the result to `%s` and open a pull request into `%s`. This issue is updated on every run and closed automatically once a sync can be pushed.\n' \
      "$(printf '%s\n' "$WF" | sed 's/^/- `/; s/$/`/')" "$NEW" "$(git log --no-merges --format='- %h %s' "${BASE}..${UP}" | head -100)" \
      "$UPSTREAM_BRANCH" "$BASE_BRANCH" "$SYNC_BRANCH" "$BASE_BRANCH")
    N=$(find_issue "$MANUAL_TITLE")
    if [ -n "$N" ]; then run_gh issue edit "$N" --body "$BODY"; else run_gh issue create --title "$MANUAL_TITLE" --body "$BODY"; fi
    exit 0
  fi
  [ "$DRY_RUN" = true ] && say "[dry-run] would: git push origin ${SYNC_BRANCH}" || git push origin "$SYNC_BRANCH"
fi

# Clean merge: close any stale conflict issue.
N=$(find_issue "$MANUAL_TITLE")
[ -n "${N:-}" ] && run_gh issue close "$N" --comment "A sync can be pushed again; see the sync pull request."
N=$(find_issue)
[ -n "${N:-}" ] && run_gh issue close "$N" --comment "Latest upstream now merges cleanly; see the sync pull request."

FILES=$(git diff --name-status "${BASE}...HEAD" | head -300)
COUNT=$(git diff --name-only "${BASE}...HEAD" | wc -l | tr -d ' ')
BODY=$(printf 'Automated merge of `%s` from docusealco/docuseal into `%s`.\n\n**Review before merging.** Upstream changes can switch back on DocuSeal features this fork deliberately turned off (hosted-product behaviour, branding, third-party calls). Nothing here is merged automatically.\n\n### Upstream commits (%s)\n\n%s\n\n### Files changed (%s)\n\n```\n%s\n```\n' \
  "$UPSTREAM_BRANCH" "$BASE_BRANCH" "$NEW" \
  "$(git log --no-merges --format='- %h %s' "${BASE}..${UP}" | head -100)" "$COUNT" "$FILES")
BODY="${BODY:0:60000}"

# A pull request opened or pushed with GITHUB_TOKEN does not start pull_request
# workflows; workflow_dispatch is the documented exception, so run CI on the branch.
dispatch_ci() {
  say "Dispatching ci.yml on ${SYNC_BRANCH}"
  run_gh workflow run ci.yml --ref "$SYNC_BRANCH"
}

EXISTING=""
if [ "$DRY_RUN" != true ]; then
  EXISTING=$(gh pr list --head "$SYNC_BRANCH" --base "$BASE_BRANCH" --state open --json number --jq '.[0].number // empty')
fi
if [ -n "$EXISTING" ]; then
  say "Updating pull request #${EXISTING}"
  gh pr edit "$EXISTING" --title "$PR_TITLE" --body "$BODY"
  [ "$PUSH_NEEDED" = true ] && dispatch_ci
elif [ "$DRY_RUN" = true ]; then
  say "[dry-run] would open PR '${PR_TITLE}' ${SYNC_BRANCH} -> ${BASE_BRANCH}"; say "$BODY"; dispatch_ci
else
  if gh pr create --base "$BASE_BRANCH" --head "$SYNC_BRANCH" --title "$PR_TITLE" --body "$BODY"; then
    dispatch_ci
  else
    # e.g. the repository forbids Actions from creating pull requests. The branch
    # is pushed; say so loudly.
    say "::error::Could not open the pull request. Branch ${SYNC_BRANCH} is pushed; open the PR by hand or enable Actions to create pull requests."
    N=$(gh issue list --state open --search '"Upstream sync needs a pull request" in:title' --json number,title --jq '[.[]|select(.title=="Upstream sync needs a pull request")][0].number // empty')
    MSG="Branch \`${SYNC_BRANCH}\` holds ${NEW} upstream commits merged into \`${BASE_BRANCH}\`, but the workflow could not open a pull request (Actions may not be allowed to create pull requests in this repository). Open one from that branch."
    if [ -n "$N" ]; then gh issue comment "$N" --body "$MSG"; else gh issue create --title "Upstream sync needs a pull request" --body "$MSG"; fi
    exit 1
  fi
fi
