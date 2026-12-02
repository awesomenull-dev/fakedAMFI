# AMFIPresence

[The problem](#the-problem) · [How it works](#how-it-works) · [Install](#install) · [Configuration](#configuration) · [Build](#build) · [Testing](#testing) · [Troubleshooting](#troubleshooting)

> [!WARNING]
> **This kext is for a machine that already boots with SIP's kext-signing bit disabled.**
> It only changes what `AppleMobileFileIntegrity` reports to `tccd`; it does not re-enable
> signature enforcement and it does not restore SIP. Keep a working OpenCore config and a way
> back into your system before you add any kernel extension.

A Lilu plugin that makes `AppleMobileFileIntegrity` report its TCC entitlement hardening as
present, so privacy prompts (camera, microphone, screen recording, …) come back on a hackintosh
that had to give up the kext-signing bit.

Bundle identifier: `com.awesomenull.fakedamfi`.

## Compatibility

| Component | Supported | Notes |
| --- | --- | --- |
| macOS | 10.14 – 26.x | Range declared in the plugin configuration (`Mojave` – `Tahoe`). Verified on 26.7.3. |
| Kernel | 18.0.0+ | Verified on Darwin 25.6.0, `xnu-12377.161.15.701.48`. |
| Lilu | 1.6.0+ | Verified with Lilu 1.7.3. Must load **before** the plugin. |
| AMFI | 1.0.5 | The hook is symbol-based, see [limitations](#limitations). |
| Boot arguments | `amfi=0x80 amfi_get_out_of_my_way=0x1` | Both are required. Any other boot leaves AMFI untouched. |
| AMFIPass | **not compatible** | Do not inject both. See [troubleshooting](#troubleshooting). |
| Architecture | `x86_64` | The Makefile builds `x86_64` only. |

## The problem

AMFI ships with TCC entitlement hardening switched on:

```c
static int tccEntitlementHardening = 1;

void configurationSettingsInit(void) {
    if (!csr_check(CSR_ALLOW_UNSIGNED_KEXTS) || BootedDevice)
        tccEntitlementHardening = 0;             /* ← hackintosh lands here */
    if (PE_parse_boot_argn("amfi_enforce_tcc_hardening", &value, 4))
        tccEntitlementHardening = value;
    ...
}

bool ConfigurationSettings::enforceTCCEntitlementHardening() {
    return tccEntitlementHardening != 0;
}
```

Disabling SIP's kext-signing bit (`csr-active-config` with `CSR_ALLOW_UNSIGNED_KEXTS` set, plus
`amfi=0x80` / `amfi_get_out_of_my_way=0x1`) is required to boot a patched system, and it has a
side effect: AMFI clears this flag. AMFI is still loaded and still answers queries, but it reports
that it is *not* enforcing the TCC part of its configuration. `tccd` asks for the hardening verdict
and for the requesting process's TCC entitlements, gets an answer it does not expect for an
enforcing system, and silently declines to prompt instead of showing the "allow access to the
camera" dialog.

[AMFIPass][AMFIPass] solves the opposite problem (keep AMFI *enabled* while loading patched kexts).
It does not restore this flag when AMFI is out of the way.

## How it works

The plugin only does anything when **both** of these boot arguments are present, and every other
boot is left untouched:

```
amfi=0x80 amfi_get_out_of_my_way=0x1
```

Without them the kext logs why it stayed inactive and returns from its Lilu plugin initialiser
before it registers any kext-load callback, so AMFI is not resolved, patched or otherwise touched.

On AMFI kext load it resolves and hooks

```
__ZN21ConfigurationSettings30enforceTCCEntitlementHardeningEv
```

and returns `true` from the hook, i.e. AMFI reports TCC entitlement hardening exactly like it does
on a Mac where the kext-signing bit is set. Signature enforcement is **not** touched: binaries and
kexts that `amfi=0x80` lets through are still accepted. Nothing is re-signed and no SIP/TCC database
is modified.

Optionally (mode `2`) it does the same for
`__ZN21ConfigurationSettings33enforceICloudEntitlementHardeningEv`, which is cleared by the same SIP
check.

Verified symbols on the development machine (macOS 26.7.3, Darwin 25.6.0,
`xnu-12377.161.15.701.48`, `AppleMobileFileIntegrity` 1.0.5):

```
_ZN21ConfigurationSettings30enforceTCCEntitlementHardeningEv
__ZL23tccEntitlementHardening          (static int, read for logging)
```

## Install

OpenCore is the supported way to load it: it is the only path that links the plugin against a
Lilu that is itself injected, see [troubleshooting](#troubleshooting).

1. Copy `AMFIPresence.kext` to `EFI/OC/Kexts/`.
2. Add it under `Kernel → Add`, **directly after** `Lilu.kext`:
   `BundlePath = AMFIPresence.kext`, `ExecutablePath = Contents/MacOS/AMFIPresence`,
   `PlistPath = Contents/Info.plist`, `MinKernel = 19.0.0`.
3. Keep `Lilu.kext` at ≥ 1.6.0 and make sure it stays enabled and listed before the plugin.
4. Make sure `AMFIPass.kext` is **not** injected at the same time.
5. Reboot.

The bundle is laid out like every other Lilu plugin:

```
AMFIPresence.kext
└── Contents
    ├── Info.plist          Lilu plugin, OSBundleLibraries: as.vit9696.Lilu
    └── MacOS/AMFIPresence  x86_64 kext
```

Without OpenCore you can install into `/Library/Extensions` and rebuild the kext cache
(`sudo kmutil install --update-all`), which needs the same relaxed SIP state — but that only works
if Lilu is installed in a kext repository too, not injected from the ESP.

## Configuration

The kext's own arguments are only read after the `amfi=0x80 amfi_get_out_of_my_way=0x1` check has
passed.

| Boot argument | Effect |
| --- | --- |
| *(none)* | Restore TCC entitlement hardening (mode `1`) |
| `amfipresence=0x3` | TCC + iCloud entitlement hardening |
| `amfipresence=0x4` | Report-only: log AMFI's real verdict, change nothing |
| `-amfipresenceoff` | Do not load |
| `-amfipresencedbg` | Verbose Lilu logging |
| `-amfipresencebeta` | Load on unsupported macOS versions |

## Build

Needs Xcode (or the Command Line Tools) with a kernel-capable clang. Lilu and MacKernelSDK are the
only dependencies, and only as headers/library; no other kext sources are involved (the patch is
applied in `AMFIPresence/kern_amfipresence.cpp`):

```sh
make deps      # clones deps/Lilu and deps/MacKernelSDK (once)
make           # -> build/AMFIPresence.kext, ad-hoc signed
```

If several Xcodes are installed, select the right one:

```sh
DEVELOPER_DIR=/Applications/Xcode-26.6.0.app/Contents/Developer make
```

### Xcode project

`AMFIPresence.xcodeproj` builds the same bundle from the IDE:

```sh
make deps
open AMFIPresence.xcodeproj
```

It carries the same settings as the Makefile, with one difference: Xcode's kernel-extension target
generates the `kmod_info` record itself from `MODULE_NAME`, `MODULE_START` and `MODULE_STOP`, so
`AMFIPresence/kern_info.c` is only used by the Makefile build and is not in the target. The project
references `deps/Lilu` and `deps/MacKernelSDK`, so run `make deps` before opening it.

To build without the IDE (verified with Xcode 26.6, Release builds with no warnings):

```sh
xcodebuild -project AMFIPresence.xcodeproj -scheme AMFIPresence -configuration Release build
```

Add `-derivedDataPath <dir>` only together with `-scheme`, which is why `-scheme` is above.

The build compiles `AMFIPresence/kern_amfipresence.cpp`, Lilu's `plugin_start.cpp` and
`AMFIPresence/kern_info.c` (the `kmod_info` record that Xcode would otherwise generate), links with
`-mkernel -static -Wl,-kext` against MacKernelSDK's `libkmod.a`, and ad-hoc signs the bundle.
Undefined symbols (`lilu`, `LiluAPI`, `KernelPatcher`, `PE_parse_boot_argn`, …) are resolved at load
time by Lilu and the kernel, exactly like every other Lilu plugin.

`Info.plist` deliberately does **not** list `com.apple.kpi.private`. `PE_parse_boot_argn` resolves
from the kernel without it, and declaring that library makes macOS reject the bundle with
*"Linking com.apple.kpi.private requires an Apple kext"*.

## Testing

`TCCProbe` is a small local app that asks for every privacy permission the kext is meant to fix, one
row per permission, so you can see which prompts actually appear:

```sh
./TCCProbe/build.sh     # -> build/TCCProbe.app
open build/TCCProbe.app
```

`--auto` asks for everything on launch and writes each verdict to the unified log, so the result can
be read back instead of clicked through:

```sh
open build/TCCProbe.app --args --auto
log stream --predicate 'eventMessage CONTAINS "TCCProbe result"'
```

## Troubleshooting

<details>
<summary>Prompts still do not appear after installing</summary>

Check that `AMFIPass.kext` is not injected. AMFIPass also targets `AppleMobileFileIntegrity`, and
when it is loaded in the same boot it wins and the prompts stay gone. This is exactly what happened
on the development machine: the plugin was loaded at boot, the TCC hardening hook was in place, but
`AMFIPass.kext` was listed after it in `Kernel → Add` and the microphone prompt never came back.
Removing the AMFIPass entry from the OpenCore config fixed it.

If you need AMFIPass for patched kexts, remember that the two solve different problems: AMFIPass
keeps AMFI enabled, this plugin restores the TCC part of its configuration when AMFI is out of the
way. They are not meant to be combined.

</details>

<details>
<summary>Is the kext even loaded?</summary>

```sh
kmutil showloaded --list-only | grep -iE 'fakedamfi|Lilu'
ioreg -p IOService -n AMFIPresence -r
```

The plugin is a Lilu plugin, so its `IOService` sits at `!registered, !matched` — AppleALC and the
rest look the same. That line says nothing about whether the hook worked.

**Do not trust the log on 26.x.** `IOLog` output from OpenCore-injected kexts does not reach the
unified log there; AppleALC, AMFIPass and VirtualSMC are equally silent. The expected lines are:

```
amfipresence: AMFI bypass is active (amfi=0x80 get_out_of_my_way=0x1), restoring its TCC configuration
amfipresence: starting with mode 0x1
amfipresence: AMFI TCC entitlement hardening is now reported as present
```

and on any other boot only the negative form of the first one, for example
`needs amfi=0x80 and amfi_get_out_of_my_way=0x1 (got unset/0x0 and unset/0x0), leaving AMFI untouched`.
Use [TCCProbe](#testing) instead: a prompt that appears is the real confirmation.

</details>

<details>
<summary><code>kmutil load -p build/AMFIPresence.kext</code> fails</summary>

Loading a Lilu plugin from a path only works if Lilu itself is in a kext repository
(`/Library/Extensions`), because the auxiliary kernel collection has to bind `_lilu` against a
bundle. With Lilu injected from the ESP, `kmutil` reports

```
Could not use 'com.awesomenull.fakedamfi' because: Failed to bind '_lilu' as could not find a kext with 'as.vit9696.Lilu' bundle-id
```

and OpenCore injection is the only route. A path load also needs an Apple-owned bundle
(`root:wheel`, no `com.apple.kpi.private`), otherwise validation stops earlier with
`Invalid ownership` or the kpi error above.

</details>

<details>
<summary>Confirm the build is the one that is running</summary>

The kext UUID comes from the binary, so it identifies the exact build:

```sh
dwarfdump --uuid build/AMFIPresence.kext/Contents/MacOS/AMFIPresence
kmutil showloaded --list-only | grep fakedamfi     # same UUID in the last column set
```

</details>

## Limitations

* The hook is symbol-based and pinned to AMFI's C++ layout. If a macOS update renames or inlines
  `ConfigurationSettings::enforceTCCEntitlementHardening`, the plugin logs
  `failed to hook AMFI configuration settings` and does nothing; the mangled name then has to be
  refreshed from the new kext.
* The required bypass boots AMFI with its signature work disabled, so some TCC paths cannot be
  restored from a kext even when this hook works. If camera or microphone prompts still do not
  appear, the supported configuration is AMFIPass + no AMFI boot-args rather than `amfi=0x80`.
* Restoring the hardening makes AMFI behave like stock macOS for TCC. If a specific unentitled app is
  then refused where full bypass allowed it, use `amfipresence=0x4` to confirm the plugin is the
  cause before keeping it.
* Built and verified on one machine: macOS 26.7.3 on an Intel `i5-12400F`, Lilu 1.7.3, with the
  microphone prompt as the test case. Other AMFI versions and other macOS releases are untested.

## Credits

- [vit9696][vit9696] and the [acidanthera][acidanthera] team for [Lilu][Lilu] and
  [MacKernelSDK][MacKernelSDK]; the plugin skeleton, boot-arg helpers and patching API are theirs.
- [dhinakg][dhinakg] for [AMFIPass][AMFIPass], which documents the AMFI side of this problem.

[Lilu]: https://github.com/acidanthera/Lilu
[MacKernelSDK]: https://github.com/acidanthera/MacKernelSDK
[AMFIPass]: https://github.com/dhinakg/AMFIPass
[vit9696]: https://github.com/vit9696
[acidanthera]: https://github.com/acidanthera
[dhinakg]: https://github.com/dhinakg
