FROM alpine:3.22.8@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS certificates
FROM ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b AS ubuntu

COPY --from=certificates /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
RUN sed -i 's|^URIs: .*|URIs: https://snapshot.ubuntu.com/ubuntu/20261127T180000Z|' \
    /etc/apt/sources.list.d/ubuntu.sources

FROM ubuntu AS fix-build

RUN apt-get update -o APT::Update::Error-Mode=any \
    && apt-get install -y --no-install-recommends gcc libc6-dev zip unzip \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src/mw4-linux-fix
COPY . .
RUN tools/make-release.sh \
    && archive=$(find dist -maxdepth 1 -type f -name 'mw4-linux-fix-*.zip' -print -quit) \
    && test -n "$archive" \
    && mkdir -p /opt/mw4-fix \
    && unzip -q "$archive" -d /opt/mw4-fix \
    && test -x /opt/mw4-fix/mw4-launch \
    && test -x /opt/mw4-fix/bin/codpatch \
    && test -s /opt/mw4-fix/bin/mw4-preload.so

FROM ubuntu AS proton

ARG PROTON_VERSION=GE-Proton11-14
ARG PROTON_SHA256=26bcea3324b68dee68bf6b9b005f4425cdb9c29872e126d790df5abfebe332a8
RUN apt-get update -o APT::Update::Error-Mode=any \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && curl --fail --location --retry 3 \
        "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/${PROTON_VERSION}/${PROTON_VERSION}-x86_64.tar.gz" \
        --output /tmp/proton.tar.gz \
    && echo "${PROTON_SHA256}  /tmp/proton.tar.gz" | sha256sum --check \
    && mkdir -p /opt/proton \
    && tar -xzf /tmp/proton.tar.gz --strip-components=1 -C /opt/proton

FROM ubuntu

RUN apt-get update -o APT::Update::Error-Mode=any && apt-get install -y --no-install-recommends \
        bash ca-certificates dbus fonts-dejavu-core libasound2t64 libdbus-1-3 libegl1 \
        libfontconfig1 libfreetype6 libgl1 libglib2.0-0t64 libgnutls30t64 \
        libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 libpulse0 libsdl2-2.0-0 \
        libudev1 libunwind8 libusb-1.0-0 libvulkan1 libx11-6 libxcomposite1 \
        libxcursor1 libxext6 libxfixes3 libxi6 libxinerama1 libxkbcommon0 libxrandr2 \
        procps pulseaudio-utils python3 util-linux vulkan-tools weston x11-utils xwayland \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -o 1000 -g 1000 /home/mw4 /game

COPY --from=proton --chown=1000:1000 /opt/proton /opt/proton
COPY --from=fix-build --chown=1000:1000 /opt/mw4-fix /opt/mw4-fix
COPY --chmod=0755 deploy/fenrir/entrypoint.sh /usr/local/bin/mw4-entrypoint
COPY --chmod=0755 deploy/fenrir/runtime.sh /usr/local/bin/mw4-runtime
COPY --chmod=0755 deploy/fenrir/session.py /usr/local/bin/mw4-session

ENV HOME=/home/mw4
USER 0:0
CMD ["/usr/local/bin/mw4-session"]
