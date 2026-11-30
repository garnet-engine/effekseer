#include <Effekseer.h>
#include <Effekseer.Modules.h>
#include <Effekseer/Parameter/Effekseer.Parameters.h>
#include <array>
#include <cmath>
#include <cstdio>
#include <exception>
#include <memory>
#include <vector>

namespace E = Effekseer;

struct Quad {
    float positions[8];
    float uvs[8];
    uint32_t colors[4];
    int32_t texture, filter, blend, ribbon;
    int32_t distortion;
    float displacement[4];
};

static uint32_t pack(E::Color color) {
    return uint32_t(color.R) << 24 | uint32_t(color.G) << 16 | uint32_t(color.B) << 8 | color.A;
}

class Collector final : public E::SpriteRenderer {
public:
    std::vector<Quad> quads;
    const char* error = nullptr;
    size_t limit;

    explicit Collector(size_t limit) : limit(limit) { quads.reserve(limit); }

    void Rendering(const NodeParameter& node, const InstanceParameter& instance, void*) override {
        if (error) return;
        const auto& paint = *node.BasicParameterPtr;
        if (node.EnableViewOffset || node.ZSort != E::ZSortType::None ||
            paint.GetIsRenderedWithAdvancedRenderer() || paint.EmissiveScaling != 1.0f) {
            error = "Unsupported sprite view offset, depth sorting, or advanced paint";
            return;
        }

        const bool fixed = node.Billboard == E::BillboardType::Fixed;
        if (!fixed && node.Billboard != E::BillboardType::Billboard &&
            node.Billboard != E::BillboardType::RotatedBillboard) {
            error = "Unsupported sprite billboard orientation";
            return;
        }
        E::SIMD::Vec3f scale, translation;
        E::SIMD::Mat43f rotation;
        instance.SRTMatrix43.GetSRT(scale, rotation, translation);
        const auto x_axis = E::SIMD::Vec3f::Transform(E::SIMD::Vec3f(1, 0, 0), rotation);
        const float angle = node.Billboard == E::BillboardType::RotatedBillboard
            ? std::atan2(x_axis.GetY(), x_axis.GetX()) : 0.0f;
        const float sine = std::sin(angle), cosine = std::cos(angle);
        Quad quad{};
        quad.texture = paint.TextureIndexes[0];
        quad.filter = static_cast<int32_t>(paint.TextureFilters[0]);
        quad.blend = static_cast<int32_t>(paint.AlphaBlend);
        if (paint.MaterialType == E::RendererMaterialType::BackDistortion) {
            using Vec = E::SIMD::Vec3f;
            const auto& m = instance.SRTMatrix43;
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
            auto point = fixed
                ? E::SIMD::Vec3f::Transform(E::SIMD::Vec3f(x, y, 0), instance.SRTMatrix43)
                : E::SIMD::Vec3f(translation.GetX() + x * scale.GetX() * cosine - y * scale.GetY() * sine,
                                 translation.GetY() + x * scale.GetX() * sine + y * scale.GetY() * cosine,
                                 translation.GetZ());
            quad.positions[2*i] = point.GetX();
            quad.positions[2*i+1] = -point.GetY();
            quad.uvs[2*i] = instance.UV.X + ((i & 1) ? instance.UV.Width : 0.0f);
            quad.uvs[2*i+1] = instance.UV.Y + ((i < 2) ? instance.UV.Height : 0.0f);
            if (quad.texture >= 0 && paint.TextureWraps[0] != E::TextureWrapType::Clamp &&
                (quad.uvs[2*i] < 0 || quad.uvs[2*i] > 1 || quad.uvs[2*i+1] < 0 || quad.uvs[2*i+1] > 1)) {
                error = "Sprite requires repeating atlas UVs";
                return;
            }
            quad.colors[i] = pack(instance.Colors[i]);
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
        if (node.ViewpointDependent || node.EnableViewOffset || node.SplineDivision > 1 ||
            (node.TextureUVTypeParameterPtr && node.TextureUVTypeParameterPtr->Type != E::TextureUVType::Strech) ||
            paint.GetIsRenderedWithAdvancedRenderer() || paint.EmissiveScaling != 1.0f) {
            output->error = "Unsupported ribbon orientation, spline, UV mode, or advanced paint";
            return;
        }
        const auto& uv = points.front().UV;
        for (size_t i = 0; i + 1 < points.size() && !output->error; ++i) {
            Quad segment{};
            segment.ribbon = 1;
            segment.texture = paint.TextureIndexes[0];
            segment.filter = static_cast<int32_t>(paint.TextureFilters[0]);
            segment.blend = static_cast<int32_t>(paint.AlphaBlend);
            for (int corner = 0; corner < 4; ++corner) {
                const size_t row = i + (corner >= 2 ? 1 : 0);
                const int edge = corner & 1;
                const auto& sample = points[row];
                auto position = E::SIMD::Vec3f::Transform(E::SIMD::Vec3f(sample.Positions[edge], 0, 0), sample.SRTMatrix43);
                segment.positions[2*corner] = position.GetX();
                segment.positions[2*corner+1] = -position.GetY();
                segment.uvs[2*corner] = uv.X + edge * uv.Width;
                segment.uvs[2*corner+1] = uv.Y + uv.Height * (float(row) / float(points.size() - 1));
                segment.colors[corner] = pack(points[i].Colors[corner]);
            }
            output->append(segment);
        }
    }
};

struct Player {
    E::ManagerRef manager;
    E::EffectRef effect;
    E::RefPtr<Collector> collector;
    E::Handle handle = -1;

    explicit Player(int32_t capacity)
        : manager(E::Manager::Create(capacity)), collector(E::MakeRefPtr<Collector>(capacity)) {
        manager->SetSpriteRenderer(collector);
        manager->SetRibbonRenderer(E::MakeRefPtr<RibbonCollector>(collector, capacity));
    }
};

static const char* unsupported_node(E::EffectNode* node) {
    using Type = E::EffectNodeType;
    auto type = node->GetType();
    if (type == Type::Sprite || type == Type::Ribbon) {
        auto paint = node->GetBasicRenderParameter();
        const bool distortion = paint.MaterialType == E::RendererMaterialType::BackDistortion;
        if (paint.MaterialType != E::RendererMaterialType::Default && !distortion)
            return "Unsupported particle material";
        if (distortion && (type != Type::Sprite || paint.AlphaBlend != E::AlphaBlendType::Blend))
            return "Distortion requires a source-over sprite";
        if (paint.ZWrite || paint.SoftParticleDistanceFar != 0 || paint.SoftParticleDistanceNear != 0)
            return "Unsupported depth writing or soft particles";
        if (paint.AlphaBlend != E::AlphaBlendType::Blend && paint.AlphaBlend != E::AlphaBlendType::Add &&
            paint.AlphaBlend != E::AlphaBlendType::Mul)
            return "Unsupported particle blend";
        const auto* effect = node->GetEffect();
        const auto textureCount = distortion ? effect->GetDistortionImageCount() : effect->GetColorImageCount();
        if (paint.TextureIndexes[0] >= textureCount)
            return "Invalid particle texture index";
    } else if (type != Type::Root && type != Type::NoneType) {
        return "Unsupported effect node type";
    }
    for (int i = 0; i < node->GetChildrenCount(); ++i) {
        if (auto error = unsupported_node(node->GetChild(i))) return error;
    }
    return nullptr;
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
        if (effect.GetNormalImageCount() || effect.GetWaveCount() ||
            effect.GetModelCount() || effect.GetProceduralModelCount() || effect.GetMaterialCount() || effect.GetCurveCount()) {
            std::snprintf(error, error_size, "Unsupported non-color effect dependency");
            return nullptr;
        }
        if (auto reason = unsupported_node(effect.GetRoot())) {
            std::snprintf(error, error_size, "%s", reason);
            return nullptr;
        }
        return player.release();
    } catch (const std::exception& exception) {
        std::snprintf(error, error_size, "%s", exception.what());
        return nullptr;
    }
}
void gef_free(Player* player) { delete player; }
int32_t gef_color_count(Player* player) { return player->effect->GetColorImageCount(); }
int32_t gef_texture_count(Player* player) { return gef_color_count(player) + player->effect->GetDistortionImageCount(); }
const char16_t* gef_texture_path(Player* player, int32_t index) {
    const auto colorCount = gef_color_count(player);
    return index < colorCount ? player->effect->GetColorImagePath(index) : player->effect->GetDistortionImagePath(index - colorCount);
}
bool gef_play(Player* player, int32_t seed) {
    player->handle = player->manager->Play(player->effect, 0, 0, 0);
    if (player->handle < 0) return false;
    player->manager->SetRandomSeed(player->handle, seed);
    return true;
}
void gef_update(Player* player, float frames) { player->manager->Update(frames); }
bool gef_alive(Player* player) { return player->handle >= 0 && player->manager->Exists(player->handle); }
void gef_stop(Player* player, bool drain) {
    if (player->handle < 0) return;
    if (drain) player->manager->StopRoot(player->handle);
    else {
        player->manager->StopEffect(player->handle);
        player->handle = -1;
    }
}
const char* gef_capture(Player* player) {
    player->collector->quads.clear();
    player->collector->error = nullptr;
    if (player->handle >= 0)
        player->manager->DrawHandle(player->handle);
    return player->collector->error;
}
int32_t gef_quad_count(Player* player) { return static_cast<int32_t>(player->collector->quads.size()); }
const Quad* gef_quads(Player* player) { return player->collector->quads.data(); }
}
