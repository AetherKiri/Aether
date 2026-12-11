#pragma once

#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>

#include <string>
#include <vector>

namespace aether::godot_host {

godot::Dictionary InspectGame(const godot::String &path, const godot::String &probe_root);
godot::String InspectSpecialGame(const godot::String &path, const godot::String &runtime);
godot::Dictionary ResolveAdvhdExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveArtemisExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveBgiExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveCatSystem2ExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveCmvsExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveNexasSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveN2SystemSaveBank(const godot::String &game, const godot::String &user_root);
bool IsN2SystemSaveFile(const godot::String &relative);
godot::Dictionary ResolveOnsExportSaveBank(const godot::String &game, const godot::String &user_root);
#if defined(AETHERINTERNAL_HAS_SYSTEMC)
godot::Dictionary ResolveSystemCExportSaveBank(const godot::String &game, const godot::String &user_root,
                                               const godot::String &encoding);
#endif
godot::Dictionary ResolveYurisExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveRenpyExportSaveBank(const godot::String &game, const godot::String &user_root);
godot::Dictionary ResolveSoftPalLegacySaveBank(const godot::String &game, const godot::String &user_root);
godot::String ResolveSaveRuntime(const godot::String &library_runtime, const godot::String &launch_entry);
godot::Dictionary ResolveAutomaticSaveSyncRoute(const godot::String &game_root, const godot::String &runtime,
                                                const godot::String &launch_entry, const godot::String &engine_option);

godot::Dictionary ResolveGameLaunch(const godot::Dictionary &request,
                                    const std::vector<std::string> &native_sessions,
                                    const godot::Callable &legacy_inspect,
                                    const godot::Callable &legacy_special_entry);

} // namespace aether::godot_host
