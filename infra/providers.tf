terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.20" }
    azuread = { source = "hashicorp/azuread", version = "~> 3.0" }
    aws     = { source = "hashicorp/aws", version = "~> 5.80" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
    archive = { source = "hashicorp/archive", version = "~> 2.6" }
    time    = { source = "hashicorp/time", version = "~> 0.12" }
  }

  # Remote state in Azure Blob Storage (created once by bootstrap/azure-bootstrap.sh).
  # Authentication: the GitHub Actions OIDC identity, no storage keys.
  backend "azurerm" {
    resource_group_name  = "rg-photogallery-tfstate"
    storage_account_name = "tfstatephotoa1031f"
    container_name       = "tfstate"
    key                  = "cloud-photo-gallery.tfstate"
    use_azuread_auth     = true
  }
}

# Azure credentials come from the environment (ARM_CLIENT_ID, ARM_TENANT_ID,
# ARM_SUBSCRIPTION_ID, ARM_USE_OIDC=true) set by the GitHub Actions workflow.
provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
  }
  # Resource providers are registered once in bootstrap (least privilege for CI).
  resource_provider_registrations = "none"
}

provider "azuread" {}

# AWS credentials come from aws-actions/configure-aws-credentials (OIDC role).
provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
    }
  }
}
