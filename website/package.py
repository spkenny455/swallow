"""Package the public Swallow site with only the reviewed gallery."""
from hashlib import sha256
from pathlib import Path
import re
import tempfile

root = Path(__file__).resolve().parent
src = root / 'dist'
gallery = {
    'switcher': '8482a8514d579051ff9d7f7a467e60e2abd888771901f73d78824525c342b4b0',
    'tear-select': '3a98e40305ab1c2276717427d1eee7e3d86aa6d284071370e3c132ea96aa8dbc',
    'tear-float': 'f411b36e77eb42cd85bd331e083fcf2fac84d3d1b8bfd45454b49b632ad92e33',
    'tear-opened': '791aeec533779563aa0bed50a1d52b56c5040d08c2221b442efc5d63ad846e64',
    'canvas': '686462520081ec582a85b319d07509f97179688a02467b6c9af0a685782e35a8',
    'handle': 'c072da98cb99504bef1cd812fcb5c1dba8c66de6dafc74483fba6d9b723afc1c',
    'usage': '4b0e74191661b20bad23d55a93522a2a7d9d74d554c5cdb4f39c469d3465c440',
    'shortcuts': '47f32ceaaa83866e32411e5615b11656eaa456f900dbe4442b93a4019274dbe9',
}
html = (src / 'index.html').read_text()
if set(re.findall(r'src="assets/([^"]+)\.png"', html)) != set(gallery):
    raise SystemExit("The page must reference the full reviewed screenshot gallery.")

files = {name: (src / name).read_bytes() for name in
         ('index.html', 'swallow.css', 'demo.js', 'assets/meadow.webp', 'assets/swallow.svg')}
for name, digest in gallery.items():
    path = f'assets/{name}.png'
    if not (src / path).is_file():
        raise SystemExit(f'Missing reviewed screenshot {path}. See website/README.md.')
    data = (src / path).read_bytes()
    if sha256(data).hexdigest() != digest:
        raise SystemExit(f'Review the changed screenshot before publishing {path}.')
    files[path] = data

out = Path(tempfile.mkdtemp(prefix='public-', dir=root))
for name, data in files.items():
    (out / name).parent.mkdir(exist_ok=True)
    (out / name).write_bytes(data)
print(out)
