# macOS VoiceOver overlay accessibility evidence (2026-12-09)

This directory is the post-fix audit for the native `overlays_smoke` example.
It covers the modal, anchored popover, keyboard popover path, and toast live
region. It is not a full VoiceOver matrix and does not claim Safari/Web
VoiceOver, Linux Orca, segmented controls, or other macOS/VoiceOver versions.

The primary speech evidence is VoiceOver's actual `last phrase` captured
through `osascript`. Public AX dumps are supporting assertions and are never
treated as a replacement for speech.

## Environment

```text
host_model=Mac16,10
chip=Apple M4
os=macOS 26.3
os_build=25D125
kernel=Darwin 25.3.0 arm64
session=Aqua (current logged-in user)
voiceover_version=10
voiceover_build=993
```

The audit used System Events key codes for Tab/Shift-Tab/Enter/Escape,
external `AXUIElementCopyAttributeValue`/`AXUIElementCopyAttributeValues`
queries, public focused-element checks, and VoiceOver `last phrase`.

## Commands

```sh
NAX_ROOT=/Volumes/Data/Code/NaxUI/.toolchain/nax-src \
  ./scripts/test-nax-macos.sh
NAX_ROOT=/Volumes/Data/Code/NaxUI/.toolchain/nax-src \
  ./scripts/build-native-macos.sh
NAXUI_SMOKE_OUTDIR="$PWD/build-macos/smoke/overlays-clean-2" \
  ./tests/smoke/overlays_macos_smoke.sh
NAX_ROOT=/Volumes/Data/Code/NaxUI/.toolchain/nax-src \
  ./scripts/test-web-e2e.sh
NAX_ROOT=/Volumes/Data/Code/NaxUI/.toolchain/nax-src \
  ./tests/smoke/web_smoke.sh
./tests/smoke/voiceover_macos_overlay_ax.sh
```

Measured local results:

- `tests/overlays/overlays.n`: **19/19**; all Nax suites: **229/229**.
- Native build: PASS, including `build-macos/overlays_smoke`.
- Clean Aqua/Metal overlay smoke: full `SUMMARY PASS`; artifacts were promoted
  to `build-macos/smoke/overlay_ax/`.
- Web Playwright: **195 total, 193 passed, 2 Chromium-only skips**;
  `tests/web/e2e/overlays.spec.js`: **24/24** across Chromium/Firefox/WebKit.
- Web HTTP smoke: PASS.

## Real VoiceOver phrases

`voiceover-speech.log` contains the following actual VoiceOver last phrases:

```text
overlays_smoke NaxUI Overlays 窗口 layer · pinned text
Open dialog button
Save dialog button
Cancel dialog button
Open dialog button
Open menu 已折叠 button
Duplicate item button
Close menu button
Open menu 已折叠 button
Show toast button
Draft saved
Test clock +6s button
Show toast button
Draft saved
Test clock +6s button
```

The toast was opened twice in two separate episodes. VoiceOver spoke
`Draft saved` once for each episode. `app.log` contains exactly two
`SMOKE announcement text=Draft saved` lines; repaint and timeout did not
add announcements. Public AX dumps confirm the toast text and Dismiss button
were absent after timeout.

Eight window screenshots were captured, all `1640×1864` Retina pixels:

- `overlay-initial.png`
- `overlay-modal-open.png`
- `overlay-modal-escape.png`
- `overlay-popover-open.png`
- `overlay-popover-escape.png`
- `overlay-toast-open.png`
- `overlay-toast-timeout.png`
- `overlay-toast-timeout-second.png`

## Supporting public AX assertions

The external public AX tree contained `AXWindow`, `AXGroup`, `AXHeading`,
`AXStaticText`, and `AXButton`. The following assertions passed:

- Initial state had no `Overlay lab dialog`, no `Popover` panel, and no
  `Draft saved` toast text.
- Open modal exposed `AXGroup` label `Overlay lab dialog` with subrole
  `AXDialog` and `AXExpanded=true`, plus `Save dialog`/`Cancel dialog`
  buttons; `Save dialog` was the focused public element.
- Escape removed the modal group and buttons and restored focus to
  `Open dialog`.
- Open popover exposed the `Open menu` trigger as `AXButton` with
  `AXExpanded=true`, and the panel as `AXGroup` label `Popover` with subrole
  `AXDialog` and `AXExpanded=true`. `Duplicate item` and `Close menu` were
  `AXButton`s. Enter focused `Duplicate item`; Escape removed the panel and
  restored trigger focus, with `Open menu` expanded false.
- Toast open exposed `AXStaticText` label `Draft saved` and a `Dismiss`
  button; timeout removed both without extra speech.
- The final AX dump had no residual closed modal, popover panel, or toast.

These AX facts are supporting evidence only. The real speech pass is the
captured VoiceOver phrase log above.

## Web and Linux boundaries

Web markup already uses semantic HTML and ARIA for modal, popover, and toast.
Playwright verifies `role=dialog`, `aria-modal`, `aria-expanded`,
`aria-haspopup`, `role=status`/`alert`, `aria-live`, `aria-atomic`, keyboard
opening, first-panel-item focus, Escape, and trigger-focus restoration across
Chromium, Firefox, and WebKit. This is browser automation evidence; Safari and
Web VoiceOver were **not** recorded and are not claimed.

Linux was not run on this macOS host and has no real Orca evidence from this
audit. The Linux baseline remains a failure: a closed dialog is present in the
initial AT-SPI tree, popover/panels map to `ATK_ROLE_UNKNOWN`, and toast is not
spoken. The exact code blocker is in `native/atspi.c::role_for_name`: it has
no mappings for `dialog`, `menu`, `menuitem`, or `alert`, and the AT-SPI node
parser ignores `liveRegion`. Real Linux GUI/Orca validation (including the
closed-dialog pruning behavior on current HEAD) must be handed to the NaxUI
Bot/Linux host; shared core tests and static inspection are not Linux GUI or
Orca evidence.

## Artifact inventory

- `activation.log`, `app.log`, `controls.txt`, `ax-dump.log`,
  `osascript.log`
- `voiceover-phrases.log`, `voiceover-speech.log`, `voice-summary.txt`
- Public AX JSON snapshots such as `overlay-initial.json`,
  `overlay-modal-open.json`, `overlay-popover-open.json`,
  `overlay-toast-open.json`, and `overlay-final.json`
- Eight PNG screenshots listed above

The reproducible runner is
[`tests/smoke/voiceover_macos_overlay_ax.sh`](../../../../tests/smoke/voiceover_macos_overlay_ax.sh).
Its output directory is `build-macos/smoke/overlay_ax/voiceover/`.
