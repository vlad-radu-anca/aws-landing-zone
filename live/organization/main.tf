# Landing zone root configuration, applied against the management account.
#
# The guardrails are composed from the shared statement library rather than
# written inline, because Organizations allows only five SCPs per target and
# 5,120 characters per document. Grouping related denies into one policy per
# concern keeps attachment slots free for the OUs that need them.

locals {
  project_name = "asgard"

  tags = {
    Terraform = "true"
    Project   = local.project_name
    Component = "landing-zone"
  }

  # EU by default. us-west-2 only for the GPU OU, where it is the region GPU
  # capacity was found; us-east-1 only for global services and CloudFront's ACM
  # certificates (see policies/statements.tf).
  allowed_regions     = ["eu-central-1", "eu-west-1"]
  gpu_allowed_regions = ["eu-central-1", "eu-west-1", "us-west-2"]
}

module "statements" {
  source = "../../policies"

  allowed_regions     = local.allowed_regions
  gpu_allowed_regions = local.gpu_allowed_regions
}

import {
  to = module.organization.aws_organizations_organization.this[0]
  id = var.organization_id
}

module "organization" {
  source = "../../modules/organization"

  # The organization is created by enabling IAM Identity Center in the console
  # (Identity Center has no API to enable it), and adopted below with an import
  # block, so its settings, policy types and trusted services are still managed
  # here.
  create_organization = true

  organizational_units = {
    Security       = {}
    Infrastructure = {}
    # Gpu holds accounts that need GPU instances (private-clinical-ai). It is a
    # sibling of Prod and NonProd, not a child, because an SCP can only deny: a
    # stricter lock on a parent could never be loosened below it.
    Workloads = { children = ["Prod", "NonProd", "Gpu"] }
    Sandbox   = {}
    Suspended = {}
  }

  tags = local.tags
}

########################################
# Guardrails attached to every account
########################################

module "scp_org_baseline" {
  source = "../../modules/scp"

  name        = "${local.project_name}-org-baseline"
  description = "Protects the organization, its audit trail and its security services"

  statements = [
    module.statements.protect_organization,
    module.statements.protect_cloudtrail,
    module.statements.protect_guardduty,
    module.statements.protect_config,
    module.statements.protect_securityhub,
  ]

  # Attached at the root, so it applies to every account including future ones.
  targets = { root = module.organization.root_id }
  tags    = local.tags
}

module "scp_identity_baseline" {
  source = "../../modules/scp"

  name        = "${local.project_name}-identity-baseline"
  description = "Denies root user activity, protects the platform roles, keeps one Identity Center"

  statements = [
    module.statements.deny_root_user,
    module.statements.protect_platform_roles,
    module.statements.deny_public_s3,
    module.statements.deny_identity_center_instances,
  ]

  targets = { root = module.organization.root_id }
  tags    = local.tags
}

########################################
# Guardrails per organizational unit
########################################

# The region lock is attached to each OU that needs it rather than to the
# Workloads parent, so the Gpu OU can have a wider list.
module "scp_workloads" {
  source = "../../modules/scp"

  name        = "${local.project_name}-workloads"
  description = "EU region lock and IMDSv2 requirement for workload and shared accounts"

  statements = concat(
    module.statements.region_restriction,
    [module.statements.require_imdsv2],
  )

  targets = {
    prod           = module.organization.organizational_unit_ids["Workloads/Prod"]
    nonprod        = module.organization.organizational_unit_ids["Workloads/NonProd"]
    infrastructure = module.organization.organizational_unit_ids["Infrastructure"]
    security       = module.organization.organizational_unit_ids["Security"]
  }
  tags = local.tags
}

module "scp_workloads_gpu" {
  source = "../../modules/scp"

  name        = "${local.project_name}-workloads-gpu"
  description = "Region lock widened to us-west-2 for GPU capacity, and IMDSv2"

  statements = concat(
    module.statements.region_restriction_gpu,
    [module.statements.require_imdsv2],
  )

  targets = { gpu = module.organization.organizational_unit_ids["Workloads/Gpu"] }
  tags    = local.tags
}

module "scp_sandbox" {
  source = "../../modules/scp"

  name        = "${local.project_name}-sandbox"
  description = "Keeps sandbox accounts cheap and inside the approved regions"

  statements = concat(
    module.statements.region_restriction,
    [module.statements.restrict_instance_types],
  )

  targets = { sandbox = module.organization.organizational_unit_ids["Sandbox"] }
  tags    = local.tags
}

module "scp_suspended" {
  source = "../../modules/scp"

  name        = "${local.project_name}-suspended"
  description = "Denies everything in accounts that are being retired"

  statements = [module.statements.deny_all]
  targets    = { suspended = module.organization.organizational_unit_ids["Suspended"] }
  tags       = local.tags
}

########################################
# Identity Center
########################################

module "identity_center" {
  source = "../../modules/identity-center"

  permission_sets = {
    ReadOnly = {
      description         = "Read-only access for everyone who needs to look but not touch"
      session_duration    = "PT8H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
    }

    PowerUser = {
      description         = "Day to day engineering access, without IAM management"
      session_duration    = "PT8H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/PowerUserAccess"]
    }

    # Administrative access is deliberately short-lived: one hour, so a forgotten
    # session stops being useful quickly.
    Administrator = {
      description         = "Full administrative access, for platform engineers"
      session_duration    = "PT1H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/AdministratorAccess"]
    }

    SecurityAudit = {
      description      = "Security review access across the organization"
      session_duration = "PT8H"
      managed_policy_arns = [
        "arn:aws:iam::aws:policy/SecurityAudit",
        "arn:aws:iam::aws:policy/job-function/ViewOnlyAccess",
      ]
    }

    Billing = {
      description         = "Cost and billing visibility, nothing else"
      session_duration    = "PT4H"
      managed_policy_arns = ["arn:aws:iam::aws:policy/job-function/Billing"]
    }
  }

  groups = {
    platform-engineers = { description = "Owns the landing zone and shared infrastructure" }
    developers         = { description = "Builds and runs workloads" }
    security           = { description = "Reviews findings and audits configuration" }
    finance            = { description = "Reviews cost and usage" }
  }

  # Access is granted to groups, never to individual users, and covers every
  # vended account automatically. Users are added to the groups by hand in the
  # console, so no personal details live in this public repository.
  assignments = [
    {
      group          = "platform-engineers"
      permission_set = "Administrator"
      accounts       = { for name, account in aws_organizations_account.this : name => account.id }
    },
    {
      group          = "platform-engineers"
      permission_set = "ReadOnly"
      accounts       = { for name, account in aws_organizations_account.this : name => account.id }
    },
    # Cost lives in the management account, which pays for every member. The
    # finance group sees it there (Cost Explorer by linked account, budgets,
    # invoices) and nothing else; nobody gets administrator in that account.
    {
      group          = "finance"
      permission_set = "Billing"
      accounts       = { management = module.organization.management_account_id }
    },
  ]

  tags = local.tags
}

########################################
# Security services
########################################

module "security_baseline" {
  source = "../../modules/security-baseline"

  count = var.security_account_id == null ? 0 : 1

  security_account_id = var.security_account_id

  # The organization trail needs a bucket in the log archive account, so it stays
  # off until those accounts exist.
  cloudtrail = {
    enabled = false
  }

  tags = local.tags
}
