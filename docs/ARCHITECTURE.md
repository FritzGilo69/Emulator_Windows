# Architecture and backend selection

## Why two execution engines

A Windows executable and a website are different workloads. A browser-based Windows imitation cannot provide faithful Win32, .NET, COM, registry, driver, or Windows service behavior. Emulator Windows therefore routes each workload to an execution engine that actually supports it.

### Native Windows applications: Windows Sandbox

The first backend uses the Windows Sandbox feature on a supported Windows host. It boots a disposable Windows guest, maps the app input read-only, copies the app into the guest, launches it, and maps a separate output directory for reports. The guest desktop remains visible for manual inspection.

Advantages:
- Real Windows APIs and a real Windows desktop.
- Disposable clean state per run.
- No need to build a Windows compatibility layer.

Constraints:
- Host Windows edition and virtualization prerequisites apply.
- Windows Sandbox is not available on every Windows edition or architecture.
- One disposable session is not a persistent golden-image VM.
- A GUI app may spawn child processes; process exit status alone is not a complete functional test.

### Persistent Windows VM: later backend

For snapshots, long-running test environments, parallel VMs, custom guest images, and stronger lifecycle control, add a separate backend:
- Hyper-V / Host Compute System where supported.
- QEMU with WHPX on Windows hosts or KVM on Linux hosts.
- A guest agent for install, launch, UI Automation, screenshot, and log collection.

Do not silently fall back from real Windows to Wine or a browser simulation. Report the backend actually used.

### Web projects: Playwright

Playwright runs the actual site in Chromium, Firefox, and WebKit. It provides isolated browser contexts, resilient locators, screenshots, video, traces, and an HTML report. A web app can be started by the test runner or supplied as an already-running URL.

## Session flow

1. Validate the input file and host prerequisites.
2. Create a unique session directory.
3. Copy the binary and guest runner into a read-only input share.
4. Generate a Windows Sandbox configuration with networking disabled.
5. Open the sandbox and run the guest script.
6. Copy the app into the guest's temporary directory and launch/install it.
7. If requested, run UI Automation in a separate hidden PowerShell worker on the same interactive desktop. The guest supervisor enforces the shared session deadline and can terminate a worker blocked inside a synchronous UI Automation provider call.
8. Capture launch/final screenshots and UI Automation snapshots in their own supervised worker processes. Each worker has a bounded deadline; final evidence capture receives a separate five-second grace attempt after the app session deadline. A hung provider or GDI/screen-capture call therefore cannot hold the main guest runner indefinitely.
9. Monitor the tracked application process tree, request graceful shutdown after a passing scenario, and force-clean remaining tracked processes when required.
10. Write a structured JSON result and transcript to the writable output share.
11. Publish an atomic `session-status.json` heartbeat during UI automation and process monitoring, including phase, elapsed time, and active process IDs. The host's optional `-WaitForResult` mode displays heartbeat changes while waiting for the final result.
12. Preserve artifacts on the host for review. The host parses `result.json` and prints the result and transcript locations.

## Security boundaries

Windows Sandbox is an isolation feature, not a promise of perfect containment against all malicious software. The launcher disables guest networking and exposes only the session input and output folders. Keep the input share read-only and do not map secrets, source-control credentials, personal folders, or production data. For hostile malware analysis, use a dedicated isolated lab with no bridged network and specialist monitoring.

## Upstream research

- Microsoft Windows Sandbox: https://github.com/microsoft/Windows-Sandbox
- sandbox-mcp: https://github.com/shanselman/sandbox-mcp
- App Sandbox: https://github.com/jamesstringer90/appsandbox
- agent-vm: https://github.com/klang-ai/agent-vm
- Playwright: https://github.com/microsoft/playwright
