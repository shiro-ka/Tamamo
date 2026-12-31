#!/bin/bash

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=$1

dnf -y install rpm-build 'dnf5-command(builddep)' 'dnf5-command(download)'
mkdir -p /tmp/river "$out"
cd /tmp/river
dnf download --source river
rpm -i river-*.src.rpm

top=$(rpm --eval '%{_topdir}')
spec=$top/SPECS/river.spec
cp "$here/toplevel-handle.patch" "$here/still-window.patch" "$here/farewell.patch" "$here/drag-modifiers.patch" "$here/repeated-press.patch" "$top/SOURCES/"
last=$(grep -nE '^(Source|Patch)[0-9]*:' "$spec" | tail -1 | cut -d: -f1)
sed -i "${last}a Patch50: toplevel-handle.patch\nPatch51: still-window.patch\nPatch52: farewell.patch\nPatch53: drag-modifiers.patch\nPatch54: repeated-press.patch" "$spec"
sed -i '/^%setup/a %patch -P 50 -p1\n%patch -P 51 -p1\n%patch -P 52 -p1\n%patch -P 53 -p1\n%patch -P 54 -p1\ngrep -q "assert(window.foreign_toplevel_handle == null)" river/Window.zig\ngrep -q "if (!still)" river/Window.zig\ngrep -q "farewell.depart" river/Window.zig\ngrep -q "keyboardSendModifiers" river/KeyboardGroup.zig\ngrep -q "keyboard.down" river/Keyboard.zig' "$spec"
grep -q '^%patch -P 50' "$spec"
grep -q '^%patch -P 51' "$spec"
grep -q '^%patch -P 52' "$spec"
grep -q '^%patch -P 53' "$spec"
grep -q '^%patch -P 54' "$spec"
sed -i -E 's/^(Release:.*)$/\1.tamamo/' "$spec"

dnf -y builddep "$spec"
rpmbuild -bb --nocheck --noclean "$spec"
find "$top/RPMS" -name 'river-[0-9]*.rpm' -exec cp {} "$out/" \;
ls "$out"/river-*.rpm
