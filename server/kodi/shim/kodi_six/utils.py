def py2_encode(s, encoding='utf-8'):
    return s


def py2_decode(s, encoding='utf-8'):
    return s.decode(encoding, 'ignore') if isinstance(s, bytes) else s


def encode_decode(f):
    return f


PY2 = False
