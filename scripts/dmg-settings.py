# dmgbuild settings, used by `make dmg`.
import os.path

app = defines["app"]  # noqa: F821
appname = os.path.basename(app)

format = "ULFO"
filesystem = "APFS"
size = None

files = [app]
symlinks = {"Applications": "/Applications"}
icon = app + "/Contents/Resources/AppIcon.icns"

background = defines["background"]  # noqa: F821
window_rect = ((200, 120), (640, 400))
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
icon_size = 112
text_size = 13
icon_locations = {appname: (170, 180), "Applications": (470, 180)}
