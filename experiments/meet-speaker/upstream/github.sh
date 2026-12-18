#!/usr/bin/env bash
# The GitHub side of .github/workflows/upstream-watch.yml. Mechanical only: it runs watch.mjs and
# opens or updates one PR and one Issue, found again by branch and by label, so a daily run never
# adds a duplicate.
#
#   github.sh pr      update the map on $BRANCH and open or update the PR into $BASE
#   github.sh issue   open, update, or close the Issue for what a person has to look at
#
# Environment: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_SERVER_URL, GITHUB_RUN_ID, RUNNER_TEMP, BRANCH,
# BASE, LABEL. For pr also DISPATCH_TOKEN (see the workflow) and PUSH_IS_BOT ("true" when GH_TOKEN
# is the workflow's GITHUB_TOKEN). For issue also CHECK_RESULT, CHECK_FAILED, PR_RESULT, PR_FAILED.
set -euo pipefail
cd "$(dirname "$0")/.."

report="$RUNNER_TEMP/report"
run_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

ensure_label() {
  gh label create "$LABEL" --color FBCA04 \
    --description "upstream-watch が開いた PR と Issue（Vexa と Anarlog の目印の見張り）" --force >/dev/null
}

pr() {
  node upstream/watch.mjs check --out "$report"
  [ -s "$report/pr.md" ] || { echo "nothing convertible"; return 0; }
  fingerprint=$(cat "$report/fingerprint")

  # The same diff never gets a second PR: an open one is updated below, and a closed or merged
  # one means a person already decided on it.
  ensure_label
  decided=$(FP="upstream-watch:diff=$fingerprint" gh pr list --label "$LABEL" --state all --limit 100 \
    --json number,state,body --jq 'map(select(.state != "OPEN" and (.body | contains(env.FP)))) | .[0].number // empty')
  if [ -n "$decided" ]; then
    echo "PR #$decided already settled this diff ($fingerprint); not opening another"
    return 0
  fi

  node upstream/watch.mjs update
  { cat "$report/pr.md"; printf '\n\n見張りの実行: %s\n' "$run_url"; } >"$report/pr-body.md"

  git config user.name "github-actions[bot]"
  git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
  git switch --create "$BRANCH"
  git add upstream-map.json Sources/MeetModel/UpstreamMarkers.swift
  git commit --quiet --message "Update Meet markers from Vexa and Anarlog main"

  remote="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
  if git fetch --quiet "$remote" "$BRANCH" 2>/dev/null && git diff --quiet FETCH_HEAD HEAD; then
    echo "$BRANCH already holds this change"
  else
    git push --quiet --force "$remote" "HEAD:refs/heads/$BRANCH"
    pushed=true
  fi

  # A push or PR made with GITHUB_TOKEN starts no workflow, so the required checks would never
  # report. workflow_dispatch is the one event GITHUB_TOKEN may start; the runs land on the branch
  # head, which is the PR's head commit, and their check runs count for the PR's required checks.
  # Started before the PR so they run even if the PR cannot be opened.
  if [ "${pushed:-}" = true ] && [ "$PUSH_IS_BOT" = true ]; then
    for workflow in check.yml security.yml meet-speaker.yml; do
      GH_TOKEN="$DISPATCH_TOKEN" gh workflow run "$workflow" --ref "$BRANCH"
    done
  fi

  number=$(gh pr list --head "$BRANCH" --state open --json number --jq '.[0].number // empty')
  if [ -n "$number" ]; then
    gh pr edit "$number" --body-file "$report/pr-body.md"
  else
    gh pr create --base "$BASE" --head "$BRANCH" --label "$LABEL" \
      --title "上流（Vexa / Anarlog）の Meet 目印の変化を取り込む" --body-file "$report/pr-body.md"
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
  fi
  if [ "$CHECK_RESULT" != success ] || [ "$CHECK_FAILED" = true ]; then
    printf '\n\n## 見張りのジョブの失敗\n\n比較のジョブが失敗しました（%s）。\n' "$CHECK_RESULT" >>"$body"
  fi
  if [ "$PR_RESULT" = failure ] || [ "$PR_FAILED" = true ]; then
    # shellcheck disable=SC2016 # the backticks are Markdown
    printf '\n\n## 自動 PR を開けませんでした\n\n変換できる変化はありましたが、PR の作成か push が失敗しました。リポジトリ設定の「Allow GitHub Actions to create and approve pull requests」が無効なときや、`UPSTREAM_WATCH_TOKEN` が無いか期限切れのときに起きます。ブランチ `%s` が push 済みなら、[比較](%s/%s/compare/%s...%s)から手で PR を開けます。\n' \
      "$BRANCH" "$GITHUB_SERVER_URL" "$GITHUB_REPOSITORY" "$BASE" "$BRANCH" >>"$body"
  fi

  ensure_label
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
    gh issue edit "$number" --body-file "$body"
  else
    gh issue create --title "$title" --label "$LABEL" --body-file "$body"
  fi
}

"$@"
