# NetPulse

原生 macOS 网络综合诊断工具箱（SwiftUI + Swift Charts），开箱即用，零第三方依赖。

## 界面预览

### 持续监控（TCPing / ICMP Ping）
![持续监控](docs/screenshots/monitor.png)

### HTTP(S) 分段耗时 & TLS 证书检测
![HTTP & TLS](docs/screenshots/http-tls.png)

## 主要功能

* **持续监控（TCPing / ICMP Ping）**：多目标并发探测、实时延迟折线图、最小/平均/最大延迟与丢包率统计、仅看失败过滤、一键导出 CSV / Markdown 报告。
* **批量端口与网段扫描**：支持单机多端口（端口列表/范围与常用预设）及 IPv4 CIDR 网段并发探测，区分开放、端口关闭（RST）与超时丢弃。
* **路由追踪与持续 MTR**：支持单次 Traceroute 和持续 MTR 循环统计每跳丢包率与延迟分布。
* **DNS 多源对比**：并发对比系统 DNS、本地 DHCP DNS、常用公共 DNS 及自定义内网 DNS 的解析结果与耗时。
* **HTTP(S) 耗时瀑布图 & TLS 证书检测**：展示 DNS / TCP / TLS / TTFB / 传输分段耗时、重定向链、响应头及证书有效期信息（支持 `-k` 忽略自签名证书错误）。
* **本机网络全景**：一页查看本机网卡、公网出口 IP、IPv4 路由表、本机监听端口与进程、DNS/代理配置、ARP 邻居表。
* **子网计算 & 端口速查**：IPv4 CIDR 实时换算与运维常用端口速查表。
* **绕过 VPN TUN 开关（`⌘⇧B`）**：可选开启直连物理网卡探测，避免探测结果受本机 VPN / 代理 TUN 影响。

## 系统要求

* macOS 14.0 (Sonoma) 及以上
* Universal 通用二进制，原生支持 **Apple Silicon (M 系列)** 与 **Intel Mac**

## 下载与安装

前往 [Releases](https://github.com/Cang34/NetPulse/releases) 下载 `NetPulse-v1.0.0-universal.dmg`（或 `.zip`），将 `NetPulse.app` 拖入「应用程序」文件夹即可使用。

> **首次打开若提示「无法验证开发者」或「已损坏」**（免费开源未进行 Apple 付费公证），拖入「应用程序」后在终端执行一次以下命令即可正常打开：
> ```bash
> xattr -cr /Applications/NetPulse.app
> ```
> 或在「系统设置 → 隐私与安全性」中点击「仍要打开」。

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
