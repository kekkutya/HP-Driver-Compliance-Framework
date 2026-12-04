# Deployment

## Prerequisites

Windows Package Manager (`winget`) must be installed and operational on the target device. HP-DCF uses Winget during framework installation and repair to install or update HP CMSL. If the required Winget package operations are unavailable, framework installation cannot complete successfully.

The target device must also be able to reach the HP services required by HP CMSL and HPIA.

## Framework installation

The framework PSADT package:

1. installs/refreshes HP CMSL;
2. installs/updates HPIA;
3. creates the `C:\HPIA` runtime;
4. copies Automation and DriverDeployment payloads;
5. registers/refreshes the framework Scheduled Task;
6. creates the application detection key.

Installation alone does **not** enable normal evaluation or deployment. Built-in `Enabled` defaults are False.

For a minimal Pilot setup, see [Quick Start](quick-start.md).

## Scheduled Task

```text
HP Driver Compliance Framework
SYSTEM / Highest
Any user logon + 3 minutes
```

Actions:

```text
DriverEvaluator.ps1
DriverDeployer.ps1
```

The second action starts only after the first process ends.

## Enterprise rollout example

Broad defaults:

```text
Evaluation: third Wednesday, no catch-up
Deployment: Broad, +21 days
```

Typical Pilot overrides:

```text
Evaluation: first and third Wednesday, catch-up enabled
Deployment: Pilot, immediate
```

The framework and DriverDeployer must also be explicitly enabled by policy/registry.

For recommended Pilot population design, monitoring requirements, and `BroadDelayDays` risk tuning, see [Pilot and Broad Ring Strategy](pilot-broad-ring-strategy.md).

## Driver deployment interaction

For Normal/ForceRun work, DriverDeployer starts the dedicated DriverDeployment PSADT package. That package owns the user prompt/defer lifecycle and invokes HPIA with the deployment SPList. The current package allows three deferrals. Immediately before HPIA starts, DriverDeployment acquires the shared global HPIA mutex, waiting up to 90 minutes; this serializes deployment with Evaluator and ForceAll HPIA work without holding the mutex while the user is deciding whether to defer. If mutex acquisition times out, the package clears defer and handoff state for a later retry. The process runner waits for HPIA child processes and applies a 90-minute limit to the complete HPIA process tree. On timeout, HP-DCF terminates and verifies the tracked tree before PSADT resets defer history, clears the transient handoff state, releases the mutex, and returns a failure. The timeout is recorded in `Deployment.retry.json` before the handoff is cleared, so a later run can retry the frozen snapshot only while fewer than three HPIA starts have been recorded. The attempt counter survives PSADT defer-history and handoff cleanup. A new snapshot gets a fresh counter, and an explicit `ForceRun` can override the automatic limit.

If PSADT defer state remains, a later DriverDeployer invocation detects it and resumes the deferred package before considering a new snapshot. Deferring before HPIA starts does not consume an attempt. DriverDeployer blocks automatic starts after three attempts with `DeploymentRetryLimitReached`; when no PSADT process is active, it also clears stale defer and handoff state so the next snapshot can be considered. Malformed retry state blocks automatic starts with `RetryStateInvalid`.

When HPIA reaches a completed failure result, DriverDeployment does not create the snapshot-specific `.deployed` marker. It removes the transient `Deployment.active`, `Deployment.request.json`, and `Deployment.splist.txt` handoff state and returns the original HPIA failure exit code. The immutable source snapshot remains eligible for a later retry only while the snapshot-specific attempt limit permits it. On retry, the current framework exclusions are re-applied and HPIA analyzes the frozen SPList again so current applicability, rather than previous per-SoftPaq process exit codes, determines what still requires remediation.

At timeout, the DriverDeployment log records the snapshot execution ID, attempt number, frozen SPList contents, and the last lines of a recent HPIA debug log when available. HP's debug output may not identify the exact SoftPaq active at the timeout. The Scheduled Task's four-hour execution limit applies to its own actions; DriverDeployer starts PSADT as a separate process, which is governed by the PSADT/HPIA timeout and process-tree cleanup. If the tree cannot be proven stopped, HP-DCF keeps the HPIA mutex and continues low-frequency monitoring. This fail-closed behavior can require manual intervention or a reboot.

Deferred deployments and failures that occur before a final HPIA process result is available retain their existing ownership state and are not treated as completed HPIA failures.

## Repair

Repair refreshes HP CMSL/HPIA as required, recopies the runtime payload and re-registers the Scheduled Task definition.

HPIA lifecycle updates are transactional. A downloaded HPIA payload is extracted to a staging directory and its executable and release version are validated before the active HPIA instance is replaced. The existing instance is moved to a temporary backup immediately before promotion and is restored if promotion or post-promotion validation fails. An interrupted transaction with a recoverable backup is repaired automatically on the next HPIA lifecycle check.

The SoftPaq self-extracting wrapper exit code is logged for diagnostics but is not used by itself to determine extraction success. HP-DCF validates the staged `HPImageAssistant.exe` and its release version before promotion.

## Uninstall

Uninstall removes the Scheduled Task, the complete `C:\HPIA` runtime, the framework configuration tree, and the application detection key. Registry-tree removal is recursive and verified with a post-condition check; a remaining configuration tree causes uninstall failure rather than a false success.

`C:\HPIA` is the exclusive HP-DCF working root in the 1.0.x architecture. The entire directory and all of its contents, including the HP-DCF-managed portable HPIA instance, runtime state, logs, snapshots, and deployment payload, are removed during framework uninstallation. Third-party tools, scripts, and administrative workflows must therefore not store persistent data under `C:\HPIA` or depend on binaries at this path remaining available after HP-DCF is uninstalled.

HP CMSL is treated as a shared prerequisite. HP-DCF may install or update HP CMSL during installation and repair, but intentionally leaves it installed when the framework is uninstalled because other management workflows may depend on it.

Configuration root:

```text
HKLM\SOFTWARE\HPDriverComplianceFramework
```

Detection state:

```text
HKLM\SOFTWARE\HPDriverComplianceFramework\Installation
    FrameworkVersion    REG_SZ    <FrameworkVersion>
```

For version-aware application detection, compare `FrameworkVersion` with the framework version of the deployment package.

## Release versioning

`version.json` independently tracks framework and component versions. For v1.0.24:

```text
Framework       1.0.24
DriverEvaluator 1.0.14
DriverDeployer  1.0.19
Administrative Template  1.0.1
```

The release workflow injects component-version placeholders and validates PowerShell syntax before packaging.
