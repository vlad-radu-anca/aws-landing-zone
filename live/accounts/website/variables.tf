variable "region" {
  description = "Region for the providers and the state bucket. IAM and budgets are global."
  type        = string
  default     = "eu-central-1"
}

variable "landing_zone_state_bucket" {
  description = "The landing zone's state bucket in the management account, where the organization's outputs (account IDs) are read from. From the TF_STATE_BUCKET secret."
  type        = string
}

variable "member_role_name" {
  description = "Role assumed inside the account: platform-landing-zone-read for plans, OrganizationAccountAccessRole for the approved apply."
  type        = string
  default     = "platform-landing-zone-read"
}

variable "state_bucket_prefix" {
  description = "Prefix of the project state buckets (<prefix>-<project>-tfstate), which must be globally unique. From the STATE_BUCKET_PREFIX secret."
  type        = string
}

variable "billing_alert_email" {
  description = "Where the account's budget alerts go. From the BILLING_ALERT_EMAIL secret."
  type        = string
  sensitive   = true
}
