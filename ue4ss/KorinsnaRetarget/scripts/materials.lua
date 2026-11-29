-- Materials module: keeps the materials bound at cook time (<asset root>/Own/MI_Own_NN) on our slots.
return function(ctx)
    local state = ctx.state
    local soft = ctx.soft
    local try = ctx.try
    local valid = ctx.valid
    local full_name = ctx.full_name
    local short_name = ctx.short_name
    local trace_problem = ctx.trace_problem

    local OWN_MARK = "/Own/MI_Own_"
    local materials = {}

    local function mesh_materials(component)
        local list = {}
        pcall(function()
            local slot = 0
            component:GetSkeletalMeshAsset().Materials:ForEach(function(_, element)
                local material = nil
                pcall(function() material = element:get().MaterialInterface end)
                list[slot] = material
                slot = slot + 1
            end)
        end)
        return list
    end

    local function current(component, index)
        local have = soft(function() return component:GetMaterial(index) end)
        if not valid(have) then return nil, "<none>" end
        return have, full_name(have)
    end

    -- The game puts its effects (wetness, blood, dissolve) on a dynamic instance it creates from the slot's
    -- material. Created from a material of ours it carries our textures and is kept.
    local function made_from(material, want_name)
        if not valid(material) then return false end
        local parent = nil
        pcall(function() parent = material.Parent end)
        return valid(parent) and full_name(parent) == want_name
    end

    -- One release-level line per component kind, slot, material and outcome.
    local function note(prefix, index, have_name, outcome)
        local seen = prefix .. "|" .. index .. "|" .. tostring(have_name):gsub("_%d+$", "") .. "|" .. outcome
        state.replaced_seen = state.replaced_seen or {}
        if state.replaced_seen[seen] then return end
        state.replaced_seen[seen] = true
        trace_problem(string.format("%s: slot %d was %s -> %s", prefix, index,
            tostring(short_name(have_name)), outcome))
    end

    -- Slot -> { material, name } of the component's mesh, rebuilt when a material of it died. The entry is
    -- dropped by remove_ours, which every switch to another mesh goes through.
    local function own_slots(component, key)
        state.own_slots = state.own_slots or {}
        local slots = state.own_slots[key]
        if slots ~= nil then
            for _, slot in pairs(slots) do
                if not valid(slot.material) then slots = nil break end
            end
            if slots ~= nil then return slots end
        end
        slots = {}
        for index, material in pairs(mesh_materials(component)) do
            local name = valid(material) and full_name(material) or nil
            if name ~= nil and name:find(OWN_MARK, 1, true) then
                slots[index] = { material = material, name = name }
            end
        end
        state.own_slots[key] = next(slots) ~= nil and slots or nil
        return slots
    end

    -- Puts our materials back on the slots something else replaced (the game's damage system puts
    -- Hun_Status/MI_ZeroHun_Head_Injured* on a part's first slot), except for the game's own instance of ours.
    function materials.apply_own(component, label)
        local key = full_name(component)
        if key == nil then return end
        local prefix = label or "own material"
        for index, slot in pairs(own_slots(component, key)) do
            local have, have_name = current(component, index)
            if have_name ~= slot.name then
                if made_from(have, slot.name) then
                    note(prefix, index, have_name, "kept (made from ours)")
                else
                    local ok = pcall(function() component:SetMaterial(index, slot.material) end)
                    note(prefix, index, have_name, "own material restored (" .. (ok and "ok" or "FAILED") .. ")")
                end
            end
        end
    end

    -- The component now holds another mesh: clears what is left of ours, kept dynamic instances included,
    -- so it does not stay behind on the new mesh. Returns whether a slot was reset.
    function materials.remove_ours(component, key)
        local slots = state.own_slots and state.own_slots[key] or {}
        local defaults = mesh_materials(component)
        local reset = false
        for index, slot in pairs(slots) do
            local have, have_name = current(component, index)
            local default = defaults[index]
            if (have_name == slot.name or made_from(have, slot.name)) and valid(default) then
                reset = true
                try("carrier material reset", function() component:SetMaterial(index, default) end)
            end
        end
        if state.own_slots then state.own_slots[key] = nil end
        return reset
    end

    return materials
end
