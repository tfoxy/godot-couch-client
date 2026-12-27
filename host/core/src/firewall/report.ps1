# ASCII on the way out, whatever the console's code page is.
function Write-Report($value) {
  $json = ConvertTo-Json -InputObject $value -Depth 6 -Compress
  [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
}
