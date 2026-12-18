# Runs the GitHub checks for a pull request and puts the repo back to private.
#
# Why this exists: this repo is private, but GitHub Actions minutes for a private repo
# ran out on 2026-12-17. The workaround is to make the repo public only while the
# checks run, then private again. A workflow cannot do the "private again" step
# itself: changing visibility needs Administration: write, which GITHUB_TOKEN is
# never granted. So it has to happen here, on this machine, with the user's gh token.
#
# Usage:
#   .\tools\ci-with-visibility.ps1 -Pr 89
#   .\tools\ci-with-visibility.ps1 -Pr 89 -Merge
#
# The repo is made private again in a `finally` block: if the checks fail, the merge
# fails, or you press Ctrl+C, it still goes back to private.
#
# Why the re-run: making the repo public does not start anything. A check that failed
# while the repo was private (GitHub refused to start the job because the minutes had
# run out) stays failed, so the script would read that stale result back and refuse
# to merge. So a failing check triggers `gh run rerun --failed` once, before the poll
# loop gives up.

param(
    [Parameter(Mandatory = $true)]
    [int]$Pr,

    # Merge with a merge commit once every check passes. Without it, this only
    # waits and reports.
    [switch]$Merge,

    # Keep the repo public afterwards. Only for debugging this script.
    [switch]$StayPublic,

    # Never try to re-run a failed check. For when the failure is real and you want
    # to see it, not retry it.
    [switch]$NoRerun
)

$ErrorActionPreference = 'Stop'
$gh = 'C:\Program Files\GitHub CLI\gh.exe'
$repo = 'roger254/Duka-POS'

# Runs gh and returns its stdout lines.
#
# `gh` writes informational notes ("hint: if you need to wait for this pull request
# to be reviewed...") to stderr on success. With ErrorActionPreference = Stop,
# PowerShell turns that into a terminating error that kills the script — which is
# how the first version of Get-FailedRuns died, leaving the PR unmerged. So stderr
# is discarded here rather than merged, and only stdout is returned.
#
# NOTE: ValueFromRemainingArguments splits an argument on commas, so a --json field
# list must be quoted at the call site (`--json 'a,b'`), not passed bare: bare
# `--json a,b` arrives as two arguments and gh rejects it.
function Invoke-Gh {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $out = & $gh @Arguments 2>$null
    return $out
}

function Get-Visibility {
    (Invoke-Gh repo view $repo --json visibility --jq .visibility) | Select-Object -First 1
}

# gh requires --accept-visibility-change-consequences for BOTH directions, not just
# public. Leaving it off is the easy mistake: it fails with exit code 1 and prints
# the help text.
function Set-Visibility([string]$level) {
    Invoke-Gh repo edit $repo --visibility $level --accept-visibility-change-consequences | Out-Null
}

# The failed runs for this PR's head commit, so they can be re-run. Returns the run
# ids (not the job ids `pr checks` shows: `run rerun` takes the run).
function Get-FailedRuns {
    $head = (Invoke-Gh pr view $Pr --json headRefOid --jq .headRefOid) | Select-Object -First 1
    if (-not $head) { return @() }
    Invoke-Gh run list --commit $head --limit 20 --json 'databaseId,status,conclusion' |
        ConvertFrom-Json |
        Where-Object { $_.conclusion -eq 'failure' } |
        ForEach-Object { $_.databaseId }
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

    $reran = $false
    while ($true) {
        do {
            Start-Sleep 30
            $checks = (Invoke-Gh pr checks $Pr --json bucket) | ConvertFrom-Json
        } while (-not $checks -or ($checks | Where-Object { $_.bucket -eq 'pending' }))

        # `skipping` is a job the path filter deliberately turned off (a docs-only change
        # does not start the Flutter job), so it is not a failure. Only a real failure
        # blocks the merge.
        $failed = $checks | Where-Object { $_.bucket -notin @('pass', 'skipping') }

        # A failure recorded while the repo was private is a billing refusal, not a
        # real test failure. Re-run it once (now that the repo is public) before
        # believing it.
        if ($failed -and -not $reran -and -not $NoRerun) {
            $runs = @(Get-FailedRuns)
            if ($runs.Count -gt 0) {
                Write-Host "Re-running $($runs.Count) failed run(s): $($runs -join ', ')"
                foreach ($r in $runs) { Invoke-Gh run rerun $r --failed | Out-Null }
                $reran = $true
                Start-Sleep 30
                continue
            }
        }
        break
    }

    $checks | ForEach-Object { Write-Host $_.bucket }

    $failed = $checks | Where-Object { $_.bucket -notin @('pass', 'skipping') }
    if ($failed) {
        Write-Host 'Not every check passed; not merging.'
        if ($reran) {
            Write-Host 'A failed run was re-run this time; if it still fails the failure is real.'
        } else {
            Write-Host 'Use -NoRerun to skip the automatic retry, or check the run log.'
        }
        exit 1
    }

    if ($Merge) {
        # GraphQL sometimes errors under load, so retry and confirm from the PR state.
        foreach ($attempt in 1..3) {
            Invoke-Gh pr merge $Pr --merge | Out-Null
            $state = (Invoke-Gh pr view $Pr --json state --jq .state) | Select-Object -First 1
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
