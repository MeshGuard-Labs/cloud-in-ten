data "aws_caller_identity" "current" {}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  bucket_name = "${var.project}-artifacts-${data.aws_caller_identity.current.account_id}"

  # When jar_path is set, Terraform uploads the jar itself, so a single apply
  # creates the bucket, the object, the launch template and the ASG in that
  # order. Without it, CI keeps uploading and the apply only builds resources.
  #
  # abspath() accepts both an absolute jar_path and one relative to this module
  # directory, so -var="jar_path=/Users/me/app/target/app.jar" and
  # -var="jar_path=../../app/target/app.jar" both work. Concatenating
  # "${path.module}/${var.jar_path}" would break the absolute case.
  upload_jar = var.jar_path != ""
  jar_source = local.upload_jar ? abspath(var.jar_path) : ""
  jar_sha    = local.upload_jar ? substr(try(filesha256(local.jar_source), "0000000"), 0, 7) : "none"
}

# Holds the jar. CI uploads app/current.jar and keeps a copy under releases/<sha>/
# so a rollback is "point current.jar at the previous sha and refresh again".
resource "aws_s3_bucket" "artifacts" {
  bucket        = local.bucket_name
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    id     = "expire-old-releases"
    status = "Enabled"

    filter {
      prefix = "releases/"
    }

    expiration {
      days = 90
    }

    noncurrent_version_expiration {
      noncurrent_days = 14
    }
  }
}

# The jar as a Terraform-managed object. `source` plus a sha256 source_hash keeps the
# 22 MB payload out of state while still detecting content changes.
resource "aws_s3_object" "release" {
  count = local.upload_jar ? 1 : 0

  bucket      = aws_s3_bucket.artifacts.id
  key         = "releases/${local.jar_sha}/app.jar"
  source      = local.jar_source
  source_hash = filesha256(local.jar_source)
}

resource "aws_s3_object" "current" {
  count = local.upload_jar ? 1 : 0

  bucket      = aws_s3_bucket.artifacts.id
  key         = var.jar_key
  source      = local.jar_source
  source_hash = filesha256(local.jar_source)
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${var.project}-instance"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# SSM core gives you a shell without opening port 22 or managing a key pair:
#   aws ssm start-session --target <instance-id>
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "artifact_read" {
  statement {
    sid       = "ReadArtifacts"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/*"]
  }

  statement {
    sid       = "ListArtifacts"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.artifacts.arn]
  }
}

resource "aws_iam_role_policy" "artifact_read" {
  name   = "read-artifacts"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.artifact_read.json
}

# The agent in user_data writes to one log group and nothing else, so the
# permission is scoped to that group's ARN rather than logs:* on the account.
data "aws_iam_policy_document" "log_write" {
  statement {
    sid       = "WriteAppLog"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["${aws_cloudwatch_log_group.app.arn}:*"]
  }
}

resource "aws_iam_role_policy" "log_write" {
  name   = "write-app-log"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.log_write.json
}

resource "aws_iam_instance_profile" "instance" {
  name = "${var.project}-instance"
  role = aws_iam_role.instance.name
}

resource "aws_launch_template" "app" {
  name_prefix   = "${var.project}-"
  image_id      = data.aws_ami.al2023.id
  instance_type = var.instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.instance.arn
  }

  vpc_security_group_ids = [aws_security_group.instance.id]

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  # A new jar changes user_data, which produces a new launch template version.
  # The ASG tracks latest_version and starts an instance refresh (see triggers).
  user_data = base64encode(templatefile("${path.module}/templates/user-data.sh.tftpl", {
    bucket    = aws_s3_bucket.artifacts.id
    jar_key   = var.jar_key
    region    = var.region
    app_port  = var.app_port
    jar_sha   = local.jar_sha
    log_group = aws_cloudwatch_log_group.app.name
  }))

  tag_specifications {
    resource_type = "instance"

    tags = { Name = var.project }
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [
    aws_iam_role_policy_attachment.ssm,
    aws_iam_role_policy.artifact_read,
    aws_iam_role_policy.log_write,
  ]
}

resource "aws_autoscaling_group" "app" {
  name                = "${var.project}-asg"
  vpc_zone_identifier = aws_subnet.public[*].id

  min_size         = 1
  max_size         = 2
  desired_capacity = 1

  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 120
  default_cooldown          = 60

  # A brand-new account has no AWSServiceRoleForAutoScaling yet. Creating the
  # group makes AWS create it, and the first scaling activity can be rejected
  # before the role has propagated ("Access denied when attempting to assume
  # role .../AWSServiceRoleForAutoScaling"), even though the group retries and
  # succeeds a minute later. Without this flag Terraform reads that first failed
  # activity, aborts the apply and marks the group tainted, which is a confusing
  # first impression for something that healed itself.
  ignore_failed_scaling_activities = true

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # What `aws autoscaling start-instance-refresh` uses from CI: launch the
  # replacement, wait for it to pass the ALB health check, then terminate the old
  # one. A failing boot leaves the previous instance serving traffic.
  #
  # A launch template change already triggers a refresh, so a new jar (its hash
  # ends up in user_data) rolls the fleet on apply too.
  instance_refresh {
    strategy = "Rolling"

    preferences {
      # 100, not 50: with desired_capacity 1 the group cannot afford to drop a
      # healthy instance, so the replacement must pass the health check first.
      min_healthy_percentage = 100
      instance_warmup        = 120
    }
  }

  tag {
    key                 = "Name"
    value               = var.project
    propagate_at_launch = true
  }

  lifecycle {
    create_before_destroy = true
  }

  # The instance downloads the jar at boot, so the object must exist first.
  depends_on = [aws_s3_object.current]
}
