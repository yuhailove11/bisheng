# Design: Windows 离线打包与升级工具

**关联**: [spec.md](./spec.md) · [tasks.md](./tasks.md)
**版本**: v3.2.0-beta1
**最后更新**: 2026-12-23

## 1. 目标与非目标

在 Windows 上以 PowerShell WinForms 提供图形化打包与升级包制作入口，复用现有 `docker/install.sh` 的离线导入、凭据准备和 Compose 安装能力。Linux 包提供独立安装、升级、安装验证和升级验证脚本。

不安装目标机 Docker，不自动下载或构建镜像，不将打包机的 `.env`、凭据、license 或运行数据放入离线包，不自动恢复数据库或回滚迁移。

## 2. 关键约束

- Linux 包使用目标服务器架构的镜像。Windows Docker Desktop 的 Linux Engine 架构必须与界面所选目标架构相符。
- 不覆盖目标机 `docker/.env`、凭据安全目录和数据目录。升级保留目标机端口和运行密钥。
- 包含所有 Compose profile 的镜像时，应从 `docker/.env` 中读取有效镜像引用，并校验每个引用已经存在于本地 Docker Engine。漏镜像时停止，不登录仓库、不拉取、不构建。
- 部署脚本优先使用 `docker compose`，其次使用 `docker-compose`。离线启动前检查所需镜像已导入，禁止运行时拉取。
- 首次安装继续使用仓库凭据安装器，密码仍在目标机交互录入或经受限输入文件提供。
- Gateway 需要 license，FT 需要 GPU 与 NVIDIA Container Toolkit；打包不代表这些组件在目标机满足运行条件。

## 3. 方案对比与选定

### 决策 1：Windows 图形界面技术

- **备选**：引入 Electron/Web 前端；使用 PowerShell WinForms。
- **选定**：PowerShell WinForms，由根目录 `my_package.bat` 启动。
- **原因**：Windows 原生可用，无新增依赖；打包主要调用 Docker CLI 和文件操作，不需要引入另一套前端工程。
- **何时该重新考虑**：需要跨平台 GUI、签名安装器、复杂任务队列或远程作业管理时。

### 决策 2：离线包镜像来源

- **备选**：默认联网拉取/构建；只导出当前本地镜像。
- **选定**：只导出当前本地镜像；逐项预检并展示缺失引用。
- **原因**：符合默认复用当前环境的要求，且能保证打包过程不因网络或构建状态而变化。
- **何时该重新考虑**：后续增加明确的人工触发“拉取/构建”选项并定义凭据、代理和构建版本策略时。

### 决策 3：Linux 安装和升级执行

- **备选**：另起一套完整凭据安装器；调用现有 `docker/install.sh` 安装并新增轻量升级入口。
- **选定**：安装复用 `docker/install.sh --offline`；升级由包内 shell 脚本校验、导入镜像、更新部署文件并对选中 Compose 服务执行 `up`。
- **原因**：已有安装器负责密钥、凭据、配置生成和健康等待，复制这些逻辑容易造成安全行为漂移；现有离线清单能被安装器直接读取。
- **何时该重新考虑**：现有安装器不再覆盖包内 profile、架构或凭据场景时。

### 决策 4：升级端口处理

- **备选**：从升级包覆盖 `.env`；保留目标机 `.env` 并更新 Compose 文件。
- **选定**：仅更新受管部署文件，永不覆盖目标机 `.env`。升级 CLI 不接受端口参数。
- **原因**：端口属于部署实例配置，复制打包机默认值会造成端口漂移，也可能暴露仅应绑定本机的中间件端口。
- **何时该重新考虑**：新增明确的人工配置迁移界面并提供旧新配置差异预览时。

### 决策 5：组件选择粒度

- **选定**：图形界面以 Compose 服务组选择升级，服务组映射由仓库 Compose 文件维护。将 backend 与 backend_worker 作为同一应用版本组，并单独提供 frontend、MySQL、OpenFGA、Redis、Elasticsearch、MinIO、Milvus、sandbox、Gateway、FT、app-runtime 组。默认打包包含全部服务组。
- **原因**：按镜像名切分会遗漏共享镜像（backend/worker、OpenFGA/migrate）及 profile 服务。升级选择需要表达实际 Compose 服务，而不是重复镜像。
- **何时该重新考虑**：Compose 服务拆分或组件版本独立发布策略改变时。

### 决策 6：backend 版本更新前置

- **备选**：和其他服务一样直接重建 backend/worker；复用仓库已有知识工具升级确认契约。
- **选定**：选择 `backend` 或 `all` 时，离线升级命令必须接收 `--confirm-store-id` 与 `--operator-id`，先更新 backend 并执行 `register_work_knowledge_tool.py --apply`，成功后继续更新 worker 和其他所选服务。
- **原因**：`scripts/deploy.sh update backend` 会先完成知识工具登记与权限校准，直接更新容器会绕过该业务迁移步骤。离线升级不执行其在线 `pull`，但保留确认条件。
- **何时该重新考虑**：现有知识工具升级契约被正式移除或纳入后端启动迁移后。

## 4. 系统现状

### 4.1 数据流

`my_package.bat → my_package.ps1 WinForms → 本地 Docker CLI → 离线目录`

- 根目录 `my_package.bat` 使用 Windows PowerShell 启动同目录 GUI 脚本。
- GUI 读取 Compose 配置和镜像环境变量，检查 Docker Linux Engine、目标架构、镜像完整性和端口输入。
- 通过 `docker save` 导出镜像，打包仓库 `docker/` 部署文件和脚本，生成 manifest 与 SHA-256。
- Linux `install.sh` 解包到目标目录，调用包内 `docker/install.sh --offline`。
- Linux `upgrade.sh` 校验清单、导入镜像、保留 `.env` 后更新受管 Compose 文件，并按服务组更新容器。

### 4.2 关键数据结构 / 字段约定

包根目录含 `manifest.json`、`SHA256SUMS`、`images.tar.gz`、`docker/`、`install.sh`、`upgrade.sh`、`verify-install.sh` 与 `verify-upgrade.sh`。

`manifest.json` 复用 `docker/install.sh` 当前读取的字段：目标 `arch`、唯一 `files` 镜像归档条目（name、size、sha256）、`images`（每项为 `.env` 镜像变量名 `env` 与完整镜像 `ref`）。安装脚本通过它校验并导入离线镜像。

包内不含 `.env`、license、凭据包、主密钥、数据库/应用数据。镜像清单不含认证信息。

### 4.3 关键模块职责

| 模块 / 文件 | 职责 | 不做什么 |
|---|---|---|
| `my_package.bat` | 从仓库根目录启动 GUI | 不承载打包逻辑 |
| `my_package.ps1` | GUI、输入校验、Compose/Docker 预检、打包与结果展示 | 不登录仓库、不拉取、不构建 |
| `docker/install.sh` | 目标机凭据准备及首次离线安装 | 不覆盖已有实例的 `.env` |
| 包内 `install.sh` | 检查目标架构和包校验，安装到指定目录并启动安装器 | 不联网、不删除目标机旧数据 |
| 包内 `upgrade.sh` | 备份受管文件、合并部署文件、更新选择的服务组 | 不改 `.env`、凭据或数据卷，不声称回滚数据库迁移 |
| 包内 `verify-install.sh` / `verify-upgrade.sh` | 检查 Compose 状态和 Web/API 探测，写入执行日志 | 不修改服务配置 |

## 5. 已知坑 / 反直觉事实

| # | 反直觉事实 | 如果不知道会怎样 | 在哪处理 |
|---|---|---|---|
| 1 | `docker/install.sh --offline` 要求 manifest 位于 `docker/` 的父目录，且镜像清单字段名有既定格式 | 包可生成但目标机导入镜像失败 | 生成器和 manifest 兼容测试 |
| 2 | 安装器会创建或更新凭据配置，但已有 `.env` 不会自动合并新版本模板 | 新增 Compose 环境项可能在存量升级后缺失 | 升级脚本只做安全的缺失变量补齐，原有值不变；验证 Compose 展开 |
| 3 | FT、Gateway 与 app-runtime 由 Compose profiles 控制；同一镜像可被多个服务共享 | 只导出基础服务或按镜像重复计数会遗漏运行服务 | 生成器解析所有 profile，升级按服务组添加必要 profile |
| 4 | `docker-compose` 既可能指 Compose V2 standalone，也可能是旧版 V1 | 选对命令名仍可能因 CLI 参数不兼容失败 | 预检版本和实际 `config`/`up` 参数；拒绝不支持离线标志的版本 |
| 5 | 数据库升级可能不可逆，镜像回退不等于数据库回退 | 错误提示会让运维误以为数据可自动恢复 | 升级前显示备份和维护提示，验证日志保留；不承诺自动数据库回滚 |
| 6 | backend 更新需要 Store ID 预览确认和操作人 ID，且必须执行工具登记/权限校准 | 仅更新容器可能留下知识工具定义和权限数据不一致 | `upgrade.sh` backend 更新参数与执行顺序 |

## 6. 对外契约与依赖

### 6.1 我提供给别人的（Outgoing）

| 契约 | 形式 | 谁在用 |
|---|---|---|
| Windows 打包入口 | 根目录 `my_package.bat` 图形程序 | Windows 交付人员 |
| Linux 离线包 | 版本/架构目录、清单、镜像压缩包与四个入口脚本 | Linux 运维人员 |
| 升级选择 | Compose 服务组名称；没有端口参数 | GUI 生成并由运维执行 |

### 6.2 我依赖别人的（Incoming）

| 依赖 | 形式 | 失败行为 |
|---|---|---|
| 本地 Docker Linux Engine | Docker CLI 与可访问的 daemon | GUI 阻止打包并显示检查结果 |
| 本地现成镜像 | `.env` 中引用的所有组件镜像 | 列出缺失引用并停止 |
| 目标 Linux 工具 | Docker、Compose V2 命令入口、Bash、Python 3、gzip、SHA-256 工具、curl | 安装前置检查失败并停止 |
| 现有部署契约 | `docker/install.sh`、Compose 文件、`.env.example`、凭据运维流程 | 离线包测试覆盖兼容性 |

## 7. 测试与可观测

- PowerShell 静态语法检查；在 Windows 实际启动 WinForms 验证根目录入口与中文显示。
- 使用 mock Docker CLI 对打包器验证镜像缺失、架构不符、重复/非法端口、打包成功和 SHA-256 重算。
- Shell 测试覆盖 Compose V2/V1 命令选择、校验失败、首次安装目标目录、升级保留 `.env` 与只重建所选服务组。
- 使用当前本地 Linux 镜像制作 AMD64 包，在 Linux 隔离测试目录实际安装和升级；两种 Compose 命令入口分别验证。Gateway、FT 的授权/GPU 运行前提需在目标环境满足后做扩展实测。
- 每个 Linux 入口写日志到目标目录下的 `logs/package/`，失败返回非零退出码。

## 8. 后续改进 / 不打算做的事

- 后续可单独评估由操作者触发的镜像拉取/构建、分卷包、签名验证和自动数据库备份。
- 第一阶段不做 Docker 安装器分发、数据库自动回滚和跨架构镜像转换。
