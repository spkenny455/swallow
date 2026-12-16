# Swallow website

Run `python3 website/package.py` from the repository root. Open `index.html` inside the printed directory to preview the page. Packaging uses an explicit file list and leaves out the private screenshot gallery. It never publishes.

The local design preview in `dist/index.html` depends on private desktop captures that are deliberately absent from Git. Never deploy the entire working directory or `dist`.
