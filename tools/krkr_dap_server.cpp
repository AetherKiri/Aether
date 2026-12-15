#include "krkr_dap_server.h"

#include "tjsHostDebug.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cctype>
#include <cstring>
#include <deque>
#include <mutex>
#include <stdexcept>
#include <string_view>
#include <thread>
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
} // namespace

class KrkrDapServer::Impl {
    using Json = nlohmann::json;
    struct Evaluation {
        std::string expression;
        std::string result;
        bool done = false;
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
        if (listener_ == kInvalidSocket) throw std::runtime_error("DAP socket creation failed");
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
        if (::bind(listener_, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 ||
            ::listen(listener_, 1) != 0) {
            close_socket(listener_); listener_ = kInvalidSocket;
            shutdownWinsock();
            throw std::runtime_error("DAP loopback bind/listen failed");
        }
        sockaddr_in bound{};
#ifdef _WIN32
        int boundSize = sizeof(bound);
#else
        socklen_t boundSize = sizeof(bound);
#endif
        if (getsockname(listener_, reinterpret_cast<sockaddr*>(&bound), &boundSize) != 0) {
            close_socket(listener_); listener_ = kInvalidSocket;
            shutdownWinsock();
            throw std::runtime_error("DAP getsockname failed");
        }
        port_ = ntohs(bound.sin_port);
        TJS::TJSSetHostDebugLineHook(&Impl::lineHook, this);
        serverThread_ = std::thread([this] { serve(); });
    }

    ~Impl() {
        {
            std::lock_guard<std::mutex> lock(stateMutex_);
            stopping_ = true;
            paused_ = false;
            stateCv_.notify_all();
        }
        TJS::TJSClearHostDebugLineHook();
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
        shutdownWinsock();
    }

    uint16_t port() const { return port_; }

private:
    static void lineHook(const char* source, int line, const char* context,
                         unsigned depth, void* data) {
        if (g_dap_evaluation_active) return;
        auto* self = static_cast<Impl*>(data);
        {
            std::lock_guard<std::mutex> lock(self->stateMutex_);
            ++self->activeCallbacks_;
        }
        try { self->onLine(source ? source : "", line, context ? context : "", depth); }
        catch (...) { }
        {
            std::lock_guard<std::mutex> lock(self->stateMutex_);
            --self->activeCallbacks_;
            self->callbackCv_.notify_all();
        }
    }

    void onLine(const std::string& source, int line, const std::string& context, unsigned depth) {
        bool shouldStop = false;
        std::string reason;
        {
            std::unique_lock<std::mutex> lock(stateMutex_);
            currentSource_ = source;
            currentLine_ = line;
            currentContext_ = context;
            currentDepth_ = depth;
            if (stopping_ || clientGone_) return;
            if (!configured_) {
                if (client_.load() == kInvalidSocket) return;
                stateCv_.wait(lock, [this] { return configured_ || stopping_ || clientGone_; });
                if (stopping_ || clientGone_) return;
            }
            const std::string normalized = normalizePath(source);
            const std::string base = basename(normalized);
            const bool breakpoint = std::any_of(breakpoints_.begin(), breakpoints_.end(),
                [&](const Breakpoint& bp) {
                    return bp.line == line && (bp.path == normalized || bp.path == base ||
                           basename(bp.path) == base);
                });
            if (pauseRequested_) { shouldStop = true; reason = "pause"; pauseRequested_ = false; }
            else if (breakpoint) { shouldStop = true; reason = "breakpoint"; }
            else if (stepMode_ == StepMode::Into) { shouldStop = true; reason = "step"; }
            else if (stepMode_ == StepMode::Over && depth <= stepDepth_) { shouldStop = true; reason = "step"; }
            else if (stepMode_ == StepMode::Out && depth < stepDepth_) { shouldStop = true; reason = "step"; }
            if (shouldStop) {
                stepMode_ = StepMode::None;
                paused_ = true;
                lock.unlock();
                sendStopped(reason);
                lock.lock();
            }
            while (paused_ && !stopping_ && !clientGone_) {
                if (!evaluations_.empty()) {
                    auto evaluation = evaluations_.front();
                    evaluations_.pop_front();
                    lock.unlock();
                    try {
                        DapEvaluationGuard guard;
                        evaluation->result = evaluator_ ? evaluator_(evaluation->expression) : "";
                    } catch (const std::exception& e) {
                        evaluation->result = e.what();
                    } catch (...) {
                        evaluation->result = "evaluation failed";
                    }
                    lock.lock();
                    evaluation->done = true;
                    stateCv_.notify_all();
                } else {
                    stateCv_.wait(lock);
                }
            }
        }
    }

    enum class StepMode { None, Into, Over, Out };
    struct Breakpoint { std::string path; int line; };
    static std::string normalizePath(std::string s) {
        std::replace(s.begin(), s.end(), '\\', '/');
        std::string out;
        bool slash = false;
        for (unsigned char c : s) {
            if (c == '/') { if (!slash) out.push_back('/'); slash = true; }
            else { out.push_back(static_cast<char>(std::tolower(c))); slash = false; }
        }
        while (out.rfind("./", 0) == 0) out.erase(0, 2);
        return out;
    }
    static std::string basename(const std::string& s) {
        const auto p = s.find_last_of('/'); return p == std::string::npos ? s : s.substr(p + 1);
    }

    bool sendJson(const Json& value) {
        std::string payload = value.dump();
        const std::string frame = "Content-Length: " + std::to_string(payload.size()) + "\r\n\r\n" + payload;
        std::lock_guard<std::mutex> lock(sendMutex_);
        socket_t fd = client_.load();
        if (fd == kInvalidSocket) return false;
        size_t sent = 0;
        while (sent < frame.size()) {
#ifdef _WIN32
            int n = ::send(fd, frame.data() + sent, static_cast<int>(frame.size() - sent), 0);
#else
            ssize_t n = ::send(fd, frame.data() + sent, frame.size() - sent, 0);
#endif
            if (n <= 0) { clientDisconnected(); return false; }
            sent += static_cast<size_t>(n);
        }
        return true;
    }

    void sendEvent(const std::string& event, Json body = Json::object()) {
        sendJson({{"type","event"},{"seq",nextSeq_++},{"event",event},{"body",std::move(body)}});
    }
    void sendStopped(const std::string& reason) {
        std::string source; int line; std::string context; unsigned depth;
        { std::lock_guard<std::mutex> lock(stateMutex_);
          source=currentSource_; line=currentLine_; context=currentContext_; depth=currentDepth_; }
        sendEvent("stopped", {{"reason",reason},{"threadId",1},{"allThreadsStopped",true},
                              {"description",context},{"source",{{"name",basename(source)},{"path",source}}},
                              {"line",line},{"depth",depth}});
    }
    void sendContinued() { sendEvent("continued", {{"threadId",1},{"allThreadsContinued",true}}); }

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
                    if (row.size() >= prefix.size() && row.substr(0,prefix.size()) == prefix) {
                        std::string value(row.substr(prefix.size()));
                        try { length = std::stoul(value); } catch (...) { return false; }
                    }
                    pos = end + 2;
                }
                if (length == std::string::npos || length > maxBody) return false;
                if (pending.size() >= split + 4 + length) {
                    try { message = Json::parse(pending.substr(split + 4, length)); }
                    catch (...) { return false; }
                    pending.erase(0, split + 4 + length);
                    return true;
                }
            } else if (pending.size() > maxHeader) return false;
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

    void respond(uint64_t requestSeq, const std::string& command, Json body = Json::object(), bool success = true,
                 const std::string& message = {}) {
        Json response{{"type","response"},{"seq",nextSeq_++},{"request_seq",requestSeq},
                      {"command",command},{"success",success},{"body",std::move(body)}};
        if (!message.empty()) response["message"] = message;
        sendJson(response);
    }
    void handle(const Json& req) {
        const uint64_t seq = req.value("seq", uint64_t(0));
        const std::string command = req.value("command", std::string());
        const Json args = req.value("arguments", Json::object());
        Json body = Json::object();
        if (command == "initialize") {
            body = {{"supportsConfigurationDoneRequest",true},{"supportsEvaluateForHovers",true},
                    {"supportsTerminateRequest",true},{"supportsSetVariable",false}};
            respond(seq, command, body);
            sendEvent("initialized");
        } else if (command == "attach" || command == "launch") {
            respond(seq, command);
        } else if (command == "configurationDone") {
            { std::lock_guard<std::mutex> lock(stateMutex_); configured_=true; stateCv_.notify_all(); }
            respond(seq, command);
        } else if (command == "setBreakpoints") {
            const std::string path = normalizePath(args.value("source", Json::object()).value("path", std::string()));
            std::vector<Breakpoint> requested;
            Json output = Json::array();
            for (const auto& bp : args.value("breakpoints", Json::array())) {
                const int line = bp.value("line", 0);
                if (line > 0) { requested.push_back({path,line}); output.push_back({{"verified",true},{"line",line}}); }
            }
            { std::lock_guard<std::mutex> lock(stateMutex_); breakpoints_.erase(
                std::remove_if(breakpoints_.begin(),breakpoints_.end(),[&](const Breakpoint& b){return b.path==path;}),breakpoints_.end());
              breakpoints_.insert(breakpoints_.end(),requested.begin(),requested.end()); }
            respond(seq, command, {{"breakpoints",output}});
        } else if (command == "threads") {
            respond(seq, command, {{"threads",Json::array({{{"id",1},{"name","TJS"}}})}});
        } else if (command == "stackTrace") {
            std::string source; int line; std::string context;
            { std::lock_guard<std::mutex> lock(stateMutex_); source=currentSource_; line=currentLine_; context=currentContext_; }
            Json frame{{"id",1},{"name",context.empty()?"TJS":context},{"line",line},{"column",1}};
            if (!source.empty()) frame["source"] = {{"name",basename(source)},{"path",source}};
            respond(seq, command, {{"stackFrames",Json::array({frame})},{"totalFrames",1}});
        } else if (command == "scopes") {
            respond(seq, command, {{"scopes", Json::array()}});
        } else if (command == "variables") {
            respond(seq, command, {}, false,
                    "TJS variable scopes are unavailable; use evaluate for expressions");
        } else if (command == "evaluate") {
            auto evaluation=std::make_shared<Evaluation>(); evaluation->expression=args.value("expression",std::string());
            std::unique_lock<std::mutex> lock(stateMutex_);
            if (!paused_ || clientGone_) { lock.unlock(); respond(seq,command,{},false,"TJS thread is not paused"); return; }
            evaluations_.push_back(evaluation); stateCv_.notify_all();
            stateCv_.wait(lock,[&]{return evaluation->done || stopping_ || clientGone_;});
            if (!evaluation->done) { lock.unlock(); respond(seq,command,{},false,"debug session ended"); return; }
            const std::string result=evaluation->result; lock.unlock();
            respond(seq,command,{{"result",result},{"variablesReference",0}});
        } else if (command == "continue" || command == "next" || command == "stepIn" || command == "stepOut") {
            { std::lock_guard<std::mutex> lock(stateMutex_);
              if(command=="continue") stepMode_=StepMode::None;
              else { stepMode_=command=="next"?StepMode::Over:command=="stepIn"?StepMode::Into:StepMode::Out; stepDepth_=currentDepth_; }
              paused_=false; stateCv_.notify_all(); }
            respond(seq,command,{{"allThreadsContinued",true}}); sendContinued();
        } else if (command == "pause") {
            { std::lock_guard<std::mutex> lock(stateMutex_); pauseRequested_=true; }
            respond(seq,command);
        } else if (command == "disconnect" || command == "terminate") {
            { std::lock_guard<std::mutex> lock(stateMutex_); paused_=false; clientGone_=true; stateCv_.notify_all(); }
            respond(seq,command);
        } else {
            respond(seq,command,{},false,"unsupported command");
        }
    }

    void serve() {
        socket_t fd = ::accept(listener_, nullptr, nullptr);
        if (fd == kInvalidSocket) { markGone(); return; }
#ifndef _WIN32
#ifdef SO_NOSIGPIPE
        int noSigPipe = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, sizeof(noSigPipe));
#endif
#endif
        client_.store(fd);
        std::string pending; Json request;
        while (readMessage(fd,pending,request)) {
            try { handle(request); } catch (...) { respond(request.value("seq",uint64_t(0)),request.value("command",std::string()),{},false,"request failed"); }
            if (request.value("command",std::string())=="disconnect" || request.value("command",std::string())=="terminate") break;
        }
        clientDisconnected();
        socket_t old=client_.exchange(kInvalidSocket); close_socket(old);
        markGone();
    }
    void clientDisconnected() {
        { std::lock_guard<std::mutex> lock(stateMutex_); clientGone_=true; paused_=false; stateCv_.notify_all(); }
#ifdef _WIN32
        socket_t fd=client_.load(); if(fd!=kInvalidSocket) shutdown(fd,SD_BOTH);
#else
        socket_t fd=client_.load(); if(fd!=kInvalidSocket) shutdown(fd,SHUT_RDWR);
#endif
    }
    void markGone() { std::lock_guard<std::mutex> lock(stateMutex_); clientGone_=true; paused_=false; stateCv_.notify_all(); }
    void shutdownWinsock() {
#ifdef _WIN32
        if (winsockStarted_) { WSACleanup(); winsockStarted_=false; }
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
    bool stopping_=false, clientGone_=false, configured_=false, paused_=false, pauseRequested_=false;
    unsigned activeCallbacks_=0, currentDepth_=0, stepDepth_=0;
    int currentLine_=0;
    std::string currentSource_, currentContext_;
    StepMode stepMode_=StepMode::None;
    std::vector<Breakpoint> breakpoints_;
    std::deque<std::shared_ptr<Evaluation>> evaluations_;
    std::atomic<uint64_t> nextSeq_{1};
#ifdef _WIN32
    bool winsockStarted_=false;
#endif
};

KrkrDapServer::KrkrDapServer(uint16_t requested_port,
    std::function<std::string(const std::string&)> evaluate_on_tjs_thread)
    : impl_(std::make_unique<Impl>(requested_port,std::move(evaluate_on_tjs_thread))) {}
KrkrDapServer::~KrkrDapServer() = default;
uint16_t KrkrDapServer::port() const { return impl_->port(); }
