# Lab: App Service + Azure SQL + Key Vault with private endpoints (Azure Verified Modules)

Build a private-by-default web workload with Terraform and Azure Verified Modules (AVM), then deliver it through GitHub Actions.

**What you deploy**

```
Resource group
├─ Log Analytics workspace  ◄── diagnostic settings from every resource
├─ Spoke VNet
│   ├─ snet-app-integration   (delegated to Microsoft.Web/serverFarms, web app outbound)
│   └─ snet-private-endpoints (Key Vault, SQL, web app private endpoints)
├─ Private DNS zones: vaultcore, database, azurewebsites (linked to the VNet)
├─ User-assigned managed identity  ──► Key Vault Secrets User
├─ Key Vault (RBAC, private endpoint only) + a demo secret
├─ Azure SQL server (Entra-only auth, private endpoint only) + database
└─ App Service plan + Linux web app (.NET 8)
     ├─ VNet integration (outbound) + private endpoint (inbound)
     ├─ Key Vault reference  DEMO_API_KEY  → resolved with the managed identity
     └─ Passwordless SQL connection string (managed identity)
```

**Time:** about 2.5 hours in the workshop. Parts 1 to 3 are hands-on. Part 4 is a facilitator demo you repeat later in your own GitHub organization.

## How the repo is organized

The lab is additive: each part only **adds** files, so you never edit or delete earlier work.

| Folder | Contents |
|---|---|
| `starter/` | Provider config, variables, naming locals, `.gitignore`, `.terraform.lock.hcl`, `terraform.tfvars.example` |
| `part1-foundation/` | Resource group, Log Analytics, managed identity, VNet and subnets, private DNS zones |
| `part2-data/` | Key Vault and Azure SQL, both with private endpoints |
| `part3-app/` | App Service plan and web app |
| `part4-cicd/` | GitHub Actions (CI and CD), remote state backend, bootstrap script, Dependabot, Copilot instructions |
| `solution/` | Everything merged. Copy from here if you fall behind |

## Prerequisites

- **Terraform 1.16 or later** (the Log Analytics AVM module requires it; check with `terraform version`), Azure CLI, Git, VS Code with the HashiCorp Terraform extension
- An Azure **non-production** subscription where you can create resources and role assignments (Contributor plus Role Based Access Control Administrator, or Owner)
- Work in a folder **outside OneDrive/SharePoint sync** (for example `C:\src\tf-lab`). Sync clients lock `.terraform` and create 0-byte placeholder files
- Windows only, once per machine: `git config --global core.longpaths true`

```powershell
az login
az account set --subscription "<your sandbox subscription id>"
$env:ARM_SUBSCRIPTION_ID = (az account show --query id -o tsv)
az ad signed-in-user show --query "{upn:userPrincipalName,id:id}" -o json   # you need both values below
```

## Part 0: Get the lab and create the working folder

**The lab files** come from the repository (or zip) your facilitator shares. Clone it once into a read-only reference folder, then build your own working folder from it:

```powershell
mkdir C:\src; cd C:\src
git clone https://github.com/rebmid/avm-appsvc-lab.git avm-appsvc-lab      # or unzip the file you were sent to C:\src\avm-appsvc-lab
$lab = "C:\src\avm-appsvc-lab"
```

**The AVM modules are not in the lab folder and you do not download them by hand.** Each `module` block has a `source` (for example `Azure/avm-res-keyvault-vault/azurerm`) and an exact `version`. `terraform init` downloads those modules from the public Terraform Registry into a local `.terraform/` folder. Your machine needs outbound HTTPS to `registry.terraform.io`, `github.com` and `releases.hashicorp.com`. Browse any module's code, inputs and examples at https://aka.ms/avm.

```powershell
mkdir C:\src\tf-lab; cd C:\src\tf-lab
git init -b main
Copy-Item $lab\starter\* . -Recurse -Force
Copy-Item .\terraform.tfvars.example .\terraform.tfvars
```

Edit `terraform.tfvars`: set `sql_entra_admin_login` and `sql_entra_admin_object_id` to your values (in real life this is an Entra **group** of DBAs, not a person).

Read `terraform.tf`, `variables.tf` and `locals.tf` before moving on. Notice that every module version in this lab is pinned to an exact number.

## Part 1: Foundation (about 15 min)

```powershell
Copy-Item $lab\part1-foundation\* . -Force
terraform init
terraform plan -out tfplan
terraform apply tfplan
```

Look at:
- `avm.foundation.tf`: the `source` and `version` of each module. Find the same module on https://registry.terraform.io (search `avm-res-resources-resourcegroup`) and compare Inputs and Outputs.
- `avm.network.tf`: `diagnostic_settings = local.diagnostic_settings`. The same interface works on every AVM module.
- How `private_dns_zone_ids` chooses between a zone created here and one you supply. This is the switch for a hub-and-spoke landing zone with central private DNS.

Commit: `git add . ; git commit -m "foundation"`

## Part 2: Key Vault and Azure SQL (about 15 min)

```powershell
Copy-Item $lab\part2-data\* . -Force
terraform init
terraform plan -out tfplan
terraform apply tfplan
```

Look at:
- `private_endpoints` on both modules: one block creates the endpoint **and** the DNS zone group.
- Key Vault uses Azure RBAC; the web app's identity gets only `Key Vault Secrets User`.
- SQL uses `azuread_authentication_only = true`: there is no SQL password to store, rotate or leak.
- The demo secret is written with `azapi_resource_action` (ARM control plane), so it works even though the vault has public access off and your laptop or runner is outside the VNet. ARM cannot delete a secret, so the action only runs on apply; `terraform destroy` removes the secret with the vault.

## Part 3: App Service (about 15 min)

```powershell
Copy-Item $lab\part3-app\* . -Force
terraform init
terraform plan -out tfplan
terraform apply tfplan
```

Verify in the portal:
1. **Web app > Settings > Environment variables**: `DEMO_API_KEY` shows a green **Key Vault Reference** status. That proves identity, RBAC, private endpoint and DNS all work together.
2. **Web app > Networking**: VNet integration on `snet-app-integration`, a private endpoint, and **Public network access** still *Enabled* (lab default).
3. **Key Vault > Networking**: public access **Disabled**, one private endpoint.
4. Browse `https://<web_app_default_hostname>` and see the default .NET page.

### Hardening step: turn off public access to the web app

Add to `terraform.tfvars`:

```hcl
web_public_network_access_enabled = false
```

Run `terraform plan`. You should see **one change** (the web app). That is the whole production change. Apply it and note that the site is now reachable only through the private endpoint (from the VNet, or from on-premises over VPN/ExpressRoute with DNS forwarding to the private zone).

### Grant the app access to the database (T-SQL step)

Terraform creates the identity and the database; **database users are created inside SQL**, not in ARM. Connect as the Entra admin from a machine that can reach the private endpoint (VPN, jump box, or a self-hosted runner) and run:

```sql
CREATE USER [id-app-dev-eus-001] FROM EXTERNAL PROVIDER;   -- use the app_identity_name output
ALTER ROLE db_datareader ADD MEMBER [id-app-dev-eus-001];
ALTER ROLE db_datawriter ADD MEMBER [id-app-dev-eus-001];
```

This step is deliberately not part of the 2.5 hour hands-on. Discuss how your team would automate it (a pipeline job on a self-hosted runner, or a deployment script).

## Part 4: GitHub Actions delivery (facilitator demo, then repeat later)

Files in `part4-cicd/`:

| File | Purpose |
|---|---|
| `backend.tf` | Remote state in Azure Storage with Entra auth and OIDC. No keys |
| `.github/workflows/terraform-ci.yml` | On pull request: `fmt`, `validate`, Checkov scan, then `plan` with a **read-only** identity, posted as a PR comment |
| `.github/workflows/terraform-cd.yml` | On merge to `main`: plan, then apply of the **exact saved plan** after a reviewer approves the `dev` environment |
| `.github/dependabot.yml` | Weekly PRs when a newer AVM module or provider version exists |
| `.github/copilot-instructions.md` | Rules GitHub Copilot follows in this repo (pin versions, AVM first, no secrets) |
| `config/dev.tfvars` | Non-secret settings (region, names, tags) used by the workflows. **Edit this to match the region you deployed to** |
| `bootstrap.ps1` | One-time, re-runnable creation of state storage, two OIDC identities (plan and apply), the GitHub variables and the approval gate |

To run it in your own organization:

```powershell
# 1. Edit config/dev.tfvars (region, tags). Create an empty GitHub repo.
# 2. Bootstrap Azure and GitHub (needs az and gh logged in; gh needs the "workflow" scope to push workflow files):
./bootstrap.ps1 -GitHubOrg <org> -GitHubRepo <repo> -ConfigureGitHub -ApproverGitHubUser <your-github-username> `
    -SqlEntraAdminLogin "<group or user>" -SqlEntraAdminObjectId "<object id>"
# 3. Migrate your local state to the remote backend (the script prints the exact command), then push main.
```

Then in GitHub:
1. Optional: **Settings > Branches**: protect `main` (require a pull request and the CI checks).
2. Create a branch, change a tag in `config/dev.tfvars`, open a pull request, read the plan comment, merge, approve the `dev` deployment, watch the apply.

Migrate your local state once with the `terraform init -migrate-state -backend-config=...` command the bootstrap script prints. Run it **after** `terraform apply` of Parts 1 to 3 so the plan in CI has nothing to recreate. Make sure `config/dev.tfvars` matches your local `terraform.tfvars` (region and tags), or the first CI plan shows differences.

Things worth knowing:
- **OIDC subject format.** Newer GitHub organizations put immutable IDs in the token subject (`repo:org@<id>/repo@<id>`). The bootstrap script reads the right prefix from GitHub. If you create federated credentials by hand, copy the subject from the error message of a failed login (`AADSTS700213`) or from `gh api repos/<org>/<repo>/actions/oidc/customization/sub`.
- **The saved plan is sensitive.** The plan artifact that the apply job downloads contains sensitive values (for example the demo secret). It expires after a day, but only use this pattern in **private** repositories for real workloads.
- **PowerShell quoting.** If you run Terraform locally with a var file in PowerShell, quote the flag: `terraform plan "-var-file=config/dev.tfvars"`.

> **Environments and approvals:** on GitHub Free, environments with required reviewers work only on **public** repositories; private repositories need GitHub Team or higher. This lab contains no customer data, so a public repository is fine for the demo (https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments).

## Clean up

```powershell
terraform destroy
```

The Key Vault has purge protection on, so it stays soft-deleted for the retention period. That does not block a redeploy because the vault name has a random suffix.

## Stretch goals

1. Add a Network Security Group to each subnet with the `Azure/avm-res-network-networksecuritygroup/azurerm` module.
2. Add `lock = { kind = "CanNotDelete" }` to the Key Vault and SQL server.
3. Add a `test` environment: a second tfvars file and a second state key.
4. Replace the web app's public default with Application Gateway or Front Door in the hub.
5. Set `existing_private_dns_zone_ids` to point at your hub zones and confirm `terraform plan` stops creating zones.

## Adapting this to a real landing zone

| Lab behavior | Production change |
|---|---|
| Creates its own VNet with a lab address space | Take the spoke VNet from your landing-zone/vending process and peer it to the hub; use IPAM-assigned ranges |
| Creates 3 private DNS zones in the lab resource group | Pass hub zone IDs in `existing_private_dns_zone_ids`; the pipeline identity needs permission to create DNS zone groups on those zones (Private DNS Zone Contributor or a deployIfNotExists policy) |
| Subscription-scoped apply identity | Scope to a pre-created resource group; plan identity gets Reader |
| One environment | One state file, tfvars file and GitHub environment pair per subscription (dev, test, staging, QA, prod) |
| B1 plan, Basic database | Premium v3 plan with zone balancing, a General Purpose or higher SQL SKU, failover group per your RTO/RPO |
| Egress straight to the internet | UDR to the hub firewall; allow the required endpoints |
| GitHub-hosted runner | A self-hosted runner in the VNet if you need data-plane access to private resources |
| AVM telemetry off in the lab (`enable_telemetry = false`) | The module default is on. Decide per your policy; with it on, every plan shows ~30 in-place telemetry changes because the record embeds a timestamp |

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `terraform init` fails with "Filename too long" | `git config --global core.longpaths true` |
| Terraform prompts for variables | `terraform.tfvars` is missing or misnamed. It must be exactly that name |
| `subscription_id is a required provider property` | Set `$env:ARM_SUBSCRIPTION_ID` |
| `AuthorizationFailed` on a role assignment | Your identity needs Role Based Access Control Administrator (or Owner), not just Contributor |
| `.terraform` cannot be deleted or files are empty | The folder is inside OneDrive. Move the lab to a local path |
| Key Vault reference shows red in the portal | Wait a few minutes for RBAC propagation, check the private DNS zone is linked to the VNet, and check `vnetRouteAllEnabled` is true (Linux apps must route all traffic through the VNet to reach private endpoints; see https://learn.microsoft.com/azure/app-service/app-service-key-vault-references) |
| Plan wants to recreate the web app after a module bump | Read the module's release notes; bump one module at a time in its own PR |
| `terraform init` says "Unsupported Terraform Core version" | One module needs Terraform 1.16 or later. Upgrade Terraform (`terraform version` to check) |
| `az storage account create` fails with `DATA_COSMOS_TABLE` (bootstrap) | A stale Azure CLI extension (`storage-preview`). Run `az extension remove -n storage-preview`, or set `AZURE_EXTENSION_DIR` to an empty folder for that session |
| Workflow login fails with `AADSTS700213` | The federated credential subject does not match the token. Re-run `bootstrap.ps1` (see "OIDC subject format" in Part 4) |
| `git push` rejected with `fatal error in commit_refs_rules` | The token lacks the `workflow` scope needed to push `.github/workflows`. Use `gh auth login` with that scope |
| SQL server fails with `ProvisioningDisabled` ("Provisioning is restricted in this region") | Your subscription restricts Azure SQL in that region. Set `location` and `location_short` in `terraform.tfvars` to an allowed region (for example `westus3` / `wus3`), then `terraform destroy` anything already created in the old region |
| App Service plan fails with "Current Limit (B1 App Service instances): 0" | No App Service quota in that region for that SKU. Pick another region, or request quota (Portal > Quotas > App Service) |
