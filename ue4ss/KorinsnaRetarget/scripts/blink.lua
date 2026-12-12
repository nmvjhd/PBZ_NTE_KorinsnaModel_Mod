-- Tick on the game thread. Never retain a component across callbacks.
return function(profiles, state, ue, report)
    if not profiles then return end
    local targets = {}
    for mesh, profile in pairs(profiles) do
        if profile.blink_morph then targets[mesh] = profile.blink_morph end
    end
    if not next(targets) then return end

    local weights = { 0.42, 0.93, 1.0, 0.68, 0.31, 0.09, 0.0 }
    local step, due, failed = 1, ue.now_ms() + 2400, false
    local function tick()
        if failed then return end
        local now = ue.now_ms()
        if now < due then return end
        local body = state.body
        local name = ue.valid(body) and targets[ue.mesh_name(body)]
        if not name then
            step, due = 1, now + 1000
            return
        end
        body:SetMorphTarget(FName(name), weights[step], true)
        if step == #weights then
            step, due = 1, now + math.random(2700, 5300)
        else
            step = step + 1
        end
    end
    return function()
        local ok, err = pcall(tick)
        if not ok then
            failed = true
            report("blink disabled: " .. tostring(err))
        end
    end
end
