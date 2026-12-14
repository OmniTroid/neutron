# Neutron

A macOS frontend for Valve's Windows Steam client, running unmodified under CrossOver's Wine ([OmniTroid/wine](https://github.com/OmniTroid/wine)) with DXMT ([OmniTroid/dxmt](https://github.com/OmniTroid/dxmt)) for Direct3D 9 to 12. Steam installs, updates and launches the games; Neutron only uses Steam's own command-line options and `steam://` URLs, as [Highball](https://github.com/gauthierpiarrette/highball) does.

```sh
git submodule update --init --recursive
scripts/build.sh && swift build -c release
.build/release/neutron start
.build/release/neutron launch <appid>
scripts/bundle-app.sh && open build/Neutron.app
```

`bundle-app.sh` embeds `dist/` and the CLI (`Contents/Helpers/neutron`), signs with the `Developer ID Application` certificate of `$NEUTRON_TEAM_ID` when present (ad-hoc otherwise), notarizes when the notarytool keychain profile `$NEUTRON_NOTARY_PROFILE` (default `neutron`) exists, and writes `build/Neutron.dmg`.

```sh
scripts/release.sh 0.2
```

Publishes a notarized build: the DMG to release `v0.2`, and the Sparkle archive, deltas and `appcast.xml` to the rolling `updates` release the app checks. Update archives are signed with the EdDSA key that `generate_keys` keeps in the login keychain.

```sh
scripts/pack-app.sh "Audio Cleaning Lab 2016" ~/prefixes/acl "Program Files (x86)/MAGIX/Audio Cleaning Lab 2016/AMLab.exe"
```

Packs one Windows program, already installed in a Wine prefix, into a standalone `build/<name>.app` and `.zip` with its own copy of the runtime (`PACK_WINE`, default `dist/wine`), signed and notarized like Neutron. The first launch copies the prefix to `~/Library/Application Support/<id>`. `dist/wine` is x86_64 and needs Rosetta on Apple silicon; an arm64 runtime with FEX (Wine 11.23 or later, macOS 27) runs without it, and needs `PACK_PROFILE`, a Developer ID provisioning profile with the Cross-architecture Compatibility Framework capability for the loader's App ID (see [platform-risks.md](docs/platform-risks.md)).

`build.sh` builds the `external/` submodules into `dist/`; `WINE_SRC` and `DXMT_SRC` override either with a local checkout, a ref of its remote, or `<git URL>#<ref>` (Wine and the DXMT overlay; the first run also builds LLVM 15 for DXMT, about an hour). `neutron compat <appid>` shows a game's entry in `data/compat.json`, generated from [highball-db](https://github.com/gauthierpiarrette/highball-db) by `scripts/update-compat-db.sh`; blocked titles need `install --force`.
