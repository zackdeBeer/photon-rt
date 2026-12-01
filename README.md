<br><br>

<h1 align = "center">Photon RT</h1>

<p align = "center">A fork of <a href="https://github.com/sixthsurge/photon">Photon Shaders</a> by SixthSurge that pushes the lighting towards a ray-traced look while staying fast enough for high refresh rates</p>

![Screenshot](docs/images/rainbow.png)

## What Photon RT changes

### Lighting

* **Screen-space global illumination (SSGI).** GTAO is replaced by a visibility-bitmask pass that computes ambient occlusion *and* coloured one-bounce indirect light in the same loop. Light bounces off nearby surfaces and picks up their colour: sunlit grass tints the walls green, a lava pool lights the cave around it, a red wall tints the floor next to it. Because the bounce radiance is read from the previous frame (which already contains last frame's bounce light), extra bounces build up over time at no extra cost.
* **Directional coloured lights.** The coloured-light floodfill has no direction of its own. Photon RT takes the gradient of the light field to find where light comes from, so faces turned towards a torch are brighter than faces turned away.
* **Coloured light reflections.** That same direction drives a GGX highlight: torches, lanterns and lava leave coloured glints on shiny and rain-wet surfaces.
* **Glossy reflections without a PBR pack.** Photon only traced rough reflections with a LabPBR resource pack. Photon RT traces them for the built-in materials too (copper, metals, polished blocks and so on).
* Coloured lights, coloured light shafts, water caustics and block entity shadows are on by default.

### Performance work

* **AO + GI in one pass.** The bitmask records which parts of the hemisphere are already occluded, so the same depth samples give both AO and bounce light. GI costs roughly what a second AO pass would.
* **Cosine-weighted sectors.** The bitmask sectors are spaced uniformly in sin(θ) instead of θ, so every bit carries equal cosine-weighted solid angle. The visible fraction of the mask *is* the cosine-weighted visibility, so there's no per-sample cosine term and less noise.
* **Reproject only what contributes.** A GI sample is only reprojected into last frame when it uncovers new sectors of the bitmask, i.e. when it actually adds light; occluded or redundant samples skip it.
* **Mip-cone radiance fetches.** Sparse, distant GI samples read a lower mip of the scene, so they act like small cones and need fewer samples.
* **Shadow-range-aware volumetric light.** Light shafts only exist inside the shadow map, so the fog raymarch now spends almost all of its steps there and covers the unshadowed fog beyond with a few long steps. It also skips shadow-map fetches outside the map. With long view distances (Voxy, Distant Horizons) this makes god rays much sharper at the same cost.
* **Lazy sky evaluation.** The atmosphere lookup is only done for sky pixels and border fog instead of for every pixel on screen.
* **Gathered history depths.** The AO/GI upsampler reads its four depth samples with one `textureGather`.
* **Removed passes and options that don't improve the image:** FXAA (redundant after TAA), motion blur, depth of field, debug views, distance view, tonemap comparison, white world, pixelated shadows.

All new options live in the **Photon RT** screen at the top of the shader settings.

### Development

`tools/check.sh` compiles and links every program with your local OpenGL driver (via the LWJGL that ships with Minecraft), using Iris-style include resolution and option overrides:

```sh
tools/check.sh all                       # all dimensions, default settings
tools/check.sh world0 VOXY=define SSGI=false
```

## Installation

* Requires [Iris](https://irisshaders.dev/download) (coloured lights and several other features don't work on OptiFine)
* Clone or download this repository into `.minecraft/shaderpacks/` (the folder can be loaded directly, no zip needed) and select it in the shader menu

## License

Photon RT is a derivative of Photon Shaders and is distributed under the [Photon Shaders License Agreement](LICENSE). Notably, it may **not** be redistributed on platforms that pay creators (Modrinth, CurseForge, ...) without SixthSurge's written permission.

## Acknowledgments

* Menu translations: 
  * [NakiriRuri](https://github.com/NakiriRuri) and [OrzMiku](https://github.com/Orzmiku) - Chinese Simplified (China; Mandarin)
  * [ChunghwaMC](https://github.com/ChunghwaMC) - Chinese Traditional (Taiwan; Mandarin)
  * [Jmayk](https://github.com/Jmayk-dev) - Italian
  * [Timtaran](https://github.com/Timtaran) - Russian
  * [shihyeon](https://github.com/shihyeon) - Korean
  * [DVRKHz](https://github.com/DVRKHz) - Spanish
  * [Patatagod69](https://github.com/PatataNL) - Dutch
  * sincerity - Estonian
  * [Theuska](https://github.com/Theuska) - Brazilian Portuguese
  * [FourthEcho](https://github.com/FourthEcho) - German
* [Emin](https://github.com/EminGT) - Shadow bias method from [Complementary Reimagined](https://www.complementary.dev/shaders/) (fully fixes peter panning and light leaking underground!)
* [DrDesten](https://github.com/DrDesten) - Depth tolerance calculation for SSR (helps to prevent false reflections)
* [Essentuan](https://github.com/Essentuan) - Photonics mod support
* [Jessie](https://github.com/Jessie-LC) - f0 and f82 values for labPBR hardcoded metals
* [Sledgehammer Games](https://www.sledgehammergames.com/) - Bloom downsampling method used in Call of Duty Advanced Warfare (described [here](http://www.iryoku.com/next-generation-post-processing-in-call-of-duty-advanced-warfare))
* http://momentsingrapics.de/ - Blue noise texture
* [NASA Scientific Visualization Studio](https://svs.gsfc.nasa.gov/4851) - Galaxy image

## Original Photon features
* Fully revamped sky, lighting and water 
* Detailed clouds with many layers and cloud types
* Immersive weather system providing different skies each day
* Voxel-based colored lighting (enabled with Ultra profile, requires Iris)
* Screen-space reflections
* Volumetric fog
* Soft shadows with variable-size penumbras
* Detailed ambient occlusion (GTAO)
* Camera effects: bloom, depth of field, motion blur
* Much improved image quality with TAA, FXAA and CAS
* Advanced temporal upscaling (disabled by default) for low end devices
* Extensive settings menu allowing you to customize every aspect of the shader
* Full labPBR resource pack support

## Compatibility
### GPU vendors
* Nvidia 
* AMD 
* Intel 
* **_NOT_** Apple Metal
  * You may be able to get the shader pack to work by disabling some settings: try _SH Skylight_ and _Colored Shadows_.
### Shader loaders
* Iris - version 1.5 and above
* OptiFine - on Minecraft 1.16.5 and above
### Special mod support
* [Distant Horizons](https://www.curseforge.com/minecraft/mc-mods/distant-horizons)
* [Voxy](https://modrinth.com/mod/voxy)
* [Photonics](https://modrinth.com/mod/photonics)

## Showcase videos

<div align = "center">
	<a href="http://www.youtube.com/watch?feature=player_embedded&v=vxE_CVeU8Rs" target="_blank"><img src="http://img.youtube.com/vi/vxE_CVeU8Rs/0.jpg" border="0"/></a>
	<p> by iambeen
	<br><br>
</div>

<div align = "center">
	<a href="http://www.youtube.com/watch?feature=player_embedded&v=gMLFZMBK-ZQ" target="_blank"><img src="http://img.youtube.com/vi/gMLFZMBK-ZQ/0.jpg" border="0"/></a>
	<p> by CosmicNexus
	<br><br>
</div>

<div align = "center">
	<a href="http://www.youtube.com/watch?feature=player_embedded&v=_aSmM7jg9Nw" target="_blank"><img src="http://img.youtube.com/vi/_aSmM7jg9Nw/0.jpg" border="0"/></a>
	<p> by VIPUL
	<br><br>
</div>

## Community

- For questions, suggestions and news regarding this shader pack, head to my [discord server](https://discord.gg/ngEW66HScd)
- You can also [give me money](https://ko-fi.com/sixthsurge) if you want to 
