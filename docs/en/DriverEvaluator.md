# DriverEvaluator

## Purpose

`DriverEvaluator.ps1` is the evaluation component of HP-DCF. It creates a validated point-in-time snapshot of applicable HP AutoInstallable recommendations for later deployment decisions. It never downloads or installs recommendation SoftPaq binaries. HPIA lifecycle maintenance may download and extract the HPIA SoftPaq before evaluation.

Runtime path:

```text
C:\HPIA\Automation\DriverEvaluator.ps1
```

## Fixed HPIA scope

```text
/Operation:Analyze
/Category:Drivers,Software,Firmware,Accessories
/Selection:All
/InstallType:AutoInstallable
/Action:List
/Noninteractive
/Debug
```

## Fast no-work path

Normal execution performs inexpensive local eligibility checks first. When the framework is disabled, the schedule is not eligible, or the current occurrence already has a success marker, DriverEvaluator exits with minimal effort. Early exits intentionally avoid unnecessary HPIA, network, report and logging I/O.

## Normal execution

1. Read framework and schedule configuration.
2. Require framework `Enabled=1`.
3. Resolve the current eligible schedule occurrence.
4. Skip an occurrence already completed successfully.
5. Acquire the evaluator mutex.
6. Verify that the current HPIA release is installed; install/update HPIA if required.
7. Record the actual HPIA file version used for evaluation.
8. Run HPIA Analyze/List.
9. Validate the new HPIA JSON report and recommendation data.
10. Apply `ExcludeSoftPaqs`.
11. Commit the SPList and manifest.
12. Create the `.success` marker, or `.failed` on a failed evaluation path.
13. Apply snapshot retention.

The HPIA release check runs only after DriverEvaluator reaches the actual evaluation path. If the required HP CMSL commands are unavailable, HP update information cannot be retrieved, or a required HPIA installation/update fails, evaluation fails and does not continue with a potentially outdated HPIA.

HPIALifecycle captures the existing JSON report state before HPIA starts and selects the newest valid report created or changed by that run. DriverEvaluator remains responsible for validating the selected report's HPIA result and recommendation data. The shared report selection is covered by `tests/HPDCFHPIAReport.Tests.ps1`.

Each HPIA process has a 90-minute limit. If evaluation times out, DriverEvaluator terminates the HPIA process tree and keeps the shared HPIA mutex until all tracked descendants have exited.

The Pester suite includes a regression test that starts a parent PowerShell process with a sleeping child and verifies that a timeout terminates both processes.

A successful evaluation with zero recommendations is still a valid snapshot.

## Scheduling

The schedule calculation is provided by HPDCFScheduling.psm1. It accepts the resolved configuration and an explicit date, and returns eligibility, period ID, target date, schedule mode and reason. Registry access and execution decisions remain in DriverEvaluator. The pure calculation is covered by Pester tests in tests/HPDCFScheduling.Tests.ps1, which run as a pull request check.

See [Configuration](configuration.md) for all values and defaults. Monthly schedules support multiple weekday occurrences through `WeeksOfMonth`, for example `1,3`, and `-1` represents the last occurrence.

`RunOnOrAfter=1` enables catch-up. If a later configured occurrence has already been reached, it supersedes an older missed occurrence.

Weekly period IDs use the ISO week number and ISO week-year so the first week around a calendar-year boundary cannot reuse an earlier period ID from the same calendar year. The calculation does not use the .NET `ISOWeek` class, so it also runs under Windows PowerShell 5.1 on .NET Framework. CI runs the Pester suite under both PowerShell 7 and Windows PowerShell 5.1.

## `-ForceRun`

```powershell
DriverEvaluator.ps1 -ForceRun
```

Bypasses framework enablement, schedule eligibility and an existing success marker for the current occurrence. `ExcludeSoftPaqs` remains enforced. If the current-period snapshot is referenced by a pending deployment handoff, ForceRun skips evaluation and logs the reason so it cannot replace the frozen deployment input.

## Snapshot contract

Location:

```text
C:\HPIA\IAReport\Snapshots
```

Example:

```text
Evaluation-2026-08-W3.manifest.json
Evaluation-2026-08-W3.splist.txt
Evaluation-2026-08-W3.success
```

After a successful deployment of the snapshot, DriverDeployment adds the persistent `.deployed` completion marker. The `.deployed` marker is not required for evaluation completeness; it records that the snapshot has subsequently reached a successful or restart-required deployment result.

Failure marker:

```text
Evaluation-2026-08-W3.failed
```

The manifest records the full HPIA file version actually used for evaluation in the `HPIAVersion` field.

A complete successful snapshot requires the matching `.manifest.json`, `.splist.txt`, and `.success` files. The SPList freezes the exact SoftPaq IDs evaluated at that point in time; DriverDeployer does not replace them with newer recommendations later.

Occurrence suffixes include `W1` (first), `W3` (third), and `WL` (last). The latest six snapshot artifact groups are retained by default, including any matching `.deployed` completion marker. Groups are ordered by timestamps recorded in manifests and success/failure markers, with file modification time as a fallback. Failed-only periods are included in retention and are removed when they age out. Any snapshot referenced by a pending deployment handoff is protected even when it falls outside the normal retention count.

When `MonthMode=Specific`, `SpecificMonths` must contain at least one month from 1 through 12. An empty list is treated as invalid configuration, logged as an error, and stops evaluation instead of silently remaining ineligible forever.

## Logging

Full evaluation log:

```text
C:\HPIA\IAReport\DriverEvaluator-<ComputerName>.log
```

The log records the HPIA release-check result and the full HPIA file version actually used for evaluation. A completed evaluation ends with a machine-readable `SUMMARY|...` record including component version, recommendation counts, total duration, HPIA duration and HPIA exit code.

The shared HPDCFLogging module separates each appended run with two blank lines. DriverEvaluator and DriverDeployer continue to write to separate component log files.

## Relationship to DriverDeployer

DriverEvaluator does not invoke DriverDeployer. The framework Scheduled Task owns orchestration and contains two sequential actions: DriverEvaluator first, DriverDeployer second.
