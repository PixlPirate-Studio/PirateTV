"""PirateTV plays streams itself, so Kodi's InputStream Adaptive is never used."""


class Helper:
    inputstream_addon = 'inputstream.adaptive'

    def __init__(self, protocol=None, drm=None):
        self.protocol = protocol

    def check_inputstream(self):
        return False

    def install_widevine(self):
        return False
