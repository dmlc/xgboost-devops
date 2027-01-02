# GPU image archive

The AMD64 Packer build pulls and smoke-tests `xgb-ci.gpu:main`, then saves it to
`/opt/xgboost/container-cache/xgb-ci.gpu.tar`. The archive stays on the root EBS
volume when RunsOn mounts fresh storage over `/var/lib/docker` and
`/var/lib/containerd`. Docker and containerd keep their default storage paths.
Only the archive is retained for this image; its temporary Docker copy is removed
before snapshotting.

In the consuming repository's `.github/runs-on.yml`, add this hook to each AMD64
GPU runner that uses the image:

```yaml
runners:
  linux-amd64-gpu:
    family: ["g4dn.xlarge"]
    image: linux-amd64
    prerun: |
      # Older AMIs can still pull normally until the archive AMI is rolled out.
      if [ -x /usr/local/sbin/restore-xgb-ci-gpu-image ]; then
        /usr/local/sbin/restore-xgb-ci-gpu-image
      fi
```

[RunsOn's `prerun` hook](https://runs-on.com/docs/runners/labels/#imagesprerun)
runs as part of runner setup before GitHub starts the job, including its job
container. It also runs for jobs assigned to warm pools; using `preinstall` alone
would lose the restored image when a stopped pool's NVMe storage is reset.
The hook runs as root, so it can access Docker without `sudo`.

The restore script skips loading when the expected image ID is already present.
Otherwise it loads the archive into the active Docker store and checks the image
ID. Missing or corrupt archives fail the hook rather than silently claiming a
cache hit. CI must continue pulling its requested tag so images newer than the
AMI remain usable. Loading still incurs local disk reads and image extraction;
measure startup time and the subsequent pull on a fresh GPU runner.

Rebuild and roll out the AMD64 AMI before expecting archive restores. The guarded
hook above permits the earlier AMIs to keep working during rollout. Enable it on
GPU runners only to avoid loading the large image for unrelated CPU jobs.
