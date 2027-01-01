#!/usr/bin/env bash
# Runs the `tag` step of .github/workflows/cron_tag.yml, as written in the workflow, against a local bare remote.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
step=$(yq '.jobs.tag.steps[] | select(.id == "tag") | .run' "$root/.github/workflows/cron_tag.yml")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main

pass=0
fail=0

check() {
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
    echo "ok   $1"
  else
    fail=$((fail + 1))
    echo "FAIL $1"
    diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") || true
  fi
}

# new_repo <tag>...; sets repo to a clone of a remote with these tags
new_repo() {
  local dir tag
  dir=$(mktemp -d -p "$work")
  git init -q --bare "$dir/remote"
  git clone -q "$dir/remote" "$dir/seed" 2> /dev/null
  git -C "$dir/seed" commit -q --allow-empty -m one
  for tag in "$@"; do git -C "$dir/seed" tag "$tag"; done
  git -C "$dir/seed" commit -q --allow-empty -m two
  git -C "$dir/seed" push -q origin main --tags
  git clone -q "$dir/remote" "$dir/repo"
  repo=$dir/repo
}

# run_step <ref>; sets status and version
run_step() {
  : > "$work/out"
  status=0
  (cd "$repo" && REF=$1 GITHUB_OUTPUT=$work/out GITHUB_STEP_SUMMARY=/dev/null bash -c "$step" > "$work/log" 2>&1) \
    || status=$?
  version=$(sed -n 's/^version=//p' "$work/out")
}

remote_tags() { git -C "$repo" ls-remote --tags --refs origin | sed 's|.*refs/tags/||' | sort -V | paste -sd ' '; }

new_repo 1.9.9 1.10.2 1.11.0-beta1 1.10.08 v2.0.0 uv-test
run_step refs/heads/main
check 'counts up from the highest final version' '0 1.10.3' "$status $version"
check 'the remote tag is the checked-out commit' "$(git -C "$repo" rev-parse HEAD)" \
  "$(git -C "$repo" ls-remote origin 'refs/tags/1.10.3^{}' | cut -f1)"
run_step refs/heads/main
check 'the next run takes the next patch' '0 1.10.4' "$status $version"

new_repo 1.0.9
run_step refs/heads/main
check 'patch 9 goes to 10' '0 1.0.10' "$status $version"

new_repo 1.0.0
run_step refs/heads/feature
check 'refuses another branch' '1  1.0.0' "$status $version $(remote_tags)"

new_repo 1.0.0
git -C "$repo" tag 1.1.0
git -C "$repo" push -q origin 1.1.0
git -C "$repo" checkout -q HEAD~1
run_step refs/heads/main
check 'refuses a commit older than the latest version' '1  1.0.0 1.1.0' "$status $version $(remote_tags)"

new_repo 1.0.0-beta1
run_step refs/heads/main
check 'refuses a repo with no final version' '1  1.0.0-beta1' "$status $version $(remote_tags)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
