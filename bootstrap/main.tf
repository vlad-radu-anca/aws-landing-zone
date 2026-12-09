# Bootstrap: the two things the landing zone pipeline cannot create for itself.
#
#   1. The S3 bucket holding the landing zone state, in the management account.
#   2. The GitHub OIDC roles the pipeline assumes: a read-only plan role for pull
#      requests and main, and an apply role usable only from the protected
#      `landing-zone` environment.
#
# Run once from a laptop with administrator credentials in the management
# account (README, "First run"). The bucket is created empty with the AWS CLI
# first and adopted here through an import block, so even this configuration
# keeps its state in S3 and nothing lives on the laptop.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    key          = "landing-zone/bootstrap/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Terraform = "true"
      Component = "landing-zone-bootstrap"
    }
  }
}

########################################
# State bucket
########################################

import {
  to = aws_s3_bucket.state
  id = var.state_bucket_name
}

resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket_name

  # Losing this bucket loses the mapping between the code and the organization.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.kms_key_arn == null ? "AES256" : "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = var.kms_key_arn != null
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Old state versions are worth keeping for a while, but not forever.
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-noncurrent-state"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

data "aws_iam_policy_document" "state" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}

########################################
# GitHub OIDC roles
########################################

# The account has one GitHub identity provider, shared by every repository that
# deploys here. It already exists (created for private-clinical-ai), so it is
# read, not created: an account can hold only one provider per URL.
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

locals {
  # GitHub's immutable subject names the repository by owner and repository ID,
  # so a renamed repository keeps access and a new one reusing the name gets none.
  trusted_subjects = {
    plan = [
      "${var.github_subject_prefix}:pull_request",
      "${var.github_subject_prefix}:ref:refs/heads/main",
    ]
    apply = ["${var.github_subject_prefix}:environment:${var.apply_environment}"]
  }
}

data "aws_iam_policy_document" "trust" {
  for_each = local.trusted_subjects

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value
    }
  }
}

# Plans on pull requests and on main. Read-only: it reads the state without
# taking the lock, so a plan can never block or corrupt an apply.
resource "aws_iam_role" "plan" {
  name                 = "landing-zone-github-plan"
  description          = "Terraform plan for ${var.github_repository} (pull requests and main)"
  assume_role_policy   = data.aws_iam_policy_document.trust["plan"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Plans of member account baselines (live/accounts/*) read inside each account
# through its read-only platform-landing-zone-read role. Only that role: the plan
# role must never reach OrganizationAccountAccessRole, which is administrator.
data "aws_iam_policy_document" "plan_member_read" {
  statement {
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::*:role/platform-landing-zone-read"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceOrgID"
      values   = [var.organization_id]
    }
  }
}

resource "aws_iam_role_policy" "plan_member_read" {
  name   = "assume-member-read-roles"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_member_read.json
}

# Applies from main after a reviewer approves the `landing-zone` environment.
# Administrator, because the landing zone manages Organizations, IAM and
# Identity Center; it is limited by who can assume it, not by what it can do.
resource "aws_iam_role" "apply" {
  name                 = "landing-zone-github-apply"
  description          = "Terraform apply for ${var.github_repository} (environment ${var.apply_environment} only)"
  assume_role_policy   = data.aws_iam_policy_document.trust["apply"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "apply_admin" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
