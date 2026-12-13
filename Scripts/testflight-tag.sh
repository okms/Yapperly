#!/bin/bash
# Without an argument print the expected tag. With one, validate the release or a numbered retry.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(awk '$1=="MARKETING_VERSION:" {print $2}' project.yml)
build=$(awk '$1=="CURRENT_PROJECT_VERSION:" {print $2}' project.yml)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]]
project=Yapperly.xcodeproj/project.pbxproj
for key in MARKETING_VERSION CURRENT_PROJECT_VERSION; do
  value=$(awk -v key="$key" '$1==key && $2=="=" {print $3}' "$project" | sort -u)
  expected=$version
  if [[ $key == CURRENT_PROJECT_VERSION ]]; then expected=$build; fi
  if [[ "$value" != "$expected;" ]]; then
    echo "Regenerate the project with XcodeGen. $key differs from project.yml." >&2
    exit 1
  fi
done
tag=testflight-$version-$build
if (( $# > 0 )) && [[ "$1" != "$tag" && ! "$1" =~ ^"$tag"-r[1-9][0-9]*$ ]]; then
  echo "Expected $tag for this commit." >&2
  exit 1
fi
echo "$tag"
