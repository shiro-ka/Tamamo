#!/bin/bash

set -ouex pipefail

IMAGE_NAME=kinoite AKMODNV_PATH=/tmp/akmods/rpms MULTILIB=0 /tmp/akmods/rpms/ublue-os/nvidia-install.sh
rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json
ln -sf libnvidia-ml.so.1 /usr/lib64/libnvidia-ml.so
install -Dm644 /ctx/nvidia/80-nvidia-pm.rules /usr/lib/udev/rules.d/80-nvidia-pm.rules
install -Dm644 /ctx/nvidia/nvidia-power.conf /usr/lib/modprobe.d/nvidia-power.conf
install -Dm644 /ctx-licenses/bazzite/LICENSE /usr/share/licenses/tamamo/bazzite/LICENSE
systemctl enable nvidia-powerd.service
systemctl disable nvidia-persistenced.service
