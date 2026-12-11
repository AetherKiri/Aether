#pragma once

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

bool register_renpy_player(GtkWindow* window, GtkOverlay* overlay, FlEngine* engine);
