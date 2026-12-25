platform = "windows"
arch = "x86_64"
target = "template_release"
use_mingw = False
use_static_cpp = True
debug_symbols = False
optimize = "size_extra"
lto = "full"
scu_build = True
scu_limit = 6
vulkan = False
d3d12 = False
opengl3 = True
disable_physics_2d = True
disable_navigation_2d = True
disable_navigation_3d = True
disable_xr = True
graphite = False
for name in """astcenc basis_universal betsy camera csg cvtt dds etcpak fbx
godot_physics_2d godot_physics_3d gridmap hdr interactive_music jsonrpc ktx
lightmapper_rd mobile_vr msdfgen navigation_2d navigation_3d noise objectdb_profiler
openxr raycast theora tinyexr visual_shader webrtc websocket webxr xatlas_unwrap""".split():
    locals()["module_" + name + "_enabled"] = False
del name
