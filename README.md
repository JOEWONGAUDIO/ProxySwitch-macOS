<p align="center">
  <img src="assets/images/proxy_switch_logo.png" width="96" alt="Proxy Switch logo">
</p>

<h1 align="center">Proxy Switch for macOS</h1>

Switch between proxy profiles and manage static IPv4 routes from one native macOS window. Use the menu bar to change proxies or jump to your routes.

![Proxy Switch for macOS, showing the proxy profile list](docs/screenshots/macos.png)

*Screenshots show the SwiftUI views on macOS 26.7.3 with example profiles and simulated route states.*

## Features

- Independent static IPv4 routes with live status, multi-selection, JSON import and export, and optional restoration reminders.
- Named profiles for HTTP, HTTPS, and SOCKS, with optional authentication.
- A **No Proxy** action that turns off manual proxy settings, automatic configuration, and proxy discovery for the active network service.
- A menu bar icon that reflects the system proxy status and lets you switch profiles.
- Finder-style sidebar material, with Liquid Glass on macOS 26.
- Light, Dark, and Follow System appearances, plus 13 interface languages. Language changes apply when confirmed.
- Optional launch at login and start minimized.

## Install

Choose the **Intel (x86_64)** or **Apple Silicon (arm64)** DMG from the repository’s GitHub Releases page. Open it and drag **Proxy Switch** into **Applications**. The app requires macOS 13 or later. macOS may request permission when proxy settings change.

## Static routes

Select **Static Routes** beside **Proxy Profiles** at the top of the main window, or choose **Static Routes** in the menu bar. Changing proxies, including **No Proxy**, leaves routes alone.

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

Use Xcode with the macOS 26 SDK. From the repository root:

```bash
./native/macos/test.sh
./native/macos/build.sh
./native/macos/package.sh
```

The test script uses simulated changes and reads the live IPv4 table without requesting authorization or modifying routes.

The build produces separate Intel and Apple Silicon apps in `build/native/macos/`. The packaging script uses Finder to lay out the DMG and writes both images to `dist/`. Pass `x86_64` or `arm64` to either script to select a single architecture.

The default build uses ad hoc signing. Public distribution requires Developer ID signing and notarization.
