ARG BASE_IMAGE=ghcr.io/ublue-os/kinoite-main@sha256:28dfacf76ef76bfa28839a0e25ac52251306bf313369a715800889539935319e
ARG AKMODS_IMAGE=scratch

FROM ${AKMODS_IMAGE} AS akmods

FROM quay.io/fedora/fedora:44 AS tamamo-build
ARG ZIG_VERSION=0.17.1
ARG ZIG_SHA256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
RUN set -eu; \
    command -v xz >/dev/null || dnf -y install xz; \
    f="zig-x86_64-linux-${ZIG_VERSION}.tar.xz"; \
    for m in $(curl -fsSL --max-time 30 https://ziglang.org/download/community-mirrors.txt | shuf) "https://ziglang.org/download/${ZIG_VERSION}"; do \
        if curl -fsSL --connect-timeout 10 --speed-limit 500000 --speed-time 15 --max-time 300 -o "/tmp/$f" "$m/$f?source=tamamo" && echo "${ZIG_SHA256}  /tmp/$f" | sha256sum -c -; then break; fi; \
        rm -f "/tmp/$f"; \
    done; \
    test -f "/tmp/$f"; \
    mkdir /opt/zig; \
    tar -xJf "/tmp/$f" -C /opt/zig --strip-components=1; \
    rm "/tmp/$f"
COPY tamamo /src
RUN cd /src && /opt/zig/zig build test && /opt/zig/zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux --prefix /out

FROM quay.io/fedora/fedora:45 AS apps-build
RUN dnf -y install SDL3-devel wayland-devel && dnf clean all
COPY --from=tamamo-build /opt/zig /opt/zig
RUN set -eu; \
    for u in \
        ziglang/translate-c/archive/02ff0c523fb92a38939b04d0145c4a9602a74d56 \
        Vexu/arocc/archive/d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b; \
    do \
        curl -fsSL --retry 8 --retry-all-errors -o /tmp/part.tar.gz "https://github.com/$u.tar.gz"; \
        mkdir /tmp/part; \
        tar xzf /tmp/part.tar.gz -C /tmp/part --strip-components=1; \
        /opt/zig/zig fetch /tmp/part; \
        rm -r /tmp/part /tmp/part.tar.gz; \
    done
COPY lib /src/lib
COPY apps /src/apps
COPY licenses /src/licenses
RUN set -eu; \
    for a in edit files lock monitor panel settings shot store tank term view wm; do \
        cd /src/apps/$a; \
        if [ $a = wm ]; then f=; else f=-fsys=sdl3; fi; \
        n=1; \
        until timeout 300 /opt/zig/zig build --fetch $f; do \
            [ $n -lt 6 ]; \
            sleep $((n * 20)); \
            n=$((n + 1)); \
        done; \
    done; \
    for a in lib apps/wm; do \
        cd /src/$a; \
        /opt/zig/zig build test --summary failures; \
    done; \
    for a in edit files monitor panel settings shot store tank term view; do \
        cd /src/apps/$a; \
        /opt/zig/zig build test -fsys=sdl3 --summary failures; \
    done; \
    cd /src/apps/wm; \
    /opt/zig/zig build -Doptimize=ReleaseFast -Dcpu=x86_64_v3 --prefix /out; \
    for a in edit files lock monitor panel settings shot store tank term view; do \
        cd /src/apps/$a; \
        if [ $a = lock ]; then o=ReleaseSafe; else o=ReleaseFast; fi; \
        /opt/zig/zig build -fsys=sdl3 -Doptimize=$o -Dcpu=x86_64_v3 --prefix /out; \
    done

FROM quay.io/fedora/fedora:45 AS wlroots-build
COPY build_files/wlroots /src
RUN /src/build.sh /out

FROM quay.io/fedora/fedora:45 AS river-build
COPY build_files/river /src
RUN /src/build.sh /out

# Base Image
FROM ${BASE_IMAGE}
## Other possible base images include:
# FROM ghcr.io/ublue-os/bazzite:testing
# FROM ghcr.io/ublue-os/aurora:stable
# FROM ghcr.io/ublue-os/bluefin-nvidia-open:stable
# 
# ... and so on, here are more base images
# Universal Blue Images: https://github.com/orgs/ublue-os/packages
# Fedora base image: quay.io/fedora/fedora-bootc:44
# CentOS base images: quay.io/centos-bootc/centos-bootc:stream10

### [IM]MUTABLE /opt
## Some bootable images, like Fedora, have /opt symlinked to /var/opt, in order to
## make it mutable/writable for users. However, some packages write files to this directory,
## thus its contents might be wiped out when bootc deploys an image, making it troublesome for
## some packages. Eg, google-chrome, docker-desktop.
##
## Uncomment the following line if one desires to make /opt immutable and be able to be used
## by the package manager.

# RUN rm /opt && mkdir /opt

### MODIFICATIONS
## make modifications desired in your image and install packages by modifying the build.sh script
## the following RUN directive does all the things required to run "build.sh" as recommended.

ARG NVIDIA=""

RUN --mount=type=bind,source=build_files,target=/ctx \
    --mount=type=bind,source=system_files,target=/ctx-system \
    --mount=type=bind,source=cosign.pub,target=/ctx-cosign.pub \
    --mount=type=bind,source=licenses,target=/ctx-licenses \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    --mount=type=bind,from=akmods,source=/,target=/tmp/akmods \
    --mount=type=bind,from=wlroots-build,source=/out,target=/ctx-wlroots \
    --mount=type=bind,from=river-build,source=/out,target=/ctx-river \
    /ctx/build.sh

COPY --from=tamamo-build /out/bin/tamamo /usr/bin/tamamo
COPY --from=apps-build /out/bin/ /usr/bin/
COPY --from=apps-build /out/share/licenses/tamamo/ /usr/share/licenses/tamamo/

ARG TAMAMO_VERSION=0
ARG GIT_SHA=""
RUN --mount=type=bind,source=build_files,target=/ctx \
    /ctx/check.sh && /ctx/image-info.sh

### LINTING
## Verify final image and contents are correct.
RUN bootc container lint
