# Non-secret settings shared by local runs and the GitHub Actions workflows.
# Edit these for your environment and commit the file. Keep it free of secrets.
# The SQL admin values are not here: they come from the GitHub repository variables
# SQL_ENTRA_ADMIN_LOGIN and SQL_ENTRA_ADMIN_OBJECT_ID (and from terraform.tfvars locally).
#
# Keep workload, environment, region and tags in step with your local terraform.tfvars.
# Different names mean Terraform plans to replace every resource.

workload       = "tflab"
environment    = "sbx"
location       = "eastus"
location_short = "eus"

# Deploying into an existing resource group (see the README)? Name it here, and keep it the same as your local
# terraform.tfvars. The pipeline identities then need rights on that group only (bootstrap.ps1 -ResourceGroup).
# resource_group_name = "rg-tflab-sbx-eus-001"

# If your local terraform.tfvars needs sql_region (preflight.ps1 tells you), repeat it here:
# sql_region = { location = "westus3", location_short = "wus3" }

tags = {
  environment  = "lab"
  purpose      = "terraform-workshop-sandbox"
  managed_by   = "terraform"
  delete-after = "2026-12-31"
}
