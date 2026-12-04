# Troubleshooting

## Runtime checks

```powershell
Test-Path "C:\HPIA\Automation\DriverEvaluator.ps1"
Test-Path "C:\HPIA\Automation\DriverDeployer.ps1"
Test-Path "C:\HPIA\HP Image Assistant\HPImageAssistant.exe"
Test-Path "C:\HPIA\DriverDeployment\Invoke-AppDeployToolkit.exe"
```

## Scheduled Task

```powershell
Get-ScheduledTask -TaskName "HP Driver Compliance Framework"
Get-ScheduledTaskInfo -TaskName "HP Driver Compliance Framework"
```

Expected actions are DriverEvaluator followed by DriverDeployer. The task normally runs as SYSTEM with highest privileges.

## Evaluator has no new log

This can be expected. DriverEvaluator deliberately exits before normal logging/I/O when the framework is disabled, the schedule is not eligible, or the current occurrence already has a success marker.

For a forced diagnostic evaluation:

```powershell
C:\HPIA\Automation\DriverEvaluator.ps1 -ForceRun
```

## Snapshot checks

```powershell
Get-ChildItem "C:\HPIA\IAReport\Snapshots"
```

A successful complete snapshot has matching:

```text
Evaluation-<period>.manifest.json
Evaluation-<period>.splist.txt
Evaluation-<period>.success
```

A zero-recommendation snapshot is valid; DriverDeployer will report `NoRecommendations` and will not start PSADT. A matching `Evaluation-<period>.deployed` marker records that the snapshot has already reached a successful/restart deployment result; later Normal executions report `AlreadyDeployed` and do not start PSADT again.

## Deployer no-action reasons

Review:

```text
C:\HPIA\IAReport\DriverDeployer-<ComputerName>.log
```

Common `Reason` values include `FrameworkDisabled`, `DriverDeployerDisabled`, `NoValidSnapshot`, `NoRecommendations`, `AlreadyDeployed`, `RingNotEligible`, `NoApplicableSoftPaqs`, `PSADTBusy`, `NoInternetConnection`, `HPIAExecutionBusy`, `DeploymentActive`, `DeploymentRetryLimitReached`, `RetryStateInvalid`, and `DeferredResume` for a resumed deployment start, DeferredSnapshotUnavailable while a source snapshot is missing, and DeferredSnapshotExpired when stale defer state is cleared after 24 hours.

## Deferred deployment

Check the DriverDeployment PSADT defer namespace:

```text
HKLM\SOFTWARE\PSAppDeployToolkit\DeferHistory
```

When matching defer state exists, DriverDeployer first checks the persisted handoff snapshot. If that snapshot already has a matching `.deployed` marker, the stale defer and handoff state are cleared with `AlreadyDeployed`. Otherwise the deferred deployment resumes before selecting a new snapshot. Before resume, the original frozen snapshot is reopened and filtered again using the current `ExcludeSoftPaqs` value. If all SoftPaqs are now excluded, defer and handoff state are cleared without a `.deployed` marker. If another PSADT process is active, resume is deferred to a later framework execution.

## Deployment handoff

```powershell
Get-ChildItem "C:\HPIA\IAReport\Deployment" -ErrorAction SilentlyContinue
```

Relevant files:

```text
Deployment.request.json
Deployment.splist.txt
Deployment.active
Deployment.retry.json
```

An active flag without defer state is automatically recovered only if its `CreatedAt` value is valid, at least 24 hours old, and no PSADT process is running. The stale handoff files are then removed. A missing, invalid, or future timestamp fails closed and leaves the state for investigation. A defer state prevents active-flag recovery. If a deferred source snapshot remains unavailable and the original request is at least 24 hours old, DriverDeployer clears its defer and handoff state only when no PSADT process is running.

## Configuration errors and timeouts

Invalid DriverEvaluator registry configuration is written as an `ERROR` entry to the Evaluator log before the script exits. In `MonthMode=Specific`, an empty `SpecificMonths` list is rejected explicitly instead of returning a normal ineligible schedule result.

DriverDeployer and DriverEvaluator serialize their HPIA operations with a shared mutex. DriverDeployment also acquires that mutex immediately before starting HPIA and waits up to 90 minutes. If mutex acquisition times out, it clears the defer and handoff state so the snapshot can be retried. DriverDeployment's 90-minute timeout includes HPIA child processes. Each HPIA start increments the persistent snapshot attempt count in `C:\HPIA\IAReport\Deployment\Deployment.retry.json`; normal automatic starts stop after three attempts. A new snapshot gets a fresh count. An explicit `ForceRun` bypasses the cap. `DeploymentRetryLimitReached` means the current snapshot reached the cap; `RetryStateInvalid` means automatic deployment stopped because the saved attempt record could not be validated. On timeout, the log includes the frozen SoftPaq list and recent HPIA debug output when available, but this output may not identify the exact active SoftPaq. Process-tree stop attempts are throttled after the first five tries; if the tree cannot be confirmed stopped, the mutex remains held to prevent another HP-DCF HPIA run. The Scheduled Task's four-hour limit does not supervise the detached PSADT process. Manual intervention or a reboot may be required if a process cannot be stopped.

## Exclusions

```powershell
Get-ItemProperty "HKLM:\SOFTWARE\HPDriverComplianceFramework" |
    Select-Object Enabled, ExcludeSoftPaqs
```

The exclusion list is re-checked immediately before Normal/ForceRun handoff.

## Ring eligibility

```powershell
Get-ItemProperty "HKLM:\SOFTWARE\HPDriverComplianceFramework\DriverDeployer" |
    Select-Object Enabled, Ring, BroadDelayDays
```

If `BroadDelayDays` is absent, the built-in default is 21. The effective value and calculated `Ring eligible at` timestamp are written to the DriverDeployer log.

## HPIA / deployment exit codes

The current deployment paths explicitly handle:

```text
0     success
256   no applicable recommendations
1641  success; restart initiated
3010  success; restart required
3020  one or more SoftPaq installations failed
4098  no internet connection
4099  invalid SoftPaq number
```

## Store/MSIX PowerShell note

Recursive HKLM registry deletion may fail under Microsoft Store/MSIX PowerShell 7.6.5 with `Requested registry access is not allowed`, while the same operation succeeded under Windows PowerShell 5.1 and MSI-installed PowerShell 7.6.5. If reproducing registry-provider access anomalies, confirm the actual `pwsh.exe` path and compare against the MSI build before changing HP-DCF ACLs.
