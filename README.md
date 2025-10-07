VLESS Reality 部署与客户端使用指南（隐私安全版）

概述
- 目标：在 Linux 服务器上快速部署 VLESS + Reality（xtls-rprx-vision），并提供本地/服务端验证脚本；给出 v2rayN（Xray 核心）与 Clash Verge（Mihomo）两种常用客户端的配置方法。
- 隐私：本文档只使用占位符，不包含任何真实密钥、UUID、IP 或 vless:// 链接。发布到 GitHub 时请勿泄露隐私。

占位符约定
- `<SERVER_IP>`：服务器公网 IP 或域名
- `<UUID>`：VLESS 用户 ID（服务端生成）
- `<PBK>`：Reality 公钥（base64-url，解码后 32 字节）
- `<SID>`：Reality shortId（8–16 位十六进制）
- `<SNI>`：与服务端 realitySettings.serverNames 对应的域名（例如 `www.cloudflare.com`）
- `<NAME>`：节点显示名称

仓库包含
- `scripts/setup_vless_reality_443_bing.sh`：一键在端口 443 部署 Xray（Reality），默认 SNI `www.cloudflare.com`；生成持久化参数和订阅示例。
- `scripts/client_test_vless_reality.sh`：客户端本地验证脚本（仅需 python3、curl、xray）；支持在外网受限时通过日志判定“握手已建立”。
- `vless-reality/setup_vless_reality.sh` 与 `vless-reality/test_vless_reality.sh`：另一套部署与校验脚本（默认端口 8843、SNI `bing.com`）。

服务器端：快速开始
- 需要：具备 root 权限的 Linux、公网可达 TCP 端口（如 443）
- 部署（示例）
  - `sudo bash scripts/setup_vless_reality_443_bing.sh`
  - 输出：
    - `/usr/local/etc/xray/reality.env`（包含密钥，切勿公开）
    - `/usr/local/etc/xray/config.json`
    - `/opt/clash-sub/clash.yaml`（订阅示例）与 `/opt/clash-sub/url.txt`（vless:// 链接）
- 基本检查
  - `xray -test -config /usr/local/etc/xray/config.json`
  - `systemctl status xray --no-pager`
  - `ss -lntp | grep :443`

客户端验证脚本（可选）
- 如果已拿到 `vless://` 链接，可在本地校验：
- `bash scripts/client_test_vless_reality.sh 'vless://<UUID>@<SERVER_IP>:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=<SNI>&fp=chrome&pbk=<PBK>&sid=<SID>&type=tcp#<NAME>'`
- 特点：
  - 先做 `<SERVER_IP>:<PORT>` 的 TCP 预检；
  - 外网受限时，尝试从客户端/服务端日志中的“握手迹象”判定 PASS；
  - 仅依赖 `python3` 与 `curl`，若已安装 `xray` 则自动使用。

v2rayN（Windows，需使用 Xray 核心）
- Reality 为 Xray 特性。v2rayN → 设置 → 核心 → 选择/下载 Xray（即 xray.exe），不要使用 v2ray-core。
- 一键导入（推荐）
  - 复制你的 `vless://` 链接到剪贴板；
  - v2rayN 主界面 → 右键 → 从剪贴板导入 URL；
  - 双击节点检查关键字段：
    - 地址：`<SERVER_IP>`；端口：`443`（或你的端口）
    - UUID：`<UUID>`；协议：`VLESS`；Network：`tcp`；Encryption：`none`
    - Flow：`xtls-rprx-vision`
    - Reality：SNI/ServerName：`<SNI>`；PublicKey：`<PBK>`；ShortID：`<SID>`；Client Fingerprint：`chrome`
- 手动新增（备选）
  - 新增服务器 → 类型 `VLESS`：按上面的字段逐项填写。
- 连通性测试（v2rayN 通常本地 SOCKS 为 10808，请以软件显示为准）
  - `curl -fsS --socks5-hostname 127.0.0.1:10808 https://ipinfo.io/ip`
  - `curl -fsSI --socks5-hostname 127.0.0.1:10808 https://www.cloudflare.com | head -n1`

Clash Verge（Mihomo）
- 使用 Mihomo（Clash.Meta）内核。建议通过订阅 URL 或本地 YAML 导入。
- 导入方式 A：URL 订阅
  - 如果你在服务器上临时起一个 HTTP（示例）：
    - `cd /opt/clash-sub && python3 -m http.server 8088 --bind 0.0.0.0`
    - 在 Verge → Profiles（配置）→ Add → URL，填入：`http://<SERVER_IP>:8088/clash.yaml`
  - 导入后可停止临时 HTTP 服务。
- 导入方式 B：本地 YAML 文件
  - 把下面的“最小可用配置”保存为本地文件并导入。

单节点片段（可加入到你的现有配置的 `proxies:` 中）

```yaml
proxies:
  - name: <NAME>
    type: vless
    server: <SERVER_IP>
    port: 443
    uuid: <UUID>
    udp: true
    tls: true
    network: tcp
    flow: xtls-rprx-vision
    servername: <SNI>
    reality-opts:
      public-key: <PBK>
      short-id: <SID>
    client-fingerprint: chrome
```

最小可用配置（可直接作为一个独立的配置导入）

```yaml
port: 7890
socks-port: 7891
redir-port: 0
mixed-port: 0
mode: rule
allow-lan: true
log-level: info
ipv6: false

proxies:
  - name: <NAME>
    type: vless
    server: <SERVER_IP>
    port: 443
    uuid: <UUID>
    udp: true
    tls: true
    network: tcp
    flow: xtls-rprx-vision
    servername: <SNI>
    reality-opts:
      public-key: <PBK>
      short-id: <SID>
    client-fingerprint: chrome

proxy-groups:
  - name: PROXY
    type: select
    proxies: ["<NAME>", "DIRECT"]

rules:
  - MATCH,PROXY
```

验证（Clash Verge 默认本地端口参考：HTTP 7890 / SOCKS 7891，以软件显示为准）
- `curl -fsS --socks5-hostname 127.0.0.1:7891 https://ipinfo.io/ip`
- `curl -fsSI --socks5-hostname 127.0.0.1:7891 https://www.cloudflare.com | head -n1`

常见问题排查
- TCP 不可达
  - 客户端：`openssl s_client -connect <SERVER_IP>:443 -servername <SNI> -tls1_3 -brief`
  - 服务端：`ss -lntp | grep :443` 应显示 `xray`；检查防火墙/安全组。
- 配置校验
  - `xray -test -config /usr/local/etc/xray/config.json`
  - `journalctl -u xray -n 100 --no-pager`（关注 `reality`/`vision`/`handshake` 关键字）
- 参数一致性
  - Flow 必须为 `xtls-rprx-vision`；
  - `<PBK>` 解码后必须是 32 字节；`<SID>` 为 8–16 位 hex；
  - `<SNI>` 必须与服务端 `serverNames` 匹配。
- 外网受限
  - 即使握手成功，访问外站也可能超时；此时更关注握手是否建立（客户端/服务端日志）。

隐私与安全
- 请勿提交（或公开分享）以下文件/信息：
  - `/usr/local/etc/xray/reality.env`、`/usr/local/etc/xray/config.json`
  - 任何完整的 `vless://` 链接、真实 IP、UUID、私钥、公钥、shortId
- 建议在仓库使用占位符 `<UUID>/<SERVER_IP>/<PBK>/<SID>/<SNI>`；分享日志前请打码。

许可
- 发布到 GitHub 前请添加许可证（例如 MIT）。如未声明，本仓库默认不授予额外许可。

