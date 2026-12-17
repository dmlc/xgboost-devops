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
packer build .
