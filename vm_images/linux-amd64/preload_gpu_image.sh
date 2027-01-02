#!/bin/bash
# Bake an image archive into the AMI so runners can restore layers without ECR downloads.
# RunsOn replaces the default Docker stores with fresh storage on NVMe runners.
set -euo pipefail

registry=492475357299.dkr.ecr.us-west-2.amazonaws.com
image="${registry}/xgb-ci.gpu:main"

# Use the builder's instance profile and an ephemeral Docker config so ECR tokens
# are not baked into the AMI. CI must still pull its requested tag to pick up updates.
docker_config=$(mktemp -d)
trap 'sudo rm -rf "$docker_config"' EXIT
sudo systemctl start docker
aws ecr get-login-password --region "$AWS_DEFAULT_REGION" |
  sudo docker --config "$docker_config" login --username AWS --password-stdin "$registry"
sudo docker --config "$docker_config" pull "$image"
sudo docker run --rm --pull=never --gpus all --entrypoint nvidia-smi "$image"
# Record the digest and size in the build log to identify what the snapshot contains.
sudo docker image inspect --format '{{json .RepoDigests}} {{.Size}}' "$image"

# Keep the archive outside the directories RunsOn mounts over at startup.
cache_dir=/opt/xgboost/container-cache
sudo install -d -m 0755 "$cache_dir"
sudo docker image save --output "$cache_dir/xgb-ci.gpu.tar" "$image"
sudo docker image inspect --format '{{.Id}}' "$image" |
  sudo tee "$cache_dir/xgb-ci.gpu.id"
sudo chmod 0644 "$cache_dir/xgb-ci.gpu.tar" "$cache_dir/xgb-ci.gpu.id"
sudo install -m 0755 /tmp/restore_gpu_image.sh /usr/local/sbin/restore-xgb-ci-gpu-image

# Keep only the archive instead of baking a second copy in Docker's image store.
sudo docker image rm "$image"
# Stop writes before Packer snapshots the disk.
sudo systemctl stop docker.service docker.socket containerd.service
sync
