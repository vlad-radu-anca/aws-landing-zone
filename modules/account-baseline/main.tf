# What every project account gets from the landing zone, applied inside the
# account through OrganizationAccountAccessRole:
#
#   - a read-only role the landing zone's plan role can assume, so pull requests
#     can plan this account without administrator rights;
#   - the project's own Terraform state bucket;
#   - the GitHub OIDC provider and two roles for the project's repository: plan
#     (pull requests and main, read-only) and deploy (one protected environment);
#   - a monthly budget for the account.
#
# Every role is named platform-*, which the identity-baseline SCP protects: not
# even the project's own deploy role can edit them or widen their trust.

########################################
# Landing zone access
########################################

data "aws_iam_policy_document" "landing_zone_read_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = [var.landing_zone_plan_role_arn]
    }
  }
}

resource "aws_iam_role" "landing_zone_read" {
  name                 = "platform-landing-zone-read"
  description          = "Lets the landing zone plan this account on pull requests, read-only"
  assume_role_policy   = data.aws_iam_policy_document.landing_zone_read_trust.json
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "landing_zone_read" {
  role       = aws_iam_role.landing_zone_read.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

########################################
# The project's state bucket
########################################

resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket_name
  tags   = var.tags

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
      sse_algorithm = "AES256"
    }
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

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-noncurrent-state"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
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
# GitHub OIDC for the project's repository
########################################

# One per account: the identity provider is account-scoped.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  tags           = var.tags
}

locals {
  github_subjects = {
    plan = [
      "${var.github_subject_prefix}:pull_request",
      "${var.github_subject_prefix}:ref:refs/heads/main",
    ]
    deploy = ["${var.github_subject_prefix}:environment:${var.deploy_environment}"]
  }
}

data "aws_iam_policy_document" "github_trust" {
  for_each = local.github_subjects

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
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

# Pull requests and main: plan the project's infrastructure, read-only. Reads
# the state without taking the lock.
resource "aws_iam_role" "github_plan" {
  name                 = "platform-github-plan"
  description          = "Terraform plan for ${var.github_repository} (pull requests and main)"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["plan"].json
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "github_plan" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# The protected environment only: deploy. Administrator inside this one
# account, limited by who can assume it (one environment of one repository,
# after approval) and by the account's SCPs (region lock, IMDSv2, no root, and
# no editing these platform roles).
resource "aws_iam_role" "github_deploy" {
  name                 = "platform-github-deploy"
  description          = "Deploys ${var.github_repository} (environment ${var.deploy_environment} only)"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["deploy"].json
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "github_deploy" {
  role       = aws_iam_role.github_deploy.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

########################################
# Budget
########################################

resource "aws_budgets_budget" "account" {
  name         = "${var.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.billing_alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.billing_alert_email]
  }
}
