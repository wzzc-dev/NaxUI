# Windows P2: real UI Automation provider over the Nax a11y tree

## Summary

This branch upgrades the Windows native backend from MSAA-only accessibility to a
real `UIAutomationCore` fragment provider while keeping the existing MSAA
`IAccessible` path, D3D11/DXGI presentation, GDI/DIB fallback, IMM32 preedit,
click/keyboard/resize handling, and snapshots intact.

Base: `origin/main` `c9f871b8a1f51dac12f2c83116a9e4d8422751fa`
Branch: `naxui-win-uia-p2`

## What changed

- `native/win32.c` now dynamically loads `UIAutomationCore.dll` and implements
  hand-written COM vtables for `IRawElementProviderSimple`,
  `IRawElementProviderFragment`, `IRawElementProviderFragmentRoot`,
  `IInvokeProvider`, and `IValueProvider`.
- `WM_GETOBJECT` keeps `OBJID_CLIENT` on the existing MSAA `IAccessible` path and
  routes `UiaRootObjectId` (`-25`) through `UiaReturnRawElementProvider`.
- The UIA root exposes ControlType, Name, Value (where applicable),
  BoundingRectangle, IsEnabled, IsKeyboardFocusable, IsControlElement,
  IsContentElement, AutomationId, ClassName, FrameworkId (`NaxUI`), ProcessId,
  NativeWindowHandle (root only), and parent/children navigation.
- Actionable buttons implement InvokePattern by posting a real click at the
  element center. Textboxes, inputs, and progressbars expose a read-only
  ValuePattern; unsupported patterns return NULL instead of pretending support.
- `core/core.n` now publishes an `enabled` flag, progressbar values, and an
  `a11y_json_with_bounds` variant; `native/native.n` publishes bounds after every
  layout.
- Structure-changed events are raised when the a11y JSON is replaced.
- Added a real UIA client probe, `tests/smoke/native_uia_probe.ps1`, and wired it
  into `tests/smoke/native_smoke.ps1 -Interactive` (with `-RequireUIA`).
- CI and docs only assert build/static markers. CI does not run a real UIA tree or
  a real UIA client.

## Verified evidence

Host: `LAPTOP-9MQ4MLTN`, Windows 11 Pro `10.0.26300` x86_64.
Real GUI evidence came from Console Session 1, not a CI service session.

Toolchain: Nax `v0.7.4`, tag `weekly.2026.49`, commit
`ec02d4607d78cb9099b9c92d40aa69c2ace251dc`; Zig `0.14.1`; MSYS2 UCRT64.

Commands and results:

- `scripts/test-nax.ps1`: core `41/41`, alignment `9/9`.
- `scripts/build-native.ps1`: produced `native_counter.exe`, 1,606,656 bytes.
- `tests/smoke/native_smoke.ps1` (headless): `SUMMARY PASS`, snapshot
  `480x620`, 1,191,178 bytes; UIA markers pass and the real UIA tree is
  explicitly SKIP.
- `tests/smoke/native_smoke.ps1 -Interactive -RequireD3D -RequireUIA` in
  Session 1: `SUMMARY PASS` for D3D11 first frame, keyboard, IME
  preedit/commit, UIA, MSAA, raw click, resize, and `WM_CLOSE`.
- `tests/smoke/native_uia_probe.ps1 -DriveInput -RequireUIA`: exit code 0.

UIA probe output (`build-win/smoke/gui/uia_probe.log`):

```text
uia root framework=<NaxUI> class=<NaxUIWin32> name=<NaxUI Native Counter [windows-d3d11]> controlType=<ControlType.Window>
uia root children=8
PASS uia root children=8 (>=8)
  [0] type=<ControlType.Text> name=<NaxUI · Native> rect=103,137 221x42
  [1] type=<ControlType.Text> name=<windows-d3d11 原生窗口，支持 IME、选区与鼠标光标。> rect=103,195 365x19
  [2] type=<ControlType.Group> name=<group> rect=103,230 207x226
  [3] type=<ControlType.Edit> name=<NaxUI你好> rect=103,472 260x44
  [4] type=<ControlType.Edit> name=<备注（支持多行、Ctrl+C/X/V）> rect=103,532 260x66
  [5] type=<ControlType.Text> name=<你好，NaxUI你好！> rect=103,614 124x19
  [6] type=<ControlType.Text> name=<进度> rect=103,649 26x18
  [7] type=<ControlType.ProgressBar> name=<progressbar> rect=103,683 376x10
PASS uia textbox Edit present count=2
PASS uia ProgressBar present count=1
PASS uia +1 button present rect=178,352 40x42
PASS uia textbox ValuePattern=<NaxUI你好> codepoints=004E00610078005500494F60597D
uia counter before=<12>
PASS uia +1 InvokePattern.Invoke returned
PASS uia InvokePattern counter 12 -> 13
```

MSAA remains green:

```text
PASS msaa root children=8 textbox(42)=2 progressbar(48)=1
PASS msaa value after ime commit=<NaxUI你好>
```

## Remaining limitations

- No TextPattern/TextRange, Selection, Toggle, or RangeValue patterns.
- No screen-reader end-to-end verification, including no SR verification of the
  structure-changed events.
- UIA `Invoke` posts synthetic mouse messages; it is not an AutomationPeer.
- ValuePattern is read-only.
- UIA bounds are layout rectangles, not per-glyph or per-text-line rectangles.
- CI only checks build/static markers and does not exercise a real UIA tree.

## PR status

PR #13 is open for branch `naxui-win-uia-p2` against `main`; force-pushing the
rebased branch updates that PR automatically. No `gh` CLI or GitHub token was
available on the evidence host, so this file was not used to edit the PR
description. Do not merge without review.
