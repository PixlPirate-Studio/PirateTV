"""PirateTV's pretend version of Kodi's xbmcplugin module: collects the menu the add-on builds."""
from _kodi import state, clean


def addDirectoryItem(handle, url, listitem, isFolder=False, totalItems=0):
    li = listitem
    playable = str(li.getProperty('IsPlayable')).lower() == 'true'
    info = li._info
    state['items'].append({
        'label': clean(li.getLabel()),
        'label2': clean(li.getLabel2() or ''),
        'url': url,
        'folder': bool(isFolder),
        'playable': playable,
        'art': dict(li._art),
        'plot': clean(str(info.get('plot') or info.get('plotoutline') or '')),
        'duration': info.get('duration') or '',
        'context': [[clean(c[0]), c[1]] for c in li._cm if isinstance(c, (list, tuple)) and len(c) == 2][:12],
    })
    return True


def addDirectoryItems(handle, items, totalItems=0):
    for it in items:
        addDirectoryItem(handle, it[0], it[1], it[2] if len(it) > 2 else False)
    return True


def endOfDirectory(handle, succeeded=True, updateListing=False, cacheToDisc=True):
    state['ended'] = True


def setResolvedUrl(handle, succeeded, listitem):
    if succeeded and listitem is not None and listitem.getPath():
        from xbmcgui import resolved_from
        state['resolved'] = resolved_from(listitem.getPath(), listitem)


def setContent(handle, content):
    pass


def setPluginCategory(handle, category):
    state['category'] = clean(category)


def setPluginFanart(handle, image=None, color1=None, color2=None, color3=None):
    pass


def setProperty(handle, key, value):
    pass


def addSortMethod(handle, sortMethod, labelMask='', label2Mask=''):
    pass


def getSetting(handle, key):
    import xbmcaddon
    return xbmcaddon.Addon().getSetting(key)


def __getattr__(name):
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
