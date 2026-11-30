<#
.SYNOPSIS
  Pre-flight check for the AVM App Service lab: will this subscription, resource group and region accept it?

.DESCRIPTION
  READ-ONLY by default. It creates, changes and deletes nothing unless you pass -Canary.

  Two ways to use it
    Whole subscription   ./preflight.ps1                         Terraform creates the resource group
    One resource group   ./preflight.ps1 -ResourceGroup <name>   the group already exists and you have rights on it only

  Checks
    1  Azure CLI is signed in, the subscription is enabled, and which offer it is
       (free, trial and credit offers often start with zero App Service quota)
    2  (-ResourceGroup) The group exists, and is in the region you chose
    3  The resource providers the lab uses are registered
    4  Your role assignments are enough (create resources AND create role assignments), at the right scope
    5  Azure SQL accepts new servers in the SQL region, and which other regions do if it does not
    6  App Service offers the plan SKU (Linux) in the region
    7  Azure Policy assignments that usually block this lab: allowed locations, required tags, public access, private DNS
    8  The lab VNet range does not overlap VNets you can see
    9  The lab names are free (the resource group, or with -ResourceGroup the names inside it)

  With only rights on a resource group, Azure shows you the VNets inside that group but not those elsewhere in
  the subscription, so the address-overlap check is partial. The script says so instead of printing a false PASS.
  (Policy is not affected: it is read at the group's scope, which includes what is inherited from above.)

  What no read-only check can tell you is App Service quota and physical capacity. The Azure Quota API does
  not cover App Service, and quota is not capacity (a limit of 10 does not mean a VM is free right now).
  -Canary answers it for real: it creates one App Service plan and one empty, private SQL server in the regions
  you chose, reports the exact result, then deletes what it created. About five minutes; the plan costs a
  fraction of a cent.
    Without -ResourceGroup it creates, then deletes, one throwaway resource group that holds them.
    With -ResourceGroup it creates the two resources INSIDE your group and deletes only those two (matched
    by exact name and by the created-by tag it set). It never creates, changes or deletes the group.

.PARAMETER SubscriptionId
  Defaults to the subscription az is currently using. The script never runs "az account set".

.PARAMETER ResourceGroup
  Name of an existing resource group the lab will deploy into (terraform.tfvars: resource_group_name).

.PARAMETER Location
  Region for everything except (optionally) the SQL server. Default eastus.

.PARAMETER SqlLocation
  Region for the SQL server. Defaults to -Location. Use it to test the sql_region fallback.

.PARAMETER Tag
  Tags to put on the canary resources, for example -Tag 'CostCenter=1234','Owner=you@contoso.com'.
  Use it when Azure Policy requires tags (this script lists the required tag names).

.EXAMPLE
  ./preflight.ps1
  Read-only check for East US with the lab defaults.

.EXAMPLE
  ./preflight.ps1 -ResourceGroup rg-tflab-sbx-eus-001
  Read-only check for deploying into an existing resource group in East US.

.EXAMPLE
  ./preflight.ps1 -Location eastus -SqlLocation centralus
  Check the plan "everything in East US, SQL in Central US".

.EXAMPLE
  ./preflight.ps1 -ResourceGroup rg-tflab-sbx-eus-001 -Canary -Tag 'CostCenter=1234'
  Also create and delete the two throwaway resources inside that group (needs Contributor on it).
#>
[CmdletBinding()]
param(
  [string] $SubscriptionId,
  [string] $ResourceGroup,
  [string] $Location = 'eastus',
  [string] $SqlLocation,
  [string] $AppServicePlanSku = 'B1',
  [string] $Workload = 'tflab',
  [string] $Environment = 'sbx',
  [string] $LocationShort = 'eus',
  [string] $VnetAddressSpace = '10.50.0.0/24',
  [string[]] $Tag = @(),
  [string] $SqlAdminLogin,
  [string] $SqlAdminObjectId,
  [switch] $Canary
)

$ErrorActionPreference = 'Stop'
if (-not $SqlLocation) { $SqlLocation = $Location }
$script:counts = @{ PASS = 0; WARN = 0; FAIL = 0 }

$shortCodes = @{
  eastus = 'eus'; eastus2 = 'eus2'; centralus = 'cus'; southcentralus = 'scus'; northcentralus = 'ncus'
  westcentralus = 'wcus'; westus = 'wus'; westus2 = 'wus2'; westus3 = 'wus3'
}

# ----------------------------------------------------------------------------------------------- helpers
function Write-Result {
  param(
    [ValidateSet('PASS', 'WARN', 'FAIL', 'INFO')] [string] $Level,
    [string] $Message,
    [string[]] $Detail = @()
  )
  $color = @{ PASS = 'Green'; WARN = 'Yellow'; FAIL = 'Red'; INFO = 'Gray' }[$Level]
  if ($Level -ne 'INFO') { $script:counts[$Level] = $script:counts[$Level] + 1 }
  Write-Host ('[{0}] {1}' -f $Level, $Message) -ForegroundColor $color
  foreach ($d in $Detail) { Write-Host ('       {0}' -f $d) -ForegroundColor DarkGray }
}

# Runs az and never throws. Arguments that cmd.exe would treat specially (az is a .cmd file) are quoted.
function Invoke-Az {
  $quoted = foreach ($a in $args) {
    if ("$a" -match '[()|&<>^%]') { '"' + ("$a" -replace '"', '\"') + '"' } else { "$a" }
  }
  $errFile = [System.IO.Path]::GetTempFileName()
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & az @quoted 2> $errFile
    $code = $LASTEXITCODE
    $err = Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue
  }
  finally {
    $ErrorActionPreference = $prev
    Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
  }
  [pscustomobject]@{ Code = $code; Out = (@($out) -join "`n"); Err = "$err" }
}

function ConvertFrom-AzJson {
  param($Result)
  if ($Result.Code -ne 0 -or [string]::IsNullOrWhiteSpace($Result.Out)) { return $null }
  try {
    $parsed = $Result.Out | ConvertFrom-Json
    # An empty JSON array unrolls to nothing. Return an empty array so "no results" is not mistaken for a failure.
    if ($null -eq $parsed) { return , @() }
    return $parsed
  }
  catch { return $null }
}

function Get-ShortError {
  param([string] $Text, [int] $Max = 520)
  # az prints WARNING lines before the real ERROR; keep only the error text.
  $t = "$Text"
  if ($t -match '(?s)ERROR:\s*(.+)$') { $t = $Matches[1] }
  $t = ($t -replace '\s+', ' ').Trim()
  if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max) + '...' }
  $t
}

function Get-RegionKey { param([string] $Name) ("$Name" -replace '\s', '').ToLowerInvariant() }

function ConvertTo-IpRange {
  param([string] $Cidr)
  $parts = $Cidr.Split('/')
  $ip = [System.Net.IPAddress]::Parse($parts[0])
  if ($ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $null }
  $bytes = $ip.GetAddressBytes()
  [Array]::Reverse($bytes)
  $start = [double][System.BitConverter]::ToUInt32($bytes, 0)
  $size = [math]::Pow(2, 32 - [int]$parts[1])
  [pscustomobject]@{ Start = $start; End = $start + $size - 1 }
}

function Get-SqlCapability {
  param([string] $Region)
  $url = 'https://management.azure.com/subscriptions/{0}/providers/Microsoft.Sql/locations/{1}/capabilities?api-version=2021-11-01' -f $script:sub, $Region
  $r = Invoke-Az rest --method get --url $url -o json
  $j = ConvertFrom-AzJson $r
  if (-not $j) { return [pscustomobject]@{ Ok = $null; Status = 'unknown'; Reason = (Get-ShortError $r.Err) } }
  $v = @($j.supportedServerVersions) | Select-Object -First 1
  $basic = @($v.supportedEditions) | Where-Object { $_.name -eq 'Basic' } | Select-Object -First 1
  $good = @('Available', 'Default')
  $ok = ($good -contains $j.status) -and ((-not $basic) -or ($good -contains $basic.status))
  $reason = ''
  if ($j.reason) { $reason = $j.reason } elseif ($basic -and $basic.reason) { $reason = $basic.reason }
  [pscustomobject]@{ Ok = $ok; Status = $j.status; Reason = (($reason -split '\. ')[0]) }
}

# ----------------------------------------------------------------------------------------------- 1. account
Write-Host ''
Write-Host 'AVM App Service lab: pre-flight check' -ForegroundColor Cyan
$mode = if ($Canary -and $ResourceGroup) { 'CANARY ON (creates and deletes two throwaway resources inside the resource group)' }
elseif ($Canary) { 'CANARY ON (creates and deletes a throwaway resource group)' }
else { 'read-only' }
Write-Host ('  region {0} | SQL region {1} | plan {2} (Linux) | {3}' -f $Location, $SqlLocation, $AppServicePlanSku, $mode)
if ($ResourceGroup) { Write-Host ('  deploying into the existing resource group: {0}' -f $ResourceGroup) }
Write-Host ''

$acct = ConvertFrom-AzJson (Invoke-Az account show -o json)
if (-not $acct) {
  Write-Result FAIL 'Azure CLI is not signed in (or az is not installed).' @('Run: az login')
  exit 1
}
$sub = if ($SubscriptionId) { $SubscriptionId } else { $acct.id }
$subInfo = ConvertFrom-AzJson (Invoke-Az account show --subscription $sub -o json)
if (-not $subInfo) {
  Write-Result FAIL "Subscription $sub is not visible to this login." @('Check the id, or run: az login --tenant <tenant id>')
  exit 1
}
Write-Host ('  Subscription : {0} ({1})' -f $subInfo.name, $sub)
Write-Host ('  Tenant       : {0}' -f $subInfo.tenantId)
Write-Host ('  Signed in as : {0}' -f $acct.user.name)
Write-Host ''

$subRest = ConvertFrom-AzJson (Invoke-Az rest --method get --url ('https://management.azure.com/subscriptions/{0}?api-version=2022-12-01' -f $sub) -o json)
$offer = 'unknown'
if ($subRest) { $offer = $subRest.subscriptionPolicies.quotaId }
if ($subRest -and $subRest.state -ne 'Enabled') {
  Write-Result FAIL ('Subscription state is {0}; it must be Enabled.' -f $subRest.state)
}
elseif ($offer -match 'FreeTrial|MSDN|AzurePass|Sponsor|Student') {
  Write-Result WARN ('Subscription offer is {0}.' -f $offer) @(
    'Free, trial, credit and Visual Studio offers often start with zero App Service quota and restricted SQL regions.',
    'https://learn.microsoft.com/troubleshoot/azure/app-service/troubleshoot-non-zone-redundant-quota-requests')
}
else {
  Write-Result PASS ('Subscription is Enabled (offer {0}).' -f $offer)
}

# ----------------------------------------------------------------------------------------------- resource group
$rgScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $ResourceGroup
$rgInfo = $null
if ($ResourceGroup) {
  $rgShow = Invoke-Az group show -n $ResourceGroup --subscription $sub -o json
  $rgInfo = ConvertFrom-AzJson $rgShow
  if (-not $rgInfo) {
    Write-Result FAIL ("Resource group '{0}' was not found, or this login cannot see it." -f $ResourceGroup) @(
      (Get-ShortError $rgShow.Err 240),
      'Ask your platform team to create it and give you Contributor and Role Based Access Control Administrator on it,',
      'or run without -ResourceGroup and let Terraform create the group (needs permission to create resource groups).')
  }
  elseif ((Get-RegionKey $rgInfo.location) -eq (Get-RegionKey $Location)) {
    Write-Result PASS ("Resource group '{0}' exists in {1}." -f $ResourceGroup, $rgInfo.location)
  }
  else {
    Write-Result WARN ("Resource group '{0}' is in {1}, not {2}." -f $ResourceGroup, $rgInfo.location, $Location) @(
      ('Terraform still deploys everything to {0} (a group may hold resources from any region), but Azure Policy can require the two to match.' -f $Location),
      'Use the group in the region you deploy to, or set location in terraform.tfvars to match the group.')
  }
  if ($rgInfo -and $rgInfo.tags) {
    $tagText = @($rgInfo.tags.PSObject.Properties | ForEach-Object { '{0}={1}' -f $_.Name, $_.Value }) -join ', '
    Write-Result INFO ('Resource group tags: {0}' -f $tagText)
  }
}

# ----------------------------------------------------------------------------------------------- 2. providers
$required = 'Microsoft.Web', 'Microsoft.Sql', 'Microsoft.KeyVault', 'Microsoft.Network', 'Microsoft.OperationalInsights',
'Microsoft.Insights', 'Microsoft.ManagedIdentity', 'Microsoft.Authorization', 'Microsoft.Resources'
$prov = ConvertFrom-AzJson (Invoke-Az provider list --subscription $sub --query '[].{n:namespace,s:registrationState}' -o json)
if (-not $prov) {
  Write-Result WARN 'Could not list resource providers.'
}
else {
  $state = @{}
  foreach ($p in @($prov)) { $state[$p.n] = $p.s }
  $missing = @($required | Where-Object { $state[$_] -ne 'Registered' })
  if ($missing.Count -eq 0) {
    Write-Result PASS ('All {0} resource providers the lab uses are registered.' -f $required.Count)
  }
  else {
    Write-Result WARN ('Not registered: {0}' -f ($missing -join ', ')) @(
      'By default the lab registers no providers (so rights on one resource group are enough); apply would fail with MissingSubscriptionRegistration.',
      'A subscription Owner or Contributor registers each one once, free: az provider register --namespace <name>',
      'Or, if you are one, set register_resource_providers = true in terraform.tfvars and let Terraform do it.')
  }
}

# ----------------------------------------------------------------------------------------------- roles
# $limitedView: with -ResourceGroup and no role at subscription scope or above, Azure only shows you what is
# assigned or deployed inside that group, so some checks below can only be partial.
$limitedView = $false
$isSp = ($acct.user.type -eq 'servicePrincipal')
if ($isSp) {
  $oid = "$($acct.user.name)"   # a service principal is addressed by its application id
  $meCode = 0
}
else {
  $meResult = Invoke-Az ad signed-in-user show --query id -o tsv
  $oid = ("$($meResult.Out)").Trim()
  $meCode = $meResult.Code
}
if ($meCode -ne 0 -or -not $oid) {
  Write-Result INFO 'Microsoft Graph is not readable for this login: role check skipped.'
}
else {
  $raArgs = @('role', 'assignment', 'list', '--assignee', $oid, '--include-inherited', '--subscription', $sub, '-o', 'json')
  if (-not $isSp) { $raArgs += '--include-groups' }
  if ($ResourceGroup) { $raArgs += @('--resource-group', $ResourceGroup) }
  $ra = ConvertFrom-AzJson (Invoke-Az @raArgs)
  if ($null -eq $ra) {
    Write-Result WARN 'Could not read your role assignments.'
  }
  else {
    $subScopeId = '/subscriptions/{0}' -f $sub
    $wide = @($ra | Where-Object {
        $_.scope -eq '/' -or $_.scope -ieq $subScopeId -or $_.scope -like '/providers/Microsoft.Management/managementGroups/*'
      })
    $atRg = @()
    if ($ResourceGroup) { $atRg = @($ra | Where-Object { $_.scope -ieq $rgScope }) }
    $effective = @(($wide + $atRg) | ForEach-Object { $_.roleDefinitionName } | Sort-Object -Unique)
    $limitedView = ([bool]$ResourceGroup) -and ($wide.Count -eq 0)
    $canCreate = @($effective | Where-Object { $_ -in 'Owner', 'Contributor' }).Count -gt 0
    $canAssign = @($effective | Where-Object { $_ -in 'Owner', 'User Access Administrator', 'Role Based Access Control Administrator' }).Count -gt 0
    $noneText = if ($ResourceGroup) { 'none on the resource group, the subscription or above' } else { 'none at subscription scope or above' }
    $roleText = if ($effective.Count) { $effective -join ', ' } else { $noneText }
    $onGroup = if ($ResourceGroup) { ' on the resource group' } else { '' }
    if ($canCreate -and $canAssign) {
      if ($limitedView) {
        Write-Result PASS ('Roles are enough to deploy into the resource group: {0} (granted on the group only, which is all the lab needs).' -f $roleText)
      }
      else {
        Write-Result PASS ('Roles are enough to deploy: {0}.' -f $roleText)
      }
    }
    elseif ($canCreate) {
      Write-Result FAIL ('Roles can create resources but not role assignments: {0}.' -f $roleText) @(
        'The lab gives the web app identity Key Vault Secrets User, which needs Role Based Access Control Administrator, User Access Administrator or Owner{0}.' -f $onGroup)
    }
    else {
      Write-Result WARN ('Roles are read-only for deployment: {0}.' -f $roleText) @(
        'Fine for this read-only check. To deploy you need Contributor plus Role Based Access Control Administrator (or Owner){0}.' -f $onGroup)
    }
    Write-Result INFO 'Only active assignments are visible. If your organization uses PIM, activate the role before deploying.'
  }
}

# ----------------------------------------------------------------------------------------------- 4. SQL
$cap = Get-SqlCapability $SqlLocation
if ($null -eq $cap.Ok) {
  Write-Result WARN ('Could not read Azure SQL capabilities for {0}: {1}' -f $SqlLocation, $cap.Reason)
}
elseif ($cap.Ok) {
  Write-Result PASS ('Azure SQL accepts new servers in {0} (status {1}).' -f $SqlLocation, $cap.Status)
}
else {
  Write-Result FAIL ('Azure SQL cannot create servers in {0} for this subscription (status {1}).' -f $SqlLocation, $cap.Status) @(
    $cap.Reason,
    'This is a subscription-level regional restriction, not a Terraform problem. It would fail on apply (ProvisioningDisabled).',
    'Fast fix: keep everything in the region and move only the SQL server (see the regions below, then sql_region in terraform.tfvars).',
    'Permanent fix: support request, Issue type "Service and subscription limits", Quota type "Region access" for Azure SQL.',
    'https://learn.microsoft.com/azure/azure-sql/capacity-errors-troubleshoot')
  $alts = @()
  foreach ($r in 'eastus2', 'centralus', 'southcentralus', 'northcentralus', 'westus3', 'westus2', 'westus') {
    if ($r -ne $SqlLocation) { $c = Get-SqlCapability $r; if ($c.Ok) { $alts += $r } }
  }
  if ($alts.Count -gt 0) {
    $first = $alts[0]
    $code = if ($shortCodes.ContainsKey($first)) { $shortCodes[$first] } else { $first }
    Write-Result INFO ('Azure SQL IS available to this subscription in: {0}' -f ($alts -join ', ')) @(
      ('terraform.tfvars:  sql_region = {{ location = "{0}", location_short = "{1}" }}' -f $first, $code))
  }
  else {
    Write-Result INFO 'No nearby US region accepts new SQL servers either. Open the region access request above.'
  }
}

# ----------------------------------------------------------------------------------------------- 5. App Service
$locs = ConvertFrom-AzJson (Invoke-Az account list-locations -o json)
$display = $null
if ($locs) { $display = (@($locs) | Where-Object { $_.name -eq $Location } | Select-Object -First 1).displayName }
if (-not $display) {
  Write-Result FAIL ("'{0}' is not a region name this subscription can use (use names like eastus, westus3)." -f $Location)
}
else {
  $offered = ConvertFrom-AzJson (Invoke-Az appservice list-locations --sku $AppServicePlanSku --linux-workers-enabled --subscription $sub -o json)
  if ($null -eq $offered) {
    Write-Result WARN ('Could not list App Service regions for {0}.' -f $AppServicePlanSku)
  }
  elseif (@($offered | Where-Object { $_.name -eq $display }).Count -gt 0) {
    Write-Result PASS ('App Service offers {0} (Linux) in {1}.' -f $AppServicePlanSku, $display)
  }
  else {
    Write-Result FAIL ('App Service does not offer {0} (Linux) in {1} to this subscription.' -f $AppServicePlanSku, $display) @(
      'Try B2, S1 or P0v3, or another region.')
  }
}
Write-Result INFO 'App Service quota and physical capacity cannot be read through an API, so this check cannot rule them out.' @(
  'Portal: Quotas > App Service (Public Preview) > this subscription and region > the plan SKU AND "Total Regional VMs" (needs the Quota Request Operator role to view).',
  'Definitive: run this script with -Canary. https://learn.microsoft.com/troubleshoot/azure/app-service/troubleshoot-non-zone-redundant-quota-requests')

# ----------------------------------------------------------------------------------------------- policy
# REST rather than "az policy assignment list": the CLI leaves out assignments inherited from management groups,
# which is where landing zones put allowed-locations, required-tag and deny policies. atScope() returns everything
# that applies to the scope (the scope itself, the subscription and the management groups above it), and it works
# with rights on a resource group only.
$polScope = if ($ResourceGroup) { $rgScope } else { '/subscriptions/{0}' -f $sub }
$polUrl = 'https://management.azure.com{0}/providers/Microsoft.Authorization/policyAssignments?api-version=2022-06-01&$filter=atScope()' -f $polScope
$polJson = ConvertFrom-AzJson (Invoke-Az rest --method get --url $polUrl -o json)
$pol = $null
if ($null -ne $polJson) {
  $pol = @(@($polJson.value) | Where-Object { $_ } | ForEach-Object {
      [pscustomobject]@{
        displayName     = $_.properties.displayName
        enforcementMode = $_.properties.enforcementMode
        parameters      = $_.properties.parameters
        scope           = $_.properties.scope
      }
    })
}
if ($null -eq $pol) {
  Write-Result WARN 'Could not read Azure Policy assignments (Reader is enough).' @(
    'Check Portal > Policy > Assignments for: allowed locations, required tags, deny public network access, deny private DNS zones, subnets must have an NSG.')
}
else {
  $enforced = @($pol | Where-Object { $_.enforcementMode -ne 'DoNotEnforce' })
  $locProblems = @(); $locChecked = $false; $requiredTags = @(); $hints = @()
  $wanted = @(($Location, $SqlLocation) | Select-Object -Unique)
  foreach ($a in $enforced) {
    $names = @()
    if ($a.parameters) { $names = @($a.parameters.PSObject.Properties.Name) }
    if ($names -contains 'listOfAllowedLocations') {
      $allowed = @(@($a.parameters.listOfAllowedLocations.value) | ForEach-Object { Get-RegionKey $_ })
      if ($allowed.Count -gt 0) {
        $locChecked = $true
        foreach ($w in $wanted) {
          if ($allowed -notcontains (Get-RegionKey $w)) {
            $locProblems += ("'{0}' is not allowed by '{1}' (allowed: {2})" -f $w, $a.displayName, ($allowed -join ', '))
          }
        }
      }
    }
    if (($names -contains 'tagName') -and ($a.displayName -notmatch 'inherit|append|add or replace')) {
      $requiredTags += "$($a.parameters.tagName.value)"
    }
    if ($a.displayName -match 'public network|public endpoint|private link|private dns|dns zone|network security group|NSG|purge|soft delete|local auth|guardrail') {
      $hints += $a
    }
  }
  Write-Result INFO ('{0} enforced policy assignment(s) apply here (including those inherited from management groups).' -f $enforced.Count)
  if ($locProblems.Count -gt 0) {
    Write-Result FAIL 'Azure Policy restricts the regions you chose.' $locProblems
  }
  elseif ($locChecked) {
    Write-Result PASS ('Allowed-locations policy permits {0}.' -f ($wanted -join ' and '))
  }
  else {
    Write-Result PASS 'No allowed-locations policy found.'
  }
  $requiredTags = @($requiredTags | Where-Object { $_ } | Sort-Object -Unique)
  if ($requiredTags.Count -gt 0) {
    Write-Result WARN ('Policy requires these tags: {0}' -f ($requiredTags -join ', ')) @(
      'Add them to the tags block in terraform.tfvars (and to -Tag when you run -Canary).')
  }
  if ($hints.Count -gt 0) {
    $lines = @($hints | Select-Object -First 12 | ForEach-Object { '{0}  [{1}]' -f $_.displayName, (($_.scope -split '/')[-1]) })
    Write-Result INFO 'Assignments that may affect this lab (names only; review the effect in Portal > Policy):' $lines
    Write-Result INFO 'The lab already disables public access on Key Vault and SQL. If policy also denies public access on App Service, set web_public_network_access_enabled = false from the start.'
    if (@($hints | Where-Object { $_.displayName -match 'private dns|dns zone' }).Count -gt 0) {
      Write-Result INFO 'If a policy denies creating private DNS zones outside the hub, set existing_private_dns_zone_ids in terraform.tfvars to your hub zones so the lab creates none.'
    }
  }
}

# ----------------------------------------------------------------------------------------------- 7. address space
$vnets = ConvertFrom-AzJson (Invoke-Az network vnet list --subscription $sub -o json)
$mine = ConvertTo-IpRange $VnetAddressSpace
if ($null -eq $vnets) {
  Write-Result WARN 'Could not list virtual networks.'
}
elseif (-not $mine) {
  Write-Result WARN ('Could not parse {0} as an IPv4 range.' -f $VnetAddressSpace)
}
else {
  $overlaps = @()
  foreach ($v in @($vnets)) {
    foreach ($prefix in @($v.addressSpace.addressPrefixes)) {
      $theirs = ConvertTo-IpRange $prefix
      if ($theirs -and ($mine.Start -le $theirs.End) -and ($theirs.Start -le $mine.End)) {
        $overlaps += ('{0} ({1}) uses {2}' -f $v.name, $v.resourceGroup, $prefix)
      }
    }
  }
  if ($overlaps.Count -eq 0) {
    if ($limitedView) {
      Write-Result INFO ('{0} does not overlap the {1} VNet(s) you can see (those in the resource group).' -f $VnetAddressSpace, @($vnets).Count) @(
        'VNets elsewhere in the subscription are hidden from you. Harmless while the lab stays unpeered;',
        'before peering it, compare with the ranges your network team uses (hub, other spokes, on-premises).')
    }
    else {
      Write-Result PASS ('{0} does not overlap any of the {1} VNet(s) in this subscription.' -f $VnetAddressSpace, @($vnets).Count)
    }
  }
  else {
    Write-Result WARN ('{0} overlaps an existing VNet.' -f $VnetAddressSpace) (@($overlaps) + @(
        'Harmless while the lab stays unpeered, but choose a free range (vnet_address_space in terraform.tfvars) so it can be peered later.',
        'Also compare with your hub and on-premises ranges, which this subscription cannot show.'))
  }
}

# ----------------------------------------------------------------------------------------------- names
if ($ResourceGroup) {
  # Existing group: Terraform creates the lab's resources in it, so look for names that are already taken there.
  if ($rgInfo) {
    $inGroup = ConvertFrom-AzJson (Invoke-Az resource list -g $ResourceGroup --subscription $sub --query '[].{n:name,t:type}' -o json)
    $core = '{0}-{1}-{2}' -f $Workload, $Environment, $LocationShort
    $fixed = @("vnet-$core-001", "id-$core-001", "asp-$core-001")
    if ($null -eq $inGroup) {
      Write-Result WARN ("Could not list what is already in '{0}'." -f $ResourceGroup)
    }
    else {
      $taken = @(@($inGroup) | Where-Object { $fixed -contains $_.n } | ForEach-Object { $_.n })
      if ($taken.Count -gt 0) {
        Write-Result WARN ('These names the lab uses already exist in the resource group: {0}' -f ($taken -join ', ')) @(
          'Terraform would fail with "already exists". Change workload or environment in terraform.tfvars.')
      }
      else {
        Write-Result PASS ("None of the lab's fixed resource names exist in '{0}' ({1} resource(s) already there)." -f $ResourceGroup, @($inGroup).Count)
      }
    }
  }
}
else {
  $rgName = 'rg-{0}-{1}-{2}-001' -f $Workload, $Environment, $LocationShort
  $exists = Invoke-Az group exists -n $rgName --subscription $sub
  if ($exists.Code -ne 0) {
    Write-Result WARN ('Could not check whether resource group {0} exists.' -f $rgName)
  }
  elseif (("$($exists.Out)").Trim() -eq 'true') {
    Write-Result WARN ('Resource group {0} already exists.' -f $rgName) @(
      'Change workload or environment in terraform.tfvars, or set resource_group_name = "{0}" to deploy into it.' -f $rgName)
  }
  else {
    Write-Result PASS ('Resource group name {0} is free.' -f $rgName)
  }
}

# ----------------------------------------------------------------------------------------------- canary
# Deletes one canary resource, but only if this script created it: the exact name it generated AND the tag it set.
function Remove-CanaryResource {
  param([string] $Group, [string] $Name, [string] $Type)
  $j = ConvertFrom-AzJson (Invoke-Az resource show -g $Group -n $Name --resource-type $Type --subscription $script:sub -o json)
  if (-not $j) { return 'absent' }
  if ($j.tags.'created-by' -ne 'preflight.ps1') { return 'not-ours' }
  $d = Invoke-Az resource delete --ids $j.id -o none
  if ($d.Code -eq 0) { return 'deleted' }
  return 'failed'
}

if ($Canary) {
  Write-Host ''
  Write-Host 'Canary: real create and delete of the two capacity-gated resources' -ForegroundColor Cyan
  $rand = -join ((97..122) + (48..57) | Get-Random -Count 5 | ForEach-Object { [char]$_ })
  $planName = 'asp-canary-{0}' -f $rand
  $sqlName = 'sql-canary-{0}' -f $rand
  $rg = if ($ResourceGroup) { $ResourceGroup } else { 'rg-tflab-canary-{0}' -f $rand }
  $created = $false   # true only for the throwaway group created in whole-subscription mode
  $tagArgs = @('purpose=terraform-lab-canary', 'created-by=preflight.ps1', ('delete-after=' + (Get-Date -Format 'yyyy-MM-dd'))) + @($Tag)
  try {
    if ($ResourceGroup) {
      if (-not $rgInfo) {
        Write-Result FAIL ("Canary: resource group '{0}' was not found, so there is nowhere to create the two resources." -f $ResourceGroup)
        throw 'canary-stop'
      }
    }
    else {
      $createArgs = @('group', 'create', '-n', $rg, '-l', $Location, '--subscription', $sub, '-o', 'none', '--tags') + $tagArgs
      $r = Invoke-Az @createArgs
      if ($r.Code -ne 0) {
        Write-Result FAIL ('Canary: could not create resource group in {0}: {1}' -f $Location, (Get-ShortError $r.Err)) @(
          'If Azure Policy requires tags, pass them with -Tag (the policy check above lists the names).',
          'With rights on one resource group only, run with -ResourceGroup <name> instead.')
        throw 'canary-stop'
      }
      $created = $true
    }

    $planArgs = @('appservice', 'plan', 'create', '-g', $rg, '-n', $planName, '-l', $Location, '--sku', $AppServicePlanSku, '--is-linux', '--subscription', $sub, '-o', 'none', '--tags') + $tagArgs
    $p = Invoke-Az @planArgs
    if ($p.Code -eq 0) {
      Write-Result PASS ('Canary: {0} Linux App Service plan was created in {1}. Quota and capacity are available right now.' -f $AppServicePlanSku, $Location)
    }
    else {
      $msg = Get-ShortError $p.Err
      $hint = @('https://learn.microsoft.com/troubleshoot/azure/app-service/troubleshoot-non-zone-redundant-quota-requests')
      if ($msg -match 'quota|SubscriptionIsOverQuotaForSku|Current Limit') {
        $hint = @('No quota: Portal > Quotas > App Service (Public Preview), request the plan SKU in this region (the new limit is the total you want).',
          'Or use another SKU (B2, S1, P0v3) or another region for the whole lab.') + $hint
      }
      elseif ($msg -match 'No available instances|Not enough available reserved instance') {
        $hint = @('Physical capacity, not quota: retry later, try B2, S1 or P0v3, or use another region.') + $hint
      }
      Write-Result FAIL ('Canary: App Service plan {0} was refused in {1}.' -f $AppServicePlanSku, $Location) (@($msg) + $hint)
    }

    $login = $SqlAdminLogin; $adminOid = $SqlAdminObjectId
    if (-not $login -or -not $adminOid) {
      $upn = Invoke-Az ad signed-in-user show --query userPrincipalName -o tsv
      $login = ("$($upn.Out)").Trim(); $adminOid = $oid
    }
    if (-not $login -or -not $adminOid) {
      Write-Result WARN 'Canary: SQL server skipped (no Entra user to set as admin). Pass -SqlAdminLogin and -SqlAdminObjectId.'
    }
    else {
      $sqlArgs = @('sql', 'server', 'create', '-g', $rg, '-n', $sqlName, '-l', $SqlLocation, '--enable-ad-only-auth',
        '--external-admin-principal-type', 'User', '--external-admin-name', $login, '--external-admin-sid', $adminOid,
        '--enable-public-network', 'false', '--subscription', $sub, '-o', 'none', '--tags') + $tagArgs
      $s = Invoke-Az @sqlArgs
      if ($s.Code -eq 0) {
        Write-Result PASS ('Canary: SQL server (Entra-only, no public access) was created in {0}.' -f $SqlLocation)
      }
      else {
        $msg = Get-ShortError $s.Err
        $hint = @()
        if ($msg -match 'RegionDoesNotAllowProvisioning|restricted|not accepting|does not have access to create a server') {
          $hint = @('Regional restriction: use sql_region to move only the SQL server, or request region access (support request: Service and subscription limits).')
        }
        Write-Result FAIL ('Canary: SQL server was refused in {0}.' -f $SqlLocation) (@($msg) + $hint)
      }
    }
  }
  catch {
    if ($_.Exception.Message -ne 'canary-stop') { Write-Result FAIL ('Canary stopped: {0}' -f $_.Exception.Message) }
  }
  finally {
    if ($ResourceGroup) {
      # Existing group: never touch the group, remove only the two resources this run created.
      $removed = @(); $stuck = @()
      foreach ($item in @(@{ n = $sqlName; t = 'Microsoft.Sql/servers' }, @{ n = $planName; t = 'Microsoft.Web/serverFarms' })) {
        $state = Remove-CanaryResource -Group $rg -Name $item.n -Type $item.t
        if ($state -eq 'deleted') { $removed += $item.n }
        elseif ($state -in 'failed', 'not-ours') { $stuck += $item.n }
      }
      if ($removed.Count -gt 0) {
        Write-Result INFO ("Canary resources removed from '{0}': {1}. The resource group itself was not touched." -f $rg, ($removed -join ', '))
      }
      if ($stuck.Count -gt 0) {
        Write-Result WARN ("Could not remove: {0}. Delete them yourself in '{1}' (az resource delete)." -f ($stuck -join ', '), $rg)
      }
    }
    elseif ($created) {
      # Delete only the group this run created: right name pattern AND the tag this script set.
      $g = ConvertFrom-AzJson (Invoke-Az group show -n $rg --subscription $sub -o json)
      if ($g -and ($rg -like 'rg-tflab-canary-*') -and ($g.tags.'created-by' -eq 'preflight.ps1')) {
        Write-Host ('Deleting canary resource group {0} (a minute or two)...' -f $rg) -ForegroundColor DarkGray
        $d = Invoke-Az group delete -n $rg --yes --subscription $sub -o none
        if ($d.Code -eq 0) { Write-Result INFO ('Canary resource group {0} deleted. Nothing is left running.' -f $rg) }
        else { Write-Result WARN ('Could not delete {0}. Remove it yourself: az group delete -n {0} --yes' -f $rg) }
      }
      else {
        Write-Result WARN ('Left {0} alone (could not confirm this script created it). Check it in the portal.' -f $rg)
      }
    }
  }
}

# ----------------------------------------------------------------------------------------------- summary
Write-Host ''
$c = $script:counts
$ready = ($c.FAIL -eq 0)
$verdict = if ($ready) { 'READY' } else { 'NOT READY' }
$color = if ($ready) { 'Green' } else { 'Red' }
Write-Host ('Result: {0}  ({1} passed, {2} warning(s), {3} blocking)' -f $verdict, $c.PASS, $c.WARN, $c.FAIL) -ForegroundColor $color
if ($ResourceGroup -and $rgInfo) {
  Write-Host ('In terraform.tfvars:  resource_group_name = "{0}"' -f $ResourceGroup)
}
if ($limitedView) {
  Write-Host 'You only have rights on the resource group, so the VNet overlap check only saw the VNets in that group.'
}
if ($ready -and -not $Canary) {
  $need = if ($ResourceGroup) { 'needs Contributor on the resource group' } else { 'needs Contributor' }
  Write-Host ('Next: run with -Canary for a real create and delete test of App Service and SQL (about five minutes, {0}).' -f $need)
}
exit $(if ($ready) { 0 } else { 1 })
