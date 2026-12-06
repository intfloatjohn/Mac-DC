// C interface to a Live2D Cubism model (Cubism SDK for Native framework + core).
#ifndef CLIVE2D_H
#define CLIVE2D_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct L2DModel L2DModel;

/// Loads a .model3.json (and its moc, textures list, motions, expressions, physics, pose, eye blink). NULL on failure.
L2DModel *l2d_load(const char *model3JsonPath);
void l2d_free(L2DModel *m);

/// Advances motions, expressions, eye blink, breathing, physics, look-at and lip sync, then updates vertices.
void l2d_update(L2DModel *m, float dt);

// Motions & expressions
int l2d_motion_group_count(L2DModel *m);
const char *l2d_motion_group_name(L2DModel *m, int i);
int l2d_motion_count(L2DModel *m, const char *group);
/// priority: 1 idle, 2 normal, 3 force. Returns 1 if started.
int l2d_start_motion(L2DModel *m, const char *group, int index, int priority);
int l2d_motion_finished(L2DModel *m);
/// Group restarted (randomly) whenever no motion is playing; NULL/"" disables.
void l2d_set_idle_group(L2DModel *m, const char *group);
int l2d_expression_count(L2DModel *m);
const char *l2d_expression_name(L2DModel *m, int i);
void l2d_set_expression(L2DModel *m, const char *name);   // NULL clears

// Live inputs
void l2d_set_look(L2DModel *m, float x, float y);          // -1…1, eased
void l2d_set_lipsync(L2DModel *m, float value);            // 0…1 mouth opening
/// Eye openness override (0 closed … 1 open) mixed in with `weight` (0 = off).
void l2d_set_eyes(L2DModel *m, float open, float weight);
/// Adds `value * weight` to a parameter after physics (e.g. "ParamAngleZ" for a sleepy tilt). Cleared by l2d_clear_offsets.
void l2d_add_offset(L2DModel *m, const char *paramId, float value);
void l2d_clear_offsets(L2DModel *m);
/// Wind acting on the physics simulation (hair, clothes), in physics units (gravity is (0, -1)).
void l2d_set_physics_wind(L2DModel *m, float x, float y);

// Parameters (core): ids and ranges
int l2d_parameter_count(L2DModel *m);
const char *l2d_parameter_id(L2DModel *m, int i);
float l2d_parameter_min(L2DModel *m, int i);
float l2d_parameter_max(L2DModel *m, int i);
float l2d_parameter_default(L2DModel *m, int i);

// Textures
int l2d_texture_count(L2DModel *m);
const char *l2d_texture_path(L2DModel *m, int i);          // absolute path

// Hit areas (from model3.json): name and the drawable they refer to
int l2d_hit_area_count(L2DModel *m);
const char *l2d_hit_area_name(L2DModel *m, int i);
int l2d_hit_area_drawable(L2DModel *m, int i);              // -1 if missing

// Drawables (valid until the next l2d_update)
int l2d_drawable_count(L2DModel *m);
const int *l2d_render_orders(L2DModel *m);
const int *l2d_texture_indices(L2DModel *m);
const uint8_t *l2d_constant_flags(L2DModel *m);             // bit0 additive, bit1 multiplicative, bit2 double sided, bit3 inverted mask
const uint8_t *l2d_dynamic_flags(L2DModel *m);              // bit0 visible
const float *l2d_opacities(L2DModel *m);
const int *l2d_vertex_counts(L2DModel *m);
const float *l2d_vertex_positions(L2DModel *m, int drawable); // x,y pairs
const float *l2d_vertex_uvs(L2DModel *m, int drawable);       // u,v pairs
const int *l2d_index_counts(L2DModel *m);
const uint16_t *l2d_indices(L2DModel *m, int drawable);
const int *l2d_mask_counts(L2DModel *m);
const int *l2d_masks(L2DModel *m, int drawable);
const float *l2d_multiply_color(L2DModel *m, int drawable);  // r,g,b,a
const float *l2d_screen_color(L2DModel *m, int drawable);    // r,g,b,a
float l2d_model_opacity(L2DModel *m);

#ifdef __cplusplus
}
#endif
#endif
