# Windows P3: real UIA TextPattern, Toggle, RangeValue, and events

## Summary

This branch extends the Windows native backend's real `UIAutomationCore`
fragment provider beyond the P2 baseline (Invoke + read-only Value) with:

- a real `ITextProvider` + `ITextRangeProvider` for the textbox/edit controls
  (document range, `GetText`, character/line/document navigation,
  `ExpandToEnclosingUnit`, and real selection ranges),
- a real `IToggleProvider` for the checkbox,
- a real `IRangeValueProvider` for the progressbar (`min`/`max`/`value` and
  `SetValue`),
- real UIA events: `StructureChanged` on a11y-tree changes, property-changed for
  name/value/toggle/range, `Invoke` on button activation, and text
  changed/selection changed events.

MSAA `IAccessible`, D3D11/DXGI flip-model present with GDI fallback, IMM32
preedit, click/keyboard/resize, and PNG snapshots are preserved.

Base: `origin/main` `a03fafccda5c0884c5b996abbed8377151510556`
Branch: `wzzc-dev/naxui-win-uia-p3`

## What changed

- `native/win32.c`: hand-written COM vtables for `ITextProvider`,
  `ITextRangeProvider`, `IToggleProvider`, and `IRangeValueProvider`, wired
  through `GetPatternProvider` only for controls that can honestly support them.
  Unsupported controls still return `NULL`/`UIA_PATTERN_NOT_SUPPORTED`.
- `native/win32.c`: `UiaRaiseAutomationEvent` / `UiaRaiseStructureChangedEvent`
  are used to raise `UIA_AutomationFocusChangedEventId`,
  `UIA_Invoke_InvokedEventId`, `UIA_Text_TextChangedEventId`,
  `UIA_Text_TextSelectionChangedEventId`, `UIA_StructureChangedEventId`
  (`ChildrenInvalidated`/`ChildRemoved`), and property-changed events for
  Name, Value, ToggleState, and RangeValue.
- `core/core.n`: the a11y model now carries `checked`, `rangeValue`, `min`, and
  `max`; adds the `range_value` event and `on_range` handler so
  `RangeValuePattern.SetValue` can drive the progressbar honestly.
- `examples/native_counter/native_counter.n`: the sample progressbar is now a
  controlled signal with `on_range`, the checkbox is a real toggle that appends
  a `状态：已完成` node (so the tree changes), and the first textbox keeps the
  IME-committed value used by the probes.
- `native/native.n`: forwards focus/anchor/caret to `nu_set_a11y_selection`
  every loop so `ITextRangeProvider.GetSelection` and focus events reflect the
  app's real selection model.
- `native/shim.c`, `native/macos.m`, `native/portable.c`: no-op
  `nu_set_a11y_selection` hooks for backends without a text selection model, so
  the shared Nax call links on Linux, macOS, and portable while `native/win32.c`
  keeps the real implementation.
- `tests/smoke/native_uia_probe.ps1`: asserts `TextPattern` document range,
  `SupportedTextSelection`, document/line/character navigation, multiline text,
  `GetSelection`, `TogglePattern` Off→On, and `RangeValuePattern`
  min/max/value + `SetValue`.
- `tests/smoke/native_uia_events.ps1` (new): a real UIA client using
  `UIAutomationClient`/`UIAutomationTypes` that subscribes to Invoke, TextChanged,
  TextSelectionChanged, StructureChanged, and property-changed events, drives
  input/click/toggle/range/selection/resize, and prints event kinds/counts.
- `tests/smoke/nvda_sr_e2e.ps1` (new): a real, fail-closed NVDA attempt in
  Session 1. It starts NVDA with an isolated config, captures Speech Viewer /
  `nvda.log`, and refuses to claim success when it cannot verify spoken output.
- `.github/workflows/windows.yml`: static marker checks for the new patterns and
  event APIs. CI still does **not** run a real UIA tree, UIA event client, or
  screen reader.
- `docs/windows-bringup.md`, `README.md`: pattern/event details, honest limits,
  and a reproducible manual NVDA runbook.

## Verified evidence (real Session 1 GUI, not CI)

Host: `LAPTOP-9MQ4MLTN` (Windows 11 `10.0.26300`), worker in Session 0, real GUI
evidence from Console **Session 1**. Toolchain: Nax `weekly.2026.49`
(`ec02d46`), Zig `0.14.1`, MSYS2 UCRT64.

- Nax core tests: `All 41 tests passed.`
- Alignment tests: `All 9 tests passed.`
- `scripts/build-native.ps1`: produced `native_counter.exe` (**1,704,448 bytes**).
- `tests/smoke/native_smoke.ps1` (headless): `SUMMARY PASS`, snapshot 480×620,
  1,191,178 bytes, all D3D11/GDI/UIA markers and fail-closed diagnostics.
- `tests/smoke/native_smoke.ps1 -Interactive -RequireD3D -RequireUIA`
  (Session 1): `SUMMARY PASS` for D3D11 first frame, keyboard, IME
  preedit/commit, MSAA (`children=9 textbox(42)=2 progressbar(48)=1`), the UIA
  probe, the UIA event client, raw click, resize, and `WM_CLOSE`.
- `native_uia_probe.ps1` (Session 1): exit 0; TextPattern/Toggle/RangeValue
  assertions all pass.
- `native_uia_events.ps1` (Session 1): exit 0; observed event kinds:
  `NameProperty`×7, `InvokePatternIdentifiers.InvokedEvent`×1,
  `RangeValuePatternIdentifiers.ValueProperty`×2,
  `StructureChanged:ChildRemoved`×1, `StructureChanged:ChildrenInvalidated`×2,
  `TextPatternIdentifiers.TextChangedEvent`×3,
  `TextPatternIdentifiers.TextSelectionChangedEvent`×5,
  `TogglePatternIdentifiers.ToggleStateProperty`×4,
  `ValuePatternIdentifiers.ValueProperty`×3.

Key probe output (`evidence/uia_probe.transcript.txt`):

```text
PASS uia textbox ValuePattern=<NaxUI你好>
PASS uia TextPattern DocumentRange.GetText=<NaxUI你好> matches ValuePattern
PASS uia TextPattern SupportedTextSelection=Single
PASS uia TextPattern Move(Document,+1) collapsed document range
PASS uia TextPattern ExpandToEnclosingUnit(Document) restored full text
PASS uia TextPattern GetSelection count=1
PASS uia TextPattern multiline text=<ab\ncd>
PASS uia TogglePattern present state=<Off>
PASS uia TogglePattern Off -> On
PASS uia RangeValuePattern min=0 max=100 value=25
PASS uia RangeValuePattern SetValue(70) applied value=70
PASS uia ProgressBar ValuePattern follows SetValue=<70>
```

## Screen-reader E2E status (honest)

NVDA `2026.3` is installed and really launches in Session 1 with an isolated
config; it speaks the window title and responds to `NVDA+Tab`. It does **not**
announce the focused textbox/edit: `NVDA+Tab` reports
`'NaxUI Native Counter [windows-d3d11]', '未知', '已聚焦'` (the top-level window),
not `你的名字`. A standard UIA client does receive the provider's
`FocusChanged` event (`evidence/diag_focus.transcript.txt`:
`FOCUSEVENT ControlType.Edit|你的名字`), so the provider is correct and this is
an NVDA-side limitation with this fragment build. The attempt is
**fail-closed**: `tests/smoke/nvda_sr_e2e.ps1` records the exact blocker and
exits 1; it never claims screen-reader E2E. The automated fallback is the real
UIA event client above. A reproducible manual NVDA runbook is in
`docs/windows-bringup.md`.

## Remaining limitations

- TextPattern has no word/paragraph units and no multi-selection; selection is a
  single range from the app's focus/anchor/caret model.
- `RangeValue.SetValue` is asynchronous (posts `WM_APP` range event) and the
  sample clamps to `0..100`.
- `ValuePattern` remains read-only; only `IRangeValueProvider.SetValue` mutates
  the progressbar.
- UIA bounds are layout rectangles converted to screen coordinates, not
  per-glyph or per-line rectangles.
- `Invoke` posts a synthetic click at the element center; it is not an
  AutomationPeer.
- CI only checks static markers and does not exercise a real UIA tree, events,
  or a screen reader.
- NVDA unattended control speech is not automated (blocker above); the UIA
  event client is the automated fallback.

## PR status

Branch `wzzc-dev/naxui-win-uia-p3` was pushed; the pushed SHA and this file's
path are reported to the coordinator. No `gh` CLI or GitHub token was available
on the evidence host, so the coordinator should open the PR. Do not merge
without review.
