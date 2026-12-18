#!/usr/bin/env bash
# The GitHub side of .github/workflows/upstream-watch.yml. Mechanical only: it runs watch.mjs,
# pushes one branch with the convertible changes, and opens or updates one Issue, found again by
# label and title, so a daily run never adds a duplicate. It opens no PR: a PR is made from the
# Issue (by a person or a worker they start), which also runs the usual pull_request checks.
#
#   github.sh branch  write the convertible changes to the map and Swift and push them to $BRANCH
#   github.sh issue   open, update, or close the Issue
#
# Environment: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_SERVER_URL, GITHUB_RUN_ID, RUNNER_TEMP, BRANCH,
# BASE, LABEL. For issue also CHECK_RESULT, CHECK_FAILED, BRANCH_RESULT, BRANCH_FAILED. issue writes
# url=<Issue URL> to GITHUB_OUTPUT when it opened or updated the Issue.
set -euo pipefail
cd "$(dirname "$0")/.."

report="$RUNNER_TEMP/report"
run_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

branch() {
  node upstream/watch.mjs check --out "$report"
  [ "$(cat "$report/convertible")" != 0 ] || { echo "nothing convertible"; return 0; }
  node upstream/watch.mjs update

  git config user.name "github-actions[bot]"
  git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
  git switch --create "$BRANCH"
  git add upstream-map.json ../../Packages/MeetingSpeakers/Sources/MeetModel/UpstreamMarkers.swift
  git commit --quiet --message "Update Meet markers from Vexa and Anarlog main"

  remote="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
  if git fetch --quiet "$remote" "$BRANCH" 2>/dev/null && git diff --quiet FETCH_HEAD HEAD; then
    echo "$BRANCH already holds this change"
  else
    git push --quiet --force "$remote" "HEAD:refs/heads/$BRANCH"
  fi
}

issue() {
  title="上流（Vexa / Anarlog）の Meet 目印: 人の確認が必要"
  body="$report/issue-body.md"
  mkdir -p "$report"
  : >"$body"
  if ! node upstream/watch.mjs check --out "$report" >/dev/null; then
    printf '## Why\n\n見張りのスクリプトが途中で失敗しました。実行ログを見てください。\n' >>"$body"
  elif [ -s "$report/issue.md" ]; then
    cat "$report/issue.md" >>"$body"
    if [ "$(cat "$report/convertible")" != 0 ]; then
      compare="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/compare/$BASE...$BRANCH"
      # shellcheck disable=SC2016 # the backticks are Markdown
      if [ "$BRANCH_RESULT" = success ] && [ "$BRANCH_FAILED" != true ]; then
        printf '\n\n## 直したブランチ\n\n- ブランチ: `%s`（`%s` から作成、push 済み）\n- 比較: %s\n- PR はこのブランチを head、`%s` を base にして作ってください。ブランチは見張りが毎日上書きするので、手で直すときは別ブランチにしてください。\n' \
          "$BRANCH" "$BASE" "$compare" "$BASE" >>"$body"
      else
        printf '\n\n## 直したブランチ\n\nブランチ `%s` の push に失敗しました（%s）。`experiments/meet-speaker` で `node upstream/watch.mjs update` を実行すると、同じ変更を作れます。\n' \
          "$BRANCH" "$BRANCH_RESULT" >>"$body"
      fi
    fi
  fi
  if [ "$CHECK_RESULT" != success ] || [ "$CHECK_FAILED" = true ]; then
    printf '\n\n## 見張りのジョブの失敗\n\n比較のジョブが失敗しました（%s）。\n' "$CHECK_RESULT" >>"$body"
  fi

  gh label create "$LABEL" --color FBCA04 \
    --description "upstream-watch が開いた Issue（Vexa と Anarlog の目印の見張り）" --force >/dev/null
  number=$(TITLE="$title" gh issue list --label "$LABEL" --state open --json number,title \
    --jq 'map(select(.title == env.TITLE)) | .[0].number // empty')
  if [ ! -s "$body" ]; then
    if [ -n "$number" ]; then
      gh issue comment "$number" --body "上流の見張りで、確認が必要なものは無くなりました。閉じます。 $run_url"
      gh issue close "$number" --reason completed
    fi
    return 0
  fi
  printf '\n\n見張りの実行: %s\n' "$run_url" >>"$body"
  if [ -n "$number" ]; then
    gh issue edit "$number" --body-file "$body" >/dev/null
    url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/issues/$number"
  else
    url=$(gh issue create --title "$title" --label "$LABEL" --body-file "$body")
  fi
  echo "$url"
  # The workflow fails its last step on this, so Orca's github.ci_failed wakes whoever acts on it.
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "url=$url" >>"$GITHUB_OUTPUT"; fi
}

"$@"
