# Builds Jellyfin (server + web client) from source for linux/amd64, modelled on the official
# jellyfin-packaging image. The Intel/Mali OpenCL tone-mapping runtimes of the official image are
# left out; hardware transcoding through jellyfin-ffmpeg (VAAPI/NVENC) still works.
#
#   docker build --build-arg JELLYFIN_VERSION=12.4 -t jellyfin-upstream .
#
# The web client lives in jellyfin/jellyfin-web; WEB_REF is its tag matching the server tag.

ARG JELLYFIN_VERSION=0.0.0
ARG WEB_REF=master

#
# Web client
#
FROM node:24-alpine3.23 AS web
ARG WEB_REF
ARG JELLYFIN_VERSION
ENV JELLYFIN_VERSION=${JELLYFIN_VERSION}
RUN apk add --no-cache git autoconf automake libtool g++ make nasm libpng-dev gifsicle python3
RUN git clone --depth 1 --branch "${WEB_REF}" https://github.com/jellyfin/jellyfin-web.git /src
WORKDIR /src
RUN npm ci --no-audit --unsafe-perm \
 && npm run build:production \
 && mv dist /web

#
# Server
#
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS server
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1
WORKDIR /src
COPY . .
RUN dotnet publish Jellyfin.Server --runtime linux-x64 --configuration Release --self-contained \
    --output /server -p:DebugSymbols=false -p:DebugType=none

#
# Runtime image
#
FROM debian:trixie-slim
ARG JELLYFIN_VERSION

ENV DEBIAN_FRONTEND=noninteractive \
    LC_ALL=en_US.UTF-8 \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    JELLYFIN_DATA_DIR=/config \
    JELLYFIN_CACHE_DIR=/cache \
    JELLYFIN_CONFIG_DIR=/config/config \
    JELLYFIN_LOG_DIR=/config/log \
    JELLYFIN_WEB_DIR=/jellyfin/jellyfin-web \
    JELLYFIN_FFMPEG=/usr/lib/jellyfin-ffmpeg/ffmpeg \
    XDG_CACHE_HOME=/cache \
    MALLOC_TRIM_THRESHOLD_=131072 \
    HEALTHCHECK_URL=http://localhost:8096/health \
    NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,video,utility

# jellyfin-ffmpeg comes from the Jellyfin apt repository.
RUN apt-get update \
 && apt-get install --no-install-recommends --no-install-suggests --yes ca-certificates gnupg curl \
 && curl -fsSL https://repo.jellyfin.org/jellyfin_team.gpg.key | gpg --dearmor -o /etc/apt/keyrings/jellyfin.gpg \
 && printf 'Types: deb\nURIs: https://repo.jellyfin.org/master/debian\nSuites: trixie\nComponents: main\nArchitectures: amd64\nSigned-By: /etc/apt/keyrings/jellyfin.gpg\n' > /etc/apt/sources.list.d/jellyfin.sources \
 && apt-get update \
 && apt-get install --no-install-recommends --no-install-suggests --yes \
      jellyfin-ffmpeg8 openssl locales libicu76 libfontconfig1 libfreetype6 libjemalloc2 libdrm2 \
      fonts-noto-cjk fonts-wqy-zenhei fonts-ipafont-gothic \
 && sed -i -e 's/# en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen && locale-gen \
 && mkdir -p /usr/lib/jellyfin \
 && ln -s /usr/lib/x86_64-linux-gnu/libjemalloc.so.2 /usr/lib/jellyfin/libjemalloc.so.2 \
 && apt-get remove --yes gnupg \
 && apt-get clean && apt-get autoremove --yes \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /config /cache && chmod 777 /config /cache

ENV LD_PRELOAD=/usr/lib/jellyfin/libjemalloc.so.2

COPY --from=server /server /jellyfin
COPY --from=web /web /jellyfin/jellyfin-web

LABEL org.opencontainers.image.source="https://github.com/TinkerStacks/jellyfin-upstream" \
      org.opencontainers.image.title="Jellyfin" \
      org.opencontainers.image.description="The Free Software Media System (built from upstream tags)" \
      org.opencontainers.image.version="${JELLYFIN_VERSION}"

EXPOSE 8096
VOLUME /config /cache
HEALTHCHECK --interval=30s --timeout=30s --start-period=10s --retries=3 \
  CMD curl -Lk -fsS "${HEALTHCHECK_URL}" || exit 1
ENTRYPOINT ["/jellyfin/jellyfin"]
