# Baseline of the website account (vladradu.dev): applied inside the account by
# the landing zone pipeline. One folder per account, because Terraform cannot
# create providers in a loop and each account needs its own.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    key          = "landing-zone/accounts/website/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}

locals {
  name = "website"

  tags = {
    Terraform = "true"
    Project   = local.name
    Component = "landing-zone-account-baseline"
  }
}

# The management account: whichever landing zone role the pipeline is using.
provider "aws" {
  region = var.region
}

data "aws_caller_identity" "management" {}

data "terraform_remote_state" "organization" {
  backend = "s3"

  config = {
    bucket = var.landing_zone_state_bucket
    key    = "landing-zone/organization/terraform.tfstate"
    region = var.region
  }
}

# Inside the website account. Pull request plans use the read-only
# platform-landing-zone-read role; the approved apply uses
# OrganizationAccountAccessRole (var.member_role_name, set by the pipeline).
provider "aws" {
  alias  = "account"
  region = var.region

  assume_role {
    role_arn     = "arn:aws:iam::${data.terraform_remote_state.organization.outputs.account_ids[local.name]}:role/${var.member_role_name}"
    session_name = "landing-zone-${local.name}"
  }

  default_tags {
    tags = local.tags
  }
}

module "baseline" {
  source = "../../../modules/account-baseline"

  providers = {
    aws = aws.account
  }

  name                       = local.name
  landing_zone_plan_role_arn = "arn:aws:iam::${data.aws_caller_identity.management.account_id}:role/landing-zone-github-plan"
  state_bucket_name          = "${var.state_bucket_prefix}-${local.name}-tfstate"

  github_repository     = "vlad-radu-anca/vladradu.dev"
  github_subject_prefix = "repo:vlad-radu-anca@87801278/vladradu.dev@1489942328"
  deploy_environment    = "production"

  # A static site with a few Lambda functions costs cents; 10 USD catches a
  # mistake long before it hurts.
  monthly_budget_usd  = 10
  billing_alert_email = var.billing_alert_email
}

output "github_setup" {
  description = "Secrets for the vladradu.dev repository: role ARNs and its state bucket."
  value       = module.baseline.github_setup
}
