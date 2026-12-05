# NaxUI Windows UIA P3 — verified evidence report

This report records evidence captured on the Windows evidence host
`chuang@10.213.20.245` (`LAPTOP-9MQ4MLTN`, Windows 11 `10.0.26300`, x86_64).
The Orca worker runs in Session 0; every GUI/UIA/MSAA/screen-reader result below
came from the real Console **Session 1** desktop via
`tests/smoke/session1_exec.ps1`, not from a CI service session.

Toolchain: Nax `weekly.2026.49` (`ec02d46`), Zig `0.14.1`, MSYS2 UCRT64, Windows
SDK. Branch `wzzc-dev/naxui-win-uia-p3`, base `origin/main`
`a03fafccda5c0884c5b996abbed8377151510556`.

The shared `nu_set_a11y_selection` call now has matching no-op definitions in
`native/shim.c`, `native/macos.m`, and `native/portable.c`; the real selection
implementation remains in `native/win32.c`. This removes the Linux/macOS link
errors without changing the Windows provider behavior.

## Build and Nax suites (Session 0)

| Command | Result |
| --- | --- |
| `scripts/build-native.ps1` | exit 0, `native_counter.exe` 1,704,448 bytes |
| `nax test tests/tests.n` | exit 0, `All 41 tests passed.` |
| `nax test tests/alignment/alignment.n` | exit 0, `All 9 tests passed.` |
| `native_smoke.ps1` (headless) | exit 0, `SUMMARY PASS`, snapshot 480×620, 1,191,178 bytes |

Headless markers include `windows-d3d11`, `windows-d3d11-warp`,
`windows-win32-gdi`, `windows-uia`, `UiaReturnRawElementProvider`,
`UIAutomationCore.dll`, the new `ITextProvider`/`ITextRangeProvider`/
`IToggleProvider`/`IRangeValueProvider`/`UiaRaiseAutomationEvent` markers, and
`no GDI fallback`. The headless log explicitly `SKIP`s GUI/IME/MSAA/UIA because
there is no desktop.

## Session 1 interactive smoke (real GUI)

`native_smoke.ps1 -Interactive -RequireD3D -RequireUIA` → exit 0,
`SUMMARY PASS`:

```text
PASS gui render 502x676 colors=...
PASS gui client screenshot 480x620
PASS gui keyboard changed framebuffer
PASS ime preedit rendered marked text
PASS ime commit rendered text
PASS uia tree/value/invoke verified
PASS uia events Invoke/Text/Selection/Structure/PropertyChanged verified
PASS gui click changed framebuffer
PASS msaa root children=9 textbox(42)=2 progressbar(48)=1
PASS msaa value after ime commit=<NaxUI你好Nax>
PASS gui resize 620x420 repainted
PASS gui WM_CLOSE exited the event loop
SUMMARY PASS
```

The MSAA assertion checks that the IME-committed text `你好` is present in the
textbox value; the UIA event client intentionally types extra `Nax` characters
to drive text/selection events, so the value is `NaxUI你好Nax`.

## UIA probe (Session 1)

`tests/smoke/native_uia_probe.ps1 -Hwnd <live> -ExpectCommitted -RequireUIA` →
exit 0. Full transcript: `evidence/uia_probe.transcript.txt`.

```text
PASS uia root children=8 (>=8)
PASS uia textbox Edit present count=2
PASS uia ProgressBar present count=1
PASS uia textbox ValuePattern=<NaxUI你好>
PASS uia TextPattern DocumentRange.GetText=<NaxUI你好> matches ValuePattern
PASS uia TextPattern SupportedTextSelection=Single
PASS uia TextPattern Move(Document,+1) collapsed document range
PASS uia TextPattern ExpandToEnclosingUnit(Document) restored full text
PASS uia TextPattern GetSelection count=1
PASS uia TextPattern multiline text=<ab\ncd>
PASS uia TextPattern line endpoint navigation covered first line
PASS uia TextPattern character endpoint navigation selected cd
PASS uia TogglePattern present state=<Off>
PASS uia TogglePattern Off -> On
PASS uia RangeValuePattern min=0 max=100 value=25
PASS uia RangeValuePattern SetValue(70) applied value=70
PASS uia ProgressBar ValuePattern follows SetValue=<70>
PASS uia +1 InvokePattern.Invoke returned
PASS uia InvokePattern counter 12 -> 13
```

## UIA event client (Session 1)

`tests/smoke/native_uia_events.ps1 -Hwnd <live> -RequireEvents` → exit 0. Full
transcript: `evidence/uia_events.transcript.txt`.

Recorded event kinds/counts (all six required kinds present):

```text
EVENT AutomationElementIdentifiers.NameProperty count=7
EVENT InvokePatternIdentifiers.InvokedEvent count=1
EVENT RangeValuePatternIdentifiers.ValueProperty count=2
EVENT StructureChanged:ChildRemoved count=1
EVENT StructureChanged:ChildrenInvalidated count=2
EVENT TextPatternIdentifiers.TextChangedEvent count=3
EVENT TextPatternIdentifiers.TextSelectionChangedEvent count=5
EVENT TogglePatternIdentifiers.ToggleStateProperty count=4
EVENT ValuePatternIdentifiers.ValueProperty count=3
```

The client registered against a live `NaxUIWin32` window, drove `WM_CHAR` text
input, `RangeValuePattern.SetValue(63)`, `InvokePattern.Invoke` on `+1`,
`TogglePattern.Toggle` on the checkbox, a `TextRange.Select()`, and a window
resize while pumping the UIA message queue.

## Screen reader (NVDA) — honest fail-closed blocker

NVDA `2026.3` (`C:\Program Files\NVDA\nvda.exe`) really starts in Session 1 with
an isolated `--config-path`, `--log-file`, `--log-level 10`, and
`--disable-addons`; the Speech Viewer opens and `nvda.log` records real speech.

`tests/smoke/nvda_sr_e2e.ps1` exits **1** and records this blocker; it never
claims screen-reader E2E:

```text
BLOCKER NVDA did not announce the textbox name/value: its report-focus
(NVDA+Tab) still described the top-level window as focused, so this NVDA build
does not track the fragment FocusChanged event that a standard UIA client does
receive.
```

Evidence:

- `evidence/nvda_sr.transcript.txt` — script transcript.
- `evidence/nvda-e2e/nvda.log` — NVDA log; speech lines:
  `'NaxUI Native Counter [windows-d3d11]'` and
  `'NaxUI Native Counter [windows-d3d11]', '未知', '已聚焦'`.
- `evidence/diag_focus.transcript.txt` — a standard UIA focus-changed handler
  receives `FOCUSEVENT ControlType.Edit|你的名字` after clicking the textbox,
  proving the provider raises the event correctly and the gap is NVDA-side.

The reproducible manual NVDA runbook is in `docs/windows-bringup.md` (§6.4). The
UIA event client above is the automated fallback.
