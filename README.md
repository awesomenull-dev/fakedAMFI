# AMFIPresence

[The problem](#the-problem) · [Install](#install) · [Configuration](#configuration) · [Build](#build) · [Testing](#testing) · [Troubleshooting](#troubleshooting)

> [!WARNING]
> DO NOT USE AMFIPASS AND AMFIPresence AT THE SAME TIME!
> This result in AMFIPresence not working!

A Lilu plugin that makes `AppleMobileFileIntegrity` report its TCC entitlement hardening as
present, so privacy prompts (camera, microphone, screen recording, …) come back on a hackintosh
that had to give up the kext-signing bit.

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

AMFIPass solves the opposite problem (keep AMFI *enabled* while loading patched kexts).
It does not restore this flag when AMFI is out of the way.

## Install

Only OpenCore is supported! Clover is untested.

1. Copy `AMFIPresence.kext` to `EFI/OC/Kexts/`.
2. Add it under `Kernel → Add`, **directly after** `Lilu.kext`
3. Keep `Lilu.kext` at ≥ 1.6.0 and make sure it stays enabled and listed before the plugin.
4. Reboot.

## Configuration

fakedamfi boot args should be after amfi_get_out_of_my_way=0x1 and amfi=0x80!

| Boot argument | Effect |
| --- | --- |
| *(none)* | Restore TCC entitlement hardening (mode `1`) |
| `amfipresence=0x3` | TCC + iCloud entitlement hardening |
| `amfipresence=0x4` | Report-only: log AMFI's real verdict, change nothing |
| `-amfipresenceoff` | Do not load |
| `-amfipresencedbg` | Verbose Lilu logging |
| `-amfipresencebeta` | Load on unsupported macOS versions |

## Build

```sh
make deps      # clones deps/Lilu and deps/MacKernelSDK (once)
xcodebuild or make build 
```

## Testing

`TCCProbe` is a small local app that asks for every privacy permission the kext is meant to fix, one
row per permission, so you can see which prompts actually appear:

```sh
./TCCProbe/build.sh     # -> build/TCCProbe.app
open build/TCCProbe.app
```

`--auto` asks for everything on launch and writes each verdict to the unified log.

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

[Lilu]: https://github.com/acidanthera/Lilu
[MacKernelSDK]: https://github.com/acidanthera/MacKernelSDK
[vit9696]: https://github.com/vit9696
[acidanthera]: https://github.com/acidanthera
