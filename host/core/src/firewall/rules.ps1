function Get-OwnId {
  $sha = [Security.Cryptography.SHA256]::Create()
  $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($path.ToLowerInvariant()))
  -join ($hash[0..7] | ForEach-Object { $_.ToString('x2') })
}
function Get-OwnNames {
  $id = Get-OwnId
  'CouchHost-Inbound-TCP-' + $id
  'CouchHost-Inbound-UDP-' + $id
}
function Get-Profiles($text) {
  if ($text -eq 'Any') { 'Domain'; 'Private'; 'Public' }
  else { $text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
}
function Test-Port($entries) {
  foreach ($entry in @($entries)) {
    if ($entry -eq 'Any') { return $true }
    if ($entry -match '^([0-9]{1,5})(-([0-9]{1,5}))?$') {
      $low = [int]$Matches[1]
      $high = $low
      if ($Matches[3]) { $high = [int]$Matches[3] }
      if (($port -ge $low) -and ($port -le $high)) { return $true }
    }
  }
  $false
}
# The protocols that carry the game's traffic.
$wide = @('TCP', 'UDP', 'Any', '6', '17')
# In force for this program, and covering the game's traffic.
function Test-Counts($rule) {
  ($rule.direction -eq 'Inbound') -and ($rule.enabled -eq 'True') -and
  (Test-Same $rule.program $path) -and
  ($wide -contains $rule.protocol) -and
  (Test-Port $rule.localPorts) -and
  (@($rule.remoteAddresses | Where-Object { @('Any', 'LocalSubnet', 'LocalSubnet4') -contains $_ }).Count -gt 0) -and
  (@($rule.limits | Where-Object { $_ }).Count -eq 0)
}
# As the reading does, nothing is guessed at: a fact that is missing or unheard of changes nothing.
function Test-Readable($facts) {
  $flags = @('True', 'False')
  $bad = @($facts.profiles | Where-Object {
    ($flags -notcontains $_.enabled) -or
    (@($_.allowInbound, $_.allowLocalRules | Where-Object { ($flags + 'NotConfigured') -contains $_ }).Count -ne 2)
  })
  $bad += @($facts.networks | Where-Object { -not $_ })
  $bad += @($facts.rules | Where-Object {
    -not ($_.name -and $_.program -and $_.source -and $_.protocol -and $_.profiles) -or
    (@('Inbound', 'Outbound') -notcontains $_.direction) -or ($flags -notcontains $_.enabled) -or
    (@('Allow', 'Block') -notcontains $_.action) -or
    (@(Get-Profiles $_.profiles | Where-Object { @('Domain', 'Private', 'Public') -notcontains $_ }).Count -gt 0) -or
    (($wide -contains $_.protocol) -and ((@($_.localPorts).Count -eq 0) -or (@($_.remoteAddresses).Count -eq 0) -or
      (@(@($_.localPorts) + @($_.remoteAddresses) | Where-Object { -not $_ }).Count -gt 0)))
  })
  $facts.filters -and ($bad.Count -eq 0)
}
# What to change: the Block rules to switch off and the two rules to make. `abort` changes nothing.
function Get-Plan($facts) {
  $abort = @{ abort = $true; disable = @(); rules = @() }
  if (-not (Test-Readable $facts)) { return $abort }
  $names = @(Get-OwnNames)
  $own = @($facts.own | Where-Object { $_ -and ($names -contains $_.name) })
  # A rule of our name is ours to replace only when it is for this program and lets it in: a Block
  # is never removed, and one under our name is somebody's own choice.
  if (@($own | Where-Object { -not (Test-Same $_.program $path) -or ($_.action -ne 'Allow') }).Count -gt 0) {
    return $abort
  }
  $active = @($facts.networks | Where-Object { $_ } | ForEach-Object {
    if ($_ -eq 'DomainAuthenticated') { 'Domain' } else { $_ }
  })
  if ($active.Count -eq 0) { return $abort }
  $on = @()
  foreach ($category in $active) {
    $setting = @($facts.profiles | Where-Object { $_.name -eq $category })
    if ($setting.Count -ne 1) { return $abort }
    if ($setting[0].enabled -eq 'True') { $on += $category }
  }
  if ($on.Count -eq 0) { return @{ abort = $false; disable = @(); rules = @() } }
  $disable = @($facts.rules | Where-Object {
    $_ -and ($_.action -eq 'Block') -and ($_.source -eq 'Local') -and ($names -notcontains $_.name) -and
    (Test-Counts $_) -and (@(Get-Profiles $_.profiles | Where-Object { $on -contains $_ }).Count -gt 0)
  } | ForEach-Object { $_.name })
  $covered = @($on) + @($own | ForEach-Object { Get-Profiles $_.profiles })
  $wanted = @('Domain', 'Private', 'Public' | Where-Object { $covered -contains $_ })
  $id = Get-OwnId
  $rules = @(foreach ($protocol in 'TCP', 'UDP') {
    @{
      name = 'CouchHost-Inbound-' + $protocol + '-' + $id
      displayName = $title + ' co-op (' + $protocol + ')'
      protocol = $protocol
      profiles = $wanted
    }
  })
  @{ abort = $false; disable = $disable; rules = $rules }
}
