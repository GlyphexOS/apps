#!/usr/bin/env python3
"""webtest.py - how well does the Browser's engine show real sites?

Each site is loaded twice: in the engine (through gxsim, the same code as on
the reader) and in a real Chromium the size of the reader's page. Every
element's box is compared; the report gives per site

  shown    elements Chromium shows that the engine shows too
  boxes    of those, how many have about the same size and place
  js       script errors in the engine
  score    (shown + boxes) / 2, in %

and, with -v, the first boxes that differ, outermost first (fix those first:
the ones inside usually follow). Screenshots of both side by side go to the
output folder.

  tools/webtest/webtest.py                       every site in sites.txt
  tools/webtest/webtest.py -v duckduckgo-search  one site, with its differences
  tools/webtest/webtest.py --url https://... -v  any address

Needs: gxsim built with the apps (`make sim` in GlyphexOS), chromium, node.
"""
import argparse, json, os, re, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
APPS = HERE.parent.parent
GLYPHEX = Path(os.environ.get('GLYPHEX', APPS.parent / 'GlyphexOS'))
GXSIM = Path(os.environ.get('GXSIM', GLYPHEX / 'build/sim/gxsim'))
SYSROOT = GLYPHEX / 'build/sim/sysroot'
DISP = ['none', 'inline', 'block', 'inline-block', 'list-item', 'table', 'inline-table', 'table-row-group',
        'table-row', 'table-cell', 'table-caption', 'table-column', 'flex', 'inline-flex', 'grid', 'contents']


def load_sites():
    sites = {}
    for line in (HERE / 'sites.txt').read_text().splitlines():
        line = line.split('#', 1)[0].strip()
        if line:
            name, url = line.split(None, 1)
            sites[name] = url.strip()
    return sites


def run_engine(url, out, secs):
    """the engine in gxsim: element boxes, log and a screenshot"""
    gxa = out / 'browser.gxa'
    if not gxa.exists():
        subprocess.run([sys.executable, '-I', str(GLYPHEX / 'tools/gxpack.py'), str(APPS / 'src/browser'), str(gxa)],
                       check=True, stdout=subprocess.DEVNULL)
    script = out / 'engine.txt'
    script.write_text(''.join('sleep 1000\nwait 200\n' for _ in range(secs)) + 'shot engine\n')
    env = dict(os.environ, GXWEB_BOXES=str(out / 'engine.jsonl'), GXWEB_JS_MS='3000')
    t0 = time.time()
    with open(out / 'engine.log', 'w') as log:
        subprocess.run([str(GXSIM), str(SYSROOT), str(gxa), str(script), str(out), url], env=env, stdout=log,
                       stderr=subprocess.STDOUT, timeout=secs * 3 + 90)
    return time.time() - t0


def run_chrome(url, out, zoom):
    subprocess.run(['node', str(HERE / 'chrome_boxes.mjs'), url, str(out / 'chrome.jsonl'), str(out / 'chrome.png'), str(zoom)],
                   timeout=120, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def read_boxes(path):
    if not path.exists():
        return None, []
    lines = [json.loads(l) for l in path.read_text().splitlines() if l.strip()]
    return lines[0], lines[1:]


def key(e):
    k = e.get('id') or e.get('testid') or e.get('cls') or ''
    return e['tag'] + '|' + k


def visible(e):
    return 'w' in e and e.get('vis', 'visible') in ('visible', 0) and e['w'] > 0 and e['h'] > 0


def compare(chrome, engine, width=1072):
    """match elements by tag + id / test id / classes and their order"""
    idx = {}
    for e in engine:
        idx.setdefault(key(e), []).append(e)
    seen = {}
    pairs = []
    for c in chrome:
        k = key(c)
        i = seen.get(k, 0)
        seen[k] = i + 1
        lst = idx.get(k, [])
        pairs.append((c, lst[i] if i < len(lst) else None))
    shown = ok = total = 0
    diffs = []
    for c, e in pairs:
        if not visible(c) or c['w'] < 6 or c['h'] < 6 or c['x'] >= width or c['x'] + c['w'] <= 0:
            continue                       # nothing to see, or off the page to the side (slide-out menus)
        total += 1
        if not e or not visible(e):
            diffs.append(('missing', c, e))
            continue
        shown += 1
        tw, th = max(15, c['w'] * 0.12), max(15, c['h'] * 0.2)
        if abs(c['w'] - e['w']) <= tw and abs(c['h'] - e['h']) <= th and abs(c['x'] - e['x']) <= max(15, c['w'] * 0.1):
            ok += 1
        else:
            diffs.append(('box', c, e))
    return total, shown, ok, diffs


def describe(c):
    s = '<' + c['tag']
    if c.get('id'): s += ' #' + c['id']
    if c.get('testid'): s += ' [' + c['testid'] + ']'
    if c.get('cls'): s += ' .' + c['cls'][:60].replace(' ', '.')
    return s + '>'


def box(e):
    if not e or 'w' not in e: return 'no box'
    d = e.get('disp')
    d = DISP[d] if isinstance(d, int) and d < len(DISP) else d
    return f"{e['x']},{e['y']} {e['w']}x{e['h']} {d} {e.get('fs', 0):.1f}px"


def side_by_side(out):
    try:
        from PIL import Image
    except ImportError:
        return
    try:
        a = Image.open(out / 'chrome.png').convert('L')
        b = Image.open(out / 'engine.pgm').convert('L').crop((0, 216, 1072, 216 + a.height))
    except Exception:
        return
    o = Image.new('L', (a.width + b.width + 24, max(a.height, b.height)), 128)
    o.paste(a, (0, 0)); o.paste(b, (a.width + 24, 0))
    o.resize((o.width // 2, o.height // 2)).save(out / 'compare.png')


def js_errors(out):
    log = (out / 'engine.log').read_text(errors='replace') if (out / 'engine.log').exists() else ''
    m = re.findall(r'scripts: \d+ run in \d+ ms \(prelude \d+ ms\), (\d+) error', log)
    errs = sum(int(x) for x in m)
    errs += len(re.findall(r'unhandled promise rejection', log))
    return errs, log


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('sites', nargs='*')
    ap.add_argument('--url')
    ap.add_argument('-v', action='store_true', help='show the differences')
    ap.add_argument('-n', type=int, default=25, help='differences shown')
    ap.add_argument('--out', default=str(APPS / 'build/webtest'))
    ap.add_argument('--secs', type=int, default=14)
    ap.add_argument('--keep-chrome', action='store_true', help='reuse the reference from the last run')
    a = ap.parse_args()
    sites = load_sites()
    todo = [('url', a.url)] if a.url else [(n, sites[n]) for n in (a.sites or sites)]
    root = Path(a.out).resolve(); root.mkdir(parents=True, exist_ok=True)
    gxa = root / 'browser.gxa'
    if gxa.exists(): gxa.unlink()
    rows = []
    for name, url in todo:
        out = root / name
        out.mkdir(exist_ok=True)
        (root / 'browser.gxa').exists() or subprocess.run([sys.executable, '-I', str(GLYPHEX / 'tools/gxpack.py'),
                                                           str(APPS / 'src/browser'), str(root / 'browser.gxa')],
                                                          check=True, stdout=subprocess.DEVNULL)
        (out / 'browser.gxa').unlink(missing_ok=True)
        os.symlink(root / 'browser.gxa', out / 'browser.gxa')
        for f in ('engine.jsonl', 'engine.pgm'):
            (out / f).unlink(missing_ok=True)
        secs = run_engine(url, out, a.secs)
        head, engine = read_boxes(out / 'engine.jsonl')
        zoom = head['zoom'] if head else 2.5          # the reference at the engine's zoom
        if not (a.keep_chrome and (out / 'chrome.jsonl').exists()):
            run_chrome(url, out, zoom)
        _, chrome = read_boxes(out / 'chrome.jsonl')
        errs, log = js_errors(out)
        side_by_side(out)
        if not chrome:
            rows.append((name, None, None, None, errs)); continue
        total, shown, ok, diffs = compare(chrome, engine)
        sh = 100 * shown / max(1, total); bx = 100 * ok / max(1, shown)
        rows.append((name, sh, bx, (sh + bx) / 2, errs))
        if a.v:
            print(f'\n== {name}  {url}')
            print(f'   {total} elements shown by Chromium; engine shows {shown}, {ok} at about the same size and place; {errs} script errors')
            # causes first: an element whose width or place differs (or that
            # is missing) before one that is only taller or shorter (that
            # usually follows from what is inside); nothing inside a missing one
            def wrong_across(c, e):
                return not e or 'w' not in e or abs(c['w'] - e['w']) > max(15, c['w'] * 0.12) or \
                    abs(c['x'] - e['x']) > max(15, c['w'] * 0.1)
            listed, n = [], 0
            for pass_ in (0, 1):
                for kind, c, e in diffs:
                    across = kind == 'missing' or wrong_across(c, e)
                    if across != (pass_ == 0):
                        continue
                    if any(p['x'] <= c['x'] and p['y'] <= c['y'] and c['x'] + c['w'] <= p['x'] + p['w'] and
                           c['y'] + c['h'] <= p['y'] + p['h'] for p in listed):
                        continue
                    if kind == 'missing':
                        listed.append(c)
                    if c.get('fs') and e and e.get('fs') and abs(c['fs'] - e['fs']) > 0.6:
                        kind += ' font'
                    print(f'   {kind:12} {describe(c)}\n                chrome {box(c)}\n                engine {box(e)}')
                    n += 1
                    if n >= a.n: break
                if n >= a.n: break
            for l in log.splitlines():
                if 'script error' in l or 'unhandled promise' in l or 'console.error' in l:
                    print('   js:', l[:220])
    print('\nsite                      shown   boxes   score   js errors')
    for name, sh, bx, sc, errs in rows:
        if sh is None:
            print(f'{name:24}  (no reference: Chromium could not load it)  {errs}')
        else:
            print(f'{name:24} {sh:5.0f}%  {bx:5.0f}%  {sc:5.0f}%   {errs}')
    good = [r[3] for r in rows if r[3] is not None]
    if len(good) > 1:
        print(f'{"average":24} {"":7} {"":7} {sum(good) / len(good):5.0f}%')


if __name__ == '__main__':
    main()
