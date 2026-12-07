"""Runs one step of a Kodi video add-on for PirateTV and prints the result as JSON.

Reads {addon, url, answers, context} on stdin. Answers are replies to questions the add-on asked
earlier in this same step (a choice, or typed text); the step is simply run again with them.
"""
import os, sys, json, re, traceback, threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'shim'))
import _kodi  # noqa: E402
import _py2  # noqa: E402
_py2.install()
from _kodi import state, emit, AskNeeded, HOME, addon_dir  # noqa: E402

req = json.loads(sys.stdin.read() or '{}')
addon = req['addon']
url = req.get('url') or 'plugin://%s/' % addon
state.update({'addon': addon, 'url': url, 'answers': list(req.get('answers') or []), 'context': req.get('context') or {}})
for d in ('userdata/addon_data', 'temp', 'userdata/Database'):
    os.makedirs(os.path.join(HOME, d), exist_ok=True)

# Every installed library add-on (script.module.*) goes on Python's search path.
root = os.path.join(HOME, 'addons')
for name in sorted(os.listdir(root)) if os.path.isdir(root) else []:
    try:
        with open(os.path.join(root, name, 'addon.xml'), encoding='utf-8', errors='ignore') as f:
            x = f.read()
    except Exception:
        continue
    for m in re.finditer(r'point="xbmc\.python\.module"[^>]*library="([^"]+)"|library="([^"]+)"[^>]*point="xbmc\.python\.module"', x):
        sys.path.append(os.path.join(root, name, m.group(1) or m.group(2)))

# The add-on's own start file.
with open(os.path.join(addon_dir(addon), 'addon.xml'), encoding='utf-8', errors='ignore') as f:
    x = f.read()
m = re.search(r'point="xbmc\.python\.pluginsource"[^>]*library="([^"]+)"', x) or re.search(r'library="([^"]+)"[^>]*point="xbmc\.python\.pluginsource"', x)
entry = os.path.join(addon_dir(addon), m.group(1) if m else 'default.py')

base, _, query = url.partition('?')
if not base.endswith('/'):
    base += '/'
sys.argv = [base, '1', '?' + query if query else '', 'resume:false']
sys.path.insert(1, addon_dir(addon))
# Kodi lets add-ons import folders without an __init__.py (like resources/lib); plain Python can get
# confused by that, so make those folders proper packages.
for d, subdirs, files in os.walk(addon_dir(addon)):
    if '__init__.py' not in files and any(f.endswith('.py') for f in files) or ('__init__.py' not in files and os.path.basename(d) in ('resources', 'lib')):
        if d != addon_dir(addon):
            try:
                open(os.path.join(d, '__init__.py'), 'a').close()
            except OSError:
                pass
os.chdir(addon_dir(addon))

result = {}
try:
    # Run it the way Kodi does (runpy would replace sys.argv[0], which the add-on reads as its address).
    with open(entry, encoding='utf-8', errors='ignore') as f:
        code = _py2.compile_file(f.read(), entry)
    exec(code, {'__name__': '__main__', '__file__': entry, '__builtins__': __builtins__})
except AskNeeded as a:
    result['ask'] = a.ask
except SystemExit:
    pass
except BaseException as e:  # noqa
    tb = traceback.format_exc()
    sys.stderr.write(tb)
    result['error'] = '%s: %s' % (type(e).__name__, e)

# Wait briefly for threads the add-on started (some resolve videos in the background).
for t in threading.enumerate():
    if t is not threading.current_thread() and not t.daemon:
        t.join(timeout=5)

result.update({k: state[k] for k in ('items', 'resolved', 'redirect', 'refresh', 'notes', 'category')})
emit(result)
sys.stdout.flush()
os._exit(0)
