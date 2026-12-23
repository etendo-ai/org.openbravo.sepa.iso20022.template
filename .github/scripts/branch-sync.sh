#!/usr/bin/env bash
set -euo pipefail

DEVELOP="develop"
if git ls-remote --exit-code --heads origin main >/dev/null 2>&1; then
  MAIN="main"
else
  MAIN="master"
fi
git fetch -q origin "$DEVELOP" "$MAIN"
DEVELOP_SHA="$(git rev-parse "origin/$DEVELOP")"
MAIN_SHA="$(git rev-parse "origin/$MAIN")"

case "$EVENT_NAME" in
  push)
    case "$PUSH_REF" in
      "refs/heads/$DEVELOP") HEAD="$DEVELOP"; BASE="$MAIN" ;;
      "refs/heads/$MAIN") HEAD="$MAIN"; BASE="$DEVELOP" ;;
      *) echo "Push to $PUSH_REF: nothing to sync."; exit 0 ;;
    esac
    if [ "$MODULE_TESTS" != "false" ]; then
      echo "Waiting for Module Tests to pass on $HEAD before syncing it into $BASE."
      exit 0
    fi
    ;;
  status)
    if [ "$STATUS_SHA" = "$DEVELOP_SHA" ]; then
      HEAD="$DEVELOP"; BASE="$MAIN"
    elif [ "$STATUS_SHA" = "$MAIN_SHA" ]; then
      HEAD="$MAIN"; BASE="$DEVELOP"
    else
      echo "Module Tests passed on $STATUS_SHA, which is not the head of $DEVELOP or $MAIN: nothing to sync."
      exit 0
    fi
    ;;
  workflow_dispatch)
    HEAD="$DEVELOP"; BASE="$MAIN"
    ;;
  *)
    echo "Event $EVENT_NAME: nothing to sync."
    exit 0
    ;;
esac

HEAD_SHA="$(git rev-parse "origin/$HEAD")"
BASE_TREE="$(git rev-parse "origin/$BASE^{tree}")"
set +e
MERGE="$(git merge-tree --write-tree --name-only --no-messages "origin/$BASE" "origin/$HEAD")"
MERGE_RC=$?
set -e
[ "$MERGE_RC" -le 1 ] || exit "$MERGE_RC"
if [ "$MERGE_RC" -eq 0 ] && [ "$(echo "$MERGE" | head -1)" = "$BASE_TREE" ]; then
  echo "$BASE already has everything in $HEAD: nothing to sync."
  exit 0
fi

URL="$(gh pr list --base "$BASE" --head "$HEAD" --state open --json url --jq '.[0].url // empty')"
if [ -z "$URL" ]; then
  BODY="$(mktemp)"
  trap 'rm -f "$BODY"' EXIT
  {
    echo "Brings what entered \`$HEAD\` into \`$BASE\`, opened by the Branch sync workflow (ETP-6565)."
    echo ""
    echo "Commits that \`$BASE\` does not have yet:"
    echo ""
    git log --no-merges --format='- %h %s' "origin/$BASE..origin/$HEAD"
  } > "$BODY"
  URL="$(gh pr create --base "$BASE" --head "$HEAD" --title "Merge $HEAD into $BASE" --body-file "$BODY")"
  echo "Opened $URL"
else
  echo "Already open: $URL"
fi

if [ "$MERGE_RC" -ne 0 ]; then
  ASSIGNEE="$(gh api "repos/{owner}/{repo}/commits/$HEAD_SHA" --jq '.author.login // empty' 2>/dev/null || true)"
  case "$ASSIGNEE" in ""|*"[bot]"|etendobot|EtendoAI-bot) ;; *) gh pr edit "$URL" --add-assignee "$ASSIGNEE" || true ;; esac
  echo "::warning::$URL conflicts with $BASE in:"
  echo "$MERGE" | tail -n +2
  exit 0
fi

if gh pr merge "$URL" --merge; then
  echo "Merged $URL"
else
  echo "::warning::Could not merge $URL yet; it is retried when Module Tests passes again."
fi
