# API stability

NaxUI is currently **0.x**. `package.toml` and `naxui.n` are the version
sources of truth. Until 1.0, source compatibility is best-effort rather than a
semver guarantee: a release may rename or remove a public declaration when a
correctness or architecture fix requires it.

## What is public

- Declarations marked `pub` in `naxui.n` and the module entry files under
  `core/`, `native/`, `desktop/` and `web/`.
- Documented `naxui-cli` commands and their JSON envelopes.
- The `package.toml`, `naxui.toml`, snapshot/describe/layout-check flags and
  native C ABI exposed by `native/platform.h`.

Platform implementation details, private helper files, generated build
outputs and examples are not public API contracts.

## Change process

1. Correctness and security fixes may change behavior in a patch release.
2. A renamed or removed declaration must include a migration note in
   `CHANGELOG.md` and a test proving the replacement path.
3. JSON envelopes add fields compatibly; removing or changing a field
   requires a schema-version change.
4. Native ABI changes must update `native/platform.h` and every backend shim
   in the same commit.
5. Before 1.0, deprecation shims are used only when they are cheap to test;
   otherwise the old declaration is removed and documented in the changelog.

## Compatibility evidence

Every public change must keep the pinned Nax toolchain green. The relevant
gate is `./scripts/test-nax.sh` plus the platform CI matrix in
`.github/workflows/`. A declaration is not considered stable merely because it
compiles: it needs a behavioral test, and native/Web changes need runtime
evidence on the affected platform.

## 1.0 criteria

Before declaring a stable 1.0 surface:

- Publish the public declaration list and mark intentionally unsupported
  platform APIs.
- Add semver tags and release notes for every breaking change.
- Keep `naxui-cli` JSON schemas versioned and covered by smoke tests.
- Require the full Linux/macOS/Windows/Web matrix to pass for a release tag.
- Keep a migration window for high-use widgets, events, theme tokens and
  native window operations.
