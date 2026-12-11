#include "escude_audio_effects.h"

#include <algorithm>
#include <charconv>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <variant>
#include <vector>

namespace aether::native_host {
namespace {

using Stereo = EscudeAudioEffects::Stereo;
constexpr double tau = 6.283185307179586;

uint32_t Word(std::string_view text) {
    uint32_t word = 0;
    const auto parsed = std::from_chars(text.data(), text.data() + text.size(), word);
    return parsed.ec == std::errc{} && parsed.ptr == text.data() + text.size() ? word : 0;
}

struct Parameters {
    std::array<uint32_t, 7> words{};

    float operator[](size_t index) const {
        float value;
        static_assert(sizeof(value) == sizeof(words[0]));
        std::memcpy(&value, &words[index], sizeof(value));
        return std::isfinite(value) ? value : 0;
    }
};

std::string_view Take(std::string_view &input, char delimiter) {
    const auto end = input.find(delimiter);
    const auto field = input.substr(0, end);
    input.remove_prefix(end == input.npos ? input.size() : end + 1);
    return field;
}

float Fraction(float percent) { return std::clamp(percent / 100.0f, 0.0f, 1.0f); }
float Linear(float db) { return std::pow(10.0f, std::clamp(db, -120.0f, 60.0f) / 20); }
double Frames(double milliseconds, int rate) { return milliseconds * rate / 1000; }

class DelayLine {
public:
    explicit DelayLine(double delay) : frames_(static_cast<size_t>(std::ceil(delay)) + 2) {}

    float Tap(double delay, size_t channel) const noexcept {
        const auto whole = static_cast<size_t>(delay);
        const auto fraction = static_cast<float>(delay - whole);
        const auto at = (next_ + frames_.size() - whole) % frames_.size();
        const auto before = at ? at - 1 : frames_.size() - 1;
        return frames_[at][channel] * (1 - fraction) + frames_[before][channel] * fraction;
    }

    void Push(Stereo sample) noexcept {
        frames_[next_] = sample;
        if (++next_ == frames_.size()) next_ = 0;
    }

private:
    std::vector<Stereo> frames_;
    size_t next_ = 0;
};

// Chorus and flanger use the same two modulated taps as the Godot host.
struct Chorus {
    Chorus(Parameters p, int rate)
        : wet(Fraction(p[0])), delay(Frames(std::clamp(p[5], .1f, 50.0f), rate)),
          depth(std::max(Frames(.01, rate), delay * Fraction(p[1]))),
          step(std::clamp(p[3], .01f, 20.0f) / rate),
          line(delay + depth) {}

    Stereo Process(Stereo input) noexcept {
        const double offset = std::sin(tau * phase) * depth;
        Stereo output{
            input[0] * (1 - wet) + line.Tap(std::max(1.0, delay + offset), 0) * wet,
            input[1] * (1 - wet) + line.Tap(std::max(1.0, delay - offset), 1) * wet,
        };
        line.Push(input);
        phase += step;
        if (phase >= 1) phase -= 1;
        return output;
    }

    int Tail() const { return wet > 0 ? static_cast<int>(std::ceil(delay + depth)) : 0; }

    float wet;
    double delay, depth, step;
    double phase = 0;
    DelayLine line;
};

struct Compressor {
    Compressor(Parameters p, int rate)
        : gain(Linear(p[0])), attack(Coefficient(std::clamp(p[1], .001f, 1000.f), rate)),
          release(Coefficient(std::clamp(p[2], 1.f, 10000.f), rate)),
          threshold(Linear(std::clamp(p[3], -80.f, 0.f))),
          exponent(1 / std::clamp(p[4], 1.f, 100.f) - 1) {}

    static float Coefficient(float milliseconds, int rate) {
        return static_cast<float>(std::exp(-1 / Frames(milliseconds, rate)));
    }

    Stereo Process(Stereo input) noexcept {
        const auto peak = std::max(std::abs(input[0]), std::abs(input[1]));
        const auto wanted = peak > threshold ? std::pow(peak / threshold, exponent) : 1.0f;
        const auto coefficient = wanted < envelope ? attack : release;
        envelope = wanted + coefficient * (envelope - wanted);
        return {input[0] * envelope * gain, input[1] * envelope * gain};
    }

    int Tail() const { return 0; }

    float gain, attack, release, threshold, exponent;
    float envelope = 1;
};

struct Distortion {
    Distortion(Parameters p, int rate)
        : gain(Linear(p[0])), drive(1 + 15 * Fraction(p[1])),
          pole(static_cast<float>(std::exp(-tau * std::clamp(p[4], 20.f, rate * .45f) / rate))) {}

    Stereo Process(Stereo input) noexcept {
        for (size_t channel = 0; channel < input.size(); ++channel) {
            low[channel] = input[channel] * (1 - pole) + low[channel] * pole;
            const float high = input[channel] - low[channel];
            const float driven = low[channel] * drive;
            input[channel] = gain * driven / (1 + std::abs(driven)) + high;
        }
        return input;
    }

    int Tail() const { return 0; }

    float gain, drive, pole;
    Stereo low{};
};

struct Echo {
    Echo(Parameters p, int rate)
        : wet(Fraction(p[0])), feedback(std::min(.99f, Fraction(p[1]))),
          left(Frames(std::clamp(p[2], .1f, 2000.f), rate)),
          right(Frames(std::clamp(p[3], .1f, 2000.f), rate)),
          midpoint((left + right) / 2), line(std::max(left, right)),
          tail(wet == 0 ? 0 : static_cast<int>(std::ceil(std::max(left, right) +
              FeedbackTail(wet, feedback, midpoint)))) {}

    static double FeedbackTail(float wet, float feedback, double delay) {
        if (feedback <= 0) return 0;
        // Both stereo inputs can be routed to one side. Bound the level the
        // feedback line can build up to, then decay it below -60 dBFS.
        constexpr double floor = .001;
        const double peak = 2.0 * wet / (1.0 - feedback);
        if (peak <= floor) return 0;
        const auto repeats = std::ceil(std::log(floor / peak) / std::log(feedback));
        return delay * repeats;
    }

    Stereo Process(Stereo input) noexcept {
        const Stereo output{
            input[0] * (1 - wet) + line.Tap(left, 0) * wet,
            input[1] * (1 - wet) + line.Tap(right, 1) * wet,
        };
        line.Push({input[0] + line.Tap(midpoint, 0) * feedback,
                   input[1] + line.Tap(midpoint, 1) * feedback});
        return output;
    }

    int Tail() const { return tail; }

    float wet, feedback;
    double left, right, midpoint;
    DelayLine line;
    int tail;
};

struct Gargle {
    Gargle(Parameters p, int rate)
        : step(static_cast<double>(std::clamp(p.words[0], 1u, 1000u)) / rate),
          square(p.words[1] != 0) {}

    Stereo Process(Stereo input) noexcept {
        const float gain = square ? (phase < .5 ? 1.0f : 0.0f)
                                  : static_cast<float>(1 - std::abs(2 * phase - 1));
        phase += step;
        if (phase >= 1) phase -= 1;
        return {input[0] * gain, input[1] * gain};
    }

    int Tail() const { return 0; }

    double step, phase = 0;
    bool square;
};

struct ParametricEq {
    ParametricEq(Parameters p, int rate) {
        if (p[0] <= 0) return;
        const double w = tau * std::clamp(p[0], 20.f, rate * .45f) / rate;
        const double alpha = std::sin(w) * std::sinh(
            std::log(2.) / 24 * std::clamp(p[1], 1.f, 36.f) * w / std::sin(w));
        const double amplitude = std::pow(10., std::clamp(p[2], -15.f, 15.f) / 40);
        const double divisor = 1 + alpha / amplitude;
        a1 = b1 = -2 * std::cos(w) / divisor;
        a2 = (1 - alpha / amplitude) / divisor;
        b0 = (1 + alpha * amplitude) / divisor;
        b2 = (1 - alpha * amplitude) / divisor;
    }

    Stereo Process(Stereo input) noexcept {
        for (size_t c = 0; c < input.size(); ++c) {
            const double sample = input[c];
            const double output = b0 * sample + z1[c];
            z1[c] = b1 * sample - a1 * output + z2[c];
            z2[c] = b2 * sample - a2 * output;
            input[c] = static_cast<float>(output);
        }
        return input;
    }

    int Tail() const { return 0; }

    double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
    std::array<double, 2> z1{}, z2{};
};

struct Reverb {
    struct Comb {
        Comb(double milliseconds, int rate)
            : delay(Frames(milliseconds, rate)), line(delay + Frames(.5, rate)) {}
        double delay;
        DelayLine line;
        Stereo low{};
    };

    Reverb(Parameters p, int rate)
        : wet(std::min(1.f, Linear(p[1]))), room(std::clamp(p[2] / 3000, 0.f, 1.f)),
          damping(std::clamp(1 - p[3], 0.f, 1.f)), spread(Frames(.5, rate)),
          tail(wet > .00001f ? static_cast<int>(Frames(100 + 2900 * room, rate)) : 0),
          combs{Comb(31, rate), Comb(37, rate), Comb(41, rate), Comb(43, rate)} {}

    Stereo Process(Stereo input) noexcept {
        Stereo output{.5f * input[0], .5f * input[1]};
        for (auto &comb : combs) {
            const Stereo delayed{comb.line.Tap(comb.delay, 0), comb.line.Tap(comb.delay + spread, 1)};
            Stereo write{};
            for (size_t c = 0; c < delayed.size(); ++c) {
                comb.low[c] = delayed[c] * (1 - damping) + comb.low[c] * damping;
                write[c] = input[c] + comb.low[c] * (.2f + .75f * room);
                output[c] += delayed[c] * (wet / combs.size());
            }
            comb.line.Push(write);
        }
        return output;
    }

    int Tail() const { return tail; }

    float wet, room, damping;
    double spread;
    int tail;
    std::array<Comb, 4> combs;
};

} // namespace

struct EscudeAudioEffects::State {
    using Effect = std::variant<Chorus, Compressor, Distortion, Echo, Gargle, ParametricEq, Reverb>;
    std::vector<Effect> effects;
    int tail = 0;
};

EscudeAudioEffects::EscudeAudioEffects(std::string_view fields, int sample_rate)
    : state_(std::make_unique<State>()) {
    while (!fields.empty()) {
        auto field = Take(fields, '\t');
        const auto name = Take(field, '=');
        if (field.empty()) continue;
        Parameters p;
        for (auto &word : p.words) word = Word(Take(field, ','));
        auto &chain = state_->effects;
        if (name == "chorus" || name == "flanger") chain.emplace_back(std::in_place_type<Chorus>, p, sample_rate);
        else if (name == "compressor") chain.emplace_back(std::in_place_type<Compressor>, p, sample_rate);
        else if (name == "distortion") chain.emplace_back(std::in_place_type<Distortion>, p, sample_rate);
        else if (name == "echo") chain.emplace_back(std::in_place_type<Echo>, p, sample_rate);
        else if (name == "gargle") chain.emplace_back(std::in_place_type<Gargle>, p, sample_rate);
        else if (name == "parameq") chain.emplace_back(std::in_place_type<ParametricEq>, p, sample_rate);
        else if (name == "reverb") chain.emplace_back(std::in_place_type<Reverb>, p, sample_rate);
    }
    for (const auto &effect : state_->effects) {
        state_->tail += std::visit([](const auto &processor) { return processor.Tail(); }, effect);
    }
}

EscudeAudioEffects::~EscudeAudioEffects() = default;

EscudeAudioEffects::Stereo EscudeAudioEffects::Process(Stereo input) noexcept {
    for (auto &effect : state_->effects) {
        input = std::visit([&](auto &processor) { return processor.Process(input); }, effect);
    }
    return input;
}

int EscudeAudioEffects::TailFrames() const noexcept { return state_->tail; }

} // namespace aether::native_host
