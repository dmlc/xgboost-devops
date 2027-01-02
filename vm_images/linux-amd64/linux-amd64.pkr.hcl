packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = "~> 1"
    }
  }
}

variable "iam_instance_profile" {
  type        = string
  description = "EC2 instance profile with permission to pull from ECR."
  validation {
    condition     = length(trimspace(var.iam_instance_profile)) > 0
    error_message = "An instance profile with ECR pull permissions is required."
  }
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

variable "ami_tags" {
  description = "Additional AMI tags"
  type        = map(string)
  default = {
    NeedsAutomatedCleanup = "true"
  }
}

locals {
  ami_name_prefix = "xgboost-ci"
  image_name      = "RunsOn worker with Ubuntu 24.04 AMD64 + CUDA driver 580"
  region          = "us-west-2"
  timestamp       = regex_replace(timestamp(), "[- TZ:]", "")
  volume_size     = 100
}

data "amazon-ami" "aws-ubuntu-amd64" {
  filters = {
    name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"
    root-device-type    = "ebs"
    virtualization-type = "hvm"
  }
  most_recent = true
  owners      = ["amazon"]
}

source "amazon-ebs" "runs-on-linux-amd64" {
  source_ami                  = "${data.amazon-ami.aws-ubuntu-amd64.id}"
  ami_name                    = "${local.ami_name_prefix}-runs-on-linux-amd64-${local.timestamp}"
  ami_description             = "${local.image_name}"
  ami_regions                 = ["${local.region}"]
  ami_virtualization_type     = "hvm"
  associate_public_ip_address = true
  subnet_id                   = var.build_subnet_id
  run_tags                    = var.build_tags
  skip_ami_run_tags           = true
  communicator                = "ssh"
  instance_type               = "g4dn.xlarge"
  iam_instance_profile        = var.iam_instance_profile
  region                      = "${local.region}"
  ssh_timeout                 = "10m"
  ssh_username                = "ubuntu"
  ssh_file_transfer_method    = "sftp"
  user_data_file              = "setup_ssh.sh"
  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = "${local.volume_size}"
    volume_type           = "gp3"
    delete_on_termination = true
  }
  aws_polling { # Wait up to 1 hour until the AMI is ready
    delay_seconds = 15
    max_attempts  = 240
  }
  snapshot_tags = {
    Name      = "${local.image_name}"
    BuildTime = "${local.timestamp}"
  }
  tags = merge({
    Name      = "${local.image_name}"
    BuildTime = "${local.timestamp}"
  }, var.ami_tags)
}

build {
  sources = ["source.amazon-ebs.runs-on-linux-amd64"]

  provisioner "shell" {
    script      = "install_drivers.sh"
    pause_after = "30s"
  }

  provisioner "shell" {
    expect_disconnect = true
    inline            = ["echo 'Reboot VM'", "sudo reboot"]
  }

  provisioner "shell" {
    pause_before = "1m0s"
    script       = "bootstrap.sh"
  }

  provisioner "file" {
    source      = "restore_gpu_image.sh"
    destination = "/tmp/restore_gpu_image.sh"
  }

  provisioner "shell" {
    script = "preload_gpu_image.sh"
    environment_vars = [
      "AWS_DEFAULT_REGION=${local.region}",
    ]
  }
}
