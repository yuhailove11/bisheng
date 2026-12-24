# Tasks: Windows 离线打包与升级工具

**状态**: 第一阶段实现完成，Linux 目标机实测待执行
**关联**: [spec.md](./spec.md) · [design.md](./design.md)

## 状态

| 文档/任务 | 状态 |
|---|---|
| spec.md | 已获用户确认 |
| design.md | 已获用户确认 |
| tasks.md | 已拆解 |
| 实现 | 已完成 |
| 验证 | Windows/脚本静态自检及 Compose 配置检查通过，完整镜像包和 Linux 目标机实测待执行 |

## 自检影响

本功能只新增 Windows 交付工具和离线运维脚本，不改变应用业务自检项。需要新增脚本级安装/升级验证，不能替代现有业务自检。

## Tasks

### 规格和设计

- [x] T-01 完成 design.md 评审并记录用户确认
- [x] T-02 生成并校验 `test-cases.md`

### Windows 图形化打包器

- [x] T-03 新增根目录 `my_package.bat` 和 `my_package.ps1`，实现中文 WinForms 入口，覆盖 AC-01
- [x] T-04 实现镜像、架构、Compose 和端口预检，仅收集本地已有镜像，覆盖 AC-02、AC-03
- [x] T-05 生成带时间戳命名的单文件 `.tar.gz`，解压后按入口脚本、Compose 配置、镜像和元数据分类，覆盖 AC-02、AC-04

### Linux 离线安装与升级

- [x] T-06 实现包内 `install.sh`，校验架构/清单、导入镜像并调用现有离线安装器，覆盖 AC-04
- [x] T-07 实现包内 `upgrade.sh`，升级前备份受管文件，仅同步受管配置并在服务重启前校验 Compose，保留目标机 `.env`、端口、凭据和数据卷，按服务组更新，覆盖 AC-05
- [x] T-08 实现 `verify-install.sh` 和 `verify-upgrade.sh`，输出日志并对失败返回非零码，覆盖 AC-06
- [x] T-09 兼容 `docker compose` 和 `docker-compose`，覆盖 AC-04、AC-06

### 验证和文档

- [x] T-10 增加打包器静态检查与脚本级自检入口
- [ ] T-11 已运行离线清单结构、Shell 语法、Compose 配置静态验证；完整镜像包和 Linux 目标机最小安装/升级验证待具备完整本地镜像的 Docker 环境后执行
- [x] T-12 更新交付文档，说明前置条件、端口规则、凭据处理和数据库迁移回退边界

## 实际偏差记录

- 本机 Docker Engine 为 amd64，缺少未启用可选组件镜像。已验证 Windows tar.gz 创建与解压，完整镜像归档和 Linux 目标机安装/升级实测尚未执行。
