# syntax=docker/dockerfile:1

# Use the build machine native Go image and cross-compile for the target platform.
FROM --platform=$BUILDPLATFORM golang:1.26-alpine AS builder
ARG TARGETOS=linux
ARG TARGETARCH
WORKDIR /app
COPY . ./
RUN go mod tidy -diff
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -a -installsuffix cgo -o gatus .

# Runtime image bundles rclone and an entrypoint that syncs the configuration with object storage,
# so the container does not need any mounted volume.
FROM alpine:3.25
RUN apk add --no-cache ca-certificates rclone
WORKDIR /
COPY --from=builder /app/gatus /gatus
COPY --from=builder /app/config.yaml /config/config.yaml
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh
ENV GATUS_CONFIG_PATH="/config/config.yaml"
ENV GATUS_LOG_LEVEL="INFO"
ENV PORT="8080"
EXPOSE ${PORT}
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
