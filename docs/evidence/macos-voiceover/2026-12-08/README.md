# macOS VoiceOver audit evidence, 2026-12-08

This directory keeps the compact artifacts used by the macOS audit in
`docs/a11y-audit.md`. The artifacts are split into three independent native
runs: `counter`, `form`, and `overlays`.

## What each file is

- `app.log` is the live NaxUI smoke process log. It contains the internal
  `SMOKE a11y label=... json=...` lines, the native accessibility query output,
  frame hashes, and the actions accepted by the app's control file.
- `controls.txt` is the exact control-file sequence sent to the app.
- `voiceover-speech.log` is the timestamped result of
  `osascript -e 'tell application "VoiceOver" to get content of last phrase'`.
  It is actual VoiceOver speech content, not an AX tree dump. `last phrase`
  can be stale or unrelated if VoiceOver has already moved on, so the rows must
  be read literally and not treated as a pass by themselves.
- `public-ax.txt` / `public-ax.initial.txt` is a public accessibility query
  captured with `orca computer get-app-state ... --no-screenshot` while the
  native window was on screen. This is supporting evidence only; it is
  deliberately not called a VoiceOver pass. The `counter/public-ax.txt`
  snapshot comes from an independent native run (PID 90432, Cocoa window
  25369) rather than the counter `app.log` run (Cocoa window 25410), so do
  not treat those two artifacts as a same-process timestamp pair. The form
  and overlays public-AX window IDs match their app logs.
- `*.png` files are real `screencapture -l` crops of the Cocoa window. The
  title bar is part of the capture.

## Important separation

The internal NaxUI tree in `app.log` contains controls and focus paths that the
public AX query and VoiceOver do not expose. A complete internal tree is not a
VoiceOver pass. The observed VoiceOver phrases in these files contain window
titles, group labels, transient unresponsive phrases, and later unrelated Orca
phrases; they do not contain the focused NaxUI control names or values.

The `overlays` run stopped after the modal path. The toast action was attempted,
but the app lost focus and later phrases belong to unrelated Orca UI. The popover
was not opened. Do not use the toast screenshots or later overlay phrases as a
pass. Safari + VoiceOver was not run after the live-testing stop instruction.

## Host

See `environment.txt` for the exact macOS, VoiceOver, tool, and capture command
values.
