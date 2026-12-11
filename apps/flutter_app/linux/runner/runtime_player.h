#ifndef AETHER_LINUX_RUNTIME_PLAYER_H_
#define AETHER_LINUX_RUNTIME_PLAYER_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <cstdint>
#include <vector>

FlTexture* create_runtime_pixel_texture();
void update_runtime_pixel_texture(FlTexture* texture, uint32_t width, uint32_t height,
                                  std::vector<uint8_t> bytes);

// The GTK runner owns a single game or Flash player per window.
bool claim_linux_player(GtkWindow* window, gpointer player);
void release_linux_player(GtkWindow* window, gpointer player);

void register_runtime_player(GtkWindow* window, FlEngine* engine, bool renpy);

#endif
