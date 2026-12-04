# Test plan

## Pull request / CI checks

The Windows CI workflow:
- Parses every PowerShell script with the PowerShell language parser.
- Builds the self-contained WinForms Sandbox fixture and validates its generated five-step UI Automation scenario in `-ValidateOnly` mode without starting a guest.
- Installs the pinned-range npm development dependencies.
- Installs Chromium, Firefox, and WebKit.
- Runs TypeScript strict type-checking.
- Starts a dependency-free local fixture website and runs the Playwright smoke test in all three browser projects.

## Build and scenario validation

CI validates the example UI scenario file and executes a small Node build fixture and a .NET build fixture through `Build-Project.ps1`. On a Windows development host, also build a representative `.sln`, `.slnx`, or `.vcxproj` from the actual project.

For UI Automation, launch a known-good test application with a scenario that:
- Waits for a window by AutomationId
- Sets a text field using ValuePattern
- Invokes a button using InvokePattern
- Asserts a visible status label
- Captures a scenario screenshot

Confirm `ui-scenario-results.json` reports each step and that a failed assertion returns a nonzero session exit code. UIA patterns vary by application framework; a control that does not expose the requested pattern must fail explicitly rather than guessing screen coordinates.

## Native Windows end-to-end integration test

On a supported Windows 10/11 Pro, Enterprise, or Education host with Windows Sandbox enabled, firmware virtualization active, and the .NET 8 SDK installed, run:

```powershell
.\\scripts\\Test-SandboxIntegration.ps1
```

This builds a self-contained WinForms fixture, validates its generated UI Automation scenario, starts it in the visible disposable guest, verifies that the EXE created a top-level window with the expected title, requests that the guest restore and foreground that window, and exercises the real desktop with a UI Automation scenario (wait for the form, set a text field, click a button, assert the updated label, and capture a screenshot). The harness validates the guest result JSON, zero exit code, visible-window metadata, passing scenario, and screenshot artifacts. It leaves the complete session evidence under `artifacts/sessions/` for inspection. For fixture compilation and scenario-schema validation only, run `./scripts/Test-SandboxIntegration.ps1 -ValidateOnly`; this does not require Windows Sandbox and is included in CI. The full test must be run on a Sandbox-capable Windows host; standard hosted CI does not boot a Windows Sandbox guest.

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

## Session history and artifact viewer

After one or more guest sessions have completed, run:

```powershell
.\\scripts\\Open-SessionViewer.ps1 -Open
```

The generated `artifacts/sessions/index.html` summarizes readable `result.json` files and links to output evidence. The report previews PNG screenshots, links to JSON snapshots and transcript logs, and expands `ui-scenario-results.json` into individual steps with action, target, status, duration, and failure details. It is static: re-run the PowerShell command after a session completes to regenerate it. The viewer fixture test creates a temporary fake session, including a passing and failing UI step, and verifies the report without needing Windows Sandbox.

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

The Windows CI workflow has passed PowerShell syntax parsing, TypeScript strict type-checking, and the Playwright smoke test in Chromium, Firefox, and WebKit on its verified run. The CI job does not boot Windows Sandbox, so guest screenshots, UI Automation runtime behavior, and actual MSI/EXE execution still require the manual integration checks above on a supported Windows host. Do not treat the native backend as production-validated until those checks pass.


## Screenshot visual regression

Register a known-good PNG as a versioned baseline. The command records image dimensions, SHA-256, app version, theme, and display DPI in a sidecar JSON file. Existing names are protected unless `-Overwrite` is explicitly supplied:

```powershell
.\\scripts\\Save-ScreenshotBaseline.ps1 -SourcePath .\\artifacts\\sessions\\SESSION_ID\\screenshots\\02-final.png -BaselineName main-window -AppVersion 1.2.0 -Theme dark -Dpi 96
```

Then compare a new guest screenshot against the stored baseline:

```powershell
.\scripts\Compare-Screenshots.ps1 -BaselinePath .\baselines\main-window.png -CurrentPath .\artifacts\sessions\SESSION_ID\screenshots\02-final.png -OutputDirectory .\artifacts\visual-regression -PixelThreshold 20 -MaxChangedPixelPercent 1 -IgnoreRegion '0,0,160,40'
```

The comparator requires equal image dimensions, counts pixels whose maximum RGB channel difference exceeds `PixelThreshold`, and writes `visual-diff.json` plus a PNG with changed pixels highlighted in red. If a matching `NAME.json` sidecar exists beside the baseline PNG, its schema, image name, SHA-256 hash, and dimensions are verified automatically before comparison. Use `-BaselineMetadataPath` to supply a sidecar explicitly. CI also tests managed-baseline metadata reporting and rejection of a tampered baseline image. Use `-FailOnRegression` in automated gates to return exit code 2 when the changed-pixel percentage exceeds `MaxChangedPixelPercent`. Keep baselines tied to a known app version, display resolution, DPI, and theme. Optional `-IgnoreRegion 'x,y,width,height'` masks volatile rectangular regions; invalid or out-of-bounds masks are rejected. Stabilize cursor position and animation where practical. CI exercises identical images, a one-pixel change, report generation, and mismatched dimensions.
