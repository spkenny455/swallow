# Swallow website

Run `python3 website/package.py` from the repository root. Preview the printed folder and deploy only that folder. Never upload the working tree or all of `dist`.

The eight reviewed screenshots are hosted on swallow.fyi and kept out of Git. For a fresh checkout, download the named PNGs from `https://swallow.fyi/assets/` into `website/dist/assets/`. The names and SHA-256 checksums are in `package.py`. The build stops if any screenshot is absent or changed, or the gallery references differ. Review new images for private content before updating the checksums.
