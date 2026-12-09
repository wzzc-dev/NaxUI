# macOS VoiceOver AX fix evidence (2026-12-09)

This directory is the post-fix re-audit for the four native scenarios
`counter`, `form`, `widgets`, and `overlays`. It is not a full VoiceOver
matrix and does not cover Safari/Web or other macOS versions.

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

The audit used the real System Events keyboard path, external
`AXUIElementCopyAttributeValue`/`AXUIElementCopyAttributeValues`, and
VoiceOver's actual `last phrase`. The internal NaxUI a11y JSON is attached
only as supporting evidence and is never treated as speech.

## Artifacts

- `before-counter-public-ax.txt`: the historical 2026-12-08 counter public
  AX baseline, retained to show the pre-fix `1 container group` surface.
- `counter/`, `form/`, `widgets/`, `overlays/`: each contains `app.log`, `controls.txt`,
  `ax-dump.log`, `osascript.log`, `activation.log`,
  `voiceover-phrases.log`, `voiceover-speech.log`, `voice-summary.txt`,
  public AX JSON snapshots, and PNG screenshots.
- `public-ax-roles.initial.txt` and `public-ax-roles.final.txt` in each
  scenario are role inventories obtained from the external AX tree.
- `counter-initial.json`, counter snapshots such as `counter-checkbox-space.json`,
  and `form-select-open.json` are the external public AX dumps used by the
  assertions; they include `focusedNode`, `windowFocusedNode`, `AXFrame`, and
  role/value/state attributes.

The reproducible runner is
[`tests/smoke/voiceover_macos_ax_fix.sh`](../../../../tests/smoke/voiceover_macos_ax_fix.sh).
The overlay-specific runner is
[`tests/smoke/voiceover_macos_overlay_ax.sh`](../../../../tests/smoke/voiceover_macos_overlay_ax.sh);
its full evidence and boundaries are in
[`overlays/README.md`](overlays/README.md).
The build/test commands used for this evidence are:

```sh
NAX_ROOT=/Volumes/Data/Code/NaxUI/.toolchain/nax-src ./scripts/test-nax-macos.sh
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/native_counter_smoke" \
  ./scripts/build-native-macos.sh examples/native_counter/native_counter.n build-macos/native_counter
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/form_widgets_smoke" \
  ./scripts/build-native-macos.sh examples/form_widgets/form_widgets.n build-macos/form_widgets
NAXUI_MACOS_SMOKE_OUTPUT="$PWD/build-macos/widgets_smoke" \
  ./scripts/build-native-macos.sh examples/widgets/widgets.n build-macos/widgets
./tests/smoke/voiceover_macos_ax_fix.sh
```

Current evidence result: counter, form, widgets, and overlays PASS at the
control level. The public tree contains concrete `AXButton`, `AXCheckBox`,
`AXTextField`, `AXTextArea`, `AXRadioGroup`, `AXRadioButton`, `AXSlider`,
`AXComboBox`, `AXOutline`, `AXRow`, `AXTabGroup`, `AXTable`, `AXCell`, and
`AXList` nodes as applicable. VoiceOver read control names/roles/values and
state changes, and focused/roving controls had one public focused element.
For overlays, the modal and popover panel exposed `AXGroup` + `AXDialog`
subrole state, closed entries were pruned, and two separate toast episodes
each produced one real `Draft saved` VoiceOver phrase.

Still uncovered: segmented, Safari + VoiceOver, and other macOS/VoiceOver
versions or display scales.
