$ErrorActionPreference = 'Stop'
$env:PSModulePath = $PSHOME + '\Modules'
# PowerShell runs a program in PATH named like a cmdlet rather than loading the cmdlet's module.
$env:PATH = $PSHOME
$ProgressPreference = 'SilentlyContinue'
$path = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('@PATH@'))
$port = @PORT@
$index = @INDEX@
$title = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('@TITLE@'))
function Test-Same($one, $other) { [string]::Equals($one, $other, [StringComparison]::OrdinalIgnoreCase) }
