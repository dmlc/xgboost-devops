#!/bin/bash
# Run from RunsOn's prerun hook, after its Docker storage mounts are ready.
set -euo pipefail

cache_dir=/opt/xgboost/container-cache
image=492475357299.dkr.ecr.us-west-2.amazonaws.com/xgb-ci.gpu:main
expected_id=$(cat "$cache_dir/xgb-ci.gpu.id")
[[ -n "$expected_id" ]]

# EBS-backed runners and hot pools may already have the baked image available.
if [[ "$(docker image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)" == "$expected_id" ]]; then
  echo "$image is already loaded"
  exit 0
fi

echo "Restoring $image from the AMI archive"
docker load --input "$cache_dir/xgb-ci.gpu.tar"
# Fail the startup hook if the archive did not restore the expected image.
[[ "$(docker image inspect --format '{{.Id}}' "$image")" == "$expected_id" ]]
# CI still pulls its requested tag to pick up images newer than the AMI.
