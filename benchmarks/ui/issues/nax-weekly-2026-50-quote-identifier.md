# `quote` as a local identifier in Nax weekly.2026.50

The Markdown blockquote parser in NaxUI `99022da` used `quote` as a local variable. On macOS arm64, the released `weekly.2026.50` compiler rejects that identifier. The repository's source-built `weekly.2026.49` compiler accepts it.

Save this as `identifier.n` and run `nax test identifier.n` with each toolchain.

```nax
import testing

test 'quote as a local identifier' {
    var quote = 1
    testing.assert(quote == 1)
}
```

| Compiler | Result |
| --- | --- |
| Source-built `weekly.2026.49` (`v0.7.4`) | 1 test passed |
| Release `weekly.2026.50` | `identifier.n:4:13: expected 'ident_literal' found 'quote'`, exit status 1 |

Rename the variable to `quoted_line` in both places. That version passed on the released `weekly.2026.50` compiler. NaxUI uses the same rename in `markdown_parse_blockquote`.
