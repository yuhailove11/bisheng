# Feature: Windows 离线打包与升级工具

> 本文只定义需求和验收标准。实现方案见 `design.md`，执行记录见 `tasks.md`。

**关联 PRD**: 本轮用户需求确认
**优先级**: P1
**所属版本**: v3.2.0-beta1
**依赖**: 现有 Docker Compose 离线部署流程

## 范围边界

- **本次纳入**：
  - Windows 图形化打包与升级入口 `my_package.bat`。
  - 使用当前 Windows 环境中已有的镜像和仓库部署文件生成离线包。
  - 安装包默认覆盖所有组件，允许打包时调整常用宿主端口。
  - 生成离线安装、升级和对应验证脚本，支持 Compose V2 与独立 `docker-compose` 命令。
  - 部署目录默认 `/usr/local/yw_harness`，可在界面修改。
- **本次明确排除**：
  - 自动下载镜像、从源码构建镜像和安装 Docker 本身，避免把离线交付变成联网构建流程。
  - Windows 本机作为生产部署目标；Windows 只作为打包工具运行环境，部署目标为 Linux Docker 主机。
  - 自动恢复数据库备份或自动回滚不可逆的数据结构迁移。

## 1. 用户故事

作为交付人员，我希望在 Windows 上通过图形界面制作和升级离线包，以便在隔离的 Linux 环境中部署 BiSheng，并减少命令行操作和配置误改。

## 2. 验收标准

| ID | 验收标准 |
|----|---------|
| AC-01 | WHEN 交付人员从仓库根目录启动 `my_package.bat`，THE SYSTEM SHALL 打开中文图形界面，允许选择打包或升级，并显示输出位置和 Linux 部署目录；部署目录默认值 SHALL 为 `/usr/local/yw_harness`。 |
| AC-02 | WHEN 交付人员选择打包并保留默认组件，THE SYSTEM SHALL 将所有受支持组件纳入包，并使用当前已有镜像和部署文件；IF 所需镜像缺失，THEN THE SYSTEM SHALL 停止打包并列出缺失项，且 SHALL NOT 自动下载或构建镜像。 |
| AC-03 | WHEN 交付人员修改 MySQL、Redis、Web 等常用端口，THE SYSTEM SHALL 将端口写入部署配置和清单；默认端口 SHALL 为 MySQL `3306`、Redis `6379`、Web `3001`；IF 端口值无效或冲突，THEN THE SYSTEM SHALL 在生成包前停止并报告原因。 |
| AC-04 | WHEN 运维人员在 Linux 目标机运行离线安装脚本，THE SYSTEM SHALL 校验包清单和 SHA-256、导入镜像，并在指定目录安装和启动组件；安装过程 SHALL NOT 下载镜像，且 SHALL 支持 `docker compose` 与 `docker-compose` 命令入口。 |
| AC-05 | WHEN 运维人员在已有目标机选择组件执行升级，THE SYSTEM SHALL 只更新所选组件及其必要依赖，并保留已有端口、数据卷和凭据配置；升级入口 SHALL NOT 提供端口修改。 |
| AC-06 | WHEN 运维人员运行安装验证或升级验证脚本，THE SYSTEM SHALL 报告 Compose 服务状态、健康状态和关键 Web/API 检查结果；IF 任一检查失败，THEN THE SYSTEM SHALL 返回非零退出码并保留可读日志。 |

## 3. 边界情况

- 当前环境缺少一个或多个默认组件镜像时，打包失败，不隐式切换到下载或构建。
- 离线包校验失败、目标架构不匹配或 Compose 命令不可用时，安装和升级在变更服务前失败。
- 升级目标目录尚无受管部署时，升级脚本失败，不将升级行为当成新装继续执行。
- 目标机升级前备份数据库与不可逆迁移的恢复由运维流程负责，工具不得宣称可自动回滚数据迁移。

## 4. 设计与实现

设计决策、文件契约及验证方式见 [design.md](./design.md)。

## 相关文档

- 设计真相：[design.md](./design.md)
- 执行记录：[tasks.md](./tasks.md)
- 架构参考：`docker/offline-install.md`、`docker/install.sh`、`deploy.sh`
