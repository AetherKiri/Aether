#pragma once

extern "C" {
#include "system4/ain.h"
#include "system4/instructions.h"
}
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <vector>

namespace aether::tests::system4 {

using Bytes = std::vector<uint8_t>;

inline void Int(Bytes &bytes, int32_t value) {
    for(int i = 0; i < 4; ++i)
        bytes.push_back(uint32_t(value) >> (8 * i));
}

inline void Text(Bytes &bytes, const char *value) {
    while(*value)
        bytes.push_back(*value++);
}

inline void Name(Bytes &bytes, const char *value) {
    Text(bytes, value);
    bytes.push_back(0);
}

inline void Instruction(Bytes &bytes, enum opcode op, int32_t argument) {
    bytes.push_back(op & 0xff);
    bytes.push_back(op >> 8);
    Int(bytes, argument);
}

inline void WriteLifecycleFixture(const std::filesystem::path &game, int exit_code,
                                  bool returns, bool fatal, int dialog_answer = -1) {
    Bytes code;
    Instruction(code, FUNC, 0);
    // Both startup calls must work without a standalone Android SDLActivity.
    Instruction(code, CALLSYS, SYS_PEEK);
    Instruction(code, PUSH, 1);
    Instruction(code, CALLHLL, 0); // SystemService.ShowWaitMessage(true)
    Int(code, 0);
    if(dialog_answer >= 0) {
        Instruction(code, S_PUSH, 0);
        Instruction(code, CALLSYS, SYS_MSGBOX_OK_CANCEL);
        Instruction(code, PUSH, dialog_answer);
        code.push_back(EQUALE);
        code.push_back(0);
        // Skip the invalid syscall only when the script receives the exact response.
        Instruction(code, IFNZ, static_cast<int32_t>(code.size() + 12));
        Instruction(code, CALLSYS, 0xffff);
    }
    Instruction(code, PUSH, exit_code);
    if(fatal)
        Instruction(code, CALLSYS, 0xffff); // A genuine VM error.
    else if(returns) {
        code.push_back(RETURN);
        code.push_back(0);
    } else
        Instruction(code, CALLSYS, SYS_EXIT);

    Bytes bytes;
    Text(bytes, "VERS");
    Int(bytes, 6);
    Text(bytes, "CODE");
    Int(bytes, code.size());
    bytes.insert(bytes.end(), code.begin(), code.end());
    Text(bytes, "FUNC");
    Int(bytes, 1);
    Int(bytes, 6); // main starts after its FUNC instruction.
    Name(bytes, "main");
    Int(bytes, 0); // is_label
    Int(bytes, AIN_INT);
    Int(bytes, -1); // return struct
    Int(bytes, 0); // args
    Int(bytes, 0); // variables
    Int(bytes, 0); // crc
    Text(bytes, "MAIN");
    Int(bytes, 0);
    for(const char *tag :
        { "GLOB", "GSET", "STRT", "MSG0", "SWI0", "FNAM" }) {
        Text(bytes, tag);
        Int(bytes, 0);
    }
    Text(bytes, "STR0");
    Int(bytes, 1);
    Name(bytes, "Exit? &+%");
    Text(bytes, "HLL0");
    Int(bytes, 1);
    Name(bytes, "SystemService");
    Int(bytes, 1);
    Name(bytes, "ShowWaitMessage");
    Int(bytes, AIN_VOID);
    Int(bytes, 1);
    Name(bytes, "show");
    Int(bytes, AIN_BOOL);
    Text(bytes, "MSGF");
    Int(bytes, -1);
    ain_decrypt(bytes.data(), bytes.size()); // Symmetric AIN encryption.
    std::ofstream output(game / "lifecycle.ain", std::ios::binary);
    output.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    if(!output) throw std::runtime_error("Could not write the synthetic script");
}

} // namespace aether::tests::system4
