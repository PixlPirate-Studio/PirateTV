"""Stand-in for the old 'cloudflare' helper that older add-ons (like Whitecream) imported.
Fetches pages the way a browser would, getting past Cloudflare's check when it can."""
try:
    import cloudscraper
    _s = cloudscraper.create_scraper()
except Exception:  # noqa
    import requests
    _s = requests.Session()


def request(url, *a, **k):
    headers = k.get('headers') or {}
    return _s.get(url, headers=headers, timeout=30).text


def solve(url, cj=None, user_agent=None, *a, **k):
    headers = {'User-Agent': user_agent} if user_agent else {}
    r = _s.get(url, headers=headers, timeout=30)
    if cj is not None:
        try:
            for c in _s.cookies:
                cj.set_cookie(c)
        except Exception:
            pass
    return r.text


def createCookie(url, cj=None, agent=None):
    solve(url, cj, agent)
    return ''
