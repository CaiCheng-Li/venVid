#!/usr/bin/env bash
# Keeps one open issue per problem: opens it when a check breaks, closes it when the check passes again.
# Usage: report.sh <issue title> <result> <markdown file>
set -euo pipefail

title=$1
result=$2
report=$3
repo=$GITHUB_REPOSITORY
run_url="$GITHUB_SERVER_URL/$repo/actions/runs/$GITHUB_RUN_ID"

number=$(TITLE=$title gh issue list --repo "$repo" --state open --author "app/github-actions" --limit 100 \
    --json number,title --jq 'map(select(.title == env.TITLE))[0].number // empty')

case $result in
    broken | failure)
        if [[ -n $number ]]; then
            echo "Issue $number is already open."
        else
            { cat "$report"; printf '\n[Workflow run](%s)\n' "$run_url"; } |
                gh issue create --repo "$repo" --title "$title" --body-file -
        fi
        ;;
    ok | success)
        if [[ -n $number ]]; then
            gh issue close "$number" --repo "$repo" --comment "Passing again: $run_url"
        fi
        ;;
    *)
        echo "Result was '$result', leaving issues alone."
        ;;
esac
