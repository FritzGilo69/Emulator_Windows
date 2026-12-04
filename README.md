# Emulator Windows

A local-first Windows and web project test bench. It provisions disposable Windows Sandbox sessions for native Windows applications and uses Playwright for browser-based projects.

> **Status:** foundation / MVP scaffold. A full Windows desktop is provided by the host's Windows Sandbox feature; this repository does not pretend to emulate Windows APIs in a browser.

## Goals

- Run user-supplied `.exe` and `.msi` installers in an isolated Windows guest.
- Keep the guest desktop visible so a human can inspect and interact with the real application UI.
- Capture session logs, exit codes, environment diagnostics, screenshots, and test artifacts.
- Run web projects in Chromium, Firefox, and WebKit with screenshots, video, traces, and HTML reports.
- Make setup requirements and unsupported host configurations explicit.

## Architecture

| Workload | Engine | Result |
|---|---|---|
| Windows EXE / MSI | Windows Sandbox (real Windows guest, Hyper-V isolation) | Visible guest desktop, logs, exit status |
| Web app / website | Playwright Test | Cross-browser checks, screenshots, video, trace |
| Host readiness | PowerShell diagnostics | OS edition, virtualization feature, Sandbox availability |

Windows Sandbox is available only on supported Windows editions and requires virtualization. The guest is disposable; it is not a replacement for a persistent VM or a hardened malware-analysis environment.

## Quick start

### Native Windows application

On a supported Windows 10/11 host:

1. Enable **Windows Sandbox** in Windows Features and reboot if requested.
2. Open PowerShell as Administrator in this repository.
3. Run:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\scripts\Test-Host.ps1
.\scripts\Start-WindowsApp.ps1 -Path .\samples\YourApp.exe
```

The launcher creates a session under `artifacts\sessions\`, generates a `.wsb` configuration, and starts `%WINDIR%\System32\WindowsSandbox.exe` directly rather than relying on the `.wsb` file association. The guest launches the staged EXE/MSI in the interactive guest logon session, searches the launched process tree for a top-level window, restores it if minimized, and requests foreground activation before capturing evidence. The result records the window title, PID, handle, and whether foreground activation succeeded. Once the Sandbox desktop appears, use the host mouse and keyboard directly in that Sandbox window; UI scenarios can also drive supported controls with UI Automation. Add `-WaitForResult` to keep the host PowerShell session open until the guest publishes its result and print live heartbeat updates (current phase, active process count, and elapsed time) plus a final status summary (the host wait limit is the app timeout plus five minutes). The guest publishes an atomic `session-status.json` heartbeat during UI automation and process monitoring, then removes it after writing the final result. Each completed session writes machine-readable results and evidence into its own folder. The guest tracks the launched process and discovered descendants, so an EXE that hands off its UI to a child process is not incorrectly marked complete just because the bootstrap process exits. Each tracked PID is paired with its process creation timestamp and revalidated before waiting, graceful close, or forced termination, reducing the risk of acting on an unrelated process after Windows reuses a PID. The configured session timeout is a shared wall-clock deadline for app staging, launch, UI scenario execution, and tracked-process monitoring. UI scenarios, desktop screenshots, and UI Automation snapshots each run in separate hidden PowerShell workers on the same interactive guest desktop. The guest supervisor polls and terminates a worker when its capture/session deadline expires, preventing a blocked UI Automation provider or screen-capture call from hanging the main guest runner. Final evidence capture gets a separate bounded five-second attempt after the session deadline; failed or timed-out captures are omitted from artifact lists, recorded as warnings, and included in the structured `CaptureDiagnostics` array in `result.json`. The runner then cleans up the tracked app process tree. A passing UI scenario requests graceful close for every tracked process with a visible main window, then cleans up remaining tracked processes child-first if needed. Session results record the shutdown action. Generate a searchable local history page with screenshots and links to logs, JSON results, UI snapshots, and application events:

```powershell
.\scripts\Open-SessionViewer.ps1 -Open
```

Compare a new desktop capture against a known-good PNG baseline to detect visual changes and create a red-highlighted diff plus machine-readable metrics:
```powershell
.\scripts\Compare-Screenshots.ps1 -BaselinePath .\baselines\main-window.png -CurrentPath .\artifacts\sessions\SESSION_ID\screenshots\02-final.png -OutputDirectory .\artifacts\visual-regression -PixelThreshold 20 -MaxChangedPixelPercent 1 -IgnoreRegion '0,0,160,40'
```
Use `-FailOnRegression` in automation to return exit code 2 when the changed-pixel percentage exceeds the allowed limit. Screenshots must have matching dimensions. Use repeatable `-IgnoreRegion 'x,y,width,height'` values for known volatile areas such as clocks or animated banners; out-of-bounds masks are rejected. Cursor position and animation should still be stabilized where practical.

The viewer is a static local report generated from the current session folders. Re-run the command after a session finishes to rebuild the report with its latest artifacts. It does not upload session data. The guest copies the supplied app from a read-only host share before launching it. The host creates a SHA-256 manifest for every staged application file (including nested sibling dependencies when requested); the guest verifies the source share and the copied guest payload against that manifest before execution, rejecting missing, extra, altered, or linked files. Results are written to the session's output share (`result.json`, `guest-transcript.txt`, `application-events.json`, screenshots, and UI Automation snapshots).

For apps that need companion DLLs, configuration files, or other files from their build output directory, add `-IncludeSiblingFiles` so the complete containing folder is staged into the guest:

```powershell
.\scripts\Start-WindowsApp.ps1 -Path .\build\MyApp.exe -IncludeSiblingFiles
```

For a trusted app that must reach a test API or local network service, explicitly enable guest networking:

```powershell
.\scripts\Start-WindowsApp.ps1 -Path .\build\MyApp.exe -EnableNetworking
```

### End-to-end Windows Sandbox integration test

On a supported Windows host with Windows Sandbox enabled and the .NET 8 SDK installed, run the automated integration harness:

```powershell
.\\scripts\\Test-SandboxIntegration.ps1
```

The harness publishes a self-contained WinForms fixture, launches it in the visible Sandbox guest, drives its text field and button through UI Automation, asserts the resulting status text, and verifies that session results and screenshots were produced. It fails on a missing guest result, nonzero exit, failed UI assertion, or missing screenshot. This is the real guest integration gate; the hosted CI workflow runs unit/fixture checks but does not boot Windows Sandbox. The guest test also asserts that the staged application manifest was verified and that the copied payload contains the expected files. For a GitHub-hosted trigger, register an interactive, unlocked self-hosted Windows runner with the `self-hosted`, `windows`, `x64`, and `sandbox` labels (run the runner in the signed-in desktop session, not as a Windows service), enable Windows Sandbox and firmware virtualization, then dispatch `.github/workflows/sandbox-integration.yml`. That workflow uploads the guest session logs, screenshots, and JSON evidence. Hosted Windows runners are not used for this gate because they do not provide the required interactive Sandbox guest.

### Automated Windows UI scenarios

Create a JSON scenario using UI Automation IDs or accessible control names. Supported actions are `waitFor`, `assertExists`, `assertEnabled`, `assertText`, `setValue`, `click`, and `screenshot`. A click uses the control's Invoke, SelectionItem, or Toggle pattern; the runner deliberately does not guess screen coordinates.

Start with [samples/ui-scenario.example.json](samples/ui-scenario.example.json), replace the example IDs with IDs from the captured `ui-01-after-launch.json` snapshot, then run:

```powershell
.\scripts\Start-WindowsApp.ps1 -Path .\build\MyApp.exe -IncludeSiblingFiles -ScenarioPath .\samples\my-scenario.json
```

The session records `ui-scenario-results.json`; any failed assertion makes the session exit nonzero. Each action can set `timeoutMs` (maximum 120 seconds). Match a control by `automationId` or `name`, and optionally narrow by `controlType` (for example `ControlType.Button`) or `processId`. Text assertions read a control's ValuePattern value when available (useful for text inputs), falling back to its accessible name. `assertText` polls until the expected text appears or the step timeout expires, so asynchronous status updates do not fail on the first stale read. Screenshot steps fail explicitly if capture does not produce an image, and action evidence retains the target name even when the action closes the window.

### Build source projects

Build a .NET solution/project or Node project before running it:

```powershell
.\scripts\Build-Project.ps1 -Path .\src\MySolution.sln -Configuration Release
.\scripts\Build-Project.ps1 -Path .\web-project\package.json
```

The build runner supports `.slnx`, `.sln`, `.csproj`, `.vbproj`, `.fsproj`, `.vcxproj`, and `package.json` (with a `scripts.build` entry). It uses `dotnet build`, Visual Studio MSBuild for C++ projects, or `npm ci`/`npm install` followed by `npm run build`, and saves a build log plus `build-result.json` under `artifacts\builds\`. It does not yet automatically discover which executable to launch after a multi-project solution build.

For MSI packages:

```powershell
.\scripts\Start-WindowsApp.ps1 -Path .\samples\YourInstaller.msi -Install
```

### Web project

```powershell
npm install
npx playwright install
npm run test:web
```

Set `WEB_BASE_URL` to test an already-running app, or set `WEB_START_COMMAND` to start a local development server before the tests. See `web/playwright.config.ts`.

## Safety model

- The native-app launcher maps the input folder read-only into the guest.
- Networking is disabled in the generated Windows Sandbox configuration by default.
- The app is copied into the disposable guest before execution; it is not run directly from the host share.
- Do not treat Windows Sandbox as a guarantee against every malicious sample. Do not run untrusted software with sensitive host folders mapped.
- The web runner should target local/test environments. Avoid production accounts and real customer data.

## Repository layout

```text
scripts/
  Test-Host.ps1
  Start-WindowsApp.ps1
  Build-Project.ps1
  guest/Run-App.ps1
  guest/Invoke-UiScenario.ps1
  guest/Invoke-UiScenarioWorker.ps1
  guest/Invoke-DesktopCaptureWorker.ps1
web/
  playwright.config.ts
  tests/smoke.spec.ts
artifacts/                 # generated locally; ignored by git
samples/                   # user-provided test binaries; ignored by git
```

## Roadmap

- [x] Establish native Windows Sandbox + Playwright architecture.
- [x] Host readiness diagnostics and disposable EXE/MSI session launcher.
- [x] Playwright cross-browser smoke harness with failure artifacts.
- [x] Capture guest screenshots, UI Automation snapshots, and Windows application crash events.
- [x] Add structured guest-side UI control actions (click/type/invoke) and richer assertions.
- [x] Add .NET solution/project and Node project build automation.
- [x] Add local session history and artifact viewer.
- [ ] Add persistent VM backend (Hyper-V / QEMU) for workflows requiring snapshots and long-lived state.
- [x] Add Windows CI for PowerShell parsing, TypeScript type-checking, and cross-browser smoke tests.
- [ ] Add Windows Sandbox end-to-end guest tests on a supported self-hosted Windows runner.

## Research and upstream projects

The design takes inspiration from:
- [Microsoft Windows Sandbox](https://github.com/microsoft/Windows-Sandbox) — disposable Windows desktop and host isolation.
- [sandbox-mcp](https://github.com/shanselman/sandbox-mcp) — repeatable Windows Sandbox app deployment and test automation.
- [App Sandbox](https://github.com/jamesstringer90/appsandbox) — full VM lifecycle, snapshots, and automation API.
- [Playwright](https://github.com/microsoft/playwright) — browser automation, cross-browser testing, and trace artifacts.
- [agent-vm](https://github.com/klang-ai/agent-vm) — Windows guest lifecycle and UI automation patterns.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for backend trade-offs, [docs/UPSTREAM-RESEARCH.md](docs/UPSTREAM-RESEARCH.md) for the GitHub project review, and [docs/TESTING.md](docs/TESTING.md) for the validation plan.


## Run an EXE or MSI from another GitHub repository

The **Windows EXE and MSI Emulator Regression** workflow can check out an application repository and run its artifact inside the visible Windows Sandbox guest. It requires a self-hosted runner labeled `self-hosted, windows, x64, sandbox` with an unlocked interactive desktop, Windows Sandbox enabled, and firmware virtualization active.

Use **Actions → Windows EXE and MSI Emulator Regression → Run workflow** and provide the application repository, branch/tag/commit, and artifact path relative to that repository. Choose MSI installation only for an `.msi`; otherwise provide an `.exe`. Sibling files are staged by default so applications can load adjacent DLLs and configuration files. The staging manifest excludes VCS directories, environment files, credential/token files, and common private-key formats; only manifest-approved files are copied into the guest. Networking remains disabled unless explicitly enabled. An optional validated UI Automation scenario can drive controls and assert visible text. Guest session results, screenshots, logs, UI snapshots, and application events are uploaded as workflow artifacts.

For a private application repository, configure the emulator repository secret `SOURCE_REPO_TOKEN` with read-only access, or pass the reusable workflow secret `source_repo_token`. Never put tokens in workflow inputs.

A caller repository can invoke the reusable workflow:

```yaml
jobs:
  windows-emulator:
    uses: FritzGilo69/Emulator_Windows/.github/workflows/windows-app-regression.yml@main
    with:
      source_repository: ${{ github.repository }}
      source_ref: ${{ github.sha }}
      app_path: build/MyApplication.exe
      install_msi: false
      include_sibling_files: true
      enable_networking: false
      timeout_seconds: 900
    secrets:
      source_repo_token: ${{ secrets.REPOSITORY_READ_TOKEN }}
```

This workflow does not emulate Windows APIs in a browser: it runs the real executable in a disposable Windows guest. It cannot run until an eligible interactive Windows Sandbox runner is online.
