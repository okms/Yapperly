#!/bin/bash
# Record an independent review: post the report on the pull request and set the `review` status on the reviewed commit.
set -euo pipefail
usage='Usage: Scripts/review-status.sh <pull request> <reviewed commit SHA> pass|block <reviewer model> <report.md>'
pr=${1:?$usage} sha=${2:?$usage} verdict=${3:?$usage} reviewer=${4:?$usage} report=${5:?$usage}
repo=${GH_REPO:-okms/Yapperly}
case "$verdict" in
  pass) state=success ;;
  block) state=failure ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
[[ -s "$report" ]] || { echo "The report is empty." >&2; exit 2; }
head=$(gh pr view "$pr" --repo "$repo" --json headRefOid --jq .headRefOid)
if [[ "$sha" != "$head" ]]; then
  echo "Reviewed $sha, but the pull request head is $head. Review the new head." >&2
  exit 1
fi
summary="Independent review by $reviewer: $verdict"
url=$({ printf '> [!NOTE]\n> 🤖 %s, for commit %s\n\n' "$summary" "$sha"; cat "$report"; } |
  gh pr comment "$pr" --repo "$repo" --body-file -)
gh api --silent "repos/$repo/statuses/$sha" -f state="$state" -f context=review \
  -f description="${summary:0:140}" -f target_url="$url"
echo "Set review=$state on $sha. Report: $url"
