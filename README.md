# FanGuard

A small macOS menu bar app that turns the fans up to maximum when your Mac gets hot or busy, and hands them back to the system when things calm down.

Apple Silicon only. macOS 14 or later.

<img src="Design/out/FanGuard-icon-1024.png" width="128" alt="FanGuard icon">

## What it does

- **Thresholds mode.** Fans go to max when CPU usage, GPU usage or the hottest temperature sensor stays above its threshold (defaults: 85 %, 85 %, 90 °C) for a short delay, and return to automatic after a calm period. Usage only counts while the machine is actually warm (70 °C by default), so a short burst of work on a cool Mac does not spin the fans up.
- **Always max** and **Off** modes.
- Hysteresis and delays so the fans do not flap on and off.
- The menu shows current readings and why the fans are, or are not, engaged.

## How it works

Writing fan settings needs root, so FanGuard is split in two:

- **The app** (`App/`) runs as you. It reads sensors, decides when the fans should be forced, and shows the menu.
- **The helper** (`Helper/`) is a small launchd daemon that runs as root and is the only part that writes to the SMC. The app talks to it over XPC.

The helper is deliberately limited:

- It only accepts connections from the FanGuard app. A signed helper requires the app to be signed by the same team. An unsigned helper, installed by hand, requires the exact app binary it was installed for (see [Signing](#signing)); without that it refuses every connection.
- Fans are forced only while the app keeps renewing a lease. If the app quits, crashes, or stops answering, the lease expires and the helper restores automatic fan control.
- It also restores automatic control on disconnect, on SIGTERM and when it starts.
- It has no network code.

The threshold logic lives in `App/FanPolicy.swift`, separate from timers, sensors and XPC.

## Building

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
./build.sh          # Release build, installs to /Applications and launches
./build.sh Debug
```

Debug builds register `fanguard://` URLs as test hooks (switch mode, install or uninstall the helper). Any app or web page can open such a URL, so use Debug builds for development only. Release builds do not handle them.

Run this from a native arm64 shell. The fan-control code is chosen at compile time, and `check-arch.sh` refuses a build that contains an x86_64 slice.

### Signing

This repository ships with code signing turned off and no team or signing identity. An unsigned build runs and shows readings, but macOS will not register the root helper from an unsigned app, so the app cannot install the helper itself. There are two ways to get fan control.

**Unsigned, helper installed by hand.** After `./build.sh`, run:

```sh
sudo ./install-helper.sh
```

This copies the helper to `/Library/PrivilegedHelperTools`, owned by root, and loads it as a plain launchd daemon. Nothing is signed. The script records the code hash of the installed app binary, and the helper accepts connections from that binary only, so run the script again after every rebuild. `sudo ./uninstall-helper.sh` stops the helper, which restores automatic fan control, and removes it.

**Signed.** Sign the build yourself, with your own identity and team, by changing the signing settings in `project.yml` locally. The app then installs the helper from its menu. Ad-hoc signing does not count: the app and helper check each other's team.

No signed builds are provided.

## Warning

This software forces your fans by writing to the SMC through a helper that runs as root. That is outside what Apple supports. It may stop working with any macOS update, and you use it entirely at your own risk. Read the code before you run it.

## License

MIT. See [LICENSE](LICENSE).

`Shared/SMC.swift` is adapted from [Stats](https://github.com/exelban/stats) by Serhiy Mytrovtsiy, also MIT. See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
