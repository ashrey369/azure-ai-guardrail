terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Partial configuration: resource_group_name and storage_account_name
  # are passed with -backend-config (see the workflows).
  backend "azurerm" {
    container_name   = "tfstate"
    key              = "guardrail.tfstate"
    use_azuread_auth = true
  }
}

provider "azurerm" {
  features {}
  storage_use_azuread             = true   # Entra ID for storage data plane, never keys
  resource_provider_registrations = "none" # providers were registered by hand in Phase 1
}
