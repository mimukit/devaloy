# Plan: Run a headless Android emulator on the box

## Context

An agent on the box verifies a web change in headless Chromium through `playwright-cli` (`WITH_BROWSER`). It has no matching way to verify an Android app. The first user is saasaloy issue #437, which adds an Expo SDK 58 app (React Native 0.88, NativeWind 5). The agent must install a dev-client APK, drive UI flows, take light and dark screenshots, and read logs, with no human.

An Android emulator needs KVM. Without hardware acceleration a current emulator stops with "x86_64 emulation currently requires hardware acceleration!", and recent builds refuse ARM images on an x86_64 host. Today the box has no `/dev/kvm`, no JDK, no Android SDK, no emulator and no Maestro.

Facts measured on the box `devaloy` on devaloy-metal on 2026-12-23:

- `RUNTIME=container`, under Sysbox: `/proc/self/uid_map` is `0 165536 65536`, and `Seccomp: 2`.
- A device passed into the box shows as `nobody:nogroup`. `/dev/net/tun` is `crw-rw-rw- 1 nobody nogroup 10, 200`.
- The host CPU (i7-7700K) has `vmx`, and `/sys/module/kvm_intel/parameters/nested` is `Y`.
- The box has 8 CPUs with no CPU limit, a memory limit of 28 GiB (`memory.max` 30064771072) and 558 GB free on `/home/dev`.

## Options considered

A research pass on 2026-12-23 compared these routes:

| Route | Result |
| --- | --- |
| Emulator in the box with `/dev/kvm` passed in | Chosen. Free, a loop of seconds, and local Metro works through `adb reverse`. Needs only a `devices:` entry. |
| Emulator container on the host next to the box (budtmo/docker-android, google/android-emulator-container-scripts), reached with `adb connect` | Fallback. Needs no box change, but adds a host service, an open adb port, and budtmo's free images stop at API 34. |
| Software-only emulator | Rejected. It does not boot. |
| Cuttlefish, redroid, Waydroid, Anbox | Rejected. Each needs `--privileged` or host binder modules, which the Docker rules forbid. |
| GitHub Actions with `reactivecircus/android-emulator-runner` | Kept for a later CI layer in the project repo. 5 to 15 minutes per run, no local Metro. |
| EAS Workflows Maestro job, Maestro Cloud, BrowserStack, AWS Device Farm, Genymotion SaaS | Kept for later iOS or release checks. Paid per minute or per month, and no local Metro. |
| Firebase Test Lab | Rejected. Deprecated, shutdown 2027-09-30, and no Maestro. |

## Design decisions

| Decision | Resolution |
| --- | --- |
| Device access | Pass `/dev/kvm` into the box with a `devices:` entry. No `--privileged`, no `SYS_ADMIN`, no Docker socket. |
| Permission under Sysbox | `group_add: kvm` does not work, because the host `kvm` group is not mapped into the box's user namespace. The host sets `/dev/kvm` to mode `0666` with a udev rule. Accepted on a host the owner uses alone. |
| Where the device line lives | In an optional compose override file `docker-compose.kvm.yml`, not in `docker-compose.yml`. Compose fails to start when a listed device is missing, and arm64, Upstash and some VM hosts have no `/dev/kvm`. |
| Key | One new key `WITH_ANDROID`, default `false`, with a build half and a runtime half like `WITH_BROWSER`. |
| System libraries | `config/apt/android.txt`, installed by `lib/system/` when `WITH_ANDROID=true`. The exact list comes from `ldd` on the emulator binary during Phase 2. |
| JDK | `config/mise/optional/android.toml` with `java = "temurin-17"`. |
| SDK location | `~/.local/share/android-sdk` in the home volume, so a rebuild keeps it. `ANDROID_HOME` and `PATH` are exported in every shell, the same way the `PLAYWRIGHT_MCP_*` defaults are. |
| SDK packages | `platform-tools`, `emulator`, `platforms;android-36`, the matching `build-tools` and `system-images;android-35;google_apis;x86_64`. The bootstrap creates one AVD named `devaloy-35`. |
| Driver | Maestro CLI at a pinned version, installed into the home volume. `maestro mcp` is registered for Claude Code and Codex in Phase 4. |
| Runtime | The container runtime only. A native VM needs nested virtualization from its provider, so the native installer skips the key with a message until someone tests it. Upstash skips it. |

## Phase 0: Host change (attended, the owner runs it on devaloy-metal)

1. Run `ls -l /dev/kvm`. If it shows `crw-rw-rw-`, go to step 3.
2. Write `/etc/udev/rules.d/65-kvm.rules` with `KERNEL=="kvm", GROUP="kvm", MODE="0666"`. Then run `sudo udevadm control --reload && sudo udevadm trigger --name-match=kvm`.
3. Create `docker-compose.kvm.yml` next to `docker-compose.yml` with a `devaloy` service that adds `- /dev/kvm:/dev/kvm` under `devices:`. Compose merges the `devices:` list with the `/dev/net/tun` entry.
4. Recreate the box with `docker compose -f docker-compose.yml -f docker-compose.kvm.yml up -d`. Every agent session on the box stops, so run it when no agent works. No `--build` is needed for this step.
5. In the box, run `ls -l /dev/kvm` and `test -r /dev/kvm -a -w /dev/kvm && echo ok`.

Done when step 5 prints `ok`. If it does not, stop and record the output: Sysbox passthrough of `/dev/kvm` is not tested yet. `/dev/net/tun` works the same way, which is why the plan expects success.

## Phase 1: `WITH_ANDROID` in the shared install layers

- Add the build arg and the runtime variable `WITH_ANDROID` to `docker-compose.yml`, with comments in the style of `WITH_BROWSER`.
- Add `config/apt/android.txt` and a step in `lib/system/steps.sh` and `lib/system/install.sh`. Record `WITH_ANDROID` in `build-flags`.
- Add `config/mise/optional/android.toml` and its fragment handling in `bootstrap-toolchain.sh`.
- In `bootstrap-toolchain.sh`, when `WITH_ANDROID=true`: download the Android command-line tools at a pinned build with a checksum, accept the licenses, install the SDK packages, create the AVD if it is missing, and install Maestro at a pinned version. Make each step idempotent, gated by the install marker the script already uses.
- Export `ANDROID_HOME`, `ANDROID_SDK_ROOT` and the `platform-tools`, `emulator` and `cmdline-tools/latest/bin` paths in `lib/steps/env.sh`.
- Add a `doctor_gated WITH_ANDROID 'android emulator' …` row in `lib/doctor.sh`. It checks `/dev/kvm` access, `emulator -accel-check`, `adb version` and `maestro --version`.
- Add `docker-compose.kvm.yml` to the repo as the override from Phase 0, and document it.
- Document the key in `docs/wiki/reference.md` and a new how-to `docs/wiki/run-an-android-emulator.md`: the host udev rule, the override file, the disk cost (about 10 GB) and the RAM cost (about 4 GB per running emulator).

Done when a box rebuilt with `WITH_ANDROID=true` and the override passes the new doctor row.

Implementation notes, 2026-12-23:

- The command-line tools are pinned at 22.0 (build 15859902), not the newest 24.0. From 23.0, `sdkmanager` is a wrapper that downloads and updates a separate `android` CLI into `~/.android` at run time and collects usage data.
- Maestro is pinned at 2.14.0. The SDK install measured 4.9 GB, Maestro 379 MB, and the JDK about 190 MB.
- `config/apt/android.txt` holds `libx11-6`, `libxcb1` and `libbsd0`. In a test image built with `WITH_BROWSER=false`, `ldd` on the headless emulator found `libX11.so.6` missing without the list and nothing missing with it. The Android layer adds 6 MB to the image.
- The key applies on the container runtime on x86_64 only (`android_on` in `lib/steps/common.sh`). Elsewhere the boot logs a warning and records `WITH_ANDROID=false` in `runtime-flags`.
- The doctor row is a custom `doctor_android`, not `doctor_gated`. It reads the applied key from `runtime-flags`, because an image built before the key has no `WITH_ANDROID` line in `build-flags`, and its detail names the part that fails.
- avdmanager and Maestro write under Java's `user.home`, not `HOME`. The bootstrap sets `ANDROID_USER_HOME` so the AVD lands in `$HOME/.android`.

## Phase 2: Spike (proves the loop)

Run this in a throwaway saasaloy project under `.dev/` in the saasaloy repo.

1. Boot the emulator: `emulator -avd devaloy-35 -no-window -gpu swiftshader_indirect -no-audio -no-boot-anim &`.
2. Run `adb wait-for-device shell getprop sys.boot_completed` until it prints `1`. Record the boot time.
3. Run `ldd "$ANDROID_HOME/emulator/qemu/linux-x86_64/qemu-system-x86_64" | grep 'not found'`. Put each missing library in `config/apt/android.txt`.
4. Build and install the dev-client APK with `expo run:android`. The first Gradle build downloads the NDK. Record its time and peak RAM.
5. Run `adb reverse tcp:8081 tcp:8081` and start Metro.
6. Run one Maestro flow that opens the sign-in screen and ends in `takeScreenshot`. Run `adb shell cmd uimode night yes` and take a second screenshot.
7. Save `adb logcat -d` to a file.
8. Stop the emulator with `adb emu kill` and stop Metro.

Done when the emulator boots in less than 2 minutes, both PNGs show the sign-in screen with correct NativeWind 5 styles under the swiftshader GPU, and logcat has no fatal error. Record the times in this plan.

### Phase 2 results, 2026-12-24

Done. All three conditions pass. The run used the project `.dev/android-0019` in the saasaloy worktree for PR #440 (commit `4d3cc5de`), made with the commands in saasaloy's QA plan 0151. The flow, both PNGs and the logs are in `.dev/android-0019/spike-0019/` in that worktree.

| Measure | Result |
| --- | --- |
| Cold boot to `sys.boot_completed=1` | 33 s (target: less than 120 s) |
| First `expo run:android` (prebuild, Gradle, install) | 685 s |
| Memory `used` (from `free -m`, 5 s samples) | 7,956 MB before the build with the emulator up, 20,494 MB peak |
| Disk added by the first build | NDK 27.1 and CMake 3.22.1 take the SDK from 4.9 GB to 7.2 GB; `~/.gradle` is 4.1 GB |
| First Metro bundle | 12.9 s, 2,267 modules |
| Maestro sign-in flow, warm | 17 s |
| Fatal lines in logcat | 0 |

Host work for Phase 0: the udev rule went on `brainaloy-metal`. Dokploy runs compose with only `-f ./docker-compose.yml`, so `COMPOSE_FILE` in `.env` has no effect there. The Dokploy custom command for the `devaloy-metal` compose now adds `-f ./docker-compose.kvm.yml`.

Findings:

- Step 3 is wrong as written. The windowed `qemu-system-x86_64` lists 23 missing libraries, but they are the emulator's own bundled libraries, which the launcher adds at run time. With `LD_LIBRARY_PATH` set to `emulator/lib64`, `lib64/qt/lib` and `lib64/gles_swiftshader`, the headless binary that `-no-window` runs has no missing library. The windowed binary needs only `libxkbfile1`. `config/apt/android.txt` needs no change.
- Open the dev client with `exp+<slug>://expo-development-client/?url=http%3A%2F%2Flocalhost%3A8081`. Two flows that started with `launchApp: {clearState: true}` stayed on the dev launcher, and Metro got no request. The same link worked from `adb shell am start` and then from Maestro without `launchApp`. I did not isolate the cause.
- The first load shows the dev menu sheet with a "Continue" button. The flow taps it with `optional: true`.
- Maestro 2.14 writes `takeScreenshot` into its test output folder, not the current directory. Pass `--test-output-dir` to get the PNG at a known path. The folder under `~/.maestro/tests/` grows with each run.
- Night mode changes the app colors through NativeWind with no reload. Prebuild warns that `userInterfaceStyle` needs `expo-system-ui`; that is a saasaloy item for Phase 3.
- Logcat has one `ReactNoCrashSoftException` from `onWindowFocusChange` before the React context is ready. It is not fatal.

## Phase 3: Hand the loop to the project

This phase belongs to saasaloy, filed as an issue there, not to devaloy:

- Maestro flows in `apps/mobile/.maestro/` in the mobile module.
- A `pnpm mobile:verify` script that boots the emulator when none runs, installs the APK, runs the flows, and writes screenshots and logcat to `/tmp`.
- The `saasaloy-mobile` skill, `qakit` and `verifykit` call it.
- A GitHub Actions job runs the same flows on KVM for each PR.

## Phase 4: Agent tools (optional)

- Register `maestro mcp` for Claude Code and Codex through `config/claude` and `config/codex`, gated by `WITH_ANDROID`.
- Test `expo-mcp` for logs and screenshots by `testID`. Its docs do not say whether the Android tools work on a Linux host.

## Phase 5: Emulator pool for parallel worktrees (built 2026-12-24)

Several worktrees and agents test at the same time on one box, and an emulator is too heavy to start one per worktree. Measured on devaloy-metal with two emulators of the AVD `devaloy-35` (2 GB guest RAM, 4 vCPUs): about 3.4 GB of RAM and about two cores each, and a boot of 56 s and 58 s when both boot together (33 s alone). One cold Gradle build adds about 12.5 GB at its peak, and the box has 30 GB.

- `lib/android.sh` adds `devaloy android run | lease | release | build | status | stop | reap`.
- A lease is a `flock` on `~/.local/state/devaloy/android/slot-N.lock`. `run` holds it for the life of one command. `lease` hands it to a detached `sleep TTL`, so a lease lasts across shell calls. The kernel drops the lock when the holder dies, so a crashed agent never leaves a slot leased.
- Every slot boots the same AVD with `-read-only` on console port `5600+2N`. A warm free slot wins over a cold one. A new slot does not boot when `MemAvailable` is below 4 GB.
- A released emulator stays up for `DEVALOY_ANDROID_IDLE` (900 s). One reaper per box stops it after that, prunes the APK cache and `~/.maestro/tests`, and exits when no emulator runs.
- `build -- CMD` is a box-wide lock, so two Gradle builds never run at once.
- `DEVALOY_ANDROID_APK_CACHE` names a shared folder for debug APKs by native fingerprint. The projects fill it; plan 0142 in saasaloy uses it.
- The doctor row adds "N of POOL emulators up".

The lease reset removes the `adb reverse` rules first, waits one second, then force-stops every installed app. The order matters: Expo CLI 58.1.27 exits on an unhandled `ECONNRESET` when an app is killed while its reverse connection to Metro is open. With the old order, 3 of my parallel test runs crashed a Metro, and that Metro can belong to another worktree.

Tests, 2026-12-24:

| Test | Result |
|---|---|
| Two `run` leases and a third with `--wait`, pool 2 | Both slots booted in 42 s. The third waited, then got the warm `emulator-5600`. One reaper ran. |
| `lease` in one shell call, use in the next | Both leases held after the call ended. |
| The spike flow after `pm clear`, both devices | Failed: the dev client opens its menu over the app on the first load after a clear. `disableOnboarding=1` does not stop it. |
| The flow with a `runFlow` that presses Back when "Reload" is visible | Passed on both devices, 27 s and 31 s. |
| 3 rounds of release, lease and the flow in parallel, each device on its own Metro (8081 and 8082) through `adb reverse tcp:8081 tcp:<port>` | 6 of 6 passed, 47 to 93 s. No Metro crash. |
| Two `build` commands at once | The second waited for the first. |
| `DEVALOY_ANDROID_IDLE=0 devaloy android reap` | Both emulators stopped; the reaper exited a minute later. |

Not solved: a Metro also exited once when the reaper stopped the emulator it had served, after the reverse rules were gone. The project runner must check Metro and start it again. The dev-menu sheet and the `clearState` result in Phase 2 have the same cause, so a flow can start from a clean state after `pm clear`.

## Risks

- Sysbox passthrough of `/dev/kvm` is not tested. Phase 0 step 5 proves or disproves it. If it fails, use the fallback: an emulator container on the host with `--device /dev/kvm`, with port 5555 published on `127.0.0.1` only, reached by `adb connect`.
- Mode `0666` on `/dev/kvm` lets every host user create VMs. Accepted on a host the owner uses alone. A shared host keeps `0660` and does not get this key.
- The box is often loaded: the load average was about 20 on 8 cores on 2026-12-23. A boot and a Gradle build are slow under that load.
- The swiftshader software GPU may draw NativeWind 5 wrong. Phase 2 shows it.
- Each running emulator takes about 3.4 GB (measured in Phase 5) of the 28 GiB box limit. The pool in Phase 5 caps how many run at once.
