# syntax=docker/dockerfile:1

ARG GOST_VERSION=v3.3.3

FROM golang:1.26-alpine AS gost-build

ARG GOST_VERSION
RUN apk add --no-cache git \
    && git clone --depth 1 --branch "${GOST_VERSION}" https://github.com/go-gost/gost.git /src

WORKDIR /src

RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/gost ./cmd/gost

FROM ruby:3.4-alpine

COPY --from=gost-build /out/gost /usr/local/bin/gost

WORKDIR /app

COPY bin/ /app/bin/
COPY lib/ /app/lib/

RUN chmod +x /app/bin/gostmulti \
    && ln -s /app/bin/gostmulti /usr/local/bin/gostmulti

CMD ["gostmulti", "--help"]
