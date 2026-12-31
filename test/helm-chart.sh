#!/usr/bin/env bash
# Runs the `dependencies` and `package` steps of .github/workflows/helm.yml, as written in the workflow, against the
# charts in test/fixtures/helm. `dependency` has a Chart.lock and an http repo, which must be added before the build.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
step() { yq ".jobs.chart.steps[] | select(.id == \"$1\") | .run" "$root/.github/workflows/helm.yml"; }
dependencies=$(step dependencies)
package=$(step package)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HELM_CONFIG_HOME=$work/config HELM_CACHE_HOME=$work/cache HELM_DATA_HOME=$work/data

pass=0
fail=0

# check <chart> <version input> <expected package> [file the package must contain]
check() {
  local dir actual
  dir=$(mktemp -d "$work/XXXXXX")
  cp -r "$root/test/fixtures/helm/$1" "$dir/src"
  export CHART=$dir/src VERSION=$2 RUNNER_TEMP=$dir
  if bash -c "$dependencies" > "$dir/log" 2>&1 && bash -c "$package" >> "$dir/log" 2>&1; then
    actual=$(basename "$dir"/chart/*.tgz)
  else
    actual=failed
    cat "$dir/log"
  fi
  if [ "$actual" = "$3" ] && { [ -z "${4:-}" ] || tar tzf "$dir/chart/$3" | grep -qx "$4"; }; then
    pass=$((pass + 1))
    echo "ok   $1@$2"
  else
    fail=$((fail + 1))
    echo "FAIL $1@$2: got $actual, want $3 ${4:-}"
  fi
}

check plain latest plain-0.1.0.tgz
check plain 1.2.3 plain-1.2.3.tgz
check plain v1.2.3 plain-1.2.3.tgz
check dependency 1.2.3 dependency-1.2.3.tgz dependency/charts/vault/Chart.yaml

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
