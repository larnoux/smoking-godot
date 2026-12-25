extends Node3D
## Fixed-camera menu artwork. The host owns actions, navigation and fallback UI.
signal unavailable

const Art = preload("res://scripts/presentation/hd_menu/art.gd")
const PROJECTION = preload("res://scripts/presentation/hd_menu/projection.gdshader")
const START_PHASE := 22.0 / 90.0
const LANDING_SECONDS := 1.125

const REGIONS := [[0,131,144,199,96],[1,350,277,215,147],[1,412,186,106,92],[2,479,78,158,102],[3,64,405,241,75],[3,144,353,87,53],[4,0,245,163,104]]
var info: Dictionary
var materials: Array[ShaderMaterial] = []
var hit: PackedByteArray
var phase := START_PHASE
var mouse := Vector2.ZERO
var goal := Vector2.ZERO
var active := -1
var lean := true
var lights := true
var power := PackedFloat32Array([0,0,0,0,0])
var age := PackedFloat32Array([1,1,1,1,1])
var lit := -1
var camera := Camera3D.new()
var settings := {}
var economy := true
var moving := false
var surfaces: Array[MeshInstance3D] = []
var normal_mesh: Array[ArrayMesh] = []
var fast_mesh: Array[ArrayMesh] = []
var redraw := true
var matched := true

var art: Art = Art.new()
var loaded := false
var suspended := false
var old_sleep := 0
var old_idle := false
var old_limit := 0

# Only a full-screen menu host should own the global idle policy.
@export var manage_idle := true

var lettering := Sprite2D.new()
var title_override: Image

func setup_title() -> void:
    var layer := CanvasLayer.new()
    layer.layer = 0
    add_child(layer)
    var pixels := title_override if title_override != null else art.read_image("lettering.png")
    if title_override != null:
        # The raised title is 3648 wide and starts 40 of its pixels above the original crop.
        lettering.offset.y = -40.0 * pixels.get_width() / 3648.0
        title_override = null
    pixels.generate_mipmaps()
    lettering.texture = ImageTexture.create_from_image(pixels)
    lettering.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
    lettering.centered = false
    layer.add_child(lettering)
    get_viewport().size_changed.connect(place_title)
    place_title()

func place_title() -> void:
    # Restoring the host's aspect can signal a resize after the table exits.
    var viewport := get_viewport()
    if viewport == null: return
    var view := viewport.get_visible_rect().size
    var factor := minf(view.x/3840.0,view.y/2160.0)
    lettering.scale = Vector2.ONE * factor * (1824.0 / lettering.texture.get_width())
    lettering.position = Vector2(view.x*0.5-912.0*factor,-20.0*factor)

func replay() -> void:
    wake()
    phase = START_PHASE
    mouse=Vector2.ZERO
    power.fill(0)
    lit = -1

func wake() -> void:
    if suspended or not is_inside_tree(): return
    redraw = true
    if manage_idle: OS.low_processor_usage_mode = false

func use_motion(value: bool) -> void:
    if value == moving: return
    moving = value
    for k in 2:
        surfaces[k].mesh = fast_mesh[k] if value else normal_mesh[k]
        materials[k].set_shader_parameter("fast",value)


func _ready() -> void:
    if not art.open_art():
        set_process(false)
        set_process_input(false)
        unavailable.emit()
        return
    take_idle_policy()
    loaded = true
    wake()
    build_surfaces()
    setup_title()
    art.close_art()
    pose()
    get_window().size_changed.connect(wake)
    get_window().focus_entered.connect(wake)
    get_window().mouse_exited.connect(pointer_exit)

# Only the main thread reads the ZIP. A browser starts no new thread while this one waits, so the workers are the engine's.
func build_surfaces() -> void:
    var depths: Array[Array] = [[], [], []]
    var tasks := PackedInt64Array()
    for k in 3:
        var packed := art.read_art("depth%d.zst" % k)
        var decode := func() -> void: depths[k].append(art.decode_depth(packed))
        tasks.append(WorkerThreadPool.add_task(decode, true, "menu depth"))
    add_child(camera)
    camera.current = true
    camera.near = 0.05
    camera.far = 20.0
    info = JSON.parse_string(art.read_art("scene.json").get_string_from_utf8())
    hit = art.read_art("hit.bin")
    var vertices := art.read_art("v.bin").to_vector3_array()
    var indices := art.read_art("i.bin").to_int32_array()
    var lean_indices := art.read_art("motion.zst").decompress(indices.size()*4+4,FileAccess.COMPRESSION_ZSTD).to_int32_array()
    var shader := PROJECTION.duplicate() as Shader
    var textures: Array[ImageTexture] = []
    for i in 12:
        var img := art.take_texture(i)
        img.convert(Image.FORMAT_RGBA8)
        img.generate_mipmaps()
        textures.append(ImageTexture.create_from_image(img))
    var boxes := PackedVector4Array()
    for b: Array in info.rect:
        boxes.append(Vector4(b[0],b[1],b[2],b[3]))
    settings.rect = boxes
    settings.oil = textures[11]
    for i in 5:
        settings["l%d"%i] = textures[6+i]
    for i in 3:
        WorkerThreadPool.wait_for_task_completion(tasks[i])
        var z := Image.create_from_data(3072,1728,false,Image.FORMAT_RF,depths[i][0])
        settings["z%d"%i] = ImageTexture.create_from_image(z)
        var a: Array = info.poses[i]
        var m := Projection()
        for k in 4:
            m[k] = Vector4(a[k*4],a[k*4+1],a[k*4+2],a[k*4+3])
        settings["p%d"%i] = m
    for room in 2:
        add_surface(room, shader, textures, vertices, indices, lean_indices)


func add_surface(room: int, shader: Shader, textures: Array[ImageTexture],
        vertices: PackedVector3Array, indices: PackedInt32Array, lean_indices: PackedInt32Array) -> void:
    var mat := ShaderMaterial.new()
    mat.shader = shader
    for k: String in settings:
        mat.set_shader_parameter(k,settings[k])
    for i in 3:
        mat.set_shader_parameter("a%d"%i,textures[i+room*3])
    mat.set_shader_parameter("room",room==1)
    materials.append(mat)
    var mesh := ArrayMesh.new()
    var arrays := []
    arrays.resize(Mesh.ARRAY_MAX)
    arrays[Mesh.ARRAY_VERTEX] = vertices
    arrays[Mesh.ARRAY_INDEX] = indices.slice(0,int(info.split)) if room else indices.slice(int(info.split))
    mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
    normal_mesh.append(mesh)
    var fast := ArrayMesh.new()
    arrays[Mesh.ARRAY_INDEX] = lean_indices.slice(1,1+lean_indices[0]) if room else lean_indices.slice(1+lean_indices[0])
    fast.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
    fast_mesh.append(fast)
    var node := MeshInstance3D.new()
    surfaces.append(node)
    node.mesh = mesh
    node.material_override = mat
    node.ignore_occlusion_culling = true
    add_child(node)

func pointer_exit() -> void:
    goal = Vector2.ZERO
    active = -1
    wake()

# Keeps the uploaded art across submenus; hiding the canvas alone leaves the Camera3D, title layer and window signals live.
func set_suspended(value: bool) -> void:
    if value == suspended or not loaded: return
    suspended = value
    visible = not value
    lettering.visible = not value
    set_process(not value)
    camera.current = not value
    if value:
        restore_idle_policy()
    else:
        take_idle_policy()
        pointer_exit()
        replay()

func take_idle_policy() -> void:
    old_idle = OS.low_processor_usage_mode
    old_sleep = OS.low_processor_usage_mode_sleep_usec
    old_limit = Engine.max_fps
    if manage_idle:
        OS.low_processor_usage_mode_sleep_usec = 8000
        Engine.max_fps = 120

func _exit_tree() -> void:
    if loaded and not suspended:
        restore_idle_policy()

func restore_idle_policy() -> void:
    if manage_idle:
        OS.low_processor_usage_mode = old_idle
        OS.low_processor_usage_mode_sleep_usec = old_sleep
        Engine.max_fps = old_limit

func col(k: int) -> Vector3:
    return Vector3(info.home[0][k],info.home[1][k],info.home[2][k])

func pose() -> void:
    var q := smoothstep(0.0,1.0,phase)
    var r := 1.0-q
    var right := col(0)
    var vert := col(1)
    var target := col(3)-col(2)*.8598+right*.0007*mouse.x-vert*.00038*mouse.y
    # Cubic landing path followed by the small pointer-controlled displacement.
    var eye := (col(3) + Vector3(.038, -.046, .176) * r*r*r
        + Vector3(.03, -.06, .086) * 3*r*r*q + Vector3(0, -.038, .003) * 3*r*q*q
        + right * .0107 * mouse.x - vert * .00438 * mouse.y)
    var fw := (target-eye).normalized()
    var rt := fw.cross(vert).normalized()
    var up := rt.cross(fw).normalized()
    camera.transform = Transform3D(Basis(rt,up,-fw),eye)
    var ratio := get_viewport().get_visible_rect().size.aspect()*9.0/16.0
    var lens := Vector2(float(info.poses[2][0])/right.x/minf(1,ratio),3.69074*maxf(1,ratio))
    camera.fov = rad_to_deg(2.0*atan(1.0/lens.y))
    var strengths := PackedVector2Array()
    for i in 5:
        var p := power[i]
        var glint := 1.0 + .095 * exp(-pow(age[i]/.265-.79,2.0)/.016)
        strengths.append(Vector2(1.06*smoothstep(0,1,p*1.24),1.17*smoothstep(.12,1,p)*glint))
    var values := {"eye":eye,"rt":rt,"up":up,"fw":fw,"lens":lens,"t":phase,"strength":strengths,"oil_strength":smoothstep(0,1,power[2]),"matched":matched}
    for mat in materials:
        for key: String in values:
            mat.set_shader_parameter(key,values[key])

func _input(e: InputEvent) -> void:
    if e is InputEventMouseMotion:
        point_at(e.position)

func point_at(position_px: Vector2) -> void:
    var size := get_viewport().get_visible_rect().size
    var a := size.aspect()*9.0/16.0
    var next_goal: Vector2 = (2*position_px/size-Vector2.ONE)*Vector2(minf(a,1),minf(1,1/a))
    var previous_goal := goal
    var previous_active := active
    goal=next_goal
    var x := floori(320+goal.x*640/1.5)
    var y := floori(240+goal.y*240)
    active=hit[y*640+x]-1 if x>=0 and x<640 and y>=0 and y<480 else -1
    if active<0:
        for b: Array in REGIONS:
            if Rect2i(b[1],b[2],b[3],b[4]).has_point(Vector2i(x,y)):
                active=b[0]
                break
    if x<0 and x>=-23 and y>=275 and y<=342: active=4
    if x>=640 and x<674 and y>=125 and y<=212: active=2
    if goal!=previous_goal or active!=previous_active: wake()

func motion_target(_delta: float) -> Vector2:
    return goal

func hover_target() -> int:
    return active if lights else -1

func _process(delta: float) -> void:
    if not redraw: return
    var changed := phase<1
    if phase<1:
        phase = minf(1, phase + minf(delta, .06) * (1 - START_PHASE) / LANDING_SECONDS)
    else:
        var to := motion_target(delta)
        if not lean: to=Vector2.ZERO
        if mouse.distance_to(to)>.00035:
            mouse=mouse.lerp(to,1-exp(-minf(delta,.06)/.19))
            changed=true
        else:
            mouse=to
        var next := hover_target()
        for i in 5:
            var on := next==i
            age[i] = 0.0 if on and lit!=i else minf(1.0,age[i]+delta)
            power[i]=move_toward(power[i],1.0 if on else 0.0,minf(.048,delta)/(.265 if on else .315))
            if power[i] != (1.0 if on else 0.0) or (on and age[i]<.4): changed=true
        lit=next
    use_motion(economy and changed)
    pose()
    # The full-detail pose has been submitted. Sleep until actual input changes.
    if not changed:
        redraw=false
        if manage_idle: OS.low_processor_usage_mode=true
