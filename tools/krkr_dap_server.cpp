#include "krkr_dap_server.h"

#include "DebugIntf.h"
#include "ScriptMgnIntf.h"
#include "StorageIntf.h"
#include "tjs.h"
#include "tjsDebug.h"
#include "tjsError.h"
#include "tjsHostDebug.h"
#include "tjsInterCodeGen.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_set>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#pragma comment(lib, "Ws2_32.lib")
using socket_t = SOCKET;
static constexpr socket_t kInvalidSocket = INVALID_SOCKET;
static void close_socket(socket_t s) { if (s != kInvalidSocket) closesocket(s); }
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
using socket_t = int;
static constexpr socket_t kInvalidSocket = -1;
static void close_socket(socket_t s) { if (s != kInvalidSocket) ::close(s); }
#endif

namespace {

thread_local bool g_dap_evaluation_active = false;

class DapEvaluationGuard final {
public:
    DapEvaluationGuard() { g_dap_evaluation_active = true; }
    ~DapEvaluationGuard() { g_dap_evaluation_active = false; }
};

class EvalContextDispatch final : public TJS::tTJSDispatch {
public:
    std::vector<std::pair<std::u16string, tTJSVariant>> locals;
    iTJSDispatch2* this_obj = nullptr; // borrowed

    tjs_error PropGet(
        tjs_uint32 flag, const tjs_char* membername, tjs_uint32* hint,
        tTJSVariant* result, iTJSDispatch2* /*objthis*/) override {
        if (!membername) return TJS_E_NOTIMPL;
        for (const auto& entry : locals) {
            if (entry.first == membername) {
                if (result) *result = entry.second;
                return TJS_S_OK;
            }
        }
        if (this_obj) {
            const tjs_error hr =
                this_obj->PropGet(flag, membername, hint, result, this_obj);
            if (hr != TJS_E_MEMBERNOTFOUND) return hr;
        }
        return TJS_E_MEMBERNOTFOUND;
    }
};

struct EnumMembersCallback final : public TJS::tTJSDispatch {
    std::vector<TJS::TJSDebuggerVar>* out = nullptr;

    tjs_error FuncCall(
        tjs_uint32 /*flag*/, const tjs_char* /*membername*/,
        tjs_uint32* /*hint*/, tTJSVariant* result, tjs_int numparams,
        tTJSVariant** param, iTJSDispatch2* /*objthis*/) override {
        if (numparams < 3) return TJS_E_BADPARAMCOUNT;
        const auto flags =
            static_cast<tjs_uint32>(static_cast<tjs_int>(*param[1]));
        if (flags & TJS_HIDDENMEMBER) {
            if (result) *result = static_cast<tjs_int>(1);
            return TJS_S_OK;
        }
        if (out) {
            TJS::TJSDebuggerVar var;
            var.name = ttstr(*param[0]).c_str();
            var.value = *param[2];
            out->push_back(std::move(var));
        }
        if (result) *result = static_cast<tjs_int>(1);
        return TJS_S_OK;
    }
};

EvalContextDispatch* BuildEvalContext(TJS::tTJSInterCodeContext* frame_ctx) {
    if (!frame_ctx) return nullptr;
    auto* dispatch = new EvalContextDispatch();
    tTJSVariant* ra = frame_ctx->GetDebuggerRegisterArea();
    if (ra) {
        std::vector<TJS::TJSDebuggerVar> locals;
        TJS::TJSDebuggerGetLocalVariables(
            frame_ctx->GetDebuggerScopeKey(), ra, locals);
        dispatch->locals.reserve(locals.size());
        for (auto& var : locals) {
            dispatch->locals.emplace_back(std::move(var.name),
                                          std::move(var.value));
        }
        tTJSVariant& this_var = TJS_GET_VM_REG(ra, TJS_TO_VM_REG_ADDR(-1));
        if (this_var.Type() == tvtObject) {
            dispatch->this_obj = this_var.AsObjectNoAddRef();
        }
    }
    return dispatch;
}

std::string U16ToUtf8(const std::u16string& value) {
    return ttstr(value.c_str()).AsStdString();
}

std::string ResolveSourcePathUtf8(const std::u16string& raw_filename) {
    if (raw_filename.empty()) return {};
    try {
        const ttstr canonical =
            TVPNormalizeStorageName(ttstr(raw_filename.c_str()));
        const ttstr os_path = TVPGetLocallyAccessibleName(canonical);
        if (!os_path.IsEmpty()) return os_path.AsStdString();
    } catch (...) {
    }
    return U16ToUtf8(raw_filename);
}

} // namespace

class KrkrDapServer::Impl {
    using Json = nlohmann::json;

    struct OwnerTask {
        std::function<Json()> fn;
        Json result;
        std::string error;
        bool ok = true;
        bool done = false;
    };

    struct FrameInfo {
        TJS::tTJSInterCodeContext* ctx = nullptr;
        std::u16string filename;
        std::u16string funcname;
        int line = 0;
    };

    struct VarRefEntry {
        enum class Kind { ObjectProps, FrameLocals, FrameThis, FrameGlobals };
        Kind kind = Kind::ObjectProps;
        tTJSVariant value;
        TJS::tTJSInterCodeContext* ctx = nullptr;
    };

    enum class StepMode { None, Into, Over, Out };

    struct Breakpoint {
        std::string path;
        int line = 0;
        std::string condition;
        std::string logMessage;
    };

public:
    explicit Impl(uint16_t requestedPort,
                  std::function<std::string(const std::string&)> evaluator)
        : evaluator_(std::move(evaluator)) {
#ifdef _WIN32
        WSADATA data{};
        if (WSAStartup(MAKEWORD(2, 2), &data) != 0)
            throw std::runtime_error("DAP WSAStartup failed");
        winsockStarted_ = true;
#endif
        listener_ = ::socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (listener_ == kInvalidSocket)
            throw std::runtime_error("DAP socket creation failed");
        int reuse = 1;
        setsockopt(listener_, SOL_SOCKET, SO_REUSEADDR,
#ifdef _WIN32
                   reinterpret_cast<const char*>(&reuse), sizeof(reuse)
#else
                   &reuse, sizeof(reuse)
#endif
        );
        sockaddr_in address{};
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.sin_port = htons(requestedPort);
        if (::bind(listener_, reinterpret_cast<sockaddr*>(&address),
                   sizeof(address)) != 0 ||
            ::listen(listener_, 1) != 0) {
            close_socket(listener_);
            listener_ = kInvalidSocket;
            shutdownWinsock();
            throw std::runtime_error("DAP loopback bind/listen failed");
        }
        sockaddr_in bound{};
#ifdef _WIN32
        int boundSize = sizeof(bound);
#else
        socklen_t boundSize = sizeof(bound);
#endif
        if (getsockname(listener_, reinterpret_cast<sockaddr*>(&bound),
                        &boundSize) != 0) {
            close_socket(listener_);
            listener_ = kInvalidSocket;
            shutdownWinsock();
            throw std::runtime_error("DAP getsockname failed");
        }
        port_ = ntohs(bound.sin_port);
        TJS::TJSAddRefStackTracer();
        TJS::TJSSetHostDebugEventHook(&Impl::eventHook, this);
        serverThread_ = std::thread([this] { serve(); });
    }

    ~Impl() {
        {
            std::lock_guard<std::mutex> lock(stateMutex_);
            stopping_ = true;
            paused_ = false;
            stateCv_.notify_all();
        }
        TJS::TJSClearHostDebugEventHook();
        if (listener_ != kInvalidSocket) {
#ifdef _WIN32
            shutdown(listener_, SD_BOTH);
#else
            shutdown(listener_, SHUT_RDWR);
#endif
            close_socket(listener_);
            listener_ = kInvalidSocket;
        }
        socket_t client = client_.exchange(kInvalidSocket);
        if (client != kInvalidSocket) {
#ifdef _WIN32
            shutdown(client, SD_BOTH);
#else
            shutdown(client, SHUT_RDWR);
#endif
            close_socket(client);
        }
        stateCv_.notify_all();
        if (serverThread_.joinable()) serverThread_.join();
        {
            std::unique_lock<std::mutex> lock(stateMutex_);
            callbackCv_.wait(lock, [this] { return activeCallbacks_ == 0; });
        }
        TJS::TJSReleaseStackTracer();
        shutdownWinsock();
    }

    uint16_t port() const { return port_; }

private:
    static void eventHook(TJS::TJSHostDebugEventType event_type,
                          const char* source, int line, const char* context,
                          unsigned depth, TJS::tTJSInterCodeContext* ctx,
                          const tTJSVariant* exception_value,
                          const char* exception_message, void* data) {
        if (g_dap_evaluation_active) return;
        auto* self = static_cast<Impl*>(data);
        {
            std::lock_guard<std::mutex> lock(self->stateMutex_);
            ++self->activeCallbacks_;
        }
        try {
            self->onEvent(event_type, source ? source : "", line,
                          context ? context : "", depth, ctx, exception_value,
                          exception_message ? exception_message : "");
        } catch (...) {
        }
        {
            std::lock_guard<std::mutex> lock(self->stateMutex_);
            --self->activeCallbacks_;
            self->callbackCv_.notify_all();
        }
    }

    void onEvent(TJS::TJSHostDebugEventType event_type,
                 const std::string& source, int line,
                 const std::string& context, unsigned depth,
                 TJS::tTJSInterCodeContext* ctx,
                 const tTJSVariant* exception_value,
                 const std::string& exception_message) {
        bool should_stop = false;
        std::string reason;
        std::string log_output;
        bool emit_log = false;

        {
            std::unique_lock<std::mutex> lock(stateMutex_);
            if (stopping_ || clientGone_) return;
            if (!configured_) {
                if (client_.load() == kInvalidSocket) return;
                stateCv_.wait(lock, [this] {
                    return configured_ || stopping_ || clientGone_;
                });
                if (stopping_ || clientGone_) return;
            }

            currentSource_ = source;
            currentLine_ = line;
            currentContext_ = context;
            currentDepth_ = depth;
            currentContextPtr_ = ctx;

            if (event_type == TJS::TJSHostDebugEventType::Break) {
                should_stop = true;
                reason = "breakpoint";
            } else if (event_type == TJS::TJSHostDebugEventType::Exception) {
                if (!breakOnUncaughtException_) return;
                lastExceptionId_ = "TJSException";
                if (!exception_message.empty()) {
                    lastExceptionDescription_ = exception_message;
                } else if (exception_value != nullptr) {
                    lock.unlock();
                    std::string desc;
                    try {
                        DapEvaluationGuard guard;
                        desc = TVPPrettyPrint(*exception_value, 2, true)
                                   .AsStdString();
                    } catch (...) {
                        desc = "Unhandled TJS exception";
                    }
                    lock.lock();
                    lastExceptionDescription_ = std::move(desc);
                } else {
                    lastExceptionDescription_ = "Unhandled TJS exception";
                }
                should_stop = true;
                reason = "exception";
            } else {
                const std::string normalized = normalizePath(source);
                if (pauseRequested_) {
                    should_stop = true;
                    reason = "pause";
                    pauseRequested_ = false;
                } else if (stepMode_ == StepMode::Into) {
                    should_stop = true;
                    reason = "step";
                } else if (stepMode_ == StepMode::Over &&
                           depth <= stepDepth_) {
                    should_stop = true;
                    reason = "step";
                } else if (stepMode_ == StepMode::Out && depth < stepDepth_) {
                    should_stop = true;
                    reason = "step";
                } else {
                    for (const auto& bp : breakpoints_) {
                        if (bp.line != line ||
                            !pathsMatch(normalized, bp.path)) {
                            continue;
                        }
                        if (!bp.logMessage.empty()) {
                            const std::string msg = bp.logMessage;
                            lock.unlock();
                            log_output = evaluateLogPoint(msg, ctx);
                            lock.lock();
                            emit_log = true;
                            break;
                        }
                        if (!bp.condition.empty()) {
                            const std::string expr = bp.condition;
                            lock.unlock();
                            const bool matched = evaluateCondition(expr, ctx);
                            lock.lock();
                            if (!matched) break;
                        }
                        should_stop = true;
                        reason = "breakpoint";
                        break;
                    }
                }
            }

            if (emit_log) {
                lock.unlock();
                sendEvent("output",
                          {{"category", "console"},
                           {"output", log_output + "\n"}});
                return;
            }

            if (!should_stop) return;

            stepMode_ = StepMode::None;
            paused_ = true;
            clearVarRefsLocked();
            lock.unlock();
            sendStopped(reason);
            lock.lock();

            while (paused_ && !stopping_ && !clientGone_) {
                if (!tasks_.empty()) {
                    auto task = tasks_.front();
                    tasks_.pop_front();
                    lock.unlock();
                    try {
                        DapEvaluationGuard guard;
                        task->result = task->fn();
                        task->ok = true;
                    } catch (const TJS::eTJSError& e) {
                        task->ok = false;
                        task->error = e.GetMessage().AsStdString();
                    } catch (const std::exception& e) {
                        task->ok = false;
                        task->error = e.what();
                    } catch (...) {
                        task->ok = false;
                        task->error = "DAP owner task failed";
                    }
                    lock.lock();
                    task->done = true;
                    stateCv_.notify_all();
                } else {
                    stateCv_.wait(lock);
                }
            }
            // Clear state when resuming so stale context/frame pointers are not kept.
            clearVarRefsLocked();
            currentContextPtr_ = nullptr;
        }
    }

    static bool evaluateCondition(const std::string& expr,
                                  TJS::tTJSInterCodeContext* ctx) {
        DapEvaluationGuard guard;
        EvalContextDispatch* eval_ctx = BuildEvalContext(ctx);
        bool ok = false;
        try {
            tTJSVariant result;
            TVPExecuteExpression(ttstr(expr), eval_ctx, &result);
            ok = result.operator bool();
        } catch (...) {
            ok = false;
        }
        if (eval_ctx) eval_ctx->Release();
        return ok;
    }

    static std::string evaluateLogPoint(const std::string& message,
                                        TJS::tTJSInterCodeContext* ctx) {
        DapEvaluationGuard guard;
        EvalContextDispatch* eval_ctx = BuildEvalContext(ctx);
        std::string out;
        size_t i = 0;
        while (i < message.size()) {
            const size_t lb = message.find('{', i);
            if (lb == std::string::npos) {
                out.append(message, i, std::string::npos);
                break;
            }
            out.append(message, i, lb - i);
            const size_t rb = message.find('}', lb + 1);
            if (rb == std::string::npos) {
                out.append(message, lb, std::string::npos);
                break;
            }
            const std::string expr = message.substr(lb + 1, rb - lb - 1);
            try {
                tTJSVariant result;
                TVPExecuteExpression(ttstr(expr), eval_ctx, &result);
                out += TVPPrettyPrint(result, 1, true).AsStdString();
            } catch (...) {
                out += "(err)";
            }
            i = rb + 1;
        }
        if (eval_ctx) eval_ctx->Release();
        return out;
    }

    bool runOnPausedThread(std::function<Json()> fn, Json& out,
                           std::string& error_out) {
        auto task = std::make_shared<OwnerTask>();
        task->fn = std::move(fn);
        std::unique_lock<std::mutex> lock(stateMutex_);
        if (!paused_ || stopping_ || clientGone_) {
            error_out = "TJS thread is not paused";
            return false;
        }
        tasks_.push_back(task);
        stateCv_.notify_all();
        stateCv_.wait(lock, [&] {
            return task->done || stopping_ || clientGone_ || !paused_;
        });
        if (!task->done) {
            error_out = "debug session resumed or ended";
            return false;
        }
        if (!task->ok) {
            error_out = task->error;
            return false;
        }
        out = std::move(task->result);
        return true;
    }

    void clearVarRefsLocked() {
        varRefTable_.clear();
        currentFrames_.clear();
        nextVarRef_ = 1;
    }

    int64_t registerIfHasChildren(const tTJSVariant& v) {
        if (v.Type() != tvtObject || !v.AsObjectNoAddRef()) return 0;
        const int64_t ref = nextVarRef_++;
        VarRefEntry entry;
        entry.kind = VarRefEntry::Kind::ObjectProps;
        entry.value = v;
        varRefTable_[ref] = std::move(entry);
        return ref;
    }

    int64_t registerScope(VarRefEntry::Kind kind,
                          TJS::tTJSInterCodeContext* ctx) {
        if (kind != VarRefEntry::Kind::FrameGlobals && !ctx) return 0;
        const int64_t ref = nextVarRef_++;
        VarRefEntry entry;
        entry.kind = kind;
        entry.ctx = ctx;
        varRefTable_[ref] = std::move(entry);
        return ref;
    }

    Json makeVariableObject(const std::u16string& name, const tTJSVariant& v) {
        std::string value_utf8;
        try {
            value_utf8 = TVPPrettyPrint(v, 1, true).AsStdString();
        } catch (...) {
            value_utf8 = "(error)";
        }
        return Json{
            {"name", U16ToUtf8(name)},
            {"value", std::move(value_utf8)},
            {"variablesReference", registerIfHasChildren(v)},
        };
    }

    void populateFramesOnOwnerThread() {
        std::vector<TJS::TJSStackFrame> raw;
        TJS::TJSGetStackTraceFrames(raw);

        currentFrames_.clear();
        if (raw.empty() && currentContextPtr_) {
            FrameInfo info;
            info.ctx = currentContextPtr_;
            info.line = currentLine_ > 0 ? currentLine_ : 1;
            info.filename = ttstr(currentSource_).c_str();
            info.funcname =
                currentContext_.empty()
                    ? std::u16string(u"TJS")
                    : std::u16string(ttstr(currentContext_).c_str());
            currentFrames_.push_back(std::move(info));
            return;
        }

        currentFrames_.reserve(raw.size());
        for (auto& frame : raw) {
            FrameInfo info;
            info.ctx = frame.ctx;
            info.filename = std::move(frame.filename);
            info.funcname = std::move(frame.funcname);
            info.line = frame.line;
            currentFrames_.push_back(std::move(info));
        }

        if (!currentFrames_.empty()) {
            if (currentLine_ > 0) currentFrames_[0].line = currentLine_;
            if (!currentSource_.empty())
                currentFrames_[0].filename = ttstr(currentSource_).c_str();
            if (currentContextPtr_) currentFrames_[0].ctx = currentContextPtr_;
        }
    }

    Json buildStackTraceOnOwnerThread() {
        populateFramesOnOwnerThread();
        Json frames = Json::array();
        for (size_t i = 0; i < currentFrames_.size(); ++i) {
            const FrameInfo& fi = currentFrames_[i];
            Json frame{
                {"id", static_cast<int64_t>(i + 1)},
                {"name", fi.funcname.empty() ? "TJS" : U16ToUtf8(fi.funcname)},
                {"line", fi.line > 0 ? fi.line : 1},
                {"column", 1},
            };
            const std::string resolved = ResolveSourcePathUtf8(fi.filename);
            if (!resolved.empty()) {
                frame["source"] = {
                    {"name", basename(normalizePath(resolved))},
                    {"path", resolved},
                };
            }
            frames.push_back(std::move(frame));
        }
        return Json{
            {"stackFrames", frames},
            {"totalFrames", static_cast<int64_t>(frames.size())},
        };
    }

    Json buildScopesOnOwnerThread(int64_t frame_id) {
        if (currentFrames_.empty()) populateFramesOnOwnerThread();
        TJS::tTJSInterCodeContext* ctx = nullptr;
        if (frame_id >= 1 &&
            static_cast<size_t>(frame_id - 1) < currentFrames_.size()) {
            ctx = currentFrames_[static_cast<size_t>(frame_id - 1)].ctx;
        }
        Json scopes = Json::array();
        if (ctx) {
            scopes.push_back({
                {"name", "Locals"},
                {"variablesReference",
                 registerScope(VarRefEntry::Kind::FrameLocals, ctx)},
                {"expensive", false},
            });
            scopes.push_back({
                {"name", "this"},
                {"variablesReference",
                 registerScope(VarRefEntry::Kind::FrameThis, ctx)},
                {"expensive", false},
            });
        }
        scopes.push_back({
            {"name", "Globals"},
            {"variablesReference",
             registerScope(VarRefEntry::Kind::FrameGlobals, nullptr)},
            {"expensive", true},
        });
        return Json{{"scopes", std::move(scopes)}};
    }

    Json buildVariablesFromVariant(const tTJSVariant& v) {
        Json vars = Json::array();
        if (v.Type() != tvtObject) return vars;
        iTJSDispatch2* dsp = v.AsObjectNoAddRef();
        if (!dsp) return vars;

        if (dsp->IsInstanceOf(0, nullptr, nullptr, TJS_W("Array"), dsp) ==
            TJS_S_TRUE) {
            tTJSVariant cv;
            if (TJS_SUCCEEDED(
                    dsp->PropGet(0, TJS_W("count"), nullptr, &cv, dsp)) &&
                cv.Type() == tvtInteger) {
                const auto count = static_cast<tjs_int>(cv.AsInteger());
                const tjs_int limit = std::min<tjs_int>(count, 4096);
                for (tjs_int i = 0; i < limit; ++i) {
                    tTJSVariant elem;
                    if (TJS_FAILED(dsp->PropGetByNum(0, i, &elem, dsp)))
                        continue;
                    const std::string label = "[" + std::to_string(i) + "]";
                    vars.push_back(
                        makeVariableObject(ttstr(label).c_str(), elem));
                }
            }
            return vars;
        }

        std::vector<TJS::TJSDebuggerVar> entries;
        EnumMembersCallback cb;
        cb.out = &entries;
        tTJSVariantClosure clo(&cb, nullptr);
        try {
            dsp->EnumMembers(TJS_IGNOREPROP, &clo, dsp);
        } catch (...) {
            return vars;
        }
        for (const auto& e : entries) {
            try {
                vars.push_back(makeVariableObject(e.name, e.value));
            } catch (...) {
            }
        }
        return vars;
    }

    Json buildVariablesOnOwnerThread(int64_t ref) {
        const auto it = varRefTable_.find(ref);
        if (it == varRefTable_.end()) {
            throw std::runtime_error("unknown variablesReference");
        }
        const VarRefEntry entry = it->second;
        Json vars = Json::array();

        if (entry.kind == VarRefEntry::Kind::ObjectProps) {
            vars = buildVariablesFromVariant(entry.value);
        } else if (entry.kind == VarRefEntry::Kind::FrameLocals) {
            if (entry.ctx) {
                std::vector<TJS::TJSDebuggerVar> locals;
                TJS::TJSDebuggerGetLocalVariables(
                    entry.ctx->GetDebuggerScopeKey(),
                    entry.ctx->GetDebuggerRegisterArea(), locals);
                for (const auto& var : locals) {
                    vars.push_back(makeVariableObject(var.name, var.value));
                }
            }
        } else if (entry.kind == VarRefEntry::Kind::FrameThis) {
            if (entry.ctx) {
                std::vector<TJS::TJSDebuggerVar> entries;
                std::unordered_set<std::u16string> seen;
                TJS::TJSDebuggerGetClassVariables(
                    entry.ctx->GetSelfClassName().c_str(),
                    entry.ctx->GetDebuggerRegisterArea(),
                    entry.ctx->GetDebuggerDataArea(), entries);
                for (const auto& var : entries) {
                    seen.insert(var.name);
                    vars.push_back(makeVariableObject(var.name, var.value));
                }
                tTJSVariant* ra = entry.ctx->GetDebuggerRegisterArea();
                if (ra) {
                    tTJSVariant& this_var =
                        TJS_GET_VM_REG(ra, TJS_TO_VM_REG_ADDR(-1));
                    if (this_var.Type() == tvtObject &&
                        this_var.AsObjectNoAddRef()) {
                        iTJSDispatch2* this_obj = this_var.AsObjectNoAddRef();
                        std::vector<TJS::TJSDebuggerVar> dynamic_entries;
                        EnumMembersCallback cb;
                        cb.out = &dynamic_entries;
                        tTJSVariantClosure clo(&cb, nullptr);
                        try {
                            this_obj->EnumMembers(TJS_IGNOREPROP, &clo,
                                                  this_obj);
                        } catch (...) {
                        }
                        for (const auto& var : dynamic_entries) {
                            if (seen.insert(var.name).second) {
                                try {
                                    vars.push_back(makeVariableObject(
                                        var.name, var.value));
                                } catch (...) {
                                }
                            }
                        }
                    }
                }
            }
        } else if (entry.kind == VarRefEntry::Kind::FrameGlobals) {
            iTJSDispatch2* global = TVPGetScriptDispatch();
            if (global) {
                std::vector<TJS::TJSDebuggerVar> entries;
                EnumMembersCallback cb;
                cb.out = &entries;
                tTJSVariantClosure clo(&cb, nullptr);
                try {
                    global->EnumMembers(TJS_IGNOREPROP, &clo, global);
                } catch (...) {
                }
                for (const auto& var : entries) {
                    try {
                        vars.push_back(makeVariableObject(var.name, var.value));
                    } catch (...) {
                    }
                }
                global->Release();
            }
        }
        return Json{{"variables", std::move(vars)}};
    }

    Json evaluateOnOwnerThread(const std::string& expression, int64_t frame_id) {
        if (currentFrames_.empty()) populateFramesOnOwnerThread();
        TJS::tTJSInterCodeContext* ctx = currentContextPtr_;
        if (frame_id >= 1 &&
            static_cast<size_t>(frame_id - 1) < currentFrames_.size()) {
            ctx = currentFrames_[static_cast<size_t>(frame_id - 1)].ctx;
        }
        EvalContextDispatch* eval_ctx = BuildEvalContext(ctx);
        tTJSVariant result;
        try {
            TVPExecuteExpression(ttstr(expression), eval_ctx, &result);
        } catch (...) {
            if (eval_ctx) eval_ctx->Release();
            throw;
        }
        if (eval_ctx) eval_ctx->Release();
        return Json{
            {"result", TVPPrettyPrint(result, 2, true).AsStdString()},
            {"variablesReference", registerIfHasChildren(result)},
        };
    }

    static std::string normalizePath(std::string s) {
        if (s.size() >= 7) {
            std::string prefix = s.substr(0, 7);
            std::transform(prefix.begin(), prefix.end(), prefix.begin(),
                           [](unsigned char c) {
                               return static_cast<char>(std::tolower(c));
                           });
            if (prefix == "file://") {
                s.erase(0, 7);
                if (s.size() >= 3 && s[0] == '/' &&
                    std::isalpha(static_cast<unsigned char>(s[1])) &&
                    s[2] == ':') {
                    s.erase(0, 1);
                }
            }
        }
        std::replace(s.begin(), s.end(), '\\', '/');
        std::string out;
        out.reserve(s.size());
        bool slash = false;
        for (unsigned char c : s) {
            if (c == '/') {
                if (!slash) out.push_back('/');
                slash = true;
            } else {
                out.push_back(static_cast<char>(std::tolower(c)));
                slash = false;
            }
        }
        while (out.rfind("./", 0) == 0) out.erase(0, 2);
        return out;
    }

    static std::string basename(const std::string& s) {
        const auto p = s.find_last_of('/');
        return p == std::string::npos ? s : s.substr(p + 1);
    }

    static bool pathsMatch(const std::string& hook_path,
                           const std::string& bp_path) {
        if (hook_path == bp_path) return true;
        if (hook_path.empty() || bp_path.empty()) return false;
        if (bp_path.find('/') == std::string::npos) {
            return basename(hook_path) == bp_path;
        }
        const std::string& longer =
            hook_path.size() >= bp_path.size() ? hook_path : bp_path;
        const std::string& shorter =
            hook_path.size() >= bp_path.size() ? bp_path : hook_path;
        const size_t offset = longer.size() - shorter.size();
        if (longer.compare(offset, shorter.size(), shorter) != 0) return false;
        return offset == 0 || longer[offset - 1] == '/';
    }

    bool sendJson(const Json& value) {
        std::string payload = value.dump();
        const std::string frame =
            "Content-Length: " + std::to_string(payload.size()) + "\r\n\r\n" +
            payload;
        std::lock_guard<std::mutex> lock(sendMutex_);
        socket_t fd = client_.load();
        if (fd == kInvalidSocket) return false;
        size_t sent = 0;
        while (sent < frame.size()) {
#ifdef _WIN32
            int n = ::send(fd, frame.data() + sent,
                           static_cast<int>(frame.size() - sent), 0);
#elif defined(MSG_NOSIGNAL)
            ssize_t n = ::send(fd, frame.data() + sent, frame.size() - sent,
                               MSG_NOSIGNAL);
#else
            ssize_t n = ::send(fd, frame.data() + sent, frame.size() - sent, 0);
#endif
            if (n <= 0) {
                clientDisconnected();
                return false;
            }
            sent += static_cast<size_t>(n);
        }
        return true;
    }

    void sendEvent(const std::string& event, Json body = Json::object()) {
        sendJson({{"type", "event"},
                  {"seq", nextSeq_++},
                  {"event", event},
                  {"body", std::move(body)}});
    }

    void sendStopped(const std::string& reason) {
        std::string source;
        int line = 0;
        std::string context;
        unsigned depth = 0;
        {
            std::lock_guard<std::mutex> lock(stateMutex_);
            source = currentSource_;
            line = currentLine_;
            context = currentContext_;
            depth = currentDepth_;
        }
        sendEvent("stopped",
                  {{"reason", reason},
                   {"threadId", 1},
                   {"allThreadsStopped", true},
                   {"description", context},
                   {"source", {{"name", basename(source)}, {"path", source}}},
                   {"line", line},
                   {"depth", depth}});
    }

    void sendContinued() {
        sendEvent("continued",
                  {{"threadId", 1}, {"allThreadsContinued", true}});
    }

    bool readMessage(socket_t fd, std::string& pending, Json& message) {
        constexpr size_t maxHeader = 8192, maxBody = 8 * 1024 * 1024;
        for (;;) {
            const auto split = pending.find("\r\n\r\n");
            if (split != std::string::npos) {
                if (split > maxHeader) return false;
                size_t length = std::string::npos;
                std::string_view headers(pending.data(), split);
                size_t pos = 0;
                while (pos < headers.size()) {
                    size_t end = headers.find("\r\n", pos);
                    if (end == std::string_view::npos) end = headers.size();
                    auto row = headers.substr(pos, end - pos);
                    constexpr std::string_view prefix = "Content-Length:";
                    if (row.size() >= prefix.size() &&
                        row.substr(0, prefix.size()) == prefix) {
                        std::string value(row.substr(prefix.size()));
                        try {
                            length = std::stoul(value);
                        } catch (...) {
                            return false;
                        }
                    }
                    pos = end + 2;
                }
                if (length == std::string::npos || length > maxBody)
                    return false;
                if (pending.size() >= split + 4 + length) {
                    try {
                        message = Json::parse(pending.substr(split + 4, length));
                    } catch (...) {
                        return false;
                    }
                    pending.erase(0, split + 4 + length);
                    return true;
                }
            } else if (pending.size() > maxHeader) {
                return false;
            }
            char buffer[4096];
#ifdef _WIN32
            int n = ::recv(fd, buffer, sizeof(buffer), 0);
#else
            ssize_t n = ::recv(fd, buffer, sizeof(buffer), 0);
#endif
            if (n <= 0) return false;
            pending.append(buffer, static_cast<size_t>(n));
        }
    }

    void respond(uint64_t requestSeq, const std::string& command,
                 Json body = Json::object(), bool success = true,
                 const std::string& message = {}) {
        Json response{{"type", "response"},
                      {"seq", nextSeq_++},
                      {"request_seq", requestSeq},
                      {"command", command},
                      {"success", success},
                      {"body", std::move(body)}};
        if (!message.empty()) response["message"] = message;
        sendJson(response);
    }

    void handle(const Json& req) {
        const uint64_t seq = req.value("seq", uint64_t(0));
        const std::string command = req.value("command", std::string());
        const Json args = req.value("arguments", Json::object());

        if (command == "initialize") {
            Json body{
                {"supportsConfigurationDoneRequest", true},
                {"supportsConditionalBreakpoints", true},
                {"supportsLogPoints", true},
                {"supportsEvaluateForHovers", true},
                {"supportsExceptionInfoRequest", true},
                {"supportsTerminateRequest", true},
                {"supportsSetVariable", false},
                {"exceptionBreakpointFilters",
                 Json::array({{{"filter", "uncaught"},
                               {"label", "Uncaught Exceptions"},
                               {"default", false}}})},
            };
            respond(seq, command, body);
            sendEvent("initialized");
        } else if (command == "attach" || command == "launch") {
            if (args.value("stopOnEntry", false)) {
                std::lock_guard<std::mutex> lock(stateMutex_);
                pauseRequested_ = true;
            }
            respond(seq, command);
        } else if (command == "configurationDone") {
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                configured_ = true;
                stateCv_.notify_all();
            }
            respond(seq, command);
        } else if (command == "setBreakpoints") {
            const std::string path = normalizePath(
                args.value("source", Json::object())
                    .value("path", std::string()));
            std::vector<Breakpoint> requested;
            Json output = Json::array();
            for (const auto& bp : args.value("breakpoints", Json::array())) {
                const int line = bp.value("line", 0);
                if (line > 0) {
                    Breakpoint entry;
                    entry.path = path;
                    entry.line = line;
                    entry.condition = bp.value("condition", std::string());
                    entry.logMessage = bp.value("logMessage", std::string());
                    requested.push_back(std::move(entry));
                    output.push_back({{"verified", true}, {"line", line}});
                }
            }
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                breakpoints_.erase(
                    std::remove_if(
                        breakpoints_.begin(), breakpoints_.end(),
                        [&](const Breakpoint& b) { return b.path == path; }),
                    breakpoints_.end());
                breakpoints_.insert(breakpoints_.end(), requested.begin(),
                                    requested.end());
            }
            respond(seq, command, {{"breakpoints", output}});
        } else if (command == "setExceptionBreakpoints") {
            bool enable = false;
            for (const auto& filter : args.value("filters", Json::array())) {
                if (filter.is_string() && filter.get<std::string>() == "uncaught") {
                    enable = true;
                    break;
                }
            }
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                breakOnUncaughtException_ = enable;
            }
            respond(seq, command);
        } else if (command == "threads") {
            respond(seq, command,
                    {{"threads", Json::array({{{"id", 1}, {"name", "TJS"}}})}});
        } else if (command == "stackTrace") {
            Json body;
            std::string error;
            if (!runOnPausedThread(
                    [this] { return buildStackTraceOnOwnerThread(); }, body,
                    error)) {
                respond(seq, command, {}, false, error);
                return;
            }
            respond(seq, command, body);
        } else if (command == "scopes") {
            const int64_t frame_id = args.value("frameId", int64_t(1));
            Json body;
            std::string error;
            if (!runOnPausedThread(
                    [this, frame_id] {
                        return buildScopesOnOwnerThread(frame_id);
                    },
                    body, error)) {
                respond(seq, command, {}, false, error);
                return;
            }
            respond(seq, command, body);
        } else if (command == "variables") {
            const int64_t ref = args.value("variablesReference", int64_t(0));
            Json body;
            std::string error;
            if (!runOnPausedThread(
                    [this, ref] { return buildVariablesOnOwnerThread(ref); },
                    body, error)) {
                respond(seq, command, {}, false, error);
                return;
            }
            respond(seq, command, body);
        } else if (command == "evaluate") {
            const std::string expr = args.value("expression", std::string());
            const int64_t frame_id = args.value("frameId", int64_t(1));
            Json body;
            std::string error;
            if (!runOnPausedThread(
                    [this, expr, frame_id] {
                        return evaluateOnOwnerThread(expr, frame_id);
                    },
                    body, error)) {
                respond(seq, command, {}, false, error);
                return;
            }
            respond(seq, command, body);
        } else if (command == "exceptionInfo") {
            std::string id;
            std::string description;
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                id = lastExceptionId_.empty() ? "TJSException" : lastExceptionId_;
                description = lastExceptionDescription_;
            }
            respond(seq, command,
                    {{"exceptionId", id},
                     {"description", description},
                     {"breakMode", "uncaught"}});
        } else if (command == "continue" || command == "next" ||
                   command == "stepIn" || command == "stepOut") {
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                if (command == "continue") {
                    stepMode_ = StepMode::None;
                } else {
                    stepMode_ = command == "next"     ? StepMode::Over
                                : command == "stepIn" ? StepMode::Into
                                                      : StepMode::Out;
                    stepDepth_ = currentDepth_;
                }
                paused_ = false;
                stateCv_.notify_all();
            }
            respond(seq, command, {{"allThreadsContinued", true}});
            sendContinued();
        } else if (command == "pause") {
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                pauseRequested_ = true;
            }
            respond(seq, command);
        } else if (command == "disconnect" || command == "terminate") {
            {
                std::lock_guard<std::mutex> lock(stateMutex_);
                paused_ = false;
                clientGone_ = true;
                stateCv_.notify_all();
            }
            respond(seq, command);
        } else {
            respond(seq, command, {}, false, "unsupported command");
        }
    }

    void serve() {
        socket_t fd = ::accept(listener_, nullptr, nullptr);
        if (fd == kInvalidSocket) {
            markGone();
            return;
        }
#ifndef _WIN32
#ifdef SO_NOSIGPIPE
        int noSigPipe = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, sizeof(noSigPipe));
#endif
#endif
        client_.store(fd);
        std::string pending;
        Json request;
        while (readMessage(fd, pending, request)) {
            try {
                handle(request);
            } catch (...) {
                respond(request.value("seq", uint64_t(0)),
                        request.value("command", std::string()), {}, false,
                        "request failed");
            }
            const std::string cmd = request.value("command", std::string());
            if (cmd == "disconnect" || cmd == "terminate") break;
        }
        clientDisconnected();
        socket_t old = client_.exchange(kInvalidSocket);
        close_socket(old);
        markGone();
    }

    void clientDisconnected() {
        {
            std::lock_guard<std::mutex> lock(stateMutex_);
            clientGone_ = true;
            paused_ = false;
            stateCv_.notify_all();
        }
#ifdef _WIN32
        socket_t fd = client_.load();
        if (fd != kInvalidSocket) shutdown(fd, SD_BOTH);
#else
        socket_t fd = client_.load();
        if (fd != kInvalidSocket) shutdown(fd, SHUT_RDWR);
#endif
    }

    void markGone() {
        std::lock_guard<std::mutex> lock(stateMutex_);
        clientGone_ = true;
        paused_ = false;
        stateCv_.notify_all();
    }

    void shutdownWinsock() {
#ifdef _WIN32
        if (winsockStarted_) {
            WSACleanup();
            winsockStarted_ = false;
        }
#endif
    }

    std::function<std::string(const std::string&)> evaluator_;
    socket_t listener_ = kInvalidSocket;
    std::atomic<socket_t> client_{kInvalidSocket};
    uint16_t port_ = 0;
    std::thread serverThread_;
    mutable std::mutex stateMutex_;
    std::condition_variable stateCv_, callbackCv_;
    std::mutex sendMutex_;
    bool stopping_ = false, clientGone_ = false, configured_ = false,
         paused_ = false, pauseRequested_ = false,
         breakOnUncaughtException_ = false;
    unsigned activeCallbacks_ = 0, currentDepth_ = 0, stepDepth_ = 0;
    int currentLine_ = 0;
    std::string currentSource_, currentContext_;
    std::string lastExceptionId_, lastExceptionDescription_;
    TJS::tTJSInterCodeContext* currentContextPtr_ = nullptr;
    std::vector<FrameInfo> currentFrames_;
    std::map<int64_t, VarRefEntry> varRefTable_;
    int64_t nextVarRef_ = 1;
    StepMode stepMode_ = StepMode::None;
    std::vector<Breakpoint> breakpoints_;
    std::deque<std::shared_ptr<OwnerTask>> tasks_;
    std::atomic<uint64_t> nextSeq_{1};
#ifdef _WIN32
    bool winsockStarted_ = false;
#endif
};

KrkrDapServer::KrkrDapServer(
    uint16_t requested_port,
    std::function<std::string(const std::string&)> evaluate_on_tjs_thread)
    : impl_(std::make_unique<Impl>(requested_port,
                                   std::move(evaluate_on_tjs_thread))) {}
KrkrDapServer::~KrkrDapServer() = default;
uint16_t KrkrDapServer::port() const { return impl_->port(); }
