#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"
naxui_require_linux_x86_64

VERSION="$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"
if [[ -z "$VERSION" ]]; then
    echo "error: could not read version from package.toml" >&2
    exit 2
fi

if [[ -n "${NAXUI_PLATFORM:-}" && "${NAXUI_PLATFORM}" != "linux-x86_64" ]]; then
    echo "error: this host produces linux-x86_64 packages; got NAXUI_PLATFORM=${NAXUI_PLATFORM}" >&2
    exit 2
fi

DIST="$ROOT/dist"
BUILT_BINARY="$ROOT/native_counter"
SKIP_BUILD="${NAXUI_PACKAGE_SKIP_BUILD:-0}"
SIGNING_REQUIRED="${NAXUI_REQUIRE_SIGNING:-0}"
TMP_DIR=""
SUCCESS=0

case "$SKIP_BUILD" in
    0|false|no) SKIP_BUILD=0 ;;
    1|true|yes) SKIP_BUILD=1 ;;
    *)
        echo "error: NAXUI_PACKAGE_SKIP_BUILD must be 0 or 1" >&2
        exit 2
        ;;
esac
case "$SIGNING_REQUIRED" in
    0|false|no) SIGNING_REQUIRED=0 ;;
    1|true|yes) SIGNING_REQUIRED=1 ;;
    *)
        echo "error: NAXUI_REQUIRE_SIGNING must be 0 or 1" >&2
        exit 2
        ;;
esac

if (( SIGNING_REQUIRED )); then
    echo "error: Linux deb/rpm packaging performs no native code signing and cannot satisfy NAXUI_REQUIRE_SIGNING=1." >&2
    exit 1
fi

for tool in dpkg-deb rpmbuild sha256sum; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: ${tool} is required for Linux package builds." >&2
        echo "       On Ubuntu install: sudo apt-get install -y dpkg-dev rpm cpio" >&2
        exit 2
    fi
done

DEB_ARCH="$(dpkg --print-architecture 2>/dev/null || true)"
if [[ -z "$DEB_ARCH" ]]; then
    case "$(uname -m)" in
        x86_64) DEB_ARCH="amd64" ;;
        *)
            echo "error: unsupported Debian architecture for $(uname -m)" >&2
            exit 2
            ;;
    esac
fi
RPM_ARCH="$(rpm --eval '%{_arch}' 2>/dev/null || true)"
if [[ -z "$RPM_ARCH" || "$RPM_ARCH" == "%{_arch}" ]]; then
    RPM_ARCH="$(uname -m)"
fi
if [[ "$RPM_ARCH" != "x86_64" ]]; then
    echo "error: this host produces x86_64 RPMs; rpm reports ${RPM_ARCH}." >&2
    exit 2
fi

DEB="$DIST/naxui_${VERSION}_${DEB_ARCH}.deb"
RPM="$DIST/naxui-${VERSION}-1.${RPM_ARCH}.rpm"
DEB_CHECKSUM="$DEB.sha256"
RPM_CHECKSUM="$RPM.sha256"

cleanup() {
    local status=$?
    if [[ -n "$TMP_DIR" ]]; then
        find "$TMP_DIR" -depth -delete 2>/dev/null || true
    fi
    if (( status != 0 || SUCCESS == 0 )); then
        rm -f "$DEB" "$DEB_CHECKSUM" "$RPM" "$RPM_CHECKSUM"
    fi
}
trap cleanup EXIT

sha256_file() {
    sha256sum "$1" | awk '{print $1}'
}

write_checksum() {
    local file="$1"
    (
        cd "$DIST"
        sha256sum "$(basename "$file")" > "$(basename "$file").sha256"
    )
}

verify_checksum() {
    local checksum="$1"
    (
        cd "$DIST"
        sha256sum -c "$(basename "$checksum")"
    )
}

assert_deb_contents() {
    local listing
    listing="$(dpkg-deb -c "$DEB")"
    for path in \
        ./opt/naxui/naxui-native \
        ./usr/share/applications/naxui.desktop \
        ./usr/share/icons/hicolor/512x512/apps/naxui.png \
        ./usr/share/doc/naxui/BUILD_INFO; do
        if ! printf '%s\n' "$listing" | grep -Fq " ${path}"; then
            echo "error: deb is missing ${path}" >&2
            printf '%s\n' "$listing" >&2
            exit 1
        fi
    done
    if ! printf '%s\n' "$listing" | grep -Fq "./usr/bin/naxui -> /opt/naxui/naxui-native"; then
        echo "error: deb /usr/bin/naxui is not a symlink to /opt/naxui/naxui-native" >&2
        printf '%s\n' "$listing" >&2
        exit 1
    fi
    if [[ "$(dpkg-deb -f "$DEB" Package)" != "naxui" ]]; then
        echo "error: deb package name is not naxui" >&2
        exit 1
    fi
    if [[ "$(dpkg-deb -f "$DEB" Version)" != "$VERSION" ]]; then
        echo "error: deb version does not match package.toml" >&2
        exit 1
    fi
    if [[ "$(dpkg-deb -f "$DEB" Architecture)" != "$DEB_ARCH" ]]; then
        echo "error: deb architecture is not ${DEB_ARCH}" >&2
        exit 1
    fi
    local entry embedded_sha
    entry="$(dpkg-deb --fsys-tarfile "$DEB" | tar -tf - |
        grep -E '(^|/)opt/naxui/naxui-native$' | head -n 1 || true)"
    if [[ -z "$entry" ]]; then
        echo "error: could not locate the embedded deb binary entry" >&2
        exit 1
    fi
    embedded_sha="$(dpkg-deb --fsys-tarfile "$DEB" | tar -xOf - "$entry" | sha256sum | awk '{print $1}')"
    if [[ "$embedded_sha" != "$(sha256_file "$BUILT_BINARY")" ]]; then
        echo "error: deb payload binary does not match the built native binary" >&2
        exit 1
    fi
}

assert_rpm_contents() {
    local listing
    listing="$(rpm -qpl "$RPM")"
    for path in \
        /opt/naxui/naxui-native \
        /usr/bin/naxui \
        /usr/share/applications/naxui.desktop \
        /usr/share/icons/hicolor/512x512/apps/naxui.png \
        /usr/share/doc/naxui/BUILD_INFO; do
        if ! printf '%s\n' "$listing" | grep -Fxq "$path"; then
            echo "error: rpm is missing ${path}" >&2
            printf '%s\n' "$listing" >&2
            exit 1
        fi
    done
    if [[ "$(rpm -qp --qf '%{NAME}' "$RPM")" != "naxui" ]]; then
        echo "error: rpm package name is not naxui" >&2
        exit 1
    fi
    if [[ "$(rpm -qp --qf '%{VERSION}' "$RPM")" != "$VERSION" ]]; then
        echo "error: rpm version does not match package.toml" >&2
        exit 1
    fi
    if [[ "$(rpm -qp --qf '%{ARCH}' "$RPM")" != "$RPM_ARCH" ]]; then
        echo "error: rpm architecture is not ${RPM_ARCH}" >&2
        exit 1
    fi
    if command -v rpm2cpio >/dev/null 2>&1 && command -v cpio >/dev/null 2>&1; then
        local entry embedded_sha
        entry="$(rpm2cpio "$RPM" | cpio -it --quiet 2>/dev/null |
            grep -E '(^|/)opt/naxui/naxui-native$' | head -n 1 || true)"
        if [[ -z "$entry" ]]; then
            echo "error: could not locate the embedded rpm binary entry" >&2
            exit 1
        fi
        embedded_sha="$(rpm2cpio "$RPM" | cpio -i --quiet --to-stdout "$entry" | sha256sum | awk '{print $1}')"
        if [[ "$embedded_sha" != "$(sha256_file "$BUILT_BINARY")" ]]; then
            echo "error: rpm payload binary does not match the built native binary" >&2
            exit 1
        fi
    fi
}

rm -f "$DEB" "$DEB_CHECKSUM" "$RPM" "$RPM_CHECKSUM"

if [[ "$SKIP_BUILD" == 1 ]]; then
    if [[ ! -x "$BUILT_BINARY" ]]; then
        echo "error: NAXUI_PACKAGE_SKIP_BUILD=1 but built binary is missing: $BUILT_BINARY" >&2
        exit 2
    fi
    echo "using existing native binary $BUILT_BINARY"
else
    bash "$ROOT/scripts/build-native.sh"
fi

if [[ ! -x "$BUILT_BINARY" ]]; then
    echo "error: expected built Linux binary at $BUILT_BINARY" >&2
    exit 2
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/naxui-linux-packages.XXXXXX")"
ROOTFS="$TMP_DIR/rootfs"
DEB_ROOT="$TMP_DIR/deb-root"
RPM_TOP="$TMP_DIR/rpmbuild"

install -D -m 0755 "$BUILT_BINARY" "$ROOTFS/opt/naxui/naxui-native"
mkdir -p "$ROOTFS/usr/bin"
ln -s /opt/naxui/naxui-native "$ROOTFS/usr/bin/naxui"
install -D -m 0644 "$ROOT/packaging/naxui.desktop" \
    "$ROOTFS/usr/share/applications/naxui.desktop"
install -D -m 0644 "$ROOT/packaging/icons/naxui-512.png" \
    "$ROOTFS/usr/share/icons/hicolor/512x512/apps/naxui.png"
install -D -m 0644 "$ROOT/README.md" "$ROOTFS/usr/share/doc/naxui/README.md"
install -D -m 0644 "$ROOT/DESIGN.md" "$ROOTFS/usr/share/doc/naxui/DESIGN.md"
install -D -m 0644 "$ROOT/docs/packaging.md" "$ROOTFS/usr/share/doc/naxui/packaging.md"
install -D -m 0644 "$ROOT/LICENSE" "$ROOTFS/usr/share/doc/naxui/LICENSE"
install -D -m 0644 "$ROOT/package.toml" "$ROOTFS/usr/share/doc/naxui/package.toml"

cat > "$ROOTFS/usr/share/doc/naxui/BUILD_INFO" <<EOF
format: 1
version: ${VERSION}
platform: linux-x86_64
backend: linux-gtk3
binary: /opt/naxui/naxui-native
symlink: /usr/bin/naxui
packaging: deb+rpm
signing: not-applicable (Linux packages are unsigned; SHA-256 only)
EOF

cat > "$ROOTFS/usr/share/doc/naxui/copyright" <<EOF
Copyright (c) 2026 ZC Wang.
NaxUI is distributed under the MIT license. See LICENSE.
EOF

mkdir -p "$DEB_ROOT"
cp -a "$ROOTFS/." "$DEB_ROOT/"
mkdir -p "$DEB_ROOT/DEBIAN"
INSTALLED_SIZE="$(du -sk "$DEB_ROOT" | awk '{print $1}')"
cat > "$DEB_ROOT/DEBIAN/control" <<EOF
Package: naxui
Version: ${VERSION}
Section: utils
Priority: optional
Architecture: ${DEB_ARCH}
Installed-Size: ${INSTALLED_SIZE}
Maintainer: ZC Wang <wzzc-dev@users.noreply.github.com>
Depends: libgtk-3-0, libcairo2, libpango-1.0-0, libegl1, libgl1
Description: NaxUI native runtime
 NaxUI is a declarative native UI framework for Nax. This package installs
 the Linux native counter runtime, a naxui command, a desktop entry, and a
 project-owned icon.
EOF
cat > "$DEB_ROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
exit 0
EOF
cat > "$DEB_ROOT/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
exit 0
EOF
chmod 755 "$DEB_ROOT/DEBIAN/postinst" "$DEB_ROOT/DEBIAN/postrm"

dpkg-deb --build --root-owner-group "$DEB_ROOT" "$DEB"

mkdir -p "$RPM_TOP"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
SPEC="$RPM_TOP/SPECS/naxui.spec"
cat > "$SPEC" <<EOF
%global debug_package %{nil}
%global _build_id_links none
%global __strip /bin/true
%global _binary_payload w9.xzdio
AutoReqProv: no
Name: naxui
Version: ${VERSION}
Release: 1%{?dist}
Summary: NaxUI native runtime
License: MIT
URL: https://github.com/wzzc-dev/NaxUI
BuildArch: ${RPM_ARCH}
Requires: gtk3, cairo, pango, libX11, libxcb, mesa-libEGL, mesa-libGL

%description
NaxUI is a declarative native UI framework for Nax. This package installs
the Linux native counter runtime, a naxui command, a desktop entry, and a
project-owned icon.

%prep

%build

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}
cp -a "${ROOTFS}"/. %{buildroot}/

%post
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi

%postun
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi

%files
%dir /opt/naxui
/opt/naxui/naxui-native
/usr/bin/naxui
/usr/share/applications/naxui.desktop
/usr/share/icons/hicolor/512x512/apps/naxui.png
%dir /usr/share/doc/naxui
/usr/share/doc/naxui/README.md
/usr/share/doc/naxui/DESIGN.md
/usr/share/doc/naxui/packaging.md
/usr/share/doc/naxui/LICENSE
/usr/share/doc/naxui/package.toml
/usr/share/doc/naxui/BUILD_INFO
/usr/share/doc/naxui/copyright

%changelog
* Mon Dec 07 2026 ZC Wang <wzzc-dev@users.noreply.github.com> - ${VERSION}-1
- Initial NaxUI native runtime package.
EOF

rpmbuild --define "_topdir ${RPM_TOP}" -bb "$SPEC"
RPM_BUILT="$(find "$RPM_TOP/RPMS" -type f -name 'naxui-*.rpm' -print -quit)"
if [[ -z "$RPM_BUILT" ]]; then
    echo "error: rpmbuild completed without producing an RPM" >&2
    exit 1
fi
cp "$RPM_BUILT" "$RPM"

assert_deb_contents
assert_rpm_contents
write_checksum "$DEB"
write_checksum "$RPM"
verify_checksum "$DEB_CHECKSUM"
verify_checksum "$RPM_CHECKSUM"
SUCCESS=1

echo "wrote $DEB"
echo "wrote $DEB_CHECKSUM"
echo "wrote $RPM"
echo "wrote $RPM_CHECKSUM"
echo "signing: not-applicable (Linux packages are unsigned; SHA-256 only)"
