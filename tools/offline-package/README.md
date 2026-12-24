# Windows 离线包工具

从仓库根目录执行 `my_package.bat`，或使用 `my_package.bat -Validate` 做无界面的配置读取自检。默认输出到仓库根目录的 `offline-package` 目录。

图形界面默认从当前 Docker Linux Engine 的本地镜像中打包 `.env` 配置所引用且已存在的镜像，不下载依赖或重新编译。安装包会检查后端镜像是否包含内置管理员初始化，缺少时只叠加当前 `src/backend/bisheng/common/init_data.py` 生成一层本地镜像。未启用的可选组件镜像缺失时会从包清单中略过；需升级该组件时，应先在打包机准备对应镜像。默认目标架构是 `amd64`，可从下拉框选择 `arm64`，但本地镜像必须与所选架构匹配。可填写 Web 宿主机端口，默认部署目录为 `/usr/local/yw_harness`。MySQL、Redis 和其他中间件仅绑定到 `127.0.0.1`，不开放公网宿主机端口，因此界面不提供它们的端口输入。

每次生成一个可直接上传 Linux 的归档文件。安装包命名为 `install-yw-harness-时间戳.tar.gz`，升级包命名为 `update-yw-harness-时间戳.tar.gz`。归档包含同名顶层目录，解压不会把脚本散落到当前目录。上传后执行 `tar -xzf 文件名.tar.gz -C 解压父目录`，进入生成的同名目录。安装包只包含 `install.sh` 和 `verify-install.sh`，升级包只包含 `upgrade.sh` 和 `verify-upgrade.sh`。

全新安装完成后使用管理员账号 `sysadmin` 和密码 `ywxx@123_admin` 登录，首次登录后立即修改密码。已有部署中的管理员密码不会被升级脚本重置。

解压后的目录按用途分组，根目录只放当前包所需的两个脚本。Compose 配置位于 `docker/`，镜像归档位于 `images/`，清单、校验文件和默认参数位于 `metadata/`。

归档中的入口如下：

- 安装包使用 `install.sh` 首次离线安装，由 `verify-install.sh` 自动校验。
- 升级包使用 `upgrade.sh --services backend,frontend` 选择组件升级，也可以省略参数使用包内 `upgrade-components.txt`。包含 `backend`（或 `all`）时，还必须提供维护确认的 `--confirm-store-id` 和 `--operator-id`，脚本会完成知识工具登记与权限校准。升级后由 `verify-upgrade.sh` 自动校验。

安装和升级均优先使用 `docker compose`，不可用时使用 `docker-compose`。升级只读取目标机现有 `.env`，保留端口、凭据和数据卷，不接受端口修改参数。

首次安装时，`bash install.sh` 用 Linux 宿主机的 `ip` 命令读取默认路由网卡的 IPv4，结合 Web 宿主机端口生成 `platform_auth.public_origin` 并加入 `allowed_browser_origins`。没有默认路由时，仅在有唯一可用 IPv4 时自动配置。安装日志会显示最终登录来源。配置处理使用包内后端镜像，无需联网或在宿主机安装 Python。

若通过域名、HTTPS 或其他网卡访问，首次安装时可执行 `BISHENG_PUBLIC_ORIGIN=https://ai.example.com bash install.sh`，请替换为实际浏览器入口，不带页面路径。显式指定的地址优先，其次保留模板中已有的 `public_origin`。复用已部署的配置包和升级时均不改动登录来源。
