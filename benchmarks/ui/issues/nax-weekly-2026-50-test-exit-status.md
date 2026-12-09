# Nax weekly.2026.50 test exits successfully after a failed assertion

An assertion failure prints `FAILED` and counts as a failed test. The `nax test`
process exits with status `0`, so a shell or CI runner that checks only the exit
status treats the suite as successful.

## Reproduction

```sh
cat > fail.n <<'NAX'
import testing

test 'intentional failure' {
    testing.assert(1 == 2)
}
NAX
nax test fail.n
printf 'nax test status=%s\n' "$?"
```

Reproduced on December 9, 2026 on the Apple M4 Mac mini running macOS 26.5.2
(25F84). The compiler is `weekly.2026.50` for macOS arm64, with build date
December 8, 2026.

```text
Test [1/1] intentional failure ... FAILED
testing.ASSERTION_FAILED
0 passed; 0 skipped; 1 failed.
nax test status=0
```

Expected exit status is nonzero when at least one test fails. Until then,
verification can check each suite's failure count as well as the process exit
status. [Reproduction log](../results/macmini-2026-12-09/records/validation/compiler-repros.log)
