# syntax=docker/dockerfile:1

ARG GOST_VERSION=v3.3.3
ARG S6_OVERLAY_VERSION=3.2.3.2

FROM golang:1.26-alpine AS gost-build

ARG GOST_VERSION
RUN apk add --no-cache git \
    && git clone --depth 1 --branch "${GOST_VERSION}" https://github.com/go-gost/gost.git /src

WORKDIR /src

RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/gost ./cmd/gost

FROM ruby:3.4-alpine

ARG S6_OVERLAY_VERSION

# s6-overlay's CMDSIG helper passes "--" to kill, which busybox sh rejects with
# "invalid number '--'" even though it still delivers the signal. Remove the
# unnecessary option terminator after installing s6-overlay.
RUN apk add --no-cache xz \
    && set -eu; \
       case "$(uname -m)" in \
         x86_64) s6_arch="x86_64" ;; \
         aarch64) s6_arch="aarch64" ;; \
         armv7l) s6_arch="arm" ;; \
         armv6l) s6_arch="armhf" ;; \
         i386|i486|i586|i686) s6_arch="i686" ;; \
         riscv64) s6_arch="riscv64" ;; \
         s390x) s6_arch="s390x" ;; \
         *) echo "unsupported architecture for s6-overlay: $(uname -m)" >&2; exit 1 ;; \
       esac; \
       base="https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}"; \
       for archive in s6-overlay-noarch.tar.xz "s6-overlay-${s6_arch}.tar.xz"; do \
         wget -q -O "/tmp/${archive}" "${base}/${archive}"; \
         wget -q -O "/tmp/${archive}.sha256" "${base}/${archive}.sha256"; \
         (cd /tmp && sha256sum -c "${archive}.sha256"); \
         tar -C / -Jxpf "/tmp/${archive}"; \
         rm -f "/tmp/${archive}" "/tmp/${archive}.sha256"; \
       done; \
       sed -i 's/ -- "\$pid"/ "\$pid"/' /package/admin/s6-overlay/etc/s6-linux-init/skel/CMDSIG

COPY --from=gost-build /out/gost /usr/local/bin/gost

WORKDIR /app

COPY bin/ /app/bin/
COPY lib/ /app/lib/
COPY container/entrypoint.sh /usr/local/bin/docker-entrypoint
COPY container/reload-controller.rb /usr/local/bin/gostmulti-reload-controller
COPY container/init-config.sh /usr/local/bin/gostmulti-init-config
COPY container/rootfs/ /

RUN chmod +x /app/bin/gostmulti \
      /usr/local/bin/docker-entrypoint \
      /usr/local/bin/gostmulti-reload-controller \
      /usr/local/bin/gostmulti-init-config \
      /etc/s6-overlay/s6-rc.d/gost/run \
    && ln -s /app/bin/gostmulti /usr/local/bin/gostmulti

ENV S6_KEEP_ENV=1 \
    S6_BEHAVIOUR_IF_STAGE2_FAILS=2 \
    S6_CMD_RECEIVE_SIGNALS=1

ENTRYPOINT ["/usr/local/bin/docker-entrypoint"]
