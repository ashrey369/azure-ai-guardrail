variable "app_resource_group" {
  description = "Resource group created in Phase 3 that holds the app."
  type        = string
  default     = "rg-guardrail"
}

variable "swa_location" {
  description = "Static Web Apps is offered in a limited set of regions."
  type        = string
  default     = "eastus2"
}

variable "owner" {
  description = "Value for the owner tag, usually your GitHub username."
  type        = string
}

variable "alert_email" {
  description = "Email address for budget alerts."
  type        = string
  sensitive   = true # keeps your email out of public plan output
}

variable "budget_start_date" {
  description = "First day of the current month, for example 2027-01-01T00:00:00Z."
  type        = string
}

variable "severity_threshold" {
  description = "Block content at or above this Content Safety severity (0, 2, 4 or 6)."
  type        = number
  default     = 2

  validation {
    condition     = contains([2, 4, 6], var.severity_threshold)
    error_message = "severity_threshold must be 2, 4 or 6."
  }
}
