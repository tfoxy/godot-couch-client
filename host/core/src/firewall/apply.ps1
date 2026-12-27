# The rules of this PC, which are the ones that can be changed. They are looked up here by name,
# because the cmdlets read `[`, `*` and `?` in a name as a pattern.
$changeable = @{}
foreach ($rule in @(Get-NetFirewallRule -PolicyStore PersistentStore)) { $changeable[$rule.Name] = $rule }
$facts = Get-Facts
$facts.own = @(foreach ($ownName in @(Get-OwnNames)) {
  if ($changeable.ContainsKey($ownName)) {
    $application = $changeable[$ownName] | Get-NetFirewallApplicationFilter
    $rule = $changeable[$ownName]
    @{ name = $ownName; program = Expand-Program $application.Program; action = [string]$rule.Action; profiles = [string]$rule.Profile }
  }
})
$plan = Get-Plan $facts
if ($plan.abort) { exit 3 }
foreach ($new in $plan.rules) {
  if ($changeable.ContainsKey($new.name)) { $changeable[$new.name] | Remove-NetFirewallRule }
  $null = New-NetFirewallRule -PolicyStore PersistentStore -Name $new.name -DisplayName $new.displayName `
    -Direction Inbound -Action Allow -Enabled True -Program $path -Protocol $new.protocol `
    -RemoteAddress LocalSubnet -Profile $new.profiles
}
# Only now: a Block wins over every Allow, so the pair opens nothing while it stands, and a change
# that is cut short leaves the game blocked, not without its rules.
foreach ($blocking in $plan.disable) {
  if ($changeable.ContainsKey($blocking)) { $changeable[$blocking] | Disable-NetFirewallRule }
}
