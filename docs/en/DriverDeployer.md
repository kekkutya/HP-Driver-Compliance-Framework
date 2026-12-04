# DriverDeployer

## Purpose

`DriverDeployer.ps1` is the rollout eligibility, deferred-resume and deployment-handoff component of HP-DCF.

Runtime path:

```text
C:\HPIA\Automation\DriverDeployer.ps1
```

Normal and `-ForceRun` deployments hand work to:

```text
C:\HPIA\DriverDeployment\Invoke-AppDeployToolkit.exe
-DeploymentType Install -DeployMode Interactive
```

Normal and `-ForceRun` do not update HPIA before deployment; they deploy the frozen evaluation result. `-ForceAll` is different: it bypasses PSADT, verifies/updates HPIA first, and then invokes HPIA directly.

## Normal execution

1. Read framework and DriverDeployer configuration.
2. Require framework `Enabled=1` and DriverDeployer `Enabled=1`.
3. Detect persisted DriverDeployment PSADT defer state; clear it as stale if its handoff snapshot is already deployed, otherwise deferred resume takes precedence over new snapshot selection.
4. Refuse a new handoff while unresolved `Deployment.active` ownership exists.
5. Select the latest complete Evaluation snapshot and stop with `AlreadyDeployed` if it has a matching `.deployed` completion marker.
6. Stop with `NoRecommendations` if its recommendation count is zero.
7. Apply Pilot/Broad eligibility.
8. Re-apply the current `ExcludeSoftPaqs` list.
9. Ensure another PSADT deployment is not active.
10. Perform the HP connectivity preflight.
11. Create the deployment handoff and ownership state.
12. Start DriverDeployment PSADT.

DriverDeployer and DriverEvaluator use the same non-blocking global HPIA mutex. If HPIA is already in use, DriverDeployer records `HPIAExecutionBusy` and retries at a later scheduled run. DriverDeployment is launched as a separate PSADT process, so the Scheduled Task's four-hour execution limit does not bound that process. DriverDeployment applies its own 90-minute HPIA timeout. If the HPIA process tree cannot be confirmed stopped, it keeps the mutex and continues low-frequency monitoring rather than allowing concurrent HP-DCF HPIA use; manual intervention or a reboot may be required.

ForceAll uses HPIALifecycle to select the newest valid JSON report created or changed by its preflight. DriverDeployer then applies the ForceAll-specific exit-code, operation-status, generic-OS-reference and SSM-compliance checks.

## Rings

Built-in defaults:

```text
Ring           = Broad
BroadDelayDays = 21
```

Pilot is immediately eligible. Broad is eligible at the snapshot timestamp plus `BroadDelayDays`.

## `-ForceRun`

```powershell
DriverDeployer.ps1 -ForceRun
```

Requires a valid snapshot but bypasses framework/component enablement and ring delay. Current exclusions remain enforced. Existing deferred/active deployment protection is not bypassed.

## `-ForceAll`

```powershell
DriverDeployer.ps1 -ForceAll
```

`-ForceAll`:

- does not use an Evaluation snapshot or SPList;
- bypasses framework/component enablement, ring delay and `ExcludeSoftPaqs`;
- bypasses PSADT and invokes HPIA directly;
- uses the shared HPIA mutex and applies a 90-minute timeout to each HPIA process; on timeout, it verifies that tracked descendants have exited before releasing ownership;
- verifies the current HPIA release and installs/updates HPIA when required before direct remediation;
- logs the full HPIA file version actually used for ForceAll;
- does not start remediation if the HPIA release check or required installation/update fails;
- uses the fixed Drivers/Software/Firmware/Accessories, `AutoInstallable`, `Action:Install` scope;
- treats HPIA `0`, `256`, `1641`, and `3010` as successful outcomes (the latter two are restart outcomes);
- treats `3020`, `4098`, `4099`, and unknown exit codes as failures;
- after success, clears previous HP-DCF snapshot, deployment-handoff and matching DriverDeployment PSADT defer state.

## Deferred deployment resume

DriverDeployer derives the DriverDeployment PSADT InstallName from the deployed package metadata and checks:

```text
HKLM\SOFTWARE\PSAppDeployToolkit\DeferHistory\<InstallName>
```

If defer state exists, DriverDeployer first checks whether the persisted handoff identifies a snapshot that already has a matching `.deployed` completion marker. Such state is stale and is cleared with `AlreadyDeployed`. Otherwise deferred resume takes precedence over selecting a new snapshot. If another PSADT process is active, the resume is left for a later execution. Before resuming, DriverDeployer reopens the original complete snapshot by execution ID and applies the current `ExcludeSoftPaqs` list to that frozen source list. It replaces the handoff SPList with the newly filtered list. If every SoftPaq is now excluded, it clears the defer and handoff state without writing a `.deployed` marker. If the source snapshot is missing or invalid, the state is initially kept for investigation; when at least 24 hours have elapsed since the original request was created and no PSADT process is running, the defer and handoff state is cleared and the run exits with `DeferredSnapshotExpired`. The original request creation timestamp is preserved across deferred resumes.

## Deployment handoff

Location:

```text
C:\HPIA\IAReport\Deployment
```

Artifacts:

```text
Deployment.request.json
Deployment.splist.txt
Deployment.active
Deployment.retry.json
```

`Deployment.splist.txt` contains the frozen snapshot SoftPaq IDs after the current exclusion list has been re-applied. `Deployment.active` establishes ownership immediately before PSADT launch and includes a `CreatedAt` timestamp. If launch fails, DriverDeployer removes the newly created active marker. An active marker with no defer state is automatically recovered only when it is at least 24 hours old and no PSADT process is running. Invalid or future timestamps remain fail-closed for investigation. The original request creation time is preserved across deferred resumes and is used for stale missing-snapshot recovery.

`Deployment.retry.json` tracks HPIA starts by snapshot execution ID. A user deferral does not consume an attempt. A start is recorded before HPIA launches, so an interrupted PSADT run also consumes an attempt. Normal automatic deployment is limited to three attempts for a snapshot; after that, DriverDeployer records `DeploymentRetryLimitReached` and clears any stale deferred handoff so a later snapshot can be considered. A new snapshot starts a new counter. An explicit `ForceRun` bypasses this automatic limit and still applies the current exclusions. Invalid retry state blocks automatic deployment and is reported as `RetryStateInvalid`.

After a final successful/restart result, DriverDeployment creates the snapshot-specific persistent `.deployed` completion marker before removing the transient handoff files. A deferred deployment keeps its persisted PSADT defer state and handoff for later resume. HPIA timeout logs include the snapshot execution ID, attempt number, deployment SoftPaq list, and the tail of a recent HPIA debug log when available; the log may not identify the exact SoftPaq active at the timeout.

## Connectivity preflight

Before creating a new Normal/ForceRun handoff, DriverDeployer performs a short HEAD request to the HP HPIA endpoint. If connectivity is unavailable, no handoff is created and a later invocation can retry.

## Logging

```text
C:\HPIA\IAReport\DriverDeployer-<ComputerName>.log
```

The shared HPDCFLogging module appends two blank lines before each invocation so consecutive runs are easy to distinguish. DriverEvaluator and DriverDeployer continue to write to separate component log files.

The final `SUMMARY|...` record includes mode, outcome, reason, selected snapshot execution ID, effective SoftPaq count and duration.
