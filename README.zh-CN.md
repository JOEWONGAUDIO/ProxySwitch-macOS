<p align="center">
  <img src="assets/images/proxy_switch_logo.png" width="88" alt="Proxy Switch">
</p>

<h1 align="center">Proxy Switch for macOS</h1>

<p align="center">
  从菜单栏切换代理，为忽略系统代理的应用开启 TUN，或为指定网段单独设置网关。
</p>

<p align="center">
  <strong>macOS 13 及以上 · 3.1.1（构建 14）</strong> &nbsp;·&nbsp;
  <a href="https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/download/v3.1.1/Proxy-Switch-3.1.1-macOS-arm64.dmg"><strong>下载 Apple 芯片版</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/download/v3.1.1/Proxy-Switch-3.1.1-macOS-x86_64.dmg"><strong>下载 Intel 版</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/tag/v3.1.1">版本说明</a> &nbsp;·&nbsp;
  <a href="README.md">English</a>
</p>

Proxy Switch 使用 SwiftUI 开发，支持 HTTP、HTTPS 和 SOCKS 代理，也能在没有代理的情况下单独管理 IPv4 静态路由。可在「设置」中选择 13 种界面语言、深浅色外观、登录自启和启动时最小化。

**3.1.1 修复了登录启动开关的显示问题。** macOS 确认变更后，「登录系统后自动启动程序」会立即更新，无需再点击「启动时最小化到任务栏」。如果需要额外批准，可从提示进入「系统设置」。返回应用后，开关会重新读取系统状态。

## 安装与升级

在苹果菜单的「关于本机」中查看芯片或处理器，下载对应的 DMG。升级前先从菜单栏选择「退出」，再打开 DMG，将 **Proxy Switch** 拖入「应用程序」。已有代理和静态路由配置会保留。

本版使用临时签名（ad hoc），未经 Apple 公证，macOS 可能阻止首次打开。请从本仓库的发布页下载，可用 `shasum -a 256 文件名.dmg` 对照 [SHA-256 校验文件](https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/download/v3.1.1/SHA256SUMS-3.1.1.txt)。

## 代理配置与 TUN 模式

<p align="center">
  <img src="docs/screenshots/macos.png" width="760" alt="代理配置页已启用系统代理，新增代理左侧的 TUN 模式处于关闭状态">
</p>

1. 点击「新增代理」，填写代理服务器的 IPv4 地址和端口，选择支持的协议。保存后点击对应行，启用当前网络服务的系统代理。
2. 如需让忽略系统代理的应用也通过代理访问公网，打开「新增代理」左侧的「TUN 模式」，按 macOS 提示授权，等待「TUN 已启用」。取消授权会保留当前系统代理。
3. 切换代理时，TUN 会重新连接，已有连接可能中断。**关闭 TUN** 会保留系统代理。选择 **「直连（关闭代理）」** 会同时关闭两者，不影响静态路由。

关闭窗口后应用继续在菜单栏运行。从菜单栏选择「退出」会停止 TUN，保留当前系统代理设置。下次启动时 TUN 默认关闭。

<details>
<summary>哪些连接会经过 TUN？如何验证？</summary>

- 临时虚拟网卡接管公网 IPv4 和全球单播 IPv6 连接，可能影响这台 Mac 上的其他用户。默认网关保持不变，局域网、回环地址、代理服务器和已有静态路由绕过 TUN。应用主动发给代理的请求仍由代理处理。
- 优先使用 SOCKS5，转发 UDP 需要上游支持 UDP ASSOCIATE。HTTP 和 HTTPS 配置通过 HTTP CONNECT 转发 TCP，普通公网 UDP 会被拒绝。系统 DNS 设置保持不变，常规 53 端口查询直连。
- 其他 VPN 或路由冲突可能导致开启失败。TUN 没有断网保护，隧道停止后，忽略系统代理的应用可能恢复直连。
- 「TUN 已启用」表示代理预检、虚拟网卡和路由检查通过。可在开关 TUN 前后分别运行 `curl --noproxy '*' -I https://example.com`，对照上游代理日志。公网 ICMP 会被拒绝，无法用 ping 验证转发。

</details>

## 静态路由

<p align="center">
  <img src="docs/screenshots/routes.png" width="760" alt="静态路由页已启用 192.168.27.0/24，网关为 192.168.2.2">
</p>

假设 Mac 的地址为 `192.168.2.4`，默认网关为 `192.168.2.1`，另一台路由器接入当前局域网的 WAN 口地址为 `192.168.2.2`。如上图所示，启用这条路由后，发往 `192.168.27.0/24` 的流量经 `192.168.2.2` 转发，其他目标仍按原路由表处理。对端路由器需要允许转发并具备回程路由或合适的 NAT 设置。

1. 打开「静态路由」，点击「新增路由」。填写目标网段、前缀长度和网关，也可以直接粘贴完整的 CIDR。只访问一台设备时，前缀长度填 `32`。
2. 核对下方预览。点击「保存」只保留配置，点击「保存并启用」会请求系统授权。下图演示通过同一网关添加另一个网段 `192.168.50.0/24`。
3. 用每行的开关单独切换，或按住 ⌘ 多选、按住 Shift 连选，再点击「启用」或「停用」。编辑或删除本应用已启用的路由前，请先停用。

<p align="center">
  <img src="docs/screenshots/route-editor.png" width="498" alt="新增路由窗口，目标网段为 192.168.50.0/24，网关为 192.168.2.2">
</p>

### 开关为什么是灰色的？

应用读取 macOS 实际路由表。「外部路由」表示已有相同记录，但应用无法确认归属。「冲突」表示目标网段已有不同网关或其他不兼容记录。这两种情况下开关会锁定。应用仅移除能确认由自己创建的路由，禁止添加默认路由。

### 路由丢失后如何恢复？

在「何时检查路由」中勾选「应用启动时」「Mac 唤醒后」或「网络变化后」。如需登录后检查，请同时开启「登录系统后自动启动程序」。唤醒和网络变化检查需要应用保持运行。发现「待恢复」的路由后，请确认当前网络，再点击「恢复路由」并授权。选中该行并点击「停用」即可取消恢复提醒。

## 配置与权限

- 「导入」和「导出」使用 JSON，包含目标网段、网关和可选名称。导入只追加配置，不会自动启用。遇到无效或重复网段时整批取消。
- 配置保存在 `~/Library/Application Support/Proxy Switch/`。静态路由使用 `routes.json`，代理使用 `proxies.json`。后者可能包含已保存的代理账号和密码，请勿分享。
- TUN 和静态路由通过 macOS 请求管理员授权。应用不接收或保存管理员密码，也不安装常驻的特权服务。

## 从源码构建

使用带 macOS 26 SDK 的 Xcode。首次构建 Apple 芯片版还需 Go 1.26.12，或允许下载工具链的 Go 1.21 及以上版本。在仓库根目录运行以下命令。

```bash
./native/macos/test.sh
./native/macos/build.sh
./native/macos/package.sh
```

测试不会修改系统网络。构建和打包脚本均可传入 `arm64` 或 `x86_64` 单独构建。应用输出至 `build/native/macos/`，安装包输出至 `dist/`。

TUN 使用独立运行的 [sing-box 1.14.12](https://github.com/SagerNet/sing-box/releases/tag/v1.14.12)。分发 DMG 时请一并提供对应的 `sing-box-1.14.12-source.zip`，详见[第三方说明](third_party/THIRD-PARTY-NOTICES.txt)。
