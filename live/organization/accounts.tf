# Account vending: one AWS account per project that runs on AWS.
#
# Adding a project is one entry in local.accounts and a pull request. Before the
# entry is merged, its root address must exist and forward somewhere read
# (aws-<name>@<domain>, an Email Routing rule at the DNS provider): AWS sends the
# account's notices there, and every account needs a unique address.
#
# Accounts are long-lived on purpose. Closing one takes 90 days and is rate
# limited, so environments come and go inside an account, not the account
# itself. Removing an entry fails the plan (prevent_destroy) instead of closing
# the account; retiring one means moving it to the Suspended OU first.

locals {
  accounts = {
    # Shared, owned by the platform: security tooling (delegated administrator
    # for GuardDuty, Security Hub, Access Analyzer) and the organization's logs.
    security    = { ou = "Security" }
    log-archive = { ou = "Security" }

    # Personal site: static on S3 and CloudFront, Lambda behind API Gateway.
    website = { ou = "Workloads/Prod" }

    # Self-hosted clinical assistant: needs GPUs, so the one OU where us-west-2
    # is allowed. New accounts start with 0 GPU quota: request it early.
    clinical-ai = { ou = "Workloads/Gpu" }

    # Projects deployed for a demo, then destroyed.
    agentcore = { ou = "Workloads/NonProd" } # agentcore-order-agent
    iot       = { ou = "Workloads/NonProd" } # IoT platform (planned)
    data      = { ou = "Workloads/NonProd" } # data and MLOps platform (planned)

    # Experiments: cheap instance types only, EU only.
    sandbox = { ou = "Sandbox" }
  }
}

resource "aws_organizations_account" "this" {
  for_each = local.accounts

  name      = each.key
  email     = "aws-${each.key}@${var.account_email_domain}"
  parent_id = module.organization.organizational_unit_ids[each.value.ou]

  # The role the landing zone pipeline assumes to set up each account (its
  # state bucket, OIDC roles and budget). Protected by the platform roles SCP.
  role_name = "OrganizationAccountAccessRole"

  # Billing is read through the management account, not from inside members.
  iam_user_access_to_billing = "DENY"

  # Leaving the organization or closing must be a deliberate act, never a
  # side effect of editing the list above.
  close_on_deletion = false

  tags = merge(local.tags, { Project = each.key })

  lifecycle {
    prevent_destroy = true
    # AWS does not return these after creation; without this every plan would
    # want to recreate the account.
    ignore_changes = [role_name, iam_user_access_to_billing]
  }

  depends_on = [aws_iam_organizations_features.root_access]
}

# Centralised root access: member accounts are created without root
# credentials, and the management account can run privileged root tasks (such
# as unlocking a misconfigured bucket policy) in a member when needed. So no
# member account has a root password that could be phished or forgotten.
resource "aws_iam_organizations_features" "root_access" {
  enabled_features = ["RootCredentialsManagement", "RootSessions"]

  depends_on = [module.organization]
}
