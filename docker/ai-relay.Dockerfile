# The App's built-in model service (server/cmd/ledger-ai-relay).
#   docker build -f docker/ai-relay.Dockerfile -t ledger-ai-relay .
# Configuration is environment only; see docs/ai-relay.md.
FROM --platform=$BUILDPLATFORM golang:1.26-bookworm AS build
ARG TARGETOS
ARG TARGETARCH
WORKDIR /src/server
COPY server/go.mod server/go.sum ./
RUN go mod download
COPY server/ ./
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags="-s -w" -o /out/ledger-ai-relay ./cmd/ledger-ai-relay

# Static binary plus CA certificates for api.deepseek.com.
FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/ledger-ai-relay /ledger-ai-relay
ENV RELAY_DATA_DIR=/data
VOLUME /data
EXPOSE 8080
ENTRYPOINT ["/ledger-ai-relay"]
