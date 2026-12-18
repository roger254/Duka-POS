# Runs the GitHub checks for a pull request and puts the repo back to private.
#
# Why this exists: this repo is private, but GitHub Actions minutes for a private repo
# ran out on 2026-12-17. The workaround is to make the repo public only while the
# checks run, then private again. A workflow cannot do the "private again" step
# itself: changing visibility needs Administration: write, which GITHUB_TOKEN is
# never granted. So it has to happen here, on this machine, with the user's gh token.
#
# Usage:
#   .\tools\ci-with-visibility.ps1 -Pr 88
#   .\tools\ci-with-visibility.ps1 -Pr 88 -Merge
#
# The repo is made private again in a `finally` block: if the checks fail, the merge
# fails, or you press Ctrl+C, it still goes back to private.

param(
    [Parameter(Mandatory = $true)]
    [int]$Pr,

    # Merge with a merge commit once every check passes. Without it, this only
    # waits and reports.
    [switch]$Merge,

    # Keep the repo public afterwards. Only for debugging this script.
    [switch]$StayPublic
)

$ErrorActionPreference = 'Stop'
$gh = 'C:\Program Files\GitHub CLI\gh.exe'
$repo = 'roger254/Duka-POS'

function Get-Visibility {
    & $gh repo view $repo --json visibility --jq .visibility
}

# gh requires --accept-visibility-change-consequences for BOTH directions, not just
# public. Leaving it off is the easy mistake: it fails with exit code 1 and prints
# the help text.
function Set-Visibility([string]$level) {
    & $gh repo edit $repo --visibility $level --accept-visibility-change-consequences | Out-Null
}

$wasPublic = ((Get-Visibility) -eq 'PUBLIC')
Write-Host "Repo visibility before: $(Get-Visibility)"

try {
    if (-not $wasPublic) {
        Set-Visibility 'public'
        Write-Host 'Repo is now public; waiting for checks.'
    }

    # Actions takes a moment to notice the visibility change before the runs appear.
    Start-Sleep 45

    do {
        Start-Sleep 30
        $checks = & $gh pr checks $Pr --json bucket 2>$null | ConvertFrom-Json
    } while (-not $checks -or ($checks | Where-Object { $_.bucket -eq 'pending' }))

    $checks | ForEach-Object { Write-Host $_.bucket }

    $failed = $checks | Where-Object { $_.bucket -ne 'pass' }
    if ($failed) {
        Write-Host 'Not every check passed; not merging.'
        exit 1
    }

    if ($Merge) {
        # GraphQL sometimes errors under load, so retry and confirm from the PR state.
        foreach ($attempt in 1..3) {
            & $gh pr merge $Pr --merge 2>&1 | Out-Null
            $state = & $gh pr view $Pr --json state --jq .state 2>$null
            if ($state -eq 'MERGED') {
                Write-Host "PR #$Pr merged."
                break
            }
            Start-Sleep 20
        }
        if ($state -ne 'MERGED') {
            Write-Host "PR #$Pr did not merge (state: $state)."
            exit 1
        }
    }
}
finally {
    if ($StayPublic) {
        Write-Host 'Leaving the repo public (-StayPublic).'
    }
    elseif ($wasPublic) {
        Write-Host 'Repo was already public before this run; leaving it as it was.'
    }
    else {
        Set-Visibility 'private'
        Write-Host "Repo visibility after: $(Get-Visibility)"
    }
}
