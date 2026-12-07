"""PirateTV's pretend version of Kodi's xbmcgui module (dialogs and list items)."""
from _kodi import state, next_answer, clean
from xbmc import InfoTagVideo

NOTIFICATION_INFO, NOTIFICATION_WARNING, NOTIFICATION_ERROR = 'info', 'warning', 'error'
INPUT_ALPHANUM, INPUT_NUMERIC, INPUT_DATE, INPUT_TIME, INPUT_IPADDRESS, INPUT_PASSWORD = 0, 1, 2, 3, 4, 5
ALPHANUM_HIDE_INPUT, PASSWORD_VERIFY = 2, 1
INPUT_TYPE_TEXT, INPUT_TYPE_NUMBER, INPUT_TYPE_DATE, INPUT_TYPE_TIME, INPUT_TYPE_IPADDRESS, INPUT_TYPE_PASSWORD = 0, 1, 2, 3, 4, 5
HORIZONTAL, VERTICAL = 0, 1
ACTION_PREVIOUS_MENU, ACTION_NAV_BACK, ACTION_SELECT_ITEM = 10, 92, 7
DLG_YESNO_NO_BTN, DLG_YESNO_YES_BTN, DLG_YESNO_CUSTOM_BTN = 0, 1, 2


def parse_url_headers(url):
    """Kodi links can carry headers after a '|': http://site/video.mp4|User-Agent=x&Referer=y"""
    from urllib.parse import unquote_plus
    if '|' not in url:
        return url, {}
    url, raw = url.split('|', 1)
    headers = {}
    for part in raw.split('&'):
        if '=' in part:
            k, v = part.split('=', 1)
            headers[unquote_plus(k)] = unquote_plus(v)
    return url, headers


def resolved_from(url, li):
    url, headers = parse_url_headers(str(url))
    out = {'url': url, 'headers': headers, 'title': '', 'subtitles': []}
    if li is not None:
        props = getattr(li, '_props', {})
        extra = props.get('inputstream.adaptive.stream_headers') or props.get('inputstream.adaptive.common_headers') or ''
        if extra:
            out['headers'].update(parse_url_headers('x|' + extra)[1])
        out['title'] = clean(li.getLabel())
        out['subtitles'] = getattr(li, '_subs', [])
        out['mime'] = getattr(li, '_mime', '')
    return out


class ListItem:
    def __init__(self, label='', label2='', iconImage='', thumbnailImage='', path='', offscreen=False):
        self._label, self._label2, self._path = label, label2, path
        self._art = {}
        if thumbnailImage:
            self._art['thumb'] = thumbnailImage
        if iconImage:
            self._art['icon'] = iconImage
        self._info, self._props, self._subs, self._mime, self._cm = {}, {}, [], '', []
        self._tag = InfoTagVideo(self._info)

    def getLabel(self):
        return self._label

    def getLabel2(self):
        return self._label2

    def setLabel(self, l):
        self._label = l

    def setLabel2(self, l):
        self._label2 = l

    def setArt(self, art):
        self._art.update({k: v for k, v in (art or {}).items() if v})

    def getArt(self, key):
        return self._art.get(key, '')

    def setThumbnailImage(self, t):
        self._art['thumb'] = t

    def setIconImage(self, t):
        self._art['icon'] = t

    def setInfo(self, type='video', infoLabels=None):
        for k, v in (infoLabels or {}).items():
            self._info[str(k).lower()] = v

    def getVideoInfoTag(self):
        return self._tag

    def getMusicInfoTag(self):
        return self._tag

    def setProperty(self, k, v):
        self._props[str(k).lower()] = v

    def setProperties(self, d):
        for k, v in d.items():
            self.setProperty(k, v)

    def getProperty(self, k):
        return self._props.get(str(k).lower(), '')

    def setPath(self, p):
        self._path = p

    def getPath(self):
        return self._path

    def setMimeType(self, m):
        self._mime = m

    def setContentLookup(self, v):
        pass

    def setSubtitles(self, s):
        self._subs = list(s or [])

    def addContextMenuItems(self, items, replaceItems=False):
        self._cm.extend(items or [])

    def addStreamInfo(self, kind, values):
        pass

    def setRating(self, *a, **k):
        pass

    def setUniqueIDs(self, *a, **k):
        pass

    def setCast(self, *a, **k):
        pass

    def setIsFolder(self, v):
        self._props['isfolder'] = v

    def setDateTime(self, *a):
        pass

    def isSelected(self):
        return False

    def select(self, v):
        pass

    def __getattr__(self, name):
        # Newer or rarely used ListItem features: accepted and ignored instead of crashing.
        if name.startswith('_'):
            raise AttributeError(name)
        return lambda *a, **k: None


class Dialog:
    def select(self, heading, items, autoclose=0, preselect=-1, useDetails=False):
        if not items:
            return -1
        if len(items) == 1:
            return 0
        ans = next_answer('select', heading, items)
        try:
            return int(ans)
        except (TypeError, ValueError):
            return -1

    def contextmenu(self, items):
        return self.select('', items)

    def multiselect(self, heading, options, autoclose=0, preselect=None, useDetails=False):
        ans = next_answer('multiselect', heading, options)
        if ans is None or ans == -1:
            return None
        return [int(x) for x in (ans if isinstance(ans, list) else [ans])]

    def yesno(self, heading, message='', nolabel='', yeslabel='', autoclose=0, defaultbutton=0, *a, **k):
        # Age checks and "are you sure" questions: yes.
        return True

    def yesnocustom(self, *a, **k):
        return 1

    def ok(self, heading, message='', *a, **k):
        state['notes'].append(clean(message or heading))
        return True

    def notification(self, heading, message='', icon='', time=5000, sound=True):
        state['notes'].append(clean(message or heading))

    def textviewer(self, heading, text, usemono=False):
        state['notes'].append(clean(heading))

    def info(self, item):
        return True

    def input(self, heading, defaultt='', type=INPUT_ALPHANUM, option=0, autoclose=0):
        ans = next_answer('keyboard', heading, default=defaultt)
        return '' if ans is None else str(ans)

    def numeric(self, type, heading, defaultt='', bHiddenInput=False):
        ans = next_answer('keyboard', heading, default=defaultt)
        return '' if ans is None else str(ans)

    def browse(self, *a, **k):
        return ''

    browseSingle = browse
    browseMultiple = browse

    def colorpicker(self, *a, **k):
        return ''


class DialogProgress:
    def create(self, heading, message=''):
        pass

    def update(self, percent, message='', *a):
        pass

    def iscanceled(self):
        return False

    def close(self):
        pass


class DialogProgressBG(DialogProgress):
    def isFinished(self):
        return True


class DialogBusy:
    def create(self):
        pass

    def close(self):
        pass

    def update(self, p):
        pass

    def iscanceled(self):
        return False


_props = {}


class Window:
    def __init__(self, existingWindowId=-1):
        self._id = existingWindowId

    def getProperty(self, k):
        return _props.get(str(k).lower(), '')

    def setProperty(self, k, v):
        _props[str(k).lower()] = v

    def clearProperty(self, k):
        _props.pop(str(k).lower(), None)

    def clearProperties(self):
        _props.clear()

    def show(self):
        pass

    def close(self):
        pass

    def doModal(self):
        pass

    def getFocusId(self):
        return 0

    def getControl(self, i):
        return Control()

    def addControl(self, c):
        pass

    def addControls(self, c):
        pass

    def removeControl(self, c):
        pass

    def setFocus(self, c):
        pass

    def setFocusId(self, i):
        pass

    def getWidth(self):
        return 1920

    def getHeight(self):
        return 1080


class WindowDialog(Window):
    pass


class WindowXML(Window):
    def __init__(self, *a, **k):
        Window.__init__(self)


class WindowXMLDialog(WindowXML):
    pass


class Control:
    def __init__(self, *a, **k):
        pass

    def __getattr__(self, name):
        return lambda *a, **k: None


ControlLabel = ControlButton = ControlImage = ControlList = ControlTextBox = ControlFadeLabel = Control
ControlEdit = ControlGroup = ControlRadioButton = ControlSlider = ControlProgress = ControlSpin = Control


class Action:
    def getId(self):
        return 0

    def getButtonCode(self):
        return 0


def getCurrentWindowId():
    return 10025


def getCurrentWindowDialogId():
    return 9999


def getScreenHeight():
    return 1080


def getScreenWidth():
    return 1920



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
