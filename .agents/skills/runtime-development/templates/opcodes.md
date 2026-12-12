# Opcode investigation

Keep separate entries for engine versions with different instruction layouts.

- Engine revision, script identifier, offset and opcode —
- Encoding, operand widths, signedness and next instruction boundary —
- Decode evidence and confidence —
- State before execution, including relevant variables and stack —
- Expected effects on state, control flow, waits and scene or audio —
- Execution evidence and confidence —
- Actual state after the step and first mismatch —
- Unresolved alternatives and smallest distinguishing test —

Leave unsupported effects unknown. For a suspected wait, test whether
execution resumes on elapsed time, input or an explicit completion event.
