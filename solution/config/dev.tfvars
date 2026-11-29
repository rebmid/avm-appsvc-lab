# Non-secret settings shared by local runs and the GitHub Actions workflows.
# Edit these for your environment and commit the file. Keep it free of secrets.
# The SQL admin values are not here: they come from the GitHub repository variables
# SQL_ENTRA_ADMIN_LOGIN and SQL_ENTRA_ADMIN_OBJECT_ID (and from terraform.tfvars locally).

workload       = "app"
environment    = "dev"
location       = "eastus"
location_short = "eus"

tags = {
  environment = "lab"
  managed_by  = "terraform"
}
