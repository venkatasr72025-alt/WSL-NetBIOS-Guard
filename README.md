# WSL NetBIOS Guard

[![PowerShell tests](https://github.com/venkatasr72025-alt/WSL-NetBIOS-Guard/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/venkatasr72025-alt/WSL-NetBIOS-Guard/actions/workflows/tests.yml)
[![Latest release](https://img.shields.io/github/v/release/venkatasr72025-alt/WSL-NetBIOS-Guard)](https://github.com/venkatasr72025-alt/WSL-NetBIOS-Guard/releases/latest)
[![MIT license](https://img.shields.io/github/license/venkatasr72025-alt/WSL-NetBIOS-Guard)](LICENSE)
![Windows 11](https://img.shields.io/badge/Windows-11-0078D4)
![Windows PowerShell 5.1](https://img.shields.io/badge/Windows%20PowerShell-5.1-006E68)

Check which Windows interfaces have TCP or UDP bindings on ports **137, 138 and 139**. Disable NetBIOS over TCP/IP on the WSL 2 virtual Ethernet adapter once, or install a scheduled task to reapply the setting when Windows recreates the adapter.

[Download the latest release](https://github.com/venkatasr72025-alt/WSL-NetBIOS-Guard/releases/latest) · [Run the GUI](#run) · [Review the recovery test](#full-adapter-recreation-test)

**Windows can temporarily bind NetBIOS ports during adapter recreation.** In one full recreation test, UDP 137, UDP 138 and TCP 139 stayed bound for about **116 seconds** in total. The saved setting showed Disabled while the sockets were still bound. The task waits for WSL and Docker to appear idle before refreshing the adapter. Active workloads can delay recovery indefinitely. Keep appropriate inbound firewall rules in place. Guard does not change firewall policy or guarantee uninterrupted closure.

## Screenshots

| Read-only check | Administrator view |
| --- | --- |
| [![Read-only check showing no TCP listeners or UDP bindings](docs/screenshots/read-only.png)](docs/screenshots/read-only.png) | [![Administrator view showing three live bindings despite the saved Disabled setting](docs/screenshots/bindings.png)](docs/screenshots/bindings.png) |
| Check all Windows interfaces without changing settings. | See which sockets remain bound while WSL or Docker is active. |

The screenshots use sample data. Select either image to view it at full size.

## Run

Download the [release ZIP and SHA-256 checksum](https://github.com/venkatasr72025-alt/WSL-NetBIOS-Guard/releases/tag/v1.0.0) into the same folder. Open PowerShell there and verify the download.

```powershell
$zip = 'WSL-NetBIOS-Guard-v1.0.0.zip'
$expected = (Get-Content -LiteralPath "$zip.sha256" -ErrorAction Stop).Split(' ')[0]
if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256 -ErrorAction Stop).Hash -ne $expected) {
    throw 'Checksum mismatch. Do not run the script.'
}
```

Extract the ZIP. Review the unsigned script before granting administrator access. Open Windows PowerShell in the folder containing the script and run

```powershell
powershell.exe -NoProfile -STA -File .\WSL-NetBIOS.ps1
```

Follow your organization's script execution policy. If a trusted download is blocked by Windows, review its file Properties before unblocking it. No external modules are required.

1. Start with **Check again**. Record the adapter ID and original setting for rollback. The report contains local identifiers and may include IP addresses. Review before sharing.
2. Choose **Open as administrator** to open a separate elevated window. **Apply once** sets the adapter's NetbiosOptions DWORD to 2. If a refresh is deferred, use Apply again when idle.
3. For persistence, **Install automatic task** applies immediately and registers or replaces the recognized WSL-NetBIOS-Hardening task. It runs an embedded PowerShell command as SYSTEM at boot, after matching Hyper-V switch events and every five minutes. The downloaded file can then be moved. Reinstall to update the embedded code.
4. Recheck after the task finishes. Result 0 can include deferral or an absent adapter. Inspect the actual bindings. A lingering WSL VM or Docker Desktop process may postpone refresh indefinitely.

## Scope and rollback

Only one matching virtual Hyper-V adapter named `vEthernet (WSL)` or `vEthernet (WSL (Hyper-V firewall))` is supported. Renamed adapters, localized descriptions and other network modes may not match. With no match the task waits for a later run. Multiple matches stop the change.

The tool only requests a restart for a System-owned TCP 139 or UDP 137/138 binding on the adapter's IPv4 address. It checks process names and adapter identity again after a short delay. Activity detection is best effort. A workload starting at the same time could briefly lose connectivity. Avoid automatic mode if that risk is unacceptable. The script leaves firewall rules, other adapters, Docker settings and WSL distributions alone.

**Remove task** stops future checks and preserves the current setting. To restore the original value on the same adapter, open `ncpa.cpl`, select the adapter's Properties, then Internet Protocol Version 4, Properties, Advanced, WINS. Restore Default (0), Enable (1) or Disable (2) as recorded. Restart the adapter only during a maintenance window. Removing the task does not restore a previous task definition.

## Full adapter recreation test

On 31 December 2026, a Windows 11 host running WSL 2 and Docker Desktop passed the automatic recovery test. The test removed the idle WSL virtual network, confirmed the old adapter disappeared, then started Debian to create a new adapter. Its interface GUID changed. The installed task handled recovery without a manual refresh.

| Local time | Observation |
| --- | --- |
| 11:42:45 | Recreation began with no local TCP listeners or UDP bindings on ports 137 through 139. |
| 11:42:53 | The event-triggered task started. The new adapter's NetbiosOptions changed from 0 to 2 while Debian was active. The three System-owned sockets remained bound. |
| 11:44:29 | The WSL VM and relay had exited. No monitored workload processes remained. |
| 11:44:41 | The scheduled retry started automatically. |
| 11:44:47 | All three bindings cleared, about 18 seconds after the host appeared idle. The adapter came back up with the same new GUID. |
| 11:45:46 | The final check after Docker shutdown found no TCP listeners or UDP bindings on any of the three ports. |

Debian DNS resolution succeeded before and during Docker startup. The local Docker Engine (29.9.3) responded and listed its networks. All seven containers remained stopped with restart policy `no`. The ports were also clear while Debian and Docker ran together.

The 116-second interval ran from the first observed binding to clearance. Recovery can take longer on other runs. The test checked local sockets and confirmed inbound block rules before recreation. It did not test external reachability, running containers or continuity of long-lived connections.

## Verify your installation

Run these read-only checks from the extracted folder.

```powershell
.\WSL-NetBIOS.ps1 -Mode Check
.\tests\Guard.Tests.ps1
```

The tests simulate adapters, processes, registry access and sockets. Before deploying broadly, test adapter recreation on a disposable host. Check live bindings during creation and after the first idle retry, then verify WSL DNS and your local Docker engine. The utility never deletes a network to trigger a test.

Microsoft references include [NetbiosOptions](https://learn.microsoft.com/en-us/windows-hardware/customize/desktop/unattend/microsoft-windows-netbt-interfaces-interface-netbiosoptions) and [Restart-NetAdapter](https://learn.microsoft.com/en-us/powershell/module/netadapter/restart-netadapter).

## License

[MIT License](LICENSE)

<!-- Temporary pull request trigger check. -->
