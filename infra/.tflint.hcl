plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "azurerm" {
  enabled = true
  version = "0.33.0"
  source  = "github.com/terraform-linters/tflint-ruleset-azurerm"
}
# Accepted for this demo: Phase 9 tears everything down with terraform destroy.
# In production, add lifecycle { prevent_destroy = true } to Cosmos DB and storage instead.
rule "azurerm_resources_missing_prevent_destroy" {
  enabled = false
}
