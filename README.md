<div align="center">

# ⚡ Brand New Morphe Builder

<p align="center">
  <b>Automated, high-performance CI/CD pipeline for building root Magisk/KernelSU modules and non-root APKs.</b><br>
  Powered by <a href="https://github.com/MorpheApp">Morphe</a>, <a href="https://github.com/crimera/piko">Piko</a>, <a href="https://github.com/SysAdminDoc">SysAdminDoc</a>, <a href="https://github.com/Kevz-ozz/Bettercord-Patches">Bettercord</a>, <a href="https://github.com/AP-Dro1d/ChapChap">ChapChap</a>, and many more.
</p>

[![Build Workflow](https://img.shields.io/github/actions/workflow/status/dj-tanjid/Brand-New-Morphe-Builder/ci.yml?label=Build%20Status&logo=githubactions&logoColor=white)](../../actions/workflows/ci.yml)
[![GitHub License](https://img.shields.io/github/license/dj-tanjid/Brand-New-Morphe-Builder?logo=github&label=License&color=blue)](https://github.com/dj-tanjid/Brand-New-Morphe-Builder/blob/main/LICENSE)
[![Latest Release](https://img.shields.io/github/v/release/dj-tanjid/Brand-New-Morphe-Builder?label=Latest%20Release&logo=android&color=success)](../../releases/latest)
[![GitHub Downloads](https://img.shields.io/github/downloads/dj-tanjid/Brand-New-Morphe-Builder/total?logo=github&label=Downloads&color=orange)](../../releases)

</div>

> [!CAUTION]
> **Security Notice:** Avoid downloading modified APKs or Magisk modules from untrusted third-party websites or Telegram channels. Always build your own or download directly from trusted open-source repositories.

---

## 🌟 Features & Advanced Engineering

* **Selective Differential CI & External Cron Support:** Automated `ci.yml` workflow (triggered manually or on a reliable schedule via `cron-job.org`) compares enabled apps against `build.md` using full `owner/repo/filename` disambiguation, compiles only apps with new patch releases, and defers changelog logging via `patches_cl_map.tsv` until compilation succeeds so failed builds automatically retry on the next run.
* **2 GiB GitHub Release Asset Guard:** Automatically detects and skips oversized compiled binaries (`>= 2 GiB`, such as universal split camera builds) with an Actions warning before release upload, ensuring one oversized APK never aborts the rest of the release or corrupts module OTA `*-update.json` metadata.
* **6-Tier Fallback Download Engine:** Automatically resolves APK/split-bundle assets through a resilient cascading pipeline: $\text{APKMirror} \longrightarrow \text{Uptodown} \longrightarrow \text{GitHub Releases} \longrightarrow \text{Direct DL} \longrightarrow \text{Archive.org} \longrightarrow \text{APKPure (apkeep)}$
* **APKPure Exact `versionCode` Fast-Path, Validation Gate & `apkeep` Fallback:** Supports direct `d.apkpure.com` downloads by exact `versionCode`, an Android 14 (`x-sv: 34`) mobile JSON API client, and `EFForg/apkeep` as a final fallback—with zero `config.toml` changes required. When a target `versionCode` is known and APKMirror fails, the builder fast-paths APKPure (~1.5s) ahead of Uptodown pagination, validates the downloaded `versionCode` via `aapt`/`aapt2`, automatically rejects legacy Android 9 Meta bundles containing `store-0.dex.spo` (critical for `HushFacebook`), verifies original developer signatures, and normalizes APKPure's `<package_name>.apk` base split to `stock/base.apk` for clean KernelSU/Magisk installation.
* **Dual-Engine Cloudflare Bypass & Smart Proxy Pool Failover:** Pairs **Byparr** (Camoufox on `:8191`) with **CloudflareBypassForScraping** (Brave + DrissionPage on `:8000`, `/html`-first with cookie caching) alongside rolling `curl_cffi` browser profiles (`chrome`, `safari`, `firefox`). Runs direct-first for full speed on clean runner IPs; when Cloudflare blocks a datacenter IP, it caches the host-level block, short-circuits redundant APKMirror search retries, verifies proxies via a two-stage parallel **TCP + HTTPS tunnel probe** from [`proxies.txt`](./proxies.txt) and the optional `PROXY_URLS` secret (with masked credentials), keeps working proxies sticky across multi-hop downloads, and evicts failed proxies for the rest of the run.
* **Native Bundle Processing:** Feeds `.apkm`, `.xapk`, and `.zip` split bundles directly into Morphe CLI `2.0.0+` with absolute path resolution, eliminating external `APKEditor.jar` dependencies for faster, safer merges.
* **Pristine Signature Preservation (`include-stock = "split"`):** Guarantees original developer signatures (Google, Meta, Discord, Snap) remain 100% untouched inside root modules for both split bundles and standalone APKs, preventing Google Play Services `PackageVerificationRslt` crashes, `INSTALL_FAILED_DUPLICATE_PERMISSION` errors, and KernelSU/Magisk version mismatches.
* **Smart Twitter/X & Multi-MicroG Patch Handling:** Automatically detects Twitter/X version (`< v12` vs. `>= v12`) on unified `crimera/piko` bundles to disable conflicting Legacy or `NewX:` patches, and safely selects a single microG/GmsCore patch when bundles expose multiple microG options (such as Google Maps).
* **Safe Quoted Module Metadata:** Properly quotes `PKG_VER` in module `config` files and formats `module.prop` fields so apps with spaces in their version names (e.g., Discord `359.20 - Stable`) mount reliably across reboots.
* **Strict `.mpp` Asset Filtering:** Filters GitHub and GitLab release assets strictly to `.mpp` patch bundles, preventing auxiliary checksum or changelog files from breaking toolchain downloads.
* **Duplicate Split Native Library Stripping, 16 KiB Alignment & Multi-Format Re-Signing (Root Modules):** For split-bundle root modules (`include-stock = "split"`), `strip_split_duplicate_libs` inspects stock split APKs and strips exact duplicate `lib/` `.so` libraries (and non-target ABIs) from the mounted `base.apk`, re-aligns (`zipalign -P 16 -f 4` with 4 KiB fallback), and re-signs via a 3-tier `apksigner` chain (BouncyCastle `BKS` via Morphe CLI classpath &rarr; standard `JKS`/`PKCS12` &rarr; auto-generated cached `PKCS12`). This eliminates dual native library loading crashes (such as React Native `TurboModuleRegistry` `SIGABRT` on Discord) and cuts module bloat by 100+ MB while keeping original developer signatures inside `stock/*.apk`, non-root APKs, standalone single-APK modules, and unique base `.so` files 100% untouched.
* **Dual-Host Toolchain Fetching (`github:` & `gitlab:`):** Dynamically pulls patch bundles and CLI binaries across GitHub Releases and GitLab APIs using uniform URI prefixes.
* **Multi-Bundle Compilation:** Merges multiple independent patch sets into a single, cohesive patching run.
* **Version Code & Suffix Targeting:** Allows specifying an exact `version-code` or target release suffix in `config.toml`, forcefully pinning specific builds and bypassing ambiguous version numbering.
* **AAPT2 Badging, Package Fallbacks & Auto-Force:** Extracts true `versionName` attributes directly from downloaded binaries (supporting `base.apk` and APKPure `${pkg_name}.apk` XAPK layouts with SIGPIPE-safe handling), gracefully falls back across sources when package resolution returns `UNKNOWN`, and automatically forces compilation through patch version mismatches.
* **Multi-Architecture Matrix Compilation (`arch = "both"`):** Packages architecture-tailored APKs and universal root modules (`arm64-v8a`, `armeabi-v7a`, `x86_64`).

---

## 📱 Supported Applications

| Application | Patch Provider | Variants Built |
| :--- | :--- | :--- |
| **YouTube** | Morphe / Anddea | Non-Root APK + Root Module |
| **YouTube Music** | Morphe / Anddea | Non-Root APK + Root Module |
| **Google Photos** | KazeXor / Akash / De-Vanced / Rushi | Non-Root APK + Root Module |
| **Reddit** | Morphe | Non-Root APK + Root Module |
| **Discord** | Bettercord / Venus | Non-Root APK + Root Module |
| **Snapchat** | ChapChap | Non-Root APK + Root Module |
| **Twitter / X** | Piko / Piko-NewX | Non-Root APK |
| **Instagram** | SysAdminDoc / Piko | Non-Root APK + Root Module |
| **Facebook & Messenger** | SysAdminDoc / De-Vanced / Froggo / Andrew / Rushi | Non-Root APK + Root Module |
| **Threads** | SysAdminDoc / Chiggi | Non-Root APK + Root Module |
| **Google Maps & Waze** | BearInMindCat | Non-Root APK + Root Module |
| **Pixel Camera (Pro & Basic)** | Akshayykadam | Non-Root APK |
| **Gboard** | Jason | Non-Root APK + Root Module |
| **Claude by Anthropic** | SatanMerde | Non-Root APK |
| **DeepL** | SatanMerde | Non-Root APK |
| **VPNs (1.1.1.1, Proton, Windscribe, Turbo VPN)** | toidicakhia / Rushi / HXReborn / SatanMerde | Non-Root APK |
| **Utilities (TeraBox, Speedtest, Send Files To TV, APKMirror Installer, Bluetooth Keyboard & Mouse)** | HXReborn / WaggBR / SatanMerde / Rushi | Non-Root APK |
| **PokeRaid** | Dan1elTheMan1el | Non-Root APK |

---

## 🚀 Installation Guide

### Non-Root Users
1. Download and install [ReVanced GmsCore](https://github.com/ReVanced/GmsCore/releases/latest) or [Morphe MicroG-RE](https://github.com/MorpheApp/MicroG-RE/releases/latest).
2. Download your preferred patched APK from the [Releases Page](../../releases/latest).
3. *(Optional)* Import custom clean presets via the in-app settings menu.

### Root Users (Magisk / KernelSU / APatch)
1. Flash the generated `.zip` module from the [Releases Page](../../releases/latest) in your root manager.
2. The module automatically handles base installation, library extraction, and mounting without requiring a reboot. Native detection is included for `rvmm-zygisk-mount` to prevent mount conflicts.
3. *(Optional)* Use [zygisk-detach](https://github.com/j-hc/zygisk-detach) or [HMA-OSS](https://github.com/frknkrc44/HMA-OSS/releases) to detach patched modules from Google Play Store auto-updates.

---

## 🛠️ Build Your Own

1. Fork this repository.
2. If accessing private patch repositories, add a Personal Access Token as **`UPDATE_REPO_PAT`** in **Settings** &rarr; **Secrets and variables** &rarr; **Actions**. *(Both Cloudflare solver containers—Byparr and CloudflareBypassForScraping—and the `apkeep` binary are provisioned automatically during workflow runs.)*
3. *(Optional)* Add fallback proxies in [`proxies.txt`](./proxies.txt) (one per line: `http://`, `https://`, `socks4://`, or `socks5://`) or add private/authenticated proxies (`http://user:pass@host:port`) to the **`PROXY_URLS`** Actions secret (automatically prioritized ahead of `proxies.txt` and masked in logs).
4. Adjust build selections in [`config.toml`](./config.toml). See [`CONFIG.md`](./CONFIG.md) for full syntax details.
5. Trigger a build from the **Actions** tab:
   * **Build Modules (`build.yml`):** Full build of all `enabled = true` apps in `config.toml`.
   * **CI (`ci.yml`):** Selective build that checks for patch updates and builds only updated apps (can also be automated via `cron-job.org`).
6. Download your compiled binaries directly from your GitHub Releases page.

---

## 🤝 Credits

* [j-hc](https://github.com/j-hc) : Original creator of the ReVanced Magisk module builder.
* [Morphe Team](https://github.com/MorpheApp) : Morphe patcher framework, CLI, and base integrations.
* [ReVanced Team](https://github.com/ReVanced) : Original bytecode manipulation engine and patch foundations.
* [ThePhaseless (Byparr)](https://github.com/ThePhaseless/Byparr) : Primary Camoufox-powered FlareSolverr-compatible Cloudflare/anti-bot solver used in the CI pipeline.
* [Sarper Avcı (CloudflareBypassForScraping)](https://github.com/sarperavci/CloudflareBypassForScraping) : Secondary Brave + DrissionPage Cloudflare bypass server (`/html` & `/cookies` with cookie caching) running alongside Byparr.
* [daijro (Camoufox / Camoucat)](https://github.com/daijro/camoufox) : Open-source anti-detect Firefox browser engine powering Byparr.
* [g1879 (DrissionPage)](https://github.com/g1879/DrissionPage) : WebDriver-free browser automation engine powering CloudflareBypassForScraping.
* [Electronic Frontier Foundation (apkeep)](https://github.com/EFForg/apkeep) : Standalone CLI APK/XAPK downloader powering the automatic APKPure fallback tier.
* [lexiforest (curl_cffi)](https://github.com/lexiforest/curl_cffi) : Browser TLS/JA3 and HTTP/2 impersonation library powering the Python download engine.
* [Furkan Karcıoğlu (HMA-OSS)](https://github.com/frknkrc44/HMA-OSS) : Zygisk module for hiding app lists and detaching root modules from Play Store updates.
* [Matthew Parker (SysAdminDoc)](https://github.com/SysAdminDoc) : HushFacebook, HushMessenger, HushThreads, and HushGram patches.
* [Kevz-ozz](https://github.com/Kevz-ozz) : Bettercord patches for Discord.
* [VenusIsJaded](https://github.com/VenusIsJaded) : Venus patches for Discord.
* [AP-Dro1d](https://github.com/AP-Dro1d) : ChapChap patches for Snapchat.
* [k4z3x0r (KazeXor)](https://github.com/k4z3x0r) : KazeXor patches for Google Photos.
* [toidicakhia](https://github.com/toidicakhia) : Morphe patches for 1.1.1.1.
* [WaggBR](https://github.com/WaggBR) : Wagg13Patch_Morphe patches for Speedtest by Ookla.
* [crimera](https://github.com/crimera) : Piko and Piko-NewX patches for Twitter/X and Instagram.
* [Sarthak Sinha (RookieEnough)](https://github.com/RookieEnough) : De-Vanced patches.
* [SatanMerde](https://github.com/SatanMerde) : D-moniakPatches for Claude, DeepL, Speedtest, and Turbo VPN.
* [HXReborn](https://github.com/hxreborn) : Morphe patches for Proton VPN and TeraBox.
* [Rahaatul](https://github.com/rahaaatul) : Morphe patches for Proton VPN.
* [Rushi Ranpise](https://github.com/rushiranpise) : Morphe patches for utility tools, Messenger, and VPNs.
* [Aaron Veil (anddea)](https://github.com/anddea) : ReVanced Extended patches.
* [Akshay Kadam (Akshayykadam)](https://github.com/Akshayykadam) : Pixel Camera optimization patches.
* [Jason Wu](https://github.com/jasonwu1994) : Gboard optimization patches.
* [Akash Sriram](https://github.com/Akash-Sriram) : Google Photos spoofing patches.
* [bearinmindcat](https://github.com/bearinmindcat) : Google Maps & Waze patches.
* [Sapito Sucio](https://github.com/SapitoSucio) : Froggo patches for Facebook.
* [Andrew Liang](https://github.com/andrewliang25) : Facebook layout patches.
* [durgesh0505](https://github.com/durgesh0505) : Chiggi patches for Threads.
* [Daniel Friedman](https://github.com/Dan1elTheMan1el) & [Nai64](https://github.com/Nai64) : PokeRaid patch bundles.
* [Peter Noël Muller](https://github.com/peternmuller) & [Nguyễn Văn Bằng](https://github.com/nvbangg) : Foundational module scripting and inspiration.

---

<div align="center">

⭐ **Star this repository if you find it helpful!**  
Maintained with ❤️ by [TanJid Creations](https://github.com/dj-tanjid)

</div>

---

## 📄 License
[![GNU GPLv3 Image](https://www.gnu.org/graphics/gplv3-127x51.png)](http://www.gnu.org/licenses/gpl-3.0.en.html)

```text
Copyright (C) 2024-2026 Tanjidul Hossain (TanJid Creations)

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see https://www.gnu.org/licenses/
```
