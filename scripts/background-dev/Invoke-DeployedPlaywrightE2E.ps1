param(
  [string]$Scenarios = ''
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location -LiteralPath $projectRoot

$statusText = (& npx.cmd --yes '@railway/cli' status --json | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($statusText)) {
  throw 'Unable to read the linked Railway environment.'
}

$status = $statusText | ConvertFrom-Json
if ($status.name -ne 'extraordinary-nature') {
  throw "Refusing browser E2E for unexpected Railway project '$($status.name)'."
}

$environment = @($status.environments.edges | ForEach-Object { $_.node }) | Where-Object { $_.name -eq 'production' } | Select-Object -First 1
if (-not $environment) { throw 'The linked Railway production test environment was not found.' }

$services = @($environment.serviceInstances.edges | ForEach-Object { $_.node })
$frontend = $services | Where-Object { $_.serviceName -eq 'sector-nine' } | Select-Object -First 1
$backend = $services | Where-Object { $_.serviceName -eq 'sector-nine-api' } | Select-Object -First 1
if (-not $frontend -or -not $backend) { throw 'The expected Sector Nine frontend/backend Railway services were not found.' }

$frontendDomain = @($frontend.domains.serviceDomains)[0].domain
$backendDomain = @($backend.domains.serviceDomains)[0].domain
if (-not $frontendDomain -or -not $backendDomain) { throw 'The deployed Railway service domains are unavailable.' }

$frontendDeployment = $frontend.latestDeployment
$backendDeployment = $backend.latestDeployment
if ($frontendDeployment.status -ne 'SUCCESS' -or $backendDeployment.status -ne 'SUCCESS') {
  throw 'The linked Railway frontend/backend deployment is not healthy enough for browser E2E.'
}

$frontendCommit = [string]$frontendDeployment.meta.commitHash
$backendCommit = [string]$backendDeployment.meta.commitHash
if ([string]::IsNullOrWhiteSpace($frontendCommit) -or $frontendCommit -ne $backendCommit) {
  throw 'The deployed frontend and backend revisions do not match.'
}

$env:PLAYWRIGHT_BASE_URL = "https://$frontendDomain"
$env:SECTOR_NINE_BACKEND_URL = "https://$backendDomain"
$env:SECTOR_NINE_DEPLOYED_COMMIT = $frontendCommit
if ([string]::IsNullOrWhiteSpace($Scenarios)) {
  Remove-Item Env:E2E_SCENARIOS -ErrorAction SilentlyContinue
} else {
  $env:E2E_SCENARIOS = $Scenarios
}

$runStartedAt = [DateTime]::UtcNow
& npm.cmd run test:browser:e2e
$testExitCode = [int]$LASTEXITCODE
$summaryPath = Join-Path $projectRoot 'test-results\e2e-summary.json'

# The summary is the authoritative per-scenario result. Treat a missing/stale
# summary or any failed scenario as a failed controlled job even if an
# intermediate Windows command unexpectedly reports exit code zero.
if (-not (Test-Path -LiteralPath $summaryPath)) {
  if ($testExitCode -eq 0) { $testExitCode = 2 }
} else {
  $summaryFile = Get-Item -LiteralPath $summaryPath
  if ($summaryFile.LastWriteTimeUtc -lt $runStartedAt.AddSeconds(-2)) {
    if ($testExitCode -eq 0) { $testExitCode = 2 }
  } else {
    $summary = Get-Content -LiteralPath $summaryPath -Raw | ConvertFrom-Json
    if (-not [string]::IsNullOrWhiteSpace($Scenarios)) {
      $expectedScenarioCount = @($Scenarios.Split('|', [System.StringSplitOptions]::RemoveEmptyEntries)).Count
      if ([int]$summary.totals.executed -ne $expectedScenarioCount -and $testExitCode -eq 0) { $testExitCode = 2 }
    }
    if ([int]$summary.totals.failed -gt 0 -and $testExitCode -eq 0) { $testExitCode = 1 }
  }
}

exit $testExitCode
