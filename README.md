# Jetport

A native macOS client for [JetKVM](https://jetkvm.com) devices. Open your KVM from the Dock instead of a browser tab: live video, keyboard, mouse and clipboard typing, over your local network or through JetKVM Cloud.

![Jetport looking for devices](screenshots/empty-state.png)

> Jetport is an independent, unofficial project. It is not affiliated with, endorsed by or sponsored by JetKVM or its makers. JetKVM is a trademark of its owner.

## Status

Early. It has been tested against one JetKVM (hardware `jetkvm-v2`, firmware 0.5.11) and nothing else. Expect rough edges on other firmware versions.

Known to work:

- Finding devices on the local network and connecting to them
- Devices with and without a local password
- Signing in to JetKVM Cloud and connecting through it
- H.264 and H.265 video at 1080p60

Built but lightly tested:

- Keyboard, mouse and scroll input
- Devices serving HTTPS with a self-signed certificate
- Falling back to the cloud when a device is not on the local network
- Error messages for a wrong password or an expired session

Not there yet: audio, virtual media, the serial terminal, device settings, and anything the JetKVM web UI offers beyond the screen and input.

## Features

- **Automatic discovery.** JetKVMs on your network appear by themselves (Bonjour, `_jetkvm._tcp`). You can also add one by hostname, IP or Tailscale address.
- **JetKVM Cloud.** Sign in with the same Google account you use at app.jetkvm.com. A device that is both local and in your cloud account shows as one card, named from the cloud, and connects directly when it can.
- **H.265.** Decoded in hardware with VideoToolbox when your Mac supports it; H.264 otherwise. Toggle it under **Video → Use H.265 When Available**.
- **Keys macOS keeps for itself.** A toolbar menu sends Ctrl+Alt+Delete, Alt+Tab, the Windows key and friends.
- **Type Clipboard.** Types your clipboard's text on the remote machine as keystrokes (US layout).
- **Password managers.** The device password field works with macOS AutoFill, including third-party providers such as 1Password.

## Requirements

- macOS 14 or later
- Swift 5.9 or later. Xcode is not required; the Command Line Tools are enough.

## Build

```bash
./build.sh
```

```bash
open dist/Jetport.app
```

The script builds with SwiftPM, assembles `dist/Jetport.app`, embeds the WebRTC framework, generates the icon and signs the bundle ad hoc.

Two things to know about ad-hoc signing:

- macOS treats every rebuild as a new app, so it will ask again for Keychain access and for permission to control your browser.
- If you build with the Command Line Tools on a machine whose newest SDK is macOS 27, the script picks the macOS 26 SDK. The newer one needs a SwiftUI macro plugin that only ships with Xcode.

## How it works

Jetport speaks the same protocols as the JetKVM web UI.

- **Signaling** is a WebSocket, either to the device (`/webrtc/signaling/client`) or to JetKVM Cloud, exchanging a WebRTC offer, answer and ICE candidates.
- **Video** arrives as a WebRTC track and is drawn with `AVSampleBufferDisplayLayer`.
- **Input** goes over WebRTC data channels using the device's binary HID protocol: full keyboard reports, absolute pointer positions and wheel events.
- **Device state** (video signal, another session taking over) comes over a JSON-RPC data channel.

### Cloud sign-in

JetKVM Cloud only supports Google sign-in, and it finishes that sign-in on its own web address, so the usual native-app flow (`ASWebAuthenticationSession`) cannot be used. Instead:

1. Jetport starts the sign-in itself and opens Google's page in your default browser.
2. After you approve, the browser lands on a `api.jetkvm.com/oidc/callback` tab. Jetport reads that tab's address, closes it and completes the sign-in.

Step 2 uses macOS Automation, so the first time you will be asked whether Jetport may control your browser. It works with Safari and Chromium-family browsers. If you decline, or use another browser, Jetport asks you to paste the tab's address instead. The tab may briefly show an error before it closes; that is expected.

Cloud sessions last about an hour, after which you sign in again. That limit comes from the cloud, not from Jetport.

## Security

- **Your device password is never stored.** Jetport keeps only the session token the device returns after a successful login.
- **Sign-ins live in the Keychain.** Device tokens and the cloud session are held in memory while the app runs and in one login-Keychain item ("Jetport sessions") between runs. Nothing is written to a cookie file.
- **Forgetting a login.** Right-click a device and choose **Forget Saved Login**, or use **Devices → Forget Saved Device Logins**.
- **Self-signed certificates** are accepted only for the device you chose to connect to.
- **A JetKVM with no local password is open to everyone on its network.** That is a device setting, not something Jetport can change. Set a password in the device's own web UI under Settings → Access.
- Plain HTTP is the device default, so on an untrusted network a local password travels unencrypted unless you enable HTTPS on the device.

## Project layout

| Path | What it holds |
| --- | --- |
| `Sources/Jetport/JetportApp.swift` | App entry, menus, shared styling |
| `Sources/Jetport/HomeView.swift` | Device browser |
| `Sources/Jetport/SessionView.swift` | Live session window and its overlays |
| `Sources/Jetport/KVMSession.swift` | Connection, signaling, WebRTC, input |
| `Sources/Jetport/VideoSurface.swift` | Video rendering and keyboard/mouse capture |
| `Sources/Jetport/H265Decoder.swift` | VideoToolbox HEVC decoder for WebRTC |
| `Sources/Jetport/HID.swift` | HID message encoding and key maps |
| `Sources/Jetport/Devices.swift` | Saved devices and network discovery |
| `Sources/Jetport/Cloud.swift` | JetKVM Cloud account and sign-in |
| `Sources/Jetport/Vault.swift` | Keychain-backed session storage |
| `Support/` | `Info.plist` and the icon generator |

## Contributing

Issues and pull requests are welcome. Reports from other firmware versions and hardware revisions are especially useful: say which you have, and whether you connected locally or through the cloud.

## Acknowledgements

- [JetKVM](https://github.com/jetkvm) for open-sourcing the device firmware and cloud API, which made this possible.
- [stasel/WebRTC](https://github.com/stasel/WebRTC) for the prebuilt WebRTC framework.

## Updates

Released builds update themselves with [Squirrel.Mac](https://github.com/Squirrel/Squirrel.Mac).
They read a small feed attached to the newest GitHub release, download a newer version if there is
one, and install it when you quit. An update is installed only if it is signed with the same
Developer ID as the copy that is running; there is no separate update key.

Squirrel.Mac is built from pinned source by `Support/build-squirrel.sh`, which needs Xcode. A build
without it (the default for `./build.sh` on a machine with only the Command Line Tools) simply has
no updater. Jetport is built for Apple silicon only.

## License

[MIT](LICENSE). The bundled WebRTC framework is distributed under its own BSD-style license.
