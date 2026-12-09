variable "name" {
  description = "Project name, as in live/organization/accounts.tf. Used in the budget name."
  type        = string
}

variable "landing_zone_plan_role_arn" {
  description = "ARN of the landing zone's plan role in the management account, trusted by this account's read-only role."
  type        = string
}

variable "state_bucket_name" {
  description = "Name of the project's Terraform state bucket in this account. Globally unique."
  type        = string
}

variable "github_repository" {
  description = "The project's repository, as owner/name, for the roles' descriptions. Access is decided by github_subject_prefix."
  type        = string
}

variable "github_subject_prefix" {
  description = <<-EOT
    Start of the "sub" claim in GitHub's OIDC tokens for the project's repository, in GitHub's immutable form.
    Read it with: gh api repos/OWNER/REPO/actions/oidc/customization/sub --jq .sub_claim_prefix
  EOT
  type        = string

  validation {
    condition     = can(regex("^repo:[^/]+@[0-9]+/[^/]+@[0-9]+$", var.github_subject_prefix))
    error_message = "Expected repo:OWNER@OWNER_ID/REPO@REPO_ID, the immutable form GitHub sends."
  }
}

variable "deploy_environment" {
  description = "GitHub environment the deploy role is tied to. Protect it with a required reviewer."
  type        = string
  default     = "production"
}

variable "monthly_budget_usd" {
  description = "Monthly budget for this account, in USD. Alerts at 80% of actual spend and at 100% of the forecast."
  type        = number
}

variable "billing_alert_email" {
  description = "Where this account's budget alerts go."
  type        = string
  sensitive   = true
}

variable "tags" {
  description = "Tags applied to the baseline's resources."
  type        = map(string)
  default     = {}
}
