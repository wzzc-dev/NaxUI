#!/usr/bin/env python3
"""Safe archive handling for the POSIX NaxUI runtime updater.

This helper deliberately accepts a narrow payload format:
  * tar.gz only
  * one top-level directory for directory targets, or one top-level regular file
  * no absolute paths, ".." components, symlinks, hardlinks, devices, or FIFOs

It is invoked by scripts/naxui-update.sh and is not a general-purpose tar tool.
"""

import argparse
import ctypes
import errno
import hashlib
import json
import os
import posixpath
import re
import stat
import sys
import tarfile
import urllib.parse


class ArchiveError(Exception):
    pass


def control_char(value):
    return any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value)


def normalize_member_name(raw_name):
    if not isinstance(raw_name, str) or not raw_name:
        raise ArchiveError("archive contains an empty member name")
    if control_char(raw_name):
        raise ArchiveError("archive member name contains a control character")
    if "\\" in raw_name:
        raise ArchiveError("archive member name contains a backslash")
    if raw_name.startswith("/"):
        raise ArchiveError(f"archive member uses an absolute path: {raw_name}")
    if re.match(r"^[A-Za-z]:", raw_name):
        raise ArchiveError(f"archive member uses a drive path: {raw_name}")

    normalized = posixpath.normpath(raw_name)
    if normalized in ("", ".", "..") or normalized.startswith("../"):
        raise ArchiveError(f"archive member escapes the staging root: {raw_name}")
    components = normalized.split("/")
    if any(component in ("", ".", "..") for component in components):
        raise ArchiveError(f"archive member has an unsafe path: {raw_name}")
    if len(normalized) > 1024:
        raise ArchiveError("archive member path exceeds 1024 bytes")
    return normalized


def safe_mode(member):
    mode = member.mode & 0o777
    if member.mode & 0o6000:
        raise ArchiveError(
            f"archive member uses setuid/setgid bits: {member.name}"
        )
    return mode


def iter_members(tar_path, max_entries):
    try:
        with tarfile.open(tar_path, mode="r:gz") as archive:
            records = []
            seen = set()
            top_level = None
            top_is_directory = False
            total_bytes = 0
            file_entries = 0
            symlinks = []

            for member in archive:
                normalized = normalize_member_name(member.name)
                if normalized in seen:
                    raise ArchiveError(
                        f"archive contains a duplicate member: {normalized}"
                    )
                seen.add(normalized)

                if member.islnk():
                    raise ArchiveError(
                        f"archive contains a hardlink, which is not allowed: {normalized}"
                    )
                if member.ischr() or member.isblk() or member.isfifo():
                    raise ArchiveError(
                        f"archive contains a special file: {normalized}"
                    )
                if not (member.isdir() or member.isreg() or member.issym()):
                    raise ArchiveError(
                        f"archive contains an unsupported member type: {normalized}"
                    )
                if member.size < 0:
                    raise ArchiveError(f"archive member has a negative size: {normalized}")

                first_component = normalized.split("/", 1)[0]
                if top_level is None:
                    top_level = first_component
                elif first_component != top_level:
                    raise ArchiveError(
                        "archive must contain exactly one top-level payload entry"
                    )
                if "/" in normalized or member.isdir():
                    top_is_directory = True

                if member.issym():
                    if "/" not in normalized:
                        raise ArchiveError(
                            "archive top-level entry must be a directory or file, "
                            "not a symlink"
                        )
                    link_target = member.linkname
                    if not link_target or control_char(link_target):
                        raise ArchiveError(
                            f"archive symlink has an invalid target: {normalized}"
                        )
                    if "\\" in link_target or link_target.startswith("/") or re.match(
                        r"^[A-Za-z]:", link_target
                    ):
                        raise ArchiveError(
                            f"archive symlink target is absolute: {normalized}"
                        )
                    resolved = posixpath.normpath(
                        posixpath.join(posixpath.dirname(normalized), link_target)
                    )
                    if resolved in ("", ".", "..") or resolved.startswith("../"):
                        raise ArchiveError(
                            f"archive symlink escapes the payload root: {normalized}"
                        )
                    symlinks.append((normalized, link_target, resolved))
                    records.append((member, normalized, 0))
                else:
                    mode = safe_mode(member)
                    records.append((member, normalized, mode))
                if member.isreg():
                    total_bytes += member.size
                    file_entries += 1
                if len(records) > max_entries:
                    raise ArchiveError(
                        f"archive exceeds the entry limit of {max_entries}"
                    )

            if not records:
                raise ArchiveError("archive is empty")
            if top_is_directory and records[0][0].isreg() and len(records) > 1:
                raise ArchiveError(
                    "archive mixes a top-level file with child entries"
                )
            for normalized, link_target, resolved in symlinks:
                first_component = resolved.split("/", 1)[0]
                if first_component != top_level:
                    raise ArchiveError(
                        f"archive symlink escapes the payload root: {normalized}"
                    )
            return (
                records,
                top_level,
                top_is_directory,
                total_bytes,
                file_entries,
                symlinks,
            )
    except tarfile.TarError as exc:
        raise ArchiveError(f"could not read tar.gz archive: {exc}") from exc


def ensure_parent(destination, relative_path):
    parent = os.path.dirname(os.path.join(destination, relative_path))
    os.makedirs(parent, exist_ok=True)


def extract_archive(tar_path, destination, max_bytes, max_entries):
    (
        records,
        top_level,
        top_is_directory,
        total_bytes,
        file_entries,
        symlinks,
    ) = iter_members(tar_path, max_entries)
    if len(records) > max_entries:
        raise ArchiveError(
            f"archive has {len(records)} entries, exceeding the limit of {max_entries}"
        )
    if total_bytes > max_bytes:
        raise ArchiveError(
            f"archive expands to {total_bytes} bytes, exceeding the limit of {max_bytes}"
        )

    os.makedirs(destination, exist_ok=True)
    directory_modes = []
    actual_total = 0

    try:
        with tarfile.open(tar_path, mode="r:gz") as archive:
            for member, relative_path, mode in records:
                target = os.path.join(destination, *relative_path.split("/"))
                ensure_parent(destination, relative_path)

                if member.isdir():
                    try:
                        os.makedirs(target, exist_ok=True)
                    except OSError as exc:
                        raise ArchiveError(
                            f"could not create archive directory "
                            f"{relative_path}: {exc}"
                        ) from exc
                    directory_modes.append((target, mode))
                    continue
                if member.issym():
                    ensure_parent(destination, relative_path)
                    continue

                try:
                    source = archive.extractfile(member)
                except (tarfile.TarError, OSError) as exc:
                    raise ArchiveError(
                        f"could not read archive member {relative_path}: {exc}"
                    ) from exc
                if source is None:
                    raise ArchiveError(f"archive member has no data: {relative_path}")

                flags = (
                    os.O_WRONLY
                    | os.O_CREAT
                    | os.O_EXCL
                    | getattr(os, "O_NOFOLLOW", 0)
                )
                try:
                    fd = os.open(target, flags, mode)
                except OSError as exc:
                    raise ArchiveError(
                        f"could not create archive file {relative_path}: {exc}"
                    ) from exc
                try:
                    with os.fdopen(fd, "wb") as output:
                        written = 0
                        while True:
                            chunk = source.read(1024 * 1024)
                            if not chunk:
                                break
                            written += len(chunk)
                            actual_total += len(chunk)
                            if written > member.size:
                                raise ArchiveError(
                                    f"archive member grew beyond its declared "
                                    f"size: {relative_path}"
                                )
                            if actual_total > max_bytes:
                                raise ArchiveError(
                                    f"archive expands beyond the limit of "
                                    f"{max_bytes} bytes"
                                )
                            output.write(chunk)
                    if written != member.size:
                        raise ArchiveError(
                            f"archive member size mismatch for {relative_path}: "
                            f"declared {member.size}, wrote {written}"
                        )
                finally:
                    if not source.closed:
                        source.close()
    except tarfile.TarError as exc:
        raise ArchiveError(f"could not read tar.gz archive: {exc}") from exc

    for target, mode in directory_modes:
        os.chmod(target, mode)
    for normalized, link_target, _resolved in symlinks:
        target = os.path.join(destination, *normalized.split("/"))
        try:
            os.symlink(link_target, target)
        except OSError as exc:
            raise ArchiveError(
                f"could not create archive symlink {normalized}: {exc}"
            ) from exc

    top_path = os.path.join(destination, top_level)
    try:
        top_stat = os.lstat(top_path)
    except OSError as exc:
        raise ArchiveError(f"archive payload is missing: {top_level}") from exc
    if stat.S_ISLNK(top_stat.st_mode):
        raise ArchiveError("archive payload top-level entry is a symlink")
    if stat.S_ISDIR(top_stat.st_mode):
        if not top_is_directory:
            raise ArchiveError("archive topology changed during extraction")
        top_type = "directory"
    elif stat.S_ISREG(top_stat.st_mode):
        if top_is_directory:
            raise ArchiveError("archive top-level file unexpectedly has children")
        top_type = "file"
    else:
        raise ArchiveError("archive payload top-level entry is not a file or directory")

    digest = tree_digest(top_path)
    return {
        "topLevel": top_level,
        "topType": top_type,
        "entries": len(records),
        "fileEntries": file_entries,
        "bytes": total_bytes,
        "treeSha256": digest,
    }


def hash_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as source:
        while True:
            chunk = source.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def tree_digest(path):
    digest = hashlib.sha256()

    def update(entry_type, relative_path, mode, file_hash=""):
        encoded_path = relative_path.encode("utf-8", "surrogateescape")
        digest.update(entry_type.encode("ascii"))
        digest.update(b"\0")
        digest.update(encoded_path)
        digest.update(b"\0")
        digest.update(f"{mode:04o}".encode("ascii"))
        digest.update(b"\0")
        digest.update(file_hash.encode("ascii"))
        digest.update(b"\n")

    try:
        root_stat = os.lstat(path)
    except OSError as exc:
        raise ArchiveError(f"cannot inspect payload tree: {exc}") from exc

    if stat.S_ISLNK(root_stat.st_mode):
        raise ArchiveError("payload tree contains a symlink")
    if stat.S_ISREG(root_stat.st_mode):
        update("f", ".", root_stat.st_mode & 0o777, hash_file(path))
        return digest.hexdigest()
    if not stat.S_ISDIR(root_stat.st_mode):
        raise ArchiveError("payload tree contains a special file")

    def walk(directory, prefix):
        try:
            entries = sorted(os.scandir(directory), key=lambda item: item.name)
        except OSError as exc:
            raise ArchiveError(f"cannot read payload tree: {exc}") from exc
        for entry in entries:
            relative_path = posixpath.join(prefix, entry.name) if prefix else entry.name
            relative_path = relative_path.replace(os.sep, "/")
            try:
                entry_stat = entry.stat(follow_symlinks=False)
            except OSError as exc:
                raise ArchiveError(
                    f"cannot inspect payload entry {relative_path}: {exc}"
                ) from exc
            if stat.S_ISLNK(entry_stat.st_mode):
                try:
                    link_target = os.readlink(entry.path)
                except OSError as exc:
                    raise ArchiveError(
                        f"cannot read payload symlink {relative_path}: {exc}"
                    ) from exc
                if (
                    not link_target
                    or control_char(link_target)
                    or "\\" in link_target
                    or link_target.startswith("/")
                    or re.match(r"^[A-Za-z]:", link_target)
                ):
                    raise ArchiveError(
                        f"payload symlink target is unsafe: {relative_path}"
                    )
                resolved = posixpath.normpath(
                    posixpath.join(posixpath.dirname(relative_path), link_target)
                )
                if resolved in ("", ".", "..") or resolved.startswith("../"):
                    raise ArchiveError(
                        f"payload symlink escapes the tree root: {relative_path}"
                    )
                update("l", relative_path, 0, link_target)
                continue
            if stat.S_ISDIR(entry_stat.st_mode):
                update("d", relative_path, entry_stat.st_mode & 0o777)
                walk(entry.path, relative_path)
                continue
            if stat.S_ISREG(entry_stat.st_mode):
                update(
                    "f",
                    relative_path,
                    entry_stat.st_mode & 0o777,
                    hash_file(entry.path),
                )
                continue
            raise ArchiveError(
                f"payload tree contains a special file: {relative_path}"
            )

    walk(path, "")
    return digest.hexdigest()


def decode_file_url(url):
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "file":
        raise ArchiveError("not a file URL")
    if parsed.netloc not in ("", "localhost"):
        raise ArchiveError("file URL must not name a remote host")
    if parsed.query or parsed.fragment:
        raise ArchiveError("file URL must not contain query or fragment")
    path = urllib.parse.unquote(parsed.path)
    if control_char(path):
        raise ArchiveError("file URL path contains a control character")
    if not os.path.isabs(path):
        raise ArchiveError("file URL must use an absolute path")
    return path


def atomic_exchange(new_path, target_path):
    libc = ctypes.CDLL(None, use_errno=True)

    if sys.platform == "darwin":
        function = getattr(libc, "renamex_np", None)
        if function is None:
            return 3
        function.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        function.restype = ctypes.c_int
        result = function(os.fsencode(new_path), os.fsencode(target_path), 0x00000002)
        implementation = "renamex_np(RENAME_SWAP)"
    elif sys.platform.startswith("linux"):
        function = getattr(libc, "renameat2", None)
        if function is None:
            return 3
        function.argtypes = [
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_int,
            ctypes.c_char_p,
            ctypes.c_uint,
        ]
        function.restype = ctypes.c_int
        result = function(
            -100, os.fsencode(new_path), -100, os.fsencode(target_path), 0x00000002
        )
        implementation = "renameat2(RENAME_EXCHANGE)"
    else:
        return 3

    if result == 0:
        print(f"exchange=atomic implementation={implementation}")
        return 0

    error_number = ctypes.get_errno()
    if error_number in (
        errno.ENOSYS,
        errno.EINVAL,
        errno.ENOTSUP,
        getattr(errno, "EOPNOTSUPP", errno.ENOTSUP),
    ):
        return 3
    raise ArchiveError(
        f"atomic exchange failed: {os.strerror(error_number)} "
        f"(new={new_path}, target={target_path})"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    extract_parser = subparsers.add_parser("extract")
    extract_parser.add_argument("--archive", required=True)
    extract_parser.add_argument("--dest", required=True)
    extract_parser.add_argument("--max-bytes", type=int, required=True)
    extract_parser.add_argument("--max-entries", type=int, required=True)

    digest_parser = subparsers.add_parser("tree-digest")
    digest_parser.add_argument("--path", required=True)

    verify_parser = subparsers.add_parser("verify-tree")
    verify_parser.add_argument("--path", required=True)
    verify_parser.add_argument("--digest", required=True)

    file_url_parser = subparsers.add_parser("file-url")
    file_url_parser.add_argument("--url", required=True)

    exchange_parser = subparsers.add_parser("exchange")
    exchange_parser.add_argument("--new", required=True)
    exchange_parser.add_argument("--target", required=True)

    args = parser.parse_args()

    if args.command == "extract":
        if args.max_bytes <= 0:
            raise ArchiveError("--max-bytes must be positive")
        if args.max_entries <= 0:
            raise ArchiveError("--max-entries must be positive")
        result = extract_archive(
            args.archive, args.dest, args.max_bytes, args.max_entries
        )
        print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    elif args.command == "tree-digest":
        print(tree_digest(args.path))
    elif args.command == "verify-tree":
        expected = args.digest.lower()
        if not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ArchiveError("expected tree digest is not lowercase SHA-256")
        actual = tree_digest(args.path)
        if actual != expected:
            raise ArchiveError(
                f"staged payload tree digest mismatch: expected {expected}, actual {actual}"
            )
        print("tree-digest=verified")
    elif args.command == "file-url":
        print(decode_file_url(args.url))
    elif args.command == "exchange":
        return atomic_exchange(args.new, args.target)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except ArchiveError as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1)
