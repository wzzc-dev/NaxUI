# Linux overlay/widgets AT-SPI + Orca evidence (2026-12-12)

Baseline: `main` / `0fa6e7e`, Linux x86_64, Xvfb + openbox + dbus session.

## Command

```bash
cd /home/chuang/Code/NaxUI
NATIVE_DIR="$(mktemp -d /tmp/naxui-orca-native.XXXXXX)"
NAXUI_LINUX_NATIVE_DIR="$NATIVE_DIR" \
NAXUI_ORCA_PREFIX=/tmp/naxui-orca-prefix.6EvQRj \
NAXUI_ORCA_SYSROOT=/tmp/naxui-orca-rt/root \
NAXUI_ORCA_SCENARIOS=overlay,widgets \
NAXUI_ORCA_ARTIFACT_DIR="$PWD/docs/evidence/linux-overlay-ax" \
  bash scripts/audit-linux-orca-a11y.sh
```

`NAXUI_LINUX_NATIVE_DIR` is an isolated object/archive directory. The shared
`native/lib` was previously populated by a build without GTK development
metadata, so it lacked `nax_gtk_set_a11y_json`; a clean CI checkout or an
isolated directory is required.

## Result

Exit code `0`. Both scenarios ended with `orca-a11y: status=pass`:

```text
orca-a11y: status=pass scenario=overlay
orca-a11y: status=pass scenario=widgets
```

### overlay

All `results.txt` rows PASS, including:

- `overlay-hidden-dialog`: closed modal is absent from the AT-SPI tree
- `overlay-hidden-toast`: closed toast is absent
- `overlay-popover-role`: popover/menu roles are mapped, not `ATK_ROLE_UNKNOWN`
- `overlay-dialog-open` / `overlay-dialog-focus`: `modal=open`, focus moved into
  the dialog
- `overlay-dialog-escape`: Escape closed the modal and restored focus
- `overlay-toast-open`: `toast=open`
- Orca speech: `Open dialog push button.`, `Show toast push button.`,
  `Burst 4 toasts push button.`, `Toggle queue push button.`,
  `Open menu push button.`, `Save dialog push button.`,
  `Cancel dialog push button.`, and `Draft saved` (live region, spoken once)
- `speech-audio`: non-silent WAV captured from the speech-dispatcher audio sink

The first run missed the Cancel speech because the test sent Escape while
Orca's queued focus event was still draining; the smoke now waits four seconds
before Escape. The toast expectation is `Draft saved` because Orca strips the
trailing period. This is a test timing/expectation fix, not a relaxed assertion
on the AT-SPI tree.

### widgets

All `results.txt` rows PASS:

- `focus-initial`: full AT-SPI tree captured
- `widgets-tab`: Tab moved AT-SPI focus to the expected control
- `widgets-roles`: tablist/table/list/rows/cells are semantic roles, not
  `ATK_ROLE_UNKNOWN`
- `orca-speech-widgets-frame`: `NaxUI Widgets frame.`
- `speech-audio`: non-silent speech-dispatcher audio

## Files

- `overlay/` and `widgets/`: per-scenario raw Orca/speech-dispatcher logs,
  `results.txt`, `failures.txt`, screenshots, and audio
- `raw/`: earlier per-scenario probe outputs retained for comparison
- `overlay/orca-speech.log` and `widgets/orca-speech.log`: exact Orca
  `SPEECH OUTPUT` lines
- `overlay/a11y-*.txt/json`: AT-SPI tree and state snapshots

## Limits

- Playwright/Orca evidence is Linux GTK3 under Xvfb, not a real desktop seat.
- `AtkText::setCaretOffset` / `setSelection` / `addSelection` /
  `removeSelection` / `getNSelections` / `getSelection` write-back are
  implemented; single-range write-back is covered separately by
  `docs/evidence/linux-atspi-write-20261212/` and multi-selection, overlap
  merging, indexed removal and capacity fail-closed by
  `docs/evidence/linux-atspi-multiselect-20261212/`.
- Multi-window AT-SPI, Wayland AT-SPI, and real hardware GPU paths are not
  claimed by this run.
