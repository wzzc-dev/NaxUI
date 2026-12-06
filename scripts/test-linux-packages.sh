#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ "$(uname -s)" != "Linux" || "$(uname -m)" != "x86_64" ]]; then
    echo "skip: Linux package install test requires Linux x86_64; this host reports $(uname -s) $(uname -m)."
    exit 0
fi

DEB="$(find "$ROOT/dist" -maxdepth 1 -name 'naxui_*_*.deb' -print -quit 2>/dev/null || true)"
RPM="$(find "$ROOT/dist" -maxdepth 1 -name 'naxui-*-1.*.rpm' -print -quit 2>/dev/null || true)"
if [[ -z "$DEB" || -z "$RPM" ]]; then
    echo "error: run scripts/package-linux-packages.sh before this test" >&2
    exit 2
fi

if [[ "$(id -u)" -eq 0 ]]; then
    SUDO=()
else
    if ! command -v sudo >/dev/null 2>&1; then
        echo "error: root or sudo is required to install the test packages" >&2
        exit 2
    fi
    SUDO=(sudo)
fi

for tool in dpkg dpkg-deb rpm sha256sum; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: ${tool} is required for the Linux package install test" >&2
        exit 2
    fi
done
if ! command -v xvfb-run >/dev/null 2>&1; then
    echo "error: xvfb-run is required for the Linux package runtime test" >&2
    exit 2
fi

cleanup() {
    (
        cd "$ROOT/dist"
        sha256sum -c "$(basename "$DEB").sha256" >/dev/null 2>&1 || true
        sha256sum -c "$(basename "$RPM").sha256" >/dev/null 2>&1 || true
    )
    "${SUDO[@]}" dpkg -r naxui >/dev/null 2>&1 || true
    "${SUDO[@]}" rpm -e naxui >/dev/null 2>&1 || true
}
trap cleanup EXIT

(
    cd "$ROOT/dist"
    sha256sum -c "$(basename "$DEB").sha256"
    sha256sum -c "$(basename "$RPM").sha256"
)

echo "installing Debian package $(basename "$DEB")"
"${SUDO[@]}" dpkg -i "$DEB"
if ! dpkg-query -W -f='${Status}\n' naxui | grep -q 'install ok installed'; then
    echo "error: dpkg did not report naxui as installed" >&2
    exit 1
fi
if [[ "$(readlink -f /usr/bin/naxui)" != "/opt/naxui/naxui-native" ]]; then
    echo "error: /usr/bin/naxui does not resolve to /opt/naxui/naxui-native" >&2
    exit 1
fi
if ! grep -q '^version = "'"$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/package.toml")"'"$' /usr/share/doc/naxui/package.toml; then
    echo "error: installed package.toml version does not match package.toml" >&2
    exit 1
fi
NAXUI_SMOKE_BIN=/usr/bin/naxui "$ROOT/tests/smoke/native_smoke.sh"
echo "Debian package installed, resolved, and passed the native Xvfb smoke"
"${SUDO[@]}" dpkg -r naxui

if [[ ! -f /var/lib/rpm/Packages ]]; then
    "${SUDO[@]}" rpm --initdb
fi
echo "installing RPM package $(basename "$RPM")"
"${SUDO[@]}" rpm -i --nodeps --replacepkgs "$RPM"
if ! "${SUDO[@]}" rpm -q naxui >/dev/null 2>&1; then
    echo "error: rpm did not report naxui as installed" >&2
    exit 1
fi
if [[ "$(readlink -f /usr/bin/naxui)" != "/opt/naxui/naxui-native" ]]; then
    echo "error: /usr/bin/naxui does not resolve to /opt/naxui/naxui-native after RPM install" >&2
    exit 1
fi
NAXUI_SMOKE_BIN=/usr/bin/naxui "$ROOT/tests/smoke/native_smoke.sh"
echo "RPM package installed, resolved, and passed the native Xvfb smoke"
"${SUDO[@]}" rpm -e naxui

if [[ -e /usr/bin/naxui || -e /opt/naxui/naxui-native ]]; then
    echo "error: package removal left /usr/bin/naxui or /opt/naxui/naxui-native behind" >&2
    exit 1
fi

echo "linux-packages-install-test: PASS"
