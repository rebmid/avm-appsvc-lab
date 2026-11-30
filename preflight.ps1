<#
.SYNOPSIS
  Pre-flight check for the AVM App Service lab: will this subscription and region accept it?

.DESCRIPTION
  READ-ONLY by default. It creates, changes and deletes nothing unless you pass -Canary.

  Checks
    1  Azure CLI is signed in, the subscription is enabled, and which offer it is
       (free, trial and credit offers often start with zero App Service quota)
    2  The resource providers the lab uses are registered
    3  Your role assignments are enough (create resources AND create role assignments)
    4  Azure SQL accepts new servers in the SQL region, and which other regions do if it does not
    5  App Service offers the plan SKU (Linux) in the region
    6  Azure Policy assignments that usually block this lab: allowed locations, required tags, public access
    7  The lab VNet range does not overlap VNets that already exist in the subscription
    8  The lab resource group name is free

  What no read-only check can tell you is App Service quota and physical capacity. The Azure Quota API does
  not cover App Service, and quota is not capacity (a limit of 10 does not mean a VM is free right now).
  -Canary answers it for real: it creates ONE throwaway resource group with one App Service plan and one
  empty, private SQL server in the regions you chose, reports the exact result, then deletes the resource group
  (only the one it created, verified by name and tag). About five minutes; the plan costs a fraction of a cent.

.PARAMETER SubscriptionId
  Defaults to the subscription az is currently using. The script never runs "az account set".

.PARAMETER Location
  Region for everything except (optionally) the SQL server. Default eastus.

.PARAMETER SqlLocation
  Region for the SQL server. Defaults to -Location. Use it to test the sql_region fallback.

.PARAMETER Tag
  Tags to put on the canary resource group, for example -Tag 'CostCenter=1234','Owner=you@contoso.com'.
  Use it when Azure Policy requires tags (this script lists the required tag names).

.EXAMPLE
  ./preflight.ps1
  Read-only check for East US with the lab defaults.

.EXAMPLE
  ./preflight.ps1 -Location eastus -SqlLocation centralus
  Check the plan "everything in East US, SQL in Central US".

.EXAMPLE
  ./preflight.ps1 -Canary -Tag 'CostCenter=1234'
  Also create and delete the throwaway resource group (needs Contributor).
#>
[CmdletBinding()]
param(
  [string] $SubscriptionId,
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
  try { return ($Result.Out | ConvertFrom-Json) } catch { return $null }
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
$mode = if ($Canary) { 'CANARY ON (creates and deletes a throwaway resource group)' } else { 'read-only' }
Write-Host ('  region {0} | SQL region {1} | plan {2} (Linux) | {3}' -f $Location, $SqlLocation, $AppServicePlanSku, $mode)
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
      'The Terraform provider registers its core set itself; the AVM modules (azapi) do not.',
      'A subscription Owner or Contributor can run: az provider register --namespace <name>')
  }
}

# ----------------------------------------------------------------------------------------------- 3. roles
$meResult = Invoke-Az ad signed-in-user show --query id -o tsv
$oid = ("$($meResult.Out)").Trim()
if ($meResult.Code -ne 0 -or -not $oid) {
  Write-Result INFO 'Signed in as a service principal or Graph is not readable: role check skipped.'
}
else {
  $ra = ConvertFrom-AzJson (Invoke-Az role assignment list --assignee $oid --include-inherited --include-groups --subscription $sub -o json)
  if ($null -eq $ra) {
    Write-Result WARN 'Could not read your role assignments.'
  }
  else {
    $effective = @($ra | Where-Object {
        $_.scope -eq '/' -or $_.scope -eq ('/subscriptions/{0}' -f $sub) -or $_.scope -like '/providers/Microsoft.Management/managementGroups/*'
      } | ForEach-Object { $_.roleDefinitionName } | Sort-Object -Unique)
    $canCreate = @($effective | Where-Object { $_ -in 'Owner', 'Contributor' }).Count -gt 0
    $canAssign = @($effective | Where-Object { $_ -in 'Owner', 'User Access Administrator', 'Role Based Access Control Administrator' }).Count -gt 0
    $roleText = if ($effective.Count) { $effective -join ', ' } else { 'none at subscription scope or above' }
    if ($canCreate -and $canAssign) {
      Write-Result PASS ('Roles are enough to deploy: {0}.' -f $roleText)
    }
    elseif ($canCreate) {
      Write-Result FAIL ('Roles can create resources but not role assignments: {0}.' -f $roleText) @(
        'The lab gives the web app identity Key Vault Secrets User, which needs Role Based Access Control Administrator, User Access Administrator or Owner.')
    }
    else {
      Write-Result WARN ('Roles are read-only for deployment: {0}.' -f $roleText) @(
        'Fine for this read-only check. To deploy you need Contributor plus Role Based Access Control Administrator (or Owner).')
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

# ----------------------------------------------------------------------------------------------- 6. policy
$pol = ConvertFrom-AzJson (Invoke-Az policy assignment list --scope ('/subscriptions/{0}' -f $sub) --disable-scope-strict-match -o json)
if ($null -eq $pol) {
  Write-Result WARN 'Could not read Azure Policy assignments (Reader is enough).' @(
    'Check Portal > Policy > Assignments for: allowed locations, required tags, deny public network access, subnets must have an NSG.')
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
    if ($a.displayName -match 'public network|public endpoint|private link|network security group|NSG|purge|soft delete|local auth|guardrail') {
      $hints += $a
    }
  }
  Write-Result INFO ('{0} enforced policy assignment(s) apply to this subscription (including management groups).' -f $enforced.Count)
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
    Write-Result PASS ('{0} does not overlap any of the {1} VNet(s) in this subscription.' -f $VnetAddressSpace, @($vnets).Count)
  }
  else {
    Write-Result WARN ('{0} overlaps an existing VNet.' -f $VnetAddressSpace) (@($overlaps) + @(
        'Harmless while the lab stays unpeered, but choose a free range (vnet_address_space in terraform.tfvars) so it can be peered later.',
        'Also compare with your hub and on-premises ranges, which this subscription cannot show.'))
  }
}

# ----------------------------------------------------------------------------------------------- 8. names
$rgName = 'rg-{0}-{1}-{2}-001' -f $Workload, $Environment, $LocationShort
$exists = Invoke-Az group exists -n $rgName --subscription $sub
if ($exists.Code -ne 0) {
  Write-Result WARN ('Could not check whether resource group {0} exists.' -f $rgName)
}
elseif (("$($exists.Out)").Trim() -eq 'true') {
  Write-Result WARN ('Resource group {0} already exists.' -f $rgName) @(
    'Change workload or environment in terraform.tfvars, otherwise Terraform will fail to create it.')
}
else {
  Write-Result PASS ('Resource group name {0} is free.' -f $rgName)
}

# ----------------------------------------------------------------------------------------------- canary
if ($Canary) {
  Write-Host ''
  Write-Host 'Canary: real create and delete of the two capacity-gated resources' -ForegroundColor Cyan
  $rand = -join ((97..122) + (48..57) | Get-Random -Count 5 | ForEach-Object { [char]$_ })
  $rg = 'rg-tflab-canary-{0}' -f $rand
  $created = $false
  try {
    $tagArgs = @('purpose=terraform-lab-canary', 'created-by=preflight.ps1', ('delete-after=' + (Get-Date -Format 'yyyy-MM-dd'))) + @($Tag)
    $createArgs = @('group', 'create', '-n', $rg, '-l', $Location, '--subscription', $sub, '-o', 'none', '--tags') + $tagArgs
    $r = Invoke-Az @createArgs
    if ($r.Code -ne 0) {
      Write-Result FAIL ('Canary: could not create resource group in {0}: {1}' -f $Location, (Get-ShortError $r.Err)) @(
        'If Azure Policy requires tags, pass them with -Tag (the policy check above lists the names).')
      throw 'canary-stop'
    }
    $created = $true

    $p = Invoke-Az appservice plan create -g $rg -n ('asp-canary-{0}' -f $rand) -l $Location --sku $AppServicePlanSku --is-linux --subscription $sub -o none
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
      $s = Invoke-Az sql server create -g $rg -n ('sql-canary-{0}' -f $rand) -l $SqlLocation --enable-ad-only-auth `
        --external-admin-principal-type User --external-admin-name $login --external-admin-sid $adminOid `
        --enable-public-network false --subscription $sub -o none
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
    if ($created) {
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
if ($ready -and -not $Canary) {
  Write-Host 'Next: run with -Canary for a real create and delete test of App Service and SQL (about five minutes, needs Contributor).'
}
exit $(if ($ready) { 0 } else { 1 })
