"""Lets older Kodi add-ons (written for Python 2) run: fixes their old-style lines as they're loaded
and adds the old module names they import (urllib2, urlparse, cookielib…)."""
import sys, re, types, builtins, importlib.abc, importlib.machinery

PRINT = re.compile(r'^(\s*)print\b(?!\s*\()\s*(.*?)\s*$')
EXCEPT = re.compile(r'^(\s*except\s+[^:,]+?)\s*,\s*([A-Za-z_]\w*)\s*:')
RAISE = re.compile(r'^(\s*raise\s+[\w.]+)\s*,\s*(.+)$')

def modernize(src):
    out = []
    for line in src.splitlines():
        m = PRINT.match(line)
        if m:
            ind, rest = m.groups()
            if rest.startswith('>>'):
                rest = ''
            end = ''
            if rest.endswith(','):
                rest, end = rest[:-1], ", end=' '"
            line = '%sprint(%s%s)' % (ind, rest, end)
        line = EXCEPT.sub(r'\1 as \2:', line)
        line = RAISE.sub(r'\1(\2)', line)
        line = re.sub(r'\bur(["\'])', r'r\1', line)
        line = re.sub(r'(?<![\w.])(\d+)L\b', r'\1', line)
        line = line.replace('.has_key(', '.__contains__(').replace('.iteritems()', '.items()').replace('.itervalues()', '.values()').replace('.iterkeys()', '.keys()')
        line = re.sub(r'^(\s*)exec\s+(?!\()(.+)$', r'\1exec(\2)', line)
        out.append(line)
    return '\n'.join(out) + '\n'

class _Loader(importlib.machinery.SourceFileLoader):
    def source_to_code(self, data, path, *, _optimize=-1):
        try:
            return super().source_to_code(data, path)
        except SyntaxError:
            src = data.decode('utf-8', 'ignore') if isinstance(data, bytes) else data
            return compile(modernize(src), path, 'exec', dont_inherit=True)

class _Finder(importlib.abc.MetaPathFinder):
    def find_spec(self, name, path, target=None):
        spec = importlib.machinery.PathFinder.find_spec(name, path)
        if spec and isinstance(spec.loader, importlib.machinery.SourceFileLoader) and spec.origin and spec.origin.endswith('.py'):
            spec.loader = _Loader(spec.loader.name, spec.loader.path)
        return spec

def compile_file(src, path):
    try:
        return compile(src, path, 'exec')
    except SyntaxError:
        return compile(modernize(src), path, 'exec')

def install():
    sys.meta_path.insert(0, _Finder())
    sys.dont_write_bytecode = True
    for k, v in {'unicode': str, 'basestring': str, 'unichr': chr, 'long': int, 'xrange': range,
                 'raw_input': lambda *a: '', 'reduce': __import__('functools').reduce}.items():
        if not hasattr(builtins, k):
            setattr(builtins, k, v)
    import urllib.request, urllib.parse, urllib.error, http.cookiejar, http.client, html.parser, io, queue, html
    def alias(name, mod):
        sys.modules.setdefault(name, mod)
    u2 = types.ModuleType('urllib2')
    for m in (urllib.request, urllib.error):
        u2.__dict__.update({k: v for k, v in m.__dict__.items() if not k.startswith('__')})
    alias('urllib2', u2)
    alias('urlparse', urllib.parse)
    alias('cookielib', http.cookiejar)
    alias('httplib', http.client)
    alias('HTMLParser', html.parser)
    alias('htmlentitydefs', __import__('html.entities').entities)
    alias('StringIO', io)
    alias('cStringIO', io)
    alias('Queue', queue)
    # Python 2's urllib had quote/urlencode/urlopen all in one place.
    import urllib as _u
    for k in ('quote', 'quote_plus', 'unquote', 'unquote_plus', 'urlencode'):
        if not hasattr(_u, k):
            setattr(_u, k, getattr(urllib.parse, k))
    for k in ('urlopen', 'urlretrieve', 'Request'):
        if not hasattr(_u, k):
            setattr(_u, k, getattr(urllib.request, k))
