variable "region" {
  description = "Region of the state bucket. IAM is global, so the roles do not depend on it."
  type        = string
  default     = "eu-central-1"
}

variable "state_bucket_name" {
  description = "Name of the landing zone state bucket in the management account. Created empty with the AWS CLI first (README, First run), then adopted here."
  type        = string
}

variable "kms_key_arn" {
  description = "KMS key for state encryption. Null uses SSE-S3, which is sufficient unless you need key separation."
  type        = string
  default     = null
}

variable "noncurrent_version_retention_days" {
  description = "How long superseded state versions are kept before expiry."
  type        = number
  default     = 90
}

variable "github_repository" {
  description = "The repository, as owner/name, used in the roles' descriptions. Access is decided by github_subject_prefix."
  type        = string
  default     = "vlad-radu-anca/aws-landing-zone"
}

variable "github_subject_prefix" {
  description = <<-EOT
    Start of the "sub" claim in GitHub's OIDC tokens for this repository, in GitHub's immutable form with the
    owner's and the repository's numeric IDs. Read it with:
      gh api repos/OWNER/REPO/actions/oidc/customization/sub --jq .sub_claim_prefix
  EOT
  type        = string
  default     = "repo:vlad-radu-anca@87801278/aws-landing-zone@1392275953"

  validation {
    condition     = can(regex("^repo:[^/]+@[0-9]+/[^/]+@[0-9]+$", var.github_subject_prefix))
    error_message = "Expected repo:OWNER@OWNER_ID/REPO@REPO_ID, the immutable form GitHub sends."
  }
}

variable "apply_environment" {
  description = "GitHub environment the apply role is tied to. Protect it with a required reviewer, so every apply needs an approval."
  type        = string
  default     = "landing-zone"
}

variable "organization_id" {
  description = "The organization (o-...). The plan role may only assume member read roles inside it."
  type        = string

  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "Expected an organization ID like o-abcd123456."
  }
}
