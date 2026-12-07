"""PirateTV's pretend version of Kodi's xbmc module."""
import os, sys, time, re
from _kodi import state, special, next_answer, clean

LOGDEBUG, LOGINFO, LOGNOTICE, LOGWARNING, LOGERROR, LOGSEVERE, LOGFATAL, LOGNONE = 0, 1, 2, 3, 4, 5, 6, 7
PLAYLIST_MUSIC, PLAYLIST_VIDEO = 0, 1
ISO_639_1, ISO_639_2, ENGLISH_NAME = 0, 1, 2
TRAY_OPEN, DRIVE_NOT_READY, TRAY_CLOSED_NO_MEDIA, TRAY_CLOSED_MEDIA_PRESENT = 16, 1, 64, 96
SERVER_WEBSERVER = 1
__version__ = '3.0.1'
abortRequested = False


def log(msg, level=LOGDEBUG):
    if level >= LOGWARNING or os.environ.get('KODI_DEBUG'):
        sys.stderr.write('[kodi] %s\n' % (msg,))


def sleep(ms):
    time.sleep(max(0, ms) / 1000.0)


def translatePath(path):
    return special(path)


def executebuiltin(cmd, wait=False):
    m = re.match(r'\s*Container\.Update\(\s*"?([^",)]+)"?(?:\s*,\s*replace)?\s*\)', cmd, re.I)
    if m:
        state['redirect'] = m.group(1)
        return
    if re.match(r'\s*Container\.Refresh', cmd, re.I):
        state['refresh'] = True
        return
    m = re.match(r'\s*Notification\((.*)\)', cmd, re.I)
    if m:
        state['notes'].append(clean(m.group(1).split(',')[1] if ',' in m.group(1) else m.group(1)))
        return
    m = re.match(r'\s*(?:PlayMedia|RunPlugin|ActivateWindow\(\s*\d+\s*,)\(?\s*"?(plugin://[^",)]+)', cmd, re.I)
    if m and not state['redirect']:
        state['redirect'] = m.group(1)


def executeJSONRPC(req):
    return '{"id":1,"jsonrpc":"2.0","result":{}}'


INFO = {
    'system.buildversion': '21.2 (21.2.0) Git:20241012-PirateTV',
    'system.builddate': '2024-10-12',
    'system.osversioninfo': 'Linux',
    'system.platform.linux': 'true',
    'system.language': 'English',
    'system.currentwindow': 'Videos',
}


def getInfoLabel(label):
    l = label.lower()
    ctx = state['context']
    if l.startswith('listitem.') or l.startswith('container().listitem.'):
        k = l.split('listitem.')[-1]
        return {'thumb': ctx.get('thumb', ''), 'icon': ctx.get('thumb', ''), 'art(thumb)': ctx.get('thumb', ''),
                'plot': ctx.get('plot', ''), 'label': ctx.get('label', ''), 'title': ctx.get('label', ''),
                'path': state['url'], 'filenameandpath': state['url'], 'folderpath': state['url']}.get(k, '')
    if l == 'container.folderpath':
        return state['url']
    return INFO.get(l, '')


getInfoImage = getInfoLabel


def getCondVisibility(cond):
    c = cond.lower().strip()
    if c in ('system.platform.linux', 'system.hasaddon(inputstream.adaptive)'):
        return False if 'inputstream' in c else True
    m = re.match(r'system\.hasaddon\((.+)\)', c)
    if m:
        from _kodi import addon_dir
        return os.path.isdir(addon_dir(m.group(1)))
    return False


def getSkinDir():
    return 'skin.estuary'


def getLanguage(format=ENGLISH_NAME, region=False):
    return {ISO_639_1: 'en', ISO_639_2: 'eng'}.get(format, 'English')


def convertLanguage(language, format):
    return language


def getRegion(id):
    return {'dateshort': '%m/%d/%Y', 'datelong': '%A, %B %d, %Y', 'time': '%I:%M:%S %p'}.get(id, '')


def getUserAgent():
    return 'Kodi/21.2 (X11; Linux x86_64) App_Bitness/64 Version/21.2-PirateTV'


def makeLegalFilename(name):
    return re.sub(r'[<>:"|?*]', '', name)


def validatePath(path):
    return path


def getFreeMem():
    return 1024


def getGlobalIdleTime():
    return 0


def getCacheThumbName(path):
    return '%08x.tbn' % (hash(path) & 0xffffffff)


def getCleanMovieTitle(path, usefoldername=False):
    return (os.path.basename(path), '')


def audioSuspend():
    pass


def audioResume():
    pass


def enableNavSounds(yes):
    pass


def playSFX(f, useCached=True):
    pass


def stopSFX():
    pass


def shutdown():
    pass


def restart():
    pass


def getIPAddress():
    return '127.0.0.1'


class Keyboard:
    def __init__(self, default='', heading='', hidden=False):
        self._text, self._heading, self._ok = default, heading, False

    def doModal(self, autoclose=0):
        ans = next_answer('keyboard', self._heading or 'Search', default=self._text)
        if ans is None or ans is False:
            self._ok = False
        else:
            self._text, self._ok = str(ans), True

    def setDefault(self, t=''):
        self._text = t

    def setHeading(self, h):
        self._heading = h

    def setHiddenInput(self, h=False):
        pass

    def getText(self):
        return self._text

    def isConfirmed(self):
        return self._ok


class InfoTagVideo:
    def __init__(self, store=None):
        self._d = store if store is not None else {}

    def __getattr__(self, name):
        if name.startswith('_'):
            raise AttributeError(name)
        if name.startswith('set'):
            key = name[3:].lower()
            return lambda *a, **k: self._d.__setitem__(key, a[0] if a else None)
        if name.startswith('get'):
            key = name[3:].lower()
            return lambda *a, **k: self._d.get(key, '')
        # addVideoStream, addSeason, addAvailableArtwork… : accepted and ignored.
        return lambda *a, **k: None


InfoTagMusic = InfoTagVideo
InfoTagPicture = InfoTagVideo
InfoTagGame = InfoTagVideo


class VideoStreamDetail:
    def __init__(self, *a, **k):
        self.kw = k


class AudioStreamDetail(VideoStreamDetail):
    pass


class SubtitleStreamDetail(VideoStreamDetail):
    pass


class Actor:
    def __init__(self, name='', role='', order=-1, thumbnail=''):
        self.name, self.role, self.thumbnail = name, role, thumbnail


class Player:
    def __init__(self, *a, **k):
        pass

    def play(self, item=None, listitem=None, windowed=False, startpos=-1):
        url = item if isinstance(item, str) else (item.getPath() if hasattr(item, 'getPath') else '')
        if isinstance(item, PlayList) and item._items:
            url = item._items[0][0]
            listitem = item._items[0][1]
        if url:
            from xbmcgui import resolved_from
            state['resolved'] = resolved_from(url, listitem)

    def isPlaying(self):
        return False

    isPlayingVideo = isPlaying
    isPlayingAudio = isPlaying

    def getPlayingFile(self):
        return state['resolved']['url'] if state['resolved'] else ''

    def getTime(self):
        return 0.0

    def getTotalTime(self):
        return 0.0

    def stop(self):
        pass

    def pause(self):
        pass

    def seekTime(self, t):
        pass

    def setSubtitles(self, s):
        pass

    def showSubtitles(self, v):
        pass

    def getVideoInfoTag(self):
        return InfoTagVideo()

    def getAvailableSubtitleStreams(self):
        return []


class PlayList:
    def __init__(self, kind=PLAYLIST_VIDEO):
        self._items = []

    def add(self, url, listitem=None, index=-1):
        self._items.append((url, listitem))

    def clear(self):
        self._items = []

    def size(self):
        return len(self._items)

    def __len__(self):
        return len(self._items)

    def getposition(self):
        return 0

    def shuffle(self):
        pass

    def unshuffle(self):
        pass

    def getPlayListId(self):
        return PLAYLIST_VIDEO


class Monitor:
    def __init__(self, *a, **k):
        pass

    def abortRequested(self):
        return False

    def waitForAbort(self, timeout=0):
        if timeout:
            time.sleep(min(timeout, 2))
        return False

    def onSettingsChanged(self):
        pass


class RenderCapture:
    pass


def getSupportedMedia(media):
    # Kodi's list of file types it can play, by kind.
    return {
        'video': '.mp4|.mkv|.avi|.mov|.m4v|.ts|.m2ts|.webm|.flv|.wmv|.mpg|.mpeg|.m3u8|.strm',
        'music': '.mp3|.m4a|.aac|.flac|.ogg|.opus|.wav|.wma',
        'picture': '.jpg|.jpeg|.png|.gif|.bmp|.webp',
    }.get(media, '')


def getLocalizedString(id):
    return ''


def getInfoImage(label):
    return ''


def getDVDState():
    return 1


def startServer(typ, bStart, bWait=False):
    return True


def __getattr__(name):
    # Anything else Kodi has that PirateTV doesn't: a harmless stand-in instead of a crash.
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
