# The Function's managed identity gets exactly four data-plane permissions.
locals {
  fn_principal = azurerm_function_app_flex_consumption.api.identity[0].principal_id
}

resource "azurerm_role_assignment" "fn_storage" {
  scope                = azurerm_storage_account.func.id
  role_definition_name = "Storage Blob Data Owner" # host storage + deployment package
  principal_id         = local.fn_principal
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "fn_safety" {
  scope                = azurerm_cognitive_account.safety.id
  role_definition_name = "Cognitive Services User"
  principal_id         = local.fn_principal
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "fn_telemetry" {
  scope                = azurerm_application_insights.appi.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = local.fn_principal
  principal_type       = "ServicePrincipal"
}

# Cosmos DB data-plane role, scoped to one database.
# 00000000-0000-0000-0000-000000000002 = built-in "Cosmos DB Built-in Data Contributor".
resource "azurerm_cosmosdb_sql_role_assignment" "fn_cosmos" {
  resource_group_name = local.rg
  account_name        = azurerm_cosmosdb_account.db.name
  role_definition_id  = "${azurerm_cosmosdb_account.db.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
  principal_id        = local.fn_principal
  scope               = "${azurerm_cosmosdb_account.db.id}/dbs/${azurerm_cosmosdb_sql_database.db.name}"
}
