"""PirateTV's pretend version of Kodi's xbmcaddon module (add-on info and settings)."""
import os, re, json
from _kodi import state, addon_dir, addon_xml, HOME

_defaults_cache = {}


def _defaults(addon_id):
    if addon_id in _defaults_cache:
        return _defaults_cache[addon_id]
    d = {}
    try:
        with open(os.path.join(addon_dir(addon_id), 'resources', 'settings.xml'), encoding='utf-8', errors='ignore') as f:
            x = f.read()
        for m in re.finditer(r'<setting\b([^>]*?)(/>|>(.*?)</setting>)', x, re.S):
            attrs, inner = m.group(1), m.group(3) or ''
            idm = re.search(r'\bid\s*=\s*"([^"]+)"', attrs)
            if not idm:
                continue
            dm = re.search(r'\bdefault\s*=\s*"([^"]*)"', attrs)
            if dm:
                d[idm.group(1)] = dm.group(1)
            else:
                dm = re.search(r'<default>(.*?)</default>', inner, re.S)
                if dm:
                    d[idm.group(1)] = dm.group(1).strip()
    except Exception:
        pass
    _defaults_cache[addon_id] = d
    return d


def _profile(addon_id):
    p = os.path.join(HOME, 'userdata', 'addon_data', addon_id)
    os.makedirs(p, exist_ok=True)
    return p


_strings = {}


def _load_strings(addon_id):
    if addon_id in _strings:
        return _strings[addon_id]
    out = {}
    for lang in ('resource.language.en_gb', 'resource.language.en_us', 'English'):
        po = os.path.join(addon_dir(addon_id), 'resources', 'language', lang, 'strings.po')
        if os.path.exists(po):
            with open(po, encoding='utf-8', errors='ignore') as f:
                x = f.read()
            for m in re.finditer(r'msgctxt\s+"#(\d+)"\s*\nmsgid\s+"((?:[^"\\]|\\.)*)"', x):
                out[int(m.group(1))] = m.group(2).replace('\\"', '"')
            break
    _strings[addon_id] = out
    return out


class Addon:
    def __init__(self, id=None):
        self._id = id or state['addon']
        self._file = os.path.join(_profile(self._id), 'settings.json') if self._id != 'xbmc.addon' else None

    def _load(self):
        try:
            with open(self._file) as f:
                return json.load(f)
        except Exception:
            return {}

    def getAddonInfo(self, key):
        if self._id == 'xbmc.addon':
            return {'version': '21.2.0', 'name': 'Kodi', 'id': 'xbmc.addon'}.get(key, '')
        info = addon_xml(self._id)
        if key == 'path':
            return addon_dir(self._id)
        if key == 'profile':
            return _profile(self._id) + '/'
        if key == 'changelog':
            return os.path.join(addon_dir(self._id), 'changelog.txt')
        if key == 'type':
            return 'xbmc.python.pluginsource'
        return info.get(key, '')

    def getSetting(self, key):
        v = self._load().get(key)
        if v is None:
            v = _defaults(self._id).get(key, '')
        return str(v)

    def getSettingBool(self, key):
        return self.getSetting(key).lower() == 'true'

    def getSettingInt(self, key):
        try:
            return int(float(self.getSetting(key) or 0))
        except ValueError:
            return 0

    def getSettingNumber(self, key):
        try:
            return float(self.getSetting(key) or 0)
        except ValueError:
            return 0.0

    getSettingString = getSetting

    def setSetting(self, key, value):
        if not self._file:
            return
        d = self._load()
        d[key] = value if isinstance(value, str) else (str(value).lower() if isinstance(value, bool) else str(value))
        with open(self._file, 'w') as f:
            json.dump(d, f)

    def setSettingBool(self, key, v):
        self.setSetting(key, 'true' if v else 'false')

    setSettingInt = setSettingNumber = setSettingString = setSetting

    def getLocalizedString(self, n):
        return _load_strings(self._id).get(int(n), '')

    def openSettings(self):
        pass

    def getSettings(self):
        a = self

        class S:
            def getBool(self, k): return a.getSettingBool(k)
            def getInt(self, k): return a.getSettingInt(k)
            def getNumber(self, k): return a.getSettingNumber(k)
            def getString(self, k): return a.getSetting(k)
            def setBool(self, k, v): a.setSettingBool(k, v)
            def setInt(self, k, v): a.setSetting(k, v)
            def setNumber(self, k, v): a.setSetting(k, v)
            def setString(self, k, v): a.setSetting(k, v)
            def getStringList(self, k): return [x for x in a.getSetting(k).split(',') if x]
            def setStringList(self, k, v): a.setSetting(k, ','.join(v))
        return S()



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
