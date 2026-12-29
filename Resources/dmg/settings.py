# How the disk image looks when it opens.
files = [defines["app"]]  # noqa: F821
symlinks = {"Applications": "/Applications"}
icon_locations = {"Avela.app": (160, 186), "Applications": (480, 186)}
background = defines["background"]  # noqa: F821
window_rect = ((240, 240), (640, 400))
default_view = "icon-view"
show_icon_preview = False
show_status_bar = show_tab_view = show_toolbar = show_pathbar = show_sidebar = False
icon_size = 112
text_size = 13
format = "UDZO"
