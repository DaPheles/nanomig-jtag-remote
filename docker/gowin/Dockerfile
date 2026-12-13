# Headless Gowin EDA build environment for NanoMig, mirroring NanoMig's CI (.github/workflows/build.yml).
# Gowin EDA itself is NOT part of the image: it is mounted from the host at /opt/gowin (see scripts/build_core.sh).
FROM ubuntu:24.04
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      grc libasound2t64 libnss3 libgl1 libglu1-mesa libfontconfig1 libfreetype6 \
      libxrender1 libxcomposite1 libxdamage1 libxrandr2 libxtst6 \
      libxi6 libxss1 libxkbcommon-x11-0 libxfixes3 libdbus-1-3 libglib2.0-0t64 libgssapi-krb5-2 libxcb-cursor0 ca-certificates \
 && rm -rf /var/lib/apt/lists/*
ENV QT_QPA_PLATFORM=offscreen
WORKDIR /work
CMD ["bash"]
