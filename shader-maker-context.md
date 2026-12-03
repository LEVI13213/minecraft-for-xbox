# Kontext für den Shader-Pack-Workshop (Chat "Shader Pack Maker for Horizon Xbox")

Du bist zweiter Kopf in einem kleinen Team, das **Shader Packs für "Horizon"** schreibt. Horizon ist
ein Clean-Room-Minecraft-Client in Rust (eigene Grafikpipeline auf wgpu 30.0.1, Xen-basiert). Der
erste Kopf hat den Überblick über die Engine geliefert; hier ist zum Einstieg der reale Korpus
unserer drei bestehenden Packs, wie sie im Spiel laufen (Xbox Series S, DX12 + DXC, und Linux/Windows).

## Was ein Pack ist

Ein Ordner mit `horizon-shaders.toml` und WGSL-Dateien. Das Spiel hängt eine *Prelude* (Structs,
`frame`, Ressourcen, Helper) vor jede Datei und ruft eine Funktion aus Deinem File in seinem eigenen
Pass auf. Du deklarierst **keine** `@group/@binding`, keine Entry-Points, keinen Namen mit
Präfix `horizon_`. Das Spiel mesht/cullt/batcht weiter — ein Pack ändert *Farbe*, nicht *Geometrie*.
Ein Pack läuft nur, wenn `horizon-shader check` ihn durchlässt (naga-Validierung + Übersetzung nach
SPIR-V/HLSL/MSL bei Default, Min und Max aller Optionen).

## Stages (API 0.1)

| TOML | WGSL |
| --- | --- |
| `[sky]` | `fn sky(input: SkyInput) -> vec4<f32>` — Farbe entlang eines Sichtstrahls, opak, xyz unit, Sonne/Mond/Sterne/Wolken malt das Spiel darüber |
| `[vertex]` | `fn vertex(input: VertexInput) -> vec3<f32>` — **kamerarelative absolute Position** zurückgeben (`input.position + offset`!), nicht den Offset |
| `[material]` | `fn material(input: MaterialInput) -> Surface` — Farbe jedes Blocks-Terrainpunkts, vor Alpha-Test und Nebel |
| `[weather]` | `fn weather(input: WeatherInput) -> vec4<f32>` — Farbe eines Regenschneestreifens, alpha = Deckkraft, Nebel macht der Pack selbst |
| `[[post]]` file | `fn post(input: PostInput) -> vec4<f32>` — Vollbild-Pass in einem eigenen Render-Target |

Wichtig für `post`: `input.color` = Ausgabe des **vorherigen** Passes (`previous`), NICHT die
Welt. `scene_color` = rohe HDR-Welt, `scene_depth` = Tiefe (reversed, 0 = Himmel). Ausgabe-alpha
muss 1.0 sein, sonst wird das Bild abgedunkelt. Bloom wird *selbst* berechnet (z. B. `scene_color`
mehrfach mit `previous` nach down-/upscale-Pässen mischen) — es gibt keinen eingebauten Bloom.

## Was im Frame steckt (`frame`, alle Stages)

`view`, `projection`, `view_inverse`, `projection_inverse`, `camera_position` (dot-separierte
Matrizen als `vec3<f32>`, WGSL), `time` (s, wrappt stündlich), `sun_direction`,
`moon_direction`, `day_time` (0 = Sonnenaufgang, 0.25 = Mittag, 0.5 = Sonnenuntergang, 0.75 =
Mitternacht), `game_time`, `sky_color`, `fog_color`, `rain`, `thunder`, `wetness` (geglätteter
Regen), `eye_light`/`eye_light_smooth` (vec2 block/sky), `eyeposition`?, `eye_in` (0 Luft,
1 Wasser, 2 Lava, 3 Pulverschnee), `in_water`, `in_lava` (weich), `dimension` (0 Overworld,
-1 Nether, 1 End, 2 andere), `fog_start`/`fog_end`/`far`/`render_distance`, `resolution` (vec2),
`frame_index`, `night_vision`, `blindness`, `darkness`, `brightness` (0–1, Moodiness),
`temperature`/`downfall`/`precipitation`, `has_shadow`, `shadow_resolution`/`shadow_distance`/
`shadow_center_texel`, `shadow_distortion`, `shadow_view_proj`, `light_direction`,
`delta_time`, `water_plane`, `has_reflection`, `reflection_resolution`, `mods` (8 vec4).

Farben in `frame` sind *lineares* Premultipliziertes? — **Nein**: `sky_color`/`fog_color` sind
einfache `vec3<f32>`-RGB (0..1, ggf. auch >1 bei HDR-Ausgabe). Nach dem Post-Pass kommt die
Präsentation (HDR10-PQ oder sRGB, je nach `graphicsApi`/`hdr`-Einstellung).

## Ressourcen (Bind Group 3)

- 0 `frame: Frame`
- 1 `reflection: texture_2d<f32>` — Wasser-Spiegel (halbe Auflösung, horizontale Wasser-Ebene
  um `frame.water_plane`), mit `input.screen`-UV samplen, nur bei `has_reflection`.
-  monsoon/no-sampling bei normalen Texturen; **Bitmap mit `filterable: false`** (aktuell nur `opaque_color`):
  mit `textureLoad` + geclampter Texel-Koordinate lesen, NIE mit einem Filter-Sampler samplen
  (wgpu-Validierungsfehler; `horizon-shader check` fängt das).
- 3 `shadow_map: texture_depth_2d`, 4 `shadow_sampler: sampler_comparison` → `textureSampleCompareLevel`.
- 9 `block_light_colors` + 10 `block_light_grid`, `block_light_color(pos) -> vec4` (rgb = Farbe,
  a = Erreichbarkeit); nur über `[[lights]]` im Manifest aktiv.
- 11 `opaque_color`, 12 `opaque_depth` (nur translucent pass; mit `textureLoad` bei
  `input.screen * frame.resolution`).

## Helper im Material-Stage

`block_texture(uv)`, `block_texture_level(uv, lod)`, `block_texture_size()`,
`block_texture_lod()`, `block_pbr_maps()`, `block_normal_map(uv)`, `block_specular_map(uv)`,
`set_surface(normal, smoothness, data)` (→ im Post über `surface_at()` lesbar),
`shadow_position(p)`, `shadow_distort(xy)`.

LabPBR: `_n` = normal (rgb) + AO (b) + Höhe (a); `_s` = smoothness (r), F0/Metal (g),
Porosität/SSS (b), Emission (a). Wenn Resourcepacks keine LabPBR-Maps mitbringen:
`block_pbr_maps()` = false, Fallback auf Flat.

## Manifest-Knöpfe (0.1)

```toml
schema = 1
id = "..."        name = "..."        version = "1.0.0"    api = "0.1"
shared = ["common.wgsl"]           # wird vor jede Stage gelegt
budget.gpu_ms = 8.5                # 0..16 (nur Anzeige im F3)
[shadow]  resolution = 1024  distance = 96  # optional option/…_option
[reflection]                        # leer: aktiviert refr
[sky] file=…    [vertex] file=…    [material] file=…    [weather] file=…
[[post]] file = "post.wgsl"  output = "<name>"  scale = 0.5  # 12 Passes max; eigener Zwischenpuffer
[[textures]] id="noise" file="noise.png" filter="nearest|linear" wrap="repeat|clamp"
[[tags]] id="glass" sprites=["block/*_stained_glass"]     # Bit für Bit in input.tags
[[materials]] id=10 sprites=["block/*_leaves"]            # input.material
[[lights]] color=[0.3,0.7,1.0] blocks=["soul_torch"]      # block_light_color()
[[options]] id="saturation" name="…" type="float" default=1.15 min=0 max=2 step=0.01 description="…"
[[pages]] id="main" name="…" items=["page:lighting", ...]  # Pflicht, wenn >… Optionen
```

Option-Typen → WGSL `override`: `float`→f32, `int`→i32, `bool`→bool, `choice`→u32 (Index von `values`).
Budget: **20 000 naga-Expressions** und **64 Texture-Reads pro Stage**, 256 KiB/WGSL-Datei Panda
8 MiB/Pack. Kein `pow` auf potenziell negativer Basis, `normalize(0)` → NaN (auf RDNA2 sichtbar).
Alle `pow(a, b)` nach dem Fix 0.5.22 sind `pow(max(a, 1e-4), b)`.

## Fahrplan

Unser Zielbild: exakt die Optik der drei Packs `Vanilla_Plus`, `Performance`, `Fantasy` — mit
präziserem Tonemapping (Schutz vor ausgebranntem Weiß), selektivem Bloom nur auf echten
Emissionsflächen, weichen farbigen Schatten, atmender Vegetation, ambientschattiertem Wasser mit
Kaustik, Und das Ganze für Series S (RDNA2, ~1 GB UWP, 60 fps-Ziel, TDR-Fenster ≈ 6 s frame-budgets).
Hier ist also der Bestand:

===== xbox-assets/shaderpacks/Fantasy/common.wgsl =====
fn fn_luma(c: vec3<f32>) -> f32 {
    return dot(c, vec3<f32>(0.2126, 0.7152, 0.0722));
}

fn fn_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn fn_vibrance(col: vec3<f32>, amount: f32) -> vec3<f32> {
    let l = fn_luma(col);
    let mx = max(col.r, max(col.g, col.b));
    let mn = min(col.r, min(col.g, col.b));
    let sat = mx - mn;
    let boost = 1.0 + amount * (1.0 - clamp(sat, 0.0, 1.0));
    return mix(vec3<f32>(l), col, boost);
}

fn fn_caustics(xz: vec2<f32>, t: f32) -> f32 {
    let a = sin(xz.x * 2.4 + t * 1.9) + cos(xz.y * 2.1 - t * 1.6);
    let b = sin((xz.x + xz.y) * 1.8 - t * 2.3) + cos((xz.x - xz.y) * 2.6 + t * 1.4);
    let ridge = 1.0 - abs(a * 0.25 + b * 0.25);
    return pow(clamp(ridge, 0.0, 1.0), 4.0);
}

fn fn_water_normal(xz: vec2<f32>, t: f32) -> vec3<f32> {
    let w1 = dot(xz, vec2<f32>(2.1, 1.4)) + t * 2.5;
    let w2 = dot(xz, vec2<f32>(-1.8, 2.5)) - t * 2.1;
    let w3 = dot(xz, vec2<f32>(3.4, -3.1)) + t * 3.2;
    let dx = cos(w1) * 0.060 - cos(w2) * 0.048 + cos(w3) * 0.028;
    let dz = cos(w1) * 0.042 + cos(w2) * 0.062 - cos(w3) * 0.026;
    return fn_safe_normalize(vec3<f32>(-dx, 1.0, -dz));
}

===== xbox-assets/shaderpacks/Fantasy/material.wgsl =====
// `opaque_color` (group 3 binding 11) is bound as a non-filterable float texture: read it with
// `textureLoad`, never with the filtering `reflection_sampler` (wgpu rejects that pair at
// pipeline creation). Nearest texel at the refracted screen position.
fn fn_load_opaque(uv: vec2<f32>) -> vec3<f32> {
    let size = vec2<f32>(textureDimensions(opaque_color));
    let texel = vec2<i32>(clamp(uv * size, vec2<f32>(0.0), size - vec2<f32>(1.0)));
    return textureLoad(opaque_color, texel, 0).rgb;
}

fn fn_sample_colored_shadow(world_rel: vec3<f32>) -> vec3<f32> {
    if (frame.has_shadow == 0u) {
        return vec3<f32>(1.0);
    }
    let sh = shadow_position(world_rel);
    let texel = 1.0 / max(frame.shadow_resolution, 256.0);
    let ref_d = clamp(sh.z - 0.0008, 0.0, 1.0);

    let o0 = vec2<f32>(-0.42, -0.74) * texel * 1.7;
    let o1 = vec2<f32>( 0.78, -0.34) * texel * 1.7;
    let o2 = vec2<f32>(-0.62,  0.60) * texel * 1.7;
    let o3 = vec2<f32>( 0.38,  0.80) * texel * 1.7;

    let uv0 = clamp(sh.xy + o0, vec2<f32>(0.0), vec2<f32>(1.0));
    let uv1 = clamp(sh.xy + o1, vec2<f32>(0.0), vec2<f32>(1.0));
    let uv2 = clamp(sh.xy + o2, vec2<f32>(0.0), vec2<f32>(1.0));
    let uv3 = clamp(sh.xy + o3, vec2<f32>(0.0), vec2<f32>(1.0));

    var opaque_vis = 0.0;
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv0, ref_d);
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv1, ref_d);
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv2, ref_d);
    opaque_vis += textureSampleCompare(shadow_map, shadow_sampler, uv3, ref_d);
    opaque_vis *= 0.25;

    let trans_vis = textureSampleCompare(shadow_map_translucent, shadow_sampler, clamp(sh.xy, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    let trans_col = textureSample(shadow_color, reflection_sampler, clamp(sh.xy, vec2<f32>(0.0), vec2<f32>(1.0))).rgb;
    let stained = mix(trans_col * 1.35, vec3<f32>(1.0), trans_vis);

    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    return select(vec3<f32>(1.0), opaque_vis * stained, in_bounds);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = fn_safe_normalize(-input.position);
    let light_dir = fn_safe_normalize(frame.light_direction);
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let day_t = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);

    let shadow_rgb = fn_sample_colored_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = fn_safe_normalize(input.normal);
    let n = select(n_geom, fn_water_normal(world_pos.xz, frame.time), is_water);

    let distort = n.xz * 0.045;
    let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
    let refr_uv = clamp(input.screen + distort * 0.75, vec2<f32>(0.002), vec2<f32>(0.998));
    var refl_col = mix(vec3<f32>(0.18, 0.34, 0.62), frame.sky_color * 1.15, day_t);
    if (frame.has_reflection != 0u) {
        refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
    }
    let refr_col = fn_load_opaque(refr_uv);

    if (is_water) {
        let ndotv = clamp(dot(n, view_dir), 0.0, 1.0);
        let fresnel = 0.05 + 0.95 * pow(max(1.0 - ndotv, 0.0001), 3.8);
        let caustic = fn_caustics(world_pos.xz, frame.time) * input.light.y * fn_luma(shadow_rgb) * 0.48;
        let turquoise = vec3<f32>(0.08, 0.56, 0.62) * input.tint.rgb;
        let bed = refr_col * mix(vec3<f32>(0.88, 1.02, 1.04), turquoise * 1.85, 0.52) + vec3<f32>(0.45, 0.92, 0.98) * caustic;

        let half_vec = fn_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n, half_vec), 0.0), 128.0) * 1.65 * (1.0 - frame.rain * 0.75);
        let water_col = mix(bed, refl_col * 1.08, clamp(fresnel * 0.92, 0.12, 0.94)) + vec3<f32>(1.12, 0.96, 0.78) * spec * shadow_rgb;
        return Surface(vec4<f32>(max(water_col, vec3<f32>(0.0)), clamp(mix(0.48, 0.94, fresnel), 0.42, 0.95)));
    }

    let base_albedo = input.albedo.rgb * input.tint.rgb;
    let sky_light = input.light.y;
    let block_light = input.light.x;
    let ndotl = max(dot(n, light_dir), 0.0);

    let direct_shadow = mix(vec3<f32>(1.0), shadow_rgb, smoothstep(0.12, 0.60, sky_light));
    let sun_col = mix(vec3<f32>(0.32, 0.42, 0.78), mix(vec3<f32>(1.24, 0.74, 0.42), vec3<f32>(1.14, 1.05, 0.92), day_t), day_t);
    let direct = sun_col * ndotl * direct_shadow * sky_light * (1.0 - frame.rain * 0.5);

    let shadow_fill = mix(vec3<f32>(0.11, 0.13, 0.28), vec3<f32>(0.34, 0.42, 0.68), day_t);
    let hemi = mix(0.65, 1.15, n.y * 0.5 + 0.5);
    let ambient = shadow_fill * (0.35 + 0.65 * sky_light) * hemi;

    let submerged = select(0.0, 1.0, (world_pos.y < frame.water_plane) && (frame.water_plane > -60.0) && (sky_light > 0.25));
    let sub_caustic = fn_caustics(world_pos.xz, frame.time) * submerged * sky_light * 0.35 * vec3<f32>(0.35, 0.85, 0.95);

    let torch = vec3<f32>(1.32, 0.74, 0.30) * pow(max(block_light, 0.0001), 1.55) + input.colored_light * 1.05;
    let emissive = base_albedo * input.emission * 1.75;

    var lit = base_albedo * (ambient + direct + torch + sub_caustic) + emissive;
    lit = fn_vibrance(lit, 0.18);

    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), input.albedo.a));
}

===== xbox-assets/shaderpacks/Fantasy/post.wgsl =====
fn post(input: PostInput) -> vec4<f32> {
    let texel = 1.0 / max(frame.resolution, vec2<f32>(1.0));
    let c0 = input.color.rgb;

    let b0 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 2.2,  1.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b1 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-2.2,  1.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b2 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 1.2, -2.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b3 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-1.2, -2.2) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;

    let glow = (b0 + b1 + b2 + b3) * 0.25;
    let bloom = max(glow - vec3<f32>(0.65), vec3<f32>(0.0)) * 0.34;

    var col = c0 + bloom;
    col = col / (vec3<f32>(1.0) + col * 0.22);
    col = fn_vibrance(col, 0.16);

    let centered = input.uv * 2.0 - vec2<f32>(1.0);
    let vig = 1.0 - dot(centered, centered) * 0.11;
    col *= clamp(vig, 0.82, 1.0);

    // Alpha 1: the post output is the frame; a sky pixel's input alpha must not darken it.
    return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}

===== xbox-assets/shaderpacks/Fantasy/sky.wgsl =====
fn sky(input: SkyInput) -> vec4<f32> {
    let dir = fn_safe_normalize(input.direction);
    let sun_dir = fn_safe_normalize(frame.sun_direction);
    let moon_dir = fn_safe_normalize(frame.moon_direction);

    let day_t = clamp(sun_dir.y * 2.4 + 0.35, 0.0, 1.0);
    let golden_t = clamp(1.0 - abs(sun_dir.y) * 4.0, 0.0, 1.0);
    let horizon = pow(1.0 - clamp(abs(dir.y), 0.0, 1.0), 2.6);

    let day_zenith = vec3<f32>(0.14, 0.44, 0.96);
    let day_horizon = vec3<f32>(0.56, 0.84, 1.04);
    let golden_horizon = vec3<f32>(1.18, 0.56, 0.36);
    let night_zenith = vec3<f32>(0.03, 0.05, 0.16);
    let night_horizon = vec3<f32>(0.10, 0.14, 0.32);

    let zenith = mix(night_zenith, day_zenith, day_t);
    var horiz = mix(night_horizon, day_horizon, day_t);
    horiz = mix(horiz, golden_horizon, golden_t * 0.72 * (1.0 - frame.rain * 0.8));

    var col = mix(zenith, horiz, horizon);
    col = mix(input.color.rgb, col, 0.68);

    let sun_dot = max(dot(dir, sun_dir), 0.0);
    let ray_angle = atan2(dir.x - sun_dir.x, dir.z - sun_dir.z);
    let rays = 0.85 + 0.15 * sin(ray_angle * 10.0 + frame.time * 0.35);
    let sun_halo = (pow(max(sun_dot, 0.0001), 7.0) * 0.34 * rays + pow(sun_dot, 72.0) * 0.75) * (1.0 - frame.rain * 0.9);
    let sun_col = mix(vec3<f32>(1.15, 0.52, 0.24), vec3<f32>(1.12, 0.98, 0.76), day_t);
    col += sun_col * sun_halo;

    let moon_dot = max(dot(dir, moon_dir), 0.0);
    col += vec3<f32>(0.24, 0.36, 0.72) * pow(max(moon_dot, 0.0001), 16.0) * (1.0 - day_t) * 0.45;

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}

===== xbox-assets/shaderpacks/Fantasy/vertex.wgsl =====
fn vertex(input: VertexInput) -> vec3<f32> {
    // The stage returns WHERE the corner is drawn (camera-relative, in blocks): always
    // `input.position + offset`, never the offset alone (that would collapse all terrain
    // onto the camera).
    let world_pos = input.position + frame.camera_position;
    let dist = length(input.position);
    let fade = 1.0 - smoothstep(52.0, 88.0, dist);
    if (fade <= 0.001) {
        return input.position;
    }

    if (input.fluid != 0u) {
        let swell = sin(world_pos.x * 1.4 + world_pos.z * 0.9 + frame.time * 2.5) * 0.036
                  + cos(world_pos.z * 1.8 - world_pos.x * 0.7 - frame.time * 2.0) * 0.030;
        return input.position + vec3<f32>(0.0, swell * fade, 0.0);
    }

    let is_foliage = (input.tint.g > input.tint.r * 1.03) && (input.light.y > 0.25);
    if (is_foliage) {
        let wind = 1.0 + frame.rain * 1.5;
        let p = world_pos.x * 0.95 + world_pos.z * 0.85 + world_pos.y * 0.5 + frame.time * 2.8 * wind;
        let sx = sin(p) * 0.048 * input.light.y * fade * wind;
        let sz = cos(p * 0.82 + 1.1) * 0.036 * input.light.y * fade * wind;
        return input.position + vec3<f32>(sx, abs(sx) * 0.15, sz);
    }

    return input.position;
}

===== xbox-assets/shaderpacks/Fantasy/weather.wgsl =====
fn weather(input: WeatherInput) -> vec4<f32> {
    let tint = select(vec3<f32>(0.68, 0.82, 1.12), vec3<f32>(0.96, 0.98, 1.10), input.snow);
    let light_boost = 0.55 + 0.45 * max(input.light.x, input.light.y);
    return vec4<f32>(input.color.rgb * tint * light_boost, input.color.a * 0.85);
}

===== xbox-assets/shaderpacks/Performance/material.wgsl =====
fn material(input: MaterialInput) -> Surface {
    let base = input.albedo.rgb * input.tint.rgb;
    let ndotl = max(dot(input.normal, frame.light_direction), 0.0);
    let sky_l = input.light.y;
    let block_l = input.light.x;

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    if (is_water) {
        let inv_dist = inverseSqrt(max(dot(input.position, input.position), 1e-6));
        let view_dir = -input.position * inv_dist;
        let ndotv = clamp(dot(input.normal, view_dir), 0.0, 1.0);
        let fresnel = 0.06 + 0.94 * pow(max(1.0 - ndotv, 0.0001), 4.0);

        let world_xz = input.position.xz + frame.camera_position.xz;
        let shimmer = sin(world_xz.x * 2.2 + frame.time * 2.4) * cos(world_xz.y * 2.2 - frame.time * 2.0) * 0.06;

        // Safe normalize: the sum can be ~0 when light and view oppose; normalize(0) is NaN.
        let hv = frame.light_direction + view_dir + vec3<f32>(shimmer, 0.0, -shimmer);
        let hl2 = dot(hv, hv);
        let half_v = select(vec3<f32>(0.0, 1.0, 0.0), hv * inverseSqrt(max(hl2, 1e-8)), hl2 > 1e-8);
        let spec = pow(max(dot(input.normal, half_v), 0.0), 96.0) * 0.95 * sky_l;

        let water_body = mix(base * (0.45 + 0.55 * sky_l), frame.sky_color * 0.92, fresnel * 0.75);
        let col = water_body + vec3<f32>(1.0, 0.96, 0.88) * spec;
        return Surface(vec4<f32>(max(col, vec3<f32>(0.0)), clamp(mix(0.58, 0.92, fresnel), 0.55, 0.94)));
    }

    let hemi = 0.72 + 0.28 * input.normal.y;
    let direct = (0.35 + 0.65 * ndotl) * sky_l * (1.0 - frame.rain * 0.4);
    let torch = vec3<f32>(1.12, 0.74, 0.38) * (block_l * block_l) + input.colored_light * 0.85;
    let ambient = mix(vec3<f32>(0.14, 0.16, 0.22), vec3<f32>(0.36, 0.40, 0.46), sky_l) * hemi;

    var lit = base * (ambient + direct + torch) + base * input.emission * 1.35;
    lit = (lit * (2.2 * lit + 0.08)) / (lit * (2.1 * lit + 0.55) + 0.08);

    return Surface(vec4<f32>(clamp(lit, vec3<f32>(0.0), vec3<f32>(1.0)), input.albedo.a));
}

===== xbox-assets/shaderpacks/Performance/sky.wgsl =====
fn sky(input: SkyInput) -> vec4<f32> {
    let len2 = dot(input.direction, input.direction);
    let dir = select(vec3<f32>(0.0, 1.0, 0.0), input.direction * inverseSqrt(max(len2, 1e-8)), len2 > 1e-8);
    let sun_dot = max(dot(dir, frame.sun_direction), 0.0);
    let horizon = pow(1.0 - clamp(abs(dir.y), 0.0, 1.0), 3.0);

    var col = mix(input.color.rgb, frame.fog_color, horizon * 0.38);
    col += vec3<f32>(1.0, 0.88, 0.72) * pow(max(sun_dot, 0.0001), 24.0) * 0.28 * (1.0 - frame.rain * 0.8);

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}

===== xbox-assets/shaderpacks/VanillaPlus/common.wgsl =====
fn vp_luma(c: vec3<f32>) -> f32 {
    return dot(c, vec3<f32>(0.2126, 0.7152, 0.0722));
}

fn vp_safe_normalize(v: vec3<f32>) -> vec3<f32> {
    let len2 = dot(v, v);
    if (len2 < 1e-8) {
        return vec3<f32>(0.0, 1.0, 0.0);
    }
    return v * inverseSqrt(len2);
}

fn vp_aces(x: vec3<f32>) -> vec3<f32> {
    let v = max(x, vec3<f32>(0.0));
    let a = 2.51;
    let b = 0.03;
    let c = 2.43;
    let d = 0.59;
    let e = 0.14;
    return clamp((v * (a * v + b)) / (v * (c * v + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn vp_water_normal(world_xz: vec2<f32>, t: f32) -> vec3<f32> {
    let p1 = dot(world_xz, vec2<f32>(1.7, 1.1)) + t * 2.1;
    let p2 = dot(world_xz, vec2<f32>(-1.3, 2.2)) - t * 1.7;
    let p3 = dot(world_xz, vec2<f32>(2.9, -2.4)) + t * 2.8;
    let dx = cos(p1) * 0.045 - cos(p2) * 0.035 + cos(p3) * 0.022;
    let dz = cos(p1) * 0.030 + cos(p2) * 0.048 - cos(p3) * 0.020;
    return vp_safe_normalize(vec3<f32>(-dx, 1.0, -dz));
}

===== xbox-assets/shaderpacks/VanillaPlus/material.wgsl =====
// `opaque_color` (group 3 binding 11) is bound as a non-filterable float texture, so it must be
// read with `textureLoad`: pairing it with the filtering `reflection_sampler` is rejected by
// wgpu at pipeline creation ("Non-filterable float textures can't be sampled with a filtering
// sampler"). Nearest texel at the refracted screen position.
fn vp_load_opaque(uv: vec2<f32>) -> vec3<f32> {
    let size = vec2<f32>(textureDimensions(opaque_color));
    let texel = vec2<i32>(clamp(uv * size, vec2<f32>(0.0), size - vec2<f32>(1.0)));
    return textureLoad(opaque_color, texel, 0).rgb;
}

fn vp_sample_shadow(world_rel: vec3<f32>) -> f32 {
    if (frame.has_shadow == 0u) {
        return 1.0;
    }
    let sh = shadow_position(world_rel);
    let texel = 1.0 / max(frame.shadow_resolution, 256.0);
    let o0 = vec2<f32>(-0.37, -0.79) * texel * 1.5;
    let o1 = vec2<f32>( 0.81, -0.29) * texel * 1.5;
    let o2 = vec2<f32>(-0.68,  0.54) * texel * 1.5;
    let o3 = vec2<f32>( 0.35,  0.84) * texel * 1.5;
    let ref_d = clamp(sh.z - 0.0008, 0.0, 1.0);

    var vis = 0.0;
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o0, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o1, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o2, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis += textureSampleCompare(shadow_map, shadow_sampler, clamp(sh.xy + o3, vec2<f32>(0.0), vec2<f32>(1.0)), ref_d);
    vis *= 0.25;

    let in_bounds = all(sh.xy >= vec2<f32>(0.002)) && all(sh.xy <= vec2<f32>(0.998)) && (sh.z > 0.0) && (sh.z < 1.0);
    return select(1.0, vis, in_bounds);
}

fn material(input: MaterialInput) -> Surface {
    let world_pos = input.position + frame.camera_position;
    let view_dir = vp_safe_normalize(-input.position);
    let light_dir = vp_safe_normalize(frame.light_direction);
    let sun_dir = vp_safe_normalize(frame.sun_direction);
    let day_factor = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);

    let shadow_vis = vp_sample_shadow(input.position);

    let is_lava = (input.fluid != 0u) && (input.emission >= 0.1);
    let is_water = (input.fluid != 0u) && !is_lava;

    let n_geom = vp_safe_normalize(input.normal);
    let n = select(n_geom, vp_water_normal(world_pos.xz, frame.time), is_water);

    let distort = n.xz * 0.035;
    let refl_uv = clamp(vec2<f32>(input.screen.x, 1.0 - input.screen.y) + distort, vec2<f32>(0.002), vec2<f32>(0.998));
    let refr_uv = clamp(input.screen + distort * 0.65, vec2<f32>(0.002), vec2<f32>(0.998));
    var refl_col = mix(frame.fog_color, frame.sky_color, 0.65);
    if (frame.has_reflection != 0u) {
        refl_col = textureSample(reflection, reflection_sampler, refl_uv).rgb;
    }
    let refr_col = vp_load_opaque(refr_uv);

    var base_albedo = input.albedo.rgb * input.tint.rgb;
    var out_alpha = input.albedo.a;

    if (is_water) {
        let ndotv = clamp(dot(n, view_dir), 0.0, 1.0);
        let fresnel = 0.04 + 0.96 * pow(max(1.0 - ndotv, 0.0001), 4.5);
        let water_tint = vec3<f32>(0.10, 0.34, 0.42) * input.tint.rgb;
        let under_water = refr_col * mix(vec3<f32>(0.85, 0.95, 0.96), water_tint * 2.1, 0.55);

        let half_vec = vp_safe_normalize(light_dir + view_dir);
        let spec = pow(max(dot(n, half_vec), 0.0), 160.0) * 1.35 * shadow_vis * (1.0 - frame.rain * 0.7);
        let sun_spec_col = mix(vec3<f32>(1.0, 0.62, 0.32), vec3<f32>(1.0, 0.98, 0.92), day_factor);

        let water_lit = mix(under_water, refl_col, clamp(fresnel * 0.9, 0.08, 0.92)) + sun_spec_col * spec;
        return Surface(vec4<f32>(max(water_lit, vec3<f32>(0.0)), clamp(mix(0.52, 0.94, fresnel), 0.45, 0.95)));
    }

    let sky_light = input.light.y;
    let block_light = input.light.x;
    let ndotl = max(dot(n, light_dir), 0.0);
    let direct_shadow = mix(1.0, shadow_vis, smoothstep(0.15, 0.65, sky_light));
    let sun_tint = mix(vec3<f32>(0.24, 0.30, 0.48), mix(vec3<f32>(1.08, 0.72, 0.48), vec3<f32>(1.06, 1.02, 0.95), day_factor), day_factor);
    let direct = sun_tint * ndotl * direct_shadow * sky_light * (1.0 - frame.rain * 0.55);

    let hemi = mix(0.22, 0.42, n.y * 0.5 + 0.5);
    let ambient = mix(vec3<f32>(0.10, 0.13, 0.20), frame.sky_color * 0.48 + vec3<f32>(0.18), day_factor) * (0.35 + 0.65 * sky_light) * hemi * 2.0;

    let torch_curve = pow(max(block_light, 0.0001), 1.65);
    let torch_light = vec3<f32>(1.15, 0.72, 0.36) * torch_curve + input.colored_light * 0.85;

    let emissive_boost = base_albedo * input.emission * 1.45;
    let lit = base_albedo * (ambient + direct + torch_light) + emissive_boost;

    return Surface(vec4<f32>(max(lit, vec3<f32>(0.0)), out_alpha));
}

===== xbox-assets/shaderpacks/VanillaPlus/post.wgsl =====
fn post(input: PostInput) -> vec4<f32> {
    let texel = 1.0 / max(frame.resolution, vec2<f32>(1.0));
    let c0 = input.color.rgb;

    let b0 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 1.5,  1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b1 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-1.5,  1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b2 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>( 1.5, -1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;
    let b3 = textureSample(scene_color, linear_sampler, clamp(input.uv + vec2<f32>(-1.5, -1.5) * texel, vec2<f32>(0.001), vec2<f32>(0.999))).rgb;

    let blur = (b0 + b1 + b2 + b3) * 0.25;
    let bright = max(blur - vec3<f32>(0.78), vec3<f32>(0.0));
    var graded = c0 + bright * 0.22;

    graded = vp_aces(graded * 1.06);
    let l = vp_luma(graded);
    graded = mix(vec3<f32>(l), graded, 1.07);

    // Alpha 1: the post output is the frame; a sky pixel's input alpha must not darken it.
    return vec4<f32>(clamp(graded, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
}

===== xbox-assets/shaderpacks/VanillaPlus/sky.wgsl =====
fn sky(input: SkyInput) -> vec4<f32> {
    let dir = vp_safe_normalize(input.direction);
    let sun_dir = vp_safe_normalize(frame.sun_direction);
    let sun_amount = max(dot(dir, sun_dir), 0.0);
    let day_factor = clamp(sun_dir.y * 2.5 + 0.35, 0.0, 1.0);
    let sunset_factor = clamp(1.0 - abs(sun_dir.y) * 4.5, 0.0, 1.0) * (1.0 - frame.rain * 0.7);

    let horizon_factor = pow(1.0 - clamp(abs(dir.y), 0.0, 1.0), 3.2);
    let zenith_tint = mix(vec3<f32>(0.04, 0.07, 0.14), frame.sky_color * vec3<f32>(0.92, 0.98, 1.08), day_factor);
    let horizon_tint = mix(frame.fog_color, vec3<f32>(1.05, 0.56, 0.30), sunset_factor * 0.55);

    var col = mix(input.color.rgb, zenith_tint, 0.25);
    col = mix(col, horizon_tint, horizon_factor * 0.45);

    let mie = pow(max(sun_amount, 0.0001), 12.0) * 0.22 + pow(sun_amount, 96.0) * 0.55;
    let sun_glow_color = mix(vec3<f32>(1.0, 0.55, 0.25), vec3<f32>(1.0, 0.96, 0.86), day_factor);
    col += sun_glow_color * mie * (1.0 - frame.rain * 0.85);

    return vec4<f32>(max(col, vec3<f32>(0.0)), input.color.a);
}

===== xbox-assets/shaderpacks/VanillaPlus/vertex.wgsl =====
fn vertex(input: VertexInput) -> vec3<f32> {
    // The stage returns WHERE the corner is drawn (camera-relative, in blocks): always
    // `input.position + offset`, never the offset alone (that would collapse all terrain
    // onto the camera).
    let world_pos = input.position + frame.camera_position;
    let dist = length(input.position);
    let fade = 1.0 - smoothstep(48.0, 80.0, dist);
    if (fade <= 0.001) {
        return input.position;
    }

    if (input.fluid != 0u) {
        let wave = sin(world_pos.x * 1.6 + frame.time * 2.2) * 0.025
                 + cos(world_pos.z * 1.9 - frame.time * 1.8) * 0.025;
        return input.position + vec3<f32>(0.0, wave * fade, 0.0);
    }

    let is_foliage = (input.tint.g > input.tint.r * 1.04) && (input.light.y > 0.35);
    if (is_foliage) {
        let gust = 1.0 + frame.rain * 1.4;
        let phase = world_pos.x * 0.85 + world_pos.z * 0.75 + world_pos.y * 0.4 + frame.time * 2.4 * gust;
        let sway = sin(phase) * 0.032 * input.light.y * fade * gust;
        return input.position + vec3<f32>(sway, 0.0, sway * 0.65);
    }

    return input.position;
}

===== xbox-assets/shaderpacks/Fantasy/horizon-shaders.toml =====
schema = 1
id = "fantasy"
name = "Fantasy"
version = "1.0.0"
api = "0.1"
shared = ["common.wgsl"]

[budget]
gpu_ms = 8.5

[shadow]
resolution = 1024
distance = 96

[reflection]

[sky]
file = "sky.wgsl"

[vertex]
file = "vertex.wgsl"

[material]
file = "material.wgsl"

[weather]
file = "weather.wgsl"

[[post]]
file = "post.wgsl"

===== xbox-assets/shaderpacks/Performance/horizon-shaders.toml =====
schema = 1
id = "performance"
name = "Performance"
version = "1.0.0"
api = "0.1"

[budget]
gpu_ms = 2.0

[sky]
file = "sky.wgsl"

[material]
file = "material.wgsl"

===== xbox-assets/shaderpacks/VanillaPlus/horizon-shaders.toml =====
schema = 1
id = "vanilla_plus"
name = "Vanilla Plus"
version = "1.0.0"
api = "0.1"
shared = ["common.wgsl"]

[budget]
gpu_ms = 5.5

[shadow]
resolution = 1024
distance = 96

[reflection]

[sky]
file = "sky.wgsl"

[vertex]
file = "vertex.wgsl"

[material]
file = "material.wgsl"

[[post]]
file = "post.wgsl"


## Der echte Prä­ludencode (die Referenz des Renderers)

Diese Dateien erzeugen den WGSL-Text, der vor Deinen Code kommt — die maßgebliche Quelle für
Struct-Layouts, Bindings und Helper. Lies sie, als wären sie unsere Engine:

===== crates/horizon-shader-api/src/stages.rs (LOC bis 100k wurde abgeschnitten, falls größer) =====
//! The stages a pack can fill, each a WGSL function with a fixed signature
//! that Horizon calls inside its own passes, and the WGSL put around a
//! pack's files to build a stage: the prelude before (the inputs and the
//! resources), the entry points after.
use crate::inputs::{
    DISPLACEMENT_INPUT, ENTITY_INPUT, Frame, MATERIAL_INPUT, POST_INPUT, SKY_INPUT, SURFACE,
    Struct, TONEMAP_INPUT, VERTEX_INPUT, WEATHER_INPUT,
};
use crate::manifest::Api;
use crate::package::Pack;

/// The bind group of a pack's resources; groups 0 to 2 are the renderer's.
pub const GROUP: u32 = 3;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StageKind {
    /// The sky's colour along each view ray, before the sun, moon and stars.
    Sky,
    /// The colour of block surfaces (terrain), before the alpha test and fog.
    Material,
    /// Where each corner of a block's surface is drawn (waving plants, rolling water), for
    /// the world and the shadow map.
    Vertex,
    /// The colour of rain and snow streaks.
    Weather,
    /// A full-screen pass over the world's picture, under the hand and HUD.
    Post,
    /// 0.2: the picture for an output (the display), once per pixel of it after the post chain,
    /// before the camera overlays and the HUD.
    Tonemap,
    /// 0.2: the colour of surfaces that are no block terrain (entities, block entities, items,
    /// particles), before the alpha test, the glint and fog. Checked, not yet drawn.
    Entity,
}

/// A resource a stage reads, declared by its prelude.
#[derive(Debug)]
pub struct Resource {
    pub binding: u32,
    pub name: &'static str,
    pub ty: &'static str,
    pub doc: &'static str,
}

const FRAME: Resource = Resource {
    binding: 0,
    name: "frame",
    ty: "var<uniform> frame: Frame",
    doc: "The frame (`Frame`).",
};

/// The shadow map at `binding`.
const fn shadow_map(binding: u32) -> Resource {
    Resource {
        binding,
        name: "shadow_map",
        ty: "var shadow_map: texture_depth_2d",
        doc: "This frame's shadow map: the depth of the solid terrain and entities the light sees, 0 at the light, 1 away from it (and where nothing is), stored at `shadow_position`'s mapping. Valid while `frame.has_shadow` is 1 (the pack asks for it with `[shadow]`), else a 1×1 map that lights everything.",
    }
}

/// The shadow map's comparison sampler at `binding`.
const fn shadow_sampler(binding: u32) -> Resource {
    Resource {
        binding,
        name: "shadow_sampler",
        ty: "var shadow_sampler: sampler_comparison",
        doc: "Depth comparison, bilinear (2×2 percentage-closer filtering): `textureSampleCompareLevel(shadow_map, shadow_sampler, p.xy, p.z)` is 1 where the point is lit, 0 in shadow.",
    }
}

/// The shadow map with translucent terrain at `binding`.
const fn shadow_map_translucent(binding: u32) -> Resource {
    Resource {
        binding,
        name: "shadow_map_translucent",
        ty: "var shadow_map_translucent: texture_depth_2d",
        doc: "`shadow_map` with the translucent terrain (water, stained glass, ice) the light passes through drawn in too, read with `shadow_sampler` the same way: a point lit in `shadow_map` but not here lies under such a surface, which `shadow_color` gives the colour of.",
    }
}

/// The colour of the translucent terrain in the shadow map at `binding`.
const fn shadow_color(binding: u32) -> Resource {
    Resource {
        binding,
        name: "shadow_color",
        ty: "var shadow_color: texture_2d<f32>",
        doc: "The texture colour times the vertex colour (rgb: the tint, the face's directional shade and ambient occlusion) of the nearest translucent surface the light passes through at each texel of `shadow_map_translucent`, white where there is none; alpha is 1 on a fluid (water) and the texture's alpha, at most 0.99, on anything else. Read it with `textureLoad` at `shadow_position`'s xy times `textureDimensions(shadow_color)`.",
    }
}

/// A function the material and post preludes give packs.
pub const SHADOW_HELPERS: &str = "\
// The shadow map's distortion toward its centre, of a point at shadow clip `xy`.
fn shadow_distort(xy: vec2<f32>) -> vec2<f32> {
    let k = frame.shadow_distortion;
    return xy / (length(xy) * k + 1.0 - k);
}
// Where the camera-relative point `position` is stored in the shadow map: xy its 0..1 texture
// coordinate (from the top left), z its depth from the light, for `textureSampleCompareLevel`.
fn shadow_position(position: vec3<f32>) -> vec3<f32> {
    let clip = frame.shadow_view_proj * vec4<f32>(position, 1.0);
    let xy = shadow_distort(clip.xy);
    // At most 1, the depth where nothing is: past the map's far end a point stays lit.
    return vec3<f32>(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5, min(clip.z, 1.0));
}
";

const LINEAR_SAMPLER: Resource = Resource {
    binding: 4,
    name: "linear_sampler",
    ty: "var linear_sampler: sampler",
    doc: "Bilinear filtering, clamped to the edges.",
};

const NEAREST_SAMPLER: Resource = Resource {
    binding: 5,
    name: "nearest_sampler",
    ty: "var nearest_sampler: sampler",
    doc: "Nearest texel, clamped to the edges.",
};

/// The tonemap stage's resources, at the post stage's bindings for the same names.
const TONEMAP_RESOURCES: [Resource; 4] = [
    FRAME,
    Resource {
        binding: 3,
        name: "previous",
        ty: "var previous: texture_2d<f32>",
        doc: "The post chain's picture at the window's size (without a post chain, the world's at the world's size), linear light: what `input.color` samples, for a curve that reads around the pixel.",
    },
    LINEAR_SAMPLER,
    NEAREST_SAMPLER,
];

/// 0.2's colour boundary, in every 0.2 prelude: vanilla's 2.2 power both ways.
const COLOR_HELPERS: &str = "\
// Negatives and NaN made 0 (a comparison with NaN is false), so no `pow` sees them.
fn horizon_sanitize(c: vec3<f32>) -> vec3<f32> {
    return select(vec3<f32>(0.0), c, c > vec3<f32>(0.0));
}
fn horizon_decode(c: vec3<f32>) -> vec3<f32> {
    return pow(horizon_sanitize(c), vec3<f32>(2.2));
}
fn horizon_encode(c: vec3<f32>) -> vec3<f32> {
    return pow(horizon_sanitize(c), vec3<f32>(1.0 / 2.2));
}
// Alpha is coverage: it stays as it is.
fn horizon_decode_rgba(c: vec4<f32>) -> vec4<f32> {
    return vec4<f32>(horizon_decode(c.rgb), c.a);
}
fn horizon_encode_rgba(c: vec4<f32>) -> vec4<f32> {
    return vec4<f32>(horizon_encode(c.rgb), c.a);
}
";

const POST_RESOURCES: [Resource; 12] = [
    FRAME,
    Resource {
        binding: 1,
        name: "scene_color",
        ty: "var scene_color: texture_2d<f32>",
        doc: "The world's picture before any pass.",
    },
    Resource {
        binding: 2,
        name: "scene_depth",
        ty: "var scene_depth: texture_depth_2d",
        doc: "The world's depth, reversed (1 near, 0 far and sky).",
    },
    Resource {
        binding: 3,
        name: "previous",
        ty: "var previous: texture_2d<f32>",
        doc: "The previous pass's output (`scene_color` for the first pass).",
    },
    LINEAR_SAMPLER,
    NEAREST_SAMPLER,
    shadow_map(6),
    shadow_sampler(7),
    Resource {
        binding: 8,
        name: "history",
        ty: "var history: texture_2d<f32>",
        doc: "Last frame's input to the last pass (what the pass before it wrote), for temporal passes (TAA, denoising): put such a pass second to last and it reads its own previous output; reproject with `frame.previous_view_projection`. Black on the first frame, after a gap of over half a second, and with a single pass.",
    },
    shadow_map_translucent(9),
    shadow_color(10),
    Resource {
        binding: 11,
        name: "scene_surface",
        ty: "var scene_surface: texture_2d<u32>",
        doc: "What the material stage's `set_surface` stored for the solid terrain at each pixel, unfiltered (`textureLoad`; its texels are the bits of floats, so `bitcast<vec4<f32>>` them): read it through the prelude's `surface_at`, which knows its layout and where it no longer shows. Blank without a material stage that calls `set_surface`.",
    },
];

const BLOCK_LIGHT_COLORS: Resource = Resource {
    binding: 9,
    name: "block_light_colors",
    ty: "var block_light_colors: texture_3d<f32>",
    doc: "The colour of the block light around the camera, from the `[[lights]]` of the light sources nearby: rgb their colours averaged by how near each is, over 4; a how strongly they reach the cell. Read it through `block_light_color`.",
};

const BLOCK_LIGHT_GRID: Resource = Resource {
    binding: 10,
    name: "block_light_grid",
    ty: "var<uniform> block_light_grid: vec4<f32>",
    doc: "Where `block_light_colors` lies: xyz its corner, camera-relative, w the side of one of its cells in blocks.",
};

/// The entity stage's resources: the material stage's shadow maps and coloured-light grid, at
/// the material stage's bindings, so one bind group serves both.
const ENTITY_RESOURCES: [Resource; 8] = [
    FRAME,
    Resource {
        binding: 2,
        name: "block_light_sampler",
        ty: "var block_light_sampler: sampler",
        doc: "Bilinear filtering, clamped to the edges: what `block_light_color` reads `block_light_colors` with.",
    },
    shadow_map(3),
    shadow_sampler(4),
    shadow_map_translucent(7),
    shadow_color(8),
    BLOCK_LIGHT_COLORS,
    BLOCK_LIGHT_GRID,
];

/// The material stage's resources: the frame, and the world as it was before translucent
/// terrain drew (for water and glass to see what lies behind them).
const MATERIAL_RESOURCES: [Resource; 11] = [
    FRAME,
    Resource {
        binding: 1,
        name: "reflection",
        ty: "var reflection: texture_2d<f32>",
        doc: "The water mirror: the world as a camera mirrored about the horizontal water plane around the camera (`frame.water_plane`) sees it, at half resolution, mapped like the world's picture, so water samples it at `input.screen`. Solid terrain, cut away below the plane, over the vanilla sky gradient: not the pack's `sky` stage, nor the sun, moon and stars. Drawn only for a pack whose material reads it, while `frame.has_reflection` is 1; else a 1×1 blank.",
    },
    Resource {
        binding: 2,
        name: "reflection_sampler",
        ty: "var reflection_sampler: sampler",
        doc: "Bilinear filtering, clamped to the edges.",
    },
    shadow_map(3),
    shadow_sampler(4),
    shadow_map_translucent(7),
    shadow_color(8),
    Resource {
        binding: 6,
        name: "opaque_depth",
        ty: "var opaque_depth: texture_depth_2d",
        doc: "The world's depth before translucent terrain (reversed, like `scene_depth`), for the translucent pass: `textureLoad(opaque_depth, vec2<i32>(input.screen * frame.resolution), 0)` is what lies behind water or glass. Stale while solid terrain draws.",
    },
    BLOCK_LIGHT_COLORS,
    BLOCK_LIGHT_GRID,
    Resource {
        binding: 11,
        name: "opaque_color",
        ty: "var opaque_color: texture_2d<f32>",
        doc: "The world's picture before translucent terrain (sky, solid terrain, entities), the size of `opaque_depth`, for the translucent pass: what a surface refracts. Read it with `textureLoad`. Stale while solid terrain draws; black when the world draws straight to the window (a pack without `[[post]]` passes, at full resolution).",
    },
];

/// Functions the post prelude gives packs.
const POST_HELPERS: &str = "\
// The world's depth at `uv` (reversed: 0 is the sky).
fn depth_at(uv: vec2<f32>) -> f32 {
    let size = vec2<f32>(textureDimensions(scene_depth));
    let texel = vec2<i32>(clamp(uv * size, vec2<f32>(0.0), size - 1.0));
    return textureLoad(scene_depth, texel, 0);
}
// The camera-relative world position, in blocks, of the point at `uv` and `depth`.
fn view_position(uv: vec2<f32>, depth: f32) -> vec3<f32> {
    let clip = vec4<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, depth, 1.0);
    let view = frame.projection_inverse * clip;
    return (frame.view_inverse * vec4<f32>(view.xyz / view.w, 0.0)).xyz;
}
";

/// `block_light_color` of the material and entity preludes: the arguments are the sampler the
/// stage has for it and the line's return statement.
macro_rules! block_light_color {
    ($sampler:literal, $light:literal) => {
        concat!(
            "\
// The colour of the block light at the camera-relative `position` (rgb, from the `[[lights]]`
// of the sources nearby) and how strongly they reach it (a, 0 where none does). Block light
// keeps its own brightness (`input.light.x`): this is its colour only.
fn block_light_color(position: vec3<f32>) -> vec4<f32> {
    let size = vec3<f32>(textureDimensions(block_light_colors));
    let uvw = (position - block_light_grid.xyz) / (block_light_grid.w * size);
    if any(uvw < vec3<f32>(0.0)) || any(uvw > vec3<f32>(1.0)) {
        return vec4<f32>(0.0);
    }
    let c = textureSampleLevel(block_light_colors, ",
            $sampler,
            ", uvw, 0.0);
",
            $light,
            "}
"
        )
    };
}

/// The entity prelude's helpers: the coloured-light grid, and the normal its entries give.
const ENTITY_HELPERS: &str = concat!(
    block_light_color!(
        "block_light_sampler",
        "    return vec4<f32>(horizon_decode(c.rgb * 4.0), c.a);\n"
    ),
    "\
// The surface's normal from the derivatives of its position, turned toward the camera.
fn horizon_entity_normal(position: vec3<f32>) -> vec3<f32> {
    let n = normalize(cross(dpdx(position), dpdy(position)));
    return select(n, -n, dot(n, position) > 0.0);
}
"
);

/// What the material entries (the checker's below and the renderer's) share: the
/// surface's normal and tangent from the derivatives of its position and uv. The arguments are
/// the line's return statements of `block_light_color`, `block_texture` and
/// `block_texture_level`, the helpers that read colour.
macro_rules! material_helpers {
    ($light:literal, $texture:literal, $texture_level:literal) => {
        concat!(
            block_light_color!("reflection_sampler", $light),
            "\
// What the post stage's `surface_at` reads for this point of solid terrain: its `normal` (a
// unit vector in world axes), `smoothness` (0..1, say for reflections) and `data`, a value of
// the pack's own passed through. Unset, the point keeps the face's own normal and 0 for both;
// translucent terrain stores none.
var<private> horizon_surface: vec4<f32>;
fn set_surface(normal: vec3<f32>, smoothness: f32, data: f32) {
    // Octahedral, y up: the upper half folds onto xz, the lower half unfolds around it.
    let n = normal / (abs(normal.x) + abs(normal.y) + abs(normal.z));
    var e = n.xz;
    if n.y < 0.0 {
        e = (1.0 - abs(n.zx)) * select(vec2<f32>(-1.0), vec2<f32>(1.0), n.xz >= vec2<f32>(0.0));
    }
    horizon_surface = vec4<f32>(bitcast<f32>(pack2x16snorm(e)), smoothness, data, 1.0);
}
// The point being shaded: its sprite's layer and mip level (the entries set them).
var<private> horizon_block_layer: u32;
var<private> horizon_block_lod: f32;
// The surface's block texture at `uv` (the sprite's space, as `input.uv`), without the tint:
// what `input.albedo` holds at the point itself, readable anywhere on the sprite, for normals
// or detail generated from the texture.
fn block_texture(uv: vec2<f32>) -> vec4<f32> {
",
            $texture,
            "}
// `block_texture` at mip level `lod` (0 the full-size texture).
fn block_texture_level(uv: vec2<f32>, lod: f32) -> vec4<f32> {
",
            $texture_level,
            "}
// The block texture's size, in texels (16 x 16 for vanilla's).
fn block_texture_size() -> vec2<f32> {
    return horizon_block_size();
}
// The mip level `block_texture` reads at this point (0 up close, more far away).
fn block_texture_lod() -> f32 {
    return horizon_block_lod;
}
// LabPBR: whether the resource packs ship normal (`_n`) or specular (`_s`) maps beside their
// block textures. Without them `block_normal_map` and `block_specular_map` give the defaults
// below.
fn block_pbr_maps() -> bool {
    return horizon_block_pbr_present();
}
// The surface's LabPBR normal map at `uv` (the sprite's space, as `input.uv`): rg the normal's
// x and y in the texture's space (x along `input.tangent`, y down the texture; 0..1 for
// -1..1), b ambient occlusion (1 none), a height (1 the top). (0.5, 0.5, 1, 1) where a texture
// has none.
fn block_normal_map(uv: vec2<f32>) -> vec4<f32> {
    return horizon_block_pbr(uv, horizon_block_layer, horizon_block_lod, 0u);
}
// `block_normal_map` at the block texture's mip level `lod` (the same footprint on the surface,
// where the map is smaller than the texture).
fn block_normal_map_level(uv: vec2<f32>, lod: f32) -> vec4<f32> {
    return horizon_block_pbr(uv, horizon_block_layer, lod, 0u);
}
// The surface's LabPBR specular map at `uv`: r perceptual smoothness, g F0 up to 229/255 and
// a metal's id above, b porosity or subsurface scattering, a emission (up to 254/255; 1
// none). (0, 0, 0, 0) where a texture has none.
fn block_specular_map(uv: vec2<f32>) -> vec4<f32> {
    return horizon_block_pbr(uv, horizon_block_layer, horizon_block_lod, 1u);
}
// `block_specular_map` at the block texture's mip level `lod`.
fn block_specular_map_level(uv: vec2<f32>, lod: f32) -> vec4<f32> {
    return horizon_block_pbr(uv, horizon_block_layer, lod, 1u);
}
// The LabPBR maps' size, in texels (they may be smaller than the block's texture).
fn block_pbr_size() -> vec2<f32> {
    return horizon_block_pbr_size();
}
// Block faces are flat: the derivatives of the position give the face's normal, turned
// toward the camera. Far away they lose precision, so a normal within about 3.6 degrees of
// an axis (every full block face) is that axis exactly: no shimmer on distant faces. The
// gentlest slope of flowing water, one level over a block, tilts about 6 degrees.
fn horizon_material_normal(position: vec3<f32>) -> vec3<f32> {
    let n = normalize(cross(dpdx(position), dpdy(position)));
    let a = abs(n);
    let m = max(a.x, max(a.y, a.z));
    let axis = select(select(vec3(0.0, 0.0, sign(n.z)), vec3(0.0, sign(n.y), 0.0), a.y == m),
        vec3(sign(n.x), 0.0, 0.0), a.x == m);
    let flat_n = select(n, axis, m > 0.998);
    return select(flat_n, -flat_n, dot(flat_n, position) > 0.0);
}
// The direction `uv.x` grows along on the surface, and the sign of the one `uv.y` grows
// along against `cross(normal, tangent)`.
fn horizon_material_tangent(position: vec3<f32>, uv: vec2<f32>, normal: vec3<f32>) -> vec4<f32> {
    let dp1 = dpdx(position);
    let dp2 = dpdy(position);
    let duv1 = dpdx(uv);
    let duv2 = dpdy(uv);
    let dp2perp = cross(dp2, normal);
    let dp1perp = cross(normal, dp1);
    let t = dp2perp * duv1.x + dp1perp * duv2.x;
    let b = dp2perp * duv1.y + dp1perp * duv2.y;
    if length(t) < 1e-12 {
        return vec4<f32>(1.0, 0.0, 0.0, 1.0);
    }
    let tangent = normalize(t - normal * dot(normal, t));
    return vec4<f32>(tangent, select(-1.0, 1.0, dot(cross(normal, tangent), b) >= 0.0));
}
"
        )
    };
}

const MATERIAL_HELPERS: &str = material_helpers!(
    "    return vec4<f32>(c.rgb * 4.0, c.a);\n",
    "    return horizon_block_sample(uv, horizon_block_layer, horizon_block_lod);\n",
    "    return horizon_block_sample(uv, horizon_block_layer, lod);\n"
);

/// 0.2's: the `[[lights]]` colours and the block texture decoded (the LabPBR maps are data).
const MATERIAL_HELPERS_0_2: &str = material_helpers!(
    "    return vec4<f32>(horizon_decode(c.rgb * 4.0), c.a);\n",
    "    return horizon_decode_rgba(horizon_block_sample(uv, horizon_block_layer, horizon_block_lod));\n",
    "    return horizon_decode_rgba(horizon_block_sample(uv, horizon_block_layer, lod));\n"
);

/// The post prelude's `surface_at`, for the post helpers' end.
const POST_SURFACE: &str = "\
// The solid terrain's surface at a pixel, as the material stage's `set_surface` left it.
struct SurfaceData {
    // False where the sky, an entity, water, glass or a particle shows instead.
    present: bool,
    // A unit vector in world axes.
    normal: vec3<f32>,
    smoothness: f32,
    // The pack's own value, passed through.
    data: f32,
}
fn surface_at(texel: vec2<i32>) -> SurfaceData {
    let size = vec2<i32>(textureDimensions(scene_surface));
    let t = clamp(texel, vec2<i32>(0), size - 1);
    let s = bitcast<vec4<f32>>(textureLoad(scene_surface, t, 0));
    let depth_size = vec2<i32>(textureDimensions(scene_depth));
    let depth = textureLoad(scene_depth, clamp(texel, vec2<i32>(0), depth_size - 1), 0);
    // The terrain's own depth is stored with it: anything drawn nearer since hides it.
    let present = s.w > 0.0 && abs(s.w - depth) <= s.w * 1e-5;
    let e = unpack2x16snorm(bitcast<u32>(s.x));
    var n = vec3<f32>(e.x, 1.0 - abs(e.x) - abs(e.y), e.y);
    if n.y < 0.0 {
        n = vec3<f32>((1.0 - abs(n.z)) * sign(n.x), n.y, (1.0 - abs(n.x)) * sign(n.z));
    }
    return SurfaceData(present, select(vec3<f32>(0.0), normalize(n), present),
        select(0.0, s.y, present), select(0.0, s.z, present));
}
";

/// The post stage's entry points, as the renderer builds them: a full-screen
/// triangle, and a fragment that calls the pack's `post` for each pixel.
const POST_ENTRIES: &str = "\
struct HorizonPostOut {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
}
@vertex fn horizon_vs_post(@builtin(vertex_index) i: u32) -> HorizonPostOut {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    var out: HorizonPostOut;
    out.position = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
    out.uv = vec2<f32>(p.x, 1.0 - p.y);
    return out;
}
@fragment fn horizon_fs_post(in: HorizonPostOut) -> @location(0) vec4<f32> {
    let color = textureSampleLevel(previous, linear_sampler, in.uv, 0.0);
    return post(PostInput(in.uv, in.position.xy, color, depth_at(in.uv)));
}
";

/// What the renderer gives the material prelude's LabPBR functions (`native_material.rs`); the
/// check and the entries below put a stand-in in its place.
macro_rules! pbr_stub {
    () => {
        "fn horizon_block_sample(uv: vec2<f32>, layer: u32, lod: f32) -> vec4<f32> {
    return vec4<f32>(1.0);
}
fn horizon_block_size() -> vec2<f32> {
    return vec2<f32>(16.0);
}
fn horizon_block_pbr(uv: vec2<f32>, layer: u32, lod: f32, map: u32) -> vec4<f32> {
    return select(vec4<f32>(0.5, 0.5, 1.0, 1.0), vec4<f32>(0.0), map == 1u);
}
fn horizon_block_pbr_present() -> bool {
    return false;
}
fn horizon_block_pbr_size() -> vec2<f32> {
    return vec2<f32>(16.0);
}
"
    };
}
pub const PBR_STUB: &str = pbr_stub!();

/// Entry points with the material stage's inputs: the renderer calls
/// `material` from its own terrain shader in the same way. The arguments are the line's
/// `MaterialInput` and return statements.
macro_rules! material_entries {
    ($input:literal, $result:literal) => {
        concat!(
            pbr_stub!(),
            "\
struct HorizonMaterialIn {
    @builtin(position) position: vec4<f32>,
    @location(0) albedo: vec4<f32>,
    @location(1) tint: vec4<f32>,
    @location(2) light: vec2<f32>,
    @location(3) lightmap: vec3<f32>,
    @location(4) world: vec3<f32>,
    @location(5) uv: vec2<f32>,
    @location(6) @interpolate(flat) translucent: u32,
    @location(7) @interpolate(flat) tags: u32,
    @location(8) @interpolate(flat) face: u32,
    @location(9) @interpolate(flat) fluid_quad: u32,
    @location(10) @interpolate(flat) emission: f32,
    @location(11) @interpolate(flat) material: u32,
}
@fragment fn horizon_fs_material(in: HorizonMaterialIn) -> @location(0) vec4<f32> {
    let fluid = select(0u, select(2u, 1u, in.translucent != 0u), in.fluid_quad != 0u);
    let normal = horizon_material_normal(in.world);
    let tangent = horizon_material_tangent(in.world, in.uv, normal);
",
            $input,
            $result,
            "}
"
        )
    };
}

const MATERIAL_ENTRIES: &str = material_entries!(
    "    let input = MaterialInput(in.albedo, in.tint, in.light, in.lightmap, in.world, in.uv, in.translucent != 0u, in.tags, in.material,
        in.position.xy / frame.resolution, in.face, fluid, in.emission, normal, tangent, vec3<f32>(0.0), 0.0);
",
    "    return material(input).color;\n"
);

/// 0.2's: the colours decoded on the way in, and the result encoded for the frame
/// (`[frame] blend = "gamma"`; under `"linear"` the renderer stores it as it is).
const MATERIAL_ENTRIES_0_2: &str = material_entries!(
    "    let input = MaterialInput(horizon_decode_rgba(in.albedo), horizon_decode_rgba(in.tint), in.light,
        horizon_decode(in.lightmap), in.world, in.uv, in.translucent != 0u, in.tags, in.material,
        in.position.xy / frame.resolution, in.face, fluid, in.emission, normal, tangent, vec3<f32>(0.0), 0.0);
",
    "    return horizon_encode_rgba(material(input).color);\n"
);

/// Entry points with the sky stage's inputs: the renderer calls `sky` from
/// its own sky shader in the same way.
const SKY_ENTRIES: &str = "\
struct HorizonSkyIn {
    @builtin(position) position: vec4<f32>,
    @location(0) direction: vec3<f32>,
    @location(1) color: vec4<f32>,
}
@fragment fn horizon_fs_sky(in: HorizonSkyIn) -> @location(0) vec4<f32> {
    return sky(SkyInput(normalize(in.direction), in.color));
}
";

const SKY_ENTRIES_0_2: &str = "\
struct HorizonSkyIn {
    @builtin(position) position: vec4<f32>,
    @location(0) direction: vec3<f32>,
    @location(1) color: vec4<f32>,
}
@fragment fn horizon_fs_sky(in: HorizonSkyIn) -> @location(0) vec4<f32> {
    return horizon_encode_rgba(sky(SkyInput(normalize(in.direction), horizon_decode_rgba(in.color))));
}
";

/// An entry point with the weather stage's inputs: the renderer calls `weather` from its own
/// weather shader in the same way.
const VERTEX_ENTRIES: &str = "\
@vertex fn horizon_vs_vertex(
    @location(0) position: vec3<f32>, @location(1) uv: vec2<f32>, @location(2) light: vec2<f32>,
    @location(3) tint: vec4<f32>, @location(4) material: u32, @location(5) flags: u32,
) -> @builtin(position) vec4<f32> {
    let input = VertexInput(position, uv, material, light, tint, flags & 7u, flags >> 31u);
    return frame.projection * frame.view * vec4<f32>(vertex(input), 1.0);
}
";

/// 0.2's: the tint is a colour, so it is decoded too.
const VERTEX_ENTRIES_0_2: &str = "\
@vertex fn horizon_vs_vertex(
    @location(0) position: vec3<f32>, @location(1) uv: vec2<f32>, @location(2) light: vec2<f32>,
    @location(3) tint: vec4<f32>, @location(4) material: u32, @location(5) flags: u32,
) -> @builtin(position) vec4<f32> {
    let input = VertexInput(position, uv, material, light, horizon_decode_rgba(tint), flags & 7u, flags >> 31u);
    return frame.projection * frame.view * vec4<f32>(vertex(input), 1.0);
}
";

/// `fn displacement(input: DisplacementInput) -> f32`, the material stage's function
/// under `[displacement]`.
pub const DISPLACEMENT_SIGNATURE: &str = "fn displacement(input: DisplacementInput) -> f32";

/// An entry point calling the material stage's `displacement`, after its entries under
/// `[displacement]`: the renderer calls it from its own terrain vertex shader in the same way.
const DISPLACEMENT_ENTRIES: &str = "@vertex fn horizon_vs_displacement(
    @location(0) position: vec3<f32>, @location(1) normal: vec3<f32>, @location(2) uv: vec2<f32>,
    @location(3) material: u32, @location(4) height: f32,
) -> @builtin(position) vec4<f32> {
    let depth = displacement(DisplacementInput(position, normal, uv, material, height));
    return frame.projection * frame.view * vec4<f32>(position - normal * depth, 1.0);
}
";

const WEATHER_ENTRIES: &str = "\
struct HorizonWeatherIn {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
    @location(1) light: vec2<f32>,
    @location(2) world: vec3<f32>,
    @location(3) @interpolate(flat) snow: u32,
}
@fragment fn horizon_fs_weather(in: HorizonWeatherIn) -> @location(0) vec4<f32> {
    return weather(WeatherInput(in.color, in.light, in.world, in.snow != 0u));
}
";

const WEATHER_ENTRIES_0_2: &str = "\
struct HorizonWeatherIn {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
    @location(1) light: vec2<f32>,
    @location(2) world: vec3<f32>,
    @location(3) @interpolate(flat) snow: u32,
}
@fragment fn horizon_fs_weather(in: HorizonWeatherIn) -> @location(0) vec4<f32> {
    let input = WeatherInput(horizon_decode_rgba(in.color), in.light, in.world, in.snow != 0u);
    return horizon_encode_rgba(weather(input));
}
";

/// The post stage's entry points under 0.2: the chain's targets hold linear light, so nothing
/// converts, and the pass's alpha is ignored.
const POST_ENTRIES_0_2: &str = "\
struct HorizonPostOut {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
}
@vertex fn horizon_vs_post(@builtin(vertex_index) i: u32) -> HorizonPostOut {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    var out: HorizonPostOut;
    out.position = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
    out.uv = vec2<f32>(p.x, 1.0 - p.y);
    return out;
}
@fragment fn horizon_fs_post(in: HorizonPostOut) -> @location(0) vec4<f32> {
    let color = textureSampleLevel(previous, linear_sampler, in.uv, 0.0);
    return vec4<f32>(post(PostInput(in.uv, in.position.xy, color, depth_at(in.uv))).rgb, 1.0);
}
";

/// The tonemap stage's entry points: a full-screen triangle at the window's size, and a fragment
/// that holds the result to what the display pass takes.
const TONEMAP_ENTRIES: &str = "\
struct HorizonTonemapOut {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
}
@vertex fn horizon_vs_tonemap(@builtin(vertex_index) i: u32) -> HorizonTonemapOut {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    var out: HorizonTonemapOut;
    out.position = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
    out.uv = vec2<f32>(p.x, 1.0 - p.y);
    return out;
}
@fragment fn horizon_fs_tonemap(in: HorizonTonemapOut) -> @location(0) vec4<f32> {
    let color = horizon_sanitize(textureSampleLevel(previous, linear_sampler, in.uv, 0.0).rgb);
    let out = tonemap(TonemapInput(in.uv, in.position.xy, color));
    return vec4<f32>(min(horizon_sanitize(out), vec3<f32>(frame.headroom)), 1.0);
}
";

/// An entry point with the entity stage's inputs, for the check: the renderer will call
/// `entity` from its own entity shader in the same way, decoding the colours on the way in and
/// encoding the result for a frame that stores gamma.
const ENTITY_ENTRIES: &str = "\
struct HorizonEntityIn {
    @builtin(position) position: vec4<f32>,
    @location(0) albedo: vec4<f32>,
    @location(1) tint: vec4<f32>,
    @location(2) overlay: vec4<f32>,
    @location(3) lightmap: vec3<f32>,
    @location(4) shade: f32,
    @location(5) world: vec3<f32>,
    @location(6) light: vec2<f32>,
    @location(7) uv: vec2<f32>,
    @location(8) @interpolate(flat) emission: f32,
    @location(9) @interpolate(flat) kind: u32,
    @location(10) @interpolate(flat) translucent: u32,
}
@fragment fn horizon_fs_entity(in: HorizonEntityIn) -> @location(0) vec4<f32> {
    let input = EntityInput(horizon_decode_rgba(in.albedo), horizon_decode_rgba(in.tint),
        horizon_decode_rgba(in.overlay), horizon_decode(in.lightmap), horizon_decode(vec3<f32>(in.shade)).x,
        in.world, in.emission, horizon_entity_normal(in.world), in.kind, vec3<f32>(0.0),
        in.translucent != 0u, in.light, in.uv, in.position.xy / frame.resolution);
    return horizon_encode_rgba(entity(input).color);
}
";

impl Api {
    /// The stages the line has, in `StageKind::ALL`'s order.
    pub fn stages(self) -> &'static [StageKind] {
        match self {
            Api::V0_1 => &StageKind::ALL[..5],
            Api::V0_2 => &StageKind::ALL,
        }
    }
}

impl StageKind {
    pub const ALL: [StageKind; 7] = [
        StageKind::Sky,
        StageKind::Vertex,
        StageKind::Material,
        StageKind::Weather,
        StageKind::Post,
        StageKind::Tonemap,
        StageKind::Entity,
    ];

    /// The manifest's name for the stage (`[sky]`, `[vertex]`, `[material]`, `[weather]`,
    /// `[[post]]`, `[tonemap]`, `[entity]`).
    pub fn name(self) -> &'static str {
        match self {
            StageKind::Sky => "sky",
            StageKind::Material => "material",
            StageKind::Vertex => "vertex",
            StageKind::Weather => "weather",
            StageKind::Post => "post",
            StageKind::Tonemap => "tonemap",
            StageKind::Entity => "entity",
        }
    }

    /// The function a pack defines: it has the stage's name.
    pub fn function(self) -> &'static str {
        self.name()
    }

    pub fn input(self) -> &'static Struct {
        match self {
            StageKind::Sky => &SKY_INPUT,
            StageKind::Material => &MATERIAL_INPUT,
            StageKind::Vertex => &VERTEX_INPUT,
            StageKind::Weather => &WEATHER_INPUT,
            StageKind::Post => &POST_INPUT,
            StageKind::Tonemap => &TONEMAP_INPUT,
            StageKind::Entity => &ENTITY_INPUT,
        }
    }

    /// The type the function returns.
    pub fn output(self) -> &'static str {
        match self {
            StageKind::Material | StageKind::Entity => SURFACE.name,
            StageKind::Vertex | StageKind::Tonemap => "vec3<f32>",
            StageKind::Sky | StageKind::Weather | StageKind::Post => "vec4<f32>",
        }
    }

    /// `fn <name>(input: <Input>) -> <Output>`.
    pub fn signature(self) -> String {
        format!(
            "fn {}(input: {}) -> {}",
            self.function(),
            self.input().name,
            self.output()
        )
    }

    pub fn resources(self) -> &'static [Resource] {
        match self {
            StageKind::Post => &POST_RESOURCES,
            StageKind::Sky | StageKind::Vertex | StageKind::Weather => std::slice::from_ref(&FRAME),
            StageKind::Material => &MATERIAL_RESOURCES,
            StageKind::Tonemap => &TONEMAP_RESOURCES,
            StageKind::Entity => &ENTITY_RESOURCES,
        }
    }

    /// Everything the pack's files may use under the line `api`, declared before them.
    pub fn prelude(self, api: Api) -> String {
        let mut out = match api {
            Api::V0_1 => {
                String::from("// Horizon shader API prelude (docs/api/shaders-reference.md)\n")
            }
            Api::V0_2 => String::from(
                "// Horizon shader API 0.2 prelude (docs/api/shaders-reference-0.2.md)\n",
            ),
        };
        out += &Frame::line(api).wgsl();
        out += &self.input().wgsl();
        if matches!(self, StageKind::Material | StageKind::Entity) {
            out += &SURFACE.wgsl();
        }
        if self == StageKind::Material {
            // The vertex stage's file joins the material's module (`compose`).
            out += &VERTEX_INPUT.wgsl();
            out += &DISPLACEMENT_INPUT.wgsl();
        }
        for r in self.resources() {
            out += &format!("@group({GROUP}) @binding({}) {};\n", r.binding, r.ty);
        }
        if api == Api::V0_2 {
            out += COLOR_HELPERS;
        }
        match self {
            StageKind::Post => {
                out += POST_HELPERS;
                out += POST_SURFACE;
                out += SHADOW_HELPERS;
            }
            StageKind::Material => {
                out += match api {
                    Api::V0_1 => MATERIAL_HELPERS,
                    Api::V0_2 => MATERIAL_HELPERS_0_2,
                };
                out += SHADOW_HELPERS;
            }
            StageKind::Vertex => out += SHADOW_HELPERS,
            StageKind::Entity => {
                out += ENTITY_HELPERS;
                out += SHADOW_HELPERS;
            }
            StageKind::Sky | StageKind::Weather | StageKind::Tonemap => {}
        }
        out
    }

    /// The entry points put after the pack's files under the line `api`.
    pub fn entries(self, api: Api) -> &'static str {
        match (api, self) {
            (Api::V0_1, StageKind::Sky) => SKY_ENTRIES,
            (Api::V0_1, StageKind::Material) => MATERIAL_ENTRIES,
            (Api::V0_1, StageKind::Vertex) => VERTEX_ENTRIES,
            (Api::V0_1, StageKind::Weather) => WEATHER_ENTRIES,
            (Api::V0_1, StageKind::Post) => POST_ENTRIES,
            (Api::V0_2, StageKind::Sky) => SKY_ENTRIES_0_2,
            (Api::V0_2, StageKind::Material) => MATERIAL_ENTRIES_0_2,
            (Api::V0_2, StageKind::Vertex) => VERTEX_ENTRIES_0_2,
            (Api::V0_2, StageKind::Weather) => WEATHER_ENTRIES_0_2,
            (Api::V0_2, StageKind::Post) => POST_ENTRIES_0_2,
            // 0.1 has no tonemap or entity stage: a manifest with one is refused before it is built.
            (_, StageKind::Tonemap) => TONEMAP_ENTRIES,
            (_, StageKind::Entity) => ENTITY_ENTRIES,
        }
    }
}

/// The first binding of a pack's `[[textures]]` in group 3; their samplers follow at
/// `TEXTURE_SAMPLER_BINDING`.
pub const TEXTURE_BINDING: u32 = 16;
pub const TEXTURE_SAMPLER_BINDING: u32 = 24;

/// The declarations of a pack's `[[textures]]`, part of every stage's prelude.
pub fn texture_declarations(textures: &[crate::manifest::PackTexture]) -> String {
    let mut out = String::new();
    for (i, t) in textures.iter().enumerate() {
        out += &format!(
            "@group({GROUP}) @binding({}) var {}: texture_2d<f32>;\n\
             @group({GROUP}) @binding({}) var {}_sampler: sampler;\n",
            TEXTURE_BINDING + i as u32,
            t.id,
            TEXTURE_SAMPLER_BINDING + i as u32,
            t.id
        );
    }
    out
}

/// A stage's WGSL, and where each part of it came from.
#[derive(Debug)]
pub struct Composed {
    pub text: String,
    /// (the file, or `<prelude>` / `<entries>`, its byte range in `text`).
    pub parts: Vec<(String, std::ops::Range<usize>)>,
}

impl Composed {
    /// The file, line and column (1-based) of a byte offset in `text`.
    pub fn locate(&self, offset: usize) -> (&str, usize, usize) {
        let (file, range) = self
            .parts
            .iter()
            .find(|(_, r)| r.contains(&offset))
            .or(self.parts.last())
            .expect("a composed stage has parts");
        let before = &self.text[range.start..offset.clamp(range.start, range.end)];
        let line = before.matches('\n').count() + 1;
        let column = before.len() - before.rfind('\n').map_or(0, |i| i + 1) + 1;
        (file, line, column)
    }
}

/// The binding of a pack's first post target (`[[post]] output`) in group 3, the others after.
pub const POST_TARGET_BINDING: u32 = 32;

/// The declarations of a pack's post targets, part of the post stage's prelude.
pub fn post_target_declarations(manifest: &crate::manifest::Manifest) -> String {
    manifest
        .post_targets()
        .iter()
        .enumerate()
        .map(|(i, (name, _))| {
            format!(
                "@group({GROUP}) @binding({}) var {name}: texture_2d<f32>;\n",
                POST_TARGET_BINDING + i as u32
            )
        })
        .collect()
}

/// The WGSL of the stage `kind` whose own file is `file`: the prelude, the
/// pack's shared files in order, the file, then the entry points, all of the pack's line.
pub fn compose(pack: &Pack, kind: StageKind, file: &str) -> Composed {
    let api = pack.manifest.api;
    let mut composed = Composed {
        text: String::new(),
        parts: Vec::new(),
    };
    let mut push = |name: &str, text: &str| {
        let start = composed.text.len();
        composed.text += text;
        if !text.ends_with('\n') {
            composed.text.push('\n');
        }
        composed
            .parts
            .push((name.to_owned(), start..composed.text.len()));
    };
    let mut prelude = kind.prelude(api) + &texture_declarations(&pack.manifest.textures);
    if kind == StageKind::Post {
        prelude += &post_target_declarations(&pack.manifest);
    }
    push("<prelude>", &prelude);
    for shared in pack.manifest.shared.iter().filter(|s| *s != file) {
        push(shared, pack.source(shared).unwrap_or_default());
    }
    // The stage's own extra files, between the shared ones and its file.
    let m = &pack.manifest;
    let stage = match kind {
        StageKind::Sky => m.sky.as_ref(),
        StageKind::Material => m.material.as_ref(),
        StageKind::Vertex => m.vertex.as_ref(),
        StageKind::Weather => m.weather.as_ref(),
        StageKind::Post => m.post.iter().find(|s| s.file == file),
        StageKind::Tonemap => m.tonemap.as_ref(),
        StageKind::Entity => m.entity.as_ref(),
    };
    for extra in stage.into_iter().flat_map(|s| &s.files) {
        if extra != file && !m.shared.contains(extra) {
            push(extra, pack.source(extra).unwrap_or_default());
        }
    }
    push(file, pack.source(file).unwrap_or_default());
    // They draw terrain together: the vertex stage's function is in the material's module.
    if kind == StageKind::Material
        && let Some(vertex) = &m.vertex
    {
        for extra in vertex.files.iter().chain(std::iter::once(&vertex.file)) {
            let own = stage.is_some_and(|s| s.files.contains(extra));
            if !own && !m.shared.contains(extra) {
                push(extra, pack.source(extra).unwrap_or_default());
            }
        }
    }
    if kind == StageKind::Material && m.displacement.is_some() {
        push(
            "<entries>",
            &(kind.entries(api).to_owned() + DISPLACEMENT_ENTRIES),
        );
    } else {
        push("<entries>", kind.entries(api));
    }
    composed
}

/// Whether a material stage's `source` (with its prelude) calls `set_surface` itself, and so
/// needs the surface target, which a pack without it doesn't pay for.
pub fn calls_set_surface(source: &str) -> bool {
    let call = "set_surface(";
    source.matches(call).count() > MATERIAL_HELPERS.matches(call).count()
}


===== crates/horizon-shader-api/src/inputs.rs (LOC bis 100k wurde abgeschnitten, falls größer) =====
//! What a pack's WGSL reads: the frame uniform every stage sees, which the
//! renderer fills and uploads as the Rust struct below, and the stage input
//! and output structs. The WGSL of each is generated from these definitions
//! (`Struct::wgsl`), and so is the reference (docs/api/shaders-reference.md).

/// One field of a WGSL struct, for the prelude and the reference.
#[derive(Debug)]
pub struct Field {
    pub name: &'static str,
    pub ty: &'static str,
    /// Its meaning, unit and range.
    pub doc: &'static str,
}

/// A struct a pack's WGSL can name.
#[derive(Debug)]
pub struct Struct {
    pub name: &'static str,
    pub doc: &'static str,
    pub fields: &'static [Field],
}

impl Struct {
    pub fn wgsl(&self) -> String {
        let mut out = format!("struct {} {{\n", self.name);
        for f in self.fields {
            out += &format!("    {}: {},\n", f.name, f.ty);
        }
        out + "}\n"
    }
}

/// The WGSL type of a Rust field the renderer uploads.
pub trait Wgsl {
    const TYPE: &'static str;
}

macro_rules! wgsl_types {
    ($($rust:ty => $wgsl:literal),* $(,)?) => {
        $(impl Wgsl for $rust {
            const TYPE: &'static str = $wgsl;
        })*
    };
}

wgsl_types! {
    f32 => "f32",
    u32 => "u32",
    i32 => "i32",
    [f32; 2] => "vec2<f32>",
    [f32; 3] => "vec3<f32>",
    [f32; 4] => "vec4<f32>",
    [[f32; 4]; 4] => "mat4x4<f32>",
    [[f32; 4]; 8] => "array<vec4<f32>, 8>",
}

/// A uniform struct: the Rust type the renderer uploads, and its WGSL. `@pad` after a field
/// names a field in Rust only, which fills what WGSL's layout leaves empty there (before a
/// `vec3`, aligned to 16 bytes, and up to the struct's size, a multiple of 16), since `Pod`
/// allows no implicit padding.
macro_rules! uniform {
    ($(#[doc = $doc:literal])* $name:ident {
        $($(#[doc = $fdoc:literal])* $field:ident: $ty:ty, $(@pad $pad:ident: $pad_ty:ty,)?)*
    }) => {
        $(#[doc = $doc])*
        #[repr(C)]
        #[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
        pub struct $name {
            $($(#[doc = $fdoc])* pub $field: $ty,
            $(/// Not in the WGSL: zeros where its layout leaves a gap.
            pub $pad: $pad_ty,)?)*
        }

        impl $name {
            pub const WGSL: Struct = Struct {
                name: stringify!($name),
                doc: concat!($($doc, "\n"),*),
                fields: &[$(Field {
                    name: stringify!($field),
                    ty: <$ty as Wgsl>::TYPE,
                    doc: concat!($($fdoc),*),
                }),*],
            };
            /// Each field's byte offset, in `WGSL.fields`' order.
            pub const OFFSETS: &'static [usize] = &[$(std::mem::offset_of!($name, $field)),*];
        }
    };
}

uniform! {
    /// The frame, as `frame` in every stage. Positions and directions are
    /// in world axes relative to the camera (x east, y up, z south), so they
    /// stay precise far from the world's origin; depth is reversed (1 near,
    /// 0 at the far plane and in the sky).
    Frame {
        /// Camera-relative world to view space: the camera's rotation.
        view: [[f32; 4]; 4],
        /// View to clip space (reversed depth, wgpu's clip space: z 0..1).
        projection: [[f32; 4]; 4],
        /// View to camera-relative world space.
        view_inverse: [[f32; 4]; 4],
        /// Clip to view space.
        projection_inverse: [[f32; 4]; 4],
        /// The camera's world position, in blocks (about a millimetre of precision 10 000 blocks out).
        camera_position: [f32; 3],
        /// Seconds since the pack was loaded, wrapping to 0 every hour.
        time: f32,
        /// Unit vector toward the sun (below the horizon at night).
        sun_direction: [f32; 3],
        /// The time of day, 0..1: 0 sunrise, 0.25 noon, 0.5 sunset, 0.75 midnight.
        day_time: f32,
        /// Unit vector toward the moon.
        moon_direction: [f32; 3],
        /// Vanilla's GameTime: (game time % 24000 + partial tick) / 24000, 0..1.
        game_time: f32,
        /// Vanilla's sky colour this frame, 0..1.
        sky_color: [f32; 3],
        /// Rain strength, 0..1.
        rain: f32,
        /// Vanilla's fog colour this frame (also the clear colour), 0..1.
        fog_color: [f32; 3],
        /// Thunder strength, 0..1.
        thunder: f32,
        /// The size of the world's picture, in pixels (the resolution scale applied).
        resolution: [f32; 2],
        /// Block and sky light at the camera, 0..1 (level / 15).
        eye_light: [f32; 2],
        /// Where vanilla's fog starts, in blocks from the camera.
        fog_start: f32,
        /// Where vanilla's fog is full, in blocks.
        fog_end: f32,
        /// The render distance, in blocks.
        render_distance: f32,
        /// The far plane, in blocks.
        far: f32,
        /// Night vision strength, 0..1.
        night_vision: f32,
        /// Blindness strength, 0..1.
        blindness: f32,
        /// The darkness effect's strength, 0..1.
        darkness: f32,
        /// The Brightness option, 0..1 (Moody to Bright).
        brightness: f32,
        /// What the camera is in: 0 air, 1 water, 2 lava, 3 powder snow.
        eye_in: u32,
        /// 0 the Overworld, -1 the Nether, 1 the End, 2 any other dimension.
        dimension: i32,
        /// Frames drawn since the pack was loaded (wraps).
        frame_index: u32,
        /// 1 while F1 hides the HUD, else 0.
        hide_gui: u32,
        /// What falls in the biome at the camera while it rains: 0 nothing, 1 rain, 2 snow.
        precipitation: u32,
        /// The biome at the camera's temperature (vanilla's, -0.7..2.0; it snows below 0.15).
        temperature: f32,
        /// The biome at the camera's downfall, 0..1.
        downfall: f32,
        /// `rain`, smoothed: rises over about 30 seconds and dries over about 10, 0..1.
        wetness: f32,
        /// Last frame's camera-relative world to clip space (its `projection * view`); a point
        /// at camera-relative `p` now was at `p + camera_motion` relative to last frame's camera.
        /// This frame's on the first frame and after a gap of over half a second (a pause, a
        /// world load), when last frame's camera says nothing about this one.
        previous_view_projection: [[f32; 4]; 4],
        /// How far the camera moved since last frame, in blocks (0 after such a gap).
        camera_motion: [f32; 3],
        /// Seconds since last frame (0 on the first and after such a gap).
        delta_time: f32,
        /// `eye_light` eased with a half-life of 2 seconds: it follows the light levels' steps
        /// without stepping itself (for exposure and indoor fog).
        eye_light_smooth: [f32; 2],
        /// 1 while the camera is in water (`eye_in` 1), eased with a half-life of a quarter
        /// second in and out.
        in_water: f32,
        /// The same for lava (`eye_in` 2).
        in_lava: f32,
        /// The y of the horizontal water plane `reflection` mirrors the world about, in world
        /// blocks, while `has_reflection` is 1.
        water_plane: f32,
        /// 1 while the material stage's `reflection` holds this frame's water mirror, else 0.
        has_reflection: u32,
        /// The size of `reflection`, in pixels: half the world's picture.
        reflection_resolution: [f32; 2],
        /// Eight values a native mod hands its own pack each frame (`native_shader_params`,
        /// docs/native-mods.md): what they mean is that mod's, such as where and when
        /// something happened in the world. All 0 when no mod sets them.
        mods: [[f32; 4]; 8],
        /// Unit vector toward the body casting this frame's shadows: the sun by day, the moon
        /// by night.
        light_direction: [f32; 3],
        /// 1 while `shadow_map` holds this frame's shadow map, else 0.
        has_shadow: u32,
        /// Camera-relative world to the shadow camera's clip space, before the distortion
        /// (orthographic, looking along `-light_direction`; z 0 at the light, 1 away from it).
        shadow_view_proj: [[f32; 4]; 4],
        /// Half the side of the square the shadow map covers, in blocks (the manifest's
        /// `[shadow] distance`); 0 without a shadow map.
        shadow_distance: f32,
        /// How strongly the shadow map is distorted toward its centre, 0..1: a point at
        /// shadow clip `xy` is stored at `xy / (length(xy) * k + 1 - k)`, so texels near the
        /// camera cover less ground (`shadow_position` applies it).
        shadow_distortion: f32,
        /// The shadow map's side, in texels; 0 without a shadow map.
        shadow_resolution: f32,
        /// The ground one shadow texel covers at the map's centre, in blocks (for a bias that
        /// scales with it); 0 without a shadow map.
        shadow_center_texel: f32,
        /// 1 while the output is HDR, else 0.
        hdr: u32,
        /// The peak over paper white: the brightest value the display shows (Apple's EDR
        /// headroom, Android's HDR/SDR ratio). 1 in SDR. It changes while the game runs (the
        /// system's SDR white, a calibration, another display), so read it every frame.
        headroom: f32,
        /// Paper white in nits; a nominal 80 in SDR.
        paper_white: f32,
        /// The peak brightness in nits; a nominal 80 in SDR, as `paper_white`.
        peak: f32,
        /// The display's black in nits (HDR's Black Level); 0 in SDR.
        black_level: f32,
        /// The primaries of this pack's colours (`[frame] primaries`): 0 BT.709, 1 BT.2020.
        primaries: u32,
        @pad luminance_gap: [u32; 2],
        /// The weights that give a colour's luminance in those primaries, `dot(c, frame.luminance)`:
        /// (0.2126, 0.7152, 0.0722) for BT.709, (0.2627, 0.6780, 0.0593) for BT.2020.
        luminance: [f32; 3],
        @pad padding: u32,
    }
}

impl Frame {
    /// The fields 0.1's prelude declares: the struct up to `shadow_center_texel`, a prefix of
    /// the buffer the renderer uploads.
    pub const FIELDS_0_1: usize = 49;

    /// `Frame` as the line's prelude declares it.
    pub fn line(api: crate::Api) -> Struct {
        let fields = match api {
            crate::Api::V0_1 => &Self::WGSL.fields[..Self::FIELDS_0_1],
            crate::Api::V0_2 => Self::WGSL.fields,
        };
        Struct {
            fields,
            ..Self::WGSL
        }
    }
}

macro_rules! fields {
    ($($name:ident: $ty:literal = $doc:literal,)*) => {
        &[$(Field { name: stringify!($name), ty: $ty, doc: $doc }),*]
    };
}

/// The post stage's input: one pixel of the picture.
pub const POST_INPUT: Struct = Struct {
    name: "PostInput",
    doc: "One pixel of the picture, for `fn post(input: PostInput) -> vec4<f32>`.",
    fields: fields! {
        uv: "vec2<f32>" = "Where the pixel is, 0..1 from the top left.",
        pixel: "vec2<f32>" = "The pixel's centre, in pixels from the top left of what the pass draws (the world's size; the window's for the last pass).",
        color: "vec4<f32>" = "The previous pass's colour here (the world's picture for the first pass).",
        depth: "f32" = "The world's depth here, reversed: 0 is the sky.",
    },
};

/// The material stage's input: one point of a block's surface.
pub const MATERIAL_INPUT: Struct = Struct {
    name: "MaterialInput",
    doc: "One point of a block's surface, for `fn material(input: MaterialInput) -> Surface`.",
    fields: fields! {
        albedo: "vec4<f32>" = "The block texture's colour here (alpha 0..1).",
        tint: "vec4<f32>" = "The vertex colour: biome tint, face shade and ambient occlusion.",
        light: "vec2<f32>" = "Block and sky light, 0..1, smoothed over the face.",
        lightmap: "vec3<f32>" = "Vanilla's light colour for that light this frame.",
        position: "vec3<f32>" = "The point, camera-relative, in blocks.",
        uv: "vec2<f32>" = "The texture coordinate inside the block atlas.",
        translucent: "bool" = "Drawn in the translucent pass (water, stained glass, ice).",
        tags: "u32" = "The pack's sprite tags this surface's sprite has: bit i for the manifest's i-th `[[tags]]`.",
        material: "u32" = "The `[[materials]]` id of this surface's sprite (0 when no entry names it).",
        screen: "vec2<f32>" = "Where the point is on the screen, 0..1 from the top left (`opaque_depth` and `opaque_color` at `screen * frame.resolution`).",
        face: "u32" = "For a fluid, which face of the block the point is on, `Direction` order: 0 down, 1 up, 2 north, 3 south, 4 west, 5 east. 0 elsewhere.",
        fluid: "u32" = "0 not a fluid, 1 water, 2 lava.",
        emission: "f32" = "How strongly the block itself shines, 0..1, by its kind of light: a redstone torch or a candle 7/15, a torch or lava 14/15, glowstone 1; 0 for most blocks.",
        normal: "vec3<f32>" = "The surface's geometric normal, a unit vector in world axes, facing the camera. A normal within about 3.6 degrees of an axis is that axis exactly, so distant block faces do not shimmer; flowing water's slopes are steeper and keep theirs.",
        tangent: "vec4<f32>" = "The surface's tangent: xyz the unit direction in world axes along which `uv.x` grows, w the sign (1 or -1) that makes `cross(normal, tangent.xyz) * tangent.w` the direction `uv.y` grows along (down the texture). With `normal` it turns a normal map's normals into world axes.",
        colored_light: "vec3<f32>" = "The frame's coloured lights at this point (`[[particle_lights]]`, held and dropped items in their `[[lights]]` colour while dynamic lights are on, and mods' visual lights), 0..1, to light the surface with as the pack likes; 0 where none reaches.",
        displaced: "f32" = "How much of the relief `[displacement]` gave this point as geometry, 0..1: 1 near the camera, where the surface already lies where `displacement` put it (`position` is that point; a parallax effect would count its depth twice), easing to 0 at `[displacement] distance`; always 0 without `[displacement]`.",
    },
};

/// What the material stage returns.
pub const SURFACE: Struct = Struct {
    name: "Surface",
    doc: "What `material` returns. Vanilla's own is `albedo * tint * vec4(lightmap, 1.0)`; \
          Horizon then applies the alpha test (cutout and translucent) and fog.",
    fields: fields! {
        color: "vec4<f32>" = "The lit colour, 0..1, with its alpha.",
    },
};

/// The entity stage's input (0.2): one point of a surface that is no block terrain.
pub const ENTITY_INPUT: Struct = Struct {
    name: "EntityInput",
    doc: "One point of the surface of an entity, a block entity, an item or a particle, for `fn entity(input: EntityInput) -> Surface`.",
    fields: fields! {
        albedo: "vec4<f32>" = "The texture's colour here.",
        tint: "vec4<f32>" = "The vertex colour without vanilla's directional shade (dyes, particle colours, fades).",
        overlay: "vec4<f32>" = "The flash vanilla lays over the surface (hurt, TNT, a creeper's swelling): rgb its colour, alpha how much of the surface it replaces. Alpha 0 without one.",
        lightmap: "vec3<f32>" = "Vanilla's light colour for `light` this frame.",
        shade: "f32" = "Vanilla's directional shade for this face as a factor on linear light, 0..1 (vanilla's value decoded with the 2.2 power, as every 0.2 colour is). 1 where vanilla applies none.",
        position: "vec3<f32>" = "The point, camera-relative, in blocks.",
        emission: "f32" = "1 on a layer vanilla draws at full brightness (spider and enderman eyes, the warden's glow), else 0. There `lightmap` is full light; `shade` stays vanilla's, which shades the warden's glow and not the eyes.",
        normal: "vec3<f32>" = "The surface's geometric normal, a unit vector in world axes, facing the camera, from the position's screen derivatives (as `MaterialInput.normal`, without its snap to the axes).",
        kind: "u32" = "What is drawn: 0 an entity (mobs, players, armour, vehicles), 1 a block entity (chests, signs, banners, beds), 2 a dropped or framed item, 3 reserved for the first-person hand, 4 a particle.",
        colored_light: "vec3<f32>" = "As `MaterialInput.colored_light`: the frame's coloured lights at this point, 0..1; 0 where none reaches.",
        translucent: "bool" = "Drawn with blending.",
        light: "vec2<f32>" = "Block and sky light, 0..1.",
        uv: "vec2<f32>" = "The texture coordinate.",
        screen: "vec2<f32>" = "Where the point is on the screen, 0..1 from the top left (as `MaterialInput.screen`).",
    },
};

/// The sky stage's input: one direction of the sky.
pub const SKY_INPUT: Struct = Struct {
    name: "SkyInput",
    doc: "One direction of the sky, for `fn sky(input: SkyInput) -> vec4<f32>`. The sun, moon, \
          stars and clouds are drawn over the result.",
    fields: fields! {
        direction: "vec3<f32>" = "Unit view ray, camera-relative world axes.",
        color: "vec4<f32>" = "Vanilla's sky colour along the ray (sky, fog and sunrise).",
    },
};

/// The input of the material stage's `displacement`, under `[displacement]`.
pub const DISPLACEMENT_INPUT: Struct = Struct {
    name: "DisplacementInput",
    doc: "One corner of the grid a block face near the camera is cut into, for `fn displacement(input: DisplacementInput) -> f32` (`[displacement]`), which returns how deep below the face, in blocks, the surface lies at `height`.",
    fields: fields! {
        position: "vec3<f32>" = "The corner on the flat face, camera-relative, in blocks.",
        normal: "vec3<f32>" = "The face's normal, a unit vector in world axes.",
        uv: "vec2<f32>" = "The texture coordinate inside the block's sprite (as `MaterialInput.uv`).",
        material: "u32" = "The `[[materials]]` id of the block texture (0 when none matches).",
        height: "f32" = "A LabPBR height, 0..1 (1 the top of the relief): the normal map's alpha here, or the texture's average height (what the face's edges are pinned to).",
    },
};

/// The vertex stage's input: one corner of a block's surface.
pub const VERTEX_INPUT: Struct = Struct {
    name: "VertexInput",
    doc: "One corner of a block's surface, for `fn vertex(input: VertexInput) -> vec3<f32>`, which returns where it is drawn (camera-relative, in blocks; `input.position` where it stays).",
    fields: fields! {
        position: "vec3<f32>" = "The corner, camera-relative, in blocks (`+ frame.camera_position` for the world's).",
        uv: "vec2<f32>" = "The texture coordinate inside the block's sprite.",
        material: "u32" = "The `[[materials]]` id of the block's sprite (0 when none matches).",
        light: "vec2<f32>" = "Block and sky light, 0..1.",
        tint: "vec4<f32>" = "The vertex colour (biome tint, face shade, ambient occlusion); alpha 1.",
        face: "u32" = "For a fluid, the face of the block the corner is on (as `MaterialInput.face`), else 0.",
        fluid: "u32" = "1 on a fluid's surface (water or lava), else 0.",
    },
};

/// The weather stage's input: one point of a rain or snow streak.
pub const WEATHER_INPUT: Struct = Struct {
    name: "WeatherInput",
    doc: "One point of a rain or snow streak, for `fn weather(input: WeatherInput) -> vec4<f32>`, \
          which returns the colour blended over the world (alpha its opacity).",
    fields: fields! {
        color: "vec4<f32>" = "The rain or snow texture's colour here times the streak's vertex colour (alpha 0.1..1).",
        light: "vec2<f32>" = "Block and sky light, 0..1.",
        position: "vec3<f32>" = "The point, camera-relative, in blocks.",
        snow: "bool" = "A snow streak (rain otherwise).",
    },
};

/// The tonemap stage's input (0.2): one pixel of the window.
pub const TONEMAP_INPUT: Struct = Struct {
    name: "TonemapInput",
    doc: "One pixel of an output (the window), for `fn tonemap(input: TonemapInput) -> vec3<f32>`, which returns its colour for the output `frame` describes: linear light, 1.0 at paper white, from 0 to `frame.headroom` (Horizon clamps it there).",
    fields: fields! {
        uv: "vec2<f32>" = "Where the pixel is, 0..1 from the top left.",
        pixel: "vec2<f32>" = "The pixel's centre, in pixels from the top left of the output (the window).",
        color: "vec3<f32>" = "The post chain's picture here (the world's without one), linear light, never negative or NaN.",
    },
};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_fields_carry_their_docs() {
        let wgsl = Frame::WGSL;
        assert_eq!(wgsl.fields.len(), 56);
        assert!(wgsl.fields.iter().all(|f| !f.doc.trim().is_empty()));
        // 0.1's 49 fields, then 0.2's seven: `luminance` is a `vec3`, on the next 16 bytes.
        assert_eq!(
            std::mem::size_of::<Frame>(),
            6 * 64 + 15 * 16 + 8 * 16 + 3 * 16
        );
        assert_eq!(Frame::OFFSETS[55], std::mem::size_of::<Frame>() - 16);
        assert_eq!(Frame::OFFSETS[Frame::FIELDS_0_1], 6 * 64 + 15 * 16 + 8 * 16);
        assert_eq!(
            Frame::line(crate::Api::V0_1).fields.len(),
            Frame::FIELDS_0_1
        );
        assert!(
            wgsl.wgsl()
                .contains("    camera_position: vec3<f32>,\n    time: f32,\n")
        );
    }
}


===== crates/horizon-shader-api/src/reference.rs (LOC bis 100k wurde abgeschnitten, falls größer) =====
//! docs/api/shaders-reference.md (0.1) and shaders-reference-0.2.md, generated from the stages
//! and inputs this crate defines (`tests/reference.rs` fails when a file drifts).
use crate::check::{MAX_EXPRESSIONS, MAX_TEXTURE_READS};
use crate::inputs::{DISPLACEMENT_INPUT, Frame, SURFACE, Struct};
use crate::manifest::{Api, MAX_GPU_MS, MAX_OPTIONS, MAX_POST_PASSES};
use crate::package::{MAX_TOTAL, MAX_WGSL};
use crate::stages::{GROUP, StageKind};

fn table(s: &Struct, offsets: Option<&[usize]>) -> String {
    let mut out = format!("### `{}`\n\n{}\n\n", s.name, one_line(s.doc));
    out += if offsets.is_some() {
        "| Field | Type | Offset | Meaning |\n| --- | --- | --- | --- |\n"
    } else {
        "| Field | Type | Meaning |\n| --- | --- | --- |\n"
    };
    for (i, f) in s.fields.iter().enumerate() {
        let offset = offsets.map_or(String::new(), |o| format!(" {} |", o[i]));
        out += &format!(
            "| `{}` | `{}` |{offset} {} |\n",
            f.name,
            f.ty,
            one_line(f.doc)
        );
    }
    out + "\n"
}

fn one_line(doc: &str) -> String {
    doc.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Where the line's reference lives, from the repository's root.
pub fn path(api: Api) -> &'static str {
    match api {
        Api::V0_1 => "docs/api/shaders-reference.md",
        Api::V0_2 => "docs/api/shaders-reference-0.2.md",
    }
}

/// 0.2's rules, after the introduction.
const RULES_0_2: &str = "\
**Experimental** ([stability.md](stability.md)): `horizon-shader check` takes 0.2 packs, the game draws them only
with `HORIZON_HDR_FRAME=float` set, the registry doesn't list them, and anything here may change in any release.
The design: [hdr-linear-light.md](../design/hdr-linear-light.md).

## Colour

Every colour a 0.2 stage reads or returns is **linear light**: BT.709 (sRGB) primaries by default, scene-referred,
1.0 is vanilla's white at paper white, more is brighter. A pack may ask for BT.2020 primaries, which hold colours
outside sRGB, with `[frame] primaries` (below). Horizon decodes vanilla's values with a 2.2 power (vanilla's, not
the piecewise sRGB curve), replacing negatives and NaN with 0 first, and encodes a stage's result the same way where
the frame stores gamma (`[frame] blend`, below).

- **Linear:** `MaterialInput` `albedo`, `tint`, `lightmap` and `colored_light`; `VertexInput.tint`; `SkyInput.color`;
  `WeatherInput.color`; `Frame` `sky_color` and `fog_color`; `block_texture`, `block_texture_level` and
  `block_light_color`; every colour texture a stage samples (`scene_color`, `previous`, `history`, the pack's targets,
  `opaque_color`, `reflection`, `shadow_color`).
- **Data, as in 0.1:** depth, normals, `light` levels, `emission`, every channel of the LabPBR maps, and the pack's
  `[[textures]]`.
- **`[[lights]]` and `[[particle_lights]]` colours** are written as in 0.1, in vanilla's gamma, and Horizon decodes
  them: `block_light_color` and `colored_light` are linear. `block_light_colors` holds them as written; read it through
  `block_light_color`.
- **Alpha is coverage only**, never light: brightness is in rgb alone. A post pass's alpha is ignored.

## Room to grow

`Frame`, the stage inputs (`SkyInput`, `VertexInput`, `MaterialInput`, `DisplacementInput`, `WeatherInput`,
`PostInput`, `TonemapInput`, `EntityInput`) and `surface_at`'s `SurfaceData` may gain fields in later releases. Read
their fields and pass them along, but don't construct them: `horizon-shader check` refuses `PostInput(...)` and the
like. `Surface` is yours to construct and keeps its one field; later material outputs come as helpers.

**New names reach a stage only if the pack asked for them.** A later release puts a new name before your files (a
helper, a struct, a resource, a constant) only under a manifest key the pack sets, or in a stage added later, whose
prelude is its own. A stage a pack has today keeps the names it has today, so a name of your own that is free now
stays yours: an addition doesn't break a pack that didn't ask for it. Names starting with `horizon_` are Horizon's
already, and new fields can't collide, since you don't construct those structs.

## The display

`frame.hdr`, `headroom`, `paper_white`, `peak` and `black_level` describe the display, read again every frame. With HDR
on, where the device keeps the HUD on a layer of its own, a 0.2 pack sees the display's: `hdr` 1, `paper_white` and
`peak` in nits, `headroom` the peak over paper white (at least 1) and `black_level` the display's black in nits.
Otherwise it sees SDR: `hdr` 0, `headroom` 1, `paper_white` and `peak` 80, `black_level` 0, and its picture ends on an
8-bit frame, clipped at white, before the camera overlays and the HUD draw. Horizon lifts the shadows onto
`black_level` after `[tonemap]`: read it, but don't apply it.

## `[frame] blend`

`blend = \"gamma\"` (the default) keeps the frame in vanilla's gamma, values above 1 kept: Horizon encodes the material,
sky and weather stages' results before they are stored and blended, so glass, water, clouds and particles blend as
vanilla's. `blend = \"linear\"` stores linear light, so see-through draws blend as light does: Horizon stores those
stages' results as they are and decodes its own draws (entities, particles, clouds, weather, the stages a pack leaves
out), so a solid surface looks as under `\"gamma\"`. A stage sees the same values either way. Where the device can't
draw a float frame the pack draws on an 8-bit one, in gamma. Under `\"linear\"` resource packs' `core/sky`,
`core/stars` and `core/rendertype_lines` shaders, which write gamma, give way to Horizon's own sky, stars and block
outline.

## `[frame] primaries`

`primaries = \"bt709\"` (the default) is the rule above. With `primaries = \"bt2020\"` every colour a stage reads or
returns is in BT.2020 primaries instead (D65 white, 1.0 still vanilla's white at paper white, values never negative).
It needs `blend = \"linear\"`, since a change of primaries is only right in linear light. `frame.primaries` says which
space the pack's colours are in, and `frame.luminance` holds that space's luminance weights: compute luminance as
`dot(color, frame.luminance)` and it is right in either. `\"bt2020\"` passes the check; the game doesn't serve it yet.

";

/// The entity stage's notes, after its input: what it returns, and vanilla's own.
const ENTITY_NOTES: &str = "\
`entity` lights what is no block terrain: `input.kind` says which. It returns the same `Surface` as `material` (rgb
linear light, 0 or more and unbounded; alpha its coverage), so a pack writes its lighting once and calls it from both
stages. Around it Horizon keeps vanilla's order: the alpha test on the returned alpha, then the enchantment glint
added on top, then fog. `horizon-shader check` takes the stage; **the game doesn't draw it yet** and refuses a pack
that has it. A pack without `[entity]` is drawn as before, and sees none of this stage's names. Until the game draws
the stage its prelude may still gain names; from then on the rule for new names holds for it too.

Vanilla's own, the picture a pack without the stage gets:

```wgsl
fn entity(input: EntityInput) -> Surface {
    let base = input.albedo.rgb * input.tint.rgb * input.shade;
    // Vanilla lays the flash over the surface in its gamma (the 2.2 power), before the light.
    let gamma = vec3<f32>(1.0 / 2.2);
    let flashed = pow(mix(pow(base, gamma), pow(input.overlay.rgb, gamma), input.overlay.a), vec3<f32>(2.2));
    return Surface(vec4<f32>(flashed * input.lightmap, input.albedo.a * input.tint.a));
}
```

Without a flash (`overlay.a` 0) that is `albedo * tint * shade * lightmap`. In linear light alone,
`mix(base, input.overlay.rgb, input.overlay.a) * input.lightmap` is the same flash a little brighter. The shade and
the light act on rgb only. `lightmap` holds no coloured light: where `colored_light` is above 0, Horizon's own draw
adds it to the light colour, and the expression above leaves it out.

";

/// The line's reference.
pub fn markdown(api: Api) -> String {
    let mut out = format!(
        "# Shader API reference ({api})\n\n\
         Generated from `crates/horizon-shader-api` (`HORIZON_WRITE_DOCS=1 cargo test -p horizon-shader-api --test reference`\n\
         rewrites it; the test fails when it drifts). The API's design and pack format: [shaders.md](shaders.md).\n\n"
    );
    if api == Api::V0_2 {
        out += RULES_0_2;
    }
    out += "A stage is a function your WGSL defines, with the signature below; Horizon puts the prelude (these structs, the\n\
            resources and helpers) before your files and calls the function from its own pass. Your files declare no\n\
            bindings and no entry points, and no names starting with `horizon_`.\n\n\
            ## Stages\n\n\
            | Stage | In `horizon-shaders.toml` | Your function |\n| --- | --- | --- |\n";
    for &kind in api.stages() {
        let key = match kind {
            StageKind::Post => "[[post]]",
            StageKind::Sky => "[sky]",
            StageKind::Material => "[material]",
            StageKind::Vertex => "[vertex]",
            StageKind::Weather => "[weather]",
            StageKind::Tonemap => "[tonemap]",
            StageKind::Entity => "[entity]",
        };
        out += &format!("| {} | `{key}` | `{}` |\n", kind.name(), kind.signature());
    }
    out += "\n";
    for &kind in api.stages() {
        out += &format!("## {}\n\n`{}`\n\n", kind.name(), kind.signature());
        out += &table(kind.input(), None);
        if kind == StageKind::Entity {
            out += ENTITY_NOTES;
        }
        if kind == StageKind::Material {
            let surface = table(&SURFACE, None);
            // 0.2's lit colour is linear light and may pass white; 0.1's reference keeps its text.
            out += &match api {
                Api::V0_1 => surface,
                Api::V0_2 => surface.replace(
                    "The lit colour, 0..1, with its alpha.",
                    "The lit colour: rgb linear light, 0 or more and unbounded (more than 1 is brighter than \
                     white); alpha its coverage.",
                ),
            };
            out += "Under `[displacement]` the stage also defines \
                    `fn displacement(input: DisplacementInput) -> f32`, called for each corner of the grid the \
                    faces near the camera are cut into; the corner moves along the face's normal by the depth it \
                    gives at the point's height less the depth at the texture's mean height, pinned at the face's \
                    edges and easing out over the last quarter of the distance.\n\n";
            out += &table(&DISPLACEMENT_INPUT, None);
        }
        out += &format!(
            "Resources (bind group {GROUP}):\n\n| Binding | Declaration | Meaning |\n| --- | --- | --- |\n"
        );
        for r in kind.resources() {
            out += &format!("| {} | `{}` | {} |\n", r.binding, r.ty, r.doc);
        }
        out += "\n";
        if kind == StageKind::Tonemap {
            out += "It is a pure mapping from the scene's light to the output its `frame` describes, run once per pixel of\n\
                    each output, after the post chain and before the camera overlays and the HUD. Today the display is the\n\
                    only output; Horizon may add others for the same frame, such as an SDR screenshot or icon, where `frame`'s\n\
                    display fields describe SDR (`hdr` 0, `headroom` 1, `paper_white` and `peak` 80, `black_level` 0). Its\n\
                    only output is the colour it returns, so nothing carries from one call to the next. A pack without it gets\n\
                    Horizon's: a clip at white in SDR, and in HDR the curve Horizon uses without a pack, which keeps light up\n\
                    to 60% of the peak as it is and rolls it off into the peak above. Either runs once: Horizon doesn't map a pack's\n\
                    result again. Horizon holds the result to 0 to `frame.headroom`, then lifts the shadows onto\n\
                    `frame.black_level`.\n\n";
            continue;
        }
        if kind != StageKind::Sky {
            out += "Helpers:\n\n";
        }
        if kind == StageKind::Post {
            out += "- `fn depth_at(uv: vec2<f32>) -> f32`: the world's depth at `uv`.\n\
                    - `fn view_position(uv: vec2<f32>, depth: f32) -> vec3<f32>`: the camera-relative position, in blocks, of\n  \
                    the point at `uv` and `depth`.\n\
                    - `fn surface_at(texel: vec2<i32>) -> SurfaceData`: the solid terrain's surface at a pixel, as the \
                    material stage's `set_surface` left it: `present` (false where the sky, an entity, water, glass or a \
                    particle shows instead), `normal` (world axes), `smoothness` and `data`.\n";
        }
        if kind == StageKind::Material {
            out += "- `fn block_texture(uv: vec2<f32>) -> vec4<f32>`: the surface's block texture at `uv`, anywhere on \
                    the sprite, without the tint.\n\
                    - `fn block_texture_level(uv: vec2<f32>, lod: f32) -> vec4<f32>`: the same at mip level `lod`.\n\
                    - `fn block_texture_size() -> vec2<f32>`: its size in texels.\n\
                    - `fn block_texture_lod() -> f32`: the mip level `block_texture` reads at this point.\n";
            out += "- `fn block_pbr_maps() -> bool`: whether the resource packs ship LabPBR maps (`_n`, `_s`).\n\
                    - `fn block_normal_map(uv: vec2<f32>) -> vec4<f32>`: the surface's LabPBR normal map at `uv` (rg the \
                    normal along `input.tangent` and down the texture, b ambient occlusion, a height); (0.5, 0.5, 1, 1) \
                    without one.\n\
                    - `fn block_specular_map(uv: vec2<f32>) -> vec4<f32>`: its LabPBR specular map (r smoothness, g F0 or a \
                    metal, b porosity or subsurface, a emission, 1 none); (0, 0, 0, 0) without one.\n\
                    - `fn block_normal_map_level(uv: vec2<f32>, lod: f32) -> vec4<f32>`, \
                    `fn block_specular_map_level(uv: vec2<f32>, lod: f32) -> vec4<f32>`: the same at the block texture's mip level `lod`.\n\
                    - `fn block_pbr_size() -> vec2<f32>`: the LabPBR maps' size in texels.\n\
                    - `fn set_surface(normal: vec3<f32>, smoothness: f32, data: f32)`: what the post stage's \
                    `surface_at` reads for this point of solid terrain (`data` the pack's own; the face's normal and 0, 0 unset).\n";
        }
        if kind == StageKind::Entity {
            out += "- `fn block_light_color(position: vec3<f32>) -> vec4<f32>`: the colour of the block light at the \
                    camera-relative `position` (rgb) and how strongly it reaches it (a), as the material stage's.\n";
        }
        if kind != StageKind::Sky {
            out += "- `fn shadow_position(position: vec3<f32>) -> vec3<f32>`: where the camera-relative point `position` is\n  \
                    stored in the shadow map, for `textureSampleCompareLevel`.\n\
                    - `fn shadow_distort(xy: vec2<f32>) -> vec2<f32>`: the map's distortion of a point at shadow clip `xy`.\n\n";
        }
        if kind == StageKind::Post {
            out += "A `[[post]]` entry with `output = \"<name>\"` writes a target of the pack's own, at its `scale` of the\n\
                    world's size (1, 0.5 or 0.25), instead of the next pass's `previous`; the prelude of every pass declares\n\
                    `var <name>: texture_2d<f32>` (group 3 from binding 32), which holds last frame's until written again (a\n\
                    pass reads a blank one in place of the target it writes).\n\n";
        }
    }
    out += "## The frame\n\n";
    let frame = Frame::line(api);
    out += &table(&frame, Some(&Frame::OFFSETS[..frame.fields.len()]));
    out += "## Anti-aliasing\n\n\
            While a pack's `[[post]]` chain draws the frame, the player's anti-aliasing settings do not run: `taa`, `fxaa`\n\
            and `upscaling` in `horizon-graphics.txt` have no effect, and the frame's projection is never jittered, because the\n\
            last post pass draws the picture itself and Horizon's own resolve, which does TAA, FXAA and TAA upscaling, is the\n\
            step it replaces. The world is still rendered at `resolutionScale` before the pack reads it.\n\n\
            A pack that wants smooth edges draws them itself, in a post pass: a spatial filter (FXAA, SMAA and the like) works on\n\
            `previous` as it is. A temporal pass cannot do what TAA does here, even though `history` and\n\
            `frame.previous_view_projection` give it the last frame: nothing moves the camera by a fraction of a texel from one\n\
            frame to the next, so a still camera gives it the same picture twice and there is no sub-pixel detail to gather.\n\n\
            Without a pack the settings apply as the player set them.\n\n";
    out += &format!(
        "## Options\n\n\
         Each `[[options]]` entry sets the WGSL `override` of the same name when the pipelines are built:\n\n\
         | `type` | Keys | The `override` |\n| --- | --- | --- |\n\
         | `bool` | `default` | `override <id>: bool` |\n\
         | `float` | `default`, `min`, `max`, `step` | `override <id>: f32` |\n\
         | `int` | `default`, `min`, `max` | `override <id>: i32` |\n\
         | `choice` | `values`, `default` (one of them) | `override <id>: u32`, the value's index |\n\n\
         ## Limits\n\n\
         - {MAX_POST_PASSES} post passes, {MAX_OPTIONS} options, `budget.gpu_ms` up to {MAX_GPU_MS}.\n\
         - {} KiB per WGSL file, {} MiB per pack.\n\
         - Per stage: {MAX_EXPRESSIONS} naga expressions over all its functions, {MAX_TEXTURE_READS} texture reads (samples,\n  \
         gathers and loads, the prelude's included).\n\n\
         ## The check\n\n\
         A pack runs only after it passes `horizon_shader_api::check` (the game when it loads a pack, the launcher before it\n\
         installs one, the registry's CI): each stage is parsed and validated by naga, checked against its signature and\n\
         the rules above, and translated for Vulkan (SPIR-V), Metal and DirectX 12 (HLSL) with its options at their\n\
         defaults, minimums and maximums. Every option must be an `override` of its type in some stage; an `override`\n\
         that is no option needs a default.\n",
        MAX_WGSL >> 10,
        MAX_TOTAL >> 20
    );
    out
}


===== crates/horizon-shader-api/src/check.rs (LOC bis 100k wurde abgeschnitten, falls größer) =====
//! The check a pack passes before it runs: in the game when it loads (a pack
//! that fails keeps the last good one drawing), in the launcher before it
//! installs, in the registry's CI, and in `horizon-shader check`.
//!
//! Each stage is built as the renderer builds it, parsed and validated by
//! naga, checked against its signature and the API's rules (no bindings, no
//! entry points, no `horizon_` names; in 0.2 none of the structs Horizon hands it
//! constructed), then translated to SPIR-V, Metal and HLSL with its options at their
//! defaults, minimums and maximums.
use crate::inputs::{DISPLACEMENT_INPUT, Frame};
use crate::manifest::{OptionKind, PackOption};
use crate::package::Pack;
use crate::stages::{Composed, StageKind, compose};
use naga::valid::{Capabilities, ModuleInfo, ValidationFlags, Validator};
use std::collections::HashSet;
use std::fmt;

/// naga expressions a stage may hold, over all its functions.
pub const MAX_EXPRESSIONS: usize = 20_000;
/// Texture reads (samples, gathers and loads) a stage may write.
pub const MAX_TEXTURE_READS: usize = 64;

/// What is wrong, and where: a file of the pack, with the line and column
/// when known (0 when not).
#[derive(Clone, Debug, PartialEq)]
pub struct Problem {
    pub file: String,
    pub line: usize,
    pub column: usize,
    pub message: String,
}

impl fmt::Display for Problem {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        if self.line == 0 {
            write!(f, "{}: {}", self.file, self.message)
        } else {
            write!(
                f,
                "{}:{}:{}: {}",
                self.file, self.line, self.column, self.message
            )
        }
    }
}

fn problem(file: &str, message: impl Into<String>) -> Problem {
    Problem {
        file: file.to_owned(),
        line: 0,
        column: 0,
        message: message.into(),
    }
}

/// One stage that passed, ready for the renderer.
#[derive(Debug)]
pub struct CheckedStage {
    pub kind: StageKind,
    pub file: String,
    /// The manifest's name for it, else its file.
    pub label: String,
    pub module: naga::Module,
    pub info: ModuleInfo,
    /// The stage's WGSL without the entry points (the prelude, the shared
    /// files, the file), for a renderer that calls the stage function from
    /// its own shader (the sky).
    pub source: String,
    pub expressions: usize,
    pub texture_reads: usize,
}

impl CheckedStage {
    /// Whether the stage's function, or a function it calls, reads the prelude's `global`
    /// (a resource of the stage, such as `reflection`).
    pub fn reads(&self, global: &str) -> bool {
        let Some((function, _)) = self
            .module
            .functions
            .iter()
            .find(|(_, f)| f.name.as_deref() == Some(self.kind.function()))
        else {
            return false;
        };
        self.module
            .global_variables
            .iter()
            .filter(|(_, g)| g.name.as_deref() == Some(global))
            .any(|(handle, _)| !self.info[function][handle].is_empty())
    }
}

#[derive(Debug)]
pub struct Report {
    pub stages: Vec<CheckedStage>,
    /// The manifest's `[sky]`.
    pub sky: Option<crate::manifest::Stage>,
    /// The manifest's `[reflection]`.
    pub reflection: Option<crate::manifest::Reflection>,
    /// The manifest's `[shadow]`.
    pub shadow: Option<crate::manifest::Shadow>,
    /// The manifest's `[material] fog`: whether Horizon fogs the material's colour.
    pub material_fog: bool,
    /// The manifest's `[[textures]]`, and each image decoded, in that order.
    pub textures: Vec<(crate::manifest::PackTexture, Image)>,
    /// The manifest the stages were checked against.
    pub manifest: crate::manifest::Manifest,
}

#[derive(Clone, Debug)]
pub struct Image {
    pub width: u32,
    pub height: u32,
    /// RGBA, 8 bits a channel, rows from the top.
    pub rgba: Vec<u8>,
}

/// Decodes the PNG `bytes` into RGBA8.
pub fn decode_png(bytes: &[u8]) -> Result<Image, String> {
    let mut decoder = png::Decoder::new(std::io::Cursor::new(bytes));
    decoder.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut reader = decoder.read_info().map_err(|e| e.to_string())?;
    let (width, height) = (reader.info().width, reader.info().height);
    let max = crate::manifest::MAX_TEXTURE_SIZE;
    if width == 0 || height == 0 || width > max || height > max {
        return Err(format!(
            "{width}×{height}; a texture is at most {max}×{max}"
        ));
    }
    let mut buffer = vec![0; reader.output_buffer_size().ok_or("too large")?];
    let frame = reader.next_frame(&mut buffer).map_err(|e| e.to_string())?;
    let data = &buffer[..frame.buffer_size()];
    let pixels = (width * height) as usize;
    let rgba = match frame.color_type {
        png::ColorType::Rgba => data.to_vec(),
        png::ColorType::Rgb => data
            .chunks(3)
            .flat_map(|c| [c[0], c[1], c[2], 255])
            .collect(),
        png::ColorType::GrayscaleAlpha => data
            .chunks(2)
            .flat_map(|c| [c[0], c[0], c[0], c[1]])
            .collect(),
        png::ColorType::Grayscale => data.iter().flat_map(|&g| [g, g, g, 255]).collect(),
        png::ColorType::Indexed => return Err("indexed colour was not expanded".into()),
    };
    if rgba.len() != pixels * 4 {
        return Err("unexpected pixel data".into());
    }
    Ok(Image {
        width,
        height,
        rgba,
    })
}

/// Checks every stage of `pack`, and that each option is an `override` of
/// its type in some stage, or one `[shadow]` sizes its map by. Returns every problem
/// found, not just the first.
pub fn check(pack: &Pack) -> Result<Report, Vec<Problem>> {
    let m = &pack.manifest;
    let stages = m
        .sky
        .iter()
        .map(|s| (StageKind::Sky, s))
        .chain(m.vertex.iter().map(|s| (StageKind::Vertex, s)))
        .chain(m.material.iter().map(|s| (StageKind::Material, s)))
        .chain(m.weather.iter().map(|s| (StageKind::Weather, s)))
        .chain(m.post.iter().map(|s| (StageKind::Post, s)))
        .chain(m.tonemap.iter().map(|s| (StageKind::Tonemap, s)))
        .chain(m.entity.iter().map(|s| (StageKind::Entity, s)));
    let (mut checked, mut problems) = (Vec::new(), Vec::new());
    for (kind, stage) in stages {
        match check_stage(pack, kind, &stage.file) {
            Ok(mut c) => {
                c.label = stage.name.clone().unwrap_or_else(|| stage.file.clone());
                checked.push(c);
            }
            Err(p) => problems.extend(p),
        }
    }
    // The options the shadow map's size follows need no `override`: the frame has the size.
    let sizes: Vec<&String> = m
        .shadow
        .iter()
        .flat_map(|s| s.resolution_option.iter().chain(&s.distance_option))
        .collect();
    if problems.is_empty() {
        for option in m.options.iter().filter(|o| !sizes.contains(&&o.id)) {
            let used = checked.iter().any(|c| {
                c.module
                    .overrides
                    .iter()
                    .any(|(_, o)| o.name.as_deref() == Some(&option.id))
            });
            if !used {
                problems.push(problem(
                    crate::MANIFEST,
                    format!(
                        "option {:?}: no stage declares `override {}: {}`",
                        option.id,
                        option.id,
                        option.kind.wgsl_type()
                    ),
                ));
            }
        }
    }
    let mut textures = Vec::new();
    for t in &m.textures {
        match decode_png(pack.source_bytes(&t.file).unwrap_or_default()) {
            Ok(image) => textures.push((t.clone(), image)),
            Err(e) => problems.push(problem(&t.file, e)),
        }
    }
    if problems.is_empty() {
        Ok(Report {
            sky: pack.manifest.sky.clone(),
            stages: checked,
            textures,
            reflection: m.reflection.clone(),
            shadow: m.shadow.clone(),
            material_fog: m.material.as_ref().and_then(|s| s.fog).unwrap_or(true),
            manifest: m.clone(),
        })
    } else {
        Err(problems)
    }
}

/// Builds and checks one stage of `pack` from its file.
pub fn check_stage(pack: &Pack, kind: StageKind, file: &str) -> Result<CheckedStage, Vec<Problem>> {
    // First without the entry points, so a missing or mistyped stage function
    // is reported as such rather than as a call that doesn't resolve.
    let mut own = compose(pack, kind, file);
    let entries = own.parts.pop().expect("entries are the last part");
    own.text.truncate(entries.1.start);
    // The material prelude's LabPBR functions call into the renderer: a stand-in here.
    if kind == StageKind::Material {
        own.text += crate::stages::PBR_STUB;
    }
    let module = parse(&own)?;
    own.text.truncate(entries.1.start);
    let mut problems = signature(&module, kind, file);
    if kind == StageKind::Material && pack.manifest.displacement.is_some() {
        problems.extend(function_signature(
            &module,
            "displacement",
            &["DisplacementInput"],
            "f32",
            crate::stages::DISPLACEMENT_SIGNATURE,
            file,
        ));
    }
    problems.extend(api_rules(&module, kind, &own));
    // 0.1's structs won't grow: it is retired when 0.2 is on by default.
    if pack.manifest.api == crate::Api::V0_2 {
        problems.extend(constructions(&module, &own));
    }
    problems.extend(options(&module, &pack.manifest.options, file));
    if !problems.is_empty() {
        return Err(problems);
    }
    let composed = compose(pack, kind, file);
    let module = parse(&composed)?;
    let info = Validator::new(ValidationFlags::all(), Capabilities::default())
        .validate(&module)
        .map_err(|e| {
            let at = e.spans().next().and_then(|(span, _)| span.to_range());
            let mut message = e.as_inner().to_string();
            let mut source = std::error::Error::source(e.as_inner());
            while let Some(s) = source {
                message += &format!(": {s}");
                source = s.source();
            }
            vec![located(&composed, at.map(|r| r.start), message)]
        })?;
    let (expressions, texture_reads) = cost(&module);
    let mut problems = Vec::new();
    if expressions > MAX_EXPRESSIONS {
        problems.push(problem(
            file,
            format!("{expressions} expressions; a stage may hold {MAX_EXPRESSIONS}"),
        ));
    }
    if texture_reads > MAX_TEXTURE_READS {
        problems.push(problem(
            file,
            format!("{texture_reads} texture reads; a stage may write {MAX_TEXTURE_READS}"),
        ));
    }
    problems.extend(translate(&module, &info, &pack.manifest.options, file));
    if !problems.is_empty() {
        return Err(problems);
    }
    Ok(CheckedStage {
        kind,
        file: file.to_owned(),
        label: file.to_owned(),
        module,
        info,
        source: own.text,
        expressions,
        texture_reads,
    })
}

fn located(composed: &Composed, offset: Option<usize>, message: String) -> Problem {
    match offset {
        Some(at) => {
            let (file, line, column) = composed.locate(at);
            Problem {
                file: file.to_owned(),
                line,
                column,
                message,
            }
        }
        None => problem(&composed.parts[composed.parts.len() - 2].0, message),
    }
}

fn parse(composed: &Composed) -> Result<naga::Module, Vec<Problem>> {
    naga::front::wgsl::parse_str(&composed.text).map_err(|e| {
        let label = e.labels().next();
        let mut message = e.message().to_owned();
        if let Some((_, text)) = label.filter(|(_, t)| !t.is_empty() && !message.contains(*t)) {
            message += &format!(" ({text})");
        }
        let at = label.and_then(|(span, _)| span.to_range()).map(|r| r.start);
        vec![located(composed, at, message)]
    })
}

fn type_name(module: &naga::Module, ty: naga::Handle<naga::Type>) -> String {
    let t = &module.types[ty];
    if let Some(name) = &t.name {
        return name.clone();
    }
    match t.inner {
        naga::TypeInner::Scalar(s) => scalar_name(s).to_owned(),
        naga::TypeInner::Vector { size, scalar } => {
            format!("vec{}<{}>", size as u8, scalar_name(scalar))
        }
        _ => format!("{:?}", t.inner),
    }
}

fn scalar_name(s: naga::Scalar) -> &'static str {
    match (s.kind, s.width) {
        (naga::ScalarKind::Bool, _) => "bool",
        (naga::ScalarKind::Float, 4) => "f32",
        (naga::ScalarKind::Sint, 4) => "i32",
        (naga::ScalarKind::Uint, 4) => "u32",
        _ => "another scalar",
    }
}

fn signature(module: &naga::Module, kind: StageKind, file: &str) -> Vec<Problem> {
    let found = module
        .functions
        .iter()
        .find(|(_, f)| f.name.as_deref() == Some(kind.function()));
    let Some((_, f)) = found else {
        return vec![problem(file, format!("defines no `{}`", kind.signature()))];
    };
    let args: Vec<String> = f
        .arguments
        .iter()
        .map(|a| type_name(module, a.ty))
        .collect();
    let result = f.result.as_ref().map(|r| type_name(module, r.ty));
    if args == [kind.input().name] && result.as_deref() == Some(kind.output()) {
        return Vec::new();
    }
    vec![problem(
        file,
        format!(
            "`fn {}({}) -> {}` should be `{}`",
            kind.function(),
            args.join(", "),
            result.as_deref().unwrap_or("()"),
            kind.signature()
        ),
    )]
}

/// The module defines `fn <name>(<args>) -> <output>`, written out as `expected`.
fn function_signature(
    module: &naga::Module,
    name: &str,
    args_expected: &[&str],
    output: &str,
    expected: &str,
    file: &str,
) -> Vec<Problem> {
    let found = module
        .functions
        .iter()
        .find(|(_, f)| f.name.as_deref() == Some(name));
    let Some((_, f)) = found else {
        return vec![problem(file, format!("defines no `{expected}`"))];
    };
    let args: Vec<String> = f
        .arguments
        .iter()
        .map(|a| type_name(module, a.ty))
        .collect();
    let result = f.result.as_ref().map(|r| type_name(module, r.ty));
    if args == args_expected && result.as_deref() == Some(output) {
        return Vec::new();
    }
    vec![problem(
        file,
        format!(
            "`fn {name}({}) -> {}` should be `{expected}`",
            args.join(", "),
            result.as_deref().unwrap_or("()"),
        ),
    )]
}

/// The names of everything a module defines at its top level.
fn names(module: &naga::Module) -> HashSet<String> {
    let types = module.types.iter().filter_map(|(_, t)| t.name.clone());
    let functions = module.functions.iter().filter_map(|(_, f)| f.name.clone());
    let globals = module
        .global_variables
        .iter()
        .filter_map(|(_, g)| g.name.clone());
    let constants = module.constants.iter().filter_map(|(_, c)| c.name.clone());
    let overrides = module.overrides.iter().filter_map(|(_, o)| o.name.clone());
    types
        .chain(functions)
        .chain(globals)
        .chain(constants)
        .chain(overrides)
        .collect()
}

/// A pack's files declare no bindings, no entry points and no `horizon_`
/// names: what the prelude doesn't define is the pack's.
fn api_rules(module: &naga::Module, kind: StageKind, own: &Composed) -> Vec<Problem> {
    // The prelude as composed: the stage's own, with the pack's `[[textures]]`. The material
    // prelude's LabPBR functions call into the renderer: its stand-in is ours too.
    let mut text = own.text[own.parts[0].1.clone()].to_owned();
    if kind == StageKind::Material {
        text += crate::stages::PBR_STUB;
    }
    let prelude = naga::front::wgsl::parse_str(&text).expect("the prelude parses");
    let ours = names(&prelude);
    let file = &own.parts[own.parts.len() - 1].0;
    let mut problems = Vec::new();
    for e in &module.entry_points {
        problems.push(problem(
            file,
            format!(
                "declares the entry point `{}`: a stage is a function, Horizon adds the entry points",
                e.name
            ),
        ));
    }
    for (_, g) in module.global_variables.iter() {
        let name = g.name.clone().unwrap_or_default();
        if g.binding.is_some() && !ours.contains(&name) {
            problems.push(problem(
                file,
                format!(
                    "declares the binding `{name}`: a stage reads only the resources of its prelude"
                ),
            ));
        }
    }
    let mut theirs: Vec<String> = names(module)
        .into_iter()
        .filter(|n| !ours.contains(n) && n.starts_with("horizon_"))
        .collect();
    theirs.sort();
    for name in theirs {
        problems.push(problem(
            file,
            format!("`{name}`: names starting with horizon_ are Horizon's"),
        ));
    }
    problems
}

/// 0.2: the pack's files construct none of the structs Horizon hands a stage (`Frame`, the
/// stage inputs and the post helpers' `SurfaceData`). They may gain fields, which would break a
/// positional `PostInput(...)`; reading them and passing them along stay as they are. `Surface`,
/// which `material` returns, is built.
fn constructions(module: &naga::Module, own: &Composed) -> Vec<Problem> {
    let provided: Vec<&str> = StageKind::ALL
        .iter()
        .map(|k| k.input().name)
        .chain([Frame::WGSL.name, DISPLACEMENT_INPUT.name, "SurfaceData"])
        .collect();
    let arenas = module
        .functions
        .iter()
        .map(|(_, f)| &f.expressions)
        .chain([&module.global_expressions]);
    let in_pack = |at: Option<usize>| {
        at.is_some_and(|at| own.parts[1..].iter().any(|(_, r)| r.contains(&at)))
    };
    let mut problems = Vec::new();
    for arena in arenas {
        for (handle, e) in arena.iter() {
            let naga::Expression::Compose { ty, .. } = *e else {
                continue;
            };
            let Some(name) = module.types[ty].name.as_deref() else {
                continue;
            };
            let at = arena.get_span(handle).to_range().map(|r| r.start);
            // Built in the pack's files (the prelude's helpers aren't the pack's), as a struct the
            // prelude declares (a pack's own struct of the same name is its own).
            let horizon_s = (module.types.get_span(ty).to_range())
                .is_some_and(|r| own.parts[0].1.contains(&r.start));
            if provided.contains(&name) && horizon_s && in_pack(at) {
                problems.push(located(
                    own,
                    at,
                    format!("constructs `{name}`: it is Horizon's and may gain fields; read it, don't construct it"),
                ));
            }
        }
    }
    problems
}

/// Each `override` is an option of its type, or has a default of its own.
fn options(module: &naga::Module, options: &[PackOption], file: &str) -> Vec<Problem> {
    let mut problems = Vec::new();
    for (_, o) in module.overrides.iter() {
        let name = o.name.as_deref().unwrap_or("?");
        let ty = type_name(module, o.ty);
        match options.iter().find(|opt| opt.id == name) {
            Some(opt) if ty != opt.kind.wgsl_type() => problems.push(problem(
                file,
                format!(
                    "`override {name}: {ty}`: option {name:?} is a {}, so its override is `{}`",
                    kind_name(&opt.kind),
                    opt.kind.wgsl_type()
                ),
            )),
            None if o.init.is_none() => problems.push(problem(
                file,
                format!("`override {name}` has no default and no [[options]] entry"),
            )),
            _ => {}
        }
    }
    problems
}

fn kind_name(kind: &OptionKind) -> &'static str {
    match kind {
        OptionKind::Bool { .. } => "bool",
        OptionKind::Float { .. } => "float",
        OptionKind::Int { .. } => "int",
        OptionKind::Choice { .. } => "choice",
    }
}

fn cost(module: &naga::Module) -> (usize, usize) {
    let functions = module
        .functions
        .iter()
        .map(|(_, f)| f)
        .chain(module.entry_points.iter().map(|e| &e.function));
    let (mut expressions, mut reads) = (0, 0);
    for f in functions {
        expressions += f.expressions.len();
        reads += f
            .expressions
            .iter()
            .filter(|(_, e)| {
                matches!(
                    e,
                    naga::Expression::ImageSample { .. } | naga::Expression::ImageLoad { .. }
                )
            })
            .count();
    }
    (expressions, reads)
}

/// The option values a pack is translated with: its defaults, then every
/// option at its minimum, then at its maximum.
fn option_sets(options: &[PackOption]) -> [(&'static str, Vec<(String, f64)>); 3] {
    let at = |pick: fn(&OptionKind) -> f64| {
        options
            .iter()
            .map(|o| (o.id.clone(), pick(&o.kind)))
            .collect()
    };
    [
        ("defaults", at(OptionKind::default_constant)),
        (
            "minimums",
            at(|k| match *k {
                OptionKind::Bool { .. } | OptionKind::Choice { .. } => 0.0,
                OptionKind::Float { min, .. } => f64::from(min),
                OptionKind::Int { min, .. } => f64::from(min),
            }),
        ),
        (
            "maximums",
            at(|k| match k {
                OptionKind::Bool { .. } => 1.0,
                OptionKind::Choice { values, .. } => (values.len() - 1) as f64,
                OptionKind::Float { max, .. } => f64::from(*max),
                OptionKind::Int { max, .. } => f64::from(*max),
            }),
        ),
    ]
}

/// Translates every entry point for Vulkan (SPIR-V), Metal and DirectX 12
/// (HLSL) with each option set, as wgpu does when it builds the pipelines.
fn translate(
    module: &naga::Module,
    info: &ModuleInfo,
    options: &[PackOption],
    file: &str,
) -> Vec<Problem> {
    let present: HashSet<&str> = module
        .overrides
        .iter()
        .filter_map(|(_, o)| o.name.as_deref())
        .collect();
    let mut problems = Vec::new();
    for (set, values) in option_sets(options) {
        let mut constants = naga::back::PipelineConstants::default();
        for (id, value) in values
            .into_iter()
            .filter(|(id, _)| present.contains(id.as_str()))
        {
            constants.insert(id, value);
        }
        for e in &module.entry_points {
            let fail = |backend: &str, err: String| {
                problem(
                    file,
                    format!("with the options at their {set}, {backend} refuses it: {err}"),
                )
            };
            let processed = naga::back::pipeline_constants::process_overrides(
                module,
                info,
                Some((e.stage, &e.name)),
                &constants,
            );
            let (m, i) = match processed {
                Ok(p) => p,
                Err(err) => {
                    problems.push(fail("the override step", err.to_string()));
                    return problems;
                }
            };
            let spv = naga::back::spv::write_vec(
                &m,
                &i,
                &naga::back::spv::Options::default(),
                Some(&naga::back::spv::PipelineOptions {
                    shader_stage: e.stage,
                    entry_point: e.name.clone(),
                }),
            );
            let msl = naga::back::msl::write_string(
                &m,
                &i,
                &naga::back::msl::Options {
                    lang_version: (2, 2),
                    ..Default::default()
                },
                &naga::back::msl::PipelineOptions {
                    entry_point: Some((e.stage, e.name.clone())),
                    ..Default::default()
                },
            );
            let mut hlsl = String::new();
            let hlsl_result = naga::back::hlsl::Writer::new(
                &mut hlsl,
                &naga::back::hlsl::Options::default(),
                &naga::back::hlsl::PipelineOptions {
                    entry_point: Some((e.stage, e.name.clone())),
                },
            )
            .write(&m, &i, None);
            let errors = [
                ("Vulkan (SPIR-V)", spv.err().map(|e| e.to_string())),
                ("Metal", msl.err().map(|e| e.to_string())),
                (
                    "DirectX 12 (HLSL)",
                    hlsl_result.err().map(|e| e.to_string()),
                ),
            ];
            for (backend, err) in errors {
                if let Some(err) = err {
                    problems.push(fail(backend, err));
                }
            }
            if !problems.is_empty() {
                return problems;
            }
        }
    }
    problems
}


===== crates/horizon-shader-api/src/manifest.rs (LOC bis 100k wurde abgeschnitten, falls größer) =====
//! `horizon-shaders.toml`, a shader pack's manifest (schema 1, docs/shaders.md).
use serde::Deserialize;

/// The manifest's file name at the root of a pack.
pub const MANIFEST: &str = "horizon-shaders.toml";
/// The manifest schema this build reads.
pub const SCHEMA: u32 = 1;
/// The shader API line packs are written for unless they opt into a newer one: what the
/// templates write, and what the game and the registry take.
pub const API: &str = Api::V0_1.as_str();

/// A shader API line: the stages, their signatures and the inputs a pack's WGSL may read.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Api {
    /// Vanilla's gamma values.
    V0_1,
    /// Linear light (docs/design/hdr-linear-light.md). Experimental: checked, not yet drawn.
    V0_2,
}

impl Api {
    /// Every line this build reads and checks, oldest first.
    pub const SERVED: [Api; 2] = [Api::V0_1, Api::V0_2];

    /// The manifest's `api` value.
    pub const fn as_str(self) -> &'static str {
        match self {
            Api::V0_1 => "0.1",
            Api::V0_2 => "0.2",
        }
    }

    pub fn parse(line: &str) -> Option<Api> {
        Self::SERVED.into_iter().find(|a| a.as_str() == line)
    }
}

impl std::fmt::Display for Api {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

/// `[frame] blend` (0.2): what the frame stores, and so how see-through draws blend.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Blend {
    /// Vanilla's gamma, values above 1 kept: Horizon encodes a stage's result before it is
    /// stored and blended.
    #[default]
    Gamma,
    /// Linear light: glass, water and smoke blend as light does.
    Linear,
}

/// `[frame] primaries` (0.2): the primaries of every colour a stage reads or returns.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Primaries {
    /// BT.709 (sRGB).
    #[default]
    Bt709,
    /// BT.2020, for colours outside sRGB. Needs `[frame] blend = "linear"`.
    Bt2020,
}

impl Primaries {
    /// `Frame.luminance`: the weights that give a colour's luminance in these primaries.
    pub const fn luminance(self) -> [f32; 3] {
        match self {
            Primaries::Bt709 => [0.2126, 0.7152, 0.0722],
            Primaries::Bt2020 => [0.2627, 0.6780, 0.0593],
        }
    }
}
/// Full-screen passes a pack may chain.
pub const MAX_POST_PASSES: usize = 12;
/// Options a pack may declare.
pub const MAX_OPTIONS: usize = 64;
/// Settings pages a pack may declare, and the items one page may hold.
pub const MAX_PAGES: usize = 32;
pub const MAX_PAGE_ITEMS: usize = 64;
/// The most GPU time a pack may declare for itself, in milliseconds.
pub const MAX_GPU_MS: f32 = 16.0;
/// `[[materials]]` entries a manifest may declare.
pub const MAX_MATERIALS: usize = 1024;
/// `[[textures]]` a pack may declare, and the side of the largest.
pub const MAX_TEXTURES: usize = 8;
pub const MAX_TEXTURE_SIZE: u32 = 2048;
/// `[[lights]]` entries a manifest may declare.
pub const MAX_LIGHTS: usize = 256;
/// `[[particle_lights]]` entries a manifest may declare.
pub const MAX_PARTICLE_LIGHTS: usize = 32;
/// Sprite tags a pack may declare: the bits of `MaterialInput.tags`.
pub const MAX_TAGS: usize = 32;

/// A checked manifest.
#[derive(Clone, Debug, PartialEq)]
pub struct Manifest {
    /// `[a-z0-9_]{1,64}`: the pack's settings key and registry id.
    pub id: String,
    pub name: String,
    pub version: String,
    /// The API line the pack is written for.
    pub api: Api,
    pub description: String,
    pub authors: Vec<String>,
    pub license: Option<String>,
    /// WGSL files put before every stage's own file, in order.
    pub shared: Vec<String>,
    pub sky: Option<Stage>,
    pub material: Option<Stage>,
    /// Where corners of terrain are drawn: needs `material`, and shares its module.
    pub vertex: Option<Stage>,
    /// The colour of rain and snow streaks (Minecraft's own when absent).
    pub weather: Option<Stage>,
    /// Full-screen passes, in the order they run.
    pub post: Vec<Stage>,
    /// 0.2: the picture for the display, after the post chain (Horizon's tone curve when absent).
    pub tonemap: Option<Stage>,
    /// 0.2: the lit colour of entities, block entities, items and particles (Horizon's own when
    /// absent). Checked, not yet drawn.
    pub entity: Option<Stage>,
    /// 0.2: `[frame] blend`.
    pub blend: Blend,
    /// 0.2: `[frame] primaries`.
    pub primaries: Primaries,
    pub options: Vec<PackOption>,
    /// How the settings page lays the options out; the first page is the one it opens on.
    /// Empty: one page with every option.
    pub pages: Vec<OptionPage>,
    /// Sprite tags the material stage reads, in bit order.
    pub tags: Vec<SpriteTag>,
    /// Material ids by sprite: the first entry with a matching pattern wins.
    pub materials: Vec<Material>,
    /// Images every stage reads, in order (`TEXTURE_BINDING` + their index).
    pub textures: Vec<PackTexture>,
    /// The colour of block light by the block giving it off: the first entry with a matching
    /// pattern wins (`Manifest::light_of`).
    pub lights: Vec<LightColor>,
    /// Particles that join the frame's coloured lights (`MaterialInput.colored_light`): the first
    /// entry naming a particle wins.
    pub particle_lights: Vec<ParticleLight>,
    pub budget: Budget,
    /// When the material stage's water mirror (`reflection`) is drawn.
    pub reflection: Option<Reflection>,
    /// The shadow map the material and post stages read, if the pack asks for one.
    pub shadow: Option<Shadow>,
    /// Relief as geometry near the camera, if the pack asks for it; needs `[material]`.
    pub displacement: Option<Displacement>,
}

/// `[displacement]`: within `distance` of the camera, the faces of solid terrain whose
/// resource pack textures have LabPBR heights are drawn as a grid of `cells` by `cells`, each
/// corner moved along the face's normal by the material stage's
/// `fn displacement(input: DisplacementInput) -> f32`: relief that is geometry, which
/// occludes itself, writes its depth and is lit at its true place.
#[derive(Clone, Debug, PartialEq)]
pub struct Displacement {
    /// How far from the camera faces are displaced, in blocks; the relief eases out over the
    /// last quarter.
    pub distance: f32,
    /// The grid's cells along a face's side (fewer where the textures have fewer texels).
    pub cells: u32,
    /// The `bool` option that turns it on, if any (else it is always on).
    pub option: Option<String>,
    /// A `choice` option whose values are cell counts, if any: the player's value replaces
    /// `cells`.
    pub cells_option: Option<String>,
    /// A `bool` option, if any: while it is on each cell is a flat step with walls, the
    /// height map's texels standing out sharply, rather than a smooth surface through them.
    pub steps_option: Option<String>,
}

/// How far from the camera `[displacement]` reaches, in blocks, and its grid's cells a side.
pub const DISPLACEMENT_DISTANCES: std::ops::RangeInclusive<f32> = 4.0..=32.0;
pub const DISPLACEMENT_CELLS: std::ops::RangeInclusive<u32> = 4..=64;

/// `[shadow]`: the renderer draws the solid terrain and entities as the sun (the moon by night)
/// sees them into a square depth map each frame, which the material and post stages read.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Shadow {
    /// The map's side, in texels.
    #[serde(default = "default_shadow_resolution")]
    pub resolution: u32,
    /// Half the side of the square the map covers around the camera, in blocks.
    #[serde(default = "default_shadow_distance")]
    pub distance: f32,
    /// `[[materials]]` ids drawn into the map whole, their cutouts ignored: leaves cast
    /// a full shadow, say, whatever holes they show.
    #[serde(default)]
    pub solid_materials: Vec<u32>,
    /// The option the map is drawn while it is not 0 (a bool on, a number other than 0), if
    /// any: while it is 0 there is no map and no shadow pass, and `has_shadow` reads 0.
    #[serde(default)]
    pub option: Option<String>,
    /// An `int` option, or a `choice` whose values are numbers, if any: the player's value
    /// replaces `resolution`.
    #[serde(default)]
    pub resolution_option: Option<String>,
    /// An `int` option, or a `choice` whose values are numbers, if any: the player's value
    /// replaces `distance`.
    #[serde(default)]
    pub distance_option: Option<String>,
}

impl Default for Shadow {
    /// `[shadow]` with no keys.
    fn default() -> Self {
        Shadow {
            resolution: default_shadow_resolution(),
            distance: default_shadow_distance(),
            solid_materials: Vec::new(),
            option: None,
            resolution_option: None,
            distance_option: None,
        }
    }
}

/// The shadow map's side, in texels.
pub const SHADOW_RESOLUTIONS: std::ops::RangeInclusive<u32> = 256..=8192;
/// Half the side of the square the shadow map covers, in blocks.
pub const SHADOW_DISTANCES: std::ops::RangeInclusive<f32> = 32.0..=512.0;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawDisplacement {
    #[serde(default = "default_displacement_distance")]
    distance: f32,
    #[serde(default = "default_displacement_cells")]
    cells: u32,
    option: Option<String>,
    cells_option: Option<String>,
    steps_option: Option<String>,
}

fn default_displacement_distance() -> f32 {
    12.0
}

fn default_displacement_cells() -> u32 {
    16
}

fn default_shadow_resolution() -> u32 {
    2048
}

fn default_shadow_distance() -> f32 {
    128.0
}

/// `[reflection]`: when Horizon draws the water mirror the material stage reads as
/// `reflection`. Without it, whenever the stage reads that texture.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Reflection {
    /// The option the mirror is drawn while it is not 0 (a bool on, a number other than 0),
    /// if any.
    #[serde(default)]
    pub option: Option<String>,
}

/// `[[textures]]`: a PNG of the pack every stage reads, as `<id>` and `<id>_sampler`.
#[derive(Clone, Debug, PartialEq)]
pub struct PackTexture {
    /// The WGSL name of the texture.
    pub id: String,
    /// The PNG, a plain path in the pack.
    pub file: String,
    /// Bilinear filtering (else the nearest texel).
    pub linear: bool,
    /// Coordinates outside 0..1 repeat the image (else they clamp to its edges).
    pub repeat: bool,
}

/// `[[particle_lights]]`: `particles` (names, as `firefly` or `minecraft:firefly`) light what's
/// within `reach` blocks in `color`, as strongly as they are opaque.
#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ParticleLight {
    pub particles: Vec<String>,
    pub color: [f32; 3],
    pub reach: f32,
}

/// `[[lights]]`: the colour of the block light from some blocks, as the material stage reads
/// it through `block_light_color`.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct LightColor {
    /// Each channel 0 to 4.
    pub color: [f32; 3],
    /// Block names such as `minecraft:soul_torch` (the namespace defaults to `minecraft`),
    /// each with any number of `*` matching any run of characters.
    pub blocks: Vec<String>,
}

/// A set of block sprites the material stage can tell apart: its bit in
/// `MaterialInput.tags` is its index in the manifest.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SpriteTag {
    /// A WGSL identifier, for the pack's own reading and its errors.
    pub id: String,
    /// Sprite names such as `minecraft:block/glass` (the namespace defaults to
    /// `minecraft`), each with at most one `*` matching any run of characters.
    pub sprites: Vec<String>,
}

impl SpriteTag {
    /// Whether the sprite `name` (`namespace:path`) is one of the tag's.
    pub fn matches(&self, name: &str) -> bool {
        self.sprites.iter().any(|p| sprite_matches(p, name))
    }
}

/// `[[materials]]`: a number the material stage reads as `MaterialInput.material`, for the
/// many kinds of surface a pack treats differently, where `[[tags]]` hold 32 sets.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Material {
    /// 1 to 65535 (0 is a sprite without an entry). Entries may share one.
    pub id: u32,
    /// Sprite names such as `minecraft:block/oak_leaves` (the namespace defaults to
    /// `minecraft`), each with any number of `*` matching any run of characters.
    #[serde(default)]
    pub sprites: Vec<String>,
    /// Blocks (`oak_log`, `minecraft:stone`, `grass_block:snowy=true`): the sprites their models
    /// draw with take the id where no entry's `sprites` names them.
    #[serde(default)]
    pub blocks: Vec<String>,
    /// This id's sprites draw in the translucent pass (sorted, blended, `input.translucent`),
    /// clear texels and all, rather than cut out with the solid terrain.
    #[serde(default)]
    pub translucent: bool,
}

impl Material {
    /// Whether the sprite `name` (`namespace:path`) has this entry's id.
    pub fn matches(&self, name: &str) -> bool {
        self.sprites.iter().any(|p| sprite_matches(p, name))
    }
}

/// Whether the sprite or block `name` (`namespace:path`) fits `pattern`: the namespace
/// defaults to `minecraft`, and each `*` matches any run of characters.
/// The colour of the first of `lights` whose patterns match the block `name`
/// (`Manifest::light_of`, for a copy of the entries).
pub fn light_color(lights: &[LightColor], name: &str) -> Option<[f32; 3]> {
    lights
        .iter()
        .find(|l| l.blocks.iter().any(|pattern| sprite_matches(pattern, name)))
        .map(|l| l.color)
}

fn sprite_matches(pattern: &str, name: &str) -> bool {
    let pattern = match pattern.contains(':') {
        true => std::borrow::Cow::Borrowed(pattern),
        false => std::borrow::Cow::Owned(format!("minecraft:{pattern}")),
    };
    let Some((head, rest)) = pattern.split_once('*') else {
        return pattern == name;
    };
    let Some(mut left) = name.strip_prefix(head) else {
        return false;
    };
    let (middle, tail) = rest.rsplit_once('*').unwrap_or(("", rest));
    for part in middle.split('*').filter(|p| !p.is_empty()) {
        let Some(at) = left.find(part) else {
            return false;
        };
        left = &left[at + part.len()..];
    }
    left.ends_with(tail)
}

/// One stage: the WGSL file that defines its function.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Stage {
    pub file: String,
    /// WGSL files put before `file`, after the shared ones, for this stage only.
    #[serde(default)]
    pub files: Vec<String>,
    /// Shown in the GPU time overlay; the file name when absent.
    #[serde(default)]
    pub name: Option<String>,
    /// The material stage only: whether Horizon applies its fog after the pack's colour
    /// (true when absent); false for a pack that fogs its surfaces itself.
    #[serde(default)]
    pub fog: Option<bool>,
    /// The sky stage only: whether Minecraft's clouds still draw (true when absent); false for
    /// a pack whose sky draws its own.
    #[serde(default)]
    pub clouds: Option<bool>,
    /// The sky stage only: whether Minecraft's sun still draws over the sky (true when absent);
    /// false for a pack whose sky draws its own. The moon stays.
    #[serde(default)]
    pub sun: Option<bool>,
    /// The sky stage only: whether Minecraft's stars still draw over the sky (true when absent);
    /// false for a pack whose sky draws its own.
    #[serde(default)]
    pub stars: Option<bool>,
    /// A post pass only: its target's size against the world's, 1, 0.5 or 0.25 (1 when
    /// absent); below 1 the pass writes an `output`.
    #[serde(default)]
    pub scale: Option<f32>,
    /// A post pass only: the pack target it writes in place of the chain of passes. The
    /// passes after it read that target by name, and the next one's `previous` is still the
    /// chain's last picture.
    #[serde(default)]
    pub output: Option<String>,
}

/// The scales a post pass may draw at.
pub const POST_SCALES: [f32; 3] = [1.0, 0.5, 0.25];
/// The most targets a pack's post passes may write.
pub const MAX_POST_TARGETS: usize = 4;

/// An option the player can change: a WGSL `override` constant of the
/// same name, set when the pipelines are built.
#[derive(Clone, Debug, PartialEq)]
pub struct PackOption {
    /// The `override`'s name in the pack's WGSL.
    pub id: String,
    pub name: String,
    pub description: String,
    pub kind: OptionKind,
}

#[derive(Clone, Debug, PartialEq)]
pub enum OptionKind {
    /// `override <id>: bool`.
    Bool { default: bool },
    /// `override <id>: f32`; the slider moves by `step`.
    Float {
        default: f32,
        min: f32,
        max: f32,
        step: f32,
    },
    /// `override <id>: i32`.
    Int { default: i32, min: i32, max: i32 },
    /// `override <id>: u32`, the index of the chosen value.
    Choice { values: Vec<String>, default: u32 },
}

/// `[[pages]]`: a page of the pack's settings screen.
#[derive(Clone, Debug, PartialEq)]
pub struct OptionPage {
    /// What `page:<id>` items link to.
    pub id: String,
    /// The page's title, and the label of the buttons linking to it.
    pub name: String,
    /// The tooltip of the buttons linking to it.
    pub description: String,
    /// 1 or 2: full-width buttons, or two a row.
    pub columns: u8,
    pub items: Vec<PageItem>,
}

/// What a page shows in one slot, in order: left to right, then down.
#[derive(Clone, Debug, PartialEq)]
pub enum PageItem {
    /// `"<id>"`: the option of that id.
    Option(usize),
    /// `"page:<id>"`: a button opening `Manifest::pages[i]`.
    Page(usize),
    /// `""`: an empty slot.
    Empty,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Budget {
    /// The GPU time the pack aims to add to a frame, in milliseconds; the
    /// overlay shows the pack over budget past it.
    pub gpu_ms: Option<f32>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Raw {
    schema: u32,
    id: String,
    name: String,
    version: String,
    api: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    authors: Vec<String>,
    license: Option<String>,
    #[serde(default)]
    shared: Vec<String>,
    sky: Option<Stage>,
    material: Option<Stage>,
    #[serde(default)]
    vertex: Option<Stage>,
    #[serde(default)]
    weather: Option<Stage>,
    #[serde(default)]
    post: Vec<Stage>,
    tonemap: Option<Stage>,
    entity: Option<Stage>,
    frame: Option<RawFrame>,
    #[serde(default)]
    options: Vec<RawOption>,
    #[serde(default)]
    pages: Vec<RawPage>,
    #[serde(default)]
    tags: Vec<SpriteTag>,
    #[serde(default)]
    materials: Vec<Material>,
    #[serde(default)]
    textures: Vec<RawTexture>,
    #[serde(default)]
    lights: Vec<LightColor>,
    #[serde(default)]
    particle_lights: Vec<ParticleLight>,
    #[serde(default)]
    budget: RawBudget,
    reflection: Option<Reflection>,
    shadow: Option<Shadow>,
    displacement: Option<RawDisplacement>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawOption {
    id: String,
    name: String,
    #[serde(default)]
    description: String,
    #[serde(rename = "type")]
    kind: String,
    default: toml::Value,
    min: Option<toml::Value>,
    max: Option<toml::Value>,
    step: Option<f64>,
    values: Option<Vec<String>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawFrame {
    blend: Option<String>,
    primaries: Option<String>,
}

#[derive(Default, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawBudget {
    gpu_ms: Option<f64>,
}

/// `[[post]] scale` and `output`: scales from `POST_SCALES`, below 1 only with an output,
/// the last pass drawing the picture itself, outputs named as WGSL names no other resource
/// takes, each at one scale, `MAX_POST_TARGETS` at most.
fn check_post_targets(post: &[Stage]) -> Result<(), String> {
    let reserved = [
        "frame",
        "scene_color",
        "scene_depth",
        "previous",
        "linear_sampler",
        "nearest_sampler",
        "shadow_map",
        "shadow_sampler",
        "history",
        "shadow_map_translucent",
        "shadow_color",
        "scene_surface",
    ];
    let mut targets: Vec<(&str, f32)> = Vec::new();
    for (i, p) in post.iter().enumerate() {
        let scale = p.scale.unwrap_or(1.0);
        if !POST_SCALES.contains(&scale) {
            return Err(format!(
                "{}: scale {scale} is not one of {POST_SCALES:?}",
                p.file
            ));
        }
        if i + 1 == post.len() && (p.output.is_some() || scale != 1.0) {
            return Err(format!(
                "{}: the last [[post]] pass draws the picture: no `output` or `scale`",
                p.file
            ));
        }
        let Some(name) = &p.output else {
            if scale != 1.0 {
                return Err(format!("{}: a scaled pass writes an `output`", p.file));
            }
            continue;
        };
        let valid = name.len() <= 32
            && name.starts_with(|c: char| c.is_ascii_lowercase())
            && name
                .chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_')
            && !name.starts_with("horizon_");
        if !valid || reserved.contains(&name.as_str()) {
            return Err(format!(
                "{}: output {name:?} is not a free WGSL name ([a-z][a-z0-9_]*, at most 32)",
                p.file
            ));
        }
        match targets.iter().find(|t| t.0 == name) {
            Some(&(_, s)) if s != scale => {
                return Err(format!(
                    "{}: output {name:?} is written at two scales",
                    p.file
                ));
            }
            Some(_) => {}
            None => targets.push((name, scale)),
        }
    }
    if targets.len() > MAX_POST_TARGETS {
        return Err(format!(
            "{} [[post]] outputs; a pack may write {MAX_POST_TARGETS}",
            targets.len()
        ));
    }
    Ok(())
}

impl Manifest {
    pub fn parse(text: &str) -> Result<Manifest, String> {
        let raw: Raw = toml::from_str(text).map_err(|e| format!("{MANIFEST}: {e}"))?;
        let err = |e: String| format!("{MANIFEST}: {e}");
        if raw.schema != SCHEMA {
            return Err(err(format!(
                "schema {}; this Horizon reads {SCHEMA}",
                raw.schema
            )));
        }
        let Some(api) = Api::parse(&raw.api) else {
            return Err(err(format!(
                "written for shader API {}; this Horizon serves 0.1 and 0.2",
                raw.api
            )));
        };
        if api == Api::V0_1 {
            for (present, key) in [
                (raw.tonemap.is_some(), "[tonemap]"),
                (raw.entity.is_some(), "[entity]"),
                (raw.frame.is_some(), "[frame]"),
            ] {
                if present {
                    return Err(err(format!(
                        "{key} is shader API 0.2: the pack says api = \"0.1\""
                    )));
                }
            }
        }
        let blend = match raw.frame.as_ref().and_then(|f| f.blend.as_deref()) {
            None | Some("gamma") => Blend::Gamma,
            Some("linear") => Blend::Linear,
            Some(b) => return Err(err(format!("frame.blend {b:?}: gamma or linear"))),
        };
        let primaries = match raw.frame.as_ref().and_then(|f| f.primaries.as_deref()) {
            None | Some("bt709") => Primaries::Bt709,
            Some("bt2020") if blend == Blend::Linear => Primaries::Bt2020,
            Some("bt2020") => {
                return Err(err(
                    "frame.primaries \"bt2020\" needs blend = \"linear\": a change of primaries is \
                     only right in linear light, and a gamma frame takes Horizon's own draws \
                     without a decode"
                        .into(),
                ));
            }
            Some(p) => return Err(err(format!("frame.primaries {p:?}: bt709 or bt2020"))),
        };
        let id_ok = (1..=64).contains(&raw.id.len())
            && raw
                .id
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_');
        if !id_ok {
            return Err(err(format!("id {:?} is not [a-z0-9_]{{1,64}}", raw.id)));
        }
        if raw.name.trim().is_empty() || raw.version.trim().is_empty() {
            return Err(err("name and version can't be empty".into()));
        }
        if raw.sky.is_none()
            && raw.material.is_none()
            && raw.weather.is_none()
            && raw.post.is_empty()
            && raw.tonemap.is_none()
            && raw.entity.is_none()
        {
            return Err(err(match api {
                Api::V0_1 => "no stage: give it a [sky], a [material], a [weather] or a [[post]]",
                Api::V0_2 => {
                    "no stage: give it a [sky], a [material], a [weather], a [[post]], an [entity] \
                     or a [tonemap]"
                }
            }
            .into()));
        }
        if raw.vertex.is_some() && raw.material.is_none() {
            return Err(err(
                "[vertex] needs a [material]: they draw terrain together".into(),
            ));
        }
        if raw
            .sky
            .iter()
            .chain(&raw.vertex)
            .chain(&raw.post)
            .chain(&raw.tonemap)
            .chain(&raw.entity)
            .any(|s| s.fog.is_some())
        {
            return Err(err("`fog` is a key of [material] only".into()));
        }
        if raw
            .sky
            .iter()
            .chain(&raw.material)
            .chain(&raw.vertex)
            .chain(&raw.tonemap)
            .chain(&raw.entity)
            .any(|s| s.scale.is_some() || s.output.is_some())
        {
            return Err(err("`scale` and `output` are keys of [[post]] only".into()));
        }
        check_post_targets(&raw.post).map_err(err)?;
        if raw.post.len() > MAX_POST_PASSES {
            return Err(err(format!(
                "{} post passes; a pack may chain {MAX_POST_PASSES}",
                raw.post.len()
            )));
        }
        let stages = raw
            .sky
            .iter()
            .chain(&raw.material)
            .chain(&raw.vertex)
            .chain(&raw.weather)
            .chain(&raw.post)
            .chain(&raw.tonemap)
            .chain(&raw.entity);
        for file in raw
            .shared
            .iter()
            .chain(stages.flat_map(|s| s.files.iter().chain(std::iter::once(&s.file))))
        {
            if !crate::package::plain_path(file) || !file.ends_with(".wgsl") {
                return Err(err(format!("{file:?} is not a plain path to a .wgsl file")));
            }
        }
        let sky_only = |s: &Stage| s.clouds.is_some() || s.sun.is_some() || s.stars.is_some();
        if raw
            .material
            .iter()
            .chain(&raw.post)
            .chain(&raw.tonemap)
            .chain(&raw.entity)
            .any(sky_only)
        {
            return Err(err(
                "`clouds`, `sun` and `stars` are keys of [sky] only".into()
            ));
        }
        if raw.options.len() > MAX_OPTIONS {
            return Err(err(format!(
                "{} options; a pack may declare {MAX_OPTIONS}",
                raw.options.len()
            )));
        }
        let mut options = Vec::with_capacity(raw.options.len());
        for (i, o) in raw.options.into_iter().enumerate() {
            let id = o.id.clone();
            let option = o.check().map_err(|e| err(format!("option {id:?}: {e}")))?;
            if options[..i].iter().any(|p: &PackOption| p.id == option.id) {
                return Err(err(format!("option {id:?} is declared twice")));
            }
            options.push(option);
        }
        if !raw.tags.is_empty() && raw.material.is_none() {
            return Err(err(
                "tags are read by the material stage: give it a [material]".into(),
            ));
        }
        if raw.tags.len() > MAX_TAGS {
            return Err(err(format!(
                "{} tags; a pack may declare {MAX_TAGS}",
                raw.tags.len()
            )));
        }
        for (i, tag) in raw.tags.iter().enumerate() {
            let id = &tag.id;
            if !pack_identifier(id) {
                return Err(err(format!("tag {id:?}: the id must be a WGSL identifier")));
            }
            if raw.tags[..i].iter().any(|t| &t.id == id) {
                return Err(err(format!("tag {id:?} is declared twice")));
            }
            let sprite_ok = |p: &String| !p.is_empty() && p.matches('*').count() <= 1;
            if tag.sprites.is_empty() || !tag.sprites.iter().all(sprite_ok) {
                return Err(err(format!(
                    "tag {id:?}: needs sprites, each a name with at most one *"
                )));
            }
        }
        let solid_ids = raw.shadow.iter().any(|s| !s.solid_materials.is_empty());
        if !raw.materials.is_empty() && raw.material.is_none() && !solid_ids {
            return Err(err(
                "materials are read by the material stage and shadow.solid_materials: \
                 give it a [material] or use them there"
                    .into(),
            ));
        }
        if raw.materials.len() > MAX_MATERIALS {
            return Err(err(format!(
                "{} materials; a pack may declare {MAX_MATERIALS}",
                raw.materials.len()
            )));
        }
        for m in &raw.materials {
            if !(1..=65535).contains(&m.id) {
                return Err(err(format!("material id {} is not in 1..=65535", m.id)));
            }
            let listed = m.sprites.iter().chain(&m.blocks);
            if m.sprites.is_empty() && m.blocks.is_empty() || listed.clone().any(String::is_empty) {
                return Err(err(format!("material {}: needs sprites or blocks", m.id)));
            }
            if let Some(block) = m.blocks.iter().find(|b| b.contains(char::is_whitespace)) {
                return Err(err(format!(
                    "material {}: the block {block:?} has a space in it",
                    m.id
                )));
            }
        }
        for id in raw.shadow.iter().flat_map(|s| &s.solid_materials) {
            if !raw.materials.iter().any(|m| m.id == *id) {
                return Err(err(format!(
                    "shadow.solid_materials: no [[materials]] entry has id {id}"
                )));
            }
        }
        let pages = check_pages(raw.pages, &options).map_err(err)?;
        if raw.textures.len() > MAX_TEXTURES {
            return Err(err(format!(
                "{} [[textures]]; a pack may declare {MAX_TEXTURES}",
                raw.textures.len()
            )));
        }
        let mut textures: Vec<PackTexture> = Vec::new();
        for t in raw.textures {
            if !pack_identifier(&t.id) || textures.iter().any(|o| o.id == t.id) {
                return Err(err(format!(
                    "texture id {:?} is not a WGSL identifier, or is declared twice",
                    t.id
                )));
            }
            if !crate::package::plain_path(&t.file) || !t.file.ends_with(".png") {
                return Err(err(format!(
                    "{:?} is not a plain path to a .png file",
                    t.file
                )));
            }
            let linear = match t.filter.as_deref() {
                None | Some("linear") => true,
                Some("nearest") => false,
                Some(f) => return Err(err(format!("texture filter {f:?}: linear or nearest"))),
            };
            let repeat = match t.wrap.as_deref() {
                None | Some("repeat") => true,
                Some("clamp") => false,
                Some(w) => return Err(err(format!("texture wrap {w:?}: repeat or clamp"))),
            };
            textures.push(PackTexture {
                id: t.id,
                file: t.file,
                linear,
                repeat,
            });
        }
        // 0.2's entity stage reads the coloured lights and the shadow map as the material's does.
        let unlit = raw.material.is_none() && raw.entity.is_none();
        let lit = match api {
            Api::V0_1 => "a [material]",
            Api::V0_2 => "a [material] or an [entity]",
        };
        if !raw.lights.is_empty() && unlit {
            return Err(err(format!("no stage reads the lights: give it {lit}")));
        }
        if !raw.particle_lights.is_empty() && unlit {
            return Err(err(format!(
                "no stage reads the particle lights: give it {lit}"
            )));
        }
        if raw.particle_lights.len() > MAX_PARTICLE_LIGHTS {
            return Err(err(format!(
                "{} [[particle_lights]]; a pack may declare {MAX_PARTICLE_LIGHTS}",
                raw.particle_lights.len()
            )));
        }
        for l in &raw.particle_lights {
            if l.particles.is_empty() {
                return Err(err("a [[particle_lights]] entry needs particles".into()));
            }
            if l.color.iter().any(|c| !(0.0..=1.0).contains(c)) {
                return Err(err(format!(
                    "particle light color {:?} is not in 0..=1 per channel",
                    l.color
                )));
            }
            if !(0.25..=16.0).contains(&l.reach) {
                return Err(err(format!(
                    "particle light reach {} is not in 0.25..=16",
                    l.reach
                )));
            }
        }
        if raw.lights.len() > MAX_LIGHTS {
            return Err(err(format!(
                "{} [[lights]]; a pack may declare {MAX_LIGHTS}",
                raw.lights.len()
            )));
        }
        if let Some(l) = raw
            .lights
            .iter()
            .find(|l| l.color.iter().any(|c| !(0.0..=4.0).contains(c)))
        {
            return Err(err(format!(
                "light color {:?} is not in 0..=4 per channel",
                l.color
            )));
        }
        if raw
            .lights
            .iter()
            .any(|l| l.blocks.is_empty() || l.blocks.iter().any(String::is_empty))
        {
            return Err(err("a [[lights]] entry needs blocks".into()));
        }
        let gpu_ms = match raw.budget.gpu_ms {
            Some(ms) if !(ms > 0.0 && ms <= f64::from(MAX_GPU_MS)) => {
                return Err(err(format!(
                    "budget.gpu_ms {ms} is not in (0, {MAX_GPU_MS}]"
                )));
            }
            ms => ms.map(|ms| ms as f32),
        };
        if let Some(r) = &raw.reflection {
            if raw.material.is_none() {
                return Err(err("[reflection] needs [material]".into()));
            }
            if let Some(id) = &r.option
                && !options.iter().any(|o| o.id == *id)
            {
                return Err(err(format!("reflection.option: `{id}` is no option")));
            }
        }
        if let Some(s) = &raw.shadow {
            if unlit && raw.post.is_empty() {
                return Err(err(match api {
                    Api::V0_1 => "[shadow] needs [material] or [[post]]",
                    Api::V0_2 => "[shadow] needs [material], [entity] or [[post]]",
                }
                .into()));
            }
            if !SHADOW_RESOLUTIONS.contains(&s.resolution) {
                return Err(err(format!(
                    "shadow.resolution {} is not in {SHADOW_RESOLUTIONS:?}",
                    s.resolution
                )));
            }
            if !SHADOW_DISTANCES.contains(&s.distance) {
                return Err(err(format!(
                    "shadow.distance {} is not in {SHADOW_DISTANCES:?}",
                    s.distance
                )));
            }
            if let Some(id) = &s.option
                && !options.iter().any(|o| o.id == *id)
            {
                return Err(err(format!("shadow.option: `{id}` is no option")));
            }
            let resolution = |v: f64| v.fract() == 0.0 && SHADOW_RESOLUTIONS.contains(&(v as u32));
            if let Some(id) = &s.resolution_option
                && !numbers_in(&options, id, resolution)
            {
                return Err(err(format!(
                    "shadow.resolution_option: `{id}` is no int or choice of resolutions in \
                     {SHADOW_RESOLUTIONS:?}"
                )));
            }
            let distance = |v: f64| SHADOW_DISTANCES.contains(&(v as f32));
            if let Some(id) = &s.distance_option
                && !numbers_in(&options, id, distance)
            {
                return Err(err(format!(
                    "shadow.distance_option: `{id}` is no int or choice of distances in \
                     {SHADOW_DISTANCES:?}"
                )));
            }
        }
        let displacement = match raw.displacement {
            Some(_) if raw.material.is_none() => {
                return Err(err("[displacement] needs [material]".into()));
            }
            Some(d) if !DISPLACEMENT_DISTANCES.contains(&d.distance) => {
                return Err(err(format!(
                    "displacement.distance {} is not in {DISPLACEMENT_DISTANCES:?}",
                    d.distance
                )));
            }
            Some(d) if !DISPLACEMENT_CELLS.contains(&d.cells) => {
                return Err(err(format!(
                    "displacement.cells {} is not in {DISPLACEMENT_CELLS:?}",
                    d.cells
                )));
            }
            Some(d) => {
                if let Some(id) = &d.option
                    && !options
                        .iter()
                        .any(|o| o.id == *id && matches!(o.kind, OptionKind::Bool { .. }))
                {
                    return Err(err(format!(
                        "displacement.option: `{id}` is no bool option"
                    )));
                }
                if let Some(id) = &d.steps_option
                    && !options
                        .iter()
                        .any(|o| o.id == *id && matches!(o.kind, OptionKind::Bool { .. }))
                {
                    return Err(err(format!(
                        "displacement.steps_option: `{id}` is no bool option"
                    )));
                }
                if let Some(id) = &d.cells_option
                    && !options.iter().any(|o| {
                        o.id == *id
                            && matches!(&o.kind, OptionKind::Choice { values, .. } if values
                                .iter()
                                .all(|v| v.parse().is_ok_and(|c| DISPLACEMENT_CELLS.contains(&c))))
                    })
                {
                    return Err(err(format!(
                        "displacement.cells_option: `{id}` is no choice of cell counts in \
                         {DISPLACEMENT_CELLS:?}"
                    )));
                }
                Some(Displacement {
                    distance: d.distance,
                    cells: d.cells,
                    option: d.option,
                    cells_option: d.cells_option,
                    steps_option: d.steps_option,
                })
            }
            None => None,
        };
        Ok(Manifest {
            id: raw.id,
            name: raw.name,
            version: raw.version,
            api,
            description: raw.description,
            authors: raw.authors,
            license: raw.license,
            shared: raw.shared,
            sky: raw.sky,
            material: raw.material,
            vertex: raw.vertex,
            weather: raw.weather,
            post: raw.post,
            tonemap: raw.tonemap,
            entity: raw.entity,
            blend,
            primaries,
            options,
            pages,
            tags: raw.tags,
            materials: raw.materials,
            textures,
            lights: raw.lights,
            particle_lights: raw.particle_lights,
            budget: Budget { gpu_ms },
            reflection: raw.reflection,
            shadow: raw.shadow,
            displacement,
        })
    }

    /// The tags of each block sprite `(name, layer)` that has any, as `(layer, bits)` in
    /// layer order: what the material stage's `MaterialInput.tags` reads.
    pub fn sprite_tags<'a>(
        &self,
        sprites: impl IntoIterator<Item = (&'a str, u32)>,
    ) -> Vec<(u32, u32)> {
        // Identical stills share one layer under several names: their tags are or-ed
        // together, so each layer is one case of the shader's `switch`.
        let mut layers = std::collections::BTreeMap::<u32, u32>::new();
        for (name, layer) in sprites {
            let bits = self
                .tags
                .iter()
                .enumerate()
                .filter(|(_, t)| t.matches(name))
                .fold(0, |bits, (i, _)| bits | 1 << i);
            if bits != 0 {
                *layers.entry(layer).or_default() |= bits;
            }
        }
        layers.into_iter().collect()
    }

    /// The material id of each block sprite `(name, layer)` that has one, as `(layer, id)` in
    /// layer order: what the material stage's `MaterialInput.material` reads.
    pub fn sprite_materials<'a>(
        &self,
        sprites: impl IntoIterator<Item = (&'a str, u32)>,
    ) -> Vec<(u32, u32)> {
        // Identical stills share one layer under several names: the earliest entry any of
        // them matches decides, whatever order the names come in.
        let mut layers = std::collections::BTreeMap::<u32, usize>::new();
        for (name, layer) in sprites {
            if let Some(entry) = self.materials.iter().position(|m| m.matches(name)) {
                let best = layers.entry(layer).or_insert(entry);
                *best = entry.min(*best);
            }
        }
        layers
            .into_iter()
            .map(|(layer, entry)| (layer, self.materials[entry].id))
            .collect()
    }

    /// The `blocks` lists in `block.properties`' form, for matching them against block states.
    /// Empty without any.
    pub fn material_blocks(&self) -> String {
        self.materials
            .iter()
            .filter(|m| !m.blocks.is_empty())
            .map(|m| format!("block.{}={}\n", m.id, m.blocks.join(" ")))
            .collect()
    }

    /// Which of `layers` sprite layers draw in the translucent pass, by `materials` as
    /// `sprite_materials` gives them: empty when none does.
    pub fn translucent_layers(&self, materials: &[(u32, u32)], layers: usize) -> Vec<bool> {
        let mut out = vec![false; layers];
        for (layer, id) in materials {
            if self.materials.iter().any(|m| m.translucent && m.id == *id)
                && let Some(l) = out.get_mut(*layer as usize)
            {
                *l = true;
            }
        }
        if out.contains(&true) { out } else { Vec::new() }
    }

    /// The `[[lights]]` colour of the block `name` (`namespace:path`): the first entry with a
    /// matching pattern.
    pub fn light_of(&self, name: &str) -> Option<[f32; 3]> {
        light_color(&self.lights, name)
    }

    /// The pack targets its post passes write (`[[post]] output`), in the order first
    /// written, with their scale.
    pub fn post_targets(&self) -> Vec<(&str, f32)> {
        let mut out: Vec<(&str, f32)> = Vec::new();
        for p in &self.post {
            if let Some(name) = &p.output
                && !out.iter().any(|t| t.0 == name)
            {
                out.push((name, p.scale.unwrap_or(1.0)));
            }
        }
        out
    }

    /// Every WGSL file the manifest names, shared files first, each once.
    pub fn files(&self) -> Vec<&str> {
        let mut files: Vec<&str> = Vec::new();
        let stages = self
            .sky
            .iter()
            .chain(&self.material)
            .chain(&self.vertex)
            .chain(&self.weather)
            .chain(&self.post)
            .chain(&self.tonemap)
            .chain(&self.entity);
        for file in self
            .shared
            .iter()
            .chain(stages.flat_map(|s| s.files.iter().chain(std::iter::once(&s.file))))
        {
            if !files.contains(&file.as_str()) {
                files.push(file);
            }
        }
        files
    }
}

/// Whether `id` is an `int` option or a `choice` whose every value stands for a number
/// (`OptionKind::number`) that `valid` takes.
fn numbers_in(options: &[PackOption], id: &str, valid: impl Fn(f64) -> bool) -> bool {
    options.iter().any(|o| {
        o.id == id
            && match &o.kind {
                OptionKind::Int { min, max, .. } => {
                    valid(f64::from(*min)) && valid(f64::from(*max))
                }
                OptionKind::Choice { values, .. } => {
                    (0..values.len()).all(|i| o.kind.number(i as f64).is_some_and(&valid))
                }
                _ => false,
            }
    })
}

/// A WGSL identifier the renderer leaves to packs: ASCII, not starting
/// with a digit, `_` or the renderer's own `horizon_` prefix.
pub fn pack_identifier(name: &str) -> bool {
    let mut bytes = name.bytes();
    bytes.next().is_some_and(|b| b.is_ascii_alphabetic())
        && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'_')
        && name.len() <= 64
        && !name.starts_with("horizon_")
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawPage {
    id: String,
    name: String,
    #[serde(default)]
    description: String,
    #[serde(default = "default_columns")]
    columns: u8,
    items: Vec<String>,
}

fn default_columns() -> u8 {
    2
}

/// `[[pages]]` checked against the options: known ids, each page's own id once, links to
/// other pages only, and every page and option reached from the first page.
fn check_pages(raw: Vec<RawPage>, options: &[PackOption]) -> Result<Vec<OptionPage>, String> {
    let pages = read_pages(&raw, options)?;
    if pages.is_empty() {
        return Ok(pages);
    }
    let (mut seen, mut next, mut shown) = (
        vec![false; pages.len()],
        vec![0],
        vec![false; options.len()],
    );
    seen[0] = true;
    while let Some(at) = next.pop() {
        for item in &pages[at].items {
            match *item {
                PageItem::Option(i) => shown[i] = true,
                PageItem::Page(i) if !seen[i] => {
                    seen[i] = true;
                    next.push(i);
                }
                _ => {}
            }
        }
    }
    if let Some(i) = seen.iter().position(|s| !s) {
        return Err(format!(
            "page {:?} can't be reached from the first page, {:?}",
            pages[i].id, pages[0].id
        ));
    }
    if let Some(i) = shown.iter().position(|s| !s) {
        return Err(format!(
            "option {:?} is on no page the settings reach",
            options[i].id
        ));
    }
    Ok(pages)
}

fn read_pages(raw: &[RawPage], options: &[PackOption]) -> Result<Vec<OptionPage>, String> {
    if raw.len() > MAX_PAGES {
        return Err(format!(
            "{} pages; a pack may declare {MAX_PAGES}",
            raw.len()
        ));
    }
    for (i, page) in raw.iter().enumerate() {
        if !pack_identifier(&page.id) {
            return Err(format!(
                "page {:?}: the id must be a letter, then letters, digits or _, up to 64",
                page.id
            ));
        }
        if raw[..i].iter().any(|p| p.id == page.id) {
            return Err(format!("page {:?} is declared twice", page.id));
        }
    }
    raw.iter()
        .enumerate()
        .map(|(at, page)| {
            let fail = |e: String| format!("page {:?}: {e}", page.id);
            if page.name.trim().is_empty() {
                return Err(fail("needs a name".into()));
            }
            if !(1..=2).contains(&page.columns) {
                return Err(fail(format!("columns = {}; 1 or 2", page.columns)));
            }
            if page.items.len() > MAX_PAGE_ITEMS {
                return Err(fail(format!(
                    "{} items; a page may hold {MAX_PAGE_ITEMS}",
                    page.items.len()
                )));
            }
            let mut items = Vec::with_capacity(page.items.len());
            for item in &page.items {
                let item = if item.is_empty() {
                    PageItem::Empty
                } else if let Some(link) = item.strip_prefix("page:") {
                    match raw.iter().position(|p| p.id == link) {
                        Some(i) if i == at => return Err(fail("links to itself".into())),
                        Some(i) => PageItem::Page(i),
                        None => return Err(fail(format!("no page {link:?} to link to"))),
                    }
                } else {
                    match options.iter().position(|o| o.id == *item) {
                        Some(i) => PageItem::Option(i),
                        None => return Err(fail(format!("no option {item:?}"))),
                    }
                };
                if item != PageItem::Empty && items.contains(&item) {
                    return Err(fail(format!(
                        "{:?} is on the page twice",
                        page.items[items.len()]
                    )));
                }
                items.push(item);
            }
            Ok(OptionPage {
                id: page.id.clone(),
                name: page.name.clone(),
                description: page.description.clone(),
                columns: page.columns,
                items,
            })
        })
        .collect()
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawTexture {
    id: String,
    file: String,
    #[serde(default)]
    filter: Option<String>,
    #[serde(default)]
    wrap: Option<String>,
}

impl RawOption {
    fn check(self) -> Result<PackOption, String> {
        if !pack_identifier(&self.id) {
            return Err(
                "the id must be a WGSL identifier: a letter, then letters, digits or _, up to 64, not starting with horizon_".into(),
            );
        }
        let int = |v: &toml::Value| {
            v.as_integer()
                .and_then(|i| i32::try_from(i).ok())
                .ok_or_else(|| format!("{v} is not a 32-bit integer"))
        };
        let float = |v: &toml::Value| {
            v.as_float()
                .or_else(|| v.as_integer().map(|i| i as f64))
                .map(|f| f as f32)
                .filter(|f| f.is_finite())
                .ok_or_else(|| format!("{v} is not a finite 32-bit number"))
        };
        let need = |v: Option<toml::Value>, key: &str| v.ok_or_else(|| format!("needs {key}"));
        let unused = |present: bool, key: &str| {
            if present {
                Err(format!("{key} doesn't apply to type = {:?}", self.kind))
            } else {
                Ok(())
            }
        };
        let kind = match self.kind.as_str() {
            "bool" => {
                unused(self.min.is_some() || self.max.is_some(), "min/max")?;
                unused(self.step.is_some(), "step")?;
                unused(self.values.is_some(), "values")?;
                let default = self
                    .default
                    .as_bool()
                    .ok_or("default must be true or false")?;
                OptionKind::Bool { default }
            }
            "float" => {
                unused(self.values.is_some(), "values")?;
                let (min, max) = (
                    float(&need(self.min, "min")?)?,
                    float(&need(self.max, "max")?)?,
                );
                let default = float(&self.default)?;
                // The endpoints may both fit f32 even when their difference does not.
                let range = f64::from(max) - f64::from(min);
                let step = self.step.map_or((range / 100.0) as f32, |s| s as f32);
                if !(min < max && (min..=max).contains(&default)) {
                    return Err(format!("needs min < max and default in [{min}, {max}]"));
                }
                if !(step.is_finite() && step > 0.0 && f64::from(step) <= range) {
                    return Err(format!("step {step} is not in (0, max - min]"));
                }
                OptionKind::Float {
                    default,
                    min,
                    max,
                    step,
                }
            }
            "int" => {
                unused(self.step.is_some(), "step")?;
                unused(self.values.is_some(), "values")?;
                let (min, max) = (int(&need(self.min, "min")?)?, int(&need(self.max, "max")?)?);
                let default = int(&self.default)?;
                if !(min < max && (min..=max).contains(&default)) {
                    return Err(format!("needs min < max and default in [{min}, {max}]"));
                }
                OptionKind::Int { default, min, max }
            }
            "choice" => {
                unused(self.min.is_some() || self.max.is_some(), "min/max")?;
                unused(self.step.is_some(), "step")?;
                let values = self.values.ok_or("needs values")?;
                if !(2..=32).contains(&values.len()) {
                    return Err("needs 2 to 32 values".into());
                }
                if values
                    .iter()
                    .enumerate()
                    .any(|(i, v)| v.trim().is_empty() || values[..i].contains(v))
                {
                    return Err("values must be distinct and not empty".into());
                }
                let default = self
                    .default
                    .as_str()
                    .and_then(|d| values.iter().position(|v| v == d))
                    .ok_or("default must be one of the values")?;
                OptionKind::Choice {
                    values,
                    default: default as u32,
                }
            }
            other => {
                return Err(format!("type {other:?} is not bool, float, int or choice"));
            }
        };
        Ok(PackOption {
            id: self.id,
            name: self.name,
            description: self.description,
            kind,
        })
    }
}

impl OptionKind {
    /// The WGSL type of the option's `override`.
    pub fn wgsl_type(&self) -> &'static str {
        match self {
            OptionKind::Bool { .. } => "bool",
            OptionKind::Float { .. } => "f32",
            OptionKind::Int { .. } => "i32",
            OptionKind::Choice { .. } => "u32",
        }
    }

    /// The number the pipeline constant `value` stands for: an `int`'s own, the value a
    /// `choice` picks read as a number; none for other kinds, or a choice that is no number.
    pub fn number(&self, value: f64) -> Option<f64> {
        match self {
            OptionKind::Int { .. } => Some(value),
            OptionKind::Choice { values, .. } => values.get(value as usize)?.parse().ok(),
            _ => None,
        }
    }

    /// The default as the pipeline constant wgpu takes.
    pub fn default_constant(&self) -> f64 {
        match *self {
            OptionKind::Bool { default } => f64::from(u8::from(default)),
            OptionKind::Float { default, .. } => f64::from(default),
            OptionKind::Int { default, .. } => f64::from(default),
            OptionKind::Choice { default, .. } => f64::from(default),
        }
    }
}


