# PC Performance Monitor

A portable Windows desktop performance monitor with an automotive instrument-cluster design. Built with Windows PowerShell, C#, and Windows Forms, with no additional runtime packages to install.

## Features

- Animated CPU, GPU, and memory gauges.
- Memory usage and GPU video-memory readouts.
- Live download and upload rates across active network adapters.
- Available system thermal-zone and NVIDIA GPU temperature readings.
- High-load, memory, temperature, and battery-power indicators.
- A local 24-hour clock, resizable dashboard, and system-tray controls.
- Always-on-top, position locking, and opacity controls.
- Optional startup at sign-in for the current user.

## Requirements

- Windows 10 or Windows 11 with Windows PowerShell 5.1 and Windows Forms.
- NVIDIA GPU details use `nvidia-smi.exe` when available on PATH.
- No administrator privileges are required for normal use.

## Getting started

Download this repository as a ZIP and extract it to a permanent folder. Double-click **Launch.cmd**. Keep all application files together.

Alternatively, run from Windows PowerShell:

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\PerformanceMonitor.ps1
```

Add `-StartHidden` to begin in the system tray. The launcher's execution-policy setting applies only to its PowerShell process.

## Controls

| Action | Result |
| --- | --- |
| Drag the top bar | Move the dashboard |
| Drag a window edge or lower-right corner | Resize the dashboard |
| Click the close button | Hide the dashboard |
| Double-click the tray icon | Show or hide the dashboard |
| Right-click the tray icon | Set opacity, lock position and size, toggle always-on-top, or exit |
| Hover over an indicator | Read its meaning and threshold |

To run at sign-in, double-click **Enable-Startup.cmd**. To remove this version's startup shortcut, double-click **Disable-Startup.cmd**. Re-enable startup after moving the folder. If upgrading from an older version, disable its startup entry using that version's script first.

## Sensor limitations

Sampling runs in the background with a target interval of about 500 ms; slow providers can increase the interval. Missing readings appear as an em dash or an unavailable label.

ACPI thermal zones are firmware-dependent and are **not a reliable CPU core-temperature measurement**. The dashboard's CPU temperature needle uses the highest valid exposed ACPI reading as an approximation. Many computers expose no such reading.

NVIDIA readings use the first GPU returned by `nvidia-smi`. Other GPUs use Windows performance counters, which may be unavailable on some systems or localized Windows installations. The fallback sums 3D engine utilization and dedicated memory across adapters, clamps utilization to 100%, and uses the largest reported adapter capacity; it is an approximate aggregate rather than a per-GPU measurement. `Win32_VideoController.AdapterRAM` may not accurately report modern GPU capacities. Generic GPU temperature is unavailable.

Network totals include active non-loopback adapters; VPN and virtual adapters may cause traffic to be counted more than once.

## Project layout

- `PerformanceMonitor.ps1`: desktop UI, embedded C# rendering, and background sampling.
- `Launch.cmd`: console-hidden launcher.
- `Set-Startup.ps1`: current-user startup shortcut management.
- `Enable-Startup.cmd` / `Disable-Startup.cmd`: startup helpers.

The application reads local system counters and does not upload telemetry.
