#!/bin/bash

set -euo pipefail

from=https://github.com/shiro-ka/Font-Aq/releases/download/v0.1
license=https://raw.githubusercontent.com/shiro-ka/Font-Aq/40729ab/OFL.txt
to=/usr/share/fonts/font-aq

mkdir -p "${to}" /usr/share/licenses/font-aq
while read -r sum weight; do
    curl -fsSL --retry 8 --retry-all-errors -o "${to}/FontAqUI-${weight}.ttf" "${from}/FontAqUI-${weight}.ttf"
    sha256sum -c - <<< "${sum}  ${to}/FontAqUI-${weight}.ttf"
done << 'EOF2'
e096246e0b93577e164d92a89b24c1ef57ab214d42f521ab3735292a35bf6d3c Regular
3711513ad4ead9d002132f8937324d636c8214496c8fa10587739591fa1b2a13 Medium
5259c4ee11a5d7b7ed6be656ab04455dbe3d47f6dc849e1468da6a824604a271 Bold
EOF2
curl -fsSL --retry 8 --retry-all-errors -o /usr/share/licenses/font-aq/OFL.txt "${license}"
grep -q "SIL OPEN FONT LICENSE" /usr/share/licenses/font-aq/OFL.txt
chmod 644 "${to}"/*.ttf /usr/share/licenses/font-aq/OFL.txt
fc-cache -f "${to}"
glib-compile-schemas /usr/share/glib-2.0/schemas
