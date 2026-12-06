// Live2D model wrapper, following the update order of the Cubism SDK sample (LAppModel).
#include "CLive2D.h"

#include <CubismFramework.hpp>
#include <CubismModelSettingJson.hpp>
#include <CubismDefaultParameterId.hpp>
#include <ICubismAllocator.hpp>
#include <Id/CubismIdManager.hpp>
#include <Model/CubismUserModel.hpp>
#include <Motion/CubismMotion.hpp>
#include <Motion/CubismMotionQueueEntry.hpp>
#include <Effect/CubismEyeBlink.hpp>
#include <Effect/CubismBreath.hpp>
#include <Physics/CubismPhysics.hpp>
#include <Rendering/CubismRenderer.hpp>
#include <Live2DCubismCore.hpp>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <string>
#include <vector>

using namespace Live2D::Cubism::Framework;
using namespace Live2D::Cubism::Framework::DefaultParameterId;
using namespace Live2D::Cubism::Core;

// The vendor renderers are not compiled; the app draws with Metal itself. CubismUserModel still references these.
namespace Live2D { namespace Cubism { namespace Framework { namespace Rendering {
CubismRenderer *CubismRenderer::Create() { return NULL; }
void CubismRenderer::StaticRelease() {}
}}}}

namespace {

class Allocator : public ICubismAllocator {
    void *Allocate(const csmSizeType size) override { return malloc(size); }
    void Deallocate(void *memory) override { free(memory); }
    void *AllocateAligned(const csmSizeType size, const csmUint32 alignment) override {
        void *p = NULL;
        if (posix_memalign(&p, alignment < sizeof(void *) ? sizeof(void *) : alignment, size) != 0) return NULL;
        return p;
    }
    void DeallocateAligned(void *alignedMemory) override { free(alignedMemory); }
};

Allocator gAllocator;
CubismFramework::Option gOption;

void logFn(const char *message) { fprintf(stderr, "%s", message); }

void ensureFramework() {
    static bool started = false;
    if (started) return;
    gOption.LogFunction = logFn;
    gOption.LoggingLevel = CubismFramework::Option::LogLevel_Warning;
    CubismFramework::StartUp(&gAllocator, &gOption);
    CubismFramework::Initialize();
    started = true;
}

std::vector<csmByte> readFile(const std::string &path) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return {};
    return std::vector<csmByte>((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}

} // namespace

struct L2DModel : public CubismUserModel {
    std::string dir;
    ICubismModelSetting *setting = NULL;
    std::map<std::string, ACubismMotion *> motions;
    std::map<std::string, ACubismMotion *> expressions;
    std::vector<std::string> expressionNames;
    std::vector<std::string> texturePaths;
    csmVector<CubismIdHandle> eyeBlinkIds, lipSyncIds;
    CubismIdHandle idAngleX, idAngleY, idAngleZ, idBodyAngleX, idEyeBallX, idEyeBallY;
    std::string idleGroup = "Idle";
    float lip = 0, eyeOpen = 1, eyeWeight = 0;
    std::map<std::string, float> offsets;
    std::string scratch;

    ~L2DModel() override {
        for (auto &kv : motions) ACubismMotion::Delete(kv.second);
        for (auto &kv : expressions) ACubismMotion::Delete(kv.second);
        delete setting;
    }

    bool load(const std::string &path) {
        size_t slash = path.find_last_of('/');
        dir = slash == std::string::npos ? "" : path.substr(0, slash + 1);
        std::vector<csmByte> json = readFile(path);
        if (json.empty()) return false;
        setting = new CubismModelSettingJson(json.data(), (csmSizeInt)json.size());

        CubismIdManager *ids = CubismFramework::GetIdManager();
        idAngleX = ids->GetId(ParamAngleX); idAngleY = ids->GetId(ParamAngleY); idAngleZ = ids->GetId(ParamAngleZ);
        idBodyAngleX = ids->GetId(ParamBodyAngleX); idEyeBallX = ids->GetId(ParamEyeBallX); idEyeBallY = ids->GetId(ParamEyeBallY);

        if (strcmp(setting->GetModelFileName(), "") == 0) return false;
        std::vector<csmByte> moc = readFile(dir + setting->GetModelFileName());
        if (moc.empty()) return false;
        LoadModel(moc.data(), (csmSizeInt)moc.size());
        if (!_model) return false;

        for (int i = 0; i < setting->GetExpressionCount(); i++) {
            std::string name = setting->GetExpressionName(i);
            std::vector<csmByte> b = readFile(dir + setting->GetExpressionFileName(i));
            if (b.empty()) continue;
            if (ACubismMotion *m = LoadExpression(b.data(), (csmSizeInt)b.size(), name.c_str())) {
                if (expressions[name]) ACubismMotion::Delete(expressions[name]); else expressionNames.push_back(name);
                expressions[name] = m;
            }
        }
        if (strcmp(setting->GetPhysicsFileName(), "") != 0) {
            std::vector<csmByte> b = readFile(dir + setting->GetPhysicsFileName());
            if (!b.empty()) LoadPhysics(b.data(), (csmSizeInt)b.size());
        }
        if (strcmp(setting->GetPoseFileName(), "") != 0) {
            std::vector<csmByte> b = readFile(dir + setting->GetPoseFileName());
            if (!b.empty()) LoadPose(b.data(), (csmSizeInt)b.size());
        }
        if (setting->GetEyeBlinkParameterCount() > 0) _eyeBlink = CubismEyeBlink::Create(setting);

        _breath = CubismBreath::Create();
        csmVector<CubismBreath::BreathParameterData> breath;
        breath.PushBack(CubismBreath::BreathParameterData(idAngleX, 0.0f, 15.0f, 6.5345f, 0.5f));
        breath.PushBack(CubismBreath::BreathParameterData(idAngleY, 0.0f, 8.0f, 3.5345f, 0.5f));
        breath.PushBack(CubismBreath::BreathParameterData(idAngleZ, 0.0f, 10.0f, 5.5345f, 0.5f));
        breath.PushBack(CubismBreath::BreathParameterData(idBodyAngleX, 0.0f, 4.0f, 15.5345f, 0.5f));
        breath.PushBack(CubismBreath::BreathParameterData(ids->GetId(ParamBreath), 0.5f, 0.5f, 3.2345f, 0.5f));
        _breath->SetParameters(breath);

        for (int i = 0; i < setting->GetEyeBlinkParameterCount(); i++) eyeBlinkIds.PushBack(setting->GetEyeBlinkParameterId(i));
        for (int i = 0; i < setting->GetLipSyncParameterCount(); i++) lipSyncIds.PushBack(setting->GetLipSyncParameterId(i));
        if (lipSyncIds.GetSize() == 0) lipSyncIds.PushBack(ids->GetId(ParamMouthOpenY));   // most models use this
        if (eyeBlinkIds.GetSize() == 0) { eyeBlinkIds.PushBack(ids->GetId(ParamEyeLOpen)); eyeBlinkIds.PushBack(ids->GetId(ParamEyeROpen)); }

        csmMap<csmString, csmFloat32> layout;
        setting->GetLayoutMap(layout);
        _modelMatrix->SetupFromLayout(layout);
        _model->SaveParameters();

        for (int g = 0; g < setting->GetMotionGroupCount(); g++) {
            const char *group = setting->GetMotionGroupName(g);
            for (int i = 0; i < setting->GetMotionCount(group); i++) {
                std::string name = std::string(group) + "_" + std::to_string(i);
                std::vector<csmByte> b = readFile(dir + setting->GetMotionFileName(group, i));
                if (b.empty()) continue;
                CubismMotion *m = static_cast<CubismMotion *>(LoadMotion(b.data(), (csmSizeInt)b.size(), name.c_str(), NULL, NULL, setting, group, i));
                if (!m) { fprintf(stderr, "Live2D: could not load motion %s\n", setting->GetMotionFileName(group, i)); continue; }
                m->SetEffectIds(eyeBlinkIds, lipSyncIds);
                motions[name] = m;
            }
        }
        _motionManager->StopAllMotions();

        for (int i = 0; i < setting->GetTextureCount(); i++) texturePaths.push_back(dir + setting->GetTextureFileName(i));
        if (setting->GetMotionCount(idleGroup.c_str()) == 0) {   // no "Idle" group: fall back to one whose name contains "idle"
            idleGroup.clear();
            for (int g = 0; g < setting->GetMotionGroupCount(); g++) {
                std::string n = setting->GetMotionGroupName(g), low = n;
                for (auto &c : low) c = (char)tolower(c);
                if (low.find("idle") != std::string::npos) { idleGroup = n; break; }
            }
        }
        return true;
    }

    int startMotion(const char *group, int index, int priority) {
        auto it = motions.find(std::string(group) + "_" + std::to_string(index));
        if (it == motions.end()) return 0;
        if (priority >= 3) _motionManager->SetReservePriority(priority);
        else if (!_motionManager->ReserveMotion(priority)) return 0;
        _motionManager->StartMotionPriority(it->second, false, priority);
        return 1;
    }

    void update(float dt) {
        _dragManager->Update(dt);
        float dx = _dragManager->GetX(), dy = _dragManager->GetY();
        bool motionUpdated = false;
        _model->LoadParameters();
        if (_motionManager->IsFinished()) {
            int n = idleGroup.empty() ? 0 : setting->GetMotionCount(idleGroup.c_str());
            if (n > 0) startMotion(idleGroup.c_str(), rand() % n, 1);
        } else {
            motionUpdated = _motionManager->UpdateMotion(_model, dt);
        }
        _model->SaveParameters();

        if (!motionUpdated && _eyeBlink) _eyeBlink->UpdateParameters(_model, dt);
        if (_expressionManager) _expressionManager->UpdateMotion(_model, dt);

        _model->AddParameterValue(idAngleX, dx * 30);
        _model->AddParameterValue(idAngleY, dy * 30);
        _model->AddParameterValue(idAngleZ, dx * dy * -30);
        _model->AddParameterValue(idBodyAngleX, dx * 10);
        _model->AddParameterValue(idEyeBallX, dx);
        _model->AddParameterValue(idEyeBallY, dy);

        if (_breath) _breath->UpdateParameters(_model, dt);
        if (_physics) _physics->Evaluate(_model, dt);
        if (lip > 0) for (csmUint32 i = 0; i < lipSyncIds.GetSize(); i++) _model->AddParameterValue(lipSyncIds[i], lip, 1.0f);
        if (_pose) _pose->UpdateParameters(_model, dt);

        if (eyeWeight > 0) for (csmUint32 i = 0; i < eyeBlinkIds.GetSize(); i++) _model->SetParameterValue(eyeBlinkIds[i], eyeOpen, eyeWeight);
        CubismIdManager *ids = CubismFramework::GetIdManager();
        for (auto &kv : offsets) _model->AddParameterValue(ids->GetId(kv.first.c_str()), kv.second);

        _model->Update();
    }

    const csmModel *core() { return _model->GetModel(); }
    int motionFinished() { return _motionManager->IsFinished() ? 1 : 0; }
    void setWind(float x, float y) {
        if (!_physics) return;
        CubismPhysics::Options o = _physics->GetOptions();
        o.Wind.X = x; o.Wind.Y = y;
        _physics->SetOptions(o);
    }
    void setExpression(const char *name) {
        if (!name) { _expressionManager->StopAllMotions(); return; }
        auto it = expressions.find(name);
        if (it != expressions.end()) _expressionManager->StartMotion(it->second, false);
    }
};

extern "C" {

L2DModel *l2d_load(const char *path) {
    ensureFramework();
    L2DModel *m = new L2DModel();
    if (!m->load(path)) { delete m; return NULL; }
    return m;
}

void l2d_free(L2DModel *m) { delete m; }
void l2d_update(L2DModel *m, float dt) { m->update(dt); }

int l2d_motion_group_count(L2DModel *m) { return m->setting->GetMotionGroupCount(); }
const char *l2d_motion_group_name(L2DModel *m, int i) { return m->setting->GetMotionGroupName(i); }
int l2d_motion_count(L2DModel *m, const char *group) { return m->setting->GetMotionCount(group); }
int l2d_start_motion(L2DModel *m, const char *group, int index, int priority) { return m->startMotion(group, index, priority); }
int l2d_motion_finished(L2DModel *m) { return m->motionFinished(); }
void l2d_set_idle_group(L2DModel *m, const char *group) { m->idleGroup = group ? group : ""; }

void l2d_set_expression(L2DModel *m, const char *name) { m->setExpression(name); }
int l2d_expression_count(L2DModel *m) { return (int)m->expressionNames.size(); }
const char *l2d_expression_name(L2DModel *m, int i) { return m->expressionNames[i].c_str(); }

void l2d_set_look(L2DModel *m, float x, float y) { m->SetDragging(x, y); }
void l2d_set_lipsync(L2DModel *m, float v) { m->lip = v; }
void l2d_set_eyes(L2DModel *m, float open, float weight) { m->eyeOpen = open; m->eyeWeight = weight; }
void l2d_add_offset(L2DModel *m, const char *id, float v) { m->offsets[id] = v; }
void l2d_clear_offsets(L2DModel *m) { m->offsets.clear(); }
void l2d_set_physics_wind(L2DModel *m, float x, float y) { m->setWind(x, y); }

int l2d_parameter_count(L2DModel *m) { return csmGetParameterCount(m->core()); }
const char *l2d_parameter_id(L2DModel *m, int i) { return csmGetParameterIds(m->core())[i]; }
float l2d_parameter_min(L2DModel *m, int i) { return csmGetParameterMinimumValues(m->core())[i]; }
float l2d_parameter_max(L2DModel *m, int i) { return csmGetParameterMaximumValues(m->core())[i]; }
float l2d_parameter_default(L2DModel *m, int i) { return csmGetParameterDefaultValues(m->core())[i]; }

int l2d_texture_count(L2DModel *m) { return (int)m->texturePaths.size(); }
const char *l2d_texture_path(L2DModel *m, int i) { return m->texturePaths[i].c_str(); }

int l2d_hit_area_count(L2DModel *m) { return m->setting->GetHitAreasCount(); }
const char *l2d_hit_area_name(L2DModel *m, int i) { return m->setting->GetHitAreaName(i); }
int l2d_hit_area_drawable(L2DModel *m, int i) { return m->GetModel()->GetDrawableIndex(m->setting->GetHitAreaId(i)); }

int l2d_drawable_count(L2DModel *m) { return csmGetDrawableCount(m->core()); }
const int *l2d_render_orders(L2DModel *m) { return csmGetDrawableRenderOrders(m->core()); }
const int *l2d_texture_indices(L2DModel *m) { return csmGetDrawableTextureIndices(m->core()); }
const uint8_t *l2d_constant_flags(L2DModel *m) { return csmGetDrawableConstantFlags(m->core()); }
const uint8_t *l2d_dynamic_flags(L2DModel *m) { return csmGetDrawableDynamicFlags(m->core()); }
const float *l2d_opacities(L2DModel *m) { return csmGetDrawableOpacities(m->core()); }
const int *l2d_vertex_counts(L2DModel *m) { return csmGetDrawableVertexCounts(m->core()); }
const float *l2d_vertex_positions(L2DModel *m, int d) { return (const float *)csmGetDrawableVertexPositions(m->core())[d]; }
const float *l2d_vertex_uvs(L2DModel *m, int d) { return (const float *)csmGetDrawableVertexUvs(m->core())[d]; }
const int *l2d_index_counts(L2DModel *m) { return csmGetDrawableIndexCounts(m->core()); }
const uint16_t *l2d_indices(L2DModel *m, int d) { return csmGetDrawableIndices(m->core())[d]; }
const int *l2d_mask_counts(L2DModel *m) { return csmGetDrawableMaskCounts(m->core()); }
const int *l2d_masks(L2DModel *m, int d) { return csmGetDrawableMasks(m->core())[d]; }
const float *l2d_multiply_color(L2DModel *m, int d) { return (const float *)&csmGetDrawableMultiplyColors(m->core())[d]; }
const float *l2d_screen_color(L2DModel *m, int d) { return (const float *)&csmGetDrawableScreenColors(m->core())[d]; }
float l2d_model_opacity(L2DModel *m) { return m->GetModel()->GetModelOpacity(); }

} // extern "C"
