# Releasing

For maintainers. Needs Python 3.10 or later and nothing else.

## Repository layout

| Path | Contents |
| --- | --- |
| `AuctionVendorBridge/` | The addon: the TOC and the Lua files it lists |
| `scripts/build_release.py` | Builds and checks the two release files |
| `tests/` | Tests of the build script, the documents' links and the version |

The addon's own test suite is not in this repository: its simulated client is
modeled on other addons. The tests here check packaging, not selling.

## Build

1. Set the new version in the TOC (`## Version:`) and in `src/Core.lua`
   (`ns.VERSION`), and add it to `CHANGELOG.md`. Update the version in the README.
2. Set `STAMP` in the script to the release date. It is fixed so that the same
   source always gives the same ZIP.
3. Run:

   ```
   python3 -m unittest discover -s tests
   python3 scripts/build_release.py --out dist/v1.19.0 --previous-version v1.18.0
   ```

   For later releases add `--previous-version` with the last published version.

The script refuses to overwrite files, and refuses a release if the TOC, version,
file list or upper and lower case do not match. `--check dist/v1.19.0` compares
existing files with the source.

## Publish

Create a normal GitHub release (not a draft or pre-release) with the tag
`v1.19.0`, and attach both files:

| File | Why |
| --- | --- |
| `AuctionVendorBridge-v1.19.0-forever.zip` | The addon folder and nothing else |
| `release.json` | Tells WowUp that the ZIP is for WoW Forever, Interface 16001 |

Keep the names exactly as built. GitHub's own "Source code" archives cannot be
installed as an addon.

Never add saved settings, screenshots with character names, or other addons'
code.
