data "azurerm_resource_group" "app" {
  name = var.app_resource_group
}

resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

locals {
  location = data.azurerm_resource_group.app.location
  rg       = data.azurerm_resource_group.app.name
  suffix   = random_string.suffix.result
  tags = {
    project    = "guardrail"
    owner      = var.owner
    managed_by = "terraform"
  }
}

# ---------------------------------------------------------------- monitoring
resource "azurerm_log_analytics_workspace" "logs" {
  name                = "log-guardrail-${local.suffix}"
  location            = local.location
  resource_group_name = local.rg
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.1 # hard cap on ingestion cost
  tags                = local.tags

  local_authentication_enabled = false # ingestion and queries need Entra ID
}

resource "azurerm_application_insights" "appi" {
  name                         = "appi-guardrail-${local.suffix}"
  location                     = local.location
  resource_group_name          = local.rg
  workspace_id                 = azurerm_log_analytics_workspace.logs.id
  application_type             = "web"
  local_authentication_enabled = false # telemetry must authenticate with Entra ID
  retention_in_days            = 30
  tags                         = local.tags
}

# ---------------------------------------------------------------- AI safety
resource "azurerm_cognitive_account" "safety" {
  name                  = "cs-guardrail-${local.suffix}"
  location              = local.location
  resource_group_name   = local.rg
  kind                  = "ContentSafety"
  sku_name              = "F0"                           # free tier, one per subscription
  custom_subdomain_name = "cs-guardrail-${local.suffix}" # required for Entra ID auth
  local_auth_enabled    = false                          # no API keys
  tags                  = local.tags

  #checkov:skip=CKV_AZURE_134:Public endpoint is required without a VNet; access is Entra ID only (key auth disabled)
  #checkov:skip=CKV2_AZURE_22:Microsoft-managed keys accepted; customer-managed keys need a paid Key Vault setup

  identity {
    type = "SystemAssigned"
  }
}

# ---------------------------------------------------------------- data
resource "azurerm_cosmosdb_account" "db" {
  name                               = "cosmos-guardrail-${local.suffix}"
  location                           = local.location
  resource_group_name                = local.rg
  offer_type                         = "Standard"
  kind                               = "GlobalDocumentDB"
  free_tier_enabled                  = true  # 1000 RU/s + 25 GB free; set at creation only
  local_authentication_enabled       = false # Entra ID only
  access_key_metadata_writes_enabled = false
  minimal_tls_version                = "Tls12"
  tags                               = local.tags

  #checkov:skip=CKV_AZURE_140:False positive - local_authentication_enabled = false (azurerm v5 name) disables key auth
  #checkov:skip=CKV_AZURE_101:Public endpoint required without a VNet; data plane is Entra ID RBAC only
  #checkov:skip=CKV_AZURE_99:Same as CKV_AZURE_101; IP firewall not usable with Flex Consumption outbound IPs
  #checkov:skip=CKV_AZURE_100:Microsoft-managed keys accepted for a demo; CMK needs Key Vault

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = local.location
    failover_priority = 0
  }
}

resource "azurerm_cosmosdb_sql_database" "db" {
  name                = "guardrail"
  resource_group_name = local.rg
  account_name        = azurerm_cosmosdb_account.db.name
  throughput          = 400 # shared by containers, inside the free 1000 RU/s
}

resource "azurerm_cosmosdb_sql_container" "decisions" {
  name                = "decisions"
  resource_group_name = local.rg
  account_name        = azurerm_cosmosdb_account.db.name
  database_name       = azurerm_cosmosdb_sql_database.db.name
  partition_key_paths = ["/id"]
  default_ttl         = 2592000 # records expire after 30 days
}

# ---------------------------------------------------------------- function
#trivy:ignore:AZU-0012 Function host needs the public endpoint without a VNet; shared keys are disabled
#trivy:ignore:AZU-0057 Classic storage logging not enabled to stay free
#trivy:ignore:AZU-0058 LRS is enough for a deployment package that CI can recreate
#trivy:ignore:AZU-0060 Microsoft-managed keys accepted; CMK needs Key Vault
resource "azurerm_storage_account" "func" {
  name                              = "stguardrail${local.suffix}"
  location                          = local.location
  resource_group_name               = local.rg
  account_tier                      = "Standard"
  account_replication_type          = "LRS"
  min_tls_version                   = "TLS1_2"
  allow_nested_items_to_be_public   = false
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  infrastructure_encryption_enabled = true  # double encryption at rest, no cost
  local_user_enabled                = false # no SFTP/local users
  tags                              = local.tags

  #checkov:skip=CKV_AZURE_59:Function host needs the public endpoint without a VNet; shared keys are disabled
  #checkov:skip=CKV2_AZURE_33:Private endpoints cost money; documented as the production next step
  #checkov:skip=CKV_AZURE_206:LRS is enough for a deployment package that CI can recreate
  #checkov:skip=CKV2_AZURE_1:Microsoft-managed keys accepted for a demo; CMK needs Key Vault
  #checkov:skip=CKV_AZURE_33:Queue service is not used for data; classic storage logging not enabled

  blob_properties {
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }
}

resource "azurerm_storage_container" "deploy" {
  #checkov:skip=CKV2_AZURE_21:Classic blob read logging not enabled to stay free; App Insights covers the app
  name                  = "deploymentpackage"
  storage_account_id    = azurerm_storage_account.func.id
  container_access_type = "private"
}

resource "azurerm_service_plan" "func" {
  name                = "asp-guardrail-${local.suffix}"
  location            = local.location
  resource_group_name = local.rg
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption
  tags                = local.tags

  #checkov:skip=CKV_AZURE_225:Zone redundancy is not needed for a demo and adds cost
  #checkov:skip=CKV_AZURE_212:Flex Consumption scales from zero; no fixed minimum instances
}

resource "azurerm_function_app_flex_consumption" "api" {
  name                = "func-guardrail-${local.suffix}"
  location            = local.location
  resource_group_name = local.rg
  service_plan_id     = azurerm_service_plan.func.id

  storage_container_type      = "blobContainer"
  storage_container_endpoint  = "${azurerm_storage_account.func.primary_blob_endpoint}${azurerm_storage_container.deploy.name}"
  storage_authentication_type = "SystemAssignedIdentity"

  runtime_name          = "python"
  runtime_version       = "3.12"
  instance_memory_in_mb = 2048

  https_only                                     = true
  webdeploy_publish_basic_authentication_enabled = false
  tags                                           = local.tags

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_insights_connection_string = azurerm_application_insights.appi.connection_string

    cors {
      allowed_origins = ["https://${azurerm_static_web_app.web.default_host_name}"]
    }
  }

  app_settings = {
    # Host storage through managed identity, as in Microsoft's Flex Consumption sample.
    "AzureWebJobsStorage"                       = ""
    "AzureWebJobsStorage__accountName"          = azurerm_storage_account.func.name
    "APPLICATIONINSIGHTS_AUTHENTICATION_STRING" = "Authorization=AAD"
    "CONTENT_SAFETY_ENDPOINT"                   = azurerm_cognitive_account.safety.endpoint
    "COSMOS_ENDPOINT"                           = azurerm_cosmosdb_account.db.endpoint
    "COSMOS_DATABASE"                           = azurerm_cosmosdb_sql_database.db.name
    "COSMOS_CONTAINER"                          = azurerm_cosmosdb_sql_container.decisions.name
    "SEVERITY_THRESHOLD"                        = tostring(var.severity_threshold)
  }
}

# ---------------------------------------------------------------- front end
resource "azurerm_static_web_app" "web" {
  name                = "swa-guardrail-${local.suffix}"
  location            = var.swa_location
  resource_group_name = local.rg
  sku_tier            = "Free"
  sku_size            = "Free"
  tags                = local.tags

  preview_environments_enabled = false # no public preview sites from pull requests
}
