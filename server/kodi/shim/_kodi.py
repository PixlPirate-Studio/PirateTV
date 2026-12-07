"""Shared state for PirateTV's pretend-Kodi: what the add-on listed, played, or wants to ask."""
import os, json, re

HOME = os.environ.get('KODI_HOME', '/config/kodi')
state = {
    'addon': '', 'url': '', 'items': [], 'resolved': None, 'redirect': None, 'refresh': False,
    'notes': [], 'answers': [], 'context': {}, 'ended': False, 'category': '',
}


class AskNeeded(Exception):
    """The add-on asked a question we don't have the answer to yet: stop and ask the person."""
    def __init__(self, ask):
        super().__init__('ask')
        self.ask = ask


def next_answer(kind, heading='', options=None, default=''):
    if state['answers']:
        return state['answers'].pop(0)
    raise AskNeeded({'kind': kind, 'heading': clean(heading), 'options': [clean(o) for o in (options or [])], 'default': default})


def clean(s):
    """Kodi's [COLOR]/[B]/[I] tags and [CR] line breaks, removed for showing in the app."""
    s = s if isinstance(s, str) else (s.getLabel() if hasattr(s, 'getLabel') else str(s))
    s = re.sub(r'\[/?(COLOR[^\]]*|B|I|UPPERCASE|LOWERCASE|CAPITALIZE|LIGHT)\]', '', s, flags=re.I)
    return s.replace('[CR]', '\n').strip()


def special(path):
    """special://home/… and friends → real folders."""
    if not isinstance(path, str):
        return path
    m = {
        'special://home/': HOME + '/',
        'special://xbmc/': HOME + '/',
        'special://profile/': HOME + '/userdata/',
        'special://masterprofile/': HOME + '/userdata/',
        'special://userdata/': HOME + '/userdata/',
        'special://database/': HOME + '/userdata/Database/',
        'special://thumbnails/': HOME + '/userdata/Thumbnails/',
        'special://temp/': HOME + '/temp/',
        'special://logpath/': HOME + '/temp/',
        'special://subtitles/': HOME + '/temp/',
    }
    for k, v in m.items():
        if path.lower().startswith(k):
            return v + path[len(k):]
    for k, v in m.items():
        if path.lower() == k.rstrip('/'):
            return v
    return path


def addon_dir(addon_id):
    return os.path.join(HOME, 'addons', addon_id)


_xml_cache = {}
def addon_xml(addon_id):
    if addon_id in _xml_cache:
        return _xml_cache[addon_id]
    info = {'id': addon_id, 'name': addon_id, 'version': '1.0.0', 'author': ''}
    try:
        with open(os.path.join(addon_dir(addon_id), 'addon.xml'), encoding='utf-8', errors='ignore') as f:
            x = f.read()
        head = re.search(r'<addon\b([^>]*)>', x, re.S)
        if head:
            for k in ('id', 'name', 'version'):
                m = re.search(r'\b' + k + r'\s*=\s*"([^"]*)"', head.group(1))
                if m:
                    info[k] = m.group(1)
            m = re.search(r'provider-name\s*=\s*"([^"]*)"', head.group(1))
            if m:
                info['author'] = m.group(1)
        for k in ('summary', 'description', 'disclaimer'):
            m = re.search(r'<' + k + r'[^>]*>(.*?)</' + k + '>', x, re.S)
            info[k] = m.group(1).strip() if m else ''
        m = re.search(r'<icon>(.*?)</icon>', x)
        info['icon'] = os.path.join(addon_dir(addon_id), m.group(1)) if m else os.path.join(addon_dir(addon_id), 'icon.png')
        m = re.search(r'<fanart>(.*?)</fanart>', x)
        info['fanart'] = os.path.join(addon_dir(addon_id), m.group(1)) if m else os.path.join(addon_dir(addon_id), 'fanart.jpg')
    except Exception:
        pass
    _xml_cache[addon_id] = info
    return info


def emit(obj):
    print('@@PIRATETV@@' + json.dumps(obj, default=str), flush=True)
