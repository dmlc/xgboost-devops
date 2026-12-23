#!/bin/bash
## Build a VM image (Amazon Machine Image; AMI), which provides a template
## for the runners used in the CI pipelines.

USAGE_DOC=$(
cat <<-EOF
Usage: vm_images/build_ami.sh IMAGE_DEF_DIR

where IMAGE_DEF_DIR is the subdirectory of vm_images/ containing the Packer
build script and accessory files.

EOF
)

set -euo pipefail

if [[ "$#" -lt 1 ]]
then
  echo "${USAGE_DOC}"
  exit 2
fi
IMAGE_DEF_DIR="$1"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
pushd "${SCRIPT_DIR}/${IMAGE_DEF_DIR}"
packer init .

# Match the templates' region and existing default-VPC networking. Select the
# subnet explicitly: Packer's inferred subnet selection does not consider EC2
# capacity, and its RunInstances retries stay in the same availability zone.
REGION="us-west-2"
VPC_ID=$(aws ec2 describe-vpcs --region "${REGION}" \
  --filters Name=is-default,Values=true \
  --query 'Vpcs[0].VpcId' --output text)
if [[ -z "${VPC_ID}" || "${VPC_ID}" == "None" ]]; then
  echo "No default VPC found in ${REGION}" >&2
  exit 1
fi

BUILD_LOG=$(mktemp)
trap 'rm -f -- "${BUILD_LOG}"' EXIT

for AVAILABILITY_ZONE in us-west-2a us-west-2b us-west-2c; do
  SUBNET_ID=$(aws ec2 describe-subnets --region "${REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" \
      "Name=availability-zone,Values=${AVAILABILITY_ZONE}" \
      Name=default-for-az,Values=true Name=state,Values=available \
    --query 'Subnets[0].SubnetId' --output text)
  if [[ -z "${SUBNET_ID}" || "${SUBNET_ID}" == "None" ]]; then
    echo "No default subnet in ${AVAILABILITY_ZONE}; skipping" >&2
    continue
  fi

  echo "Building in ${AVAILABILITY_ZONE} using ${SUBNET_ID}"
  if packer build -var "build_subnet_id=${SUBNET_ID}" . 2>&1 | tee "${BUILD_LOG}"; then
    exit 0
  else
    BUILD_STATUS=$?
  fi

  if ! grep -q 'Error launching source instance:.*InsufficientInstanceCapacity' "${BUILD_LOG}"; then
    exit "${BUILD_STATUS}"
  fi
  echo "Insufficient instance capacity in ${AVAILABILITY_ZONE}; trying the next zone" >&2
done

echo "No build succeeded in us-west-2a, us-west-2b, or us-west-2c" >&2
exit 1
