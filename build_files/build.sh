#!/bin/bash

set -ouex pipefail

cp -rvf --preserve=mode,links,timestamps /ctx-system/. /
install -Dm644 /ctx-cosign.pub /etc/pki/containers/tamamo.pub

firefox=()
for package in firefox firefox-langpacks; do
    if rpm -q --quiet "${package}"; then
        firefox+=("${package}")
    fi
done
if (( ${#firefox[@]} )); then
    dnf5 remove -y "${firefox[@]}"
fi
dnf5 remove -y dolphin konsole kate kwrite spectacle plasma-systemmonitor plasma-discover plasma-discover-notifier \
    plasma-welcome khelpcenter kdebugsettings kjournald kfind krfb kcharselect kinfocenter kde-connect \
    ark kwalletmanager5 htop nvtop
dnf5 install -y tailscale ibus-mozc ibus-panel ffmpegthumbnailer glycin-thumbnailer papers-thumbnailer grim slurp swaylock brightnessctl playerctl swayidle wlopm xdg-desktop-portal-wlr wlr-randr unar 7zip poppler-glib glibc-gconv-extra /ctx-wlroots/wlroots-*.rpm /ctx-river/river-*.rpm
[[ $(rpm -q wlroots) == *tamamo* ]]
[[ $(rpm -q river) == *tamamo* ]]
install -Dm644 -t /usr/share/licenses/wlroots /ctx-wlroots/src/wlroots-*.src.rpm
install -Dm644 -t /usr/share/licenses/river /ctx-river/src/river-*.src.rpm
rm -f /usr/share/locale/*/LC_MESSAGES/xdg-user-dirs.mo
rm -f /usr/share/wayland-sessions/river.desktop
update-desktop-database /usr/share/applications
/ctx/font.sh
jq '.transports.docker["ghcr.io/shiro-ka"] = [{"type": "sigstoreSigned", "keyPath": "/etc/pki/containers/tamamo.pub", "signedIdentity": {"type": "matchRepository"}}]' /etc/containers/policy.json > /tmp/policy.json
mv /tmp/policy.json /etc/containers/policy.json
systemctl enable tamamo-flatpak-preinstall.service
systemctl enable tailscaled.service

FEDORA_VERSION_ID=$(. /usr/lib/os-release && echo "${VERSION_ID}")
cat > /usr/lib/os-release <<EOF2
NAME="Tamamo OS"
ID=tamamo
ID_LIKE=fedora
VERSION_ID=${FEDORA_VERSION_ID}
DEFAULT_HOSTNAME="tamamo"
EOF2
sed -i 's|^EFIDIR=.*|EFIDIR="fedora"|' /usr/sbin/grub2-switch-to-blscfg
grep -qx 'EFIDIR="fedora"' /usr/sbin/grub2-switch-to-blscfg

if [[ -n "${NVIDIA}" ]]; then
    /ctx/nvidia.sh
fi

mapfile -t kernels < <(dnf5 repoquery --installed --queryformat='%{evr}.%{arch}\n' kernel)
if (( ${#kernels[@]} != 1 )); then
    echo "expected one kernel, found: ${kernels[*]}" >&2
    exit 1
fi
KERNEL_VERSION=${kernels[0]}
DRACUT_NO_XATTR=1 dracut --no-hostonly --kver "${KERNEL_VERSION}" --reproducible --add ostree -f "/usr/lib/modules/${KERNEL_VERSION}/initramfs.img"
chmod 0600 "/usr/lib/modules/${KERNEL_VERSION}/initramfs.img"
