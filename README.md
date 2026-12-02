# HomeBar

A small macOS menu bar app that controls the devices at home from one popover. No cloud account, no hub app: it talks to each device directly over the local network or Bluetooth.

## What it controls

- **Philips air purifier** over CoAP on the local network: power, mode, fan speed, live air quality readings.
- **Samsung TV** over its local WebSocket remote API: pairing, power, volume, navigation keys.
- **Philips Hue lights**, two ways: through a Hue bridge on the network, or bridgeless bulbs directly over Bluetooth.

Device addresses and the TV pairing token are stored in the app's own preferences on your Mac, never in the source.

## Build

Requires macOS 26 and Swift 6.

```sh
./build.sh            # builds build/HomeBar.app
./build.sh --install  # also copies it to ~/Applications and launches it
```

On first launch macOS asks for local network and Bluetooth access. Open Settings in the popover to enter your purifier and TV addresses; Hue devices are discovered automatically.

## Layout

```
Sources/HomeBar/
  Devices/   one file per device family, plus discovery and the shared store
  Support/   CoAP client, Philips payload crypto, LAN helpers
  Views/     SwiftUI views for the popover
```

## Notes

This is a personal tool, written for one home. It is published as is, in case the protocol code is useful to someone with the same devices.

MIT licensed.
