# Nax weekly.2026.50 Darwin Mach-O rejects Apple symbol stripping

## Status

Reproduced on an Apple M4 Mac mini with Nax `weekly.2026.50`, release build
`2026-12-08`.

## Impact

The Nax linker produces an executable that runs as an arm64 Mach-O and passes
`codesign --verify`, while Apple's `strip -x` exits with an error. This blocks
symbol stripping from release build scripts. The UI benchmark keeps the linked
executable and records that size with the result.

## Reproduction

Run this on macOS arm64 with the verified Nax `weekly.2026.50` release archive.

```sh
cat > main.n <<'NAX'
fn main() {
    println('hello')
}
NAX

nax build --target darwin_arm64 main.n -o hello
file hello
./hello
codesign --verify hello
xcrun strip -x hello
```

Apple `strip` exits with status 1 and reports the following.

```text
fatal error: file not in an order that can be processed (data in code info out of place)
```

Using the system linker succeeds for the same input on the Mac mini.
The build, executable, `strip -x`, signature verification and execution after
stripping each returned status 0.

```sh
nax build --target darwin_arm64 --ld "$(xcrun --find ld)" main.n -o hello-apple
xcrun strip -x hello-apple
codesign --verify hello-apple
./hello-apple
```

## Environment and fix request

The verified release archive is
`nax-weekly.2026.50-darwin-arm64.tar.gz`, SHA-256
`b2698f41c1cc4005069b14ec1fa2069e537913d57baeb3a6ab6a6fca983e0a40`.
The minimal reproduction ran on December 9, 2026 on macOS 26.5.2 (25F84)
with Apple clang 17.0.0 (`clang-1700.0.13.3`). The Mac mini also recorded the
failure when stripping NaxUI's benchmark executable.
[Reproduction log](../results/macmini-2026-12-09/records/validation/compiler-repros.log)

Please update the bundled linker to lay out the Mach-O sections in the order
Apple's `strip -x` expects, and add the minimal executable as a regression test.
