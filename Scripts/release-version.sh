#!/bin/bash
# Print the next marketing version, preserving an already prepared release.
set -euo pipefail
published=$1 current=$2 mode=$3
number='(0|[1-9][0-9]{0,8})'
pattern="^$number[.]$number[.]$number$"
[[ $published =~ $pattern && $current =~ $pattern ]] || exit 2
[[ $mode == minor || $mode == patch ]] || exit 2
IFS=. read -r major minor patch <<< "$published"
IFS=. read -r a b c <<< "$current"
if (( a > major || (a == major && (b > minor || (b == minor && c > patch))) )); then
  echo "$current"
elif [[ $current != "$published" ]]; then
  echo "Project version is behind the published release." >&2
  exit 1
elif [[ $mode == patch ]]; then
  (( patch < 999999999 )) || exit 2
  echo "$major.$minor.$((patch + 1))"
else
  (( minor < 999999999 )) || exit 2
  echo "$major.$((minor + 1)).0"
fi
