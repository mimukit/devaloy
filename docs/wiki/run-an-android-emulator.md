# Run an Android emulator

`WITH_ANDROID=true` gives an agent on the box a headless Android emulator and [Maestro](https://maestro.mobile.dev) to drive it. An agent can install a dev build of an app, run UI flows, take screenshots and read `logcat` with no human and no display.

The emulator needs KVM. Without hardware acceleration a current emulator refuses to start an x86_64 system image, so the host has to pass `/dev/kvm` into the box. That is a host change, and it is the first part of this page.

## What you need

- An x86_64 host whose CPU has virtualization turned on. On the host, `grep -cE 'vmx|svm' /proc/cpuinfo` prints a number above 0, and `/dev/kvm` exists.
- The container runtime. A native VM needs nested virtualization from its provider, which nobody has tested yet, so the native installer and the Upstash installer skip the key with a warning. An arm64 host is skipped too.
- About 6 GB free in the home volume for the install (measured on 2026-12-23: 4.9 GB SDK, 379 MB Maestro, about 190 MB JDK), plus up to 10 GB for the AVD data image and the Gradle and NDK caches after the first app build.
- About 4 GB of RAM for each running emulator, counted against `DEVALOY_MEM_LIMIT`.

## 1. Give the box access to `/dev/kvm` (on the host)

Run these on the Docker host, not on the box.

Look at the device first:

```sh
ls -l /dev/kvm
```

If the mode is `crw-rw-rw-`, go to step 2. If it is `crw-rw----`, set mode `0666` with a udev rule:

```sh
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666"' | sudo tee /etc/udev/rules.d/65-kvm.rules
sudo udevadm control --reload
sudo udevadm trigger --name-match=kvm
ls -l /dev/kvm
```

The mode is needed because of Sysbox. Under `sysbox-runc` the box's root is an unprivileged host user, the host's `kvm` group is not mapped into the box, and the device shows as `nobody:nogroup`. `group_add: kvm` therefore gives no access. Mode `0666` lets every user on the host create virtual machines, so do this only on a host you use alone. On a shared host, keep `0660` and leave `WITH_ANDROID` off.

## 2. Set the key and start the box with the override

In `.env`:

```sh
WITH_ANDROID=true
```

`docker-compose.kvm.yml` in the repo adds `/dev/kvm` to the box's `devices:` list. It is a separate file because compose refuses to start a container when a listed device is missing, and many hosts have no `/dev/kvm`. Compose appends its list to the `/dev/net/tun` entry in `docker-compose.yml`.

`WITH_ANDROID` is also a build argument, so the first start after you set it needs `--build`:

```sh
docker compose -f docker-compose.yml -f docker-compose.kvm.yml up -d --build
```

Recreating the container stops every agent session on the box. Run it when no agent works.

Every later `up` needs both `-f` flags, or the next recreate drops the device. To make the override the default for this checkout, add this line to `.env`:

```sh
COMPOSE_FILE=docker-compose.yml:docker-compose.kvm.yml
```

Dokploy ignores `COMPOSE_FILE`, because it runs compose with its own `-f ./docker-compose.yml`. For a Dokploy deploy, set the compose app's custom command to `compose -p <appName> --env-file .env -f ./docker-compose.yml -f ./docker-compose.kvm.yml up -d --build --remove-orphans`, then redeploy.

The first boot after the change installs Java 17, the Android SDK, the AVD `devaloy-35` and Maestro into the home volume. The Java install is part of the normal toolchain step. The rest runs in the background after T3 Code and Paseo start, so the box is usable while it downloads. On a cold volume it takes a few minutes; follow it with `docker logs -f devaloy` and wait for `Android SDK ready`.

## 3. Check the box

On the box:

```sh
ls -l /dev/kvm
test -r /dev/kvm -a -w /dev/kvm && echo ok
devaloy doctor
```

The first command shows the device, the second prints `ok`, and `devaloy doctor` shows `android emulator` as `ok` with the Maestro version. When the row is `broken`, its detail names the part to fix:

| Detail | Fix |
|---|---|
| `the image has no emulator libraries` | Rebuild: `docker compose ... up -d --build`. |
| `no /dev/kvm` | Start the box with `docker-compose.kvm.yml` (step 2). |
| `cannot open /dev/kvm (crw-rw---- ...)` | Set mode `0666` on the host (step 1). |
| `the SDK install is still running` | Wait for `Android SDK ready` in the container log, then run `devaloy doctor` again. |
| `no SDK in ...` or `maestro does not run` | Run `devaloy update`, then read its output. |
| `emulator -accel-check failed: ...` | Read the reason. It usually means KVM is off in the host BIOS or the `kvm_intel` or `kvm_amd` module is not loaded on the host. |

## 4. Run the emulator

The SDK tools are on `PATH` in every shell on the box, and `ANDROID_HOME` points at `~/.local/share/android-sdk`.

Start the emulator headless and wait for Android to finish its boot:

```sh
emulator -avd devaloy-35 -no-window -gpu swiftshader_indirect -no-audio -no-boot-anim &
adb wait-for-device
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ]; do sleep 2; done
```

Let the app on the emulator reach Metro on the box, then run a flow:

```sh
adb reverse tcp:8081 tcp:8081
maestro test --test-output-dir /tmp/maestro-out flow.yaml
```

To load an Expo dev client from Metro, start the flow with `openLink` on `exp+<slug>://expo-development-client/?url=http%3A%2F%2Flocalhost%3A8081`. Do not put `launchApp` with `clearState: true` before it: in the spike for plan 0019 the app then stayed on the dev launcher. On the first load, the dev menu shows a sheet with a "Continue" button, so tap it with `optional: true`.

Take a screenshot in a flow with `takeScreenshot`. Maestro writes it into the `--test-output-dir` folder, or into `~/.maestro/tests/` when you do not give one. From the shell, use `adb exec-out screencap -p > /tmp/screen.png`. Switch to dark mode with `adb shell cmd uimode night yes`. Save the log with `adb logcat -d > /tmp/logcat.txt`.

Stop the emulator when you are done:

```sh
adb emu kill
```

Each running emulator holds about 4 GB of RAM. Agents that work in parallel should share one emulator or stop it after use.

## What the bootstrap installs

| Part | Where | Pin |
|---|---|---|
| Java 17 (Temurin) | mise, `config/mise/optional/android.toml` | `temurin-17`, newest 17.x |
| Android command-line tools | `~/.local/share/android-sdk/cmdline-tools/latest` | 22.0, SHA-256 checked |
| `platform-tools`, `emulator`, `platforms;android-36`, `build-tools;36.0.0`, `system-images;android-35;google_apis;x86_64` | `~/.local/share/android-sdk` | package paths, checked by `sdkmanager` |
| AVD `devaloy-35` (`pixel_6`) | `~/.android/avd` | created once |
| Maestro | `~/.local/share/maestro`, linked from `~/.local/bin/maestro` | 2.14.0, SHA-256 checked |

The command-line tools stay at 22.0 on purpose. From 23.0, `sdkmanager` is a wrapper that downloads and updates a separate `android` CLI at run time and collects usage data, so a pin would no longer fix what runs. The pins are at the top of the Android section of `bootstrap-toolchain.sh`, and changing one makes the next boot rerun the install.

## Turn it off

Set `WITH_ANDROID=false` and run `docker compose up -d --build`. Nothing is uninstalled. To take back the disk, run this on the box:

```sh
rm -rf ~/.local/share/android-sdk ~/.android ~/.local/share/maestro ~/.local/bin/maestro
```

The JDK leaves with the next `mise prune`.
