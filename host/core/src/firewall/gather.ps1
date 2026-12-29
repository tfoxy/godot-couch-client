function Expand-Program($text) { [Environment]::ExpandEnvironmentVariables([string]$text) }
function Test-Unset($value) {
  $set = @($value | Where-Object { $_ })
  ($set.Count -eq 0) -or ($set -contains 'Any')
}
function Get-Rule($rule, $application) {
  $ports = $rule | Get-NetFirewallPortFilter
  $address = $rule | Get-NetFirewallAddressFilter
  $security = $rule | Get-NetFirewallSecurityFilter
  $limits = @(
    if (-not (Test-Unset ($rule | Get-NetFirewallInterfaceFilter).InterfaceAlias)) { 'interface' }
    if (-not (Test-Unset ($rule | Get-NetFirewallInterfaceTypeFilter).InterfaceType)) { 'interface_type' }
    if (-not (Test-Unset ($rule | Get-NetFirewallServiceFilter).Service)) { 'service' }
    if (-not (Test-Unset $application.Package)) { 'package' }
    if (-not (Test-Unset $security.LocalUser)) { 'local_user' }
    if (-not (Test-Unset $security.RemoteUser)) { 'remote_user' }
    if (-not (Test-Unset $security.RemoteMachine)) { 'remote_machine' }
    if ([string]$security.Authentication -ne 'NotRequired') { 'authentication' }
    if ([string]$security.Encryption -ne 'NotRequired') { 'encryption' }
    if (-not (Test-Unset $address.LocalAddress)) { 'local_address' }
    if (-not (Test-Unset $ports.RemotePort)) { 'remote_port' }
    if ($rule.Owner) { 'owner' }
  )
  @{
    name = [string]$rule.Name
    # Query only: displayName = [string]$rule.DisplayName -replace '(?s)^(.{256}).*', '$1'
    program = Expand-Program $application.Program
    direction = [string]$rule.Direction
    enabled = [string]$rule.Enabled
    action = [string]$rule.Action
    profiles = [string]$rule.Profile
    source = [string]$rule.PolicyStoreSourceType
    protocol = [string]$ports.Protocol
    localPorts = @($ports.LocalPort | ForEach-Object { [string]$_ })
    remoteAddresses = @($address.RemoteAddress | ForEach-Object { [string]$_ })
    limits = $limits
  }
}
# The effective policy: the rules of this PC and those of group policy.
function Get-Facts {
  $settings = @(Get-NetFirewallProfile -PolicyStore ActiveStore | ForEach-Object {
    @{
      name = [string]$_.Name
      enabled = [string]$_.Enabled
      allowInbound = [string]$_.AllowInboundRules
      allowLocalRules = [string]$_.AllowLocalFirewallRules
    }
  })
  $networks = @(Get-NetConnectionProfile | Where-Object { $_.InterfaceIndex -eq $index } | ForEach-Object { [string]$_.NetworkCategory })
  $applications = @(Get-NetFirewallApplicationFilter -PolicyStore ActiveStore -All)
  $rules = @(foreach ($application in $applications) {
    if (Test-Same (Expand-Program $application.Program) $path) {
      foreach ($rule in @($application | Get-NetFirewallRule)) { Get-Rule $rule $application }
    }
  })
  @{ filters = $applications.Count; profiles = $settings; networks = $networks; rules = $rules }
}
