#!/usr/bin/env bash
# Runs the `build=` and `push=` steps of each image workflow, as written in the workflow, against a registry that
# rejects the first manifest uploads. The image holds random bytes, so a rebuild would change its digest.
# Needs docker with buildx, jq, yq v4 and python3.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
builder=push-test-$$
registry=''
real_docker=$(command -v docker)
export real_docker

cleanup() {
  [ -z "$registry" ] || kill "$registry" 2> /dev/null || true
  "$real_docker" buildx rm --force "$builder" > /dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

# docker records each call, sleep returns at once
mkdir "$work/bin"
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$1 $2 $3" >> "$CALLS"
exec "$real_docker" "$@"
EOF
cat > "$work/bin/sleep" <<'EOF'
#!/usr/bin/env bash
echo "sleep $1" >> "$CALLS"
EOF
chmod +x "$work/bin/docker" "$work/bin/sleep"

version=$(yq '.on.workflow_call.inputs.buildkit_version.default' "$root/.github/workflows/custom.yml")
docker buildx create --name "$builder" --driver docker-container --driver-opt "image=moby/buildkit:$version" > /dev/null
export BUILDX_BUILDER=$builder

arch=linux/$(docker version --format '{{.Server.Arch}}')
dockerfile='FROM public.ecr.aws/docker/library/alpine:3.24
RUN head -c 64 /dev/urandom > /random'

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

# run_step <flavor> <step name prefix>
run_step() {
  local step
  step=$(name=$2 yq '.jobs.builds.steps[] | select(.name == strenv(name) + "=*") | .run' \
    "$root/.github/workflows/$1.yml")
  (cd "$dir" && PATH=$work/bin:$PATH CALLS=$dir/$2.calls RUNNER_TEMP=$dir/tmp DOCKERFILE=$dockerfile \
    BUILD_ARGS='["OS=unused"]' ARCH=$arch TARGET=$target bash -c "$step" > "$dir/$2.log" 2>&1)
}

# run_flavor <flavor> <rejected uploads>; sets dir, target, status and stats
run_flavor() {
  dir=$work/$1-$2
  mkdir -p "$dir/tmp"
  printf '%s\n' "$dockerfile" | tee "$dir/Dockerfile" > "$dir/tmp/Dockerfile"
  python3 "$root/test/flaky-registry.py" "$2" > "$dir/port" &
  registry=$!
  until [ -s "$dir/port" ]; do sleep 0.1; done
  target=localhost:$(cat "$dir/port")/test/image:latest-os
  run_step "$1" build || { cat "$dir/build.log"; exit 1; }
  status=0
  run_step "$1" push || status=$?
  stats=$(curl -sSf "http://${target%%/*}/stats")
  kill "$registry"
  wait "$registry" 2> /dev/null || true
  registry=''
}

create='buildx imagetools create'
for flavor in custom mirror ansible_playbook; do
  run_flavor "$flavor" 2
  [ "$status" = 0 ] || cat "$dir/push.log"
  check "$flavor: succeeds on the third push" 0 "$status"
  check "$flavor: push only copies the image" \
    "$(printf '%s\n' "$create" 'sleep 30' "$create" 'sleep 30' "$create")" "$(cat "$dir/push.calls")"
  check "$flavor: the tag is the image that was built" \
    "$(jq -r '.manifests[0].digest' "$dir/tmp/image/index.json")" \
    "$(jq -r --arg tag "latest-os-${arch//\//_}" '.tags[$tag]' <<< "$stats")"
  check "$flavor: each layer is uploaded once" '[1]' "$(jq -c '[.blob_uploads[]] | unique' <<< "$stats")"

  run_flavor "$flavor" 1000
  check "$flavor: fails after three pushes" "1 3" "$status $(grep -c "$create" "$dir/push.calls")"
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
