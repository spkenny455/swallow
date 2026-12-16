"""Build an isolated public copy. Never copy dist wholesale."""
from pathlib import Path
import shutil
import tempfile

root = Path(__file__).resolve().parent
src = root / 'dist'
out = Path(tempfile.mkdtemp(prefix='public-',dir=root))
html = (src / 'index.html').read_text()
start = html.index('<section class="stills ')
end = html.index('<section class="end">',start)
html = html[:start] + html[end:]
files = ['swallow.css','demo.js','assets/meadow.webp','assets/swallow.svg']
for name in files:
    (out / name).parent.mkdir(exist_ok=True)
    shutil.copyfile(src / name,out / name)
(out / 'index.html').write_text(html)
print(out)
