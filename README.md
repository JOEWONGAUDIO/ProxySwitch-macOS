<p align="center">
  <img src="assets/images/proxy_switch_logo.png" width="96" alt="Proxy Switch logo">
</p>

<h1 align="center">Proxy Switch for macOS</h1>

<p align="center">
  Switch proxy profiles from the menu bar, use TUN for apps that ignore the system proxy, and send traffic for a specific network through a local gateway.
</p>

<p align="center">
  <strong>macOS 13+ · v3.1.1</strong> &nbsp;·&nbsp;
  <a href="https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/download/v3.1.1/Proxy-Switch-3.1.1-macOS-arm64.dmg"><strong>Download for Apple silicon</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/download/v3.1.1/Proxy-Switch-3.1.1-macOS-x86_64.dmg"><strong>Download for Intel</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/tag/v3.1.1">Release notes</a> &nbsp;·&nbsp;
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/screenshots/macos.png" width="760" alt="Proxy Switch 3.1 on macOS with the Office system proxy selected and the TUN switch off beside Add Proxy">
</p>

Proxy Switch is a native SwiftUI app for HTTP, HTTPS and SOCKS profiles. It also manages [static IPv4 routes](#static-routes) independently of your proxy settings. Use [TUN mode](#tun-mode) from the main window or menu bar. The screenshots show the installed macOS app in Simplified Chinese, one of 13 supported languages.

**Fixed in 3.1.1** — The **Launch at login** switch now updates as soon as macOS confirms the change. You no longer need to toggle **Start minimized** to see the result. If macOS requires approval, follow the link to System Settings. The switch refreshes when you return.

## Get started

1. Choose the DMG for your Mac. Under **Apple menu → About This Mac**, check whether you have an Apple chip or an Intel processor. If upgrading, quit the previous version from the menu bar first.
2. Open the DMG and drag **Proxy Switch** into **Applications**. Saved profiles and static routes are preserved. The 3.1.1 builds are ad hoc signed and have not been notarized by Apple. macOS may display a security warning. [SHA-256 checksums](https://github.com/JOEWONGAUDIO/ProxySwitch-macOS/releases/download/v3.1.1/SHA256SUMS-3.1.1.txt) are available for both downloads.
3. Click **Add Proxy** and enter your server’s IPv4 address, port, supported protocols and optional credentials. Select a profile in the main window or menu bar to use it for the active network service.
4. Choose **Direct (turn off proxy)** to stop TUN and disable manual proxies, automatic configuration and proxy discovery for that network service. Static routes stay in place.

Open **Settings** to change the language or appearance, launch at login or start minimized.

## TUN mode

1. In **Proxy Profiles**, select a working proxy. The screenshot above shows the system proxy active with TUN off.
2. Turn on **TUN mode** beside **Add Proxy** or in the menu bar. Approve the macOS administrator prompt. Cancelling leaves your system proxy unchanged.
3. Wait for **TUN enabled**. Apps using the system proxy keep using it. The tunnel handles additional public connections, including connections from other users on this Mac. Switching profiles reconnects the tunnel and may interrupt open connections.
4. Turn off TUN to keep using just the system proxy. **Direct (turn off proxy)** turns both off. Closing the window keeps TUN running in the menu bar. Quitting stops TUN and leaves the system proxy as configured. TUN starts off at each launch.

<details>
<summary>Traffic coverage, troubleshooting and permissions</summary>

### What goes through the tunnel

- SOCKS5 takes priority on mixed profiles. UDP requires upstream support for UDP ASSOCIATE. HTTP and HTTPS profiles use HTTP CONNECT for TCP, subject to the proxy’s port restrictions. HTTP mode rejects other public UDP traffic. Public ICMP is rejected, so ping is unsuitable for testing.
- DNS settings stay unchanged. Standard port 53 traffic goes direct. Private networks, the proxy server, loopback and existing unscoped non-default routes bypass TUN. Apps that explicitly send LAN requests to a proxy still use that proxy. A local proxy needs an identifiable listening process so its own connections can bypass TUN.
- A temporary macOS virtual interface uses more-specific routes, leaving the default gateway intact. Changes to existing prefixes may cause a brief reconnect. A competing VPN or conflicting route can prevent startup. There is no kill switch. If TUN stops, applications that ignore the system proxy can resume direct connections.

**TUN enabled** confirms that the proxy preflight, interface and route checks passed. Preflight contacts only the selected server. It checks SOCKS5 negotiation and requested authentication, or TCP reachability for HTTP-only profiles. To check forwarding, compare the upstream proxy log with TUN off and on while running `curl --noproxy '*' -I https://example.com`. Verify that the LAN and any static routes remain reachable and `/sbin/route -n get default` still reports your usual gateway.

### Authorization and components

The UI runs as your normal user. macOS authorizes a temporary session helper. No persistent privileged service is installed and the app never handles your administrator password. The launcher verifies both executables against their build-time SHA-256 digests before running them from a private directory. TUN configuration travels through a local socket and pipes. Existing proxy credentials stay in `proxies.json`, so keep that file private. Each TUN credential field is limited to 255 UTF-8 bytes.

The package includes [sing-box 1.14.12](https://github.com/SagerNet/sing-box/releases/tag/v1.14.12) as a separate process. See the [third-party notices](third_party/THIRD-PARTY-NOTICES.txt) for license and source details.

</details>

## Static routes

Select **Static Routes** beside **Proxy Profiles** at the top of the main window, or choose **Static Routes** in the menu bar. Changing proxies, including **Direct (turn off proxy)**, leaves static routes alone.

<p align="center">
  <img src="docs/screenshots/routes.png" width="760" alt="Static Routes on macOS with 192.168.27.0/24 enabled through 192.168.2.2 and checks selected for launch and wake">
</p>

1. Click **Add Route**. Optionally give it a name.
2. Enter a destination network and prefix length separately or paste a CIDR into **Destination**. For a single host, use /32.
3. Enter the IPv4 address of a router on your current LAN that can reach the destination. If the other router connects through its WAN port, use the IP address assigned to that port on your LAN. Review the destination, gateway and subnet mask in the preview.
4. Choose **Save** to keep the profile without changing the system or **Save and Enable** to request activation. If you cancel authorization, the saved profile remains available.

<p align="center">
  <img src="docs/screenshots/route-editor.png" width="498" alt="Add Route preview for a second network, 192.168.50.0/24, through gateway 192.168.2.2">
</p>

Use the switch on a row, or select several rows with Command or Shift and click **Enable** or **Disable**. Click the pencil to edit or the trash icon to delete. Disable a managed route first.

The window reads the macOS IPv4 routing table when opened, after changes and every five seconds while active. **External** means a matching route is already present. **Conflict** indicates a different gateway, a scoped route or another incompatible entry. Proxy Switch leaves both untouched. Deleting an external profile removes only the saved configuration. The app rejects default routes, addresses with host bits set for their prefix, and duplicate destinations. Use /32 for a single host.

### Example and verification

For a Mac at `192.168.2.4` with a default gateway of `192.168.2.1`, enable `192.168.27.0/24` via `192.168.2.2` if that router can reach the destination. Check these lookups before and after enabling the route.

```sh
/sbin/route -n get 192.168.27.42
/sbin/route -n get 203.0.113.42
/sbin/route -n get default
```

The first lookup should use `192.168.2.2`. The other lookups should stay unchanged, with the default still pointing to `192.168.2.1`. Existing more-specific routes can take precedence. If the example is already external, leave it in place and test the switch with an unused test subnet.

### Authorization and recovery

Each batch of changes uses [macOS administrator authorization](https://developer.apple.com/library/archive/documentation/AppleScript/Conceptual/AppleScriptLangGuide/reference/ASLR_cmds.html) through AppleScript. The app never receives or stores your administrator password. It uses numeric `route add` and targeted `route delete` commands. A deletion requires a successful add recorded during the current boot, the same destination and gateway, and both protocol flags set by the app. It checks the row again after authorization. macOS has no exclusive route owner field. If the record or markers are lost, the app treats a matching entry as external. A batch can partially succeed. Review the refreshed status before retrying.

Routes can disappear after restarting or switching networks. Under **When to check routes**, choose whether to check when the app opens, your Mac wakes or the network changes. For login, also turn on **Settings → Launch at login**. Wake and network checks require the app to be running. These checks only flag missing, previously enabled routes in the main window and menu bar. Review the current network and click **Restore Routes** to request authorization. There is no persistent privileged helper or silent background change. Selecting a missing route and clicking **Disable** clears its restoration request.

### Import and export

Use **Export** and **Import** above the route list. Imports add new destinations as disabled profiles. A duplicate or invalid rule rejects the entire import. Files contain only the destination, gateway and optional name. Older files without names still work.

```json
[
  { "destination": "192.168.27.0/24", "gateway": "192.168.2.2" }
]
```

Local route settings and creation records live in `~/Library/Application Support/Proxy Switch/routes.json`. The existing `proxies.json` format is unchanged.

## Build from source

Use Xcode with the macOS 26 SDK. The first Apple Silicon build also needs Go 1.26.12 or Go 1.21+ with toolchain downloads enabled. Run these commands from the repository root.

```bash
./native/macos/test.sh
./native/macos/build.sh
./native/macos/package.sh
```

Tests exercise loopback proxies, simulated changes, session messages and read-only IPv4 and IPv6 route snapshots. They require no administrator access and leave network settings unchanged. To also check both generated tunnel configurations with the engine on your Mac, run the following after building.

```bash
PS_TUN_CHECK_BINARY="$PWD/build/runtime/$(uname -m)/sing-box" ./native/macos/test.sh
```

The build downloads and verifies pinned inputs, then caches them in `build/runtime/`. Set `SING_BOX_SOURCE` to the official source ZIP or `SING_BOX_ARCHIVE` to the Intel legacy tarball to supply local copies. The Intel build uses the upstream legacy executable. The Apple Silicon build uses the same unmodified source with the gVisor stack enabled.

The build produces separate Intel and Apple Silicon apps in `build/native/macos/`. The packaging script uses Finder to lay out the DMG and writes both images to `dist/`. Distribute the accompanying `sing-box-1.14.12-source.zip` alongside the DMGs. Pass `x86_64` or `arm64` to either script to select a single architecture.

The build scripts use ad hoc signing. For a notarized build, sign the helper with Developer ID before generating its runtime hash, then sign and notarize the app and its distribution image.
