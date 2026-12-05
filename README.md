# sing-box-nosla

一键在 Debian / Ubuntu 服务器上搭建两个代理节点 + 订阅 + 二维码页。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb.sh)
```

或用 wget：

```bash
bash <(wget -qO- https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb.sh)
```

## 装好之后得到什么

| 项目 | 内容 |
|---|---|
| 节点一 Nosla-Reality | VLESS + Reality + Vision，TCP 443，伪装域名自动实测（7 个候选里延迟最低且支持 TLS 1.3 的） |
| 节点二 Nosla-Hy2 | Hysteria2，UDP 443，自签证书（SNI=www.bing.com），端口跳跃 20000-50000 |
| 通用订阅 | base64 订阅链接，v2rayN / NekoBox / Shadowrocket 用 |
| Clash 订阅 | Clash / mihomo YAML，Clash Verge Rev 用 |
| 二维码网页 | 4 张二维码（通用订阅、Clash 订阅、两个节点），扫码导入 |
| 其他 | 开启 BBR、同步时间，sing-box / nginx / nftables 全部开机自启 |

安装结束会打印订阅链接、二维码网页地址和两个节点的分享链接，详细信息另存到服务器 `/root/nosla-info.txt`。

## 装好之后怎么管理（sb 命令）

关掉终端、开新会话后，不用翻安装日志，直接跑 `sb`，会弹出选项菜单，选数字就行：

```
sb - sing-box 节点管理
  1) 查看订阅与节点 (info)
  2) 查看运行状态 (status)
  3) 升级 sing-box (upgrade)
  4) 重启服务 (restart)
  5) 查看日志 (logs)
  6) 显示版本 (version)
  0) 退出
```

也可以直接带命令用：

```bash
sb info      # 显示订阅链接、节点分享链接、二维码页（即 /root/nosla-info.txt）
sb status    # sing-box / nginx / nftables 运行状态与监听端口
sb upgrade   # 升级 sing-box 到最新版，不改任何凭证与配置
sb restart   # 重启 sing-box 与 nginx
sb logs      # 查看 sing-box 日志（默认最近 50 行，sb logs 100 看 100 行）
sb version   # 显示 sing-box 版本
```

新机器跑 sb.sh 会自动装好 `sb`。已经装好节点的老机器，手动装一次就行：

```bash
curl -fsSL https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb \
    -o /usr/local/bin/sb && chmod +x /usr/local/bin/sb
```

改节点配置（换伪装域名、换密码、换订阅端口等）目前没有单独命令，重新跑一遍 sb.sh 会重新生成全部凭证（旧节点失效），改完记得在客户端里更新订阅。

## 默认值

| 配置 | 默认值 | 环境变量 |
|---|---|---|
| sing-box 版本 | GitHub 最新版（取不到则用 1.14.7） | `SB_VERSION` |
| 节点名前缀 | `Nosla` | `SB_NODE_PREFIX` |
| Reality 伪装域名 | 自动测速选择 | `SB_REALITY_DOMAIN` |
| Hysteria2 密码 | 随机生成 | `SB_HY2_PASSWORD` |
| 端口跳跃范围 | `20000-50000` | `SB_HOP_RANGE` |
| Hy2 证书 SNI | `www.bing.com` | `SB_HY2_SNI` |
| nginx 订阅端口 | 随机 10000-60000 | `SB_SUB_PORT` |
| 订阅随机路径 | 随机 16 位 hex | `SB_SUB_PATH` |

例如固定订阅端口并指定伪装域名：

```bash
SB_SUB_PORT=8080 SB_REALITY_DOMAIN=www.microsoft.com bash <(curl -fsSL https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb.sh)
```

## 导入方法

- **v2rayN（Windows）**：订阅 → 添加订阅 → 粘贴通用订阅链接 → 更新订阅；或从剪贴板导入分享链接；也可以打开二维码网页扫码。
- **NekoBox（Android）**：右下角 + → 从剪贴板导入或扫码导入；订阅在设置 → 订阅 → 添加订阅。
- **Shadowrocket（iOS/Mac）**：打开二维码网页扫码；或左上角 + → Add from URL 粘贴分享链接；订阅在 + → Subscribe。
- **Clash Verge Rev（mihomo 内核）**：订阅 → 新建订阅 → 粘贴 Clash 订阅链接 → 更新；代理组 `Nosla` 里选节点即可。

## 说明

- 要求 Debian / Ubuntu，root 运行；不改 SSH 端口、不禁用密码登录、不重启服务器。
- 两个节点都用 443：Reality 走 TCP 443，Hysteria2 走 UDP 443，TCP 和 UDP 是两套协议栈，互不冲突。
- 端口跳跃用 nftables 把 UDP 20000-50000 重定向到 443，规则写在 `/etc/nftables.conf`，重启保留。
- 重复运行脚本会重新生成全部凭证（UUID、密钥、密码、订阅路径），旧的 sing-box 配置自动备份到 `/etc/sing-box/config.json.bak.<时间戳>`。
- 订阅走 HTTP + 随机路径（靠路径随机做 obscurity，不是加密），分享链接里含节点凭证，请勿公开转发。

## 卸载

```bash
systemctl disable --now sing-box nginx nftables
rm -rf /etc/sing-box /etc/nginx/conf.d/nosla.conf /var/www/nosla /usr/local/bin/sing-box /root/nosla-info.txt
```

## 测试

脚本支持测试模式（只生成文件、不动系统服务、不写真实系统路径），供开发验证：

```bash
SB_TEST=1 SB_TEST_DIR=/tmp/nosla-test bash sb.sh
```
