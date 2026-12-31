#!/usr/bin/env bash
# Runs the `dependencies`, `template` and `package` steps of .github/workflows/helm.yml, as written in the workflow,
# against the charts in test/fixtures/helm. `dependency`, `v1` and `nested/child` have a lock file and an http repo,
# which must be added before the build. Downloads the vault chart.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for id in dependencies template package; do
  yq ".jobs.chart.steps[] | select(.id == \"$id\") | .run" "$root/.github/workflows/helm.yml" > "$work/$id.sh"
done

pass=0
fail=0

# check <chart> <version input> <expected package, or `failed`> [file the package must contain]
check() {
  local dir actual files='' id
  dir=$(mktemp -d "$work/XXXXXX")
  cp -r "$root/test/fixtures/helm/$1" "$dir/src"
  mkdir -p "$dir/src/.git" && touch "$dir/src/.git/config"
  export CHART=$dir/src VALUES='' VERSION=$2 RUNNER_TEMP=$dir
  export HELM_CONFIG_HOME=$dir/config HELM_CACHE_HOME=$dir/cache HELM_DATA_HOME=$dir/data
  actual=''
  for id in dependencies template package; do
    bash "$work/$id.sh" >> "$dir/log" 2>&1 || { actual=failed; break; }
  done
  if [ -z "$actual" ]; then
    actual=$(basename "$dir"/chart/*.tgz)
    files=$(tar tzf "$dir/chart/$actual")
  fi
  if [ "$actual" = "$3" ] && [[ "$files" != */.git/* ]] && [[ -z "${4:-}" || $'\n'$files$'\n' = *$'\n'$4$'\n'* ]]; then
    pass=$((pass + 1))
    echo "ok   $1@$2"
  else
    fail=$((fail + 1))
    echo "FAIL $1@$2: got $actual, want $3 ${4:-}"
    cat "$dir/log"
  fi
}

check plain latest plain-0.1.0.tgz
check plain 1.2.3 plain-1.2.3.tgz
check plain v1.2.3 plain-1.2.3.tgz
check plain 1.2.3-rc1 plain-1.2.3-rc1.tgz
check plain '' failed
check plain v1 failed
check library 1.2.3 library-1.2.3.tgz
check dependency 1.2.3 dependency-1.2.3.tgz dependency/charts/vault/Chart.yaml
check v1 1.2.3 v1-1.2.3.tgz v1/charts/vault/Chart.yaml
check nested 1.2.3 nested-1.2.3.tgz nested/charts/child/charts/vault/Chart.yaml

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
