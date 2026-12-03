# Configuration Guide

Adding an app is as simple as defining a table entry with download sources and patch settings:

```toml
[YouTube-Morphe]
apkmirror-dlurl = "https://www.apkmirror.com/apk/google-inc/youtube"
# uptodown-dlurl = "https://youtube.en.uptodown.com/android"
# github-dlurl = "https://github.com/owner/repo/releases/tag/com.google.android.youtube"
```

> [!WARNING]
> When a patch name contains a single quote, double it inside the string (e.g., `'Hide ''Get Music Premium'''`).

---

## Enhanced Features & Key Differences from Upstream

* **Multi-Host Source Schemes (`github:` & `gitlab:`)**: `patches-source` and `cli-source` accept explicit host prefixes (`github:owner/repo` or `gitlab:group/repo`).
* **Multiple Patch Sources**: Multiple patch bundles can be supplied as a TOML array or comma-separated string. The builder downloads all bundles and passes them concurrently to the CLI patcher.
* **Strict `.mpp` Asset Filtering**: Automatically filters GitHub and GitLab patch releases to `.mpp` bundles so checksums and auxiliary release files are ignored.
* **New Download Sources**: Native support for **GitHub Releases** (`github-dlurl`) and **Archive.org** (`archive-dlurl`) alongside APKMirror and Uptodown.
* **Prioritized Download Fallback**: If a download source fails or is blocked, the builder automatically falls back in order: **APKMirror → Uptodown → GitHub → Direct → Archive**.
* **Explicit Package & Version Code Overrides**: Define `pkg-name` and `version-code` directly in `config.toml` to bypass ambiguous scraping results and pin exact builds.
* **Twitter/X Legacy vs. NewX Auto-Filtering**: When patching `com.twitter.android` with unified `crimera/piko` bundles, the builder automatically disables legacy pre-v12 patches on Twitter v12+ (and disables `NewX:` patches on pre-v12 builds).
* **Selective Differential CI (`--config-update`)**: Used by `ci.yml` (manual or `cron-job.org` triggers) to check `enabled = true` apps against `build.md` and compile only apps with updated patch sources. Failed builds are not logged to `build.md`, so they automatically retry on the next run.
* **Updated Default Tooling**: Defaults to `github:MorpheApp/morphe-patches`, `github:MorpheApp/morphe-desktop`, and `rv-brand = "Morphe"`.

---

## Global Options

Global options apply to all app targets unless overridden inside an individual app table.

```toml
enable-module-update = true          # Set to false to disable Magisk/KernelSU OTA updateJson
parallel-jobs = 1                    # Enforces sequential execution for live GitHub Actions streaming
compression-level = 9                # Module zip compression level (0–9)
remove-rv-integrations-checks = false # Automatically patch shared integration checks
# patcher-args = "--continue-on-error" # Optional: merged with per-app patcher-args

# Default tool sources (Supports 'github:' and 'gitlab:' prefixes)
patches-source = "github:MorpheApp/morphe-patches"
cli-source = "github:MorpheApp/morphe-desktop"
rv-brand = "Morphe"                  # Default brand name for patches

patches-version = "latest"           # 'latest', 'dev', or a specific release tag
cli-version = "latest"               # 'latest', 'dev', or a specific release tag
```

---

## App Options Reference

| Key | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `enabled` | `boolean` | `true` | Set to `false` to skip compiling this application (also skipped by selective `ci.yml`). |
| `app-name` | `string` | Table Name | Display name used in Magisk/KernelSU module properties and release logs. |
| `pkg-name` | `string` | *(Auto-detected)* | Explicit Android package name (e.g., `com.facebook.katana`). |
| `rv-brand` | `string` | `"Morphe"` | Rebrands patched output APK and module names. |
| `module-prop-name` | `string` | `<table-name>-jhc` | Custom module `id` written to `module.prop` (architecture suffix is appended automatically). |
| `build-mode` | `string` | `"apk"` | Target format: `'apk'`, `'module'`, or `'both'`. |
| `arch` | `string` | `"all"` | Target architecture: `'arm64-v8a'`, `'arm-v7a'`, `'x86'`, `'x86_64'`, `'all'`, or `'both'`. |
| `version` | `string` | `"auto"` | Target version: `'auto'`, `'experimental'`, `'latest'`, `'beta'`, or a fixed version string. |
| `version-code` | `string` | `""` | Exact Android version code to match when downloading (e.g., `"347415284"`). |
| `dpi` | `string` | `""` | Filter screen density variant (e.g., `'nodpi'`, `'120-640dpi'`). |
| `patches-source` | `string` / `array` | Global Default | One or more patch bundles (`github:owner/repo` or `gitlab:group/repo`). |
| `patches-version` | `string` / `array` | Global Default | Version tag(s), `'dev'`, or `'latest'` matching the patch sources. |
| `cli-source` | `string` | Global Default | CLI executable repository. |
| `cli-version` | `string` | Global Default | CLI version tag, `'latest'`, or `'dev'`. |
| `included-patches` | `string` | `""` | Quoted list of non-default patches to include. |
| `excluded-patches` | `string` | `""` | Quoted list of default patches to exclude. |
| `exclusive-patches` | `boolean` | `false` | When `true`, only patches in `included-patches` will be applied. |
| `include-stock` | `string` | `"merged"` | Include stock APK in root module: `'split'` (recommended for bundles), `'merged'`, or `'disable'`. |
| `patcher-args` | `string` | `""` | Extra CLI arguments merged with global `patcher-args` and passed to the patch command. |
| `apkmirror-dlurl` | `string` | `""` | APKMirror application category or release page URL. |
| `uptodown-dlurl` | `string` | `""` | Uptodown application base page URL. |
| `github-dlurl` | `string` | `""` | GitHub Release tag URL holding raw APK/APKM assets. |
| `archive-dlurl` | `string` | `""` | Archive.org APK repository directory URL. |
| `direct-dlurl` | `string` | `""` | Direct link pointing to a standalone `.apk` or `.apkm` file. |

---

## Configuration Examples

### 1. Multi-Source Patching (Combining GitHub & GitLab Patches)
Apply multiple patch sources simultaneously using a TOML array:

```toml
[Twitter-Piko]
enabled = true
app-name = "Twitter"
patches-source = ["github:crimera/piko", "gitlab:inotia00/x-shim"]
patches-version = ["dev", "latest"]
cli-source = "github:MorpheApp/morphe-desktop"
rv-brand = "Piko"
build-mode = "apk"
include-stock = "split"
version = "auto"
included-patches = """\
    'NewX: Restore Twitter branding' \
    'NewX: Browse tweet object' \
    """
github-dlurl = "https://github.com/dj-tanjid/AppRepo/releases/tag/com.twitter.android"
apkmirror-dlurl = "https://www.apkmirror.com/apk/x-corp/twitter"
uptodown-dlurl = "https://twitter.en.uptodown.com/android"
```

### 2. Injecting Custom or Private Update Checkers
You can pull custom `.mpp` files from private repositories by supplying them alongside the main patches. Ensure the `UPDATE_REPO_PAT` secret is configured in your repository Action settings for private access.

```toml
[YouTube-Morphe]
enabled = true
app-name = "YouTube"
# Combine the main patch source with your custom update-checker source
patches-source = ["github:MorpheApp/morphe-patches", "github:dj-tanjid/tanjid-morphe-update-check"]
patches-version = ["latest", "latest"]
cli-source = "github:MorpheApp/morphe-desktop"
rv-brand = "Morphe"
build-mode = "both"
arch = "arm64-v8a"
version = "auto"
# Explicitly include your custom patch name
included-patches = """\
    'TanJid Update Check' \
    """
apkmirror-dlurl = "https://www.apkmirror.com/apk/google-inc/youtube"
```

### 3. Multi-Architecture Building (`arch = "both"`)
Compile separate `arm64-v8a` and `arm-v7a` root modules and APKs automatically in a single run:

```toml
[YouTube-Morphe]
enabled = true
app-name = "YouTube"
patches-source = "github:MorpheApp/morphe-patches"
cli-source = "github:MorpheApp/morphe-desktop"
rv-brand = "Morphe"
build-mode = "both"
arch = "both"
version = "21.34.243-SECONDARY"
excluded-patches = """\
    'Custom branding name for YouTube' \
    'Custom branding icon for YouTube' \
    'Custom branding' \
    """
apkmirror-dlurl = "https://www.apkmirror.com/apk/google-inc/youtube"
uptodown-dlurl = "https://youtube.en.uptodown.com/android"
github-dlurl = "https://github.com/dj-tanjid/AppRepo/releases/tag/com.google.android.youtube"
```

### 4. Pinning Package Name & Version Code (`pkg-name` + `version-code`)
Bypasses web scraping for package identification and locks onto an exact APK variant even when multiple builds share the same version string:

```toml
[Facebook-Messenger-SysAdminDoc]
enabled = true
app-name = "Facebook Messenger"
pkg-name = "com.facebook.orca"
patches-source = "github:SysAdminDoc/HushMessenger"
patches-version = "dev"
cli-source = "github:MorpheApp/morphe-desktop"
rv-brand = "SysAdminDoc"
arch = "arm64-v8a"
include-stock = "split"
version = "auto"
version-code = "347415284"
build-mode = "both"
included-patches = """\
    'Material You theme' \
    """
github-dlurl = "https://github.com/dj-tanjid/AppRepo/releases/tag/com.facebook.orca"
apkmirror-dlurl = "https://www.apkmirror.com/apk/facebook-technologies-llc/messenger"
uptodown-dlurl = "https://facebook-messenger.en.uptodown.com/android"
```
