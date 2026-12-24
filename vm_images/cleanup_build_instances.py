"""Terminate temporary Packer instances belonging to one GitHub Actions run attempt."""

import argparse
import time

ACTIVE_STATES = ["pending", "running", "stopping", "stopped"]


def cleanup_instances(ec2, *, repository, run_id, run_attempt, image=None, execute=False):
    tags = {
        "PackerBuild": "true",
        "GitHubRepository": repository,
        "GitHubRunId": str(run_id),
        "GitHubRunAttempt": str(run_attempt),
    }
    if image is not None:
        tags["PackerImage"] = image
    if any(not value or "*" in value or "?" in value for value in tags.values()):
        raise ValueError("Cleanup requires nonempty, literal tag values")

    filters = [{"Name": f"tag:{key}", "Values": [value]} for key, value in tags.items()]
    filters.append({"Name": "instance-state-name", "Values": ACTIVE_STATES})
    pages = ec2.get_paginator("describe_instances").paginate(Filters=filters)
    found = False
    for page in pages:
        instance_ids = []
        for reservation in page["Reservations"]:
            for instance in reservation["Instances"]:
                # Recheck scope locally before performing a destructive operation.
                actual_tags = {tag["Key"]: tag["Value"] for tag in instance.get("Tags", [])}
                if not tags.items() <= actual_tags.items() or instance["State"]["Name"] not in ACTIVE_STATES:
                    continue
                instance_ids.append(instance["InstanceId"])
        for offset in range(0, len(instance_ids), 100):
            batch = instance_ids[offset : offset + 100]
            found = True
            action = "Terminating" if execute else "Would terminate"
            print(f"{action} {', '.join(batch)}", flush=True)
            if execute:
                ec2.terminate_instances(InstanceIds=batch)
    if not found:
        print("No matching Packer build instances found", flush=True)


def positive_integer(value):
    result = int(value)
    if result < 1:
        raise argparse.ArgumentTypeError("Expected a positive integer")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--region", required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--run-id", required=True, type=positive_integer)
    parser.add_argument("--run-attempt", required=True, type=positive_integer)
    parser.add_argument("--image", choices=["linux-amd64", "linux-arm64", "windows"])
    parser.add_argument("--passes", type=positive_integer, default=1, help="Repeat discovery every 15 seconds")
    parser.add_argument("--execute", action="store_true", help="Terminate instances; default is to preview only")
    args = parser.parse_args()
    import boto3

    ec2 = boto3.client("ec2", region_name=args.region)
    for attempt in range(args.passes):
        if attempt:
            time.sleep(15)
        cleanup_instances(
            ec2,
            repository=args.repository,
            run_id=args.run_id,
            run_attempt=args.run_attempt,
            image=args.image,
            execute=args.execute,
        )
