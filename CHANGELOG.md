# Changelog

All notable changes to HP Driver Compliance Framework are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses semantic versioning for framework releases.

## [Unreleased]

## [1.0.24] - 2026-12-04

This production release consolidates the validated development changes since the previous PROD release, 1.0.11.

### Added

- Added shared modules for HPIA lifecycle and report handling, structured logging, scheduling, configuration, and state management.
- Added Pester coverage for scheduling, exclusions, snapshot and retry state, HPIA reports, timeout process handling, and PSADT asynchronous process compatibility.
- Added pull request test workflows for PowerShell 7 and Windows PowerShell 5.1.

### Changed

- Moved schedule calculation to an input-driven module and integrated shared modules into installation, repair, release validation, and bilingual documentation.
- Centralized SoftPaq exclusion handling, applied current exclusions again during deferred resume, and used atomic writes for deployment SoftPaq lists.
- Serialized HPIA execution, bounded deployment process trees to 90 minutes, and capped automatic snapshot attempts at three while retaining a ForceRun override.
- Protected pending deployment snapshots from replacement and retention, added recovery for stale deployment state, and improved timeout diagnostics.
- Included CHANGELOG.md and validation for all required runtime modules in the release package.
- Made documentation version synchronization validate the correct repository-specific release badge in both DEV and PROD.

### Fixed

- Corrected weekly scheduling to use the ISO week-year and reject invalid empty month selections.
- Hardened snapshot retention and recovery, early error logging, corrupted-report diagnostics, and HPIA process-tree timeout handling.
- Corrected the asynchronous PSADT HPIA launch to use supported parameters and classify the completed process exit code, including reboot-required outcomes.

## [1.0.11] - 2026-09-18

### Fixed

- Moved framework installation detection to a dedicated `Installation` state under the HP-DCF registry tree so deployment versions use an independent detection identity.

### Changed

- Updated the framework baseline to 1.0.11. Component and Administrative Template versions remain unchanged.

## [1.0.10] - 2026-09-18

### Changed

- Framework installation detection now records the installed framework version in the `Version` value under `HKLM\SOFTWARE\InstalledApps\HPDriverComplianceFramework`, enabling version-aware deployment detection instead of key-existence-only detection.
- Updated the framework baseline to 1.0.10. Component and Administrative Template versions remain unchanged.

## [1.0.9] - 2026-09-16

### Fixed

- Fixed DriverDeployer ForceAll preflight validation to accept the HPIA `Analyze Action List` operation reported by successful Analyze/List executions instead of incorrectly expecting `Analyze`.

### Changed

- Updated the framework baseline to 1.0.9 and DriverDeployer to 1.0.7. DriverEvaluator remains at 1.0.5.

## [1.0.8] - 2026-09-16

### Changed

- DriverEvaluator now treats HPIA exit code `4104` (generic OS reference) as an explicit fail-closed evaluation result and does not commit recommendations produced without a supported platform/OS reference to a deployment snapshot.
- DriverDeployer ForceAll now performs a fail-closed HPIA Analyze/List preflight before remediation, blocks generic OS reference results, defensively filters for explicit `SSMCompliant=True`, and installs only the validated frozen transient SPList.
- Updated the framework baseline to 1.0.8, DriverEvaluator to 1.0.5, and DriverDeployer to 1.0.6.

## [1.0.7] - 2026-09-07

### Added

- Added operational guidance for Pilot/Broad ring composition, monitoring requirements, and `BroadDelayDays` risk tuning.

### Changed

- DriverEvaluator now defensively validates AutoInstallable results: only recommendations with explicit `SSMCompliant=True` are committed to snapshots; rejected recommendations are retained as diagnostic metadata.
- Made completed HPIA deployment failures retryable by clearing transient deployment handoff state without creating a `.deployed` marker, while preserving the original HPIA failure exit code.
- Made HPIA lifecycle updates transactional: new HPIA payloads are extracted and validated in staging before replacing the active instance, with interrupted-update recovery and rollback if promotion fails.
- Updated the framework baseline to 1.0.7, DriverEvaluator to 1.0.4, and DriverDeployer to 1.0.5.
- Preserved HP CMSL during framework uninstallation because it is a shared prerequisite that may be used by other management workflows.
- Documented `C:\HPIA` as the exclusive HP-DCF 1.0.x working root and clarified that the complete runtime, including the HP-DCF-managed portable HPIA instance, is removed during framework uninstallation.
- Updated repository artwork with a wide README banner and GitHub Social Preview image.
- Added an MIT license badge to the README.
- Replaced the hard-coded Hungarian DriverDeployment completion message with the native localized PSAppDeployToolkit completion message.

## [1.0.5] - 2026-09-05

### Added

- Added the MIT license for original HP-DCF source code and documentation.
- Added third-party notices and bundled license copies for redistributed dependencies.
- Added release validation for required publication and license metadata.
- Added release validation to prevent redistribution of HP Image Assistant executable payloads.

### Changed

- Updated framework and deployment artwork to independent HP-DCF branding.
- Included publication and third-party license files in release packages.
- Updated the framework baseline to 1.0.5, DriverEvaluator to 1.0.2, and DriverDeployer to 1.0.3.
- Removed redundant DriverEvaluator HPIA version logging.
- Updated DriverDeployment logging to use the HP-DCF report location.

## [1.0.4] - 2026-09-04

### Changed

- Updated the framework baseline from 1.0.3 to 1.0.4.
- Synchronized current version references across the English and Hungarian documentation.

## [1.0.3] - 2026-09-04

### Added

- Added HP Image Assistant lifecycle management to DriverEvaluator and DriverDeployer ForceAll processing using HP CMSL.
- Added English and Hungarian Quick Start guides.
- Added automated documentation version synchronization through `tools/Sync-VersionReferences.ps1`.
- Added repository editor and encoding policy through `.editorconfig`.
- Restored repository community and security files in the development baseline.

### Changed

- DriverEvaluator now verifies and, when required, installs or updates HP Image Assistant before evaluation.
- DriverDeployer ForceAll remediation now verifies and, when required, installs or updates HP Image Assistant before direct remediation.
- Removed duplicate HPIA lifecycle management from the DriverDeployment PSADT wrapper.
- Updated the framework baseline to 1.0.3, DriverEvaluator to 1.0.1, and DriverDeployer to 1.0.2.

## [1.0.2] - 2026-08-28

### Added

- Added persistent `.deployed` snapshot completion markers that record the source snapshot execution ID, deployment time, and HPIA exit code.

### Fixed

- Prevented successful evaluation snapshots from being deployed repeatedly.
- Added cleanup of stale deferred deployment state when its source snapshot has already been deployed.
- Extended snapshot retention and ForceAll cleanup to include deployment completion markers.

### Changed

- Added release-time version placeholders for the framework and DriverDeployer PSADT packages.
- Updated the framework baseline to 1.0.2 and DriverDeployer to 1.0.1.

## [1.0.1] - 2026-08-27

### Added

- Added contribution guidelines, security policy, and structured bug and feature request templates.
- Added project status and technology badges to the README.
- Added independent Administrative Template version tracking.
- Added additional release validation for repository and Administrative Template metadata.

### Changed

- Updated the Administrative Template to version 1.0.1.
- Updated the framework baseline to 1.0.1.
- Updated English and Hungarian documentation and Administrative Template localization.

## [1.0.0] - 2026-08-25

### Added

- Initial stable release of HP Driver Compliance Framework.
- DriverEvaluator for scheduled HP update evaluation and immutable evaluation snapshot generation.
- DriverDeployer for controlled deployment from evaluation snapshots.
- Pilot and Broad deployment ring support.
- Policy-driven configuration through Administrative Templates.
- Snapshot retention, exclusions, deployment handoff, and defer lifecycle management.
- ForceAll remediation workflow.
- PSAppDeployToolkit-based interactive deployment.
- English and Hungarian technical documentation.
- Automated release packaging and framework/component version injection.

Earlier `0.x` tags represent pre-1.0 development milestones and are not individually documented here.

[Unreleased]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/compare/v1.0.24...HEAD
[1.0.24]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.24
[1.0.11]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.11
[1.0.10]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.10
[1.0.9]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.9
[1.0.8]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.8
[1.0.7]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.7
[1.0.5]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.5
[1.0.4]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.4
[1.0.3]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.3
[1.0.2]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.2
[1.0.1]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.1
[1.0.0]: https://github.com/kekkutya/HP-Driver-Compliance-Framework/releases/tag/v1.0.0
