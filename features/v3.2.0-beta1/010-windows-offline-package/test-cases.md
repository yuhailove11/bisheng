# Windows 离线打包与升级工具测试用例

## 依据与范围

- 已确认规格：[spec.md](./spec.md)，用户已确认版本 1。
- 设计复查：设计已确认，覆盖 TC-WOP-001 至 TC-WOP-006。
- 目标版本与构建：v3.2.0-beta1 / 第一阶段实现完成。
- 其他依据：`docker/offline-install.md`、`docker/install.sh`、`deploy.sh`。
- 代码核对：已核对当前工作区上述文件及新增实现。
- 覆盖范围：Windows 图形入口、镜像与端口预检、离线安装、选择性升级、Compose 命令兼容和验证失败行为。未覆盖真实 Gateway license 和 FT GPU 运行验收。

## 环境、账号与测试数据

| 代号 | 角色或数据 | 准备方法 | 确认方式或待确认项 |
| --- | --- | --- | --- |
| ENV-WIN | Windows 打包机 | 安装 Docker Desktop Linux Engine、PowerShell 5+，准备当前 `.env` 与所需本地镜像 | `docker info`、`docker image inspect`；目标架构需与测试包一致 |
| ENV-LINUX | Linux 隔离目标机 | 准备 Docker、Compose V2 或独立 `docker-compose`、Bash、gzip、SHA-256 工具、curl | 不要求 Python；入口脚本前置检查；待实测两种 Compose 命令 |
| PKG-OK | Linux 单文件离线归档 | 在 ENV-WIN 使用当前本地镜像成功生成 `.tar.gz` | `tar -tzf` 可列出清单、脚本、Compose 文件和镜像归档 |
| PKG-BAD | 篡改或缺镜像包 | 修改归档/清单或从打包机移除一个镜像后生成失败 | 期望在服务变更前返回非零码 |

## 具体测试用例

| ID | 功能点 | 优先级 | 前置条件 | 步骤 | 预期结果 | 测试结果 | 结果说明 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| TC-WOP-001 | Windows 图形入口与默认值 | P0 | ENV-WIN 可运行 `my_package.bat` | 1. 双击或命令行启动入口。<br>2. 查看打包/升级选项和部署目录。 | 1. 显示中文图形界面。<br>2. 默认部署目录为 `/usr/local/yw_harness`，可见打包和升级操作。 | 待执行 | — |
| TC-WOP-002 | 现有镜像打包与缺失镜像阻断 | P0 | ENV-WIN、`.env` 和 PKG-OK | 1. 选择默认全组件打包。<br>2. 复核生成包清单和 SHA-256。<br>3. 删除或隐藏一个所需镜像后再次打包。 | 1. 成功包包含全部组件镜像、部署文件和四个入口脚本。<br>2. 校验值可重算。<br>3. 缺镜像时停止并列出缺失项，不下载或构建。 | 待执行 | — |
| TC-WOP-003 | 端口校验与包配置 | P1 | ENV-WIN | 1. 修改 Web、MySQL、Redis 端口并打包。<br>2. 输入非法端口或重复端口。 | 1. 合法端口写入包配置和清单。<br>2. 非法或重复端口在生成前被阻止并报告原因。 | 待执行 | — |
| TC-WOP-004 | 离线安装和 Compose 命令兼容 | P0 | PKG-OK、ENV-LINUX 为空目录 | 1. 执行包内 `install.sh`。<br>2. 分别使用 `docker compose` 和 `docker-compose` 环境重复验证。<br>3. 执行 `verify-install.sh`。 | 1. 清单和 SHA-256 校验通过，镜像导入并安装到指定目录。<br>2. 两种命令入口均可工作，安装过程不联网拉取。<br>3. 验证脚本成功返回 0 并输出服务健康状态和关键 HTTP 检查。 | 待执行 | — |
| TC-WOP-005 | 选择性升级与端口保留 | P0 | ENV-LINUX 已有 Compose 部署和 PKG-OK | 1. 选择 backend 组升级，先不提供 Store ID 和操作人 ID。<br>2. 使用维护确认的有效参数重新执行。<br>3. 检查目标 `.env`、数据卷和 Compose 状态。 | 1. 缺少确认参数时在变更服务前停止。<br>2. backend 更新并完成知识工具登记/权限校准后才继续更新 worker。<br>3. 原端口、凭据、数据卷和未选择服务保留。 | 待执行 | — |
| TC-WOP-006 | 校验失败和升级验证失败 | P1 | PKG-BAD 或故意停止关键服务 | 1. 使用 PKG-BAD 执行安装或升级。<br>2. 使用故意不健康的部署执行验证脚本。 | 1. 校验失败发生在服务变更前，返回非零码。<br>2. 验证失败返回非零码，日志保留在目标目录。 | 待执行 | — |

## 用例依据与待确认项

| 用例 ID | 需求依据 | 设计或代码依据 | 待确认项或差异 |
| --- | --- | --- | --- |
| TC-WOP-001 | AC-01 | design §4.3，`my_package.bat`、`my_package.ps1`；PowerShell 语法解析和 `-Validate` 已通过 | 图形交互需在 Windows 桌面实测 |
| TC-WOP-002 | AC-02、AC-04 | design §3 决策 2、§4.2，单文件 `.tar.gz` 归档实现已完成，Windows tar 创建/解压小包自检通过 | 本机缺少未启用的可选镜像，完整大包生成待实测 |
| TC-WOP-003 | AC-03 | design §4.1，端口输入和配置生成已实现；Compose 端口模板已验证 | 无 |
| TC-WOP-004 | AC-04、AC-06 | design §3 决策 3、§5 坑 1/4，`docker/install.sh` 清单解析契约已核对，Compose 配置检查通过 | Linux 目标机及 Compose V1 兼容性待实测 |
| TC-WOP-005 | AC-05 | design §3 决策 4/5、§4.3；目标 `.env` 保留、组件镜像映射和 Compose 预检已实现 | Linux 目标机上的组件依赖行为待实测 |
| TC-WOP-006 | AC-06 | design §7，验证脚本已实现 | 真实服务健康与失败路径待 Linux 目标机实测 |
