<#
.SYNOPSIS
  One-time bootstrap for Terraform + GitHub Actions: remote state storage and two
  OIDC-federated managed identities (no secrets stored anywhere).

.DESCRIPTION
  Creates, in the subscription you are logged in to with az:
    - A resource group with a storage account + 'tfstate' container (Entra auth only, versioned)
    - id-tfplan  : used by pull-request and plan jobs   (Reader + state access)
    - id-tfapply : used only by the approved apply job  (Contributor + RBAC Administrator + state access)
    - Federated credentials tied to YOUR repo and GitHub environments
  Optionally sets the GitHub repository variables the workflows read (needs the gh CLI).

  TWO SCOPES
    Default             Creates its own state resource group, and grants the identities their roles on the
                        SUBSCRIPTION (the lab's resource group is created by Terraform, so the apply identity
                        needs to be able to create one). Needs rights on the subscription.
    -ResourceGroup X    X is an EXISTING resource group (the same one as resource_group_name in terraform.tfvars).
                        The state storage account and both identities are created INSIDE it, and every role is
                        granted on that resource group only. Nothing is created or granted at subscription level,
                        so Contributor plus Role Based Access Control Administrator on X is enough to run this.
                        terraform destroy does not remove the storage account or identities (they are not in the
                        Terraform state): see "Clean up" in the README.

.PARAMETER ResourceGroup
  An existing resource group to use for everything (see TWO SCOPES). Leave out for the default.

.EXAMPLE
  ./bootstrap.ps1 -GitHubOrg contoso -GitHubRepo tf-app-lab -ConfigureGitHub `
      -SqlEntraAdminLogin 'dba-group' -SqlEntraAdminObjectId '<object-id>'

.EXAMPLE
  ./bootstrap.ps1 -GitHubOrg contoso -GitHubRepo tf-app-lab -ResourceGroup rg-tflab-sbx-eus-001 -ConfigureGitHub `
      -SqlEntraAdminLogin 'dba-group' -SqlEntraAdminObjectId '<object-id>'
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)] [string] $GitHubOrg,
  [Parameter(Mandatory)] [string] $GitHubRepo,
  [string] $ResourceGroup,
  [string] $Location = 'eastus',
  [string] $StateResourceGroup = 'rg-tfstate-lab-001',
  [switch] $ConfigureGitHub,
  [string] $ApproverGitHubUser,
  [string] $SqlEntraAdminLogin,
  [string] $SqlEntraAdminObjectId
)

$ErrorActionPreference = 'Stop'

function Invoke-Az {
  $out = & az @args
  if ($LASTEXITCODE -ne 0) { throw "az $($args -join ' ') failed" }
  return $out
}

$account = Invoke-Az account show -o json | ConvertFrom-Json
$subId = $account.id
$tenantId = $account.tenantId
$scope = "/subscriptions/$subId"
$suffix = -join ((97..122) + (48..57) | Get-Random -Count 5 | ForEach-Object { [char]$_ })
$stateAccount = "sttfstate$suffix"
$repoSlug = "$GitHubOrg/$GitHubRepo"

if ($ResourceGroup) {
  # One existing resource group holds everything, and the roles are granted on it alone.
  $rgInfo = Invoke-Az group show -n $ResourceGroup -o json | ConvertFrom-Json
  $StateResourceGroup = $ResourceGroup
  $scope = $rgInfo.id
  if (-not $PSBoundParameters.ContainsKey('Location')) { $Location = $rgInfo.location }
}

# The OIDC subject GitHub puts in tokens. Newer organizations use immutable IDs
# (repo:org@<id>/repo@<id>) instead of repo:org/repo, so ask GitHub instead of guessing.
$subPrefix = "repo:$repoSlug"
$detected = & gh api "repos/$repoSlug/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty' 2>$null
if ($LASTEXITCODE -eq 0 -and $detected) { $subPrefix = $detected }

Write-Host "Subscription: $($account.name) ($subId)" -ForegroundColor Cyan
if ($ResourceGroup) { Write-Host "Resource group: $ResourceGroup (roles are granted on this group only)" -ForegroundColor Cyan }
Write-Host "Repository:   $repoSlug" -ForegroundColor Cyan
Write-Host "OIDC subject: $subPrefix" -ForegroundColor Cyan

# --- State storage -----------------------------------------------------------------------------
if (-not $ResourceGroup) { Invoke-Az group create -n $StateResourceGroup -l $Location -o none }
# Re-runnable: reuse the state account from a previous run.
$existingAccount = & az storage account list -g $StateResourceGroup --query "[?starts_with(name,'sttfstate')].name | [0]" -o tsv 2>$null
if ($existingAccount) { $stateAccount = $existingAccount }
else {
  Invoke-Az storage account create -n $stateAccount -g $StateResourceGroup -l $Location `
    --sku Standard_ZRS --kind StorageV2 --min-tls-version TLS1_2 `
    --allow-blob-public-access false --allow-shared-key-access false -o none
}
Invoke-Az storage account blob-service-properties update --account-name $stateAccount -g $StateResourceGroup `
  --enable-versioning true --enable-delete-retention true --delete-retention-days 14 -o none
# Created through ARM so no data-plane permission is needed at this point.
Invoke-Az storage container-rm create --storage-account $stateAccount -g $StateResourceGroup -n tfstate -o none
$stateId = (Invoke-Az storage account show -n $stateAccount -g $StateResourceGroup --query id -o tsv)

# Owner/Contributor do not include blob data access. Grant it to whoever runs this script so
# 'terraform init -migrate-state' works locally (this is a user; skipped for service principals).
$me = & az ad signed-in-user show --query id -o tsv 2>$null
if ($LASTEXITCODE -eq 0 -and $me) {
  Invoke-Az role assignment create --assignee-object-id $me --assignee-principal-type User `
    --role 'Storage Blob Data Contributor' --scope $stateId -o none
}

# --- Identities + federated credentials -------------------------------------------------------
$identities = @{
  plan  = @{
    name     = 'id-tfplan'
    subjects = @{
      'pull-request'  = "${subPrefix}:pull_request"
      'env-dev-plan'  = "${subPrefix}:environment:dev-plan"
    }
    roles    = @(@{ role = 'Reader'; scope = $scope })
  }
  apply = @{
    name     = 'id-tfapply'
    subjects = @{ 'env-dev' = "${subPrefix}:environment:dev" }
    roles    = @(
      @{ role = 'Contributor'; scope = $scope },
      @{ role = 'Role Based Access Control Administrator'; scope = $scope }
    )
  }
}

$clientIds = @{}
foreach ($key in $identities.Keys) {
  $id = $identities[$key]
  $created = Invoke-Az identity create -n $id.name -g $StateResourceGroup -l $Location -o json | ConvertFrom-Json
  $clientIds[$key] = $created.clientId

  foreach ($cred in $id.subjects.GetEnumerator()) {
    Invoke-Az identity federated-credential create --identity-name $id.name -g $StateResourceGroup `
      --name $cred.Key --issuer 'https://token.actions.githubusercontent.com' `
      --subject $cred.Value --audiences 'api://AzureADTokenExchange' -o none
  }

  $roles = $id.roles + @(@{ role = 'Storage Blob Data Contributor'; scope = $stateId })
  foreach ($r in $roles) {
    Invoke-Az role assignment create --assignee-object-id $created.principalId `
      --assignee-principal-type ServicePrincipal --role $r.role --scope $r.scope -o none
  }
}

# --- GitHub repository variables ---------------------------------------------------------------
$vars = [ordered]@{
  AZURE_TENANT_ID           = $tenantId
  AZURE_SUBSCRIPTION_ID     = $subId
  AZURE_CLIENT_ID_PLAN      = $clientIds['plan']
  AZURE_CLIENT_ID_APPLY     = $clientIds['apply']
  TF_STATE_RG               = $StateResourceGroup
  TF_STATE_SA               = $stateAccount
  SQL_ENTRA_ADMIN_LOGIN     = $SqlEntraAdminLogin
  SQL_ENTRA_ADMIN_OBJECT_ID = $SqlEntraAdminObjectId
}

if ($ConfigureGitHub) {
  foreach ($v in $vars.GetEnumerator()) {
    if ($v.Value) { & gh variable set $v.Key --body $v.Value --repo $repoSlug }
  }
  foreach ($envName in 'dev-plan', 'dev') {
    & gh api -X PUT "repos/$repoSlug/environments/$envName" --silent
  }
  if ($ApproverGitHubUser) {
    # Required reviewer on the apply environment only (the plan environment has no gate).
    $approverId = & gh api "users/$ApproverGitHubUser" --jq .id
    $payload = @{ reviewers = @(@{ type = 'User'; id = [int]$approverId }) } | ConvertTo-Json -Depth 4 -Compress
    $payload | & gh api -X PUT "repos/$repoSlug/environments/dev" --input - --silent
    Write-Host "Required reviewer on 'dev': $ApproverGitHubUser" -ForegroundColor Green
  }
  Write-Host "GitHub variables and environments created." -ForegroundColor Green
}
else {
  Write-Host "`nSet these as GitHub repository VARIABLES (not secrets - they are not sensitive):" -ForegroundColor Yellow
  $vars.GetEnumerator() | ForEach-Object { Write-Host ("  {0} = {1}" -f $_.Key, $_.Value) }
}

Write-Host @"

Next steps (GitHub UI):
  1. Settings > Environments > dev > Required reviewers: add yourself / the team that approves deploys.
  2. Settings > Branches > add a rule for 'main': require a pull request and the 'Terraform CI' checks.
  3. Run locally: terraform init -migrate-state -backend-config="resource_group_name=$StateResourceGroup" `
       -backend-config="storage_account_name=$stateAccount" -backend-config="container_name=tfstate" -backend-config="key=app-dev.tfstate"
"@

if ($ResourceGroup) {
  Write-Host @"

Resource group mode: put  resource_group_name = "$ResourceGroup"  in config/dev.tfvars and keep it the same as your
local terraform.tfvars. Without it the first CI plan tries to create a resource group, which the apply identity
(rights on this group only) is not allowed to do.
"@ -ForegroundColor Yellow
}
