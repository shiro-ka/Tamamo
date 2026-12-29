#!/bin/bash

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=$1

dnf -y install rpm-build 'dnf5-command(builddep)' 'dnf5-command(download)'
mkdir -p /tmp/wlroots "$out"
cd /tmp/wlroots
dnf download --source wlroots
rpm -i wlroots-*.src.rpm

top=$(rpm --eval '%{_topdir}')
spec=$top/SPECS/wlroots.spec
cp "$here/late-commit.patch" "$here/capture-extents.patch" "$top/SOURCES/"
last=$(grep -nE '^(Source|Patch)[0-9]*:' "$spec" | tail -1 | cut -d: -f1)
sed -i "${last}a Patch50: late-commit.patch\nPatch51: capture-extents.patch" "$spec"
sed -i -E 's/^(Release:.*)$/\1.tamamo/' "$spec"

dnf -y builddep "$spec"
rpmbuild -bb --nocheck --noclean --define "optflags $(rpm --eval %{optflags}) -Wno-error=switch" "$spec"
grep -q activated_serial "$top"/BUILD/wlroots-*/wlroots-*/types/wlr_input_method_v2.c
grep -q "if (!node->enabled) {" "$top"/BUILD/wlroots-*/wlroots-*/types/ext_image_capture_source_v1/scene.c
find "$top/RPMS" -name 'wlroots-[0-9]*.rpm' -exec cp {} "$out/" \;
ls "$out"/wlroots-*.rpm
