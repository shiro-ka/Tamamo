#!/bin/bash

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=$1

dnf -y install rpm-build 'dnf5-command(builddep)' 'dnf5-command(download)'
mkdir -p /tmp/river "$out/src"
cd /tmp/river
dnf download --source river
rpm -i river-*.src.rpm

top=$(rpm --eval '%{_topdir}')
spec=$top/SPECS/river.spec
cp "$here/toplevel-handle.patch" "$here/still-window.patch" "$here/farewell.patch" "$here/drag-modifiers.patch" "$here/repeated-press.patch" "$here/empty-preedit.patch" "$here/claimed-size.patch" "$top/SOURCES/"
last=$(grep -nE '^(Source|Patch)[0-9]*:' "$spec" | tail -1 | cut -d: -f1)
sed -i "${last}a Patch50: toplevel-handle.patch\nPatch51: still-window.patch\nPatch52: farewell.patch\nPatch53: drag-modifiers.patch\nPatch54: repeated-press.patch\nPatch55: empty-preedit.patch\nPatch56: claimed-size.patch" "$spec"
sed -i '/^%setup/a %patch -P 50 -p1\n%patch -P 51 -p1\n%patch -P 52 -p1\n%patch -P 53 -p1\n%patch -P 54 -p1\n%patch -P 55 -p1\n%patch -P 56 -p1\ngrep -q "assert(window.foreign_toplevel_handle == null)" river/Window.zig\ngrep -q "if (!still)" river/Window.zig\ngrep -q "farewell.depart" river/Window.zig\ngrep -q "keyboardSendModifiers" river/KeyboardGroup.zig\ngrep -q "keyboard.down" river/Keyboard.zig\ngrep -qF "preedit_text[0] != 0" river/InputRelay.zig\ngrep -q "claimedGeometry" river/XdgToplevel.zig' "$spec"
grep -q '^%patch -P 50' "$spec"
grep -q '^%patch -P 51' "$spec"
grep -q '^%patch -P 52' "$spec"
grep -q '^%patch -P 53' "$spec"
grep -q '^%patch -P 54' "$spec"
grep -q '^%patch -P 55' "$spec"
grep -q '^%patch -P 56' "$spec"
sed -i -E 's/^(Release:.*)$/\1.tamamo/' "$spec"

dnf -y builddep "$spec"
rpmbuild -ba --nocheck --noclean "$spec"
find "$top/RPMS" -name 'river-[0-9]*.rpm' -exec cp {} "$out/" \;
cp "$top"/SRPMS/river-*.tamamo.src.rpm "$out/src/"
ls "$out"/river-*.rpm "$out"/src/*
