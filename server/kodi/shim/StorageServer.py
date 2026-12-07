"""A small stand-in for Kodi's script.common.plugin.cache: remembers values in a file."""
import os, json, time
from _kodi import HOME

_PATH = os.path.join(HOME, 'userdata', 'addon_data', 'script.common.plugin.cache')


class StorageServer:
    def __init__(self, table=None, timeout=24, instance=False):
        self.table = table or 'default'
        self.timeout = float(timeout or 24) * 3600
        os.makedirs(_PATH, exist_ok=True)
        self.file = os.path.join(_PATH, '%s.json' % self.table)

    def _read(self):
        try:
            with open(self.file) as f:
                return json.load(f)
        except Exception:
            return {}

    def _write(self, d):
        try:
            with open(self.file, 'w') as f:
                json.dump(d, f)
        except Exception:
            pass

    def cacheFunction(self, func, *args):
        key = '%s|%s' % (getattr(func, '__name__', 'f'), repr(args))
        d = self._read()
        hit = d.get(key)
        if hit and time.time() - hit[0] < self.timeout:
            return hit[1]
        val = func(*args)
        try:
            json.dumps(val)
            d[key] = [time.time(), val]
            self._write(d)
        except Exception:
            pass
        return val

    def get(self, name):
        return self._read().get('v|' + name, [0, ''])[1]

    def set(self, name, data):
        d = self._read()
        d['v|' + name] = [time.time(), data]
        self._write(d)

    def delete(self, name):
        d = self._read()
        if name == '%':
            d = {}
        else:
            d = {k: v for k, v in d.items() if name not in k}
        self._write(d)

    def lock(self, name):
        return True

    def unlock(self, name):
        return True

    def getMulti(self, name, items):
        return [self.get(name + i) for i in items]

    def setMulti(self, name, items):
        for k, v in items.items():
            self.set(name + k, v)
