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

# Get the current IAM instance profile
if [[ -v RUNS_ON_VERSION ]]
then
  TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
  IAM_INSTANCE_PROFILE_ARN=$(curl -f -s -H "X-aws-ec2-metadata-token: $TOKEN" "http://169.254.169.254/latest/meta-data/iam/info" | jq -r '.InstanceProfileArn')
  IAM_INSTANCE_PROFILE="${IAM_INSTANCE_PROFILE_ARN##*/}"
else
  # If run locally, IAM_INSTANCE_PROFILE must be provided explicitly.
  if [[ ! -v IAM_INSTANCE_PROFILE ]]
  then
    echo "When the script is run locally, please set environment variable IAM_INSTANCE_PROFILE to specify the instance profile for the Packer builder."
    exit 3
  fi
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
pushd "${SCRIPT_DIR}/${IMAGE_DEF_DIR}"
packer init .

## Attempt to secure an EC2 instance in any of the 4 Availability Zones

REGION="us-west-2"
# Fetch instance type from the Packer template
INSTANCE_TYPE=$(sed -nE 's/^[[:space:]]*instance_type[[:space:]]*=[[:space:]]*"([^"]+)"[[:space:]]*(#.*)?$/\1/p' ./*.pkr.hcl)
if [[ ! "${INSTANCE_TYPE}" =~ ^[a-z0-9-]+\.[a-z0-9]+$ ]]; then
  echo "Expected one literal instance_type in the Packer template" >&2
  exit 1
fi

VPC_ID=$(aws ec2 describe-vpcs --region "${REGION}" \
  --filters Name=is-default,Values=true \
  --query 'Vpcs[0].VpcId' --output text)
if [[ -z "${VPC_ID}" || "${VPC_ID}" == "None" ]]; then
  echo "No default VPC found in ${REGION}" >&2
  exit 1
fi

BUILD_LOG=$(mktemp)
trap 'rm -f -- "${BUILD_LOG}"' EXIT

for AVAILABILITY_ZONE in us-west-2a us-west-2b us-west-2c us-west-2d; do
  # Check if the given availability zone (AZ) offers the instance type requested
  OFFERED_INSTANCE_TYPE=$(aws ec2 describe-instance-type-offerings --region "${REGION}" \
    --location-type availability-zone \
    --filters "Name=instance-type,Values=${INSTANCE_TYPE}" \
      "Name=location,Values=${AVAILABILITY_ZONE}" \
    --query 'InstanceTypeOfferings[0].InstanceType' --output text)
  if [[ -z "${OFFERED_INSTANCE_TYPE}" || "${OFFERED_INSTANCE_TYPE}" == "None" ]]; then
    echo "${INSTANCE_TYPE} is not offered in ${AVAILABILITY_ZONE}; skipping" >&2
    continue
  fi

  SUBNET_ID=$(aws ec2 describe-subnets --region "${REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" \
      "Name=availability-zone,Values=${AVAILABILITY_ZONE}" \
      Name=state,Values=available \
    --query 'Subnets[?AvailableIpAddressCount > `0`] | [0].SubnetId' --output text)
  if [[ -z "${SUBNET_ID}" || "${SUBNET_ID}" == "None" ]]; then
    echo "No subnet with available IP addresses in ${AVAILABILITY_ZONE}; skipping" >&2
    continue
  fi

  echo "Building in ${AVAILABILITY_ZONE} using ${SUBNET_ID} and IAM instance profile ${IAM_INSTANCE_PROFILE}"
  if packer build -var "build_subnet_id=${SUBNET_ID}" -var "iam_instance_profile=${IAM_INSTANCE_PROFILE}" . 2>&1 | tee "${BUILD_LOG}"; then
    exit 0
  else
    BUILD_STATUS=$?
  fi

  if ! grep -q 'Error launching source instance:.*InsufficientInstanceCapacity' "${BUILD_LOG}"; then
    exit "${BUILD_STATUS}"
  fi
  echo "Insufficient instance capacity in ${AVAILABILITY_ZONE}; trying the next zone" >&2
done

echo "No build succeeded" >&2
exit 1
