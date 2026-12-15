# syntax=docker/dockerfile:1

# 使用构建机原生架构的 Go 镜像编译, 通过 GOOS/GOARCH 交叉编译目标平台二进制
FROM --platform=$BUILDPLATFORM golang:1.26-alpine AS builder
ARG TARGETOS=linux
ARG TARGETARCH
WORKDIR /app
COPY . ./
RUN go mod tidy -diff
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -a -installsuffix cgo -o gatus .

# 运行镜像内置 rclone 和入口脚本, 配置通过对象存储同步, 不依赖挂载卷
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
