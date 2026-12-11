# NetPulse

原生 macOS 综合网络诊断工具箱（SwiftUI + Swift Charts），内置内核级 **「绕过 VPN TUN」** 开关，无需安装 Homebrew 或第三方依赖即可开箱使用。

## 核心特性

* **绕过 VPN TUN 开关（快捷键 `⌘⇧B`）**
  * **数据面绕过**：TCPing 与端口扫描基于原生 BSD Socket 的 `IP_BOUND_IF` / `IPV6_BOUND_IF` 强绑物理网卡（如 `en0`），ICMP / Traceroute / HTTP(S) 同步绑定出口网卡并跳过系统代理，彻底避开 Clash / VPN `utun*` 的本地接管与失真延迟。
  * **DNS 面绕过**：内置纯 Swift RFC 1035 UDP DNS 客户端，在开启绕过模式时直接经物理网卡向 DHCP DNS（或自定义内网 DNS）发包解析，避免命中 `198.18.0.0/15` Fake-IP。
  * **路径透明可见**：每次探测均回显真实本机源 IP 与出口网卡状态（绿色「已绕过 TUN」 / 橙色「经过 TUN / Fake-IP」）。
* **持续监控（TCPing / ICMP Ping）**：支持多目标并发持续探测、实时延迟折线图、Min/Avg/Max/丢包率/最大连败统计、仅看失败过滤，一键导出 CSV / Markdown 报告。
* **批量端口与网段扫描**：支持单机多端口（含端口范围与常用预设）以及 IPv4 CIDR 网段并发探测，区分开放、收到 RST（主机存活但端口关闭）与超时（防火墙丢弃）。
* **路由追踪与持续 MTR**：支持单次 Traceroute 和持续 MTR 循环统计每跳丢包与延迟抖动，自动识别内网 / 公网 / Fake-IP。
* **DNS 多源对比**：并发对比系统默认解析与物理网卡 DHCP DNS、阿里、腾讯、114、Google、Cloudflare 及自定义内网 DNS，高亮 Fake-IP 劫持。
* **HTTP(S) 分段耗时 & TLS 证书检测**：DNS / TCP / TLS / TTFB / 传输耗时瀑布图、重定向链、响应头，以及 TLS 协议版本、加密套件、证书主体/颁发机构/SAN 与到期天数检测（支持 `-k` 忽略内网自签名证书错误）。
* **本机网络全景**：一页查看本机网卡清单、当前公网出口 IP 检测、IPv4 路由表（高亮 `default` 与 `utun` 路由）、本机监听端口与进程、系统 DNS/代理配置、ARP 邻居表。
* **子网计算 & 端口速查**：IPv4 CIDR 实时换算与运维常用端口速查表。

## 系统要求

* macOS 14.0 (Sonoma) 及以上
* Universal 通用二进制：原生支持 **Apple Silicon (M 系列)** 与 **Intel Mac**

## 安装使用

前往 [Releases](https://github.com/Cang34/NetPulse/releases) 下载最新版本的 `NetPulse-v1.0.0-universal.dmg`（或 `.zip`），将 `NetPulse.app` 拖入「应用程序」文件夹即可。

> **首次打开提示「无法验证开发者」或「已损坏」？**
> 本项目为免费开源工具，未进行 Apple 付费公证。拖入「应用程序」后，在终端执行一次以下命令解除系统隔离属性即可：
> ```bash
> xattr -cr /Applications/NetPulse.app
> ```
> 或前往「系统设置 → 隐私与安全性」点击「仍要打开」。

## 从源码构建

需要 macOS Command Line Tools（Swift 5.9+）：

```bash
# 本地编译并安装到 /Applications/NetPulse.app
./build_app.sh

# 打包通用架构（arm64 + x86_64）DMG 与 ZIP 分发包到 dist/
./package_release.sh
```

## License

[MIT](LICENSE)
