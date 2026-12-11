#pragma once

#include <SDL_messagebox.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

bool xsystem35_windows_message_box(const SDL_MessageBoxData *data, int *button);
/* -1 falls back to the embedded VM prompt, 0 cancels, 1 accepts. */
int xsystem35_windows_prompt_text(const char *title, const char *initial, int maximum,
                                  char *output, size_t capacity);
int xsystem35_windows_prompt_number(const char *title, int initial, int minimum,
                                    int maximum, int *output);

#ifdef __cplusplus
}
#endif
