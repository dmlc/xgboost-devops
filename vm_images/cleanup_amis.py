"""Prune account-owned CI worker AMIs older than 30 days using boto3."""

import argparse
import json
from datetime import datetime, timedelta, timezone

import boto3

AMI_TAG = "NeedsAutomatedCleanup"
RETENTION_DAYS = 30


def is_expired_worker_ami(image, cutoff):
    # Check the tag locally as well as in the AWS query. An absent tag never opts in.
    if not any(tag["Key"] == AMI_TAG and tag["Value"] == "true" for tag in image.get("Tags", [])):
        return False
    created = datetime.fromisoformat(image["CreationDate"].replace("Z", "+00:00"))
    return created < cutoff


def cleanup_amis(region, *, execute=False, now=None):
    cutoff = (now or datetime.now(timezone.utc)) - timedelta(days=RETENTION_DAYS)
    ec2 = boto3.client("ec2", region_name=region)
    pages = ec2.get_paginator("describe_images").paginate(
        Owners=["self"],
        IncludeDeprecated=True,
        IncludeDisabled=True,
        Filters=[{"Name": f"tag:{AMI_TAG}", "Values": ["true"]}],
    )
    for page in pages:
        for image in page["Images"]:
            if not is_expired_worker_ami(image, cutoff):
                continue
            image_id = image["ImageId"]
            action = "Deregistering" if execute else "Would deregister"
            print(f"{action} {image_id} ({image.get('Name', '')}, created {image['CreationDate']})", flush=True)
            if execute:
                # EC2 preserves snapshots that are also referenced by another AMI.
                result = ec2.deregister_image(ImageId=image_id, DeleteAssociatedSnapshots=True)
                print(json.dumps(result), flush=True)
                if not result["Return"]:
                    raise RuntimeError(f"Failed to deregister {image_id}")
                for snapshot in result.get("DeleteSnapshotResults", []):
                    if snapshot["ReturnCode"] not in ("success", "skipped"):
                        raise RuntimeError(f"Failed to delete snapshot for {image_id}: {snapshot}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--region", required=True)
    parser.add_argument("--execute", action="store_true", help="Delete expired images; default is to preview only")
    args = parser.parse_args()
    cleanup_amis(args.region, execute=args.execute)
