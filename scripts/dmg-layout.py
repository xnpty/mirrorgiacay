# Copyright © 2026 xnpty
# Configuration read by dmgbuild. Only these two items are visible at the root.
from pathlib import Path

app = Path(defines["app"])
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/AppIcon.icns")
background = defines["background"]
format = "UDZO"
compression_level = 9
filesystem = "HFS+"
window_rect = ((160, 130), (680, 408))
default_view = "icon-view"
icon_locations = {app.name: (168, 210), "Applications": (512, 210)}
icon_size = 120
text_size = 13
# Keep bundle metadata intact after signing. Setting the extension flag
# writes a FinderInfo attribute that fails strict signature verification.
show_icon_preview = False
show_item_info = False
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_sidebar = False
