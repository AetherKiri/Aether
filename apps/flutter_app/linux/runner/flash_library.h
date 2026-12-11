#ifndef AETHER_FLUTTER_LINUX_FLASH_LIBRARY_H_
#define AETHER_FLUTTER_LINUX_FLASH_LIBRARY_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

void register_flash_library(GtkWindow* window, FlEngine* engine);

#endif  // AETHER_FLUTTER_LINUX_FLASH_LIBRARY_H_
