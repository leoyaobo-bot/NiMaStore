# Build a tool you can install in Happy Horse

After packaging, the tool reports its target. Native windows and menu switches target `macos`. Offline pages target `web` and work in Happy Horse clients with an offline web runtime. Review derives the catalog target from the signed package automatically.


Use an Apple silicon Mac running macOS 15 or later and **Happy Horse build 20** (a locally supplied test build). Public build 19 cannot install PHK files. This profile runs a self-contained HTML/CSS/JavaScript page inside a Happy Horse window.

For an existing native Mac tool such as a PDF converter, use the [build 22 native window guide and skill packager](../skill/niuma-app/references/native-window.md) for local installation.

## Build your own

Use Git, Python 3 and OpenSSL 3. With Homebrew you can install the latter with `brew install openssl@3`; set PHK_OPENSSL for a custom executable location. From an empty working directory:

```sh
git clone https://github.com/leoyaobo-bot/NiuMaStore.git
python3 NiuMaStore/sdk/phk.py init MyTool
```

Ask your AI: “Build my tool in MyTool/index.html. Include all CSS and JavaScript inline, process only user input and keep the generated ID. Fill in both languages and my author name in manifest.json. Package it with my local signing identity and give me the file path and two tests I can perform inside Happy Horse.”

For a first install, use the starter page generated in `MyTool/index.html`. Edit MyTool/manifest.json: bilingual name (24 characters each) and summary (120 each), authorName (32), a positive build number and the generated stable ID. Then run:

```sh
python3 NiuMaStore/sdk/phk.py pack MyTool MyTool-1.phk
```

Place an optional `icon.png` **beside the manifest.json passed to the packager**. Use a static square PNG (256×256 recommended, up to 512×512 and 128 KiB). The packager includes it in the signed package. Use Happy Horse build 23 or later for packages with icons. The menu panel and Installed list use this image offline, with a default when absent. Replace or remove it and increment the build for updates.

The packer prints the file path and author fingerprint. It creates a private signing key at ~/.happyhorse/author.pem, readable only by the current user. Back it up privately along with the project. Override it with --key for a separate author identity. Share only the signed package and public author information.

Install the file in App Management, open it from the menu and run your acceptance cases in the actual window. Close the window to update, disable, or uninstall it. For an update, retain the ID and key, increment build, rebuild and reimport.

## Submit to NiuMaStore

For local use, keep the source and signed package on your computer. When you choose to list the app, open a pull request from your fork using your own GitHub account. Use one stable lowercase UUID per app and submit under `submissions/<app-UUID>/`.

| Submission file | Contents |
| --- | --- |
| `README.md` | App UUID, build number, public signing-key fingerprint, source location, build instructions, and two test steps with expected results. |
| `<app-UUID>-<build>.phk` | The signed package you tested in Happy Horse. |
| `CHANGELOG.md` | Build number and release notes. “Initial release” is sufficient for the first build. |
| `source/` (optional) | If you develop in a separate repository, put a link to the exact commit used for this build in the README, such as `https://github.com/OWNER/REPO/commit/<full-SHA>`. You can then omit this directory. If reviewers cannot access a pinned commit, include this version’s source here. |

Check that reviewers can open the source for each build. For updates, use the original submitting account, UUID and signing key, increment `build`, and check the commit link again. Keep the private key on your device. To request delisting, use the same account and reference the original submission.

After checking ownership, verifying the signature, reviewing the source and testing the app, the maintainer publishes `apps/<app-UUID>-<build>.phk`, extracts the optional signed icon from the package to `apps/<app-UUID>/icon.png`, and signs `apps/catalog.json`. Customers download the signed package when they install. Submit an offline web app, a native menu switch such as Keep Awake, or a native window such as PDF Conversion. Managed windows require NiMa build 27. Before signing, set NiMaManagedWindow to the string "1" and LSUIElement to true. Use accessory mode, remove status items and stop helpers on quit. Read NIMA_DATA_DIR for settings and NIMA_CACHE_DIR, NIMA_COMPONENTS_DIR and NIMA_TEMP_DIR for disposable files. Keep user exports outside these folders. Updates preserve data. Uninstall clears the managed folders, with an option to keep data. This is a cooperative protocol, not a sandbox. Other native apps require build 24 or later. Reviewers check their source, permissions, signatures and behavior on macOS.

The offline web profile supports one HTML page of up to 512 KiB and a signed envelope of up to 1 MiB. There is no host bridge for files, network, camera, shell or native processes.

[Market](https://github.com/leoyaobo-bot/NiuMaStore) · [Packager](https://github.com/leoyaobo-bot/NiuMaStore/blob/main/sdk/phk.py)
