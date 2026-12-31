packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = "~> 1"
    }
    windows-update = {
      version = "0.17.1"
      source  = "github.com/rgl/windows-update"
    }
  }
}

variable "iam_instance_profile" {
  type        = string
  description = "EC2 instance profile with permission to pull from ECR."
  default     = null
}

variable "build_tags" {
  description = "Tags identifying temporary Packer resources for CI cleanup"
  type        = map(string)
  default     = {}
}

variable "build_subnet_id" {
  description = "Subnet selected by build_ami.sh for availability zone failover"
  type        = string
  default     = null
}

locals {
  ami_name_prefix = "xgboost-ci"
  image_name      = "RunsOn worker with Windows Server 2022 + ssh + CUDA driver"
  region          = "us-west-2"
  timestamp       = regex_replace(timestamp(), "[- TZ:]", "")
  volume_size     = 120
}

data "amazon-ami" "aws-windows-x64" {
  region = "${local.region}"
  filters = {
    name                = "Windows_Server-2022-English-Full-Base-*"
    root-device-type    = "ebs"
    virtualization-type = "hvm"
  }
  most_recent = true
  owners      = ["amazon"]
}

source "amazon-ebs" "runs-on-windows" {
  source_ami                  = "${data.amazon-ami.aws-windows-x64.id}"
  ami_name                    = "${local.ami_name_prefix}-runs-on-windows-${local.timestamp}"
  ami_description             = "${local.image_name}"
  ami_regions                 = ["${local.region}"]
  ami_virtualization_type     = "hvm"
  associate_public_ip_address = true
  subnet_id                   = var.build_subnet_id
  run_tags                    = var.build_tags
  skip_ami_run_tags           = true
  communicator                = "ssh"
  instance_type               = "g4dn.xlarge"
  region                      = "${local.region}"
  ssh_timeout                 = "10m"
  ssh_username                = "Administrator"
  ssh_file_transfer_method    = "sftp"
  user_data_file              = "setup_ssh.ps1"
  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = "${local.volume_size}"
    volume_type           = "gp3"
    delete_on_termination = true
  }
  aws_polling { # Wait up to 2.5 hours until the AMI is ready
    delay_seconds = 15
    max_attempts  = 600
  }
  fast_launch {
    enable_fast_launch    = true
    target_resource_count = 10
  }
  snapshot_tags = {
    Name      = "${local.image_name}"
    BuildTime = "${local.timestamp}"
  }
  tags = {
    Name      = "${local.image_name}"
    BuildTime = "${local.timestamp}"
  }
}

build {
  sources = ["source.amazon-ebs.runs-on-windows"]

  # Failed to install KB5073457
  # provisioner "windows-update" {}

  provisioner "powershell" {
    script = "install_choco.ps1"
  }

  # Verify a changed boot time after each restart. The windows-restart
  # provisioner's hostname check can succeed over SSH before shutdown completes.
  provisioner "powershell" {
    script           = "restart_windows.ps1"
    skip_clean       = true         # Cleanup could race with Windows shutting down.
    valid_exit_codes = [0, 2300218] # A reboot may disconnect SSH before the script returns.
  }

  provisioner "powershell" {
    script              = "wait_for_restart.ps1"
    start_retry_timeout = "15m"
    max_retries         = 3
    timeout             = "20m"
  }

  provisioner "powershell" {
    script = "bootstrap.ps1"
  }

  provisioner "powershell" {
    script = "install_vs.ps1"
  }

  provisioner "powershell" {
    script           = "restart_windows.ps1"
    skip_clean       = true
    valid_exit_codes = [0, 2300218]
  }

  provisioner "powershell" {
    script              = "wait_for_restart.ps1"
    start_retry_timeout = "15m"
    max_retries         = 3
    timeout             = "20m"
  }

  provisioner "powershell" {
    script = "install_vs_workload.ps1"
  }

  provisioner "powershell" {
    script           = "restart_windows.ps1"
    skip_clean       = true
    valid_exit_codes = [0, 2300218]
  }

  provisioner "powershell" {
    script              = "wait_for_restart.ps1"
    start_retry_timeout = "15m"
    max_retries         = 3
    timeout             = "20m"
  }

  provisioner "powershell" {
    script = "verify_vs.ps1"
  }

  provisioner "powershell" {
    script = "install_cuda_r.ps1"
  }

  provisioner "powershell" {
    script = "install_nvidia_driver.ps1"
  }

  provisioner "powershell" {
    script           = "restart_windows.ps1"
    skip_clean       = true
    valid_exit_codes = [0, 2300218]
  }

  provisioner "powershell" {
    script              = "wait_for_restart.ps1"
    start_retry_timeout = "15m"
    max_retries         = 3
    timeout             = "20m"
  }

  provisioner "powershell" {
    script = "verify_nvidia_driver.ps1"
  }

  provisioner "powershell" { # Sysprep should run the last
    script           = "sysprep.ps1"
    valid_exit_codes = [0, 2300218] # EC2Launch shuts down before SSH can return an exit code
  }
}
