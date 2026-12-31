#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Builds the newest stable Fedora kernel with patches/xe-l2-flush-5ms.patch.
# Runs as root inside a throwaway Fedora container. The Fedora release is the one of the container.
#   build.sh version   print the version of the newest source package
#   build.sh prep      unpack and patch only, a quick check
#   build.sh build     build the packages into /out
# If /ccache is mounted, compiled files are kept there and reused by the next build.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
patch=$here/patches/xe-l2-flush-5ms.patch
buildid=.xe5ms2
top=${TOPDIR:-/build}
file=drivers/gpu/drm/xe/xe_device.c

die() { echo "ERROR: $*" >&2; exit 1; }

latest() {
	dnf -q repoquery --latest-limit=1 --arch=x86_64 --qf '%{sourcerpm}\n' kernel-core | tail -n 1 | sed 's/\.src\.rpm$//'
}

case ${1:-} in
version) latest; exit ;;
prep|build) mode=$1 ;;
*) sed -n '3,9p' "$0"; exit 2 ;;
esac

. /etc/os-release
nvr=${NVR:-$(latest)}
[[ $nvr =~ ^kernel-[0-9]+\.[0-9]+\.[0-9]+-[0-9]+\.fc$VERSION_ID$ ]] || die "unexpected version: '$nvr'"
echo "== $nvr + $buildid"

# the image can be older than the repositories, and mixed versions break tools such as zstd
dnf -y -q upgrade >/dev/null
dnf -y -q install rpm-build git-core dnf5-plugins >/dev/null
mkdir -p "$top"/{SOURCES,SPECS,BUILD,RPMS,SRPMS,dl}
dnf -q download --source --enablerepo=fedora-source --enablerepo=updates-source --destdir "$top/dl" "$nvr" >/dev/null
src=$top/dl/$nvr.src.rpm
# the Fedora image already has the release key in its RPM database
rpm -q gpg-pubkey >/dev/null || die "no signing key in this container"
sig=$(rpmkeys --checksig "$src") || true
echo "$sig"
[[ $sig == *": digests signatures OK" ]] || die "bad or missing Fedora signature"
rpm -i --define "_topdir $top" "$src"

spec=$top/SPECS/kernel.spec
cp "$patch" "$top/SOURCES/linux-kernel-test.patch"
sed -i "s/^# define buildid \.local$/%define buildid $buildid/" "$spec"
grep -q "^%define buildid $buildid\$" "$spec" || die "could not set the build id, the spec file has changed"

# Do not add "--without debuginfo": the spec file then also changes the kernel config (no BTF, no sched_ext).
opts=(--define "_topdir $top" --target x86_64 --with baseonly --without doc
	--without headers --without cross_headers --without ynl --without efiuki --without kabichk)
deps=()
for o in baseonly; do deps+=(--define "_with_$o 1"); done
for o in doc headers cross_headers ynl efiuki kabichk; do deps+=(--define "_without_$o 1"); done
dnf -y -q builddep "${deps[@]}" "$spec" >/dev/null

# sha512hmac needs the kernel's crypto sockets, which SELinux blocks in a container.
# Then OpenSSL calculates the same checksum, with the fixed key of that tool.
if ! (cd /etc && sha512hmac os-release) >/dev/null 2>&1; then
	dnf -y -q install openssl >/dev/null
	cat >/usr/local/bin/sha512hmac <<'EOF'
#!/bin/bash
set -euo pipefail
[ $# = 1 ] && [ -f "$1" ]
sum=$(openssl dgst -sha512 -hmac FIPS-FTW-RHT2009 -r "$1")
echo "${sum%% *}  $1"
EOF
	chmod 755 /usr/local/bin/sha512hmac
	hash -r
	(cd /etc && sha512hmac os-release) >/dev/null || die "sha512hmac does not work"
	echo "== sha512hmac: using OpenSSL"
fi

if [ -d /ccache ]; then
	dnf -y -q install ccache >/dev/null
	export CCACHE_DIR=/ccache CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-20G}" CCACHE_COMPILERCHECK=content
	# the build folder name holds the kernel version: do not let it spoil the hits
	export CCACHE_BASEDIR="$top" CCACHE_NOHASHDIR=1
	export PATH="/usr/lib64/ccache:$PATH"
	ccache --zero-stats >/dev/null
	trap 'ccache --show-stats' EXIT
fi

# first unpack and patch only, and stop if the change is not in the source
rpmbuild -bp "${opts[@]}" "$spec" >"$top/prep.log" 2>&1 || { tail -n 40 "$top/prep.log"; die "prep failed"; }
tree=$(find "$top/BUILD" -path "*/$file" -print -quit)
[ -n "$tree" ] || die "source file not found"
grep -A2 'XE2_GLOBAL_INVAL, 0x1);' "$tree"
grep -q 'XE2_GLOBAL_INVAL, 0x1, 0x0, 5000, NULL, true' "$tree" || die "the patch is not in the source tree"
echo "== patch is in"
[ "$mode" = prep ] && exit 0
rm -rf "$top/BUILD"/*

rpmbuild -bb "${opts[@]}" "$spec"

# the config has to be the one of Fedora
core=$(find "$top/RPMS" -name 'kernel-core-*.rpm' -print -quit)
config=$(rpm2cpio "$core" | cpio -i --quiet --to-stdout './lib/modules/*/config')
for o in DEBUG_INFO_BTF DEBUG_INFO_BTF_MODULES SCHED_CLASS_EXT; do
	grep -q "^CONFIG_$o=y$" <<<"$config" || die "CONFIG_$o is missing, this is not the Fedora config"
done
echo "== config ok"

rpmbuild -bs "${opts[@]}" "$spec"
mkdir -p /out
find "$top/RPMS" "$top/SRPMS" -name '*.rpm' ! -name '*-debug*' ! -name '*-internal-*' ! -name '*-selftests-*' -exec cp -t /out {} +
(cd /out && sha256sum -- *.rpm >SHA256SUMS && ls -lh)
