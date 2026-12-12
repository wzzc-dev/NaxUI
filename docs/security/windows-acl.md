# Windows ACL Baseline for Web Auth Data

Status: P0-7 gap record. The POSIX path is implemented; the Windows-specific
ACL path is not yet implemented or validated on a real Windows host.

## Current behavior

`web/web.n` calls `ensure_private_dir()` and `write_private_file()` for
`users.tsv` and `sessions.tsv`:

- `ensure_private_dir()` creates the directory with `0o700`, then calls
  `syscall.chmod(path, 0o700)`.
- `write_private_file()` writes to a randomized `.tmp-*` file with
  `O_CREAT | O_TRUNC` and `0o600`, fsyncs, closes, calls `chmod(..., 0o600)`,
  and then atomically replaces the destination.

On Linux this is the intended protection. On Windows the same calls may be
translated by the Nax runtime or ignored; the repository has no
`SECURITY_DESCRIPTOR`/`SetSecurityInfo` implementation and no Windows test
that verifies the resulting DACL. Therefore a Windows deployment must not
claim that the session/user files are private on the basis of `chmod`.

## Required Windows contract

The auth data directory and both files must grant access only to:

- the account running the NaxUI process;
- `SYSTEM` / `LOCAL SERVICE` only if an installer or service host explicitly
  needs it;
- administrators only for maintenance, not general users.

Inherited ACEs from the parent directory must not re-grant `Users` or
`Everyone`. A temporary file must receive the restrictive DACL before it is
renamed over the destination.

## Suggested implementation

1. Add a narrow native helper, e.g. `native/win32_secure_file.c` with:
   - `naxui_win32_secure_dir(const char *path)`
   - `naxui_win32_secure_file(const char *path)`
2. Build a DACL with the current process token's user SID
   (`GetTokenInformation(TokenUser)`) plus `SYSTEM`/administrators as needed.
3. Apply it with `SetNamedSecurityInfoW(..., SE_FILE_OBJECT,
   DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, ...)`.
4. Call the helper from the Windows implementation of `ensure_private_dir` /
   `write_private_file` and fail closed if the ACL cannot be applied.
5. Add a Windows CI test that attempts to read the files as a different
   non-admin user and asserts access denied, plus a check that the DACL has no
   inherited `Users`/`Everyone` ACE.

Until that exists, the Web auth mode should be treated as POSIX-only for
privacy guarantees, and a Windows deployment should place the data directory
under an ACL-protected service account directory managed by the installer.

## Acceptance criteria

- A Windows host test creates `users.tsv` and `sessions.tsv`, dumps the DACL
  (`icacls` or Win32 API), and shows only the process user + SYSTEM/admin.
- A second standard user cannot read either file.
- The temporary file has the restrictive DACL before replacement; a crash
  between write and rename cannot leave a permissive file behind.
- The same test passes after the directory already exists with inherited
  permissive ACEs (the implementation must replace, not merely create).
