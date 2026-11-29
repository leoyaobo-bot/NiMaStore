# Build a tool you can install in Happy Horse

Use an Apple silicon Mac running macOS 15 or later and **Happy Horse build 20** (a locally supplied test build). Public build 19 cannot install PHK files. This profile runs a self-contained HTML/CSS/JavaScript page inside a Happy Horse window.

## Try the published tool

In Settings → App Management → App Market install **Shopping List Cleaner**, by **清单小屋 · List Studio**. Or import the [same signed file](https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/fbc96964-30e3-4a81-8486-be0728a3f788-1.phk) with Install from File. Open the tool from Happy Horse’s menu. Enter milk, apples and milk on separate lines; cleaning the list should return milk and apples. Clear it and try again. If you previously selected a different market, configure `https://raw.githubusercontent.com/leoyaobo-bot/NiuMaStore/main/catalog.json` as the online source.

## Build your own

Use Git, Python 3 and OpenSSL 3. With Homebrew you can install the latter with `brew install openssl@3`; set PHK_OPENSSL for a custom executable location. From an empty working directory:

```sh
git clone https://github.com/leoyaobo-bot/NiuMaStore.git
python3 NiuMaStore/sdk/phk.py init MyTool
```

Ask your AI: “Build my tool in MyTool/index.html. Include all CSS and JavaScript inline, process only user input and keep the generated ID. Fill in both languages and my author name in manifest.json. Package it with my local signing identity and give me the file path and two tests I can perform inside Happy Horse.”

For a first run, copy `NiuMaStore/examples/shopping-list/index.html` to `MyTool/index.html`. Edit MyTool/manifest.json: bilingual name (24 characters each) and summary (120 each), authorName (32), a positive build number and the generated stable ID. Then run:

```sh
python3 NiuMaStore/sdk/phk.py pack MyTool MyTool-1.phk
```

The packer prints the file path and author fingerprint. It creates a private signing key at ~/.happyhorse/author.pem, readable only by the current user. Back it up privately along with the project. Override it with --key for a separate author identity. Share only the signed package and public author information.

Install the file in App Management, open it from the menu and run your acceptance cases in the actual window. Close the window to update, disable, or uninstall it. For an update, retain the ID and key, increment build, rebuild and reimport.

## Submit to NiuMaStore

Open a pull request from a fork with the .phk, reviewable source, ID, author fingerprint, release notes and reproducible tests in submissions/APP-ID/. A maintainer may also receive a signed submission on the author's behalf. The maintainer verifies authorship, inspects the source and the packaged page, test-installs the tool and signs the catalog. The app retains the author's original signature. Verify the published version by installing it in another compatible client. Updates use the same author and a higher build.

This profile supports one offline HTML page of up to 512 KiB and a signed envelope of up to 1 MiB. There is no host bridge for files, network, camera, shell or native processes. Native PDF engines and background Keep Awake workers still use the legacy review and packaging routes.

[Market](https://github.com/leoyaobo-bot/NiuMaStore) · [Example project](https://github.com/leoyaobo-bot/NiuMaStore/tree/main/examples/shopping-list) · [Packager](https://github.com/leoyaobo-bot/NiuMaStore/blob/main/sdk/phk.py)
