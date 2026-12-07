"""PirateTV's pretend version of Kodi's xbmcvfs module (files)."""
import os, shutil, re
from _kodi import special


def translatePath(path):
    return special(path)


def exists(path):
    p = special(path)
    return os.path.exists(p.rstrip('/') if p.endswith('/') and len(p) > 1 else p)


def mkdir(path):
    try:
        os.mkdir(special(path))
        return True
    except Exception:
        return False


def mkdirs(path):
    os.makedirs(special(path), exist_ok=True)
    return True


def rmdir(path, force=False):
    try:
        (shutil.rmtree if force else os.rmdir)(special(path))
        return True
    except Exception:
        return False


def delete(path):
    try:
        os.remove(special(path))
        return True
    except Exception:
        return False


def rename(a, b):
    try:
        os.rename(special(a), special(b))
        return True
    except Exception:
        return False


def copy(a, b):
    try:
        shutil.copy(special(a), special(b))
        return True
    except Exception:
        return False


def listdir(path):
    p = special(path)
    try:
        names = os.listdir(p)
    except Exception:
        return [], []
    return [n for n in names if os.path.isdir(os.path.join(p, n))], [n for n in names if os.path.isfile(os.path.join(p, n))]


def makeLegalFilename(name):
    return re.sub(r'[<>:"|?*]', '', name)


def validatePath(path):
    return path


class Stat:
    def __init__(self, path):
        self._s = os.stat(special(path))

    def st_size(self):
        return self._s.st_size

    def st_mtime(self):
        return self._s.st_mtime


class File:
    def __init__(self, path, mode='r'):
        p = special(path)
        if 'w' in mode or 'a' in mode:
            os.makedirs(os.path.dirname(p) or '.', exist_ok=True)
        self._f = open(p, (mode.replace('b', '') or 'r') + 'b')

    def read(self, n=-1):
        return self._f.read(n).decode('utf-8', 'ignore')

    def readBytes(self, n=-1):
        return bytearray(self._f.read(n))

    def write(self, data):
        self._f.write(data.encode('utf-8') if isinstance(data, str) else bytes(data))
        return True

    def size(self):
        cur = self._f.tell()
        self._f.seek(0, 2)
        s = self._f.tell()
        self._f.seek(cur)
        return s

    def seek(self, pos, whence=0):
        return self._f.seek(pos, whence)

    def tell(self):
        return self._f.tell()

    def close(self):
        self._f.close()

    def __enter__(self):
        return self

    def __exit__(self, *a):
        self.close()



def __getattr__(name):
    # Something Kodi has that PirateTV doesn't: a harmless stand-in instead of a crash.
    if name.startswith('__'):
        raise AttributeError(name)
    if name.isupper():
        return 0  # constants like LOGWARNING, PLAYLIST_VIDEO, …
    if name[:1].isupper():
        class _Stand:  # a class Kodi has that PirateTV doesn't
            def __init__(self, *a, **k): pass
            def __getattr__(self, n):
                if n.startswith('__'): raise AttributeError(n)
                return lambda *a, **k: None
        _Stand.__name__ = name
        return _Stand
    return lambda *a, **k: None
