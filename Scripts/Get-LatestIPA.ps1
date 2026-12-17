# Optional: download the successful IPA for the exact local commit. Does not sign/install it.
$ErrorActionPreference = 'Stop'
$repo = 'dgkh0534/LaneView_iOS'
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Start-Process "https://github.com/$repo/actions"
    Write-Host 'GitHub CLI is optional. Download the artifact for your current commit in the browser.'
    return
}
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
    $head = (git rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read local Git commit.' }
    $ver = '5.2.1'
    if (Test-Path 'project.yml') {
        $match = Select-String -Path 'project.yml' -Pattern "MARKETING_VERSION:\s*'([^']+)'" | Select-Object -First 1
        if ($match) { $ver = $match.Matches[0].Groups[1].Value }
    }
    $raw = gh run list --repo $repo --workflow build.yml --branch main --limit 20 --json databaseId,headSha,status,conclusion,displayTitle
    if ($LASTEXITCODE -ne 0) { throw 'GitHub CLI authentication/access failed. Run gh auth login or use the browser.' }
    $runs = @($raw | ConvertFrom-Json)
    $run = $runs | Where-Object { $_.headSha -eq $head -and $_.conclusion -eq 'success' } | Select-Object -First 1
    if (-not $run) { throw 'No successful workflow for this exact local commit yet. Check Actions.' }
    $dest = Join-Path "$env:USERPROFILE\Downloads\LaneView_Releases" ("$ver-" + $head.Substring(0,12))
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    gh run download $run.databaseId --repo $repo --name LaneView-iOS-unsigned --dir $dest
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $dest 'LaneView_unsigned.ipa'))) { throw 'IPA not downloaded.' }
    Write-Host "IPA: $dest\LaneView_unsigned.ipa"
    Start-Process explorer.exe $dest
} finally { Pop-Location }
