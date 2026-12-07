"""Unpacks JavaScript packed with Dean Edwards' packer (eval(function(p,a,c,k,e,d)...)).
Older add-ons (like Whitecream) used this to find video links hidden in a page."""
import re


def detect(source):
    return bool(re.search(r'eval\s*\(\s*function\s*\(\s*p\s*,\s*a\s*,\s*c\s*,\s*k\s*,\s*e\s*,\s*(?:r|d)', source or ''))


def _base(n, radix):
    chars = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'
    if radix > 62:
        chars = chars + ''.join(chr(c) for c in range(161, 161 + radix - 62))
    out = ''
    while True:
        out = chars[n % radix] + out
        n //= radix
        if n == 0:
            return out


def unpack(source):
    m = re.search(r"}\s*\(\s*'(.*)'\s*,\s*(\d+|\[\])\s*,\s*(\d+)\s*,\s*'(.*?)'\.split\('\|'\)", source or '', re.S)
    if not m:
        m = re.search(r'}\s*\(\s*"(.*)"\s*,\s*(\d+|\[\])\s*,\s*(\d+)\s*,\s*"(.*?)"\.split\("\|"\)', source or '', re.S)
    if not m:
        raise ValueError('Not packed')
    payload, radix, count, words = m.groups()
    radix = 62 if radix == '[]' else int(radix)
    words = words.split('|')
    payload = payload.replace("\\'", "'").replace('\\\\', '\\')
    lookup = {}
    for i in range(int(count) - 1, -1, -1):
        key = _base(i, radix)
        lookup[key] = words[i] if i < len(words) and words[i] else key
    return re.sub(r'\b\w+\b', lambda w: lookup.get(w.group(0), w.group(0)), payload)
