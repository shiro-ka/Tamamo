#!/bin/bash

set -uo pipefail

bad=0
miss() {
    echo "missing: $*" >&2
    bad=1
}

commands=(
    7z awk bluetoothctl brightnessctl busctl cut dbus-update-activation-environment env ffmpegthumbnailer
    flatpak gio grep grim gsettings gzip kreadconfig6 kwriteconfig6 loginctl nmcli notify-send pactl pkill playerctl pw-dump pw-play rfkill river
    rpm-ostree setsid sh slurp startplasma-wayland swayidle swaylock systemctl systemd-inhibit tail tamamo tar unar wl-copy
    wlopm wlr-randr wpctl xdg-open xdg-user-dir xrdb
)
for name in "${commands[@]}"; do
    command -v "${name}" > /dev/null || miss "command ${name}"
done

files=(
    /usr/libexec/ibus-ui-gtk3
    /usr/share/fonts/font-aq/FontAqUI-Regular.ttf
    /usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc
    /usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga
)
for path in "${files[@]}"; do
    [[ -e "${path}" ]] || miss "file ${path}"
done

known=$(ldconfig -p)
for app in /usr/bin/tamamo-*; do
    while read -r lib; do
        [[ "${lib}" == libnvidia-ml.so.1 && -z "${NVIDIA:-}" ]] && continue
        grep -qF "${lib} (" <<< "${known}" || miss "library ${lib} for ${app}"
    done < <(grep -aoE 'lib[A-Za-z0-9_+.-]+\.so\.[0-9]+' "${app}" | sort -u)
done
while read -r line; do
    miss "${line}"
done < <(for app in /usr/bin/tamamo* /usr/bin/river; do ldd "${app}" 2>&1 | grep 'not found' | sed "s|^[[:space:]]*|${app}: |"; done)

for entry in /usr/share/applications/tamamo-*.desktop /usr/share/wayland-sessions/tamamo*.desktop; do
    [[ -e "${entry}" ]] || { miss "entry ${entry}"; continue; }
    run=$(sed -n 's/^Exec=\([^ ]*\).*/\1/p' "${entry}" | head -1)
    command -v "${run}" > /dev/null || miss "${run} for ${entry}"
done

for script in /usr/libexec/tamamo-*; do
    [[ -x "${script}" ]] || miss "permission to run ${script}"
    case $(head -1 "${script}") in
        '#!/bin/bash') bash -n "${script}" || miss "syntax ${script}" ;;
        '#!/bin/sh') sh -n "${script}" || miss "syntax ${script}" ;;
    esac
done

for name in dolphin konsole kate kwrite spectacle plasma-discover plasma-systemmonitor plasma-welcome khelpcenter kdebugsettings kjournald kfind krfb kcharselect kinfocenter kde-connect ark kwalletmanager5 htop nvtop; do
    rpm -q --quiet "${name}" && miss "removal of ${name}"
done
grep -qx 'Exec=/usr/libexec/tamamo-show-files' /usr/share/dbus-1/services/tamamo-show-files.service || miss "FileManager1"
python3 -c 'from gi.repository import Gio, GLib' || miss "python3-gobject"

for name in river wlroots; do
    [[ -s "/usr/share/licenses/${name}/$(rpm -q --qf '%{SOURCERPM}' "${name}")" ]] || miss "source of ${name}"
done
for name in dvui freetype ghostty wayland zig; do
    compgen -G "/usr/share/licenses/tamamo/${name}/*" > /dev/null || miss "license of ${name}"
done
[[ -z "${NVIDIA:-}" || -s /usr/share/licenses/tamamo/bazzite/LICENSE ]] || miss "license of bazzite"

rpm -q river wlroots
exit "${bad}"
