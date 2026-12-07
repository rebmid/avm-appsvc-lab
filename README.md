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

**A sandbox by design, in one resource group.** Everything lives in a single resource group with its own VNet and its own private DNS zones, in **East US** by default. Either Terraform creates that group (`rg-tflab-sbx-eus-001`), or you name one that already exists (`resource_group_name`), for example a group your platform team created for you in a shared dev subscription. With an existing group Terraform only reads it, and **Contributor plus Role Based Access Control Administrator on that one group is enough**: no subscription-level rights. Nothing is peered to a hub, and nothing outside the resource group is created or changed (the lab registers no resource providers by default). Every resource is named `...tflab-sbx...` and tagged `purpose` and `delete-after`, and there are no locks, so the whole lab is removed in one step (see [Clean up](#clean-up)). It uses the cheapest SKUs that still show the private-endpoint pattern: about $1.34 a day (see [What it costs](#what-it-costs)).

**Time:** about 2.5 hours in the workshop. You deploy the whole lab in one go (about 45 minutes hands-on). Part 4 (GitHub Actions) is a facilitator demo you repeat later in your own GitHub organization.

## How the repo is organized

One repository, one project. The Terraform files are at the top level, so you clone the repo, open it, and deploy.

| File or folder | Contents |
|---|---|
| `terraform.tf`, `variables.tf`, `locals.tf`, `.terraform.lock.hcl` | Provider config, inputs, naming locals, pinned provider versions |
| `avm.foundation.tf`, `avm.network.tf` | Resource group, Log Analytics, managed identity, VNet and subnets, private DNS zones |
| `avm.key_vault.tf`, `avm.sql_server.tf` | Key Vault and Azure SQL, both with private endpoints |
| `avm.app_service.tf` | App Service plan and web app |
| `terraform.tfvars.example` | The template for **your** settings file, `terraform.tfvars` (git-ignored) |
| `preflight.ps1` | Read-only check that your subscription, resource group and region will accept the lab |
| `part4-cicd/` | GitHub Actions (CI and CD), remote state backend, bootstrap script, Dependabot, Copilot instructions. Only for Part 4 |

## Quick start: clone, fill in one file, deploy

1. `git clone https://github.com/rebmid/avm-appsvc-lab.git C:\src\avm-appsvc-lab` (use a folder **outside OneDrive/SharePoint**: sync clients lock `.terraform`)
2. In VS Code: **File > Open Folder**, choose `C:\src\avm-appsvc-lab`, then **Terminal > New Terminal**.
3. Sign in (below), then `Copy-Item .\terraform.tfvars.example .\terraform.tfvars`, open `terraform.tfvars` and fill in your values (SQL admin, resource group, tags). Save.
4. `terraform init`, then `terraform plan -out tfplan`, then `terraform apply tfplan`.

`terraform.tfvars` is the only file you type into.

## Prerequisites

- **Terraform 1.16 or later** (the Log Analytics AVM module requires it; check with `terraform version`), Azure CLI, Git, VS Code with the HashiCorp Terraform extension
- An Azure **non-production** subscription, or just a **resource group** in one. Two ways to run it:
  - **A resource group that already exists** (your platform team created it): you name it in `resource_group_name`, and Contributor plus Role Based Access Control Administrator **on that resource group** is all you need.
  - **Terraform creates the resource group:** you need Contributor plus Role Based Access Control Administrator (or Owner) on the subscription.
- Windows only, once per machine: `git config --global core.longpaths true`
- Sign in with plain `az login` (browser or Windows Hello), not `az login --use-device-code`. Microsoft recommends blocking the device code flow with Conditional Access, so it may already be blocked in your tenant. Azure also requires multifactor authentication for user sign-ins that create or change resources through the CLI and infrastructure-as-code tools ([details](https://learn.microsoft.com/entra/identity/authentication/concept-mandatory-multifactor-authentication))

```powershell
az login
az account set --subscription "<your subscription id>"
$env:ARM_SUBSCRIPTION_ID = (az account show --query id -o tsv)
az ad signed-in-user show --query "{upn:userPrincipalName,id:id}" -o json   # you need both values below
```

## Before you deploy: region, quota and capacity

Run the read-only check first (a minute or two). Fix every `[FAIL]` it prints.

```powershell
.\preflight.ps1 -ResourceGroup <your resource group>      # or just  .\preflight.ps1  if Terraform will create the group
```

## Fill in your settings

```powershell
Copy-Item .\terraform.tfvars.example .\terraform.tfvars
```

Edit `terraform.tfvars`:
- Set `sql_entra_admin_login` and `sql_entra_admin_object_id` to your values (in real life this is an Entra **group** of DBAs, not a person).
- **Resource group:** if you were given one, uncomment `resource_group_name` and set it to that group's exact name. Terraform then deploys into it and only reads it. Left commented out, Terraform creates `rg-tflab-sbx-eus-001`, which needs permission to create resource groups on the subscription.
- Set `delete-after` in `tags` to the day you will remove the sandbox, and add any tags your Azure Policy requires (preflight lists them).
- If preflight said Azure SQL is blocked in your region, uncomment `sql_region`.
- If preflight listed resource providers that are not registered, ask a subscription Owner or Contributor to register them once (`az provider register --namespace <name>`, free). If you are one, you can instead set `register_resource_providers = true`.

**The AVM modules are not in the repo and you do not download them by hand.** Each `module` block has a `source` (for example `Azure/avm-res-keyvault-vault/azurerm`) and an exact `version`. `terraform init` downloads those modules from the public Terraform Registry into a local `.terraform/` folder. Your machine needs outbound HTTPS to `registry.terraform.io`, `github.com` and `releases.hashicorp.com`. Browse any module's code, inputs and examples at https://aka.ms/avm.

## Deploy everything in one go

```powershell
terraform init
terraform plan -out tfplan      # about 40 to add, 0 to destroy
terraform apply tfplan          # about 10 to 15 minutes; SQL and the web app take longest
```

While it runs, read the files in the order Azure builds them:
- `avm.foundation.tf` and `avm.network.tf`: the `source` and `version` of each module, how `resource_group_name` chooses between creating the resource group and reading an existing one, `diagnostic_settings = local.diagnostic_settings` (the same interface works on every AVM module), and how `private_dns_zone_ids` chooses between a zone created here and one you supply (the switch for a hub-and-spoke landing zone with central private DNS).
- `avm.key_vault.tf` and `avm.sql_server.tf`: `private_endpoints` on both modules (one block creates the endpoint **and** the DNS zone group). Key Vault uses Azure RBAC and the web app's identity gets only `Key Vault Secrets User`. SQL uses `azuread_authentication_only = true`: there is no SQL password to store, rotate or leak. The demo secret is written with `azapi_resource_action` (ARM control plane), so it works even though the vault has public access off and your laptop or runner is outside the VNet.
- `avm.app_service.tf`: VNet integration (outbound), the private endpoint (inbound) and `DEMO_API_KEY`, a pointer to the vault instead of a secret.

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
CREATE USER [id-tflab-sbx-eus-001] FROM EXTERNAL PROVIDER;   -- use the app_identity_name output
ALTER ROLE db_datareader ADD MEMBER [id-tflab-sbx-eus-001];
ALTER ROLE db_datawriter ADD MEMBER [id-tflab-sbx-eus-001];
```

This step is deliberately not part of the 2.5 hour hands-on. Discuss how your team would automate it (a pipeline job on a self-hosted runner, or a deployment script).

## Part 4: GitHub Actions delivery (facilitator demo, then repeat later)

Not needed for the deployment above. The pipeline files are in `part4-cicd/`:

| File | Purpose |
|---|---|
| `backend.tf` | Remote state in Azure Storage with Entra auth and OIDC. No keys |
| `.github/workflows/terraform-ci.yml` | On pull request: `fmt`, `validate`, Checkov scan, then `plan` with a **read-only** identity, posted as a PR comment |
| `.github/workflows/terraform-cd.yml` | On merge to `main`: plan, then apply of the **exact saved plan** after a reviewer approves the `dev` environment |
| `.github/dependabot.yml` | Weekly PRs when a newer AVM module or provider version exists |
| `.github/copilot-instructions.md` | Rules GitHub Copilot follows in this repo (pin versions, AVM first, no secrets) |
| `config/dev.tfvars` | Non-secret settings (workload, environment, region, tags) used by the workflows. **Keep it in step with your local `terraform.tfvars`** (same names and region) |
| `bootstrap.ps1` | One-time, re-runnable creation of state storage, two OIDC identities (plan and apply), the GitHub variables and the approval gate. `-ResourceGroup <name>` keeps all of it inside one existing resource group |

To run it in your own organization, first detach your folder from this workshop repository and bring the pipeline files up next to the Terraform files (`backend.tf`, `bootstrap.ps1`, `.github\` and `config\` then sit beside the `.tf` files):

```powershell
git remote remove origin
Copy-Item .\part4-cicd\* . -Recurse -Force
```

Then:

```powershell
# 1. Edit config/dev.tfvars (names, region, tags). Create an empty GitHub repo.
# 2. Bootstrap Azure and GitHub (needs az and gh logged in; gh needs the "workflow" scope to push workflow files):
./bootstrap.ps1 -GitHubOrg <org> -GitHubRepo <repo> -ConfigureGitHub -ApproverGitHubUser <your-github-username> `
    -SqlEntraAdminLogin "<group or user>" -SqlEntraAdminObjectId "<object id>"
# 3. Migrate your local state to the remote backend (the script prints the exact command), then push main.
```

**Rights on one resource group only?** Add `-ResourceGroup <name>` (the same group as `resource_group_name`). The state storage account and both identities are created inside that group and every role is granted on it, with nothing at subscription level. Also set `resource_group_name` in `config/dev.tfvars`; otherwise the first CI plan tries to create a resource group, which the apply identity is not allowed to do.

Then in GitHub:
1. Optional: **Settings > Branches**: protect `main` (require a pull request and the CI checks).
2. Create a branch, change a tag in `config/dev.tfvars`, open a pull request, read the plan comment, merge, approve the `dev` deployment, watch the apply.

Migrate your local state once with the `terraform init -migrate-state -backend-config=...` command the bootstrap script prints. Run it **after** `terraform apply` so the plan in CI has nothing to recreate. Make sure `config/dev.tfvars` matches your local `terraform.tfvars` (workload, environment, region, `sql_region` if you use it, and tags), or the first CI plan shows differences (different names mean every resource is replaced).

Things worth knowing:
- **OIDC subject format.** Newer GitHub organizations put immutable IDs in the token subject (`repo:org@<id>/repo@<id>`). The bootstrap script reads the right prefix from GitHub. If you create federated credentials by hand, copy the subject from the error message of a failed login (`AADSTS700213`) or from `gh api repos/<org>/<repo>/actions/oidc/customization/sub`.
- **The saved plan is sensitive.** The plan artifact that the apply job downloads contains sensitive values (for example the demo secret). It expires after a day, but only use this pattern in **private** repositories for real workloads.
- **PowerShell quoting.** If you run Terraform locally with a var file in PowerShell, quote the flag: `terraform plan "-var-file=config/dev.tfvars"`.

> **Environments and approvals:** on GitHub Free, environments with required reviewers work only on **public** repositories; private repositories need GitHub Team or higher. This lab contains no customer data, so a public repository is fine for the demo (https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments).

## Clean up

What "remove the lab" means depends on who owns the resource group. Stopping or deleting the web app is not enough: the App Service plan keeps billing until it is gone.

**Terraform created the resource group** (you left `resource_group_name` out). Two commands remove everything:

```powershell
terraform destroy
az group exists -n <your resource group>     # prints false when it is gone
```

If you lost your state (rebuilt laptop, deleted folder), delete the group directly: `az group delete -n <your resource group> --yes`.

**You deployed into an existing resource group** (`resource_group_name` is set). `terraform destroy` removes everything the lab created inside it and leaves the group itself alone, because the group is not yours to delete:

```powershell
terraform destroy
az resource list -g <your resource group> --query "[?tags.purpose=='terraform-workshop-sandbox'].{name:name,resourceType:type}" -o table     # prints nothing when the lab is gone (az cannot combine --tag with -g, so this filters with a query)
```

Keep the state until you have destroyed. If you lost it, do not delete the group: ask whoever owns it to empty it, or remove the lab's resources in the portal (they carry the tags from your `tags` variable).

**Also, either way**
- If you added the `CanNotDelete` locks from the stretch goals, remove them first.
- **Part 4, default mode:** `bootstrap.ps1` created its own resource group for remote state (`rg-tfstate-lab-001`) and two managed identities. Delete that group separately.
- **Part 4, with `bootstrap.ps1 -ResourceGroup`:** the state storage account (`sttfstate...`) and the two identities live in your resource group, and `terraform destroy` does not remove them because they are not in the Terraform state. Remove them with:

```powershell
$rg = "<your resource group>"
az storage account delete -n <the sttfstate... account> -g $rg --yes
foreach ($n in "id-tfplan", "id-tfapply") {
  $principal = az identity show -n $n -g $rg --query principalId -o tsv
  az role assignment delete --assignee $principal --resource-group $rg     # first, so no orphaned assignment is left on the group
  az identity delete -n $n -g $rg
}
```

Two things stay behind briefly on purpose, and neither costs anything nor blocks a redeploy:

| Left behind | Why | Blocks a redeploy? |
|---|---|---|
| Key Vault, soft-deleted | Purge protection is on, so it cannot be purged early. It disappears when the soft-delete period ends (7 days in the lab). Soft-deleted standard vaults are not charged | No: the vault name has a random suffix |
| Log Analytics workspace, soft-deleted | A deleted workspace is recoverable for 14 days and its name stays reserved meanwhile | No: the workspace name has the random suffix too |

The lab registers no resource providers by default, so there is nothing at subscription level to undo.

## Stretch goals

1. Add a Network Security Group to each subnet with the `Azure/avm-res-network-networksecuritygroup/azurerm` module. Some landing zones require one on every subnet by policy.
2. Add `lock = { kind = "CanNotDelete" }` to the Key Vault and SQL server (remove the locks before `terraform destroy`; they exist to stop exactly that).
3. Add a `test` environment: a second tfvars file and a second state key.
4. Replace the web app's public default with Application Gateway or Front Door in the hub.
5. Set `existing_private_dns_zone_ids` to point at your hub zones and confirm `terraform plan` stops creating zones.
6. Add a budget alert scoped to the lab resource group. A budget alerts you; it does not stop spending, so it complements removing the sandbox, it does not replace it.

## Adapting this to a real landing zone

| Lab behavior | Production change |
|---|---|
| Creates its own VNet with a lab address space | Take the spoke VNet from your landing-zone/vending process and peer it to the hub; use IPAM-assigned ranges |
| Terraform creates the resource group (default) | Your platform team or subscription vending creates and tags the group; set `resource_group_name`. Terraform then only reads it, and the pipeline needs rights on that group alone |
| Creates 3 private DNS zones in the lab resource group | Pass hub zone IDs in `existing_private_dns_zone_ids`; the pipeline identity needs permission to create DNS zone groups on those zones (Private DNS Zone Contributor or a deployIfNotExists policy) |
| Subscription-scoped apply identity (default `bootstrap.ps1`) | Scope both identities to the resource group with `bootstrap.ps1 -ResourceGroup`; the plan identity gets Reader |
| Registers no resource providers (`register_resource_providers = false`) | Keep it false. Providers are registered once through your platform process, so the pipeline never needs subscription-level rights |
| One environment | One state file, tfvars file and GitHub environment pair per subscription (dev, test, staging, QA, prod) |
| B1 plan, Basic database, SQL backups `Local` | Premium v3 plan with zone balancing, a General Purpose or higher SQL SKU, `Geo` or `GeoZone` backups and a failover group per your RTO/RPO |
| Key Vault soft delete 7 days, purge protection on | Keep purge protection on; raise `key_vault_soft_delete_retention_days` (up to 90). It is fixed when the vault is created |
| Log Analytics capped at 0.1 GB a day | Set `log_analytics_daily_cap_gb = -1` (or size it from real ingestion) and send logs to your central workspace |
| Names `tflab` / `sbx` and a `delete-after` tag | Your naming and tagging standard (`workload`, `environment`, `tags`) |
| `sql_region` unset (SQL beside everything else) | Keep it unset. `sql_region` is an escape hatch for a regional restriction, not a design: it puts SQL in a different region from the app |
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
| `Failed to retrieve resource ... module.resource_group[0] ... AuthorizationFailed ... Microsoft.Resources/subscriptions/resourceGroups/read` | You do not have rights on the subscription and `resource_group_name` is not set, so Terraform tried to create a resource group. Set `resource_group_name` to the group you were given |
| `Resource Group (Subscription: "..." Resource Group Name: "...") was not found` | `resource_group_name` is misspelled, or the group is in another subscription than `ARM_SUBSCRIPTION_ID`, or you have no access to it. Check `az group show -n <name>` |
| `Warning: Check block assertion failed ... The resource group is not in ...` | The group is in another region than `location`. It still works (everything deploys to `location`), but Azure Policy can require the two to match. Use a group in your region or change `location` |
| `MissingSubscriptionRegistration` (the subscription is not registered to use namespace ...) | The lab registers no providers by default. Ask a subscription Owner or Contributor to run `az provider register --namespace <name>` (preflight lists which), or set `register_resource_providers = true` if you are one |
| `.terraform` cannot be deleted or files are empty | The folder is inside OneDrive. Move the lab to a local path |
| Key Vault reference shows red in the portal | Wait a few minutes for RBAC propagation, check the private DNS zone is linked to the VNet, and check `vnetRouteAllEnabled` is true (Linux apps must route all traffic through the VNet to reach private endpoints; see https://learn.microsoft.com/azure/app-service/app-service-key-vault-references) |
| Plan wants to recreate the web app after a module bump | Read the module's release notes; bump one module at a time in its own PR |
| `terraform init` says "Unsupported Terraform Core version" | One module needs Terraform 1.16 or later. Upgrade Terraform (`terraform version` to check) |
| `az storage account create` fails with `DATA_COSMOS_TABLE` (bootstrap) | A stale Azure CLI extension (`storage-preview`). Run `az extension remove -n storage-preview`, or set `AZURE_EXTENSION_DIR` to an empty folder for that session |
| Workflow login fails with `AADSTS700213` | The federated credential subject does not match the token. Re-run `bootstrap.ps1` (see "OIDC subject format" in Part 4) |
| `git push` rejected with `fatal error in commit_refs_rules` | The token lacks the `workflow` scope needed to push `.github/workflows`. Use `gh auth login` with that scope |
| SQL server fails with `ProvisioningDisabled` ("Provisioning is restricted in this region") or `RegionDoesNotAllowProvisioning` | Your subscription cannot create SQL servers in that region. Set `sql_region` in `terraform.tfvars` (only the SQL server moves) and run `terraform apply` again, or request region access. See [Before you deploy](#before-you-deploy-region-quota-and-capacity) |
| App Service plan fails with "Current Limit (B1 App Service instances): 0" or `SubscriptionIsOverQuotaForSku` | No quota for that SKU in that region. Request it (Portal > Quotas > App Service), set `app_service_plan_sku` to `B2`, `S1` or `P0v3`, or pick another region |
| App Service plan fails with "No available instances to satisfy this request" | Capacity, not quota. Retry later, try another SKU, then another region |
