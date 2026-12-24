# BiSheng 离线包部署

## Windows 从当前环境制作离线包（本地交付）

仓库根目录运行 `my_package.bat` 打开图形化工具。默认输出目录为仓库根目录下的 `offline-package`。每次生成一个可直接上传 Linux 的归档文件，安装包命名为 `install-yw-harness-时间戳.tar.gz`，升级包命名为 `update-yw-harness-时间戳.tar.gz`。归档使用当前 Docker Linux Engine 中已有的镜像，默认不重新下载依赖或重新编译。若后端镜像缺少内置管理员初始化，工具只会用当前源码叠加一层本地后端镜像，并在打包前校验。打包机架构需与所选的 Linux 目标架构一致。默认部署目录为 `/usr/local/yw_harness`，可在界面修改。

安装包可改 Web 宿主端口。安装包只发布 Web 端口。后端、MySQL、Redis 等服务通过 Docker 内部网络通信，不占用宿主机端口。升级模式可勾选服务组，端口输入会禁用；升级脚本读取目标机已有 `docker/.env`，保留其端口、凭据和数据卷。升级 backend 或选择全部组件时，需提供经维护流程确认的 Store ID 与操作人 ID，以完成知识工具登记和权限校准。升级前仍应按运维要求备份数据库，镜像回退不等于数据库迁移回退。

Linux 目标机上传归档后，执行 `tar -xzf 文件名.tar.gz -C 解压父目录`。安装过程会显示六个阶段，镜像校验和镜像导入阶段处理大文件时可能持续数分钟。归档会先创建一个与压缩包同名的目录。安装包只含 `install.sh` 和 `verify-install.sh`，执行 `bash install.sh`；升级包只含 `upgrade.sh` 和 `verify-upgrade.sh`，执行 `bash upgrade.sh --services 组件组`。Compose 配置放在 `docker/`，镜像归档放在 `images/`，清单、校验文件和默认参数放在 `metadata/`。目标 Linux 主机需预装 Docker、`docker compose` 或 `docker-compose`、Bash、gzip、SHA-256 工具和 curl，不需要 Python 3。全新安装完成后使用管理员账号 `sysadmin` 和密码 `ywxx@123_admin` 登录，首次登录后立即修改密码。安装和升级均不联网拉取镜像。完整实现说明见 [Windows 离线包工具](../tools/offline-package/README.md)。

流程：**联网电脑下载 → 拷贝整个目录 → 隔离服务器部署**。以下版本号仅为示例，以实际已发布版本为准。

Gateway 与基础服务复用同一凭据安装流程。使用包含 2026-12-01 Gateway 修复的重新构建发行包；已经发布的固定版本包不会随仓库代码更新而改变。

## 1. 在自己的电脑上下载

先取得交付提供的 `deploy.sh`（也可从 Nexus 指定版本目录下载该文件）。电脑需有 Bash、curl、Python 3，不需要 Docker；Windows 使用 WSL 或 Git Bash。在线 Docker Desktop 部署可直接执行 `docker/install.ps1`。

```bash
bash deploy.sh download --version 3.1.0 --arch amd64
```

需要 Gateway 时增加 `--gateway`：

```bash
bash deploy.sh download --version 3.1.0 --arch amd64 --gateway
```

版本号可带或不带 `v`。架构填写**部署服务器**的架构：x86_64 对应 `amd64`，aarch64 对应 `arm64`，与电脑架构无关。

命令会提示 Nexus 下载账号和密码，也可提前设置环境变量 `NEXUS_USER`、`NEXUS_PASS`。使用交付提供的只读下载账号。默认 Nexus 地址为 `https://nexus.dataelem.com`；内部地址不同可增加 `--base-url`。

脚本从 `raw-hosted/deploy/bisheng/<版本>/<架构>/download.json` 自动识别完整包或全部分卷，下载并校验。重复执行会跳过已校验文件；提示完成后得到 `bisheng-delivery-<版本>-<架构>/`，内含安装脚本、清单和包文件。自动入口要求所选版本已通过新打包流程发布该索引。

Gateway 镜像由该发行版本 `docker/docker-compose.yml` 及 `.env.example` 的实际配置确定，构建时拉取并归档；用户无需另选 Gateway 版本。

## 2. 拷贝到隔离服务器

将生成的 `bisheng-delivery-3.1.0-amd64/` **整个目录**通过 U 盘、移动硬盘或内网拷贝到服务器，不需要先合并分卷或解包。下载账号密码不会写入交付目录。

服务器需提前安装 Docker、Docker Compose V2、Bash、gzip 和 SHA256 工具；未安装时另行准备匹配服务器操作系统的离线安装介质。

## 3. 在隔离服务器部署

```bash
cd bisheng-delivery-3.1.0-amd64
bash deploy.sh install
```

需要 Gateway 时，使用下载了 Gateway 组件的目录，另准备 license 文件，替换实际路径和对外地址后执行：

```bash
cd bisheng-delivery-3.1.0-amd64
bash deploy.sh install --gateway \
  --license-file /opt/bisheng-secrets/license.txt \
  --public-url http://服务器IP:3001
```

脚本自动校验拷贝后的文件、识别完整包或分卷并直接解包，导入镜像、配置并启动服务。使用新版凭据安装器的发行包会保留终端交互，按原安装器提示设置密码并检查凭据。安装阶段不下载文件、不登录仓库、不拉取镜像；license 文件部署后需保留。

浏览器访问 `http://服务器IP:3001`。脚本结束时输出实际 `docker/` 部署目录，在该目录可查看状态和日志：

```bash
docker compose ps -a
docker compose logs --tail=100 backend backend_worker frontend
# 启用 Gateway 时额外检查初始化与授权结果
docker compose logs --tail=100 gateway-db-init gateway
```

本说明用于全新部署。模型、文档服务及任意 Vibe App 的额外镜像/依赖材料需按需另行离线准备；安装脚本将应用运行时配置为离线模式，缺少材料不会自动使用公网。
