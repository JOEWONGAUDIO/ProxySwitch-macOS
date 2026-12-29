<p align="center">
  <img src="assets/images/proxy_switch_logo.png" width="96" alt="Proxy Switch logo">
</p>

<h1 align="center">Proxy Switch for macOS</h1>

Switch proxies from the menu bar, use TUN for apps that ignore the system proxy, and route specific networks through a local gateway. Version 3.1 brings the bright blue controls from Proxy Switch for Windows to native SwiftUI on macOS.

![Proxy Switch for macOS, showing TUN mode beside Add Proxy](docs/screenshots/macos.png)

*Screenshots show the SwiftUI views on macOS 26.7.3 with example profiles and simulated TUN and route states.*

## Features

- Independent static IPv4 routes with live status, multi-selection, JSON import and export, and optional restoration reminders.
- Named profiles for HTTP, HTTPS, and SOCKS, with optional authentication.
- Optional TUN mode for public IPv4 and global unicast IPv6 connections.
- A **Direct (turn off proxy)** action that stops TUN and turns off manual proxy settings, automatic configuration, and proxy discovery for the active network service.
- A menu bar icon that reflects the system proxy status and lets you switch profiles.
- Finder-style sidebar material, with Liquid Glass on macOS 26.
- Light, Dark, and Follow System appearances, plus 13 interface languages. Language changes apply when confirmed.
- Optional launch at login and start minimized.

## Install

Choose the **Intel (x86_64)** or **Apple Silicon (arm64)** DMG for your Mac running macOS 13 or later. Quit an older copy from the menu bar, then drag **Proxy Switch** into **Applications**. Existing proxy and route profiles are preserved. macOS may request permission when proxy settings change.

## TUN mode

1. In **Proxy Profiles**, select a working proxy. Use **Add Proxy** to save the server’s IPv4 address, port and protocols if needed.
2. Turn on **TUN mode** beside **Add Proxy** or in the menu bar. Approve the macOS administrator prompt. Cancelling leaves your system proxy unchanged.
3. Wait for **TUN enabled**. Apps using the system proxy keep using it. The tunnel handles additional public connections, including connections from other users on this Mac. Switching profiles reconnects the tunnel and may interrupt open connections.
4. Turn off TUN to keep using just the system proxy. **Direct (turn off proxy)** turns both off. Closing the window keeps TUN running in the menu bar. Quitting stops TUN and leaves the system proxy as configured. TUN starts off at each launch.

### What goes through the tunnel

- SOCKS5 takes priority on mixed profiles. UDP requires upstream support for UDP ASSOCIATE. HTTP and HTTPS profiles use HTTP CONNECT for TCP, subject to the proxy’s port restrictions. HTTP mode rejects other public UDP traffic. Public ICMP is rejected, so ping is unsuitable for testing.
- DNS settings stay unchanged. Standard port 53 traffic goes direct. Private networks, the proxy server, loopback and existing unscoped non-default routes bypass TUN. Apps that explicitly send LAN requests to a proxy still use that proxy. A local proxy needs an identifiable listening process so its own connections can bypass TUN.
- A temporary macOS virtual interface uses more-specific routes, leaving the default gateway intact. Changes to existing prefixes may cause a brief reconnect. A competing VPN or conflicting route can prevent startup. There is no kill switch. If TUN stops, applications that ignore the system proxy can resume direct connections.

**TUN enabled** confirms that the proxy preflight, interface and route checks passed. Preflight contacts only the selected server. It checks SOCKS5 negotiation and requested authentication, or TCP reachability for HTTP-only profiles. To check forwarding, compare the upstream proxy log with TUN off and on while running `curl --noproxy '*' -I https://example.com`. Verify that the LAN and any static routes remain reachable and `/sbin/route -n get default` still reports your usual gateway.

### Authorization and components

The UI runs as your normal user. macOS authorizes a temporary session helper. No persistent privileged service is installed and the app never handles your administrator password. The launcher verifies both executables against their build-time SHA-256 digests before running them from a private directory. TUN configuration travels through a local socket and pipes. Existing proxy credentials stay in `proxies.json`, so keep that file private. Each TUN credential field is limited to 255 UTF-8 bytes.

The package includes [sing-box 1.14.12](https://github.com/SagerNet/sing-box/releases/tag/v1.14.12) as a separate process. See the [third-party notices](third_party/THIRD-PARTY-NOTICES.txt) for license and source details.

## Static routes

Select **Static Routes** beside **Proxy Profiles** at the top of the main window, or choose **Static Routes** in the menu bar. Changing proxies, including **Direct (turn off proxy)**, leaves static routes alone.

![Static Routes with per-route switches and recovery options](docs/screenshots/routes.png)

1. Click **Add Route**. Optionally give it a name.
2. Enter a destination network and prefix length separately or paste a CIDR into **Destination**. For a single host, use /32.
3. Enter a reachable IPv4 gateway. Review the destination, gateway and subnet mask in the preview.
4. Choose **Save** to keep the profile without changing the system or **Save and Enable** to request activation. If you cancel authorization, the saved profile remains available.

<p align="center">
  <img src="docs/screenshots/route-editor.png" width="498" alt="Route editor with a destination network, prefix length, gateway and subnet mask preview">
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

The default build uses ad hoc signing. Public distribution requires Developer ID signing and notarization.
