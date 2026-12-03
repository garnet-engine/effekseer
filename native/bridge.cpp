#include <Effekseer.h>
#include <Effekseer.Modules.h>
#include <Effekseer/Effekseer.EffectNode.h>
#include <Effekseer/Model/Effekseer.Model.h>
#include <Effekseer/Parameter/Effekseer.Parameters.h>
#include <Effekseer/Renderer/Effekseer.GpuParticles.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <exception>
#include <memory>
#include <vector>

namespace E = Effekseer;

static constexpr float kPi = 3.14159265358979323846f;

struct Quad {
    float positions[8];
    float positions3d[12];
    float uvs[8];
    uint32_t colors[4];
    int32_t texture;
    int32_t alpha_texture;
    int32_t uv_distortion_texture;
    int32_t blend_texture;
    int32_t texture_blend_type;
    int32_t filter;
    int32_t blend;
    int32_t kind; // 0=sprite, 1=ribbon, 2=ring, 3=track, 4=model, 5=gpu_particle
    int32_t z_write;
    int32_t distortion;
    float emissive_scale;
    float alpha_cutoff;
    float soft_particle_far;
    float soft_particle_near;
    float uv_distortion_intensity;
    float displacement[4];
};

struct GpuEmitterInfo {
    int32_t emit_count;
    int32_t emit_per_frame;
    int32_t emit_shape;
    int32_t render_shape;
    int32_t blend;
    int32_t z_write;
    int32_t texture;
    float life_min;
    float life_max;
    float emissive;
};

struct CameraBasis {
    E::SIMD::Vec3f right{1.0f, 0.0f, 0.0f};
    E::SIMD::Vec3f up{0.0f, 1.0f, 0.0f};
    E::SIMD::Vec3f forward{0.0f, 0.0f, 1.0f};
    bool custom = false;
};

static uint32_t pack(E::Color color) {
    return uint32_t(color.R) << 24 | uint32_t(color.G) << 16 | uint32_t(color.B) << 8 | color.A;
}

static E::Color lerp_color(E::Color a, E::Color b, float t) {
    t = std::clamp(t, 0.0f, 1.0f);
    auto mix = [t](uint8_t x, uint8_t y) -> uint8_t {
        float v = float(x) + (float(y) - float(x)) * t;
        return static_cast<uint8_t>(std::clamp(v, 0.0f, 255.0f));
    };
    return E::Color(mix(a.R, b.R), mix(a.G, b.G), mix(a.B, b.B), mix(a.A, b.A));
}

static void populate_paint(Quad& quad, const E::NodeRendererBasicParameter& paint, bool z_write, float alpha_threshold) {
    quad.texture = paint.TextureIndexes[0];
    quad.alpha_texture = paint.TextureIndexes[2];
    quad.uv_distortion_texture = paint.TextureIndexes[3];
    quad.blend_texture = paint.TextureIndexes[4];
    quad.texture_blend_type = paint.TextureBlendType;
    quad.filter = static_cast<int32_t>(paint.TextureFilters[0]);
    quad.blend = static_cast<int32_t>(paint.AlphaBlend);
    quad.z_write = z_write ? 1 : 0;
    quad.emissive_scale = std::isfinite(paint.EmissiveScaling) && paint.EmissiveScaling >= 0.0f ? paint.EmissiveScaling : 1.0f;
    quad.alpha_cutoff = paint.IsAlphaCutoffEnabled ? std::clamp(alpha_threshold, 0.0f, 1.0f) : 0.0f;
    quad.soft_particle_far = std::isfinite(paint.SoftParticleDistanceFar) && paint.SoftParticleDistanceFar > 0.0f ? paint.SoftParticleDistanceFar : 0.0f;
    quad.soft_particle_near = std::isfinite(paint.SoftParticleDistanceNear) && paint.SoftParticleDistanceNear > 0.0f ? paint.SoftParticleDistanceNear : 0.0f;
    quad.uv_distortion_intensity = std::isfinite(paint.UVDistortionIntensity) ? paint.UVDistortionIntensity : 0.0f;
}

static void write_vertex(Quad& quad, int idx, const E::SIMD::Vec3f& p, float u, float v, E::Color color) {
    quad.positions[2 * idx] = p.GetX();
    quad.positions[2 * idx + 1] = -p.GetY();
    quad.positions3d[3 * idx] = p.GetX();
    quad.positions3d[3 * idx + 1] = p.GetY();
    quad.positions3d[3 * idx + 2] = p.GetZ();
    quad.uvs[2 * idx] = u;
    quad.uvs[2 * idx + 1] = v;
    quad.colors[idx] = pack(color);
}

static E::SIMD::Vec3f transform_billboard(const E::SIMD::Vec3f& local, const E::SIMD::Mat43f& srt,
                                          E::BillboardType billboard, const CameraBasis& cam) {
    if (billboard == E::BillboardType::Fixed) {
        return E::SIMD::Vec3f::Transform(local, srt);
    }
    E::SIMD::Vec3f scale, translation;
    E::SIMD::Mat43f rotation;
    srt.GetSRT(scale, rotation, translation);

    if (billboard == E::BillboardType::YAxisFixed) {
        auto y_axis = E::SIMD::Vec3f::Transform(E::SIMD::Vec3f(0.0f, 1.0f, 0.0f), rotation);
        if (y_axis.IsZero()) y_axis = E::SIMD::Vec3f(0.0f, 1.0f, 0.0f);
        y_axis = y_axis.GetNormal();
        auto x_axis = E::SIMD::Vec3f::Cross(y_axis, cam.forward);
        x_axis = x_axis.IsZero() ? cam.right : x_axis.GetNormal();
        auto z_axis = E::SIMD::Vec3f::Cross(x_axis, y_axis);
        return translation + x_axis * (local.GetX() * scale.GetX()) +
               y_axis * (local.GetY() * scale.GetY()) +
               z_axis * (local.GetZ() * scale.GetZ());
    }

    float angle = 0.0f;
    if (billboard == E::BillboardType::RotatedBillboard) {
        const auto x_rot = E::SIMD::Vec3f::Transform(E::SIMD::Vec3f(1.0f, 0.0f, 0.0f), rotation);
        angle = std::atan2(x_rot.GetY(), x_rot.GetX());
    }
    const float sine = std::sin(angle);
    const float cosine = std::cos(angle);
    const float rx = local.GetX() * scale.GetX() * cosine - local.GetY() * scale.GetY() * sine;
    const float ry = local.GetX() * scale.GetX() * sine + local.GetY() * scale.GetY() * cosine;
    const float rz = local.GetZ() * scale.GetZ();
    if (cam.custom) {
        return translation + cam.right * rx + cam.up * ry + cam.forward * rz;
    }
    return E::SIMD::Vec3f(translation.GetX() + rx, translation.GetY() + ry, translation.GetZ() + rz);
}

class Collector final : public E::SpriteRenderer {
public:
    std::vector<Quad> quads;
    CameraBasis camera;
    const char* error = nullptr;
    size_t limit;

    explicit Collector(size_t limit) : limit(limit) { quads.reserve(limit); }

    void Rendering(const NodeParameter& node, const InstanceParameter& instance, void*) override {
        if (error) return;
        const auto& paint = *node.BasicParameterPtr;
        const bool fixed = node.Billboard == E::BillboardType::Fixed;
        Quad quad{};
        quad.kind = 0;
        populate_paint(quad, paint, node.ZWrite, instance.AlphaThreshold);

        if (paint.MaterialType == E::RendererMaterialType::BackDistortion) {
            using Vec = E::SIMD::Vec3f;
            const auto& m = instance.SRTMatrix43;
            E::SIMD::Vec3f scale, translation;
            E::SIMD::Mat43f rotation;
            m.GetSRT(scale, rotation, translation);
            const auto x_axis = E::SIMD::Vec3f::Transform(Vec(1, 0, 0), rotation);
            const float angle = node.Billboard == E::BillboardType::RotatedBillboard
                ? std::atan2(x_axis.GetY(), x_axis.GetX()) : 0.0f;
            const float sine = std::sin(angle), cosine = std::cos(angle);
            auto tangent = fixed ? Vec(m.X.GetX(), m.Y.GetX(), m.Z.GetX()) : Vec(cosine, sine, 0);
            auto normal = fixed ? Vec(m.X.GetZ(), m.Y.GetZ(), m.Z.GetZ()) : Vec(0, 0, 1);
            if (tangent.IsZero() || normal.IsZero()) return;
            tangent = tangent.GetNormal();
            normal = normal.GetNormal();
            if (!node.IsRightHand) {
                tangent = -tangent;
                normal = -normal;
            }
            const auto binormal = Vec::Cross(normal, tangent);
            const float strength = paint.DistortionIntensity;
            if (!std::isfinite(strength)) {
                error = "Invalid sprite distortion strength";
                return;
            }
            quad.distortion = 1;
            quad.displacement[0] = tangent.GetX() * strength;
            quad.displacement[1] = -tangent.GetY() * strength;
            quad.displacement[2] = binormal.GetX() * strength;
            quad.displacement[3] = -binormal.GetY() * strength;
            if (quad.texture >= 0)
                quad.texture += node.EffectPointer->GetColorImageCount();
        }

        for (int i = 0; i < 4; ++i) {
            const float x = instance.Positions[i].GetX();
            const float y = instance.Positions[i].GetY();
            auto point = transform_billboard(E::SIMD::Vec3f(x, y, 0.0f), instance.SRTMatrix43, node.Billboard, camera);
            const float u = instance.UV.X + ((i & 1) ? instance.UV.Width : 0.0f);
            const float v = instance.UV.Y + ((i < 2) ? instance.UV.Height : 0.0f);
            write_vertex(quad, i, point, u, v, instance.Colors[i]);
        }
        append(quad);
    }

    void append(const Quad& quad) {
        if (quads.size() >= limit) {
            error = "Particle output exceeds configured capacity";
            return;
        }
        quads.push_back(quad);
    }
};

class RibbonCollector final : public E::RibbonRenderer {
    E::RefPtr<Collector> output;
    std::vector<InstanceParameter> points;

public:
    RibbonCollector(const E::RefPtr<Collector>& output, size_t capacity) : output(output) {
        points.reserve(capacity);
    }

    void BeginRenderingGroup(const NodeParameter&, int32_t, void*) override {
        points.clear();
    }

    void Rendering(const NodeParameter&, const InstanceParameter& instance, void*) override {
        if (output->error) return;
        if (points.size() >= output->limit) {
            output->error = "Ribbon output exceeds configured capacity";
            return;
        }
        points.push_back(instance);
    }

    void EndRenderingGroup(const NodeParameter& node, int32_t, void*) override {
        if (output->error || points.size() < 2) return;
        const auto& paint = *node.BasicParameterPtr;
        const auto& uv = points.front().UV;
        const bool tile_per = node.TextureUVTypeParameterPtr &&
                              node.TextureUVTypeParameterPtr->Type == E::TextureUVType::TilePerParticle;
        for (size_t i = 0; i + 1 < points.size() && !output->error; ++i) {
            Quad segment{};
            segment.kind = 1;
            populate_paint(segment, paint, node.ZWrite, points[i].AlphaThreshold);
            for (int corner = 0; corner < 4; ++corner) {
                const size_t row = i + (corner >= 2 ? 1 : 0);
                const int edge = corner & 1;
                const auto& sample = points[row];
                auto position = E::SIMD::Vec3f::Transform(E::SIMD::Vec3f(sample.Positions[edge], 0.0f, 0.0f), sample.SRTMatrix43);
                const float u = uv.X + edge * uv.Width;
                const float v_t = tile_per ? (corner >= 2 ? 1.0f : 0.0f) : (float(row) / float(points.size() - 1));
                const float v = uv.Y + uv.Height * v_t;
                write_vertex(segment, corner, position, u, v, points[i].Colors[corner]);
            }
            output->append(segment);
        }
    }
};

class RingCollector final : public E::RingRenderer {
    E::RefPtr<Collector> output;

public:
    explicit RingCollector(const E::RefPtr<Collector>& output) : output(output) {}

    void Rendering(const NodeParameter& node, const InstanceParameter& instance, void*) override {
        if (output->error) return;
        const auto& paint = node.BasicParameterPtr ? *node.BasicParameterPtr : node.BasicParameter;
        const int32_t count = std::max<int32_t>(3, std::min<int32_t>(node.VertexCount, 128));
        const float start_rad = instance.ViewingAngleStart * kPi / 180.0f;
        const float end_rad = instance.ViewingAngleEnd * kPi / 180.0f;
        const float span = end_rad - start_rad;
        if (std::abs(span) <= 1e-6f) return;

        const float outer_r = instance.OuterLocation.GetX();
        const float outer_y = instance.OuterLocation.GetY();
        const float inner_r = instance.InnerLocation.GetX();
        const float inner_y = instance.InnerLocation.GetY();
        const float ratio = std::clamp(instance.CenterRatio, 0.0f, 1.0f);
        const float mid_r = inner_r + (outer_r - inner_r) * ratio;
        const float mid_y = inner_y + (outer_y - inner_y) * ratio;

        auto fade_alpha = [&](float t) -> float {
            float alpha = 1.0f;
            if (node.StartingFade > 1e-5f && t < node.StartingFade) alpha *= t / node.StartingFade;
            if (node.EndingFade > 1e-5f && (1.0f - t) < node.EndingFade) alpha *= (1.0f - t) / node.EndingFade;
            return std::clamp(alpha, 0.0f, 1.0f);
        };
        auto with_fade = [](E::Color c, float factor) -> E::Color {
            return E::Color(c.R, c.G, c.B, static_cast<uint8_t>(std::clamp(float(c.A) * factor, 0.0f, 255.0f)));
        };

        auto emit_band = [&](float r0, float y0, E::Color c0, float v0,
                             float r1, float y1, E::Color c1, float v1) {
            for (int32_t i = 0; i < count && !output->error; ++i) {
                const float t0 = float(i) / float(count);
                const float t1 = float(i + 1) / float(count);
                const float a0 = start_rad + span * t0;
                const float a1 = start_rad + span * t1;
                const float f0 = fade_alpha(t0);
                const float f1 = fade_alpha(t1);

                auto p00 = transform_billboard(E::SIMD::Vec3f(std::cos(a0) * r0, std::sin(a0) * r0, y0), instance.SRTMatrix43, node.Billboard, output->camera);
                auto p10 = transform_billboard(E::SIMD::Vec3f(std::cos(a1) * r0, std::sin(a1) * r0, y0), instance.SRTMatrix43, node.Billboard, output->camera);
                auto p01 = transform_billboard(E::SIMD::Vec3f(std::cos(a0) * r1, std::sin(a0) * r1, y1), instance.SRTMatrix43, node.Billboard, output->camera);
                auto p11 = transform_billboard(E::SIMD::Vec3f(std::cos(a1) * r1, std::sin(a1) * r1, y1), instance.SRTMatrix43, node.Billboard, output->camera);

                Quad quad{};
                quad.kind = 2;
                populate_paint(quad, paint, node.ZWrite, instance.AlphaThreshold);
                const float u0 = instance.UV.X + instance.UV.Width * t0;
                const float u1 = instance.UV.X + instance.UV.Width * t1;
                const float uv_v0 = instance.UV.Y + instance.UV.Height * v0;
                const float uv_v1 = instance.UV.Y + instance.UV.Height * v1;
                write_vertex(quad, 0, p00, u0, uv_v0, with_fade(c0, f0));
                write_vertex(quad, 1, p10, u1, uv_v0, with_fade(c0, f1));
                write_vertex(quad, 2, p01, u0, uv_v1, with_fade(c1, f0));
                write_vertex(quad, 3, p11, u1, uv_v1, with_fade(c1, f1));
                output->append(quad);
            }
        };

        if (ratio > 0.01f && ratio < 0.99f) {
            emit_band(inner_r, inner_y, instance.InnerColor, 0.0f, mid_r, mid_y, instance.CenterColor, ratio);
            emit_band(mid_r, mid_y, instance.CenterColor, ratio, outer_r, outer_y, instance.OuterColor, 1.0f);
        } else {
            emit_band(inner_r, inner_y, instance.InnerColor, 0.0f, outer_r, outer_y, instance.OuterColor, 1.0f);
        }
    }
};

class TrackCollector final : public E::TrackRenderer {
    E::RefPtr<Collector> output;
    std::vector<InstanceParameter> samples;

public:
    TrackCollector(const E::RefPtr<Collector>& output, size_t capacity) : output(output) {
        samples.reserve(capacity);
    }

    void BeginRenderingGroup(const NodeParameter&, int32_t, void*) override {
        samples.clear();
    }

    void Rendering(const NodeParameter&, const InstanceParameter& instance, void*) override {
        if (output->error) return;
        if (samples.size() >= output->limit) {
            output->error = "Track output exceeds configured capacity";
            return;
        }
        samples.push_back(instance);
    }

    void EndRenderingGroup(const NodeParameter& node, int32_t, void*) override {
        if (output->error || samples.size() < 2) return;
        const auto& paint = *node.BasicParameterPtr;
        const auto& uv = samples.front().UV;
        const size_t n = samples.size();
        for (size_t i = 0; i + 1 < n && !output->error; ++i) {
            const float t0 = float(i) / float(n - 1);
            const float t1 = float(i + 1) / float(n - 1);
            const auto& s0 = samples[i];
            const auto& s1 = samples[i + 1];
            const auto c0 = s0.SRTMatrix43.GetTranslation();
            const auto c1 = s1.SRTMatrix43.GetTranslation();
            auto tangent = c1 - c0;
            if (tangent.IsZero()) tangent = E::SIMD::Vec3f(0.0f, 1.0f, 0.0f);
            auto side = E::SIMD::Vec3f::Cross(tangent, output->camera.forward);
            side = side.IsZero() ? E::SIMD::Vec3f(1.0f, 0.0f, 0.0f) : side.GetNormal();

            auto size_at = [](const InstanceParameter& s, float t) -> float {
                if (t < 0.5f) return s.SizeFor + (s.SizeMiddle - s.SizeFor) * (t * 2.0f);
                return s.SizeMiddle + (s.SizeBack - s.SizeMiddle) * ((t - 0.5f) * 2.0f);
            };
            const float w0 = size_at(s0, t0) * 0.5f;
            const float w1 = size_at(s1, t1) * 0.5f;

            Quad segment{};
            segment.kind = 3;
            populate_paint(segment, paint, node.ZWrite, s0.AlphaThreshold);
            const float v0 = uv.Y + uv.Height * t0;
            const float v1 = uv.Y + uv.Height * t1;
            write_vertex(segment, 0, c0 - side * w0, uv.X, v0, s0.ColorLeft);
            write_vertex(segment, 1, c0 + side * w0, uv.X + uv.Width, v0, s0.ColorRight);
            write_vertex(segment, 2, c1 - side * w1, uv.X, v1, s1.ColorLeft);
            write_vertex(segment, 3, c1 + side * w1, uv.X + uv.Width, v1, s1.ColorRight);
            output->append(segment);
        }
    }
};

class ModelCollector final : public E::ModelRenderer {
    E::RefPtr<Collector> output;

public:
    explicit ModelCollector(const E::RefPtr<Collector>& output) : output(output) {}

    void Rendering(const NodeParameter& node, const InstanceParameter& instance, void*) override {
        if (output->error) return;
        E::ModelRef model;
        if (node.IsExternalMode && node.ExternalModel) {
            model = node.ExternalModel;
        } else if (node.IsProceduralMode) {
            model = node.EffectPointer->GetProceduralModel(node.ModelIndex);
        } else {
            model = node.EffectPointer->GetModel(node.ModelIndex);
        }
        if (!model || !model->GetIsValid()) return;
        const int32_t frame_count = model->GetFrameCount();
        const int32_t frame = frame_count > 0 ? (std::max<int32_t>(0, instance.Time) % frame_count) : 0;
        const auto* verts = model->GetVertexes(frame);
        const auto* faces = model->GetFaces(frame);
        const int32_t face_count = model->GetFaceCount(frame);
        const int32_t vert_count = model->GetVertexCount(frame);
        if (!verts || !faces || face_count <= 0) return;

        const auto& paint = *node.BasicParameterPtr;
        for (int32_t f = 0; f < face_count && !output->error; ++f) {
            const auto& face = faces[f];
            if (face.Indexes[0] < 0 || face.Indexes[0] >= vert_count ||
                face.Indexes[1] < 0 || face.Indexes[1] >= vert_count ||
                face.Indexes[2] < 0 || face.Indexes[2] >= vert_count) {
                continue;
            }
            Quad quad{};
            quad.kind = 4;
            populate_paint(quad, paint, node.ZWrite, instance.AlphaThreshold);
            const int map_idx[4] = {0, 1, 2, 2};
            for (int corner = 0; corner < 4; ++corner) {
                const auto& vtx = verts[face.Indexes[map_idx[corner]]];
                const E::SIMD::Vec3f local(vtx.Position.X * node.Maginification,
                                           vtx.Position.Y * node.Maginification,
                                           vtx.Position.Z * node.Maginification);
                const auto world = transform_billboard(local, instance.SRTMatrix43, node.Billboard, output->camera);
                const E::Color tinted = E::Color::Mul(vtx.VColor, instance.AllColor);
                const float u = instance.UV.X + vtx.UV1.X * instance.UV.Width;
                const float v = instance.UV.Y + vtx.UV1.Y * instance.UV.Height;
                write_vertex(quad, corner, world, u, v, tinted);
            }
            output->append(quad);
        }
    }
};

class GarnetGpuParticleResource final : public E::GpuParticles::Resource {
    E::GpuParticles::ParamSet params_;

public:
    explicit GarnetGpuParticleResource(const E::GpuParticles::ParamSet& params) : params_(params) {}
    const E::GpuParticles::ParamSet& GetParamSet() const override { return params_; }
};

class GarnetGpuParticleFactory final : public E::GpuParticleFactory {
public:
    std::vector<GpuEmitterInfo> emitters;

    E::GpuParticles::ResourceRef CreateResource(const E::GpuParticles::ParamSet& paramSet, const E::Effect*) override {
        GpuEmitterInfo info{};
        info.emit_count = paramSet.Basic.EmitCount;
        info.emit_per_frame = paramSet.Basic.EmitPerFrame;
        info.emit_shape = static_cast<int32_t>(paramSet.EmitShape.Type);
        info.render_shape = static_cast<int32_t>(paramSet.RenderShape.Type);
        info.blend = static_cast<int32_t>(paramSet.RenderBasic.BlendType);
        info.z_write = paramSet.RenderBasic.ZWrite ? 1 : 0;
        info.texture = paramSet.RenderMaterial.TextureIndexes[0] == UINT32_MAX ? -1 : static_cast<int32_t>(paramSet.RenderMaterial.TextureIndexes[0]);
        info.life_min = paramSet.Basic.LifeTime[0];
        info.life_max = paramSet.Basic.LifeTime[1];
        info.emissive = paramSet.RenderColor.Emissive;
        emitters.push_back(info);
        return E::MakeRefPtr<GarnetGpuParticleResource>(paramSet);
    }
};

class GarnetGpuParticleSystem final : public E::GpuParticleSystem {
    struct SimParticle {
        E::SIMD::Vec3f pos{0.0f, 0.0f, 0.0f};
        E::SIMD::Vec3f vel{0.0f, 0.0f, 0.0f};
        float age = 0.0f;
        float life = 1.0f;
        float size = 1.0f;
        E::Color color{255, 255, 255, 255};
    };

    struct SimEmitter {
        E::GpuParticles::ParamSet params{};
        E::InstanceGlobal* owner = nullptr;
        E::Matrix43 transform{};
        E::Color tint{255, 255, 255, 255};
        uint32_t rng = 1;
        bool emitting = false;
        int32_t total_emitted = 0;
        float accum = 0.0f;
        std::vector<SimParticle> particles;
    };

    E::RefPtr<Collector> output;
    std::vector<SimEmitter> emitters;
    float pending_dt = 0.0f;

    static float next_rand(uint32_t& state) {
        state = state * 1664525u + 1013904223u;
        return float((state >> 8) & 0xFFFFFFu) / float(0x1000000u);
    }

public:
    explicit GarnetGpuParticleSystem(const E::RefPtr<Collector>& output) : output(output) {}

    EmitterID NewEmitter(E::GpuParticles::ResourceRef paramRes, E::InstanceGlobal* instanceGlobal) override {
        if (!paramRes) return InvalidID;
        SimEmitter emitter{};
        emitter.params = paramRes->GetParamSet();
        emitter.owner = instanceGlobal;
        emitter.transform.Indentity();
        emitters.push_back(std::move(emitter));
        return static_cast<EmitterID>(emitters.size() - 1);
    }

    void StartEmit(EmitterID emitterID) override {
        if (emitterID >= 0 && size_t(emitterID) < emitters.size()) emitters[emitterID].emitting = true;
    }

    void StopEmit(EmitterID emitterID) override {
        if (emitterID >= 0 && size_t(emitterID) < emitters.size()) emitters[emitterID].emitting = false;
    }

    void SetRandomSeed(EmitterID emitterID, uint32_t seed) override {
        if (emitterID >= 0 && size_t(emitterID) < emitters.size()) emitters[emitterID].rng = seed ? seed : 1u;
    }

    void SetTransform(EmitterID emitterID, const E::Matrix43& transform) override {
        if (emitterID >= 0 && size_t(emitterID) < emitters.size()) emitters[emitterID].transform = transform;
    }

    void SetColor(EmitterID emitterID, E::Color color) override {
        if (emitterID >= 0 && size_t(emitterID) < emitters.size()) emitters[emitterID].tint = color;
    }

    void SetDeltaTime(E::InstanceGlobal*, float deltaTime) override {
        pending_dt = deltaTime;
    }

    void KillParticles(E::InstanceGlobal* instanceGlobal) override {
        for (auto& emitter : emitters) {
            if (!instanceGlobal || emitter.owner == instanceGlobal) {
                emitter.particles.clear();
                emitter.emitting = false;
            }
        }
    }

    int32_t GetParticleCount(E::InstanceGlobal* instanceGlobal) override {
        int32_t total = 0;
        for (const auto& emitter : emitters) {
            if (!instanceGlobal || emitter.owner == instanceGlobal) {
                total += static_cast<int32_t>(emitter.particles.size());
            }
        }
        return total;
    }

    void ComputeFrame(const Context&) override {
        const float dt = pending_dt > 0.0f ? pending_dt : 1.0f;
        for (auto& em : emitters) {
            for (auto& p : em.particles) {
                p.age += dt;
                p.vel = p.vel + E::SIMD::Vec3f(em.params.Force.Gravity.x, em.params.Force.Gravity.y, em.params.Force.Gravity.z) * dt;
                p.pos = p.pos + p.vel * dt;
            }
            em.particles.erase(
                std::remove_if(em.particles.begin(), em.particles.end(), [](const SimParticle& p) { return p.age >= p.life; }),
                em.particles.end());
            if (!em.emitting) continue;
            const int32_t max_count = em.params.Basic.EmitCount;
            const int32_t per_frame = std::max<int32_t>(1, em.params.Basic.EmitPerFrame);
            em.accum += float(per_frame) * dt;
            const int32_t spawn = static_cast<int32_t>(em.accum);
            em.accum -= float(spawn);
            for (int32_t i = 0; i < spawn; ++i) {
                if (max_count > 0 && em.total_emitted >= max_count) break;
                if (em.particles.size() >= output->limit) break;
                SimParticle p{};
                const float r_life = next_rand(em.rng);
                p.life = std::max(1.0f, em.params.Basic.LifeTime[0] + (em.params.Basic.LifeTime[1] - em.params.Basic.LifeTime[0]) * r_life);
                const auto origin = E::SIMD::Vec3f(em.transform.Value[3][0], em.transform.Value[3][1], em.transform.Value[3][2]);
                E::SIMD::Vec3f offset(0.0f, 0.0f, 0.0f);
                if (em.params.EmitShape.Type == E::GpuParticles::EmitShapeT::Sphere) {
                    const float theta = next_rand(em.rng) * 2.0f * kPi;
                    const float phi = std::acos(2.0f * next_rand(em.rng) - 1.0f);
                    const float rad = em.params.EmitShape.Sphere.Radius * std::cbrt(next_rand(em.rng));
                    offset = E::SIMD::Vec3f(rad * std::sin(phi) * std::cos(theta), rad * std::cos(phi), rad * std::sin(phi) * std::sin(theta));
                } else if (em.params.EmitShape.Type == E::GpuParticles::EmitShapeT::Circle) {
                    const float theta = next_rand(em.rng) * 2.0f * kPi;
                    const float rad = em.params.EmitShape.Circle.Inner + (em.params.EmitShape.Circle.Outer - em.params.EmitShape.Circle.Inner) * next_rand(em.rng);
                    offset = E::SIMD::Vec3f(std::cos(theta) * rad, std::sin(theta) * rad, 0.0f);
                }
                p.pos = origin + offset;
                const float spd = em.params.Velocity.InitialSpeed[0] + (em.params.Velocity.InitialSpeed[1] - em.params.Velocity.InitialSpeed[0]) * next_rand(em.rng);
                p.vel = E::SIMD::Vec3f(em.params.Velocity.Direction.x, em.params.Velocity.Direction.y, em.params.Velocity.Direction.z) * spd;
                p.size = std::max(0.05f, em.params.RenderShape.Size);
                p.color = em.params.RenderColor.ColorAllType == E::GpuParticles::ColorParamType::Fixed
                    ? E::Color::Mul(em.params.RenderColor.ColorAll.Fixed.Color, em.tint)
                    : em.tint;
                em.particles.push_back(p);
                em.total_emitted++;
            }
        }
    }

    void RenderFrame(const Context&) override {
        for (const auto& em : emitters) {
            for (const auto& p : em.particles) {
                if (output->error) return;
                const float half = p.size * 0.5f;
                const float t = std::clamp(p.age / std::max(p.life, 1e-4f), 0.0f, 1.0f);
                float fade = 1.0f;
                if (em.params.RenderColor.FadeIn > 1e-4f && t < em.params.RenderColor.FadeIn) fade *= t / em.params.RenderColor.FadeIn;
                if (em.params.RenderColor.FadeOut > 1e-4f && (1.0f - t) < em.params.RenderColor.FadeOut) fade *= (1.0f - t) / em.params.RenderColor.FadeOut;
                E::Color col(p.color.R, p.color.G, p.color.B, static_cast<uint8_t>(std::clamp(float(p.color.A) * fade, 0.0f, 255.0f)));

                Quad quad{};
                quad.kind = 5;
                quad.texture = em.params.RenderMaterial.TextureIndexes[0] == UINT32_MAX ? -1 : static_cast<int32_t>(em.params.RenderMaterial.TextureIndexes[0]);
                quad.alpha_texture = -1;
                quad.uv_distortion_texture = -1;
                quad.blend_texture = -1;
                quad.texture_blend_type = -1;
                quad.filter = em.params.RenderMaterial.TextureFilters[0];
                quad.blend = static_cast<int32_t>(em.params.RenderBasic.BlendType);
                quad.z_write = em.params.RenderBasic.ZWrite ? 1 : 0;
                quad.emissive_scale = em.params.RenderColor.Emissive > 0.0f ? em.params.RenderColor.Emissive : 1.0f;

                const E::SIMD::Vec3f dx = output->camera.right * half;
                const E::SIMD::Vec3f dy = output->camera.up * half;
                write_vertex(quad, 0, p.pos - dx - dy, 0.0f, 1.0f, col);
                write_vertex(quad, 1, p.pos + dx - dy, 1.0f, 1.0f, col);
                write_vertex(quad, 2, p.pos - dx + dy, 0.0f, 0.0f, col);
                write_vertex(quad, 3, p.pos + dx + dy, 1.0f, 0.0f, col);
                output->append(quad);
            }
        }
    }
};

struct Player {
    E::ManagerRef manager;
    E::EffectRef effect;
    E::RefPtr<Collector> collector;
    E::RefPtr<GarnetGpuParticleFactory> gpu_factory;
    E::RefPtr<GarnetGpuParticleSystem> gpu_system;
    E::Handle handle = -1;
    // Per-handle playback state. gef_play reapplies it to each new handle so
    // a backward seek (which replays the effect) keeps the caller's values.
    std::array<float, 4> dynamic_inputs{};
    E::Color color{255, 255, 255, 255};
    bool has_color = false;
    float speed = 1.0f;
    E::Vector3D target{0.0f, 0.0f, 0.0f};
    bool has_target = false;
    int32_t layer = 0;
    bool shown = true;

    explicit Player(int32_t capacity)
        : manager(E::Manager::Create(capacity)),
          collector(E::MakeRefPtr<Collector>(capacity)),
          gpu_factory(E::MakeRefPtr<GarnetGpuParticleFactory>()),
          gpu_system(E::MakeRefPtr<GarnetGpuParticleSystem>(collector)) {
        manager->SetSpriteRenderer(collector);
        manager->SetRibbonRenderer(E::MakeRefPtr<RibbonCollector>(collector, capacity));
        manager->SetRingRenderer(E::MakeRefPtr<RingCollector>(collector));
        manager->SetTrackRenderer(E::MakeRefPtr<TrackCollector>(collector, capacity));
        manager->SetModelRenderer(E::MakeRefPtr<ModelCollector>(collector));
        manager->SetGpuParticleFactory(gpu_factory);
        manager->SetGpuParticleSystem(gpu_system);
    }
};

static const char* validate_node(E::EffectNode* node) {
    using Type = E::EffectNodeType;
    auto type = node->GetType();
    if (type == Type::Sprite || type == Type::Ribbon || type == Type::Ring ||
        type == Type::Track || type == Type::Model) {
        auto paint = node->GetBasicRenderParameter();
        const bool distortion = paint.MaterialType == E::RendererMaterialType::BackDistortion;
        const auto* effect = node->GetEffect();
        const auto textureCount = distortion ? effect->GetDistortionImageCount() : effect->GetColorImageCount();
        if (paint.TextureIndexes[0] >= textureCount)
            return "Invalid particle texture index";
    }
    for (int i = 0; i < node->GetChildrenCount(); ++i) {
        if (auto error = validate_node(node->GetChild(i))) return error;
    }
    return nullptr;
}

static int32_t count_nodes(E::EffectNode* node) {
    int32_t count = 0;
    for (int i = 0; i < node->GetChildrenCount(); ++i) count += 1 + count_nodes(node->GetChild(i));
    return count;
}

static void collect_triggers(E::EffectNode* node, uint32_t& mask) {
    auto mark = [&mask](const E::TriggerValues& trigger) {
        if (trigger.type == E::TriggerType::ExternalTrigger && trigger.index < 32) mask |= 1u << trigger.index;
    };
    if (node->GetType() != E::EffectNodeType::Root) {
        const auto& common = static_cast<E::EffectNodeImplemented*>(node)->CommonValues;
        mark(common.Generation.TriggerToStart);
        mark(common.Generation.TriggerToStop);
        mark(common.Generation.TriggerToGenerate);
        mark(common.Removal.TriggerToRemove);
    }
    for (int i = 0; i < node->GetChildrenCount(); ++i) collect_triggers(node->GetChild(i), mask);
}

static bool playing(Player* player) { return player->handle >= 0 && player->manager->Exists(player->handle); }

static void apply_state(Player* player) {
    const auto handle = player->handle;
    auto& manager = player->manager;
    for (int32_t i = 0; i < 4; ++i) manager->SetDynamicInput(handle, i, player->dynamic_inputs[i]);
    if (player->has_color) manager->SetAllColor(handle, player->color);
    manager->SetSpeed(handle, player->speed);
    if (player->has_target) manager->SetTargetLocation(handle, player->target);
    manager->SetLayer(handle, player->layer);
}

extern "C" {
Player* gef_load(const uint8_t* bytes, int32_t size, int32_t capacity, char* error, int32_t error_size) {
    try {
        auto player = std::make_unique<Player>(capacity);
        player->effect = E::Effect::Create(player->manager, bytes, size);
        if (!player->effect) {
            std::snprintf(error, error_size, "Effekseer could not parse the effect");
            return nullptr;
        }
        auto& effect = *player->effect.Get();
        if (auto reason = validate_node(effect.GetRoot())) {
            std::snprintf(error, error_size, "%s", reason);
            return nullptr;
        }
        player->dynamic_inputs = effect.GetDefaultDynamicInputs();
        return player.release();
    } catch (const std::exception& exception) {
        std::snprintf(error, error_size, "%s", exception.what());
        return nullptr;
    }
}
void gef_free(Player* player) { delete player; }
int32_t gef_version(Player* player) { return player->effect->GetVersion(); }
int32_t gef_color_count(Player* player) { return player->effect->GetColorImageCount(); }
int32_t gef_texture_count(Player* player) { return gef_color_count(player) + player->effect->GetDistortionImageCount(); }
const char16_t* gef_texture_path(Player* player, int32_t index) {
    const auto colorCount = gef_color_count(player);
    return index < colorCount ? player->effect->GetColorImagePath(index) : player->effect->GetDistortionImagePath(index - colorCount);
}
int32_t gef_gpu_emitter_count(Player* player) { return static_cast<int32_t>(player->gpu_factory->emitters.size()); }
const GpuEmitterInfo* gef_gpu_emitters(Player* player) { return player->gpu_factory->emitters.data(); }
void gef_set_camera(Player* player, float rx, float ry, float rz, float ux, float uy, float uz, float fx, float fy, float fz) {
    player->collector->camera.right = E::SIMD::Vec3f(rx, ry, rz).GetNormal();
    player->collector->camera.up = E::SIMD::Vec3f(ux, uy, uz).GetNormal();
    player->collector->camera.forward = E::SIMD::Vec3f(fx, fy, fz).GetNormal();
    player->collector->camera.custom = true;
}
bool gef_play(Player* player, int32_t seed) {
    player->handle = player->manager->Play(player->effect, 0, 0, 0);
    if (player->handle < 0) return false;
    player->manager->SetRandomSeed(player->handle, seed);
    apply_state(player);
    return true;
}
void gef_update(Player* player, float frames) {
    player->manager->Update(frames);
    E::GpuParticleSystem::Context ctx{};
    ctx.CoordinateReversed = false;
    player->gpu_system->ComputeFrame(ctx);
}
bool gef_alive(Player* player) { return playing(player); }
void gef_stop(Player* player, bool drain) {
    if (player->handle < 0) return;
    if (drain) player->manager->StopRoot(player->handle);
    else {
        player->manager->StopEffect(player->handle);
        player->gpu_system->KillParticles(nullptr);
        player->handle = -1;
    }
}
const char* gef_capture(Player* player) {
    player->collector->quads.clear();
    player->collector->error = nullptr;
    if (player->handle >= 0 && player->shown) {
        // Draw every layer: the layer is reported to Garnet, not used to cull.
        E::Manager::DrawParameter parameter;
        parameter.CameraCullingMask = -1;
        player->manager->DrawHandle(player->handle, parameter);
        E::GpuParticleSystem::Context ctx{};
        ctx.CoordinateReversed = false;
        player->gpu_system->RenderFrame(ctx);
    }
    return player->collector->error;
}
int32_t gef_quad_count(Player* player) { return static_cast<int32_t>(player->collector->quads.size()); }
const Quad* gef_quads(Player* player) { return player->collector->quads.data(); }

// Effect metadata.
void gef_default_dynamic_inputs(Player* player, float* out) {
    const auto values = player->effect->GetDefaultDynamicInputs();
    std::copy(values.begin(), values.end(), out);
}
int32_t gef_node_count(Player* player) { return count_nodes(player->effect->GetRoot()); }
void gef_term(Player* player, int32_t* min, int32_t* max) {
    const auto term = player->effect->CalculateTerm();
    *min = term.TermMin;
    *max = term.TermMax;
}
uint32_t gef_trigger_mask(Player* player) {
    uint32_t mask = 0;
    collect_triggers(player->effect->GetRoot(), mask);
    return mask;
}
// Kinds: 0 color, 1 normal, 2 distortion image, 3 sound, 4 model, 5 material, 6 curve.
int32_t gef_dependency_count(Player* player, int32_t kind) {
    const auto& effect = player->effect;
    switch (kind) {
    case 0: return effect->GetColorImageCount();
    case 1: return effect->GetNormalImageCount();
    case 2: return effect->GetDistortionImageCount();
    case 3: return effect->GetWaveCount();
    case 4: return effect->GetModelCount();
    case 5: return effect->GetMaterialCount();
    case 6: return effect->GetCurveCount();
    default: return 0;
    }
}
const char16_t* gef_dependency_path(Player* player, int32_t kind, int32_t index) {
    if (index < 0 || index >= gef_dependency_count(player, kind)) return nullptr;
    const auto& effect = player->effect;
    switch (kind) {
    case 0: return effect->GetColorImagePath(index);
    case 1: return effect->GetNormalImagePath(index);
    case 2: return effect->GetDistortionImagePath(index);
    case 3: return effect->GetWavePath(index);
    case 4: return effect->GetModelPath(index);
    case 5: return effect->GetMaterialPath(index);
    case 6: return effect->GetCurvePath(index);
    default: return nullptr;
    }
}

// Per-handle playback state. Setters record the value and push it to the
// playing handle; gef_play reapplies the record to the next handle.
bool gef_set_dynamic_input(Player* player, int32_t index, float value) {
    if (index < 0 || index >= 4) return false;
    player->dynamic_inputs[index] = value;
    if (playing(player)) player->manager->SetDynamicInput(player->handle, index, value);
    return true;
}
float gef_dynamic_input(Player* player, int32_t index) {
    if (index < 0 || index >= 4) return 0.0f;
    return playing(player) ? player->manager->GetDynamicInput(player->handle, index) : player->dynamic_inputs[index];
}
bool gef_send_trigger(Player* player, int32_t index) {
    if (index < 0 || index >= 4 || !playing(player)) return false;
    player->manager->SendTrigger(player->handle, index);
    return true;
}
void gef_set_color(Player* player, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    player->color = E::Color(r, g, b, a);
    player->has_color = true;
    if (playing(player)) player->manager->SetAllColor(player->handle, player->color);
}
void gef_set_speed(Player* player, float speed) {
    player->speed = speed;
    if (playing(player)) player->manager->SetSpeed(player->handle, speed);
}
float gef_speed(Player* player) {
    return playing(player) ? player->manager->GetSpeed(player->handle) : player->speed;
}
void gef_set_target(Player* player, float x, float y, float z) {
    player->target = E::Vector3D(x, y, z);
    player->has_target = true;
    if (playing(player)) player->manager->SetTargetLocation(player->handle, player->target);
}
bool gef_set_layer(Player* player, int32_t layer) {
    if (layer < 0 || layer >= E::Manager::LayerCount) return false;
    player->layer = layer;
    if (playing(player)) player->manager->SetLayer(player->handle, layer);
    return true;
}
int32_t gef_layer(Player* player) {
    return playing(player) ? player->manager->GetLayer(player->handle) : player->layer;
}
void gef_set_shown(Player* player, bool shown) { player->shown = shown; }
}
