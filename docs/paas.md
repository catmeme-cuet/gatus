# 无挂载卷部署与对象存储配置同步

本镜像在 gatus 基础上内置 rclone 和入口脚本，配置文件保存在对象存储中，容器不依赖任何挂载卷，适用于重启后文件系统为空的 PaaS 环境。

## 同步行为

容器启动时从 `SYNC_REMOTE` 指定的对象存储路径拉取 `latest.yaml` 覆盖本地配置 `/config/config.yaml`。如果远端不存在 `latest.yaml`，视为首次启动，此时把镜像内自带的配置上传为第一版。

配置生效后，入口脚本每 `SYNC_INTERVAL` 秒计算一次本地配置文件的 sha256。与内存中上次同步的哈希一致时直接跳过；不一致时先上传带 UTC 时间戳的历史副本 `history/config-<timestamp>.yaml`，再更新 `latest.yaml`，最后删除超出 `SYNC_KEEP` 份的最旧历史副本。上传失败时不更新内存哈希，下一轮自动重试。若内存中没有上次同步的哈希，会先与远端 `latest.yaml` 比较，内容一致时只记录哈希不上传。

对象存储上的目录结构如下：

```text
<SYNC_REMOTE>/latest.yaml
<SYNC_REMOTE>/history/config-20260101T120000Z.yaml
```

gatus 自身每 30 秒轮询一次配置文件 mtime 并热重载。容器内修改配置时，建议在配置中加入 `skip-invalid-config-update: true`，避免写入无效配置时 gatus 直接退出并反复崩溃。修改方式是通过 PaaS 的 exec 或终端编辑容器内的 `/config/config.yaml`。

endpoint 状态和告警触发记录默认存储在内存中，容器重启后丢失，不在本脚本的同步范围内。需要持久化时请在 gatus 配置中使用外部数据库作为 storage。

## 环境变量

对象存储通过 rclone 环境变量定义 remote，remote 名称固定为 `obj`，对应环境变量前缀 `RCLONE_CONFIG_OBJ_`。以下是 S3 兼容存储的示例，尖括号内容替换为实际值：

```text
RCLONE_CONFIG_OBJ_TYPE=s3
RCLONE_CONFIG_OBJ_PROVIDER=Other
RCLONE_CONFIG_OBJ_ACCESS_KEY_ID=<access-key-id>
RCLONE_CONFIG_OBJ_SECRET_ACCESS_KEY=<secret-access-key>
RCLONE_CONFIG_OBJ_ENDPOINT=<https://s3.example.com>
RCLONE_CONFIG_OBJ_REGION=<region>
SYNC_REMOTE=obj:<bucket>/<prefix>
```

`RCLONE_CONFIG_OBJ_PROVIDER` 按存储类型填写：AWS S3 填 `AWS`，Cloudflare R2 填 `Cloudflare`，其他 S3 兼容存储（MinIO 等）填 `Other`。MinIO 等要求 path-style 访问时增加 `RCLONE_CONFIG_OBJ_FORCE_PATH_STYLE=true`。

| 环境变量 | 默认值 | 说明 |
| --- | --- | --- |
| `SYNC_REMOTE` | 无，必填 | 对象存储路径，格式 `<remote>:<bucket>/<prefix>` |
| `SYNC_INTERVAL` | `60` | 本地配置变化检测间隔，单位秒 |
| `SYNC_KEEP` | `10` | `history/` 下保留的历史副本份数 |
| `GATUS_CONFIG_PATH` | `/config/config.yaml` | 本地配置文件路径，仅支持单个文件 |

## 镜像地址

镜像发布在 GHCR：`ghcr.io/catmeme-cuet/gatus:latest`，每次构建同时推送对应的 `sha-<commit>` 标签。
