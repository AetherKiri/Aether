#pragma once

#include <cstddef>
#include <cstdint>

using MajiroFontVisitor = void (*)(void *, const uint8_t *, size_t);
using MajiroFontArchive = void (*)(const char *, void *, MajiroFontVisitor);

void ReadMajiroFontArchive(const char *path, void *user, MajiroFontVisitor visit) noexcept;
