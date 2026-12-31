# Fedora kernel with a longer xe L2 flush timeout

Unofficial builds of the newest stable **Fedora 45** kernel (x86_64) with one small patch for Intel Battlemage (Arc B570/B580).

**The problem:** the `xe` driver waits at most 1 ms for a GPU cache flush. If the flush takes longer, the driver goes on anyway, and a display output can freeze. See [drm/xe issue 6097](https://gitlab.freedesktop.org/drm/xe/kernel/-/issues/6097).

**The patch:** ["drm/xe: Bump xe_device_l2_flush even higher"](https://patchwork.freedesktop.org/series/155972/) by Maarten Lankhorst (October 2025). It waits up to 5 ms and logs every timeout instead of only the first one. It has not been merged upstream. It may not help with every freeze.

## How it works

A GitHub Action looks once a day for a new stable Fedora kernel. If there is one, it

1. downloads Fedora's source package and checks its signature,
2. adds [the patch](patches/xe-l2-flush-5ms.patch), and stops if it no longer applies,
3. builds the packages and puts them under Releases.

The kernel is built with Fedora's own spec file and config. The patch and the version suffix are the only changes.

This repository holds only the patch and the scripts, not a copy of the kernel. GitHub turns off scheduled runs after 60 days without activity in a public repository; they can be turned on again under Actions.

## Install

Secure Boot has to be off, because these packages are not signed with a trusted key. In an empty folder, with the tag of the release you want:

```bash
gh release download TAG --repo pangramm/fedora-kernel-xe5ms --pattern '*.x86_64.rpm' --pattern SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS
sudo dnf install ./kernel-7*.rpm ./kernel-core-*.rpm ./kernel-modules-*.rpm
```

It is installed next to the normal Fedora kernels, which stay in the boot menu. A later Fedora kernel update does not have the patch, so install the matching build again.

Remove it (boot another kernel first):

```bash
sudo dnf remove 'kernel*xe5ms*'
```

## Build it yourself

```bash
mkdir -p out ccache
podman run --rm -e RPM_BUILD_NCPUS=12 -v "$PWD/build.sh:/repo/build.sh:ro,Z" -v "$PWD/patches:/repo/patches:ro,Z" \
  -v "$PWD/out:/out:Z" -v "$PWD/ccache:/ccache:Z" docker.io/library/fedora:45 bash /repo/build.sh build
```

`RPM_BUILD_NCPUS` is the number of parallel jobs. The `ccache` folder (up to 20 GB) keeps compiled files, so that later builds can be faster. It can be deleted at any time.

## License and warranty

The kernel, the patch and the scripts are under GPL-2.0-only. No warranty: use it at your own risk. This project is not connected to Fedora or Intel; please do not report problems with these builds to Fedora.
