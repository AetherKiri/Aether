#pragma once

#include <flutter/flutter_engine.h>
#include <windows.h>

#include <memory>

class RuntimePlayer {
 public:
  RuntimePlayer(HWND window, flutter::FlutterEngine& engine);
  ~RuntimePlayer();

  bool HandleTimer(WPARAM timer_id);

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};
