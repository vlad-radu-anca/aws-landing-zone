variable "name" {
  description = "Name of the service control policy."
  type        = string
}

variable "description" {
  description = "Description shown in the Organizations console."
  type        = string
  default     = null
}

variable "statements" {
  description = <<-EOT
  IAM policy statements that make up the policy document. Passed through to the
  rendered JSON as-is, so use the IAM casing (`Effect`, `Action`, `Resource`, `Condition`).
  Compose several guardrails into one policy rather than creating one policy per rule:
  each target can only carry five attached SCPs.

  Typed `any` on purpose: statements legitimately differ in shape (an Action
  string here, a list there, a Condition or not), and `list(any)` would demand
  that every element has the same type.
  EOT
  type        = any

  validation {
    condition     = can(length(var.statements)) && can([for s in var.statements : s.Effect])
    error_message = "statements must be a list of IAM statements, each with an Effect."
  }
}

variable "targets" {
  description = <<-EOT
  Where the policy attaches: roots, organizational units or accounts, as a map from
  a name you choose to the target's ID. The names are the resource keys, so they
  must be known at plan time even when the IDs are not (an OU created in the same
  apply), which a plain list of IDs cannot offer.
  EOT
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Tags applied to the policy."
  type        = map(string)
  default     = {}
}
