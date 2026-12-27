# Runs after the shipped header and rule choice, with `$cases` naming the fixtures and the shipped
# scripts. It parses those scripts without running them and changes nothing.
$file = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($cases))
$input_ = Get-Content -Raw -Encoding UTF8 -LiteralPath $file | ConvertFrom-Json
$syntax = @(foreach ($script in $input_.scripts) {
  $tokens = $null
  $errors = $null
  $null = [Management.Automation.Language.Parser]::ParseInput($script, [ref]$tokens, [ref]$errors)
  foreach ($problem in @($errors)) { "line $($problem.Extent.StartLineNumber): $($problem.Message)" }
})
$plans = @(foreach ($item in $input_.cases) {
  $plan = Get-Plan $item.facts
  @{
    case = $item.case
    abort = $plan.abort
    disable = @($plan.disable)
    rules = @($plan.rules)
  }
})
Write-Report @{ path = $path; title = $title; syntax = $syntax; plans = $plans }
