variable "region" {
  description = "Region the provider operates in. Organizations is global, but the provider still needs one."
  type        = string
  default     = "eu-central-1"
}

variable "organization_id" {
  description = "ID of the organization (o-...), created when IAM Identity Center was enabled in the console and adopted here. Read it with: aws organizations describe-organization --query Organization.Id"
  type        = string

  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "Expected an organization ID like o-abcd123456."
  }
}

variable "security_account_id" {
  description = "Account ID of the Security account, used as delegated administrator for GuardDuty and Security Hub. Null skips the security baseline until the account exists."
  type        = string
  default     = null
}

variable "billing_alert_email" {
  description = "Where budget and cost anomaly alerts go. Supplied by CI from a secret (TF_VAR_billing_alert_email), so the address is not in the repository."
  type        = string
  sensitive   = true
}

variable "monthly_budget_usd" {
  description = "Monthly budget for the whole organization, in USD. Alerts at 40% and 100% of actual spend, and at 100% forecast."
  type        = number
  default     = 50
}

variable "anomaly_threshold_usd" {
  description = "Smallest total impact, in USD, for a cost anomaly to be emailed."
  type        = number
  default     = 5
}

variable "anomaly_monitor_arn" {
  description = "An existing Cost Anomaly Detection services monitor to subscribe to. AWS allows one per account and creates a default in many accounts; null creates one."
  type        = string
  default     = null
}

variable "account_email_domain" {
  description = "Domain of the member accounts' root addresses (aws-<name>@<domain>). Supplied by CI from a secret, so the addresses are not in the repository."
  type        = string
  sensitive   = true
}
