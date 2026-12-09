variable "allowed_regions" {
  description = "Regions where workloads may run. Anything outside this list is denied by the region lock statement, except for global services."
  type        = list(string)
  default     = ["eu-central-1", "eu-west-1"]
}

variable "gpu_allowed_regions" {
  description = "Regions for accounts that need GPUs. The EU regions plus the regions where GPU capacity has actually been found; an exception, so it is a separate list attached only to the GPU OU."
  type        = list(string)
  default     = ["eu-central-1", "eu-west-1", "us-west-2"]
}

variable "region_lock_exempt_principals" {
  description = "Principal ARN patterns exempt from the region lock, for example a break-glass role that must operate anywhere. Empty by default: nothing is exempt."
  type        = list(string)
  default     = []
}

variable "protected_role_arns" {
  description = "Role ARN patterns that member accounts must not modify, such as the pipeline's deployment role."
  type        = list(string)
  default     = ["arn:aws:iam::*:role/platform-*"]
}

variable "platform_admin_principals" {
  description = "Principal ARN patterns allowed to bypass the platform protection statements. Keep this list short."
  type        = list(string)
  # OrganizationAccountAccessRole is how the landing zone pipeline reaches into
  # member accounts to create and update their platform roles; without it the
  # protection would lock out the pipeline that owns those roles.
  default = [
    "arn:aws:iam::*:role/platform-admin",
    "arn:aws:iam::*:role/OrganizationAccountAccessRole",
  ]
}

variable "sandbox_allowed_instance_types" {
  description = "EC2 instance types permitted in sandbox accounts."
  type        = list(string)
  default     = ["t3.*", "t4g.*", "m5.large", "m6g.large"]
}
