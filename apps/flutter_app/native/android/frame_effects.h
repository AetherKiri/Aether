#pragma once

#include "NativeFrameEffectPlan.h"
#include "aether/native_host/frame_output.h"

#include <GLES3/gl31.h>
#include <map>
#include <string>
#include <vector>

// The caller owns one EGL context and calls Apply only while it is current.
class AndroidFrameEffects {
public:
    void Configure(std::string kind, std::string mode, std::vector<std::string> chain);
    bool Requested(aether_frame_output_size source, aether_frame_output_size target) const;
    GLuint Apply(GLuint input, aether_frame_output_size source, aether_frame_output_size target);
    void ContextDestroyed();

private:
    struct Texture {
        GLuint id;
        GLenum format;
    };
    struct Binding {
        GLuint slot;
        Texture texture;
        bool sampled;
    };
    struct Stage {
        GLuint program;
        std::vector<Binding> inputs;
        GLuint output_slot;
        Texture output;
        aether::frame_effects::FixedFrameSize size;
    };
    bool Prepare(aether_frame_output_size source, aether_frame_output_size target);
    GLuint Program(const char *source);
    GLuint Allocate(const aether::frame_effects::FrameEffectTexture &texture, GLenum format);
    void ClearStages();

    std::string kind_, mode_;
    std::vector<std::string> chain_;
    bool enabled_ = false;
    bool dirty_ = true;
    bool unavailable_ = false;
    bool failed_ = false;
    aether_frame_output_size source_size_{}, target_size_{};
    std::map<const char *, GLuint> programs_;
    GLuint nearest_sampler_ = 0;
    GLuint sampled_units_ = 0;
    GLuint output_ = 0;
    std::vector<Texture> scratch_;
    std::vector<Stage> stages_;
};
