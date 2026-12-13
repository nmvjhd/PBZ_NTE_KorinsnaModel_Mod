-- Outfit options inside the game's appearance page: part visibility and KawaiiPhysics tuning.
--
-- The rows are PBZOutfitFramework's own option row widget (W_PBZOptionRow), added to the panel under the
-- outfit's description where the framework lists its options. They are not rows of the framework's option
-- table on purpose: the framework compares every table row with every mesh of the hero five times a second
-- during gameplay, and the physics groups of all characters would be some two hundred rows. The rows here
-- exist only while the page shows one of our outfits.
--
-- Changes apply at once to every component carrying the previewed mesh (preview, player, cutscene copies)
-- and are saved per character in <mod>/outfit_options.lua. A profile names its physics groups:
--   option_groups = { { name = "裙摆", bones = { "Bip001-Pelvis" } }, ... }   -- root bones of the chains
return function(ctx)
    local state = ctx.state
    local config = ctx.config
    local mod_dir = ctx.mod_dir
    local wardrobe = ctx.wardrobe
    local resolve_player_pawn = ctx.resolve_player_pawn
    local is_carrier_mesh = ctx.is_carrier_mesh
    local resolve_component = ctx.resolve_component
    local full_name = ctx.full_name
    local mesh_name = ctx.mesh_name
    local mesh_of = ctx.mesh_of
    local set_property = ctx.set_property
    local soft = ctx.soft
    local trace = ctx.trace
    local trace_problem = ctx.trace_problem

    -- A call without a result gives a non-nil object around a null pointer, and calling a method on that can
    -- crash the game outside Lua's reach, so validity is always asked first.
    local function usable(object)
        if not ctx.valid(object) then return nil end
        return ctx.usable(object)
    end

    local COMPONENT_CLASS = "/PBZModLoader/Options/BPC_PBZOutfitOptions.BPC_PBZOutfitOptions_C"
    local ROW_CLASS = "/PBZModLoader/Options/W_PBZOptionRow.W_PBZOptionRow_C"
    local WIDGET_LIBRARY = "/Script/UMG.Default__WidgetBlueprintLibrary"
    local SAVE_PATH = mod_dir .. "/outfit_options.lua"
    local SAVE_AFTER_POLLS = 10
    local PARTS = "部件显隐"
    local SHOWN, COLLAPSED, TAIL = 4, 1, 3              -- ESlateVisibility, as the framework uses it
    local NAV_LEFT, NAV_RIGHT, NAV_UP, NAV_DOWN = 0, 1, 2, 3

    local PARAMS = {
        { key = "stiffness", label = "刚度", min = 0.0, max = 1.0, step = 0.005, physics = "Stiffness" },
        { key = "damping", label = "阻尼", min = 0.0, max = 1.0, step = 0.005, physics = "Damping" },
        { key = "world_damping_location", label = "移动阻尼", min = 0.0, max = 1.0, step = 0.01, physics = "WorldDampingLocation" },
        { key = "world_damping_rotation", label = "转动阻尼", min = 0.0, max = 1.0, step = 0.01, physics = "WorldDampingRotation" },
        { key = "limit_angle", label = "摆角上限（0 不限）", min = 0.0, max = 90.0, step = 0.5, physics = "LimitAngle" },
        { key = "gravity", label = "下垂重力", min = 0.0, max = 3000.0, step = 10.0 },
        { key = "gravity_x", label = "重力 X", min = -3000.0, max = 3000.0, step = 10.0 },
        { key = "gravity_y", label = "重力 Y", min = -3000.0, max = 3000.0, step = 10.0 },
        { key = "radius", label = "碰撞半径", min = 0.0, max = 10.0, step = 0.1, physics = "Radius" },
        { key = "dummy_bone_length", label = "末端长度", min = 0.0, max = 20.0, step = 0.1 },
        { key = "planar_constraint", label = "平面约束", values = { "None", "X", "Y", "Z" } },
        { key = "bone_forward_axis", label = "骨骼朝向", values = {
            "X_Positive", "X_Negative", "Y_Positive", "Y_Negative", "Z_Positive", "Z_Negative" } },
    }

    local SLOT_LABELS = { Cloth = "隐藏衣服", Skin = "隐藏皮肤", MaskA = "隐藏镂空饰边", MaskB = "隐藏眼睛睫毛", Hair = "隐藏头发" }

    local menu = {}
    local store = {}        -- carrier -> { params = { group -> { key -> value } }, slots = { name -> true }, bones = { group -> true } }
    local store_readable = true
    local dirty_polls = nil
    local nodes_of = {}     -- carrier -> { { name, root, values } }: the cooked values, read before anything is written
    local applied = {}      -- component name -> { mesh, instance, hidden_bones }
    local expanded = {}     -- carrier .. group -> true
    local ui = nil          -- { carrier, host, rows }
    local component_key = nil
    local disabled = false
    local noted = {}

    local function note(msg)
        if noted[msg] then return end
        noted[msg] = true
        trace_problem("menu: " .. msg)
    end

    -- ---------------------------------------------------------------- saved settings

    local function load_store()
        local file = io.open(SAVE_PATH, "r")
        if file == nil then return end
        local text = file:read("a")
        file:close()
        local chunk = load(text, "outfit_options", "t", {})
        local ok, value = pcall(chunk or error)
        if ok and type(value) == "table" then
            store = value
        else
            store_readable = false
            note("cannot read " .. SAVE_PATH .. ", settings are off until it is fixed or deleted")
        end
    end

    local function serialize(value, indent)
        if type(value) ~= "table" then
            return type(value) == "string" and string.format("%q", value) or tostring(value)
        end
        local keys = {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local lines = {}
        for _, key in ipairs(keys) do
            lines[#lines + 1] = indent .. "  [" .. string.format("%q", key) .. "] = " .. serialize(value[key], indent .. "  ") .. ",\n"
        end
        return "{\n" .. table.concat(lines) .. indent .. "}"
    end

    local function save_store()
        dirty_polls = nil
        local temporary = SAVE_PATH .. ".tmp"
        local file = io.open(temporary, "wb")
        if file == nil then return note("cannot write " .. temporary) end
        file:write("return " .. serialize(store, "") .. "\n")
        file:close()
        os.remove(SAVE_PATH)
        local ok, err = os.rename(temporary, SAVE_PATH)
        if not ok then note("cannot save " .. SAVE_PATH .. ": " .. tostring(err)) end
    end

    local function settings(carrier)
        local entry = store[carrier]
        if entry == nil then
            entry = { params = {}, slots = {}, bones = {} }
            store[carrier] = entry
        end
        return entry
    end

    local function changed() dirty_polls = 0 end

    -- ---------------------------------------------------------------- physics nodes

    local function groups_of(carrier)
        local profile = type(config.profiles) == "table" and config.profiles[carrier] or nil
        local groups = profile and profile.option_groups
        if type(groups) ~= "table" then
            note("no option_groups in the profile of " .. tostring(carrier))
            return {}
        end
        return groups
    end

    local function name_text(value)
        local text = soft(function() return value:ToString() end)
        return type(text) == "string" and text ~= "None" and text or ""
    end

    local function root_of(node)
        return name_text(soft(function() return node.RootBone.BoneName end))
    end

    local function read_values(node)
        local values = {}
        for _, param in ipairs(PARAMS) do
            if param.physics then
                values[param.key] = tonumber(node.PhysicsSettings[param.physics])
            end
        end
        values.gravity_x, values.gravity_y = tonumber(node.Gravity.X), tonumber(node.Gravity.Y)
        values.gravity = -tonumber(node.Gravity.Z)
        values.dummy_bone_length = tonumber(node.DummyBoneLength)
        local planar, axis = tonumber(node.PlanarConstraint), tonumber(node.BoneForwardAxis)
        values.planar_constraint = ({ [0] = "None", "X", "Y", "Z" })[planar]
        values.bone_forward_axis = ({ [0] = "X_Positive", "X_Negative", "Y_Positive", "Y_Negative", "Z_Positive", "Z_Negative" })[axis]
        return values
    end

    local function nodes_for(carrier, instance)
        if nodes_of[carrier] ~= nil then return nodes_of[carrier] end
        local class = usable(soft(function() return instance:GetClass() end))
        if class == nil then return nil end
        local nodes = {}
        class:ForEachProperty(function(property)
            local name = property:GetFullName():match("([%w_]+)$")
            if name ~= nil and name:lower():find("kawaii", 1, true) then
                local node = instance[name]
                local bones = soft(function() return #node.ModifyBones end)
                if type(bones) == "number" and bones > 0 then
                    nodes[#nodes + 1] = { name = name, root = root_of(node), values = read_values(node) }
                end
            end
        end)
        if #nodes == 0 then return nil end     -- the graph has not been initialized yet
        nodes_of[carrier] = nodes
        return nodes
    end

    local function group_nodes(nodes, group)
        local wanted, found = {}, {}
        for _, bone in ipairs(group.bones) do wanted[bone] = true end
        for _, node in ipairs(nodes) do
            if wanted[node.root] then found[#found + 1] = node end
        end
        return found
    end

    local function import_text(values, defaults)
        local physics, parts = {}, {}
        for _, param in ipairs(PARAMS) do
            if param.physics and values[param.key] ~= nil then
                physics[#physics + 1] = string.format("%s=%.6f", param.physics, values[param.key])
            end
        end
        if #physics > 0 then parts[#parts + 1] = "PhysicsSettings=(" .. table.concat(physics, ",") .. ")" end
        if values.gravity or values.gravity_x or values.gravity_y then
            parts[#parts + 1] = string.format("Gravity=(X=%.4f,Y=%.4f,Z=%.4f)",
                values.gravity_x or defaults.gravity_x, values.gravity_y or defaults.gravity_y,
                -(values.gravity or defaults.gravity))
        end
        if values.dummy_bone_length ~= nil then
            parts[#parts + 1] = string.format("DummyBoneLength=%.4f", values.dummy_bone_length)
        end
        if values.planar_constraint ~= nil then parts[#parts + 1] = "PlanarConstraint=" .. values.planar_constraint end
        if values.bone_forward_axis ~= nil then parts[#parts + 1] = "BoneForwardAxis=" .. values.bone_forward_axis end
        if #parts == 0 then return nil end
        return "(" .. table.concat(parts, ",") .. ")"
    end

    local function write_node(instance, node, values)
        local text = import_text(values, node.values)
        if text ~= nil and not set_property(instance, node.name, text) then
            note("could not write " .. node.name)
        end
    end

    -- ---------------------------------------------------------------- applying to components

    local function post_instance(component)
        return usable(soft(function() return component:GetPostProcessInstance() end))
    end

    local function slots_of(component)
        local slots = {}
        local mesh = mesh_of(component)
        if mesh == nil then return slots end
        local index = 0
        mesh.Materials:ForEach(function(_, element)
            slots[#slots + 1] = { index = index, name = element:get().MaterialSlotName:ToString() }
            index = index + 1
        end)
        return slots
    end

    local function apply_slots(component, entry)
        local lods = tonumber(component:GetNumLODs()) or 1
        for _, slot in ipairs(slots_of(component)) do
            for lod = 0, lods - 1 do
                component:ShowMaterialSection(slot.index, slot.index, entry.slots[slot.name] ~= true, lod)
            end
        end
    end

    local function hideable_bones(group)
        local bones = {}
        for _, bone in ipairs(group.bones) do
            if bone:sub(1, 6) ~= "Bip001" then bones[#bones + 1] = bone end
        end
        return bones
    end

    local function apply_bones(component, carrier, entry, record)
        for _, group in ipairs(groups_of(carrier)) do
            for _, bone in ipairs(hideable_bones(group)) do
                if entry.bones[group.name] then
                    component:HideBoneByName(FName(bone), 0)
                    record.hidden_bones[bone] = true
                elseif record.hidden_bones[bone] then
                    component:UnHideBoneByName(FName(bone))
                    record.hidden_bones[bone] = nil
                end
            end
        end
    end

    -- The expression list excludes Blink, which is animated by the game-thread timer.
    local function expressions(carrier)
        local profile = config.profiles and config.profiles[carrier]
        return profile and profile.expressions
    end

    local function apply_face(component, carrier, record)
        local options = expressions(carrier)
        if not options then return end
        local picked = settings(carrier).expression
        if record.expression then
            component:SetMorphTarget(FName(record.expression), 0.0, true)
            record.expression = nil
        end
        for _, option in ipairs(options) do
            if option.morph == picked then
                component:SetMorphTarget(FName(option.morph), option.weight, true)
                record.expression = option.morph
                break
            end
        end
    end

    local function apply_all(component, carrier, instance)
        local entry = settings(carrier)
        local key = full_name(component)
        local record = applied[key] or { hidden_bones = {} }
        record.mesh, record.instance = carrier, full_name(instance)
        local nodes = nodes_for(carrier, instance)
        if nodes == nil then return end
        applied[key] = record
        for _, group in ipairs(groups_of(carrier)) do
            local overrides = entry.params[group.name]
            if overrides ~= nil then
                for _, node in ipairs(group_nodes(nodes, group)) do write_node(instance, node, overrides) end
            end
        end
        apply_slots(component, entry)
        apply_bones(component, carrier, entry, record)
        apply_face(component, carrier, record)
    end

    -- The component now holds another mesh; hidden sections are kept per component by the engine.
    local function restore(component, record)
        if record.expression then component:SetMorphTarget(FName(record.expression), 0.0, true) end
        local lods = tonumber(component:GetNumLODs()) or 1
        for lod = 0, lods - 1 do component:ShowAllMaterialSections(lod) end
        for bone in pairs(record.hidden_bones) do component:UnHideBoneByName(FName(bone)) end
    end

    -- Every component that may carry one of our meshes -> its mesh name.
    local function carriers()
        local found, seen = {}, {}
        local function add(component)
            if component == nil or usable(component) == nil then return end
            local key = full_name(component)
            if seen[key] then return end
            seen[key] = true
            local mesh = mesh_name(component)
            if is_carrier_mesh(mesh) then found[#found + 1] = { component = component, key = key, mesh = mesh } end
        end
        add(resolve_component(state.carrier_name))
        if wardrobe.comp ~= nil then
            local _, band = wardrobe.preview_parts()
            add(band)
        end
        for _, key in ipairs(state.copy_carriers or {}) do add(resolve_component(key)) end
        return found
    end

    -- Returns the post-process instance once everything saved is on it.
    local function ensure(entry)
        local instance = post_instance(entry.component)
        if instance == nil then return nil end
        local record = applied[entry.key]
        if record == nil or record.mesh ~= entry.mesh or record.instance ~= full_name(instance) then
            apply_all(entry.component, entry.mesh, instance)
        end
        return applied[entry.key] and instance or nil
    end

    local function each_component(carrier, fn)
        for _, entry in ipairs(carriers()) do
            if entry.mesh == carrier then
                local instance = ensure(entry)
                if instance ~= nil then fn(entry.component, instance, applied[entry.key]) end
            end
        end
    end

    local function set_param(carrier, group, key, value)
        local entry = settings(carrier)
        entry.params[group.name] = entry.params[group.name] or {}
        entry.params[group.name][key] = value
        changed()
        each_component(carrier, function(_, instance)
            for _, node in ipairs(group_nodes(nodes_of[carrier], group)) do
                write_node(instance, node, entry.params[group.name])
            end
        end)
    end

    local function reset_group(carrier, group)
        settings(carrier).params[group.name] = nil
        changed()
        each_component(carrier, function(_, instance)
            for _, node in ipairs(group_nodes(nodes_of[carrier], group)) do
                write_node(instance, node, node.values)
            end
        end)
    end

    local function parts_changed(carrier)
        changed()
        each_component(carrier, function(component, _, record)
            apply_slots(component, settings(carrier))
            apply_bones(component, carrier, settings(carrier), record)
        end)
    end

    -- Saved settings on components that just appeared, and parts shown again on ones that changed outfit.
    local function scan()
        for key, record in pairs(applied) do
            local component = resolve_component(key)
            if component == nil then
                applied[key] = nil
            elseif mesh_name(component) ~= record.mesh then
                applied[key] = nil
                restore(component, record)
            end
        end
        if next(store) == nil then return end
        for _, entry in ipairs(carriers()) do
            if store[entry.mesh] ~= nil then ensure(entry) end
        end
    end

    -- ---------------------------------------------------------------- rows

    local function remove_rows()
        if ui == nil then return end
        local rows = ui.rows
        ui = nil
        for _, row in ipairs(rows) do
            local widget = resolve_component(row.key)
            if widget ~= nil then widget:RemoveFromParent() end
        end
    end

    local function set_states(widget, off, on)
        widget.StateSwitch:GetWidgetAtIndex(0):SetText(FText(off))
        widget.StateOn:SetText(FText(on))
    end

    local function row_specs(carrier, band, nodes)
        local entry = settings(carrier)
        local specs = {}
        local function add(spec) specs[#specs + 1] = spec end
        local function header(name)
            local key = carrier .. "/" .. name
            add({ kind = "toggle", label = name, off = "展开 ▼", on = "收起 ▲", checked = expanded[key] == true,
                  act = function(on) expanded[key] = on or nil return true end })
            return expanded[key] == true
        end

        local options = expressions(carrier)
        if options then
            local labels, morphs, selected = { "自然" }, {}, "自然"
            for _, option in ipairs(options) do
                labels[#labels + 1] = option.label
                morphs[option.label] = option.morph
                if entry.expression == option.morph then selected = option.label end
            end
            add({ kind = "cycle", label = "面部表情", values = labels, value = selected,
                  act = function(label)
                      entry.expression = morphs[label]
                      changed()
                      each_component(carrier, function(component, _, record)
                          apply_face(component, carrier, record)
                      end)
                  end })
        end
        if header(PARTS) then
            for _, slot in ipairs(slots_of(band)) do
                add({ kind = "toggle", label = SLOT_LABELS[slot.name:match("([^_]+)$")] or ("隐藏 " .. slot.name),
                      off = "显示", on = "隐藏", checked = entry.slots[slot.name] == true,
                      act = function(on) entry.slots[slot.name] = on or nil parts_changed(carrier) end })
            end
            for _, group in ipairs(groups_of(carrier)) do
                if #hideable_bones(group) > 0 then
                    add({ kind = "toggle", label = "隐藏" .. group.name, off = "显示", on = "隐藏",
                          checked = entry.bones[group.name] == true,
                          act = function(on) entry.bones[group.name] = on or nil parts_changed(carrier) end })
                end
            end
        end

        for _, group in ipairs(groups_of(carrier)) do
            local members = group_nodes(nodes, group)
            if #members == 0 then
                note(carrier .. " has no physics node for " .. group.name)
            elseif header(group.name) then
                local overrides = entry.params[group.name] or {}
                for _, param in ipairs(PARAMS) do
                    local value = overrides[param.key]
                    if value == nil then value = members[1].values[param.key] end
                    if value == nil then
                        note(carrier .. " " .. group.name .. ": no value for " .. param.key)
                    elseif param.values then
                        add({ kind = "cycle", label = param.label, values = param.values, value = value,
                              act = function(picked) set_param(carrier, group, param.key, picked) end })
                    else
                        add({ kind = "slider", label = param.label, value = value + 0.0,
                              min = param.min, max = param.max, step = param.step,
                              act = function(moved) set_param(carrier, group, param.key, moved) end })
                    end
                end
                add({ kind = "button", label = "恢复" .. group.name .. "默认值", text = "恢复",
                      act = function() reset_group(carrier, group) return true end })
            end
        end
        return specs
    end

    local function make_row(spec, library, class, controller, page)
        local widget = library:Create(controller, class, controller)
        assert(usable(widget), "W_PBZOptionRow was not created")
        widget.Page = page
        widget.Label:SetText(FText(spec.label))
        if spec.kind == "toggle" then
            set_states(widget, spec.off, spec.on)
            widget.Check:SetIsChecked(spec.checked)
        else
            widget.IsStyle = true
            if spec.kind == "slider" then
                widget.IsSlider = true
                widget.SMin, widget.SMax, widget.SStep, widget.SDefault = spec.min, spec.max, spec.step, spec.value
            else
                widget.StateOn:SetText(FText(spec.kind == "cycle" and spec.value or spec.text))
            end
        end
        return widget
    end

    local function build(carrier, band, page, host)
        remove_rows()
        local instance = post_instance(band)
        local nodes = instance and nodes_for(carrier, instance)
        if nodes == nil then return end                -- the preview's graph is not up yet; next poll
        local library = usable(StaticFindObject(WIDGET_LIBRARY))
        local class = usable(StaticFindObject(ROW_CLASS))
        local controller = usable(resolve_player_pawn():GetController())
        assert(library and class and controller, "widget library, row class or player controller not found")

        local rows, widgets = {}, {}
        -- published first so that a failure halfway still removes what was added
        ui = { carrier = carrier, host = full_name(host), rows = rows }
        for index, spec in ipairs(row_specs(carrier, band, nodes)) do
            local widget = make_row(spec, library, class, controller, page)
            host:AddChild(widget)
            spec.key = full_name(widget)
            rows[index], widgets[index] = spec, widget
        end
        widgets[1].Header:GetChildAt(0):SetText(FText("外观与物理调整"))
        widgets[1].Header:SetVisibility(SHOWN)
        widgets[#widgets].Tail:SetVisibility(TAIL)
        for index, widget in ipairs(widgets) do
            local check = widget.Check
            check:SetNavigationRuleExplicit(NAV_UP, (widgets[index - 1] or widget).Check)
            check:SetNavigationRuleExplicit(NAV_DOWN, (widgets[index + 1] or widget).Check)
            check:SetNavigationRuleExplicit(NAV_LEFT, check)
            check:SetNavigationRuleExplicit(NAV_RIGHT, check)
        end
        trace("menu: " .. #rows .. " row(s) for " .. carrier)
    end

    -- Returns true when a row asked for the list to be built again.
    local function read_row(row, widget)
        if row.kind == "toggle" then
            local on = widget.Check:IsChecked()
            if on == row.checked then return false end
            row.checked = on
            return row.act(on)
        end
        if row.kind == "slider" then
            if widget.UserMoved ~= true then return false end
            widget.UserMoved = false
            return row.act(widget.SValue)
        end
        local presses = widget.Presses
        if presses == (row.presses or 0) then return false end
        row.presses = presses
        if row.kind == "button" then return row.act() end
        local position = 0
        for index, value in ipairs(row.values) do
            if value == row.value then position = index end
        end
        row.value = row.values[position % #row.values + 1]
        widget.StateOn:SetText(FText(row.value))
        return row.act(row.value)
    end

    local function options_component()
        local component = resolve_component(component_key)
        if component ~= nil then return component end
        component_key = nil
        local pawn = resolve_player_pawn()
        local controller = pawn and usable(soft(function() return pawn:GetController() end))
        local class = usable(StaticFindObject(COMPONENT_CLASS))
        if controller == nil or class == nil then return nil end
        component = usable(soft(function() return controller:GetComponentByClass(class) end))
        component_key = component and full_name(component) or nil
        return component
    end

    local function page_and_host()
        local component = options_component()
        if component == nil then return note("PBZOutfitFramework's option component was not found") end
        local page = usable(soft(function() return component.Page end))
        if page == nil or page:IsVisible() ~= true then return nil end
        local host = usable(soft(function() return component.Host end))
        if host == nil then return nil end
        return page, host
    end

    local function poll()
        local page, host = page_and_host()
        if dirty_polls ~= nil then
            dirty_polls = dirty_polls + 1
            if page == nil or dirty_polls >= SAVE_AFTER_POLLS then save_store() end
        end
        if page == nil then return end
        local _, band = wardrobe.preview_parts()
        local carrier = band and mesh_name(band)
        if not is_carrier_mesh(carrier) then return remove_rows() end

        local first = ui and ui.rows[1] and resolve_component(ui.rows[1].key)
        local parent = first and usable(first:GetParent())
        if parent == nil or ui.carrier ~= carrier or full_name(parent) ~= full_name(host) then
            return build(carrier, band, page, host)
        end
        for _, row in ipairs(ui.rows) do
            local widget = resolve_component(row.key)
            if widget == nil then return remove_rows() end
            if read_row(row, widget) then return build(carrier, band, page, host) end
        end
    end

    -- An error switches the menu off for the session; the outfit itself is not affected.
    local function run(fn)
        if disabled then return end
        local ok, err = pcall(fn)
        if ok then return end
        disabled = true
        trace_problem("menu: switched off: " .. tostring(err))
        pcall(remove_rows)
        if dirty_polls ~= nil then pcall(save_store) end
    end

    function menu.scan()
        if store_readable then run(scan) end
    end

    function menu.poll()
        if not store_readable then return end
        if wardrobe.comp ~= nil then
            run(poll)
        elseif dirty_polls ~= nil then
            run(save_store)
        end
    end

    load_store()
    return menu
end
