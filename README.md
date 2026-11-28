<div align="center">

# lyrnox

**面向 VPS / Linux 服务器的一站式 Shell 脚本集合 —— sing-box 一键部署 + 交互式运维工具箱**

![Language](https://img.shields.io/badge/Language-Shell-89e051?logo=gnubash&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Linux-FCC624?logo=linux&logoColor=black)

</div>

## 简介

lyrnox 是一个面向 VPS / Linux 服务器的 Shell 脚本集合，提供 sing-box 节点一键部署脚本与交互式 VPS 运维工具箱，并附带一份邮箱清单数据文件。项目形态为可直接 `curl | bash` 运行的命令行脚本，无需编译，开箱即用。它把节点搭建、日常运维和常见服务器配置收敛成几条命令与一个菜单，适合想快速拥有一台可用节点的个人用户。

## ✨ 功能特性

- **一键部署 sing-box**：自动生成 UUID、Reality 密钥对与 shortId，配置 VLESS-Reality（TCP 443、`xtls-rprx-vision`），安装完成后直接打印可导入 v2rayN / v2rayNG 的链接。
- **自动更新 + 安全回滚**：内置 `sb-update`，每天北京时间 05:00（UTC 21:00）检查 sing-box 新版本；更新前校验配置兼容性，失败自动回滚。再次运行脚本即等于卸载旧版并全新安装（密钥全部重新生成）。
- **回落加固（DESTFIX）**：默认用本地 nginx + 自签证书承接无效连接，避免 REALITY 把无凭证流量原样转给真实站点、被当成免费中继。
- **国内网络友好**：检测到中国 IP 时，下载与版本查询自动走 `ghfast.top` / `gh-proxy.com` 镜像，失败自动切换，最后直连。
- **交互式 VPS 工具箱**：菜单化集成更新系统组件、DD 系统、八合一节点工具箱、修改 DNS、压力测试、流量消耗、性能测试、OpenList、1Panel、系统信息、更换镜像源、root 用户管理、Docker/Compose、speedtest、哪吒面板等常用操作。
- **附带数据文件**：`emails.txt` 为可直接 `wget` 获取的邮箱清单数据。

## 🧱 技术栈 / 架构

- **语言**：Bash / Shell
- **服务管理**：systemd（`sing-box.service`、`sb-update.timer` / `sb-update.service`）
- **代理内核**：sing-box（VLESS-Reality）
- **回落站点**：nginx + openssl 自签证书
- **可选组件**：Docker / Docker Compose（OpenList、1Panel 等）
- **依赖**：`curl`、`tar`、`ss`、`openssl` 等常见 Linux 工具；支持 `x86_64` / `aarch64`

## 🚀 快速开始

> 脚本需以 **root** 运行，并确保云安全组 / 防火墙放行 **TCP 443**。

**1. 部署 sing-box 节点（sb.sh）**

```bash
curl -fsSL https://raw.githubusercontent.com/lyrnoxfan/lyrnox/main/sb.sh | bash
```

可选环境变量：`SNI`（回落域名）、`SERVER_IP`（指定公网 IP）、`SB_VERSION`（锁定 sing-box 版本）、`DESTFIX=0`（关闭回落加固）。

**2. 运行 VPS 工具箱（vps_tools.sh）**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/lyrnoxfan/lyrnox/main/vps_tools.sh)
```

**3. 下载邮箱清单（emails.txt）**

```bash
wget https://raw.githubusercontent.com/lyrnoxfan/lyrnox/main/emails.txt
```

**本地克隆**

```bash
git clone https://github.com/lyrnoxfan/lyrnox.git
```

## 📂 目录结构

```text
lyrnox/
├── sb.sh          # sing-box（VLESS-Reality）一键安装 / 每日更新脚本
├── vps_tools.sh   # 交互式 VPS 运维工具箱
├── emails.txt     # 邮箱清单数据文件
└── README.md      # 项目说明
```

## 📄 许可 / 致谢

本仓库未包含 `LICENSE` 文件，亦未声明开源许可证，版权归作者 **lyrnoxfan** 所有。

脚本会修改系统配置（systemd、nginx、iptables、apt 源等），并涉及网络代理相关部署，请在可回滚的环境中测试后再用于生产。
