# Budget on the app resource group, as code.
resource "azurerm_consumption_budget_resource_group" "app" {
  name              = "budget-guardrail"
  resource_group_id = data.azurerm_resource_group.app.id
  amount            = 2
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  notification {
    operator       = "GreaterThan"
    threshold      = 50
    threshold_type = "Actual"
    contact_emails = [var.alert_email]
  }

  notification {
    operator       = "GreaterThan"
    threshold      = 100
    threshold_type = "Forecasted"
    contact_emails = [var.alert_email]
  }
}

# Policy: deny any storage account in this resource group that allows shared keys.
data "azurerm_policy_definition" "storage_no_shared_key" {
  display_name = "Storage accounts should prevent shared key access"
}

resource "azurerm_resource_group_policy_assignment" "storage_no_shared_key" {
  name                 = "deny-storage-shared-key"
  resource_group_id    = data.azurerm_resource_group.app.id
  policy_definition_id = data.azurerm_policy_definition.storage_no_shared_key.id
  parameters           = jsonencode({ effect = { value = "Deny" } })
}

# Policy: report any Azure AI resource that still allows key access.
data "azurerm_policy_definition" "ai_no_local_auth" {
  display_name = "Azure AI Services resources should have key access disabled (disable local authentication)"
}

resource "azurerm_resource_group_policy_assignment" "ai_no_local_auth" {
  name                 = "audit-ai-key-access"
  resource_group_id    = data.azurerm_resource_group.app.id
  policy_definition_id = data.azurerm_policy_definition.ai_no_local_auth.id
}
