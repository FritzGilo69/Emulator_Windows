# Test plan

## Pull request / CI checks

The Windows CI workflow:
- Parses every PowerShell script with the PowerShell language parser.
- Installs the pinned-range npm development dependencies.
- Installs Chromium, Firefox, and WebKit.
- Runs TypeScript strict type-checking.
- Starts a dependency-free local fixture website and runs the Playwright smoke test in all three browser projects.

## Native Windows manual integration checks

Run these on a supported Windows 10/11 Pro, Enterprise, or Education host with Windows Sandbox enabled and firmware virtualization active.

1. Run Test-Host.ps1 and confirm SandboxReady is true.
2. Launch a known-good, self-contained GUI EXE. Confirm the Windows Sandbox desktop opens and the app window is visible.
3. Interact with the app manually. Confirm screenshots and UI Automation JSON files are created in the session output folder.
4. Close the app. Confirm result.json reports completed and exit code 0.
5. Launch a console EXE that exits nonzero. Confirm the result records its exit code.
6. Launch an EXE that remains open beyond a short test timeout. Confirm the result reports timeout and the guest process is stopped.
7. Install a harmless test MSI. Confirm the installer UI appears and the process result is captured.
8. Confirm the host input share is read-only and the guest has no network or clipboard access.
9. Close the Sandbox. Confirm the host session artifacts remain available.
10. Repeat several sessions and confirm each receives a unique session folder.

## Web project checks

For an already-running project:

```powershell
$env:WEB_BASE_URL = 'http://127.0.0.1:3000'
npm run test:web
```

To let Playwright start the app:

```powershell
$env:WEB_BASE_URL = 'http://127.0.0.1:3000'
$env:WEB_START_COMMAND = 'npm run dev -- --host 127.0.0.1'
npm run test:web
```

The web runner records failure screenshots, videos, traces, an HTML report, and JSON results under artifacts.

## Current verification boundary

The repository tree, required file paths, and package.json were checked through GitHub after the initial implementation. The CI workflow has been added, but no CI run was returned at the time of this review. The current execution environment is not a Windows host and has no PowerShell runtime, so native Sandbox boot, guest screenshots, UI Automation, and MSI/EXE execution have not yet been integration-tested here. Do not treat the native backend as production-validated until the manual Windows checks and CI checks pass.
