# Changelog

NaxUI follows the version in `package.toml`. Entries are written for users
upgrading between tags; pre-1.0 releases may still make source-breaking
changes.

## Unreleased

- Added native levelled diagnostics and crash reports, a deterministic
  parser/image fuzz corpus, and Linux ASan/UBSan CI.
- Added runtime verification for Linux window state, position, borderless
  mode and backend identity instead of reporting configured values.
- Preserved code and link runs in rich-editor `rte2` serialization, with
  legacy `rte1` decoding and strict hex validation.
- Added pointer down/up/cancel capture, wheel and focus/blur dispatch across
  core, native and Web, with browser press-target fallback.
- Added 20k-node layout/paint cache regressions, enlarged the paint cache to
  128 slots and added subtree/style/theme/signal invalidation and eviction
  coverage.
- `naxui-cli agent test` now aggregates every discovered test file through
  the JSON test summary instead of reporting only the last file.
- `naxui-cli test --json` now includes `schemaVersion` and a summary in
  `--list` mode.
- Version-tag releases now publish verified artifacts to GitHub Releases;
  manual dispatches continue to upload only Actions artifacts.
- Unified the Windows toolchain cache key with both pinned downstream
  patches.

## 0.2.6

- Portable backend scaffold and native packaging.

## 0.2.5

- Pango text metrics and cached GL string textures.

## 0.2.4

- GTK3 + GtkGLArea window backend with Wayland support.
