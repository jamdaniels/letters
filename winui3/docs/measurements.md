# Letters (WinUI 3): size, memory and start-up measurements

Measured on 2026-12-16 on a Windows 11 ARM64 VM (10.0.26300) at 200 % scaling (192 DPI). The code is the final
source after change requests 1–5 plus the test-pass fixes. Both builds were rebuilt from that source just before
measuring.

- **AOT** = `build.ps1` → `dist\`: Native AOT, self-contained, trimmed, with the size settings.
- **Plain** = `build.ps1 -Plain` → `dist-plain\`: JIT, framework-dependent .NET, the full self-contained Windows
  App SDK package and no size settings. It is there only for comparison.
- **Baseline** = the AOT build before change request 1, which still had the sidebar / NavigationView. It was
  measured in test pass #1: fresh session, idle 6 s, 3 runs.

## Method

- **Memory:** taken with `Get-Process`: `PrivateMemorySize64` (Private Bytes), `WorkingSet64` (WS) and
  `PeakWorkingSet64` (Peak WS). Private WS is `Win32_PerfFormattedData_PerfProc_Process.WorkingSetPrivate`.
  Each scenario ran 3 times, each in a new process, and each column is the median of those 3 runs. Every run ended
  with a normal close (`CloseMainWindow`).
- **(a) Idle, fresh session:** no session file; started, then idle for 6 s.
- **(b) 3 tabs visited:** `seed.ps1 -KB 4` writes a session with 3 tabs of about 4 KB of prose each. Start, wait
  1 s, press Ctrl+2, Ctrl+3, Ctrl+1 (0.8 s apart), then idle for 6 s.
- **(c) Stress:** (b), then type about 3.5 s of text with SendInput, 6 × (scroll the wheel down 10 notches, then up
  10), then 20 `SetWindowPos` resizes between 1200–1800 × 700–1120 px, 120 ms apart. The figures were read 2 s
  later; the Peak WS column is the one that matters.
- **pertab:** scenario (b) on AOT with the environment variable `LETTERS_EDITOR=pertab`, which gives each tab its
  own TextBox instead of one shared TextBox.
- **Cold start:** `Start-Process`, then poll `MainWindowHandle` every 10 ms until it is not 0. Fresh session,
  5 runs, median.
- **Size:** `Letters.exe` size and the sum of all files in the folder. Zip = `Compress-Archive -CompressionLevel
  Optimal` of the folder contents.

## Size

| | AOT `dist` | Plain `dist-plain` | Baseline (sidebar, AOT) | AOT vs baseline |
|---|---:|---:|---:|---:|
| Letters.exe | 5,975,552 B (5.70 MB) | 291,840 B (0.28 MB) | 6,073,856 B (5.79 MB) | −98,304 B (−1.6 %) |
| Folder | 66,804,444 B (63.71 MB) | 173,686,142 B (165.64 MB) | 66,901,180 B (63.80 MB) | −96,736 B (−0.14 %) |
| Zipped (Optimal) | 22,050,003 B (21.03 MB) | 58,438,899 B (55.73 MB) | not measured | – |
| Files | 34 | 327 | 34 | 0 |

10 largest files, AOT `dist`:

| File | Bytes |
|---|---:|
| Microsoft.ui.xaml.dll | 16,896,312 |
| Microsoft.UI.Xaml.Controls.dll | 10,092,344 |
| Letters.exe | 5,975,552 |
| dcompi.dll | 4,126,528 |
| dwmcorei.dll | 3,598,120 |
| WinUIEdit.dll | 3,454,304 |
| Microsoft.WindowsAppRuntime.dll | 3,109,176 |
| DwmSceneI.dll | 3,018,016 |
| Letters.pri | 2,372,288 |
| Microsoft.UI.Xaml.Controls.pri | 2,278,344 |

10 largest files, plain `dist-plain`:

| File | Bytes |
|---|---:|
| Microsoft.Windows.SDK.NET.dll | 26,341,408 |
| onnxruntime.dll | 23,882,136 |
| DirectML.dll | 18,616,984 |
| Microsoft.ui.xaml.dll | 16,896,312 |
| Microsoft.UI.Xaml.Controls.dll | 10,092,344 |
| Microsoft.WinUI.dll | 7,336,800 |
| Microsoft.Windows.Search.dll | 4,382,496 |
| Microsoft.Asg.SemanticIndex.AiFabric.Compatibility.dll | 4,135,736 |
| dcompi.dll | 4,126,528 |
| dwmcorei.dll | 3,598,120 |

## Memory (MB, median of 3)

| Scenario | Private Bytes | Private WS | WS | Peak WS |
|---|---:|---:|---:|---:|
| AOT (a) idle, fresh | 49.3 | 17.4 | 120.5 | 129.9 |
| AOT (b) 3 tabs visited | 79.5 | 20.0 | 156.0 | 164.9 |
| AOT (c) stress | 86.7 | 22.0 | 166.0 | **194.3** |
| AOT (b) pertab | 79.8 | 21.6 | 156.6 | 166.0 |
| Plain (a) idle, fresh | 56.5 | 23.4 | 157.7 | 169.0 |
| Plain (b) 3 tabs visited | 86.3 | 26.3 | 193.8 | 202.8 |
| Plain (c) stress | 92.7 | 27.2 | 203.4 | **232.5** |

AOT (a) compared with the sidebar baseline (Private Bytes ~52.1, Private WS ~20.3, WS ~128.3):

- Private Bytes: −2.8 MB (−5 %)
- Private WS: −2.9 MB (−14 %)
- WS: −7.8 MB (−6 %)

AOT compared with plain: in (a) Private Bytes are 7.2 MB lower and WS is 37.2 MB lower; in (c) Peak WS is 38.2 MB
lower.

**Shared vs per-tab TextBox (b):** per-tab costs +1.6 MB Private WS, +0.3 MB Private Bytes and +0.6 MB WS with
3 tabs. In exchange it keeps each tab's undo history: tested on AOT, typing "UNDOME", then Ctrl+2, Ctrl+1, Ctrl+Z
removed the text in per-tab mode. In the default shared mode, Ctrl+Z after the same switch did nothing, so undo
history is lost on a tab switch.

Raw runs (Private Bytes / Private WS / WS / Peak WS, MB):

```
AOT a idle fresh       49.3/17.4/120.5/129.7  49.3/17.4/120.5/129.9  48.5/17.4/121.0/130.3
AOT b 3 tabs visited   79.5/20.0/156.0/164.9  78.7/20.0/155.4/164.2  79.7/20.1/156.1/165.0
AOT c stress           86.8/22.1/166.8/193.2  84.3/22.0/163.6/194.6  86.7/21.8/166.0/194.3
AOT b pertab           79.8/21.6/156.6/174.1  79.2/21.7/157.0/166.0  79.8/21.6/155.9/165.0
Plain a idle fresh     56.5/23.4/157.7/169.0  56.5/23.4/157.7/169.0  55.6/22.7/155.7/167.4
Plain b 3 tabs         88.0/26.5/193.7/202.8  86.1/26.1/193.8/202.5  86.3/26.3/194.0/203.0
Plain c stress         92.7/27.4/204.2/230.7  90.0/27.2/201.3/233.0  92.7/26.7/203.4/232.5
```

## Cold start to first window

| Build | Runs (ms) | Median |
|---|---|---:|
| AOT | 110, 140, 139, 124, 138 | **138 ms** |
| Plain | 215, 220, 204, 206, 205 | **206 ms** |
| Baseline (sidebar, AOT) | 102–148 | – |

The AOT start-up time is unchanged within the noise of the measurement. Plain is about 68 ms slower.

## Notes

- Removing the NavigationView sidebar (change request 1) made the AOT build slightly smaller: −96 KB in the folder
  and −98 KB in the exe. At idle it uses less memory: −2.8 MB Private Bytes, −2.9 MB Private WS and −7.8 MB WS.
- The plain build ships the whole self-contained Windows App SDK package, including the AI and ML runtimes
  (onnxruntime, DirectML, SemanticIndex). Its folder is 2.6 × the size of the AOT folder and its zip is 2.65 × the
  size of the AOT zip.
- Scripts: `measure.ps1`, `seed.ps1`, `h.ps1` and `lt.ps1` are in the test agent's scratchpad. They are not part of
  the repository.
