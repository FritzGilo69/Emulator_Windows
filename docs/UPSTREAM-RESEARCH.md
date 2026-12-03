# Upstream project review

Reviewed public GitHub projects and their documented designs on 2026-12-03. This is an architectural review; no upstream source code is copied into this repository.

| Project | Useful capability | Decision |
|---|---|---|
| [microsoft/Windows-Sandbox](https://github.com/microsoft/Windows-Sandbox) | Disposable, hypervisor-isolated Windows desktop | Use as the first native-app backend |
| [shanselman/sandbox-mcp](https://github.com/shanselman/sandbox-mcp) | Repeatable app deployment, clean-machine checks, dependency diagnostics, UI Automation, crash evidence, network-off execution | Adopt the clean-machine workflow and evidence model; evaluate its CLI as a future optional backend |
| [jamesstringer90/appsandbox](https://github.com/jamesstringer90/appsandbox) | Full Windows/Linux VMs, snapshots, GPU paravirtualization, API/SDK | Reference for a later persistent VM backend |
| [klang-ai/agent-vm](https://github.com/klang-ai/agent-vm) | Windows guest lifecycle, UI Automation, desktop-session agent, screenshots, checkpoints | Reference for deeper guest control and interactive automation |
| [microsoft/playwright](https://github.com/microsoft/playwright) | Chromium, Firefox, WebKit, isolated contexts, tracing, screenshots, video | Use for web-project testing |
| [LocalSandBox/local-sandbox](https://github.com/LocalSandBox/local-sandbox) | Ephemeral Linux microVMs for isolated command execution | Not a native Windows desktop backend; useful only for future auxiliary Linux tasks |
| [bassdrum4/windowsappplayer](https://github.com/bassdrum4/windowsappplayer) | Wine + WebAssembly for limited browser-based Windows app compatibility | Do not use as the primary Windows engine; it cannot promise full Windows API compatibility |

## Findings that shaped this repository

1. A real Windows guest is necessary for credible EXE/MSI compatibility checks. A browser UI that imitates Windows is not a substitute for Win32, .NET, COM, services, drivers, registry, or native graphics behavior.
2. Windows Sandbox is a fast disposable first backend, but it is not a persistent VM and does not expose all of the lifecycle and snapshot controls of Hyper-V/QEMU.
3. A clean-machine test should not silently install missing runtimes. Dependency findings and any explicitly provisioned runtimes must be recorded separately so a provisioned pass is not mislabeled as a clean pass.
4. UI Automation trees are more useful for deterministic interaction than screenshot-only automation. Screenshots remain important evidence for visual defects.
5. Web testing belongs on a dedicated browser engine. Playwright provides multi-browser automation and trace artifacts rather than trying to route websites through a Windows guest.
6. Windows Sandbox is not a hardened malware-analysis guarantee. Keep network disabled by default and map only per-session input/output directories.

## Current implementation vs future work

Implemented now:
- Windows host readiness diagnostics.
- Disposable .wsb session generation for .exe and .msi.
- Read-only input share, separate writable artifact share, and disabled guest networking/clipboard/printer redirection.
- Guest-side app launch/install with timeout and exit status.
- Guest screenshots, UI Automation tree snapshots, application event collection, transcript, and JSON result.
- Playwright smoke-test harness for Chromium, Firefox, and WebKit.

Still required before production-grade use:
- Static dependency inspection for PE imports, .NET runtime requirements, WebView2 and packaged-app prerequisites.
- Explicit, verified runtime provisioning with clear clean-vs-provisioned report status.
- Guest UIA actions (click, invoke, set value, keyboard input) and semantic assertions.
- Installer/uninstaller change tracking, child-process tracking, and better crash-dump collection.
- Automated Windows-host integration tests, repeated-run cleanup tests, and supported Windows edition/architecture matrix.
- Optional persistent Hyper-V/QEMU backend, VM snapshots, and parallel isolated sessions.
