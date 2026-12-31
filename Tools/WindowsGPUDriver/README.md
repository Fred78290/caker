# Windows GPU driver (viogpudo)

The Windows installation media (ARM64 and x64) carries this build of virtio-win's `viogpudo` instead of the one on the virtio-win ISO.
Intel guests show the same corruption as Apple silicon ones and report the same PCI subsystem id (`SUBSYS_00501AF4`), so the x64 build is
the same source with the same INF (see WINDOWS_INTEL_PLAN.md, Phase 4b).

## Why

After a resolution change Virtualization.framework shows a corrupted picture with the stock driver (black with garbled
fragments above a width of 1024, horizontal streaks below it), although the guest renders the new mode correctly. The
driver destroys its framebuffer resource and creates the next one with the same resource id, and the host does not handle
that. This build gives every framebuffer a new id, and disables the scanout before it destroys the old framebuffer (the
host refuses to destroy the resource a scanout is showing, which would leave it allocated; that part is WKosikowski's
suggestion on #1687, commit `1932c77` of their fork, and needs no option). Only that changes:

- Source: <https://github.com/Fred78290/kvm-guest-drivers-windows/tree/viogpu-32mib-frame-segment> (eight commits: seven up to
  `deef7495`, then upstream master merged (`30283f9b`, no change under `viogpu`) and `41a99f8e`, on top of `virtio-win/kvm-guest-drivers-windows` `d92b9c0`; the first two and the scanout one are proposed upstream
  as #1687 and live on `viogpu-fresh-framebuffer-resource-id`, up to `562f1be6`). After review the fresh ids are an option: the INF sets
  `UseFreshResourceId=1` for the PCI subsystem id Virtualization.framework gives its virtio GPU (`SUBSYS_00501AF4`), so this
  build only changes behavior there; the original code runs everywhere else.
- The third commit (`d28b2c9`) makes the smallest frame segment an option too, `MinFrameSegmentSizeMiB` (16 to 256, 16 when unset, so nothing
  changes by default) and the same INF section sets it to 64 (it was 32 until the seventh commit). The segment is allocated once, when the adapter starts, and a
  display mode whose surface (width x height x 4 bytes) doesn't fit it is refused (`DISP_CHANGE_BADMODE`): 16 MiB is 4.19 million
  pixels (3440x1440 doesn't fit), 32 MiB is 8.39 million (3840x2160 does), 64 MiB is 16.8 million (5120x3200 does). caker keeps a Windows guest's display inside it
  (`WindowsDisplayLimit`), using `WindowsGPUDriverBinaries.frameSegmentMiB`, recorded in the VM's config at install.
- The fourth commit (`efeadeb3`; `e2c7d208` on the #1687 branch) disables scanout 0 before the framebuffer is detached and destroyed, on every path. The fifth (`f461ccc4`; `bd2a115b`) sends that command with a fence and waits for the device to complete it (`CtrlQueue::DisableScanout`, up to one second, only below DISPATCH_LEVEL), as a reviewer of #1687 asked. The sixth (`8f907288`; `5cdca231`) makes `DisableScanout` return a status (success only for `RESP_OK_NODATA`): after a timeout or an error `DestroyFrameBufferObj` leaves the resource alone (it abandons the framebuffer and its id) instead of detaching and unref'ing it. Measured with a test build that logged each call to the registry: 36 calls on a Windows 11 ARM64 guest, all `RESP_OK_NODATA`, the slowest 5 ms. The seventh (`deef7495`, only on this branch: the option isn't in #1687) raises the frame segment the INF sets for Apple from 32 to 64 MiB.
- The eighth commit (`41a99f8e`; `562f1be6` on the #1687 branch) frees the framebuffer object when the disable is not confirmed: the sixth had abandoned it, which leaked one pool allocation each time (at teardown, this bugchecked Driver Verifier with `0xC4` in the HCK-CI run of #1687). Only the host resource and its id are left alone now. Checked on a Windows 11 ARM64 guest with Driver Verifier: in test builds whose disable always reports a timeout, the driver gained one non-paged allocation per mode change without this commit and none with it; the shipped ARM64 build resized cleanly from 800x600 to 3840x2160.
- Upstream [#1717](https://github.com/virtio-win/kvm-guest-drivers-windows/pull/1717) (create the new framebuffer and move the scanout to it before releasing the old one) also gives a clean picture on Virtualization.framework, without fresh ids (tested alone, ARM64), so the cause is the refused release, not the reused id. It does not raise the frame segment.
- Known problem, not caused by these commits: disabling the adapter in the guest bugchecks (`0xA`) on Virtualization.framework, with unpatched upstream (`bd196cda`) too, while `~VioGpuAdapter()` queues the framebuffer's release.
- Remove this directory, `WindowsGPUDriverBinaries.swift` and the `WindowsGPUDriver` use in `WindowsInstallationMedia` once a
  virtio-win release carries the fix.

## Signing

Windows loads signed kernel drivers only (ARM64 always; x64 unless test-signing is on and the driver is signed), so each build is **test-signed**
with its own self-signed certificate (`caker-test-signing.cer` in `arm64/` and in `amd64/`, the public half only; the media of a guest carries the
certificate of its architecture). The installed system therefore trusts that certificate (Root and
TrustedPublisher) and runs with test-signing on (`bcdedit /set testsigning on`), which shows a "Test Mode" watermark on the
desktop and lets the guest load any test-signed driver. `SetupComplete.cmd` does both (`WindowsInstallResources`).

## Rebuilding

On a Windows 11 machine of the target architecture (a caker VM works) with Visual Studio 2022 Build Tools (MSVC for the architecture + its
Spectre-mitigated libraries), the Windows SDK 10.0.26100 and the WDK 10.0.26100. The WDK's MSBuild toolset
(`WindowsKernelModeDriver10.0`) comes from the Build Tools component `Component.Microsoft.Windows.DriverKit.BuildTools` (since 17.11 the WDK's
VSIX is a Visual Studio component; the WDK installer itself doesn't install it into Build Tools). The x64 build was made like this on an Intel
caker VM, everything over SSH:

```
winget install -e --id Git.Git
winget install -e --id Microsoft.VisualStudio.2022.BuildTools --override "--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Workload.VCTools --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.Runtimes.x86.x64.Spectre"
winget install -e --id Microsoft.WindowsSDK.10.0.26100
winget install -e --id Microsoft.WindowsWDK.10.0.26100
"C:\Program Files (x86)\Microsoft Visual Studio\Installer\setup.exe" modify --installPath "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools" --add Component.Microsoft.Windows.DriverKit.BuildTools --quiet --norestart
```

(for ARM64 add the ARM64 tools and Spectre libraries and build with `/p:Platform=ARM64`). Then, in a checkout of the source above:

```
msbuild VirtIO\VirtioLib.vcxproj  /p:Configuration="Win11 Release" /p:Platform=x64
msbuild viogpu\viogpudo\viogpudo.vcxproj /p:Configuration="Win11 Release" /p:Platform=x64
```

(the packaging errors about `viogpuap`/`viogpusc`/`viogpures` don't matter: only `viogpudo\objfre_win11_amd64\amd64\viogpudo\`, or
`objfre_win11_arm64\arm64\viogpudo\`, is used). Then create a new code-signing certificate for that architecture
(`New-SelfSignedCertificate -Type CodeSigningCert`), sign `viogpudo.sys` and `viogpudo.cat` with `signtool sign /fd SHA256 /sha1 <thumbprint>`, export the
`.cer`, put `viogpudo.sys`, `.inf`, `.cat` and the `.cer` in `arm64/` or `amd64/`, and run `./embed.sh`. Throw the private key away
(`[System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert).Key.Delete()` with the full type name, which Windows PowerShell
doesn't resolve from the short one, then remove the certificate from the store; the key file lives in `C:\ProgramData\Microsoft\Crypto\Keys`, check it is empty).

## Files

`arm64/` (built on a caker ARM64 VM, `100.6.101.58000`):

| File | SHA-256 |
|---|---|
| `viogpudo.sys` | `46475e3c02c021b42cf62ea83c15bf10982c27dc271227105d39517a0a5834eb` |
| `viogpudo.inf` | `641f4878be9c06f84fd95db5a3fc698d1fe9b9969d1b93dc9367e445bf18d005` |
| `viogpudo.cat` | `c36eb5a601b4e797ec2fecd4e8e51cd5e04627d32e20d6dea7dd7f7b98f2d186` |
| `caker-test-signing.cer` | `1e91326b08b8d3710c9ebcfd2dfcb8ecf2dae165757740225b47e6d545fb3756` |

`amd64/` (the same source, cross-built from that ARM64 VM with the Build Tools' x64 tools, `arm64_amd64` and `/p:Platform=x64`, which also needs the x64
Spectre libraries, `Microsoft.VisualStudio.Component.VC.Runtimes.x86.x64.Spectre`). Checked on a Windows 11 x64 guest on an Intel Mac, fresh install: this
`viogpudo.sys` loaded and resized cleanly from 800x600 to 3840x2160; under Driver Verifier its pool allocations stayed at 523 non-paged and 1 paged across 20
mode changes, with no bugcheck at shutdown. An unconfirmed scanout disable (the eighth commit's path) was not forced there.

| File | SHA-256 |
|---|---|
| `viogpudo.sys` | `e4b52a4a8a7199ee8233efb774e62f65e1256dfeb8ca85d03f2f6601d81a8619` |
| `viogpudo.inf` | `8c96841d55c62ac6f66cca3b2d0fc1d2d0f9eaf902e8010e2931081c40335da5` |
| `viogpudo.cat` | `0172b566786090974e1565a5a2052f6f4e1e39129337f9c4e41c05ffbe9d5949` |
| `caker-test-signing.cer` | `4f92caeab32a86ba8f9485331f2e47a972687568c788f9075c38ae3394168b2b` |

The driver is BSD 3-clause, like virtio-win.
