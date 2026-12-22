local getIdentity = getthreadidentity or get_thread_identity or (syn and syn.get_thread_identity)
local setIdentity = setthreadidentity or set_thread_identity or setidentity or (syn and syn.set_thread_identity)
local UI_IDENTITY = getIdentity and getIdentity() or nil
local function withUiIdentity(fn)
    if setIdentity and UI_IDENTITY then
        pcall(setIdentity, UI_IDENTITY)
    end
    return pcall(fn)
end

if getgenv().LegitFarmJob then
    pcall(getgenv().LegitFarmJob)
end

local Players = game:GetService("Players")
local PathfindingService = game:GetService("PathfindingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
local TreesFolder = workspace:WaitForChild("Environment"):WaitForChild("Foliage"):WaitForChild("Trees")

local JOB_NAME = "WoodCutter - Lovely Lumber"
local JOB_ID = "LumberWoodcutter" -- JobHandler._jobValue.Value
local JANITOR_NAME = "Janitor - High School"
local JANITOR_ID = "SchoolJanitor"
local TAXI_NAME = "Taxi Driver"
local TAXI_ID = "TaxiJob"
local ICE_NAME = "Seller - Ben's Ice Cream"
local ICE_ID = "BensIceCreamSeller"
local CASH_NAME = "Fast Food Worker - Cashier"
local CASH_ID = "BloxBurgersEmployee"
local PIZZA_NAME = "Pizza Planet - Pizza Baker"
local PIZZA_ID = "PizzaPlanetBaker"
local TEACHER_NAME = "Teacher - High School"
local TEACHER_ID = "HighSchoolTeacher"
local JOB_IDS = {
    [JOB_NAME] = JOB_ID, [JANITOR_NAME] = JANITOR_ID, [TAXI_NAME] = TAXI_ID, [ICE_NAME] = ICE_ID, [CASH_NAME] = CASH_ID,
    ["Fast Food Worker - Burger Cook"] = CASH_ID, [PIZZA_NAME] = PIZZA_ID, [TEACHER_NAME] = TEACHER_ID,
    ["BFF Supermarket"] = "SupermarketCashier", ["Hairdresser - Stylez Hair Studio"] = "StylezHairdresser",
    ["Fisherman - Fishing Hut"] = "HutFisherman", ["Mechanic - Mike's Motors"] = "MikesMechanic",
    ["Stocker - BFF Supermarket"] = "SupermarketStocker", ["Miner - The Bloxburg Cave"] = "CaveMiner",
}
local CHOP_RANGE = 6
local MAX_SWINGS = 25
local TREE_COOLDOWN = 90
local BAD_TREE_COOLDOWN = 60
local TREE_CACHE_TTL = 30
local STAND_DISTANCE = 4.5

local TREE_FOLDERS = { "Spruce Tree" }

local AGENT_TRIES = {
    { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
    { AgentRadius = 1, AgentHeight = 4, AgentCanJump = false },
    { AgentRadius = 1, AgentHeight = 4, AgentCanJump = true },
}

local running = true
local farming = false
local selectedJob = nil
local fallen = {}
local farmThread
local FarmToggle
local treeCache, treeCacheTime = {}, 0
local lastWarn = 0

-- Game modules (already loaded by the game, no heap scanning)
local okMods, DataService, HotbarUI, JobHandler = pcall(function()
    return require(ReplicatedStorage.Modules.DataService),
        require(LocalPlayer.PlayerScripts.Modules._UI.HUDHandler.HotbarUI),
        require(LocalPlayer.PlayerScripts.Modules.JobHandler)
end)
assert(okMods and DataService and HotbarUI and JobHandler, "Legit Farm Job: game modules not found")
local net = DataService

-- Detection guard
local origFireServer, origInvokeServer = DataService.FireServer, DataService.InvokeServer
local PlayerModules = LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("Modules")

local function chopSafe()
    if DataService.FireServer ~= origFireServer or DataService.InvokeServer ~= origInvokeServer then
        return false
    end
    local fn = HotbarUI.EquipData and HotbarUI.EquipData.Function
    if type(fn) ~= "function" then
        return false
    end
    if isexecutorclosure and isexecutorclosure(fn) then
        return false
    end
    local env = getfenv(fn)
    local src = env and env.script
    return typeof(src) == "Instance" and src.Parent ~= nil and src:IsDescendantOf(PlayerModules)
end

local function hatchetRootStale(root)
    local fn = HotbarUI.EquipData and HotbarUI.EquipData.Function
    if type(fn) ~= "function" or not debug.getupvalues then
        return false
    end
    local ok, ups = pcall(debug.getupvalues, fn)
    if not ok or type(ups) ~= "table" then
        return false
    end
    for _, v in pairs(ups) do
        if typeof(v) == "Instance" and v.Name == "HumanoidRootPart" then
            return v ~= root
        end
    end
    return false
end

-- Rayfield UI
-- Found live: Rayfield fetches its Lucide icon library (raw.githubusercontent.com .../icons.lua) with a 5 s limit
-- (loadWithTimeout); on a slow answer it "timed out after 5 seconds", the icons were missing and the window could stay
-- blank. Rayfield and the icon library are fetched here with retries and no 5 s limit, kept in files as a fallback
-- (LFJ_Rayfield.lua, LFJ_RayfieldIcons.lua), and the icons are handed to Rayfield instead of its own timed fetch.
local Rayfield
do
    local function fetch(url, tries)
        for _ = 1, tries do
            local ok, s = pcall(game.HttpGet, game, url)
            if ok and type(s) == "string" and #s > 1000 then
                return s
            end
            task.wait(0.5)
        end
    end
    local function cached(file)
        local ok, s = pcall(function()
            return isfile and isfile(file) and readfile(file) or nil
        end)
        return ok and s or nil
    end
    local function keep(file, s)
        pcall(function()
            if writefile then
                writefile(file, s)
            end
        end)
    end
    -- the saved copy first (found live: the first request to sirius.menu in a session took 22.5 s, every other site
    -- answered in about 1 s, so the window waited on it each time the script ran); a fresh copy is fetched in the
    -- background for the next run, and only without a saved copy is it waited for
    local src = cached("LFJ_Rayfield.lua")
    if src and #src > 1000 then
        task.spawn(function()
            local fresh = fetch("https://sirius.menu/rayfield", 2)
            if fresh then
                keep("LFJ_Rayfield.lua", fresh)
            end
        end)
    else
        src = fetch("https://sirius.menu/rayfield", 3)
        if src then
            keep("LFJ_Rayfield.lua", src)
        end
    end
    assert(src, "Legit Farm Job: Rayfield could not be loaded")
    local commit = src:match('RAYFIELD_COMMIT%s*=%s*"(%x+)"')
    if commit then
        local iconSrc = cached("LFJ_RayfieldIcons.lua")
        local matches = iconSrc and iconSrc:sub(1, #commit + 3) == "-- " .. commit
        local function fetchIcons()
            local got = fetch("https://raw.githubusercontent.com/SiriusSoftwareLtd/Rayfield/" .. commit .. "/icons.lua", 3)
            if got then
                keep("LFJ_RayfieldIcons.lua", "-- " .. commit .. "\n" .. got)
                return "-- " .. commit .. "\n" .. got
            end
        end
        -- found live after a rejoin: the saved Rayfield had updated itself (new commit) in the background, so its saved
        -- icons were tagged for the old commit and this waited on GitHub before the window could show. The icons already
        -- here (this session's, or the saved file of an older commit - same icon list format) are used right away and the
        -- matching ones are fetched in the background for the next run; only with no icons at all is it waited for
        local icons = getgenv().LFJ_RayfieldIcons
        if not matches then
            if iconSrc or type(icons) == "table" then
                task.spawn(fetchIcons)
            else
                iconSrc = fetchIcons()
            end
        end
        -- order: the saved file when it matches this commit, else this session's icons, else the saved file anyway
        local okI = false
        if not matches and type(icons) == "table" then
            okI = true
        elseif iconSrc then
            okI, icons = pcall(function()
                return loadstring(iconSrc)()
            end)
        end
        if okI and type(icons) == "table" then
            getgenv().LFJ_RayfieldIcons = icons
            local call = "loadWithTimeout(RAYFIELD_RAW .. 'icons.lua')"
            local a, b = src:find(call, 1, true)
            if a then
                src = src:sub(1, a - 1) .. "(getgenv().LFJ_RayfieldIcons or loadWithTimeout(RAYFIELD_RAW .. 'icons.lua', 20))" .. src:sub(b + 1)
            end
        end
    end
    -- found live after rejoins (watcher on the loading thread): CreateWindow waited 40+ s in Rayfield's loadReporter,
    -- which downloads its error reporter (raw.githubusercontent.com .../reporter.lua) and does not go on until it has it;
    -- with the MCP connector connected that request took that long (the game ran at full FPS the whole time). Rayfield
    -- skips its own extra requests (reporter / analytics) when getgenv().DISABLE_RAYFIELD_REQUESTS is set: it is set
    -- only while this copy of Rayfield loads (it is read once, when Rayfield loads) and put back right after
    local prevRequests = getgenv().DISABLE_RAYFIELD_REQUESTS
    getgenv().DISABLE_RAYFIELD_REQUESTS = true
    local okRF, loaded = pcall(function()
        return loadstring(src)()
    end)
    getgenv().DISABLE_RAYFIELD_REQUESTS = prevRequests
    assert(okRF and loaded, "Legit Farm Job: Rayfield could not be started (" .. tostring(loaded) .. ")")
    Rayfield = loaded
end

local Window = Rayfield:CreateWindow({
    Name = "Legit Farm Job [Undetected]",
    LoadingTitle = "Legit Farm Job [Undetected]",
    LoadingSubtitle = "Bloxburg",
    ConfigurationSaving = { Enabled = false },
    KeySystem = false,
})

local JobsTab = Window:CreateTab("Jobs", "briefcase")
JobsTab:CreateSection("Job Selection")

local StatusLabel
local lastStatus

local function setStatus(text)
    if StatusLabel and text ~= lastStatus then
        lastStatus = text
        withUiIdentity(function()
            StatusLabel:Set("Status: " .. text)
        end)
    end
end

-- Helpers
local function getChar()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then
        return char, hum, root
    end
end

local function isWorkingWoodcutter()
    local ok, working = pcall(function()
        return JobHandler:IsWorking() and JobHandler._jobValue.Value == JOB_ID
    end)
    return ok and working
end

local function isWorkingJob(jobId)
    if not jobId then
        return false
    end
    local ok, working = pcall(function()
        return JobHandler:IsWorking() and JobHandler._jobValue.Value == jobId
    end)
    return ok and working
end

local function isStanding(tree)
    local body, origin, leaves = tree:FindFirstChild("Body"), tree:FindFirstChild("Origin"), tree:FindFirstChild("Leaves")
    if not (body and origin and leaves) or tree.Parent == nil then
        return false
    end
    if leaves.Transparency > 0.5 then
        return false
    end
    local d = Vector3.new(body.Position.X - origin.Position.X, 0, body.Position.Z - origin.Position.Z)
    return d.Magnitude < 2
end

local function refreshTreeCache()
    table.clear(treeCache)
    for _, folderName in ipairs(TREE_FOLDERS) do
        local folder = TreesFolder:FindFirstChild(folderName)
        if folder then
            for _, m in ipairs(folder:GetChildren()) do
                if m:IsA("Model") and m:GetAttribute("_lumberjackTree") and m:FindFirstChild("Origin")
                    and m:FindFirstChild("Body") and not m:FindFirstChild("CollisionPart") then
                    table.insert(treeCache, m)
                end
            end
        end
    end
    local now = os.clock()
    for tree, untilT in pairs(fallen) do
        if untilT <= now or tree.Parent == nil then
            fallen[tree] = nil
        end
    end
    treeCacheTime = os.clock()
end

local function findTree(rootPos)
    if os.clock() - treeCacheTime > TREE_CACHE_TTL or #treeCache == 0 then
        refreshTreeCache()
    end
    local best, bestDist
    local now = os.clock()
    for _, tree in ipairs(treeCache) do
        if tree.Parent and not (fallen[tree] and fallen[tree] > now) and isStanding(tree) then
            local dist = (tree.Origin.Position - rootPos).Magnitude
            if not bestDist or dist < bestDist then
                best, bestDist = tree, dist
            end
        end
    end
    return best
end

-- Same ray the Hatchet module uses
local function rayHitsTree(root, tree)
    for i = -1, 1, 0.5 do
        local dir = (root.CFrame * CFrame.Angles(0, i * math.rad(10), 0)).LookVector * CHOP_RANGE
        local hit = workspace:FindPartOnRayWithWhitelist(Ray.new(root.Position, dir), { TreesFolder })
        if hit and (hit.Name == "Body" or hit.Name == "CollisionPart") and hit.Parent == tree then
            return true
        end
    end
    return false
end

local function groundPoint(x, z, refY, char)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { char, TreesFolder }
    local hit = workspace:Raycast(Vector3.new(x, refY + 30, z), Vector3.new(0, -80, 0), params)
    return hit and hit.Position or Vector3.new(x, refY, z)
end

local STALL_TIME, STALL_DIST = 0.8, 0.5
local walkAbort, walkProgress
local function makeStallCheck(root)
    local ref, refT = root.Position, os.clock()
    return function()
        local now = os.clock()
        if now - refT < STALL_TIME then
            return false
        end
        local p = root.Position
        local moved = (Vector3.new(p.X, 0, p.Z) - Vector3.new(ref.X, 0, ref.Z)).Magnitude
        ref, refT = p, now
        return moved < STALL_DIST
    end
end

local function moveToPoint(hum, pos, timeout, radius, root)
    root = root or hum.RootPart
    local stalled = makeStallCheck(root)
    if radius and root then
        local arrived = false
        local conn = hum.MoveToFinished:Connect(function(ok)
            if ok then
                arrived = true
            end
        end)
        hum:MoveTo(pos)
        local t0 = os.clock()
        local result = false
        while running and farming and os.clock() - t0 < timeout do
            local rp = root.Position
            if arrived or (Vector3.new(rp.X, 0, rp.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude <= radius then
                result = true
                break
            end
            if stalled() or (walkAbort and walkAbort()) then
                break
            end
            RunService.Heartbeat:Wait()
        end
        conn:Disconnect()
        return result
    end
    local finished, reached = false, false
    local conn = hum.MoveToFinished:Connect(function(ok)
        finished, reached = true, ok
    end)
    hum:MoveTo(pos)
    local t0 = os.clock()
    while not finished and running and farming and os.clock() - t0 < timeout do
        if (root and stalled()) or (walkAbort and walkAbort()) then
            break
        end
        task.wait(0.05)
    end
    conn:Disconnect()
    return reached
end

local function cutBlocked(params, a, b)
    local d = b - a
    if d.Magnitude < 0.05 then
        return false
    end
    local ok, hit = pcall(function()
        return workspace:Blockcast(CFrame.new(a + Vector3.new(0, 3.1, 0)), Vector3.new(2.4, 3.2, 2.4), d, params)
    end)
    return not ok or (hit ~= nil and hit.Instance.CanCollide)
end

local walkAgents
local walkPathOK
local function computePath(from, to, noJump, timeout)
    for _, cfg in ipairs(walkAgents or AGENT_TRIES) do
        if not (noJump and cfg.AgentCanJump) then
            local path = PathfindingService:CreatePath(cfg)
            local ok
            if timeout then
                -- (Janitor: a path request that hangs counts as no path after `timeout` s - seen live on mobile: the
                -- character stood ~2 min on "Walking to trash")
                local done = false
                task.spawn(function()
                    ok = pcall(function()
                        path:ComputeAsync(from, to)
                    end)
                    done = true
                end)
                local t0 = os.clock()
                while not done and os.clock() - t0 < timeout do
                    task.wait(0.05)
                end
                ok = done and ok
            else
                ok = pcall(function()
                    path:ComputeAsync(from, to)
                end)
            end
            if ok and path.Status == Enum.PathStatus.Success and (not walkPathOK or walkPathOK(path)) then
                return path
            end
            task.wait(0.1)
        end
    end
end

local function walkTo(target, strict)
    if walkProgress then
        walkProgress = os.clock()
    end
    for _ = 1, 3 do
        local _, hum, root = getChar()
        if not hum then
            return false
        end
        if (Vector3.new(root.Position.X, 0, root.Position.Z) - Vector3.new(target.X, 0, target.Z)).Magnitude < 2.5 then
            return true
        end
        -- strict == "jump" (Janitor): the path's end is checked like strict, but jumps are allowed (over / onto a chair,
        -- couch or ledge; seen live: from the lobby's outside walkway every way needed a jump, every mess was marked
        -- unreachable and it stood there on "No trash found")
        local planned = false
        if strict == "jump" then
            -- (Janitor) on toward the goal while the path is planned (planning on a phone took seconds: a stand before
            -- every mess, seen live) - only once planning takes over 1 s: seen live on PC, the straight line to the goal
            -- pointed west while the path's first waypoint was south (planned 0.5 s later), so the character turned and
            -- walked away, then flicked round onto the path
            task.delay(1, function()
                if not planned and running and farming then
                    hum:MoveTo(target)
                end
            end)
        end
        local path = computePath(root.Position, target, strict == true, strict == "jump" and 4 or nil)
        planned = true
        if not path then
            return false, "no path"
        end
        local blocked = false
        local wps = path:GetWaypoints()
        if strict then
            local last = wps[#wps]
            local jumps = false
            for _, w in ipairs(wps) do
                if w.Action == Enum.PathWaypointAction.Jump then
                    jumps = true
                    break
                end
            end
            if (jumps and strict ~= "jump") or not last
                or (Vector3.new(last.Position.X, 0, last.Position.Z) - Vector3.new(target.X, 0, target.Z)).Magnitude > 3
                or math.abs(last.Position.Y - target.Y) > 2.5 then
                return false, "no path"
            end
        end
        local castParams = RaycastParams.new()
        castParams.FilterType = Enum.RaycastFilterType.Exclude
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        castParams.FilterDescendantsInstances = ignore
        for i, wp in ipairs(wps) do
            if not (running and farming) then
                return false
            end
            if i > 1 then
                if wp.Action == Enum.PathWaypointAction.Jump then
                    hum.Jump = true
                    -- (the control script resets Jump every frame: the jump state is set directly)
                    if strict == "jump" and hum.FloorMaterial ~= Enum.Material.Air then
                        hum:ChangeState(Enum.HumanoidStateType.Jumping)
                    end
                end
                local radius
                local nextWp = wps[i + 1]
                if nextWp and wp.Action ~= Enum.PathWaypointAction.Jump and nextWp.Action ~= Enum.PathWaypointAction.Jump then
                    radius = 2
                    local a, b = wp.Position - wps[i - 1].Position, nextWp.Position - wp.Position
                    if a.Magnitude > 0.01 and b.Magnitude > 0.01 and a.Unit:Dot(b.Unit) < 0.85 then
                        radius = 1
                    elseif cutBlocked(castParams, wps[i - 1].Position, nextWp.Position) then
                        radius = 0.8
                    end
                end
                local reachedWp = moveToPoint(hum, wp.Position, 3, radius, root)
                if not reachedWp and strict == "jump" and running and farming and not (walkAbort and walkAbort()) then
                    -- held up by a chair / couch / ledge: a jump over or onto it toward the waypoint, then on - never at a
                    -- railing or on the stairs (the user: no climbing the stair railings)
                    local ahead = Vector3.new(wp.Position.X - root.Position.X, 0, wp.Position.Z - root.Position.Z)
                    local rail = false
                    if ahead.Magnitude > 0.1 then
                        local hit = workspace:Blockcast(CFrame.new(root.Position), Vector3.new(2, 4, 1), ahead.Unit * 3, castParams)
                        local under = workspace:Raycast(root.Position, Vector3.new(0, -6, 0), castParams)
                        local n1 = hit and hit.Instance.Name:lower() or ""
                        local n2 = under and under.Instance.Name:lower() or ""
                        rail = n1:find("railing") ~= nil or n1:find("stair") ~= nil or n2:find("stair") ~= nil
                    end
                    if not rail then
                        hum.Jump = true
                        if hum.FloorMaterial ~= Enum.Material.Air then
                            hum:ChangeState(Enum.HumanoidStateType.Jumping)
                        end
                        reachedWp = moveToPoint(hum, wp.Position, 2, radius, root)
                    end
                end
                if reachedWp then
                    if walkProgress then
                        walkProgress = os.clock()
                    end
                else
                    blocked = true
                    if walkAbort and walkAbort() then
                        return false, "gave up"
                    end
                    if running and farming then
                        local back = wps[i - 1].Position
                        hum:MoveTo(back)
                        local tb = os.clock()
                        while running and farming and os.clock() - tb < 0.4 do
                            local rp = root.Position
                            if (Vector3.new(rp.X, 0, rp.Z) - Vector3.new(back.X, 0, back.Z)).Magnitude <= 1.2 then
                                break
                            end
                            RunService.Heartbeat:Wait()
                        end
                    end
                    break
                end
            end
        end
        if not blocked then
            return true
        end
        task.wait(0.1)
    end
    return false, "blocked"
end

local function chopReady()
    local data = HotbarUI.EquipData
    return data and data.Name == "Hatchet" and data.Title == "I_Chop" and type(data.Function) == "function"
end

local function swing()
    if not chopReady() then
        task.wait(0.25)
        return false
    end
    if not chopSafe() then
        farming = false
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(false)
            end)
        end
        setStatus("Stopped: unsafe chop state")
        return false
    end
    local _, _, curRoot = getChar()
    if not curRoot or hatchetRootStale(curRoot) then
        task.wait(0.5)
        return false
    end
    local ok, err = pcall(HotbarUI.EquipData.Function)
    if not ok then
        if os.clock() - lastWarn > 10 then
            lastWarn = os.clock()
            warn("[Legit Farm Job] chop failed: " .. tostring(err))
        end
        task.wait(1)
        return false
    end
    task.wait(0.1 + math.random() * 0.25)
    return true
end

local function chopTree(tree)
    local startPos = tree.Body.Position
    for _ = 1, MAX_SWINGS do
        local _, hum, root = getChar()
        if not (hum and running and farming and isWorkingWoodcutter()) then
            return false
        end
        if fallen[tree] or not tree.Parent or (tree.Body.Position - startPos).Magnitude > 2 then
            return true
        end
        local tries = 0
        while not rayHitsTree(root, tree) and tries < 12 and running and farming do
            local target = Vector3.new(tree.Origin.Position.X, root.Position.Y, tree.Origin.Position.Z)
            hum:MoveTo(target)
            task.wait(0.15)
            tries += 1
        end
        hum:MoveTo(root.Position)
        if not rayHitsTree(root, tree) then
            return false
        end
        swing()
    end
    return false
end

-- Janitor - High School
local okIH, InteractionHandler = pcall(require, PlayerModules:WaitForChild("InteractionHandler"))
if not okIH then
    InteractionHandler = nil
end
local badTrash = {}
local interactRegistry

local function getInteractRegistry()
    if interactRegistry then
        return interactRegistry
    end
    if not (InteractionHandler and debug.getupvalues) then
        return nil
    end
    local ok, ups = pcall(debug.getupvalues, InteractionHandler.AddInteraction)
    if ok and type(ups) == "table" then
        for _, v in pairs(ups) do
            if type(v) == "table" and v ~= InteractionHandler then
                interactRegistry = v
                break
            end
        end
    end
    return interactRegistry
end

local function getCleanCallback(obj)
    local reg = getInteractRegistry()
    local entry = reg and reg[obj]
    local gens = entry and entry[1]
    local gen = type(gens) == "table" and gens[1]
    if type(gen) ~= "function" then
        return nil
    end
    local ok, text, _, cb = pcall(gen)
    if ok and text == "I_CleanUp" and type(cb) == "function" then
        return cb
    end
end

local function isVisibleTrash(obj)
    if obj:IsA("BasePart") and obj.Transparency < 1 then
        return true
    end
    for _, p in ipairs(obj:QueryDescendants("BasePart")) do
        if p.Transparency < 1 then
            return true
        end
    end
    for _, d in ipairs(obj:QueryDescendants("Decal")) do
        if d.Transparency < 0.95 then
            return true
        end
    end
    return false
end

local function getJanitorSpawns()
    local env = workspace:FindFirstChild("Environment")
    local loc = env and env:FindFirstChild("Locations")
    local area = loc and loc:FindFirstChild("SchoolArea")
    local school = area and area:FindFirstChild("School")
    return school and school:FindFirstChild("JanitorSpawns")
end

-- Order: one area at a time (first floor, second floor, outside); an area is left once the messes it had on arrival are
-- cleaned. Spawns: SchoolArea.School.JanitorSpawns; a spawn's floor is the floor under it. Nearest mess first.
local findTrash
do
local spawnArea = setmetatable({}, { __mode = "k" }) -- spawn -> 1 first floor, 2 second floor, 3 outside
local phase, round = 0, setmetatable({}, { __mode = "k" }) -- the area being cleaned, and its messes when it was started

local function areaOf(spawn)
    local a = spawnArea[spawn]
    if a then
        return a
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local ignore = { spawn.Parent }
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.Character then
            table.insert(ignore, plr.Character)
        end
    end
    params.FilterDescendantsInstances = ignore
    local p = spawn.Position
    local wall = spawn.Name == "WallSpawn"
    if not workspace:Raycast(wall and p or p + Vector3.new(0, 3, 0), Vector3.new(0, 80, 0), params) then
        a = 3
    else
        -- the floor under it (a wall spawn: the floor in front of the wall it is on)
        local floorY
        local n = Vector3.new(spawn.CFrame.UpVector.X, 0, spawn.CFrame.UpVector.Z)
        for _, off in ipairs(wall and n.Magnitude > 0.3 and { n.Unit * 3, -n.Unit * 3 } or { Vector3.zero }) do
            local h = workspace:Raycast(p + off + Vector3.new(0, 1, 0), Vector3.new(0, -30, 0), params)
            if h then
                floorY = h.Position.Y
                break
            end
        end
        local school = spawn.Parent.Parent
        local tp = school and school:FindFirstChild("WorkTeleport_SchoolJanitor")
        local baseY = tp and tp.Position.Y or 24
        a = (floorY or p.Y) < baseY + 8 and 1 or 2
    end
    spawnArea[spawn] = a
    return a
end

-- Doors and staying inside. Found live: the school's doors are School.Geometry.Doors (6, ObjectData.IsOpen, all closed);
-- a closed door is a wall for the path finder, so the kitchen was reached by going round outside (out of the school:
-- the shift ended) and messes behind a door (bathrooms) counted as unreachable. A PathfindingModifier (PassThrough) on a
-- door's solid parts (this client only) lets paths go through it; the door is opened with its own "I_Open" when the
-- character comes near it. A path to a mess inside is only taken when every waypoint has a roof over it (inside).
local helper = { mods = {} }
function helper.setup()
    if helper.doors then
        return
    end
    helper.doors = {}
    local spawns = getJanitorSpawns()
    local school = spawns and spawns.Parent
    local folder = school and school:FindFirstChild("Geometry") and school.Geometry:FindFirstChild("Doors")
    for _, d in ipairs(folder and folder:GetChildren() or {}) do
        local od = d:FindFirstChild("ObjectData")
        local isOpen = od and od:FindFirstChild("IsOpen")
        if isOpen then
            table.insert(helper.doors, { model = d, isOpen = isOpen })
            for _, p in ipairs(d:GetDescendants()) do
                if p:IsA("BasePart") and p.CanCollide then
                    local m = Instance.new("PathfindingModifier")
                    m.PassThrough = true
                    m.Parent = p
                    table.insert(helper.mods, m)
                end
            end
        end
    end
end
function helper.clear()
    for _, m in ipairs(helper.mods) do
        pcall(function()
            m:Destroy()
        end)
    end
    table.clear(helper.mods)
    helper.doors = nil
end
function helper.openNear(pos)
    if not helper.doors or os.clock() - (helper.lastOpen or 0) < 0.5 then
        return
    end
    for _, e in ipairs(helper.doors) do
        local dp = e.model:GetPivot().Position
        if not e.isOpen.Value and (Vector3.new(dp.X, 0, dp.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude < 7 and math.abs(dp.Y - pos.Y) < 8 then
            helper.lastOpen = os.clock()
            local ok, gens = pcall(function()
                return JobHandler.Shared.InteractionData:GetData(e.model, LocalPlayer, {})
            end)
            for _, gen in ipairs(ok and type(gens) == "table" and gens or {}) do
                if type(gen) == "function" then
                    local okG, text, _, f = pcall(gen)
                    if okG and text == "I_Open" and type(f) == "function" then
                        -- only the game's own closure (the door's callback lives in ReplicatedStorage.Modules)
                        local env = getfenv(f)
                        local src = env and env.script
                        local mods = ReplicatedStorage:FindFirstChild("Modules")
                        if DataService.FireServer == origFireServer and DataService.InvokeServer == origInvokeServer
                            and not (isexecutorclosure and isexecutorclosure(f)) and typeof(src) == "Instance"
                            and (src:IsDescendantOf(PlayerModules) or (mods and src:IsDescendantOf(mods))) then
                            pcall(f)
                            local t0 = os.clock()
                            while not e.isOpen.Value and os.clock() - t0 < 1.5 do
                                task.wait(0.05)
                            end
                        end
                        break
                    end
                end
            end
        end
    end
end
function helper.pathInside(path, needRoof)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local ignore = { getJanitorSpawns() }
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.Character then
            table.insert(ignore, plr.Character)
        end
    end
    params.FilterDescendantsInstances = ignore
    local op
    for _, wp in ipairs(path:GetWaypoints()) do
        if needRoof and not workspace:Raycast(wp.Position + Vector3.new(0, 3, 0), Vector3.new(0, 80, 0), params) then
            return false -- (no roof: outside the school)
        end
        -- a jump onto / over a railing (the stairs' railings) is no way to go (the user: never climb the railings)
        if wp.Action == Enum.PathWaypointAction.Jump then
            if not op then
                op = OverlapParams.new()
                op.FilterType = Enum.RaycastFilterType.Exclude
                op.FilterDescendantsInstances = ignore
            end
            for _, p in ipairs(workspace:GetPartBoundsInRadius(wp.Position, 4, op)) do
                if p.Name:lower():find("railing") then
                    return false
                end
            end
        end
    end
    return true
end

function findTrash(rootPos, reset)
    -- reset (Auto Farm turned off): the next start begins again from the first floor (seen live: it went on with the
    -- second floor's round from before and cleaned there first while the first floor had messes)
    if reset == "helper" then
        helper.areaOf = areaOf
        return helper
    end
    if reset then
        phase = 0
        table.clear(round)
        helper.clear()
        if helper.autoJumpWas ~= nil then
            local char = LocalPlayer.Character
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            if hum then
                hum.AutoJumpEnabled = helper.autoJumpWas
            end
            helper.autoJumpWas = nil
        end
        return nil
    end
    local spawns = getJanitorSpawns()
    if not spawns then
        return nil
    end
    local now = os.clock()
    for o, untilT in pairs(badTrash) do
        if untilT <= now or o.Parent == nil then
            badTrash[o] = nil
        end
    end
    local found = { {}, {}, {} } -- per area: { { obj, spawn, score } }
    -- messes skipped for a while (a walk to them failed) are only left out while another mess is there: with nothing
    -- else left they are tried again in the same floor order, so it only waits when no floor has a mess (seen live: walks
    -- to second floor messes failed from the first floor - "Can't reach trash" on the stairs - each skipped for 120-300 s,
    -- and it stood on the first floor on "No trash found, waiting" with the second floor's messes still there)
    local skipped = { {}, {}, {} }
    for _, spawn in ipairs(spawns:GetChildren()) do
        local obj = spawn:FindFirstChild("Object")
        if obj and obj.Parent == spawn and getCleanCallback(obj) and isVisibleTrash(obj) then
            local pos = obj:GetPivot().Position
            local score = (Vector3.new(pos.X, 0, pos.Z) - Vector3.new(rootPos.X, 0, rootPos.Z)).Magnitude
                + math.abs(pos.Y - rootPos.Y) * 2
            local list = (badTrash[obj] and badTrash[obj] > now) and skipped or found
            table.insert(list[areaOf(spawn)], { obj, spawn, score })
        end
    end
    if #found[1] + #found[2] + #found[3] == 0 then
        found = skipped
    end
    local function nearestOf(list, onlyRound)
        local b
        for _, e in ipairs(list) do
            if (not onlyRound or round[e[1]]) and (not b or e[3] < b[3]) then
                b = e
            end
        end
        return b
    end
    -- the area being cleaned is not left while it has any mess (the user: every mess on the first floor - the floor the
    -- janitor room is on, where the job teleport puts the character - bathrooms included, before going upstairs; seen
    -- live with the old "messes it had when started" round: it went upstairs with 3-7 new first floor messes waiting)
    local b = phase > 0 and nearestOf(found[phase], false)
    if b then
        return b[1], b[2]
    end
    -- that area is clean: the next area in the order (first floor, second floor, outside) that has a mess, starting from
    -- the one after this (the first time: the first floor)
    for k = 1, 3 do
        local a = phase == 0 and k or (phase - 1 + k) % 3 + 1
        if #found[a] > 0 then
            phase = a
            table.clear(round)
            for _, e in ipairs(found[a]) do
                round[e[1]] = true
            end
            b = nearestOf(found[a], false)
            return b[1], b[2]
        end
    end
    return nil
end
end

local function floorBelow(x, y, z, ignore)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = ignore
    local hit = workspace:Raycast(Vector3.new(x, y + 1, z), Vector3.new(0, -14, 0), params)
    return hit and hit.Position
end

local function trashStandPoints(spawn, obj, char, rootPos)
    local ignore = { char, obj }
    local pos = obj:GetPivot().Position
    local out = {}
    local function add(x, y, z)
        local floor = floorBelow(x, y, z, ignore)
        if floor then
            table.insert(out, floor)
        end
    end
    local away = Vector3.new(rootPos.X - pos.X, 0, rootPos.Z - pos.Z)
    away = away.Magnitude > 0.1 and away.Unit or Vector3.new(0, 0, 1)
    if spawn.Name == "WallSpawn" then
        local part = obj.PrimaryPart or spawn
        local n = part.CFrame.UpVector
        n = Vector3.new(n.X, 0, n.Z)
        if n.Magnitude > 0.3 then
            n = n.Unit
            local first, second = n, -n
            if first:Dot(away) < 0 then
                first, second = second, first
            end
            add(pos.X + first.X * 3, pos.Y, pos.Z + first.Z * 3)
            add(pos.X + second.X * 3, pos.Y, pos.Z + second.Z * 3)
        end
        add(pos.X + away.X * 3, pos.Y, pos.Z + away.Z * 3)
    else
        add(pos.X + away.X * 2.5, pos.Y + 3, pos.Z + away.Z * 2.5)
        add(pos.X, pos.Y + 3, pos.Z)
    end
    return out
end

local function cleanSafe(cb)
    if DataService.FireServer ~= origFireServer or DataService.InvokeServer ~= origInvokeServer then
        return false
    end
    if isexecutorclosure and isexecutorclosure(cb) then
        return false
    end
    local env = getfenv(cb)
    local src = env and env.script
    return typeof(src) == "Instance" and src.Parent ~= nil and src:IsDescendantOf(PlayerModules)
end

local function cleanObject(obj)
    local cb = getCleanCallback(obj)
    if not cb then
        return false
    end
    if not cleanSafe(cb) then
        farming = false
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(false)
            end)
        end
        setStatus("Stopped: unsafe clean state")
        return false
    end
    pcall(cb)
    local t0 = os.clock()
    local nextCheck = t0 + 0.6
    while obj.Parent and running and farming and os.clock() - t0 < 12 do
        RunService.Heartbeat:Wait()
        local now = os.clock()
        if now >= nextCheck then
            nextCheck = now + 0.1
            if obj.Parent and getCleanCallback(obj) then
                break
            end
        end
    end
    return obj.Parent == nil
end

local function janitorStep()
    if not farming then
        task.wait(0.3)
        return
    end
    if not isWorkingJob(JANITOR_ID) then
        setStatus("Start the Janitor job first")
        task.wait(1)
        return
    end
    local char, hum, root = getChar()
    if not hum then
        setStatus("Waiting for character")
        task.wait(1)
        return
    end
    -- the phone's auto-jump off while cleaning (seen live on mobile: AutoJumpEnabled on, it jumped at the stairs'
    -- railings when walking into them); the walk's own jumps (over a chair / couch) set the jump state directly
    local H0 = findTrash(nil, "helper")
    if H0.autoJumpWas == nil then
        H0.autoJumpWas = hum.AutoJumpEnabled
    end
    hum.AutoJumpEnabled = false
    local obj, spawn = findTrash(root.Position)
    if not obj then
        setStatus("No trash found, waiting")
        task.wait(2)
        return
    end
    setStatus("Walking to trash")
    local reached, gaveUp = false, false
    local tStart = os.clock()
    walkProgress = tStart
    -- doors opened on the way; a mess inside is only walked to inside the school (see findTrash's helper)
    local H = findTrash(nil, "helper")
    H.setup()
    local inside = H.areaOf(spawn) ~= 3
    walkPathOK = function(p)
        return H.pathInside(p, inside)
    end
    walkAbort = function()
        local _, _, r = getChar()
        if r then
            H.openNear(r.Position)
        end
        local now = os.clock()
        return now - walkProgress > 5 or now - tStart > 60
    end
    for _, stand in ipairs(trashStandPoints(spawn, obj, char, root.Position)) do
        if not (running and farming) then
            walkAbort, walkProgress, walkPathOK = nil, nil, nil
            return
        end
        local ok, why = walkTo(stand, "jump")
        if ok then
            reached = true
            break
        end
        if why == "gave up" or walkAbort() then
            gaveUp = true
            break
        end
    end
    walkAbort, walkProgress, walkPathOK = nil, nil, nil
    if not (running and farming) then
        return
    end
    if not reached or not obj.Parent then
        badTrash[obj] = os.clock() + (gaveUp and 120 or 300)
        setStatus("Can't reach trash, trying another")
        local _, h2, r2 = getChar()
        if h2 and r2 then
            h2:MoveTo(r2.Position) -- stop where it is
        end
        task.wait(0.2)
        return
    end
    setStatus("Cleaning trash")
    if not cleanObject(obj) and obj.Parent then
        badTrash[obj] = os.clock() + 120 -- server refused / not cleanable
    end
    task.wait(0.1 + math.random() * 0.25)
end

-- Taxi Driver
local TAXI_CRUISE = 48
local TAXI_DECEL = 14
local taxiTask, taxiSerial, taxiSlowUntil = nil, 0, 0
local badTaxi = {}
local taxiCrumbs = {}
local taxiBadShortcut = {} -- 12-stud cell of a shortcut's end point -> true after a shortcut to there went wrong

local taxiAux = {
    ground = setmetatable({}, { __mode = "k" }),
    soft = setmetatable({}, { __mode = "k" }),
    pass = setmetatable({}, { __mode = "k" }),
}
local function taxiGroundLike(i)
    local c = taxiAux.ground[i]
    if c ~= nil then
        return c
    end
    if not taxiAux.rn or not taxiAux.rn.Parent then
        local env = workspace:FindFirstChild("Environment")
        taxiAux.rn = env and env:FindFirstChild("RoadsNetwork")
    end
    local v = i:IsA("Terrain") or i.Name == "RoadSurface"
    if not v and taxiAux.rn ~= nil and i:IsDescendantOf(taxiAux.rn) then
        local n1, n2 = i.Name:lower(), (i.Parent and i.Parent.Name or ""):lower()
        v = true
        for _, k in ipairs({ "bollard", "sign", "barrier", "beam" }) do
            if n1:find(k, 1, true) or n2:find(k, 1, true) then
                v = false
                break
            end
        end
    end
    taxiAux.ground[i] = v
    return v
end
local function taxiPass(i)
    local c = taxiAux.pass[i]
    if c ~= nil then
        return c
    end
    local v = false
    if i:IsA("BasePart") and not taxiGroundLike(i) then
        v = true
    end
    taxiAux.pass[i] = v
    return v
end
local function taxiSoft(i)
    local c = taxiAux.soft[i]
    if c ~= nil then
        return c
    end
    local v = false
    if i:IsA("BasePart") and not taxiGroundLike(i) then
        local living = false
        local cur = i.Parent
        while cur and cur ~= workspace do
            if cur:FindFirstChildOfClass("Humanoid") or cur:GetAttribute("VehicleSource") then
                living = true
                break
            end
            cur = cur.Parent
        end
        local cf, s = i.CFrame, i.Size
        local ex = math.abs(cf.RightVector.X) * s.X + math.abs(cf.UpVector.X) * s.Y + math.abs(cf.LookVector.X) * s.Z
        local ez = math.abs(cf.RightVector.Z) * s.X + math.abs(cf.UpVector.Z) * s.Y + math.abs(cf.LookVector.Z) * s.Z
        v = not living and math.max(ex, ez) <= 14
        if v then
            local env = workspace:FindFirstChild("Environment")
            local loc = env and env:FindFirstChild("Locations")
            local plots = workspace:FindFirstChild("Plots")
            v = not ((loc and i:IsDescendantOf(loc)) or (plots and i:IsDescendantOf(plots)))
        end
    end
    taxiAux.soft[i] = v
    return v
end
local controlsObj, overrideOn, moveVec = nil, false, Vector3.zero

local function flat(v)
    return Vector3.new(v.X, 0, v.Z)
end

local function installDriveInput()
    if not controlsObj then
        local ok, c = pcall(function()
            return require(LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule")):GetControls()
        end)
        if not (ok and c) then
            return false
        end
        controlsObj = c
    end
    if not overrideOn then
        controlsObj.GetMoveVector = function()
            local v = moveVec
            return { unit = v, X = v.X, Y = v.Y, Z = v.Z, Magnitude = v.Magnitude }
        end
        overrideOn = true
    end
    return true
end

local kinState
local function kinOn(model, pp)
    if kinState then
        return
    end
    local st = { vfs = {}, tqs = {}, cc = {} }
    st.bg = pp:FindFirstChildOfClass("BodyGyro")
    st.bv = pp:FindFirstChildOfClass("BodyVelocity")
    if st.bg then
        st.bgP = st.bg.P
        st.bg.P = 0
    end
    if st.bv then
        st.bvP = st.bv.P
        st.bv.P = 0
    end
    for _, d in ipairs(model:GetDescendants()) do
        if d:IsA("VectorForce") and d.Enabled then
            d.Enabled = false
            table.insert(st.vfs, d)
        elseif d:IsA("Torque") and d.Enabled then
            d.Enabled = false
            table.insert(st.tqs, d)
        end
    end
    kinState = st
end

local function kinOff()
    local st = kinState
    kinState = nil
    if not st then
        return
    end
    pcall(function()
        if st.bg and st.bgP then
            st.bg.P = st.bgP
        end
        if st.bv and st.bvP then
            st.bv.P = st.bvP
        end
        for _, d in ipairs(st.vfs) do
            d.Enabled = true
        end
        for _, d in ipairs(st.tqs) do
            d.Enabled = true
        end
    end)
end
local NC = { parts = {}, conns = {}, model = nil, time = 0, carOk = false }
-- Player dropdowns: every row shows the player's profile picture before "DisplayName (@username)" (the same 26 x 26
-- headshot the roommate and automatic-doors lists use). The picture is added to each row as Rayfield makes it (its
-- List's ChildAdded), so a Refresh of the list gets them back with no extra pass; the picture link is cached per
-- user, and offline players' ids / display names are looked up once and kept for the session.
NC.headshots, NC.userInfo = {}, {}
function NC.headshot(userId)
    local s = NC.headshots[userId]
    if not s then
        s = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(userId) .. "&w=150&h=150"
        NC.headshots[userId] = s
    end
    return s
end
-- user id and display name of a user by name (in the server: right away; else looked up once in the background, then
-- onDone() is called)
function NC.userByName(name, onDone)
    local plr = Players:FindFirstChild(name)
    if plr and plr:IsA("Player") then
        return plr.UserId, plr.DisplayName
    end
    local e = NC.userInfo[name]
    if e then
        return e.id, e.display
    end
    NC.userInfo[name] = { pending = true }
    task.spawn(function()
        local id, display
        pcall(function()
            id = Players:GetUserIdFromNameAsync(name)
            local info = game:GetService("UserService"):GetUserInfosByUserIdsAsync({ id })
            display = info and info[1] and info[1].DisplayName
        end)
        NC.userInfo[name] = { id = id, display = display or name }
        if onDone then
            pcall(onDone)
        end
    end)
    return nil, nil
end
function NC.playerDropdownIcons(pageName, dropdownName, iconOf)
    task.defer(function()
        pcall(function()
            local rf
            for _, root in ipairs({ gethui and gethui() or game:GetService("CoreGui"), game:GetService("CoreGui") }) do
                rf = rf or root:FindFirstChild("Rayfield")
            end
            local page = rf and rf.Main.Elements:FindFirstChild(pageName)
            local frame = page and page:FindFirstChild(dropdownName)
            local list = frame and frame:FindFirstChild("List")
            if not list then
                return
            end
            local function decorate(row)
                if not (row:IsA("Frame") and row.Name ~= "Template" and row.Name ~= "Placeholder") or row:FindFirstChild("RowIcon") then
                    return
                end
                local title = row:FindFirstChild("Title")
                local image = title and iconOf(row.Name)
                if image then
                    local img = Instance.new("ImageLabel")
                    img.Name = "RowIcon"
                    img.BackgroundTransparency = 1
                    img.Image = image
                    img.Size = UDim2.fromOffset(26, 26)
                    img.AnchorPoint = Vector2.new(0, 0.5)
                    img.Position = UDim2.new(0, 10, 0.5, 0)
                    img.Parent = row
                    title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 34, title.Position.Y.Scale, title.Position.Y.Offset)
                    title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 34, title.Size.Y.Scale, title.Size.Y.Offset)
                end
            end
            for _, row in ipairs(list:GetChildren()) do
                decorate(row)
            end
            -- (goes with the list: destroyed with the window)
            list.ChildAdded:Connect(function(row)
                task.defer(function()
                    pcall(decorate, row)
                end)
            end)
        end)
    end)
end
function NC.hook(d)
    if NC.conns[d] or not d:IsA("BasePart") then
        return
    end
    if d.CanCollide then
        NC.parts[d] = true
        d.CanCollide = false
    end
    NC.conns[d] = d:GetPropertyChangedSignal("CanCollide"):Connect(function()
        if d.CanCollide and NC.model and farming then
            NC.parts[d] = true
            d.CanCollide = false
        end
    end)
end
function NC.on(model)
    if NC.model ~= model then
        NC.off()
        NC.model = model
        NC.addConn = model.DescendantAdded:Connect(function(d)
            if farming then
                NC.hook(d)
            end
        end)
    end
    if os.clock() - NC.time < 2 then
        return
    end
    NC.time = os.clock()
    for _, d in ipairs(model:GetDescendants()) do
        NC.hook(d)
    end
end
function NC.off()
    for _, c in pairs(NC.conns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    table.clear(NC.conns)
    if NC.addConn then
        pcall(function()
            NC.addConn:Disconnect()
        end)
        NC.addConn = nil
    end
    NC.model = nil
    NC.time = 0
    for d in pairs(NC.parts) do
        pcall(function()
            d.CanCollide = true -- collisions back exactly as they were
        end)
    end
    table.clear(NC.parts)
end
local function releaseDrive()
    kinOff()
    if not farming or not NC.carOk then
        NC.off()
    end
    moveVec = Vector3.zero
    if overrideOn and controlsObj then
        controlsObj.GetMoveVector = nil
    end
    overrideOn = false
end

local function getTaxiVehicle()
    local char = LocalPlayer.Character
    if not char then
        return nil
    end
    local ok, weld = pcall(function()
        return JobHandler.Shared.AttachService:GetAttachWeld(char)
    end)
    if not (ok and weld and weld.Part1) then
        return nil
    end
    local model = weld.Part1.Parent
    if model and model:GetAttribute("VehicleSource") == "TaxiJob" and model.PrimaryPart then
        return model, model.PrimaryPart
    end
end

local function scrapeTaxiTask()
    local ok, found = pcall(function()
        for _, c in ipairs(getconnections(RunService.Heartbeat)) do
            local f = c.Function
            if f and islclosure(f) and not isexecutorclosure(f) then
                local env = getfenv(f)
                if env and env.script and tostring(env.script) == "TaxiJob" then
                    for _, v in pairs(debug.getupvalues(f)) do
                        if type(v) == "table" and type(v.Path) == "table" and typeof(v.SpotCF) == "CFrame" then
                            return v
                        end
                    end
                end
            end
        end
    end)
    return ok and found or nil
end

local function currentTaxiTask()
    if taxiTask then
        return taxiTask
    end
    local t = scrapeTaxiTask()
    if t then
        taxiTask = t
        return t
    end
    local zone = workspace:FindFirstChild("TaxiZone")
    local box = zone and zone:FindFirstChild("Box")
    if box then
        return { Path = {}, SpotCF = CFrame.new(box.Position), IsPickup = true }
    end
end

local function closestOnSeg(a, b, p)
    local ab = b - a
    local l2 = ab:Dot(ab)
    if l2 < 1e-6 then
        return a, 0
    end
    local t = math.clamp((p - a):Dot(ab) / l2, 0, 1)
    return a + ab * t, t
end

-- Roads
-- road surface test: live, the deck of the Sunset Point Lift Bridge is SmoothPlastic "Grate" parts inside a
-- BridgeDeck.RoadSurface model, so the river crossing never counted as road and the route went straight over the water
function NC.isRoad(h)
    local i = h.Instance
    return i.Name == "RoadSurface" or h.Material == Enum.Material.Asphalt
        or (i.Parent ~= nil and i.Parent.Name == "RoadSurface")
end
local ROAD_STEP = 6
local function roadCell(cache, gx, gz, y0, params)
    local key = gx * 65536 + gz
    local c = cache[key]
    if c == nil then
        local h = workspace:Raycast(Vector3.new(gx * ROAD_STEP, y0 + 10, gz * ROAD_STEP), Vector3.new(0, -30, 0), params)
        c = h ~= nil and NC.isRoad(h)
        cache[key] = c
    end
    return c
end

local function cellOf(v)
    return math.floor(v.X / ROAD_STEP + 0.5), math.floor(v.Z / ROAD_STEP + 0.5)
end

local function segmentOnRoad(cache, a, b, y0, params)
    local d = (b - a).Magnitude
    local n = math.max(1, math.ceil(d / 3))
    for i = 0, n do
        local p = a:Lerp(b, i / n)
        local gx, gz = cellOf(p)
        if not roadCell(cache, gx, gz, y0, params) then
            return false
        end
    end
    return true
end

local function nearestRoadCell(cache, gx, gz, y0, params, maxR)
    for r = 0, maxR do
        local best, bd
        for dx = -r, r do
            for dz = -r, r do
                if math.max(math.abs(dx), math.abs(dz)) == r and roadCell(cache, gx + dx, gz + dz, y0, params) then
                    local d = dx * dx + dz * dz
                    if not bd or d < bd then
                        best, bd = { gx + dx, gz + dz }, d
                    end
                end
            end
        end
        if best then
            return best[1], best[2]
        end
    end
end

-- road-only polyline from `from` to `to` (both flat), or nil
local function roadConnector(from, to, y0, params, maxExpansions)
    local cache = {}
    if segmentOnRoad(cache, from, to, y0, params) then
        return { from, to }
    end
    local fx, fz = cellOf(from)
    local tx, tz = cellOf(to)
    local sx, sz = nearestRoadCell(cache, fx, fz, y0, params, 6)
    local ex, ez = nearestRoadCell(cache, tx, tz, y0, params, 6)
    if not sx or not ex then
        return nil
    end
    local minX, maxX = math.min(sx, ex) - 14, math.max(sx, ex) + 14
    local minZ, maxZ = math.min(sz, ez) - 14, math.max(sz, ez) + 14
    local heap = {}
    local function push(item)
        heap[#heap + 1] = item
        local i = #heap
        while i > 1 do
            local p = i // 2
            if heap[p][1] > heap[i][1] then
                heap[p], heap[i] = heap[i], heap[p]
                i = p
            else
                break
            end
        end
    end
    local function pop()
        local top = heap[1]
        local last = table.remove(heap)
        if #heap > 0 then
            heap[1] = last
            local i = 1
            while true do
                local l, r, m = i * 2, i * 2 + 1, i
                if l <= #heap and heap[l][1] < heap[m][1] then
                    m = l
                end
                if r <= #heap and heap[r][1] < heap[m][1] then
                    m = r
                end
                if m == i then
                    break
                end
                heap[m], heap[i] = heap[i], heap[m]
                i = m
            end
        end
        return top
    end
    local startKey, goalKey = sx * 65536 + sz, ex * 65536 + ez
    local gScore, came, coord = { [startKey] = 0 }, {}, { [startKey] = { sx, sz } }
    push({ math.abs(sx - ex) + math.abs(sz - ez), startKey })
    local expansions, found = 0, false
    while #heap > 0 and expansions < (maxExpansions or 2200) do
        local item = pop()
        local key = item[2]
        if key == goalKey then
            found = true
            break
        end
        expansions += 1
        if expansions % 120 == 0 then
            RunService.Heartbeat:Wait()
        end
        local cx, cz = coord[key][1], coord[key][2]
        for dx = -1, 1 do
            for dz = -1, 1 do
                if dx ~= 0 or dz ~= 0 then
                    local nx, nz = cx + dx, cz + dz
                    if nx >= minX and nx <= maxX and nz >= minZ and nz <= maxZ and roadCell(cache, nx, nz, y0, params) then
                        local step = (dx ~= 0 and dz ~= 0) and 1.414 or 1
                        local edge = 0
                        if not roadCell(cache, nx + 1, nz, y0, params) then edge += 1 end
                        if not roadCell(cache, nx - 1, nz, y0, params) then edge += 1 end
                        if not roadCell(cache, nx, nz + 1, y0, params) then edge += 1 end
                        if not roadCell(cache, nx, nz - 1, y0, params) then edge += 1 end
                        local ng = gScore[key] + step + edge * 1.2
                        local nkey = nx * 65536 + nz
                        if not gScore[nkey] or ng < gScore[nkey] then
                            gScore[nkey] = ng
                            came[nkey] = key
                            coord[nkey] = { nx, nz }
                            push({ ng + math.abs(nx - ex) + math.abs(nz - ez), nkey })
                        end
                    end
                end
            end
        end
    end
    if not found then
        return nil
    end
    local cells = {}
    local k = goalKey
    while k do
        table.insert(cells, 1, Vector3.new(coord[k][1] * ROAD_STEP, 0, coord[k][2] * ROAD_STEP))
        k = came[k]
    end
    local pts = { from }
    local i = 1
    while i < #cells do
        local j = #cells
        while j > i + 1 and not segmentOnRoad(cache, pts[#pts], cells[j], y0, params) do
            j -= 1
        end
        table.insert(pts, cells[j])
        i = j
    end
    table.insert(pts, to)
    return pts
end

local function buildRoute(task, carPos, y0, params)
    local zone = flat(task.SpotCF.Position)
    local pts, ys = {}, {}
    for _, p in ipairs(task.Path or {}) do
        table.insert(pts, flat(p))
        table.insert(ys, p.Y)
    end
    local route, rys = {}, {}
    if #pts >= 2 then
        local bestI, bestD, bestP = 1, math.huge, pts[1]
        for i = 1, #pts - 1 do
            local cp = closestOnSeg(pts[i], pts[i + 1], zone)
            local d = (cp - zone).Magnitude
            if d < bestD then
                bestI, bestD, bestP = i, d, cp
            end
        end
        for i = 1, bestI do
            table.insert(route, pts[i])
            table.insert(rys, ys[i])
        end
        table.insert(route, bestP)
        table.insert(rys, ys[bestI])
    elseif #pts == 1 then
        table.insert(route, pts[1])
        table.insert(rys, ys[1])
    end
    if #route == 0 or (route[#route] - zone).Magnitude > 2 then
        table.insert(route, zone)
        table.insert(rys, task.SpotCF.Position.Y)
    end
    local car = flat(carPos)
    local off, seg, proj = math.huge, 1, route[1]
    local onLevel = false
    for i = 1, #route - 1 do
        if math.min(math.abs(rys[i] - y0), math.abs(rys[i + 1] - y0)) <= 30 then
            local cp = closestOnSeg(route[i], route[i + 1], car)
            local d = (cp - car).Magnitude
            if d < off then
                off, seg, proj, onLevel = d, i, cp, true
            end
        end
    end
    if not onLevel then
        off, seg, proj = math.huge, 0, route[1]
    end
    if #route >= 2 and onLevel then
        local trimmed = { proj }
        for i = seg + 1, #route do
            table.insert(trimmed, route[i])
        end
        route = trimmed
    end
    if off > 12 and (route[1] - car).Magnitude > 12 then
        local conn = roadConnector(car, route[1], y0, params)
        if conn then
            local joined = {}
            for _, p in ipairs(conn) do
                table.insert(joined, p)
            end
            for i = 2, #route do
                table.insert(joined, route[i])
            end
            route = joined
        end
    end
    if off > 12 and (route[1] - car).Magnitude > 4 then
        table.insert(route, 1, car)
    end
    if #route < 2 then
        table.insert(route, zone + Vector3.new(0.5, 0, 0.5))
    end
    local function length(r)
        local l = 0
        for i = 1, #r - 1 do
            l += (r[i + 1] - r[i]).Magnitude
        end
        return l
    end
    local len = length(route)
    local pending
    if len > (zone - car).Magnitude * 1.15 + 20 then
        pending = function()
            local own = roadConnector(car, zone, y0, params, 6000)
            if own and length(own) < len * 0.9 then
                return own
            end
        end
    end
    return route, pending
end

local function nearestSegment(route, p)
    local bestI, bestD = 1, math.huge
    for i = 1, #route - 1 do
        local cp = closestOnSeg(route[i], route[i + 1], p)
        local d = (cp - p).Magnitude
        if d < bestD then
            bestI, bestD = i, d
        end
    end
    return bestI
end
local function routeAim(route, idx, pos, dist)
    while idx < #route - 1 do
        local _, t = closestOnSeg(route[idx], route[idx + 1], pos)
        if t >= 0.999 or (route[idx + 1] - pos).Magnitude < 5 then
            idx += 1
        else
            break
        end
    end
    local proj = closestOnSeg(route[idx], route[idx + 1], pos)
    local remain, cur, i = dist, proj, idx
    while true do
        local nxt = route[i + 1]
        local d = (nxt - cur).Magnitude
        if d >= remain or i >= #route - 1 then
            local dir = d > 1e-3 and (nxt - cur).Unit or Vector3.zero
            return cur + dir * math.min(remain, d), idx, proj
        end
        remain -= d
        cur = nxt
        i += 1
    end
end

local function cornerSpeed(ang)
    return TAXI_CRUISE
end
local function routeSpeedLimit(route, idx, proj)
    local limit, acc, cur = TAXI_CRUISE, 0, proj
    for i = idx + 1, #route do
        acc += (route[i] - cur).Magnitude
        cur = route[i]
        if acc > 170 then
            break
        end
        local vc
        if i == #route then
            vc = 5
        else
            local a, b = route[i] - route[i - 1], route[i + 1] - route[i]
            if a.Magnitude > 0.1 and b.Magnitude > 0.1 then
                vc = cornerSpeed(math.acos(math.clamp(a.Unit:Dot(b.Unit), -1, 1)))
            end
        end
        if vc then
            limit = math.min(limit, math.sqrt(vc * vc + 2 * TAXI_DECEL * acc))
        end
    end
    return limit
end

local function inTaxiZone(point, margin)
    local zone = workspace:FindFirstChild("TaxiZone")
    local box = zone and zone:FindFirstChild("Box")
    if not box then
        return false
    end
    local rel = box.CFrame:PointToObjectSpace(point)
    local half = box.Size / 2
    margin = margin or 0
    return math.abs(rel.X) <= half.X - margin and math.abs(rel.Y) <= half.Y + 3 and math.abs(rel.Z) <= half.Z - margin
end

-- the game's rivers and lakes are Terrain water (live: surface y=-11 over a sand bed at y=-24); the ground rays
-- ignore water, so water is looked for with its own ray that does see it
-- (kept on NC: the main chunk is at Luau's 200 local limit)
NC.waterParams = RaycastParams.new()
NC.waterParams.FilterType = Enum.RaycastFilterType.Exclude
NC.waterParams.IgnoreWater = false
-- height of the real ground (terrain / road network) at p, looking through everything the car drives through
-- (live: the leaves of a tree, y=51 over flat ground at y=29, were read as a mountain and the car stood still)
function NC.groundY(p, yTop, ignore)
    local gp = RaycastParams.new()
    gp.FilterType = Enum.RaycastFilterType.Exclude
    gp.IgnoreWater = true
    local list = table.clone(ignore)
    for _ = 1, 8 do
        gp.FilterDescendantsInstances = list
        local h = workspace:Raycast(Vector3.new(p.X, yTop + 60, p.Z), Vector3.new(0, -200, 0), gp)
        if not h then
            return nil
        end
        if h.Instance:IsA("Terrain") or taxiGroundLike(h.Instance) then
            return h.Position.Y, h
        end
        table.insert(list, h.Instance)
    end
end

function NC.waterAt(p, yTop, ignore)
    NC.waterParams.FilterDescendantsInstances = ignore or { LocalPlayer.Character, workspace:FindFirstChild("MouseIgnore") }
    local h = workspace:Raycast(Vector3.new(p.X, yTop + 40, p.Z), Vector3.new(0, -160, 0), NC.waterParams)
    return h ~= nil and h.Material == Enum.Material.Water
end

local function groundHit(p, yRef, params)
    local base = params.FilterDescendantsInstances
    local list
    local result
    for _ = 1, 6 do
        local h = workspace:Raycast(Vector3.new(p.X, yRef + 4, p.Z), Vector3.new(0, -14, 0), params)
        if not h then
            break
        end
        local i = h.Instance
        if i.CanCollide and i.Transparency < 0.95 and (h.Position.Y <= yRef - 2.9 or taxiGroundLike(i)) then
            result = h
            break
        end
        list = list or table.clone(base)
        table.insert(list, i)
        params.FilterDescendantsInstances = list
    end
    params.FilterDescendantsInstances = base
    return result
end

local function castBox(cf, size, vec, params, wide)
    local base = params.FilterDescendantsInstances
    local list
    local result
    for _ = 1, 6 do
        local ok, hit = pcall(function()
            return workspace:Blockcast(cf, size, vec, params)
        end)
        if not ok or not hit then
            break
        end
        if hit.Normal.Y > 0.92 or taxiSoft(hit.Instance) or (wide and taxiPass(hit.Instance)) then
            list = list or table.clone(base)
            table.insert(list, hit.Instance)
            params.FilterDescendantsInstances = list
        else
            result = hit
            break
        end
    end
    params.FilterDescendantsInstances = base
    return result
end
local function sweepAlong(startPos, d, maxDist, size, params, baseY, rel)
    local flatD = Vector3.new(d.X, 0, d.Z)
    if flatD.Magnitude < 0.01 then
        return nil
    end
    flatD = flatD.Unit
    local prevY = baseY
    local travelled = 0
    while travelled < maxDist do
        local seg = math.min(14, maxDist - travelled)
        local p1 = startPos + flatD * (travelled + seg)
        local g = groundHit(Vector3.new(p1.X, prevY + rel, p1.Z), prevY + rel, params)
        local y1 = g and g.Position.Y or prevY
        local c0 = Vector3.new(startPos.X + flatD.X * travelled, prevY + rel, startPos.Z + flatD.Z * travelled)
        local c1 = Vector3.new(p1.X, y1 + rel, p1.Z)
        local v = c1 - c0
        local hit = castBox(CFrame.lookAt(c0, c0 + v), size, v, params, true)
        if hit then
            return travelled + hit.Distance, hit
        end
        travelled += seg
        prevY = y1
    end
    return nil
end

local function boxHeight(cf, params)
    local g = groundHit(cf.Position, cf.Position.Y, params)
    return (cf.Position.Y - (g and g.Position.Y or (cf.Position.Y - 3.6))) - 0.8
end

local function clearance(pp, forward, maxDist, params)
    local cf = pp.CFrame
    local dirV = forward and cf.LookVector or -cf.LookVector
    local start = cf.Position + dirV * (pp.Size.Z / 2 - 0.5)
    local below = groundHit(start, start.Y, params)
    local baseY = below and below.Position.Y or (start.Y - 3.6)
    local dist, hit = sweepAlong(start, dirV, maxDist, Vector3.new(pp.Size.X - 0.8, 2.4, 0.6), params, baseY, boxHeight(cf, params))
    if hit then
        return math.min(dist, maxDist), hit.Instance
    end
    return maxDist, nil
end

local function clearanceRoute(pp, route, idx, pos, maxDist, params)
    local cf = pp.CFrame
    local f = flat(cf.LookVector)
    f = f.Magnitude > 0.01 and f.Unit or Vector3.new(0, 0, -1)
    local half = pp.Size.Z / 2 - 0.5
    local rel = boxHeight(cf, params)
    local size = Vector3.new(pp.Size.X - 0.8, 2.4, 0.6)
    local prev = pos + f * half
    local gn = groundHit(Vector3.new(prev.X, cf.Position.Y, prev.Z), cf.Position.Y, params)
    local prevY = gn and gn.Position.Y or (cf.Position.Y - 3.6)
    local travelled = 0
    for k = 1, 8 do
        if travelled >= maxDist then
            break
        end
        local nextPt = routeAim(route, idx, pos, half + k * 12)
        local seg = nextPt - prev
        if seg.Magnitude < 0.5 then
            break
        end
        local pieceLen = math.min(seg.Magnitude, maxDist - travelled)
        local p1 = prev + seg.Unit * pieceLen
        local g = groundHit(Vector3.new(p1.X, prevY + rel, p1.Z), prevY + rel, params)
        local y1 = g and g.Position.Y or prevY
        local c0 = Vector3.new(prev.X, prevY + rel, prev.Z)
        local v = Vector3.new(p1.X, y1 + rel, p1.Z) - c0
        local hit = castBox(CFrame.lookAt(c0, c0 + v), size, v, params, true)
        if hit then
            return travelled + hit.Distance
        end
        travelled += pieceLen
        prev, prevY = p1, y1
    end
    return maxDist
end

local TAXI_ACCEL, TAXI_BRAKE = 30, 50
local TAXI_YAW = 2.6

local function routeCornerAhead(route, idx, proj, span)
    local maxAng, acc, cur = 0, 0, proj
    for i = idx + 1, #route - 1 do
        acc += (route[i] - cur).Magnitude
        if acc > span then
            break
        end
        cur = route[i]
        local a, b = route[i] - route[i - 1], route[i + 1] - route[i]
        if a.Magnitude > 0.1 and b.Magnitude > 0.1 then
            maxAng = math.max(maxAng, math.acos(math.clamp(a.Unit:Dot(b.Unit), -1, 1)))
        end
    end
    return maxAng
end

local TAXI_CORNER_R = 18
local function roundRoute(route)
    if #route < 3 then
        return route
    end
    local out = { route[1] }
    for i = 2, #route - 1 do
        local v = route[i]
        local a, b = v - route[i - 1], route[i + 1] - v
        local la, lb = a.Magnitude, b.Magnitude
        if la < 0.1 or lb < 0.1 then
            table.insert(out, v)
        else
            local ua, ub = a / la, b / lb
            local theta = math.acos(math.clamp(ua:Dot(ub), -1, 1))
            if theta < 0.2 or theta > 3.0 then
                table.insert(out, v)
            else
                local t = math.min(TAXI_CORNER_R * math.tan(theta / 2), 0.45 * math.min(la, lb))
                local p1, p2 = v - ua * t, v + ub * t
                for k = 0, 6 do
                    local u = k / 6
                    table.insert(out, p1 * (1 - u) ^ 2 + v * (2 * u * (1 - u)) + p2 * u ^ 2)
                end
            end
        end
    end
    table.insert(out, route[#route])
    return out
end
local function driveLeg(leg)
    local serial0 = taxiSerial
    local model, pp = getTaxiVehicle()
    if not pp then
        return "lost"
    end
    if not installDriveInput() then
        task.wait(1)
        return "nocontrols"
    end
    moveVec = Vector3.zero
    taxiSlowUntil = 0 -- a new leg starts at full speed
    local zone = flat(leg.SpotCF.Position)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.RespectCanCollide = true
    local roadParams = RaycastParams.new()
    roadParams.FilterType = Enum.RaycastFilterType.Exclude
    -- water is never ground
    roadParams.IgnoreWater = true
    local ignore = { model }
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.Character then
            table.insert(ignore, plr.Character)
        end
    end
    params.FilterDescendantsInstances = ignore
    roadParams.FilterDescendantsInstances = ignore
    local searchParams = RaycastParams.new()
    searchParams.FilterType = Enum.RaycastFilterType.Exclude
    searchParams.FilterDescendantsInstances = ignore
    local rawRoute, pendingShortcut = buildRoute(leg, pp.Position, pp.Position.Y, searchParams)
    if rawRoute[2] then
        local a, b = flat(pp.Position), rawRoute[2]
        local d = b - a
        if d.Magnitude > 10 then
            local c = Vector3.new(a.X, pp.Position.Y - 0.8, a.Z)
            local hit = castBox(CFrame.lookAt(c, c + d), Vector3.new(pp.Size.X + 0.4, 2.4, 1), d, params)
            if hit then
                local own = roadConnector(a, b, pp.Position.Y, searchParams, 6000)
                if own then
                    local joined = {}
                    for _, p in ipairs(own) do
                        table.insert(joined, p)
                    end
                    for k = 3, #rawRoute do
                        table.insert(joined, rawRoute[k])
                    end
                    rawRoute = joined
                end
            end
        end
    end
    local route = roundRoute(rawRoute)
    local shortcutRoute
    if pendingShortcut then
        task.spawn(function()
            local own = pendingShortcut()
            if own and taxiSerial == serial0 then
                shortcutRoute = own
            end
        end)
    end
    local idx = nearestSegment(route, flat(pp.Position))
    local lastSense, onRoad, fClear, bClear, pClear = 0, true, 60, 60, 60
    local lastAir = 0
    local waitSince, offSince, blockedSince
    local blockedCount = 0
    local backupUntil = 0
    local roadCache = {}
    local why = "free"
    local statusText = leg.IsPickup and "Driving to pickup" or "Driving to drop-off"
    setStatus(statusText)

    -- state the script integrates itself
    local cf0 = pp.CFrame
    local cpos = cf0.Position
    local dir = flat(cf0.LookVector)
    dir = dir.Magnitude > 0.01 and dir.Unit or Vector3.new(0, 0, -1)
    local speed = pp.AssemblyLinearVelocity:Dot(cf0.LookVector)
    local pitch = 0
    local hover
    do
        local h = groundHit(cpos, cpos.Y, roadParams)
        hover = h and (cpos.Y - h.Position.Y) or 3.6
        -- a car that sank while the game's physics had it (noclip on) measures a too low ride height: never below 3
        if hover < 3 or hover > 6 then
            hover = 3.6
        end
    end
    kinOn(model, pp)
    NC.on(model)
    NC.driveActive = true -- from here this loop writes the car's pose
    local lastT = os.clock()

    local function groundBelowWide(origin)
        local base = roadParams.FilterDescendantsInstances
        local list = table.clone(base)
        local firstAny
        local found
        for _ = 1, 8 do
            roadParams.FilterDescendantsInstances = list
            local h = workspace:Raycast(origin, Vector3.new(0, -3000, 0), roadParams)
            if not h then
                break
            end
            local i = h.Instance
            if i.CanCollide and i.Transparency < 0.95 then
                firstAny = firstAny or h
                if taxiGroundLike(i) then
                    found = h
                    break
                end
            end
            table.insert(list, i)
        end
        roadParams.FilterDescendantsInstances = base
        return found or firstAny
    end

    local function roadTopAbove(p3)
        local base = roadParams.FilterDescendantsInstances
        local list = table.clone(base)
        local top
        for _ = 1, 6 do
            roadParams.FilterDescendantsInstances = list
            local h = workspace:Raycast(p3, Vector3.new(0, 30, 0), roadParams)
            if not h then
                break
            end
            local i = h.Instance
            if i.CanCollide and i.Transparency < 0.95 and not i:IsA("Terrain") and taxiGroundLike(i) then
                local sp = RaycastParams.new()
                sp.FilterType = Enum.RaycastFilterType.Include
                sp.FilterDescendantsInstances = { i }
                local t = workspace:Raycast(Vector3.new(p3.X, h.Position.Y + 6, p3.Z), Vector3.new(0, -12, 0), sp)
                top = t and t.Position.Y
                break
            end
            table.insert(list, i)
        end
        roadParams.FilterDescendantsInstances = base
        return top
    end

    local poseT, tPitch
    local goodPos, edgeStop -- the last place the car had ground under it; set when the ground ran out
    -- write the car's pose for this frame
    local function applyPose(yawRate)
        local half = pp.Size.Z / 2 - 1.5
        local yRef = cpos.Y
        local hf = groundHit(cpos + dir * half, yRef, roadParams)
        local hb = groundHit(cpos - dir * half, yRef, roadParams)
        local gy
        if hf and hb then
            gy = (hf.Position.Y + hb.Position.Y) / 2
            tPitch = math.atan2(hf.Position.Y - hb.Position.Y, half * 2)
        else
            local hc = groundHit(cpos, yRef, roadParams)
            gy = hc and hc.Position.Y
        end
        local grounded = gy ~= nil
        if not gy then
            local w = groundBelowWide(Vector3.new(cpos.X, cpos.Y + 2, cpos.Z))
            if w and cpos.Y - hover - w.Position.Y <= 12 then
                gy = w.Position.Y
                pitch = 0
            elseif goodPos then
                -- Live: at the end of a Dam road segment the ground ran out and the car was dropped 90 studs into a pit it could not leave.
                -- It is not dropped any more: it goes back to the last place with ground under it and the way is planned again.
                cpos = goodPos
                speed = 0
                edgeStop = true
            elseif w then
                gy = w.Position.Y
                pitch = 0
            end
        end
        if grounded then
            goodPos = cpos
        end
        local nowP = os.clock()
        local dtP = math.clamp(nowP - (poseT or nowP), 0.001, 0.05)
        poseT = nowP
        local aH, aP = 1 - math.exp(-dtP / 0.07), 1 - math.exp(-dtP / 0.1)
        if gy then
            local targetY = gy + hover
            local dy = targetY - cpos.Y
            local newY = math.abs(dy) > 2.5 and targetY or (cpos.Y + dy * aH)
            cpos = Vector3.new(cpos.X, math.max(newY, targetY - 0.5), cpos.Z)
        end
        if tPitch then
            pitch = math.abs(tPitch - pitch) > 0.4 and tPitch or (pitch + (tPitch - pitch) * aP)
            tPitch = nil
        end
        local fwd3 = Vector3.new(dir.X * math.cos(pitch), math.sin(pitch), dir.Z * math.cos(pitch))
        pp.CFrame = CFrame.lookAt(cpos, cpos + fwd3)
        pp.AssemblyLinearVelocity = fwd3 * speed
        pp.AssemblyAngularVelocity = Vector3.new(0, -yawRate, 0)
    end

    local dodge, detour
    local pivot, slide
    local recoverHold = 0
    local stuckTried = {} -- spot -> { offs = {}, heads = {}, n = 0 }
    local DODGE_OFFSETS = { 1, -1, 1.7, -1.7, 2.6, -2.6, 3.8, -3.8, 5.5, -5.5, 8, -8 }

    local function spotKey(p)
        return math.floor(p.X / 12) .. "," .. math.floor(p.Z / 12)
    end

    local function bodyFree(d, off, maxDist)
        local right = d:Cross(Vector3.yAxis)
        local c = cpos + right * off + Vector3.new(0, -0.8, 0)
        local hit = castBox(CFrame.lookAt(c, c + d), Vector3.new(pp.Size.X - 0.8, 2.4, pp.Size.Z - 1), d * maxDist, params)
        if hit then
            return hit.Distance
        end
        return maxDist
    end

    local wIgnore = table.clone(ignore)
    table.insert(wIgnore, workspace:FindFirstChild("MouseIgnore"))
    local function wet(p3)
        return NC.waterAt(p3, cpos.Y, wIgnore)
    end

    local function groundOk(p3)
        local h = groundHit(Vector3.new(p3.X, cpos.Y, p3.Z), cpos.Y, roadParams)
        return h ~= nil and not wet(p3) and math.abs((h.Position.Y + hover) - cpos.Y) < 3
            and (h.Normal.Y >= 0.95 or h.Instance.Name == "RoadSurface")
    end

    local function chooseWayOut(rec, need)
        local right = dir:Cross(Vector3.yAxis)
        local bestOff, bestFree
        for _, off in ipairs(DODGE_OFFSETS) do
            if not rec.offs[off] and groundOk(cpos + right * off) then
                local free = bodyFree(dir, off, need)
                if free >= need then
                    return "dodge", { off = off, right = right, dist = 0, len = need, t0 = os.clock() }
                end
                if not bestFree or free > bestFree then
                    bestOff, bestFree = off, free
                end
            end
        end
        if bestFree and bestFree >= 0.7 * need then
            return "dodge", { off = bestOff, right = right, dist = 0, len = need, t0 = os.clock() }
        end
        local bestAng, bestHeadFree, bestDir
        for _, deg in ipairs({ 25, -25, 50, -50, 80, -80, 110, -110, 140, -140, 180 }) do
            if not rec.heads[deg] then
                local d = CFrame.Angles(0, math.rad(deg), 0) * dir
                d = Vector3.new(d.X, 0, d.Z).Unit
                local free = bodyFree(d, 0, 30)
                if free >= 14 and groundOk(cpos + d * 14) and (not bestHeadFree or free > bestHeadFree) then
                    bestAng, bestHeadFree, bestDir = deg, free, d
                end
            end
        end
        if bestAng then
            rec.heads[bestAng] = true
            return "detour", { aim = flat(cpos) + bestDir * math.min(bestHeadFree - 2, 24), t0 = os.clock(), dir = bestDir }
        end
        return nil
    end

    local function corridorClear(a, b)
        local d = b - a
        local len = d.Magnitude
        if len < 25 then
            return false
        end
        local u = d / len
        local gy = {}
        local prevY = cpos.Y - hover
        -- water anywhere along the shortcut (the middle and both sides of the car, every 4 studs) rules it out
        local side = u:Cross(Vector3.yAxis) * (pp.Size.X / 2 + 1)
        for i = 0, math.ceil(len / 4) do
            local p = a + u * math.min(len, i * 4)
            local h = groundHit(Vector3.new(p.X, prevY + hover, p.Z), prevY + hover, roadParams)
            if not h or math.abs(h.Position.Y - prevY) > 2.2
                or not (h.Normal.Y >= 0.95 or h.Instance.Name == "RoadSurface") then
                return false
            end
            prevY = h.Position.Y
            gy[i] = prevY
        end
        local chunk = 20
        local k = 0
        while k * chunk < len do
            local s = a + u * (k * chunk)
            local y = gy[math.floor(k * chunk / 4)] or prevY
            local c = Vector3.new(s.X, y + hover - 0.8, s.Z)
            local hit = castBox(CFrame.lookAt(c, c + u), Vector3.new(pp.Size.X + 0.4, 2.4, 1), u * math.min(chunk + 6, len - k * chunk + 6), params)
            if hit then
                return false
            end
            k += 1
        end
        -- the whole-path water check runs last, only for a shortcut that passed the cheap checks (live: running it
        -- for every candidate every 0.9 s made the client hitch while driving)
        for i = 0, math.ceil(len / 4) do
            local p = a + u * math.min(len, i * 4)
            if wet(p) or wet(p + side) or wet(p - side) then
                return false
            end
        end
        return true
    end
    local lastShortcutTry = 0
    local noShortcutUntil, edgeStops, lastShortcutKey, lastShortcutAt = 0, 0, nil, 0
    local orbitIdx, orbitTurn = 0, 0

    local crumbs = taxiCrumbs
    local lastCrumb, retraces, retracing = 0, 0, false
    local lastRoadPos
    local function startRetrace()
        if retraces >= 3 or #crumbs < 3 then
            return false
        end
        local r = { flat(cpos) }
        local used = 0
        for i = #crumbs, 1, -1 do
            local c = flat(crumbs[i])
            if (c - r[#r]).Magnitude > 6 then
                table.insert(r, c)
            end
            used += 1
            if #r > 25 then
                break
            end
        end
        if #r < 2 then
            return false
        end
        for _ = 1, used do
            table.remove(crumbs)
        end
        retraces += 1
        route = roundRoute(r)
        idx = 1
        retracing = true
        dodge, detour, pivot, slide = nil, nil, nil, nil
        return true
    end
    while running and farming and taxiSerial == serial0 do
        if not (model.Parent and pp.Parent and getTaxiVehicle()) then
            return "lost"
        end
        if shortcutRoute then
            route = roundRoute(shortcutRoute)
            idx = nearestSegment(route, flat(cpos))
            shortcutRoute = nil
        end
        local now = os.clock()
        local dt = math.clamp(now - lastT, 0.001, 0.05)
        lastT = now
        local pos = flat(cpos)
        local dZone = (zone - pos).Magnitude
        local inside = inTaxiZone(cpos, 0)
        local deep = inTaxiZone(cpos, 4)

        if edgeStop then
            edgeStop = false
            edgeStops += 1
            noShortcutUntil = now + 120
            if lastShortcutKey and now - lastShortcutAt < 45 then
                taxiBadShortcut[lastShortcutKey] = true
            end
            dodge, detour, pivot, slide = nil, nil, nil, nil
            local own = edgeStops < 3 and roadConnector(pos, zone, cpos.Y, roadParams, 6000) or nil
            if own then
                route = roundRoute(own)
                idx = 1
            elseif not retracing and startRetrace() then
                edgeStops = 0
            end
            applyPose(0)
            RunService.Heartbeat:Wait()
            continue
        end

        if now - lastSense > 0.12 then
            lastSense = now
            local down = groundHit(cpos, cpos.Y, roadParams)
            onRoad = down ~= nil and NC.isRoad(down)
            if onRoad then
                lastRoadPos = cpos
            elseif wet(cpos) then
                -- in the water anyway: straight back to the last spot on the road, that shortcut is never tried
                -- again and shortcuts stay off for a while; the way on is planned over the road from there
                local back = lastRoadPos or crumbs[#crumbs]
                if lastShortcutKey then
                    taxiBadShortcut[lastShortcutKey] = true
                end
                noShortcutUntil = now + 180
                if back then
                    cpos = back
                    speed, pitch, tPitch = 0, 0, nil
                    goodPos = cpos
                    dodge, detour, pivot, slide, backupUntil = nil, nil, nil, nil, 0
                    local own = roadConnector(flat(cpos), zone, cpos.Y, roadParams, 6000)
                    if own then
                        route = roundRoute(own)
                        idx = 1
                    else
                        idx = nearestSegment(route, flat(cpos))
                    end
                    applyPose(0)
                    RunService.Heartbeat:Wait()
                    continue
                end
            end
            if now - lastAir > 0.5 then
                lastAir = now
                local w = groundBelowWide(Vector3.new(cpos.X, cpos.Y + 1, cpos.Z))
                if w and cpos.Y - w.Position.Y > hover + 8 then
                    cpos = Vector3.new(cpos.X, w.Position.Y + hover, cpos.Z)
                    pitch = 0
                end
            end
            if not onRoad and not inside then
                local topY = roadTopAbove(Vector3.new(cpos.X, cpos.Y + 1, cpos.Z))
                if topY and topY > cpos.Y - hover + 1.5 then
                    cpos = Vector3.new(cpos.X, topY + hover, cpos.Z)
                    pitch = 0
                    tPitch = nil
                end
            end
            fClear = clearance(pp, true, 40, params)
            bClear = clearance(pp, false, 12, params)
            local ahead = math.clamp(math.abs(speed) * 0.9 + 10, 14, 40)
            pClear = clearanceRoute(pp, route, idx, pos, ahead + 4, params)
            local cp = closestOnSeg(route[idx], route[idx + 1], pos)
            if onRoad or inside or dZone < 25 or (cp - pos).Magnitude < 16 then
                offSince = nil
            else
                offSince = offSince or now
            end
        end
        if inside and math.abs(speed) < 0.5 and (deep or dZone < 10 or fClear < 10) then
            moveVec = Vector3.zero
            waitSince = waitSince or now
            setStatus(leg.IsPickup and "Waiting for passenger" or "Waiting for drop-off")
            speed = 0
            if now - waitSince > 8 and fClear > 14 then
                -- nothing yet: roll a few studs further in, then wait again
                local t0 = os.clock()
                while running and farming and taxiSerial == serial0 and os.clock() - t0 < 0.7 do
                    local d2 = math.clamp(os.clock() - lastT, 0.001, 0.05)
                    lastT = os.clock()
                    speed = 5
                    cpos += dir * 5 * d2
                    applyPose(0)
                    RunService.Heartbeat:Wait()
                end
                speed = 0
                waitSince = os.clock()
            end
            applyPose(0)
            RunService.Heartbeat:Wait()
            continue
        end
        waitSince = nil
        setStatus(statusText)

        local aheadAim = math.clamp(math.abs(speed) * 0.5 + 6, 8, 24)
        local _, _, proj0 = routeAim(route, idx, pos, 1)
        if routeCornerAhead(route, idx, proj0, 30) > 0.35 then
            aheadAim = 9
        end
        if now - lastCrumb > 0.4 and speed > 12 and onRoad and not retracing then
            lastCrumb = now
            local last = crumbs[#crumbs]
            if not last or (last - cpos).Magnitude > 10 then
                table.insert(crumbs, cpos)
                if #crumbs > 80 then
                    table.remove(crumbs, 1)
                end
            end
        end
        if retracing and (pos - route[#route]).Magnitude < 10 then
            -- back on the road: plan again from here
            retracing = false
            local rr = buildRoute(leg, cpos, cpos.Y, searchParams)
            route = roundRoute(rr)
            idx = nearestSegment(route, pos)
        end
        local aim, nidx, proj = routeAim(route, idx, pos, aheadAim)
        idx = nidx
        if idx ~= orbitIdx then
            orbitIdx, orbitTurn = idx, 0
        elseif math.abs(orbitTurn) > 5.8 and idx < #route - 1 then
            local j = idx + 1
            while j < #route - 1 and (route[j + 1] - pos).Magnitude < 40 do
                j += 1
            end
            idx = j
            orbitIdx, orbitTurn = idx, 0
            aim, nidx, proj = routeAim(route, idx, pos, aheadAim)
        end
        if now - lastShortcutTry > 0.9 and not dodge and not detour and not retracing and now > backupUntil and not inside
            and dZone > 40 and speed > 3 and now > noShortcutUntil then
            lastShortcutTry = now
            local cands, acc, cur, lastAlong = {}, 0, proj, -1000
            for i = idx + 1, #route do
                acc += (route[i] - cur).Magnitude
                cur = route[i]
                if acc > 450 then
                    break
                end
                if acc >= 50 and acc - lastAlong >= 60 then
                    table.insert(cands, { i = i, along = acc })
                    lastAlong = acc
                end
            end
            for n = #cands, math.max(1, #cands - 2), -1 do
                local c = cands[n]
                local pt = route[c.i]
                local direct = (pt - pos).Magnitude
                if c.along > direct * 1.2 + 25 and not taxiBadShortcut[spotKey(pt)] and corridorClear(pos, pt) then
                    lastShortcutKey, lastShortcutAt = spotKey(pt), now
                    local nr = { pos }
                    for i = c.i, #route do
                        table.insert(nr, route[i])
                    end
                    route = roundRoute(nr)
                    idx = 1
                    aim, nidx, proj = routeAim(route, idx, pos, aheadAim)
                    break
                end
            end
        end
        local backToRoad = false
        if offSince and now - offSince > 1 then
            local gx, gz = cellOf(pos)
            local rx, rz = nearestRoadCell(roadCache, gx, gz, cpos.Y, roadParams, 7)
            if rx then
                aim = Vector3.new(rx * ROAD_STEP, 0, rz * ROAD_STEP)
                backToRoad = true
            end
        elseif dZone < 14 then
            aim = zone
        end
        if detour then
            if (detour.aim - pos).Magnitude < 5 or now - detour.t0 > 8 then
                detour = nil
                idx = nearestSegment(route, pos)
            else
                aim = detour.aim
            end
        elseif dodge then
            if dodge.dist > dodge.len or now - dodge.t0 > 10 then
                dodge = nil
            else
                aim = aim + dodge.right * dodge.off
            end
        end
        local toAim = aim - pos
        local ang = 0
        if toAim.Magnitude > 0.5 then
            ang = math.atan2(dir.X * toAim.Z - dir.Z * toAim.X, dir:Dot(toAim)) -- + = aim is to the right
        end

        local target = math.min(TAXI_CRUISE, routeSpeedLimit(route, idx, proj))
        why = "free"
        if target < TAXI_CRUISE then
            why = "route end"
        end
        if inside then
            target = math.min(target, 5)
            why = "box"
            if deep or dZone < 10 or fClear < 10 then
                target = 0
            end
        end
        if now < taxiSlowUntil and (inside or dZone < 40) then
            target = math.min(target, 6)
            why = "TaxiSlowDown"
        end
        if pClear < 8 + speed * 0.5 then
            local lim = math.max(4, (pClear - 5) * 1.5)
            if lim < target then
                target = lim
                why = "obstacle on route"
            end
        end
        if backToRoad then
            target = math.min(target, 9)
            why = "off road"
        end
        if math.abs(ang) > 1.5 and speed < 14 then
            target = math.min(target, 14)
            why = "turning around"
        end

        if target > 1 and fClear < 3 and speed < 2 then
            blockedSince = blockedSince or now
        elseif fClear >= 3 then
            blockedSince = nil
        end
        if blockedSince and now - blockedSince > 0.25 and now > backupUntil and now > recoverHold then
            setStatus("Taxi blocked, finding a way around")
            blockedSince = nil
            blockedCount += 1
            local key = spotKey(pos)
            local rec = stuckTried[key]
            if not rec then
                rec = { offs = {}, heads = {}, n = 0 }
                stuckTried[key] = rec
            end
            rec.n += 1
            if lastShortcutKey and now - lastShortcutAt < 45 and not onRoad then
                taxiBadShortcut[lastShortcutKey] = true
            end
            local crumb = crumbs[#crumbs]
            if not onRoad and rec.n >= 3 and crumb and (flat(crumb) - pos).Magnitude < 400 then
                -- Live: stuck off the road in a pit under the Dam, the dodges and detours found nothing. The car goes back onto the
                -- last place on the road it was driving on and the way is planned again from there; shortcuts are off for a while.
                cpos = crumb
                speed = 0
                pitch = 0
                tPitch = nil
                goodPos = cpos
                rec.n = 0
                noShortcutUntil = now + 180
                dodge, detour, pivot, slide, backupUntil = nil, nil, nil, nil, 0
                local own = roadConnector(flat(cpos), zone, cpos.Y, roadParams, 6000)
                if own then
                    route = roundRoute(own)
                    idx = 1
                end
                applyPose(0)
                RunService.Heartbeat:Wait()
                continue
            end
            if dodge then
                rec.offs[dodge.off] = true
            end
            dodge, detour, pivot, slide = nil, nil, nil, nil
            local canBack = bClear >= 2.6
            local runUp = canBack and math.min(0.9, (bClear - 1.5) / 3.4) or 0
            recoverHold = now + runUp + 1.8
            local kind, way
            if rec.n >= 3 and not retracing and startRetrace() then
                kind = "retrace"
                rec.n = 0
                backupUntil = now + runUp
            else
                kind, way = chooseWayOut(rec, math.min(fClear, 12) + pp.Size.Z + 6)
            end
            if kind == "retrace" then
            elseif kind == "dodge" then
                dodge = way
                dodge.len += runUp * 7
                backupUntil = now + runUp
                if not canBack then
                    slide = { right = way.right, rem = way.off }
                end
            elseif kind == "detour" then
                detour = way
                backupUntil = now + runUp
                pivot = { dir = way.dir, t0 = now + runUp }
            else
                table.clear(rec.offs)
                table.clear(rec.heads)
                if canBack then
                    backupUntil = now + 2
                end
                local own = roadConnector(pos, zone, cpos.Y, roadParams, 6000)
                if own then
                    route = roundRoute(own)
                    idx = 1
                end
            end
        end
        if now >= backupUntil then
            if pivot then
                local to = pivot.dir
                local turnAng = math.atan2(dir.X * to.Z - dir.Z * to.X, dir:Dot(to))
                if math.abs(turnAng) < 0.1 or now - pivot.t0 > 4 then
                    pivot = nil
                else
                    local r = math.clamp(turnAng * 3, -1.2, 1.2)
                    local turnedDir = CFrame.Angles(0, -r * dt, 0) * dir
                    dir = Vector3.new(turnedDir.X, 0, turnedDir.Z).Unit
                    speed = 0
                    applyPose(r)
                    RunService.Heartbeat:Wait()
                    continue
                end
            elseif slide then
                local sgn = slide.rem >= 0 and 1 or -1
                local step = math.min(math.abs(slide.rem), 4 * dt)
                if step < 0.02 then
                    slide = nil
                else
                    cpos += slide.right * sgn * step
                    slide.rem -= sgn * step
                    speed = 0
                    applyPose(0)
                    RunService.Heartbeat:Wait()
                    continue
                end
            end
        end
        local reversing = now < backupUntil
        if reversing then
            target = -7
            why = "backing up"
            if bClear < 2.5 then
                backupUntil = 0
            end
        end

        if speed > 20 then
            blockedCount = 0
        end

        -- speed: ramp toward the plan, never into something solid
        if speed < target then
            speed = math.min(target, speed + TAXI_ACCEL * dt)
        else
            speed = math.max(target, speed - TAXI_BRAKE * dt)
        end
        if speed > 0 and fClear < 2.5 then
            speed = 0
            why = "solid ahead"
        elseif speed < 0 and bClear < 2.5 then
            speed = 0
        end

        local rate = 0
        if math.abs(speed) > 0.3 and not reversing then
            rate = math.clamp(ang * 4, -TAXI_YAW, TAXI_YAW)
        end
        local turned = CFrame.Angles(0, -rate * dt, 0) * dir
        dir = Vector3.new(turned.X, 0, turned.Z).Unit
        if speed > 5 then
            orbitTurn += rate * dt
        end
        cpos += dir * speed * dt
        if dodge and speed > 0 then
            dodge.dist += speed * dt
        end
        applyPose(rate)
        RunService.Heartbeat:Wait()
    end
    -- hand the car back to the game's physics
    NC.driveActive = false
    speed = 0
    pcall(function()
        pp.AssemblyLinearVelocity = Vector3.zero
        pp.AssemblyAngularVelocity = Vector3.zero
    end)
    kinOff()
    moveVec = Vector3.zero
    return taxiSerial ~= serial0 and "newtask" or "stopped"
end
local dispatchBox
local function insideDispatch(point)
    if not dispatchBox then
        local city = workspace.Environment:FindFirstChild("Locations") and workspace.Environment.Locations:FindFirstChild("City")
        local td = city and city:FindFirstChild("TaxiDispatch")
        local interior = td and td:FindFirstChild("Interior")
        if not interior then
            return false
        end
        local ok, cf, size = pcall(function()
            return interior:GetBoundingBox()
        end)
        if not ok then
            return false
        end
        dispatchBox = { cf, size }
    end
    local rel = dispatchBox[1]:PointToObjectSpace(point)
    local size = dispatchBox[2]
    return math.abs(rel.X) <= size.X / 2 and math.abs(rel.Y) <= size.Y / 2 and math.abs(rel.Z) <= size.Z / 2
end

local function taxiStandPoints(part, char, rootPos)
    local out = {}
    for _, r in ipairs({ 6, 7.5, 9 }) do
        for a = 0, 315, 45 do
            local x = part.Position.X + math.cos(math.rad(a)) * r
            local z = part.Position.Z + math.sin(math.rad(a)) * r
            local floor = floorBelow(x, part.Position.Y + 2, z, { char, part.Parent })
            if floor then
                table.insert(out, { floor, (floor - rootPos).Magnitude, r })
            end
        end
    end
    table.sort(out, function(p, q)
        if p[3] ~= q[3] then
            return p[3] < q[3]
        end
        return p[2] < q[2]
    end)
    return out
end

local function enterTaxi()
    local char, hum, root = getChar()
    if not hum then
        setStatus("Waiting for character")
        task.wait(1)
        return
    end
    local stands = workspace:FindFirstChild("Environment") and workspace.Environment:FindFirstChild("TaxiStands")
    local list = {}
    local now = os.clock()
    if stands then
        for _, stand in ipairs(stands:GetChildren()) do
            local part = stand.Name == "Taxi" and stand:FindFirstChild("TaxiJobCar")
            if part then
                local sv = part:FindFirstChild("StaticVehicleObject")
                if sv and sv.Value and sv.Value:IsDescendantOf(workspace) and not (badTaxi[part] and badTaxi[part] > now) then
                    table.insert(list, {
                        part = part,
                        d = (part.Position - root.Position).Magnitude,
                        inside = insideDispatch(part.Position),
                    })
                end
            end
        end
    end
    table.sort(list, function(p, q)
        if p.inside ~= q.inside then
            return not p.inside
        end
        return p.d < q.d
    end)
    if #list == 0 then
        setStatus("No free taxi found, waiting")
        task.wait(2)
        return
    end
    local best
    for i = 1, math.min(#list, 3) do
        local part = list[i].part
        setStatus("Walking to taxi")
        for _, sp in ipairs(taxiStandPoints(part, char, root.Position)) do
            if not (running and farming) then
                return
            end
            if walkTo(sp[1], true) then
                best = part
                break
            end
        end
        if best then
            break
        end
        badTaxi[part] = os.clock() + 120
    end
    if not best then
        setStatus("Can't reach a taxi, retrying")
        task.wait(1)
        return
    end
    setStatus("Getting in the taxi")
    local module = JobHandler:GetJobModule(TAXI_ID)
    if module and module.UseTaxi then
        local entering = true
        task.spawn(function()
            while entering and running and farming do
                local v = getTaxiVehicle()
                if v then
                    NC.carOk = true
                    NC.on(v)
                    break
                end
                RunService.Heartbeat:Wait()
            end
        end)
        pcall(function()
            module:UseTaxi(best) -- same call as the "I_Use" interaction
        end)
        entering = false
    end
    local t0 = os.clock()
    while running and farming and os.clock() - t0 < 10 and not getTaxiVehicle() do
        RunService.Heartbeat:Wait()
    end
    local seated = getTaxiVehicle()
    if seated then
        NC.carOk = true
        NC.on(seated)
    end
    if not getTaxiVehicle() then
        badTaxi[best] = os.clock() + 60
    end
end

local inCarSince, lastStartTry = nil, 0

local function taxiStep()
    if not farming then
        NC.carOk = false
        releaseDrive()
        inCarSince = nil
        taxiTask, taxiSlowUntil = nil, 0
        table.clear(taxiCrumbs)
        task.wait(0.3)
        return
    end
    local model, pp = getTaxiVehicle()
    if not pp then
        NC.carOk = false
        releaseDrive()
        inCarSince = nil
        enterTaxi()
        return
    end
    NC.carOk = true
    NC.on(model)
    if not isWorkingJob(TAXI_ID) then
        releaseDrive()
        inCarSince = inCarSince or os.clock()
        setStatus("Waiting for the taxi job to start")
        if os.clock() - inCarSince > 6 and os.clock() - lastStartTry > 6 then
            lastStartTry = os.clock()
            pcall(function()
                JobHandler:StartWorking(TAXI_ID)
            end)
        end
        task.wait(0.5)
        return
    end
    inCarSince = nil
    local task_ = currentTaxiTask()
    if not task_ then
        setStatus("Waiting for passenger")
        task.wait(1)
        return
    end
    local ok, err = pcall(driveLeg, task_)
    releaseDrive()
    if not ok then
        warn("[Legit Farm Job] drive error: " .. tostring(err))
        task.wait(1)
    end
end
-- Seller - Ben's Ice Cream
local iceStep, iceCall, iceInsideArea
do
local iceSeen = setmetatable({}, { __mode = "k" })
local iceDone = setmetatable({}, { __mode = "k" })
local iceBad = setmetatable({}, { __mode = "k" }) -- customer -> retry time
local iceAssetsCache
local ICE_SCOOP_IMAGE = "rbxassetid://2132263837"

local function iceRoot()
    local env = workspace:FindFirstChild("Environment")
    local loc = env and env:FindFirstChild("Locations")
    local beach = loc and loc:FindFirstChild("Beach")
    return beach and beach:FindFirstChild("BensIceCream")
end

local function iceAssets()
    if iceAssetsCache then
        return iceAssetsCache
    end
    local gobj = ReplicatedStorage:FindFirstChild("GameObjects")
    local jobAssets = gobj and gobj:FindFirstChild("JobAssets")
    local ja = jobAssets and jobAssets:FindFirstChild("BensIceCream")
    if not ja then
        return nil
    end
    local flavors, toppings = {}, {}
    for _, n in ipairs({ "Vanilla", "Chocolate", "Strawberry" }) do
        local v = ja:FindFirstChild(n)
        if v and v:IsA("BrickColorValue") then
            flavors[n] = v.Value.Color
        end
    end
    for _, n in ipairs({ "Caramel", "Sprinkles", "Nuts" }) do
        local f = ja:FindFirstChild(n)
        local d = f and f:FindFirstChildWhichIsA("Decal", true)
        if d and d.Texture ~= "" then
            toppings[d.Texture] = n
        end
    end
    iceAssetsCache = { flavors = flavors, toppings = toppings }
    return iceAssetsCache
end

local function iceColorNear(a, b)
    return math.abs(a.R - b.R) < 0.04 and math.abs(a.G - b.G) < 0.04 and math.abs(a.B - b.B) < 0.04
end

local function iceReadOrder(npc)
    local assets = iceAssets()
    if not assets then
        return nil, "waiting"
    end
    local head = npc:FindFirstChild("Head")
    local bubble = head and head:FindFirstChild("ChatBubble")
    local body = bubble and bubble:FindFirstChild("Body")
    local iconFrame = body and body:FindFirstChild("IconFrame")
    local frame = iconFrame and iconFrame:FindFirstChild(" ")
    if not frame then
        return nil, "waiting"
    end
    local icons = {}
    for _, d in ipairs(frame:GetChildren()) do
        if d:IsA("ImageLabel") and d.Name == "Icon" and d.Visible then
            table.insert(icons, d)
        end
    end
    if #icons == 0 then
        return nil, "waiting"
    end
    table.sort(icons, function(a, b)
        if a.LayoutOrder ~= b.LayoutOrder then
            return a.LayoutOrder < b.LayoutOrder
        end
        return a.AbsolutePosition.X < b.AbsolutePosition.X
    end)
    local items, scoops, toppings = {}, 0, 0
    for _, icon in ipairs(icons) do
        if icon.Image == ICE_SCOOP_IMAGE then
            local flavor
            for n, c in pairs(assets.flavors) do
                if iceColorNear(icon.ImageColor3, c) then
                    flavor = n
                    break
                end
            end
            if not flavor then
                local c = icon.ImageColor3
                return nil, "unknown", string.format("scoop colour %.2f,%.2f,%.2f", c.R, c.G, c.B)
            end
            scoops += 1
            table.insert(items, { kind = "scoop", name = flavor })
        elseif assets.toppings[icon.Image] then
            toppings += 1
            table.insert(items, { kind = "topping", name = assets.toppings[icon.Image] })
        else
            return nil, "unknown", "icon " .. tostring(icon.Image)
        end
    end
    if scoops < 1 or scoops > 2 or toppings > 1 then
        return nil, "unknown", scoops .. " scoops and " .. toppings .. " toppings"
    end
    return items
end

local function iceDescribe(items)
    local out = {}
    for _, it in ipairs(items) do
        table.insert(out, it.name)
    end
    return table.concat(out, " + ")
end

local function iceValid(slot, npc)
    return npc.Parent ~= nil and slot.Occupied.Value == npc
end

local function iceCup()
    local ok, cup = pcall(function()
        return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
    end)
    if ok and cup and cup.Name == "Ice Cream Cup" then
        return cup
    end
end

local function iceFilled(cup)
    local n = 0
    for _, name in ipairs({ "Ball1", "Ball2" }) do
        local ball = cup:FindFirstChild(name)
        if ball and ball.Transparency < 1 then
            n += 1
        end
    end
    return n
end

local function iceCallback(obj, wanted)
    local reg = getInteractRegistry()
    local entry = reg and reg[obj]
    local gens = entry and entry[1]
    if type(gens) ~= "table" then
        return nil
    end
    for _, gen in ipairs(gens) do
        if type(gen) == "function" then
            local ok, text, _, cb = pcall(gen)
            if ok and text == wanted and type(cb) == "function" then
                return cb
            end
        end
    end
end

function iceCall(cb)
    if not cleanSafe(cb) then
        farming = false
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(false)
            end)
        end
        setStatus("Stopped: unsafe ice cream state")
        return false
    end
    pcall(cb)
    return true
end

local function iceDiscardCup()
    if iceCup() then
        pcall(function()
            JobHandler.Shared.EquipmentService:UnequipItem(LocalPlayer, "Ice Cream Cup", true)
        end)
        task.wait(0.3)
    end
end

local function iceStandPoints(shop, model, char)
    local origin = shop:FindFirstChild("Origin")
    local p = model:GetPivot().Position
    local c = origin and origin.Position or p
    local dir = Vector3.new(c.X - p.X, 0, c.Z - p.Z)
    dir = dir.Magnitude > 0.1 and dir.Unit or Vector3.new(0, 0, 1)
    local side = Vector3.new(-dir.Z, 0, dir.X)
    local out = {}
    for _, o in ipairs({ { 3.5, 0 }, { 4.5, 0 }, { 3, 2 }, { 3, -2 }, { 5.5, 0 } }) do
        local x = p.X + dir.X * o[1] + side.X * o[2]
        local z = p.Z + dir.Z * o[1] + side.Z * o[2]
        local floor = floorBelow(x, p.Y + 3, z, { char, model })
        if floor then
            table.insert(out, floor)
        end
    end
    return out
end

local function iceWalkNear(shop, model)
    local char, _, root = getChar()
    if not root then
        return false
    end
    local p = model:GetPivot().Position
    if (Vector3.new(root.Position.X, 0, root.Position.Z) - Vector3.new(p.X, 0, p.Z)).Magnitude <= 4.8 then
        return true
    end
    for _, sp in ipairs(iceStandPoints(shop, model, char)) do
        if not (running and farming) then
            return false
        end
        local ok, why = walkTo(sp, true)
        if ok then
            return true
        end
        if why == "gave up" then
            return false
        end
    end
    return false
end

function iceInsideArea(pos)
    local ok, inside = pcall(function()
        local mod = JobHandler:GetCurJobModule()
        local ab = mod and mod.AreaBlock
        if not ab then
            return false
        end
        local v = ab.CFrame:Inverse() * pos
        local s = ab.Size
        return math.abs(v.X) - 5 < s.X * 0.5 and math.abs(v.Y) - 5 < s.Y * 0.5 and math.abs(v.Z) - 5 < s.Z * 0.5
    end)
    return ok and inside
end

-- the shop-side window the customer is standing at (the NPC's own position; its slot when it has no body yet)
local function iceWindowOf(shop, slot, npc)
    local origins = shop:FindFirstChild("OrderOrigins")
    local body = npc and (npc:FindFirstChild("HumanoidRootPart") or npc.PrimaryPart)
    local at = body and body.Position or slot.Position
    local best, bestD
    if origins then
        for _, o in ipairs(origins:GetChildren()) do
            local d = (Vector3.new(o.Position.X, 0, o.Position.Z) - Vector3.new(at.X, 0, at.Z)).Magnitude
            if not bestD or d < bestD then
                best, bestD = o, d
            end
        end
    end
    return best
end

local function icePickCustomer(shop)
    local targets = shop:FindFirstChild("CustomerTargets")
    if not targets then
        return nil
    end
    local now = os.clock()
    local best, bestSlot, bestOrder, bestSeen
    local pending = false
    for _, slot in ipairs(targets:GetChildren()) do
        local occ = slot:FindFirstChild("Occupied")
        local npc = occ and occ.Value
        if npc and npc.Parent and not iceDone[npc] and not (iceBad[npc] and iceBad[npc] > now) then
            iceSeen[npc] = iceSeen[npc] or now
            local items, why, detail = iceReadOrder(npc)
            if items then
                if not bestSeen or iceSeen[npc] < bestSeen then
                    best, bestSlot, bestOrder, bestSeen = npc, slot, items, iceSeen[npc]
                end
            elseif why == "unknown" then
                iceDone[npc] = true
                warn("[Legit Farm Job] ice cream: unknown order item (" .. tostring(detail) .. ")")
                setStatus("Unknown order item, see console")
            elseif now - iceSeen[npc] > 5 then
                iceBad[npc] = now + 10
            else
                pending = true
            end
        end
    end
    return best, bestSlot, bestOrder, pending
end

local function iceServe(shop, slot, npc, items)
    local toTake = shop.Interior.TableObjects
    local started = os.clock()
    walkAbort = function()
        return not iceValid(slot, npc) or os.clock() - started > 60
    end
    walkProgress = nil
    local function fail(reason)
        walkAbort, walkProgress = nil, nil
        if running and farming then
            setStatus(reason)
            local _, h, r = getChar()
            if h and r then
                h:MoveTo(r.Position) -- stop where it is
            end
        end
        return false
    end

    local cup = iceCup()
    if cup and iceFilled(cup) > 0 then
        iceDiscardCup()
        cup = nil
    end
    if not cup then
        setStatus("Getting a cup")
        local cups = toTake:FindFirstChild("IceCreamCups")
        if not (cups and iceWalkNear(shop, cups)) then
            return fail("Can't reach the cups, retrying")
        end
        for _ = 1, 3 do
            local cb = iceCallback(cups, "I_Take")
            if cb and not iceCall(cb) then
                walkAbort, walkProgress = nil, nil
                return false
            end
            local t0 = os.clock()
            while running and farming and os.clock() - t0 < 2 and not iceCup() do
                task.wait(0.05)
            end
            if iceCup() then
                break
            end
        end
        cup = iceCup()
        if not cup then
            return fail("Could not take a cup, retrying")
        end
    end

    for _, item in ipairs(items) do
        if not (running and farming) then
            walkAbort, walkProgress = nil, nil
            return false
        end
        if not iceValid(slot, npc) then
            return fail("Customer left, moving on")
        end
        local station = toTake:FindFirstChild(item.name)
        if not station then
            return fail("Station " .. item.name .. " not found")
        end
        setStatus("Adding " .. item.name)
        if not iceWalkNear(shop, station) then
            return fail("Can't reach " .. item.name .. ", retrying")
        end
        cup = iceCup()
        if not cup then
            return fail("Lost the cup, retrying")
        end
        local before = iceFilled(cup)
        local added = false
        -- a second scoop comes 0.25-0.30 s after the first one landed, same flavour or not (the player's own pace,
        -- measured live: 0.25-0.30 s between scoops)
        if item.kind == "scoop" and NC.iceLastScoop and before > 0 then
            local gap = 0.25 + math.random() * 0.05
            while running and farming and os.clock() - NC.iceLastScoop < gap do
                task.wait()
            end
        end
        for _ = 1, 8 do
            local cb = iceCallback(station, "B_Add")
            if cb then
                if not iceCall(cb) then
                    walkAbort, walkProgress = nil, nil
                    return false
                end
                if item.kind == "scoop" then
                    local t0 = os.clock()
                    while running and farming and os.clock() - t0 < 1 do
                        local c = iceCup()
                        if c and iceFilled(c) > before then
                            added = true
                            NC.iceLastScoop = os.clock()
                            break
                        end
                        task.wait(0.03)
                    end
                else
                    added = true
                end
                if added then
                    break
                end
            else
                task.wait(0.15)
            end
        end
        if not added then
            warn("[Legit Farm Job] ice cream: " .. item.name .. " was not offered by the game")
            return fail("Could not add " .. item.name .. ", retrying")
        end
        task.wait(0.15 + math.random() * 0.1)
    end

    if not iceValid(slot, npc) then
        return fail("Customer left, moving on")
    end
    setStatus("Serving customer")
    local window = iceWindowOf(shop, slot, npc)
    if not (window and iceWalkNear(shop, window)) then
        return fail("Can't reach the window, retrying")
    end
    walkAbort, walkProgress = nil, nil
    local orderValue = npc:FindFirstChild("Order")
    -- the customer's order bubble is the game's: it is removed the moment the server decides on the order (Order
    -- changes). Only a customer still waiting with this same order gets the cup; otherwise it is thrown away
    local still = orderValue and orderValue.Value == "" and iceReadOrder(npc)
    if not (still and iceDescribe(still) == iceDescribe(items)) then
        iceDiscardCup()
        return fail("Customer no longer waiting for this order, next one")
    end
    local gave = false
    for _ = 1, 6 do
        if not iceValid(slot, npc) then
            break
        end
        local cb = iceCallback(npc, "I_Give")
        if cb then
            if not iceCall(cb) then
                return false
            end
            gave = true
            break
        end
        task.wait(0.15)
    end
    if not gave then
        return fail("Customer left, moving on")
    end
    local t0 = os.clock()
    while running and farming and os.clock() - t0 < 6 and iceValid(slot, npc)
        and not (orderValue and orderValue.Value ~= "") do
        task.wait(0.05)
    end
    if orderValue and orderValue.Value == "false" then
        warn("[Legit Farm Job] ice cream: the server rejected the order " .. iceDescribe(items))
        setStatus("Order rejected, next customer")
    else
        setStatus("Order served")
    end
    return true
end

function iceStep()
    if not farming then
        task.wait(0.3)
        return
    end
    if not isWorkingJob(ICE_ID) then
        setStatus("Start the Ben's Ice Cream job first")
        task.wait(1)
        return
    end
    local char, hum, root = getChar()
    if not hum then
        setStatus("Waiting for character")
        task.wait(1)
        return
    end
    local shop = iceRoot()
    if not (shop and shop:FindFirstChild("CustomerTargets") and shop:FindFirstChild("Interior")) then
        setStatus("Ice cream shop not found, waiting")
        task.wait(2)
        return
    end
    local npc, slot, items, pending = icePickCustomer(shop)
    if not npc then
        if not (running and farming) then
            return
        end
        if pending then
            setStatus("Reading order")
            task.wait(0.1)
            return
        end
        -- nobody yet: wait at a window (the closest one)
        local origins = shop:FindFirstChild("OrderOrigins")
        local nearest, nd
        if origins then
            for _, o in ipairs(origins:GetChildren()) do
                local d = (Vector3.new(o.Position.X, 0, o.Position.Z) - Vector3.new(root.Position.X, 0, root.Position.Z)).Magnitude
                if not nd or d < nd then
                    nearest, nd = o, d
                end
            end
        end
        if nearest and nd > 7 then
            setStatus("Walking to a window")
            walkAbort = function()
                return icePickCustomer(shop) ~= nil
            end
            iceWalkNear(shop, nearest)
            walkAbort, walkProgress = nil, nil
        else
            setStatus("Waiting for customer")
            task.wait(0.25)
        end
        return
    end
    setStatus("Order: " .. iceDescribe(items))
    local served = iceServe(shop, slot, npc, items)
    walkAbort, walkProgress = nil, nil
    if served then
        iceDone[npc] = true
    elseif farming then
        if iceValid(slot, npc) then
            iceBad[npc] = os.clock() + 3
        end
        task.wait(0.3)
    end
end
end

-- Fast Food Worker - Cashier
local cashStep, cashLeave
do
local function cashStatus(text)
    if farming then
        setStatus(text)
    end
end
local cashDone = setmetatable({}, { __mode = "k" }) -- customer -> served
local cashBad = setmetatable({}, { __mode = "k" }) -- customer -> retry time
local cashSeen = setmetatable({}, { __mode = "k" })
local cashStationBad = {}
local cashAsked = setmetatable({}, { __mode = "k" })
local cashLearned = {}
local CASH_EXTRA_BURGER = {
    ["14358880695"] = "Cheese [Chopped]", ["14358886220"] = "Plantbased Patty [Cooked]",
    ["14358865402"] = "Lettuce [Chopped]", ["14358884748"] = "Tomato [Chopped]",
}
local CASH_GREEN = Color3.fromRGB(109, 189, 80)
local CASH_SIZES = { S = "Small", M = "Medium", L = "Large" }
local CASH_AGENTS = {
    { AgentRadius = 1, AgentHeight = 4, AgentCanJump = false },
    { AgentRadius = 0.5, AgentHeight = 4, AgentCanJump = false },
}

local function cashWeld()
    local char = LocalPlayer.Character
    if not char then
        return nil
    end
    local ok, weld = pcall(function()
        return JobHandler.Shared.AttachService:GetAttachWeld(char)
    end)
    return ok and weld or nil
end

local function cashSession()
    local ok, role = pcall(function()
        return JobHandler:GetCurJobModule().BloxBurgersCashier
    end)
    if not (ok and type(role) == "table" and type(role.OnStationLeave) == "function" and debug.getupvalues) then
        return nil
    end
    local ok2, ups = pcall(debug.getupvalues, role.OnStationLeave)
    if not (ok2 and type(ups) == "table") then
        return nil
    end
    local gui, state, station
    for _, v in pairs(ups) do
        if type(v) == "table" then
            if v.Pages and v.Tabs and v.Checkmark then
                gui = v
            elseif v.Frames or v.Customer or v.CurrentPage then
                state = v
            end
        elseif typeof(v) == "Instance" and v.Name:find("^Cashier_") then
            station = v
        end
    end
    return role, gui, state, station
end

function cashLeave()
    for _ = 1, 3 do
        if not cashWeld() then
            return true
        end
        local _, hum = getChar()
        if not hum then
            return false
        end
        hum.Jump = true
        local t0 = os.clock()
        while os.clock() - t0 < 1.5 and cashWeld() do
            task.wait(0.1)
        end
    end
    return cashWeld() == nil
end

-- seen live: once an ingredient button was pressed (its connection Fired) getconnections no longer lists its Activated
-- connection for the rest of that order (Lettuce / Patty 2 of 2 "was not added"), so the game's own handler of each
-- button is kept from the press before and called directly when the list comes back empty
local cashFns = setmetatable({}, { __mode = "k" })
local function cashPress(btn)
    if not btn then
        return false
    end
    local ok, conns = pcall(getconnections, btn.Activated)
    if ok and type(conns) == "table" and #conns > 0 then
        local fns = {}
        for _, c in ipairs(conns) do
            table.insert(fns, c.Function or false)
        end
        cashFns[btn] = fns
    elseif cashFns[btn] then
        conns = {}
        for _, fn in ipairs(cashFns[btn]) do
            table.insert(conns, { Function = fn or nil, Fire = function()
                task.spawn(fn)
            end })
        end
    else
        return false
    end
    for _, c in ipairs(conns) do
        local fn = c.Function
        if type(fn) ~= "function" or not cleanSafe(fn) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            setStatus("Stopped: unsafe cashier state")
            return false
        end
        pcall(function()
            c:Fire()
        end)
    end
    return true
end

local function cashImageId(img)
    return tostring(img):match("%d+")
end

-- image id -> { kind, name } from the game's own buttons
local function cashIconMap(gui)
    local map = {}
    local burger = gui.Pages:FindFirstChild("Burger")
    local ing = burger and burger:FindFirstChild("Ingredients")
    if ing then
        for _, f in ipairs(ing:GetChildren()) do
            local b = f:FindFirstChild("Button")
            local ic = b and b:FindFirstChild("Icon")
            if ic and ic:IsA("ImageLabel") then
                map[cashImageId(ic.Image)] = { "burger", f.Name }
            end
        end
    end
    for id, name in pairs(CASH_EXTRA_BURGER) do
        map[id] = { "burger", name }
    end
    for _, pg in ipairs({ "Side", "Drink" }) do
        local page = gui.Pages:FindFirstChild(pg)
        local types = page and page:FindFirstChild("Type")
        if types then
            local owners, uses = {}, {}
            for _, b in ipairs(types:GetChildren()) do
                local seen = {}
                local overlay = b:FindFirstChild("Overlay")
                for _, d in ipairs(b:GetDescendants()) do
                    if d:IsA("ImageLabel") and not (overlay and d:IsDescendantOf(overlay)) then
                        local id = cashImageId(d.Image)
                        if id and not seen[id] then
                            seen[id] = true
                            uses[id] = (uses[id] or 0) + 1
                            owners[id] = b.Name
                        end
                    end
                end
            end
            for id, n in pairs(uses) do
                if n == 1 then
                    map[id] = { pg:lower(), owners[id] }
                end
            end
        end
    end
    return map
end

local function cashFrameIcons(frame)
    local icons = {}
    for _, d in ipairs(frame:GetChildren()) do
        if d:IsA("ImageLabel") and d.Name == "Icon" and d.Visible then
            table.insert(icons, d)
        end
    end
    table.sort(icons, function(a, b)
        if a.LayoutOrder ~= b.LayoutOrder then
            return a.LayoutOrder < b.LayoutOrder
        end
        return a.AbsolutePosition.X < b.AbsolutePosition.X
    end)
    return icons
end

local function cashLabelText(icon, childName)
    local c = icon:FindFirstChild(childName)
    local tl = c and c:FindFirstChildWhichIsA("TextLabel", true)
    return tl and tl.Text
end

local function cashParse(gui, state)
    local frames = state.Frames
    if type(frames) ~= "table" or #frames < 2 or not (frames[1] and frames[2]) then
        return nil, "waiting"
    end
    local hasDrink = frames[1]:GetAttribute("HasDrink")
    if hasDrink and not frames[3] then
        return nil, "waiting"
    end
    local map = cashIconMap(gui)
    local order = { burger = {} }
    local icons = cashFrameIcons(frames[1])
    if #icons == 0 then
        return nil, "waiting"
    end
    local total = 0
    local unknownIcons = {}
    for _, ic in ipairs(icons) do
        local id = cashImageId(ic.Image)
        local known = map[id] or cashLearned[id]
        if not (known and known[1] == "burger") then
            unknownIcons[id] = true
        end
    end
    local nUnknown = 0
    for _ in pairs(unknownIcons) do
        nUnknown += 1
    end
    for _, ic in ipairs(icons) do
        local id = cashImageId(ic.Image)
        local item = map[id] or cashLearned[id]
        if not (item and item[1] == "burger") then
            local candidate
            local ing = gui.Pages.Burger:FindFirstChild("Ingredients")
            if nUnknown == 1 and ing and not (cashLearned[id] and cashLearned[id][1] == "rejected") then
                local confirmed = { ["Meat Patty [Cooked]"] = true }
                for _, name in pairs(CASH_EXTRA_BURGER) do
                    confirmed[name] = true
                end
                for _, v in pairs(cashLearned) do
                    confirmed[v[2]] = true
                end
                for _, f in ipairs(ing:GetChildren()) do
                    local b = f:FindFirstChild("Button")
                    local ov = b and b:FindFirstChild("Overlay")
                    if b and not f.Name:find("Bun") and not confirmed[f.Name] and not (ov and ov.Visible) then
                        if candidate then
                            candidate = false -- more than one: no elimination
                            break
                        end
                        candidate = f.Name
                    end
                end
            end
            if not candidate then
                return nil, "unknown", "burger icon " .. tostring(ic.Image)
            end
            item = { "burger", candidate }
            order.tentative = { id = id, name = candidate }
        end
        local amount = tonumber(tostring(cashLabelText(ic, "Amount")):match("^x(%d+)$"))
        if not amount then
            return nil, "unknown", "burger amount " .. tostring(cashLabelText(ic, "Amount"))
        end
        total += amount
        table.insert(order.burger, { name = item[2], count = amount })
    end
    if total > 8 then
        return nil, "unknown", "burger with " .. total .. " ingredients"
    end
    for idx, kind in ipairs({ "side", "drink" }) do
        local frame = frames[idx + 1]
        if kind == "side" or hasDrink then
            local sicons = cashFrameIcons(frame)
            if #sicons ~= 1 then
                return nil, "unknown", kind .. " frame with " .. #sicons .. " icons"
            end
            local item = map[cashImageId(sicons[1].Image)]
            if not (item and item[1] == kind) then
                return nil, "unknown", kind .. " icon " .. tostring(sicons[1].Image)
            end
            local size = CASH_SIZES[tostring(cashLabelText(sicons[1], "Size"))]
            if not size then
                return nil, "unknown", kind .. " size " .. tostring(cashLabelText(sicons[1], "Size"))
            end
            order[kind] = { name = item[2], size = size }
        end
    end
    return order
end

local function cashDescribe(order)
    local out = {}
    for _, b in ipairs(order.burger) do
        table.insert(out, b.count .. "x " .. (b.name:gsub(" %b[]", "")))
    end
    table.insert(out, order.side.size .. " " .. (order.side.name:gsub(" %b[]", "")))
    if order.drink then
        table.insert(out, order.drink.size .. " " .. order.drink.name)
    end
    return table.concat(out, ", ")
end

local function cashCount(folder, name)
    local n = 0
    for _, c in ipairs(folder:GetChildren()) do
        if c.Name == name then
            n += 1
        end
    end
    return n
end

-- still the same customer at the same register
local function cashAlive(state, npc)
    if not (running and farming) then
        return false
    end
    local _, gui, st2 = cashSession()
    return gui ~= nil and st2 == state and state.Customer == npc and npc.Parent ~= nil
end

local function cashPause(a, b)
    task.wait(a + math.random() * (b - a))
end

local cashSaid = setmetatable({}, { __mode = "k" })
local function cashHeard(gui, state, npc)
    local bubble = state.CurrentBubble
    local body = bubble and bubble.Parent and bubble:FindFirstChild("Body")
    local iconFrame = body and body:FindFirstChild("IconFrame")
    if iconFrame then
        for _, d in ipairs(iconFrame:GetChildren()) do
            local n = d:IsA("GuiObject") and tonumber(d.Name)
            if n and n > (cashSaid[npc] or 0) then
                cashSaid[npc] = n
            end
        end
    end
    local done = gui.RepeatButton ~= nil and gui.RepeatButton:GetAttribute("CanRepeat") == true
    if done then
        cashSaid[npc] = 3
    end
    return cashSaid[npc] or 0, done
end

local function cashWaitSaid(gui, state, npc, part)
    local t0 = os.clock()
    while cashAlive(state, npc) and os.clock() - t0 < 15 do
        local n, done = cashHeard(gui, state, npc)
        if n >= part or done then
            return true
        end
        task.wait(0.1)
    end
    return cashAlive(state, npc)
end

local function cashSelectTab(gui, state, name)
    if state.CurrentPage and state.CurrentPage.Name == name then
        return true
    end
    -- the tab is already selected and its page is showing (seen live: a new order's startOrder sets the Burger tab's
    -- Selected while it is still Selected from the last order, so the game never sets CurrentPage and a press on a
    -- selected tab does nothing - every order ended "could not open the Burger tab")
    local tab = gui.Tabs:FindFirstChild(name)
    local shown = gui.PagesLayout and gui.PagesLayout.CurrentPage
    if tab and tab:GetAttribute("Selected") and shown and shown.Name == name then
        return true
    end
    for _ = 1, 3 do
        cashPause(0.15, 0.35)
        cashPress(gui.Tabs:FindFirstChild(name))
        local t0 = os.clock()
        while os.clock() - t0 < 1 do
            task.wait(0.05)
            if state.CurrentPage and state.CurrentPage.Name == name then
                cashPause(0.35, 0.6)
                return true
            end
        end
    end
    return false
end

local function cashAddIngredient(ing, tray, name)
    local frame = ing:FindFirstChild(name)
    local btn = frame and frame:FindFirstChild("Button")
    if not btn then
        return false, "no " .. name .. " button"
    end
    local ov = btn:FindFirstChild("Overlay")
    if ov and ov.Visible then
        return false, name .. " is locked", true
    end
    local before = cashCount(tray, name)
    if before >= 9 then
        return false, "too many " .. name
    end
    for _ = 1, 4 do
        cashPress(btn)
        local t0 = os.clock()
        while os.clock() - t0 < 0.7 do
            task.wait(0.05)
            if cashCount(tray, name) > before then
                cashPause(0.5, 0.85)
                return true
            end
        end
    end
    return false, name .. " was not added"
end

-- Type / Size button of the Side and Drink pages
local function cashPickRadio(page, group, name, last)
    local grp = page:FindFirstChild(group)
    local btn = grp and grp:FindFirstChild(name)
    if not btn then
        return false, "no " .. name .. " button"
    end
    local ov = btn:FindFirstChild("Overlay")
    if ov and ov.Visible then
        return false, name .. " is locked", true
    end
    if btn:GetAttribute("Selected") then
        return true
    end
    for _ = 1, 3 do
        cashPause(0.1, 0.25)
        cashPress(btn)
        local t0 = os.clock()
        while os.clock() - t0 < 0.8 do
            task.wait(0.05)
            if btn:GetAttribute("Selected") then
                if not last then -- (the last button of the order: nothing left to add, it is submitted right away)
                    cashPause(0.4, 0.7)
                end
                return true
            end
        end
    end
    return false, name .. " could not be selected"
end

local function cashPickSideOrDrink(gui, state, tray, pageName, item, last)
    if not cashSelectTab(gui, state, pageName) then
        return false, "could not open the " .. pageName .. " tab"
    end
    local page = gui.Pages:FindFirstChild(pageName)
    local function firstUnlocked(group, skipName)
        local grp = page:FindFirstChild(group)
        for _, b in ipairs(grp and grp:GetChildren() or {}) do
            if b:IsA("GuiButton") and b.Name ~= skipName then
                local ov = b:FindFirstChild("Overlay")
                if not (ov and ov.Visible) then
                    return b.Name
                end
            end
        end
    end
    local substituted
    local typeName, sizeName = item.name, item.size
    local ok, why, locked = cashPickRadio(page, "Type", typeName)
    if not ok and locked then
        local alt = firstUnlocked("Type", typeName)
        if not alt then
            return false, why
        end
        warn("[Legit Farm Job] cashier: " .. typeName .. " is locked, using " .. alt .. " instead")
        typeName, substituted = alt, true
        ok, why = cashPickRadio(page, "Type", typeName)
    end
    if not ok then
        return false, why
    end
    ok, why, locked = cashPickRadio(page, "Size", sizeName, last)
    if not ok and locked then
        local alt = firstUnlocked("Size", sizeName)
        if not alt then
            return false, why
        end
        warn("[Legit Farm Job] cashier: size " .. sizeName .. " is locked, using " .. alt .. " instead")
        sizeName, substituted = alt, true
        ok, why = cashPickRadio(page, "Size", sizeName, last)
    end
    if not ok then
        return false, why
    end
    local folder = tray:FindFirstChild(pageName)
    local t0 = os.clock()
    while os.clock() - t0 < 1.5 do
        local m = folder and folder:FindFirstChild(typeName)
        if m and m:GetAttribute("Size") == sizeName then
            return true, nil, substituted
        end
        task.wait(0.05)
    end
    return false, pageName .. " is not on the tray"
end

local function cashBuild(gui, state, station, npc, order)
    local tray = station:FindFirstChild("FoodTargets")
    local burgerTray = tray and tray:FindFirstChild("Burger")
    if not (burgerTray and tray:FindFirstChild("Side") and tray:FindFirstChild("Drink")) then
        return false, "no tray"
    end
    for _, f in ipairs(tray:GetChildren()) do
        if #f:GetChildren() > 0 then
            return false, "tray not empty"
        end
    end
    cashStatus("Listening to the order")
    if not cashWaitSaid(gui, state, npc, 1) then
        return false, "customer left"
    end
    cashPause(0.6, 1.1)
    cashStatus("Building the burger")
    if not cashSelectTab(gui, state, "Burger") then
        return false, "could not open the Burger tab"
    end
    local ing = gui.Pages.Burger:FindFirstChild("Ingredients")
    local ok, why = cashAddIngredient(ing, burgerTray, "Bottom Bun [Raw]")
    if not ok then
        return false, why
    end
    local degraded, skipped = false, {}
    for _, item in ipairs(order.burger) do
        for n = 1, item.count do
            if not cashAlive(state, npc) then
                return false, "customer left"
            end
            cashStatus(string.format("Adding %s (%d/%d)", (item.name:gsub(" %b[]", "")), n, item.count))
            local locked
            ok, why, locked = cashAddIngredient(ing, burgerTray, item.name)
            if not ok and locked then
                warn("[Legit Farm Job] cashier: " .. item.name .. " is locked, leaving it out")
                skipped[item.name], degraded = true, true
                break
            end
            if not ok then
                return false, why
            end
        end
    end
    ok, why = cashAddIngredient(ing, burgerTray, "Top Bun [Raw]")
    if not ok then
        return false, why
    end
    cashStatus("Listening to the side")
    if not cashWaitSaid(gui, state, npc, 2) then
        return false, "customer left"
    end
    cashStatus("Adding " .. (order.side.name:gsub(" %b[]", "")))
    local sub
    ok, why, sub = cashPickSideOrDrink(gui, state, tray, "Side", order.side, not order.drink)
    if not ok then
        return false, why
    end
    degraded = degraded or sub == true
    if order.drink then
        cashStatus("Listening to the drink")
        if not cashWaitSaid(gui, state, npc, 3) then
            return false, "customer left"
        end
        cashStatus("Adding " .. order.drink.name)
        ok, why, sub = cashPickSideOrDrink(gui, state, tray, "Drink", order.drink, true)
        if not ok then
            return false, why
        end
        degraded = degraded or sub == true
    end
    for _, item in ipairs(order.burger) do
        if cashCount(burgerTray, item.name) ~= (skipped[item.name] and 0 or item.count) then
            return false, "burger on the tray does not match"
        end
    end
    return true, nil, degraded
end

local function cashTaken(station)
    local ok, free = pcall(function()
        return JobHandler:CanUseWorkstation(station, LocalPlayer)
    end)
    if ok and free == false then
        return true
    end
    local sp = station:FindFirstChild("StationPart")
    if sp then
        for _, plr in ipairs(Players:GetPlayers()) do
            local root = plr ~= LocalPlayer and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
            if root and (Vector3.new(root.Position.X, 0, root.Position.Z) - Vector3.new(sp.Position.X, 0, sp.Position.Z)).Magnitude < 2.5
                and math.abs(root.Position.Y - sp.Position.Y) < 8 then
                return true
            end
        end
    end
    return false
end

-- walk to a register and use it
local function cashEnter()
    local char, hum, root = getChar()
    if not hum then
        cashStatus("Waiting for character")
        task.wait(1)
        return
    end
    local env = workspace:FindFirstChild("Environment")
    local ws = env
    for _, n in ipairs({ "Locations", "City", "BloxBurgers", "Interior", "ScriptableObjects", "Cashier", "Workstations" }) do
        ws = ws and ws:FindFirstChild(n)
    end
    if not ws then
        cashStatus("Cashier registers not found, waiting")
        task.wait(2)
        return
    end
    local now = os.clock()
    local list = {}
    local anyTaken = false
    for _, s in ipairs(ws:GetChildren()) do
        local ip = s:FindFirstChild("InteractionPoint")
        if ip and not (cashStationBad[s] and cashStationBad[s] > now) then
            if cashTaken(s) then
                anyTaken = true -- someone else is at it: skipped
            else
                table.insert(list, { s = s, ip = ip, d = (ip:GetPivot().Position - root.Position).Magnitude })
            end
        end
    end
    table.sort(list, function(a, b)
        return a.d < b.d
    end)
    if #list == 0 then
        cashStatus(anyTaken and "All registers are taken, waiting" or "No free register, waiting")
        task.wait(1.5)
        return
    end
    local pick = list[1]
    cashStatus("Walking to a register")
    local ipPos = pick.ip:GetPivot().Position
    local reached = false
    local walkStart = os.clock()
    local startedInside = iceInsideArea(root.Position)
    walkAgents = CASH_AGENTS
    walkAbort = function()
        local _, _, r = getChar()
        return os.clock() - walkStart > 45 or (startedInside and r ~= nil and not iceInsideArea(r.Position))
            or cashTaken(pick.s)
    end
    walkProgress = nil
    for _, off in ipairs({ { 3, 0 }, { 4, 0 }, { 3, 2 }, { 3, -2 }, { 5, 0 } }) do
        if not (running and farming) then
            walkAbort, walkAgents = nil, nil
            return
        end
        local floor = floorBelow(ipPos.X - off[1], ipPos.Y, ipPos.Z + off[2], { char, pick.ip })
        if floor then
            local ok = walkTo(floor, true)
            if ok then
                reached = true
                break
            end
        end
    end
    walkAbort, walkProgress, walkAgents = nil, nil, nil
    if not reached then
        cashStationBad[pick.s] = os.clock() + 30
        cashStatus("Can't reach a register, trying another")
        task.wait(0.5)
        return
    end
    cashStatus("Using the register")
    local cb
    for _ = 1, 10 do
        local reg = getInteractRegistry()
        local entry = reg and reg[pick.ip]
        local gens = entry and entry[1]
        for _, gen in ipairs(type(gens) == "table" and gens or {}) do
            if type(gen) == "function" then
                local ok, text, _, f = pcall(gen)
                if ok and text and type(f) == "function" then
                    cb = f
                    break
                end
            end
        end
        if cb then
            break
        end
        task.wait(0.2)
    end
    if not cb then
        cashStationBad[pick.s] = os.clock() + 20
        cashStatus("Register is not available, trying another")
        return
    end
    if not iceCall(cb) then
        return
    end
    local t0 = os.clock()
    while running and farming and os.clock() - t0 < 8 and not cashWeld() do
        task.wait(0.2)
    end
    if not cashWeld() then
        cashStationBad[pick.s] = os.clock() + 20
        cashStatus("Could not use the register, trying another")
        return
    end
    t0 = os.clock()
    while running and farming and os.clock() - t0 < 6 do
        local _, gui = cashSession()
        if gui then
            break
        end
        task.wait(0.2)
    end
end

function cashStep()
    if not farming then
        task.wait(0.3)
        return
    end
    if not isWorkingJob(CASH_ID) then
        cashStatus("Start the Fast Food Worker job first")
        task.wait(1)
        return
    end
    local _, hum = getChar()
    if not hum then
        cashStatus("Waiting for character")
        task.wait(1)
        return
    end
    if not cashWeld() then
        cashEnter()
        return
    end
    local _, gui, state, station = cashSession()
    if not (gui and station) then
        cashStatus("Opening the register")
        task.wait(0.3)
        return
    end
    local npc = state and state.Customer
    if not npc or cashDone[npc] or (cashBad[npc] and cashBad[npc] > os.clock()) then
        cashStatus("Waiting for customer")
        task.wait(0.15)
        return
    end
    cashSeen[npc] = cashSeen[npc] or os.clock()
    local order, why, detail = cashParse(gui, state)
    if not order then
        if why == "unknown" then
            warn("[Legit Farm Job] cashier: unknown order item (" .. tostring(detail) .. ")")
            cashStatus("Unknown order item, see console")
            cashBad[npc] = os.clock() + 30
        else
            cashStatus("Listening to the order")
            if os.clock() - cashSeen[npc] > 8 and gui.RepeatButton and gui.RepeatButton:GetAttribute("CanRepeat") then
                cashStatus("Asking to repeat the order")
                cashPress(gui.RepeatButton)
                cashSeen[npc] = os.clock()
            end
            task.wait(0.2)
        end
        return
    end
    cashStatus("Order: " .. cashDescribe(order))
    local function anyLocked()
        local function isLocked(btn)
            local ov = btn and btn:FindFirstChild("Overlay")
            return ov ~= nil and ov.Visible
        end
        local ing = gui.Pages.Burger:FindFirstChild("Ingredients")
        for _, it in ipairs(order.burger) do
            local f = ing and ing:FindFirstChild(it.name)
            if isLocked(f and f:FindFirstChild("Button")) then
                return true
            end
        end
        for kind, pg in pairs({ side = "Side", drink = "Drink" }) do
            local it = order[kind]
            local types = it and gui.Pages:FindFirstChild(pg) and gui.Pages[pg]:FindFirstChild("Type")
            if types and isLocked(types:FindFirstChild(it.name)) then
                return true
            end
        end
        return false
    end
    if not cashAsked[npc] and anyLocked() then
        cashAsked[npc] = true
        cashStatus("Ordered item is locked, asking to repeat")
        local tw = os.clock()
        while cashAlive(state, npc) and os.clock() - tw < 20 and not select(2, cashHeard(gui, state, npc)) do
            task.wait(0.1)
        end
        if cashAlive(state, npc) and gui.RepeatButton:GetAttribute("CanRepeat") then
            cashPress(gui.RepeatButton)
            task.wait(0.3)
        end
        return
    end
    local ok, reason, degraded = cashBuild(gui, state, station, npc, order)
    if not (running and farming) then
        return
    end
    if not ok then
        warn("[Legit Farm Job] cashier: " .. tostring(reason))
        cashStatus("Stuck (" .. tostring(reason) .. "), resetting the register")
        cashBad[npc] = os.clock() + 3
        cashLeave()
        task.wait(0.5)
        return
    end
    cashStatus("Waiting for the customer to finish")
    local tWait = os.clock()
    while cashAlive(state, npc) and os.clock() - tWait < 20 do
        local _, finished = cashHeard(gui, state, npc)
        if finished then
            break
        end
        task.wait(0.1)
    end
    if not cashAlive(state, npc) then
        return
    end
    -- a brief look at the finished order before the checkmark (the old 0.9-1.5 s pause here stays gone)
    cashPause(0.35, 0.6)
    cashStatus("Confirming order")
    cashPress(gui.Tabs:FindFirstChild("Confirm"))
    local t0 = os.clock()
    while running and farming and os.clock() - t0 < 10 do
        local _, g2, st2 = cashSession()
        if not (g2 and st2 == state) then
            break
        end
        task.wait(0.05)
    end
    task.wait(0.1)
    cashDone[npc] = true
    local c = gui.Checkmark.BackgroundColor3
    local accepted = math.abs(c.R - CASH_GREEN.R) < 0.05 and math.abs(c.G - CASH_GREEN.G) < 0.05 and math.abs(c.B - CASH_GREEN.B) < 0.05
    if order.tentative then
        cashLearned[order.tentative.id] = accepted and { "burger", order.tentative.name } or { "rejected" }
    end
    if accepted then
        cashStatus(degraded and "Order handed over (locked item replaced)" or "Order served")
    else
        warn("[Legit Farm Job] cashier: the server rejected the order " .. cashDescribe(order))
        cashStatus("Order rejected, next customer")
    end
    task.wait(0.2)
end
end

-- Fast Food Worker - Burger Cook
NC.cook = (function()
    local C = {}
    local COOK_ID = CASH_ID
    local ICON = {
        ["14358866788"] = "Meat Patty [Cooked]",
        ["14358886220"] = "Plantbased Patty [Cooked]",
        ["14358881866"] = "Cheese [Chopped]",
        ["14358865402"] = "Lettuce [Chopped]",
        ["14358884748"] = "Tomato [Chopped]",
        ["14358879589"] = "Onion [Chopped]",
        -- side icons on the order screen
        ["14467423053"] = "Fries",
        ["14467509651"] = "Mozarella Sticks",
        ["14467511580"] = "Onion Rings",
    }
    local COOK_AGENTS = {
        { AgentRadius = 1, AgentHeight = 4, AgentCanJump = false },
        { AgentRadius = 0.5, AgentHeight = 4, AgentCanJump = false },
    }
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end
    local IM, LF, DS, MouseIgnore
    local hooked, origCast, origLaunch = false, nil, nil
    local autoJumpWas
    local aim = nil
    local lastProgress, lastStep = os.clock(), 0
    local handlerCache, stopDragFn = nil, nil
    local badOrder, failCount, warnedIcon = {}, {}, {}
    local side, sideFails = 2, 0 -- the side worked last (1 right, 2 left): the right side goes first
    local ReplicatedModules = ReplicatedStorage:FindFirstChild("Modules")

    local function alive()
        return running and farming and isWorkingJob(COOK_ID)
    end

    local function progress()
        lastProgress = os.clock()
    end

    local pace = 1

    local function pause(a, b)
        local t = (a + math.random() * (b - a)) * pace
        local t0 = os.clock()
        while os.clock() - t0 < t and running and farming do
            task.wait(0.03)
        end
    end

    local function unsafe(msg)
        farming = false
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(false)
            end)
        end
        outerSetStatus(msg)
    end

    local function gameSafe(fn)
        if DataService.FireServer ~= origFireServer or DataService.InvokeServer ~= origInvokeServer then
            return false
        end
        if type(fn) ~= "function" or (isexecutorclosure and isexecutorclosure(fn)) then
            return false
        end
        local env = getfenv(fn)
        local src = env and env.script
        return typeof(src) == "Instance" and src.Parent ~= nil
            and (src:IsDescendantOf(PlayerModules) or (ReplicatedModules ~= nil and src:IsDescendantOf(ReplicatedModules)))
    end

    local function init()
        if IM and LF and DS and MouseIgnore then
            return true
        end
        pcall(function()
            IM = require(PlayerModules:WaitForChild("_Input", 5):WaitForChild("InputManager", 5))
            LF = require(PlayerModules:WaitForChild("_UI", 5):WaitForChild("MinigameHandler", 5):WaitForChild("LineFollow", 5))
            DS = require(ReplicatedModules:WaitForChild("_Utilities", 5):WaitForChild("DragService", 5))
            MouseIgnore = workspace:WaitForChild("MouseIgnore", 5)
        end)
        return IM ~= nil and LF ~= nil and DS ~= nil and MouseIgnore ~= nil
    end

    local function installHooks()
        if hooked then
            return
        end
        hooked = true
        origCast = IM.CastMouseRay
        IM.CastMouseRay = function(self, mouse, ignore, dist, flag)
            local a = aim
            if a and mouse then
                if type(ignore) == "table" and table.find(ignore, a.part) then
                    return nil
                end
                return a.part, a.pos, Vector3.yAxis
            end
            return origCast(self, mouse, ignore, dist, flag)
        end
        origLaunch = LF.LaunchGame
        LF.LaunchGame = function(self, cb, ...)
            local res = table.pack(origLaunch(self, cb, ...))
            task.delay(2.2 + math.random() * 1.1, function()
                if hooked and farming and LF:IsRunning() then
                    pcall(cb)
                    pcall(function()
                        LF:Cleanup()
                    end)
                end
            end)
            return table.unpack(res, 1, res.n)
        end
    end

    local function removeHooks()
        if not hooked then
            return
        end
        hooked = false
        aim = nil
        pcall(function()
            IM.CastMouseRay = origCast
            LF.LaunchGame = origLaunch
        end)
    end

    -- Stations
    local function kitchen()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "City", "BloxBurgers", "Interior", "ScriptableObjects", "Kitchen" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    local function lineCook()
        local ok, mod = pcall(function()
            return JobHandler:GetCurJobModule()
        end)
        local lc = ok and mod and mod.BloxBurgersLineCook
        local ws = type(lc) == "table" and lc.WorkStations
        if ws and ws.Assembly and ws.Assembly.Assembly_01 and ws.Assembly.Assembly_01.StationModel then
            return lc
        end
    end

    local function stationOf(lc, root, idx)
        local r = lc.WorkStations[root]
        return r and r[root .. "_0" .. idx]
    end

    local function aiOf(st)
        return st.StationModel:FindFirstChild("ActiveIngredients")
    end

    local function myWeld()
        local char = LocalPlayer.Character
        if not char then
            return nil
        end
        local ok, w = pcall(function()
            return JobHandler.Shared.AttachService:GetAttachWeld(char)
        end)
        return ok and w or nil
    end

    local function atStation(st)
        local w = myWeld()
        return w ~= nil and w.Part1 == st.StationPart
    end

    local function playersAround(st)
        local out = {}
        local ap = st.AttachPosition
        local lt = st.LookTarget
        local f = typeof(lt) == "Instance" and Vector3.new(lt.Position.X - ap.X, 0, lt.Position.Z - ap.Z) or Vector3.new(0, 0, 3.5)
        local fd = f.Magnitude
        f = fd > 0.1 and f.Unit or Vector3.new(0, 0, 1)
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer and plr.Character then
                local kind
                local ok, w = pcall(function()
                    return JobHandler.Shared.AttachService:GetAttachWeld(plr.Character)
                end)
                if ok and w and w.Part1 == st.StationPart then
                    kind = "using"
                else
                    local r = plr.Character:FindFirstChild("HumanoidRootPart")
                    if r and math.abs(r.Position.Y - ap.Y) < 9 then
                        local d = Vector3.new(r.Position.X - ap.X, 0, r.Position.Z - ap.Z)
                        local along = d:Dot(f)
                        if d.Magnitude < 2.2 then
                            kind = "at"
                        elseif along > fd + 0.5 and d.Magnitude < 9 and (d - f * along).Magnitude < 6 then
                            kind = "opposite"
                        elseif d.Magnitude < 6.5 then
                            kind = "next"
                        end
                    end
                end
                if kind then
                    table.insert(out, { plr = plr, kind = kind })
                end
            end
        end
        return out
    end

    local function takenByOther(st)
        for _, e in ipairs(playersAround(st)) do
            if e.kind == "using" or e.kind == "at" then
                return true, e.plr.DisplayName
            end
        end
        return false
    end

    local function crowd(st)
        local n = 0
        for _, e in ipairs(playersAround(st)) do
            if e.kind == "next" or e.kind == "opposite" then
                n += 1
            end
        end
        return n
    end

    local function callbackFor(obj, wanted)
        local reg = getInteractRegistry()
        local entry = reg and reg[obj]
        local gens = entry and entry[1]
        if type(gens) ~= "table" then
            return nil
        end
        for _, gen in ipairs(gens) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text and type(cb) == "function" and (not wanted or text == wanted) then
                    return cb, text
                end
            end
        end
    end

    local function findStopDrag()
        if stopDragFn then
            return stopDragFn
        end
        -- DragService's own Disable calls it: read from there (live: the scan of every function was a 120 ms freeze in
        -- the middle of the first drag); the scan only stays as a fallback
        local okU, ups = pcall(debug.getupvalues, DS.Disable)
        for _, f in pairs(okU and ups or {}) do
            if type(f) == "function" and not isexecutorclosure(f) and debug.info(f, "n") == "stopDrag" then
                stopDragFn = f
                return f
            end
        end
        for _, f in ipairs(getgc()) do
            if type(f) == "function" and islclosure(f) and not isexecutorclosure(f) and debug.info(f, "n") == "stopDrag" then
                local s = debug.info(f, "s")
                if type(s) == "string" and s:find("DragService", 1, true) then
                    stopDragFn = f
                    return f
                end
            end
        end
    end

    local function findSpawnHandler(st)
        local ai = aiOf(st)
        local function isHandler(f)
            if type(f) ~= "function" or not islclosure(f) or isexecutorclosure(f) then
                return false
            end
            local s = debug.info(f, "s")
            if type(s) ~= "string" or not s:find("BloxBurgersLineCook", 1, true) then
                return false
            end
            local hasAi, hasIng = false, false
            for _, v in pairs(debug.getupvalues(f)) do
                if v == ai then
                    hasAi = true
                elseif typeof(v) == "Instance" and v.Name == "Ingredients" then
                    hasIng = true
                end
            end
            return hasAi and hasIng
        end
        -- the handler is the station's own InputBegan connection: looked up there (0.2 ms). Live: the scan of every
        -- function (25-75 ms) ran on the first drag at every station, a 70-104 ms frame each time; it only stays as a
        -- fallback. (which identity shows the connections' functions depends on the executor)
        local best
        local was = getIdentity and getIdentity()
        for _, id in ipairs({ was or 8, 8, 2 }) do
            if setIdentity then
                pcall(setIdentity, id)
            end
            local okC, conns = pcall(getconnections, game:GetService("UserInputService").InputBegan)
            for _, c in ipairs(okC and conns or {}) do
                local okF, f = pcall(function()
                    return c.Function
                end)
                if okF and isHandler(f) then
                    best = f
                end
            end
            if best then
                break
            end
        end
        if setIdentity and was then
            pcall(setIdentity, was)
        end
        if best then
            return best
        end
        local okPool, pool = pcall(function()
            return filtergc("function", { IgnoreExecutor = true })
        end)
        if not (okPool and type(pool) == "table") then
            pool = getgc()
        end
        for _, f in ipairs(pool) do
            if isHandler(f) then
                best = f
            end
        end
        return best
    end

    local function dragContainer()
        for _, v in pairs(debug.getupvalues(DS.Enable)) do
            if typeof(v) == "Instance" then
                return v
            end
        end
    end

    local function dropObj(st)
        local f = findStopDrag()
        if f then
            if not gameSafe(f) then
                unsafe("Stopped: unsafe cook state")
                return
            end
            pcall(f)
        elseif st and aiOf(st) then
            pcall(function()
                DS:Enable(aiOf(st))
            end)
        end
        aim = nil
    end

    local function ensureDrag(st)
        local ai = aiOf(st)
        if ai and dragContainer() ~= ai then
            pcall(function()
                DS:Enable(ai)
            end)
        end
        handlerCache = nil
    end

    local function leave(st)
        if not (running and farming) then
            return myWeld() == nil
        end
        if DS and DS:GetDraggedObject() then
            dropObj(st)
        end
        for _ = 1, 3 do
            if not myWeld() then
                return true
            end
            local _, hum = getChar()
            if not hum then
                return false
            end
            hum.Jump = true
            local t0 = os.clock()
            while os.clock() - t0 < 1.5 and myWeld() do
                task.wait(0.03)
            end
        end
        return myWeld() == nil
    end

    local lastSettle = -100
    local function settle()
        local _, hum = getChar()
        local t0 = os.clock()
        while hum and hum.FloorMaterial ~= Enum.Material.Air and os.clock() - t0 < 0.3 and running and farming do
            task.wait(0.02)
        end
        t0 = os.clock()
        while hum and hum.FloorMaterial == Enum.Material.Air and os.clock() - t0 < 1.5 and running and farming do
            task.wait(0.03)
        end
        task.wait(0.06)
        lastSettle = os.clock()
    end

    local areaBoxes, areaBoxesT
    local function areaList()
        if areaBoxes and os.clock() - areaBoxesT < 5 then
            return areaBoxes
        end
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "City", "BloxBurgers", "Interior" }) do
            n = n and n:FindFirstChild(name)
        end
        local out = {}
        for _, name in ipairs({ "_Kitchen", "_Freezer" }) do
            local m = n and n:FindFirstChild(name)
            if m and m:IsA("Model") then
                local cf, sz = m:GetBoundingBox()
                table.insert(out, { cf = cf, sz = sz })
            end
        end
        areaBoxes, areaBoxesT = out, os.clock()
        return out
    end

    local function inKitchenArea(p, margin)
        local list = areaList()
        if #list == 0 then
            return true
        end
        for _, b in ipairs(list) do
            local rel = b.cf:PointToObjectSpace(p)
            if math.abs(rel.X) <= b.sz.X / 2 + (margin or 0) and math.abs(rel.Z) <= b.sz.Z / 2 + (margin or 0) then
                return true
            end
        end
        return false
    end

    local function pathStaysInside(path)
        local seenInside = false
        local last
        for _, w in ipairs(path:GetWaypoints()) do
            last = w
            if inKitchenArea(w.Position, 0.6) then
                seenInside = true
            elseif seenInside then
                return false -- leaves the kitchen / stock room
            end
        end
        return last ~= nil and seenInside and inKitchenArea(last.Position, 0.6)
    end

    local plainWalkTo = walkTo
    local function walkToStep(target, strict)
        local ok, why = plainWalkTo(target, strict)
        if ok or why ~= "no path" then
            return ok, why
        end
        local char0, _, root0 = getChar()
        if not root0 then
            return false, "no path"
        end
        local gp = RaycastParams.new()
        gp.FilterType = Enum.RaycastFilterType.Exclude
        gp.FilterDescendantsInstances = { char0 }
        local below = workspace:Raycast(root0.Position, Vector3.new(0, -12, 0), gp)
        local onLedge = below and root0.Position.Y - below.Position.Y > 4
        if not (onLedge or os.clock() - lastSettle < 3) then
            return false, "no path"
        end
        local lcw = lineCook()
        local near
        for _, group in pairs(lcw and lcw.WorkStations or {}) do
            for _, s in pairs(group) do
                if not near or (s.AttachPosition - root0.Position).Magnitude < (near - root0.Position).Magnitude then
                    near = s.AttachPosition
                end
            end
        end
        if near and computePath(root0.Position, near, true) then
            return false, "no path"
        end
        for _, off in ipairs({ Vector3.new(3, 0, 0), Vector3.new(-3, 0, 0), Vector3.new(0, 0, 3), Vector3.new(0, 0, -3) }) do
            local _, hum1, root1 = getChar()
            if not (hum1 and root1 and running and farming) then
                break
            end
            if inKitchenArea(root1.Position + off, 0) then
                hum1:MoveTo(root1.Position + off)
                local t1 = os.clock()
                while running and farming and os.clock() - t1 < 0.9 do
                    task.wait(0.05)
                end
                settle()
                ok, why = plainWalkTo(target, strict)
                if ok or why ~= "no path" then
                    return ok, why
                end
            end
        end
        return false, "no path"
    end

    local function walkTo(target, strict)
        walkPathOK = pathStaysInside
        local res = table.pack(pcall(walkToStep, target, strict))
        walkPathOK = nil
        if not res[1] then
            error(res[2], 0)
        end
        return res[2], res[3]
    end

    local function enter(lc, st, label)
        if myWeld() then
            if atStation(st) and lc.CurrentWorkStationName == st.RootName and lc.CurrentWorkStationIndexName == st.Name then
                return true
            end
            leave(st)
            if myWeld() then
                warn("[Legit Farm Job] cook: still attached after the jump, letting go of the station with the game's detach")
                pcall(function()
                    JobHandler.Modules.CharacterHandler:Detach()
                end)
            end
            settle()
        end
        local busyBy = select(2, takenByOther(st))
        if busyBy then
            setStatus(busyBy .. " is at " .. label .. ", doing something else")
            return false, "taken"
        end
        local n = crowd(st)
        setStatus((n > 0 and (n .. " player(s) next to " .. label .. ", walking to ") or "Walking to ") .. label)
        walkAgents = COOK_AGENTS
        local nextCheck, someone = 0, false
        walkAbort = function()
            local now = os.clock()
            if now >= nextCheck then
                nextCheck = now + 0.5
                someone = takenByOther(st)
            end
            return someone
        end
        local ok = walkTo(st.AttachPosition, true)
        walkAbort, walkAgents = nil, nil
        if someone then
            return false, "taken"
        end
        if not ok then
            local _, _, r0 = getChar()
            warn("[Legit Farm Job] cook: no path from " .. tostring(r0 and r0.Position) .. " to " .. label .. " " .. tostring(st.AttachPosition))
            return false, "no path"
        end
        local okHeld, held = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        if okHeld and held and held.Name == "Closed Cardboard Box" then
            pcall(function()
                JobHandler.Shared.EquipmentService:UnequipItem(LocalPlayer, "Closed Cardboard Box", true)
            end)
            task.wait(0.6)
        end
        local cb
        for _ = 1, 10 do
            cb = callbackFor(st.StationModel:FindFirstChild("InteractionRoot"))
            if cb then
                break
            end
            task.wait(0.2)
        end
        if not cb then
            return false, takenByOther(st) and "taken" or "no prompt"
        end
        setStatus("Using " .. label)
        if not iceCall(cb) then
            return false, "unsafe"
        end
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 8 and not atStation(st) do
            task.wait(0.1)
        end
        if not atStation(st) then
            return false, "no weld"
        end
        t0 = os.clock()
        while alive() and os.clock() - t0 < 4 and lc.CurrentWorkStationName ~= st.RootName do
            task.wait(0.1)
        end
        ensureDrag(st)
        progress()
        return true
    end

    -- Containers and ingredients
    local function container(st, name)
        local c = st.StationModel:FindFirstChild("Containers")
        local m = c and (c:FindFirstChild(name) or (c:FindFirstChild("Restockable") and c.Restockable:FindFirstChild(name)))
        if not m then
            local cc = st.StationModel:FindFirstChild("Containers_Cooked")
            m = cc and cc:FindFirstChild(name)
        end
        return m
    end

    local function amountOf(st, name)
        local m = container(st, name)
        return m and (m:GetAttribute("Amount") or 0) or 0
    end

    local function freeTarget(ai, name)
        for _, t in ipairs(ai:GetChildren()) do
            if t.Name == name and t:GetAttribute("Occupied") ~= true then
                local busy = false
                for _, c in ipairs(t:GetChildren()) do
                    if c:IsA("Part") and c:GetAttribute("ModelVariant") then
                        busy = true
                    end
                end
                if not busy then
                    return t
                end
            end
        end
    end

    -- Drag primitives
    local function spawnObj(st, model)
        local fill = model and model:FindFirstChild("Fill")
        if not fill then
            return nil
        end
        if DS:GetDraggedObject() then
            dropObj(st)
            task.wait(0.1)
        end
        handlerCache = handlerCache or findSpawnHandler(st)
        local h = handlerCache
        if not h then
            return nil
        end
        if not gameSafe(h) then
            unsafe("Stopped: unsafe cook state")
            return nil
        end
        -- a minigame still open never blocks the next ingredient for good: after 5 s it is closed with the game's own
        -- Cleanup
        local tLF = os.clock()
        while LF:IsRunning() and alive() do
            if os.clock() - tLF > 5 then
                warn("[Legit Farm Job] cook: a minigame stayed open for 5 s, it is closed")
                pcall(function()
                    LF:Cleanup()
                end)
                break
            end
            task.wait(0.05)
        end
        -- the game's take is over when its handler returns (it asks the server, waits up to 5 s for the item, drags it).
        -- Live: a Top Bun take that came back with nothing was waited on for the full 4 s and failed the step. So a take
        -- that is over with nothing in the hand is asked for once more right away, and one still going is waited for
        local obj
        for _ = 1, 2 do
            aim = { part = fill, pos = fill.Position + Vector3.new(0, 0.2, 0) }
            local answered = false
            task.spawn(function()
                pcall(h, { UserInputType = Enum.UserInputType.MouseButton1, KeyCode = Enum.KeyCode.Unknown })
                answered = true
            end)
            local t0 = os.clock()
            while os.clock() - t0 < 6 do
                obj = DS:GetDraggedObject()
                if obj and obj.Parent then
                    break
                end
                obj = nil
                if answered then
                    break
                end
                task.wait(0.03)
            end
            if obj or not answered or not alive() then
                break
            end
            pause(0.25, 0.4)
        end
        if not obj then
            aim = nil
        else
            pause(0.12, 0.3)
        end
        return obj
    end

    local function grab(st, obj)
        if DS:GetDraggedObject() then
            dropObj(st)
            task.wait(0.1)
        end
        pcall(function()
            DS:DragObject(obj)
        end)
        local t0 = os.clock()
        while os.clock() - t0 < 1 and DS:GetDraggedObject() ~= obj do
            task.wait(0.03)
        end
        return DS:GetDraggedObject() == obj
    end

    local function snapPos(obj, tgt, onItem)
        local mdl = obj:FindFirstChildOfClass("Model")
        local half = (mdl and mdl:GetExtentsSize().Y or 0.2) * 0.5
        local base
        if onItem then
            local om = tgt:FindFirstChild("ObjectModel") or tgt:FindFirstChildOfClass("Model")
            local h = 0.4
            if om then
                local sa = om:GetAttribute("SizeAxis")
                h = sa and math.abs(sa:Dot(om:GetExtentsSize())) or om:GetExtentsSize().Y
            end
            base = tgt.Position + Vector3.new(0, h * 0.5, 0)
        else
            base = tgt.Position + Vector3.new(0, math.min(tgt.Size.X, tgt.Size.Y, tgt.Size.Z) * 0.5, 0)
        end
        return base + Vector3.new(0, half, 0)
    end

    local function moveObj(obj, tgt, onItem)
        local pos = snapPos(obj, tgt, onItem)
        local from = obj.Position
        local dur = math.clamp((pos - from).Magnitude * 0.06, 0.25, 0.7) * (0.9 + math.random() * 0.3) * pace
        local t0 = os.clock()
        while alive() and obj.Parent do
            local a = math.min((os.clock() - t0) / dur, 1)
            aim = { part = tgt, pos = from:Lerp(pos, a * a * (3 - 2 * a)) }
            if a >= 1 then
                break
            end
            RunService.Heartbeat:Wait()
        end
        aim = { part = tgt, pos = pos }
        t0 = os.clock()
        while alive() and os.clock() - t0 < 2.5 and obj.Parent and (obj.Position - pos).Magnitude > 0.07 do
            task.wait(0.03)
        end
        return obj.Parent ~= nil and (obj.Position - pos).Magnitude <= 0.2
    end

    local function dropInto(st, obj, tgt, onItem)
        local ok = moveObj(obj, tgt, onItem)
        pause(0.12, 0.28) -- a short look before letting go
        dropObj(st)
        pause(0.1, 0.25)
        return ok
    end

    local function trashObj(st, obj)
        local k = kitchen()
        local cans = k and k:FindFirstChild("TrashCans") and k.TrashCans:FindFirstChild("0" .. st.Index)
        local area = cans and cans:FindFirstChild(st.RootName == "Assembly" and "Assembly" or "Frying")
        local hover = area and area:FindFirstChild("HoverArea")
        if not (hover and obj.Parent and grab(st, obj)) then
            return false
        end
        aim = { part = hover, pos = hover.Position }
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 2.5 and obj.Parent and (obj.Position - hover.Position).Magnitude > 1.2 do
            task.wait(0.03)
        end
        task.wait(0.15)
        dropObj(st)
        t0 = os.clock()
        while os.clock() - t0 < 2.5 and obj.Parent do
            task.wait(0.1)
        end
        return obj.Parent == nil
    end

    local function clean(st, keepBurgers)
        local ai = aiOf(st)
        if not ai then
            return
        end
        local junk = {}
        for _, c in ipairs(ai:GetChildren()) do
            if c:IsA("Part") and (c:GetAttribute("ModelVariant") or c:GetAttribute("FinishedBurger")) then
                table.insert(junk, c) -- loose item
            elseif c:IsA("Part") and c.Name ~= "Fryer" and c.Name ~= "Tray" then
                for _, d in ipairs(c:GetChildren()) do
                    if d:IsA("Part") and (d:GetAttribute("ModelVariant") or (d:GetAttribute("FinishedBurger") and not keepBurgers)) then
                        if not (st.RootName == "Chopping" or (st.RootName == "DeepFrying" and c.Name == "Tray")) then
                            table.insert(junk, d) -- stack / wrong burger sitting on a target
                        end
                    end
                end
            elseif c.Name == "Fryer" then
                for _, d in ipairs(c:GetChildren()) do
                    if d:IsA("Part") and d:GetAttribute("ModelVariant") == "Burned" then
                        table.insert(junk, d)
                    end
                end
            end
        end
        for _, obj in ipairs(junk) do
            if not alive() or not atStation(st) then
                return
            end
            trashObj(st, obj)
            pause(0.1, 0.25)
        end
    end

    -- Restocking
    local function equippedName()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e and e.Name or nil
    end

    local function groundBelow(x, y, z, ignore)
        local top = 2.1
        local lc = lineCook()
        local low
        for _, group in pairs(lc and lc.WorkStations or {}) do
            for _, s in pairs(group) do
                low = low and math.min(low, s.AttachPosition.Y) or s.AttachPosition.Y
            end
        end
        if low then
            top = low + 0.7
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignore
        local from = Vector3.new(x, y + 1, z)
        for i = 1, 8 do
            local hit = workspace:Raycast(from, Vector3.new(0, -30, 0), params)
            if not hit then
                return nil
            end
            if hit.Position.Y <= top then
                return hit.Position, i == 1 -- (second value: open floor, nothing above it)
            end
            from = hit.Position - Vector3.new(0, 0.1, 0)
        end
    end

    -- openOnly: only spots with nothing above them. Seen live (restocking the patties at Frying_02): the first spot tried
    -- (3 studs behind the bin) was floor under the station's "Shell" at 5.8; walking there climbed onto the grill
    local function walkNear(pos, openOnly)
        local _, _, root = getChar()
        if not root then
            return false
        end
        local char = LocalPlayer.Character
        for _, o in ipairs({ { 0, 3 }, { 0, -3 }, { 3, 0 }, { -3, 0 }, { 0, 5 }, { 5, 0 }, { -5, 0 }, { 0, -5 }, { 2, 2 }, { -2, -2 } }) do
            local floor, open = groundBelow(pos.X + o[1], pos.Y + 3, pos.Z + o[2], { char })
            if floor and inKitchenArea(floor, 0) and (open or not openOnly) then
                walkAgents = COOK_AGENTS
                local ok = walkTo(floor, true)
                walkAgents = nil
                if ok then
                    return true
                end
            end
            if not alive() then
                return false
            end
        end
        return false
    end

    local function storageDoor()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "City", "BloxBurgers", "Interior", "_Freezer" }) do
            n = n and n:FindFirstChild(name)
        end
        if not n then
            return nil
        end
        for _, d in ipairs(n:GetChildren()) do
            local od = d.Name:find("Door") and d:FindFirstChild("ObjectData")
            if od and od:FindFirstChild("IsOpen") then
                return d, n
            end
        end
    end

    local function openStorageDoor()
        local door, room = storageDoor()
        if not door then
            return true
        end
        local isOpen = door.ObjectData.IsOpen
        local leaf = door:FindFirstChild("ObjectModel") and door.ObjectModel:FindFirstChild("Door1")
        leaf = leaf and leaf:FindFirstChild("Door")
        local function settled()
            -- the door has stopped swinging
            if not leaf then
                task.wait(1.5)
                return
            end
            local t0, last, still = os.clock(), leaf.CFrame, 0
            while alive() and os.clock() - t0 < 3 and still < 0.35 do
                task.wait(0.05)
                if (leaf.CFrame.Position - last.Position).Magnitude < 0.01 and leaf.CFrame.LookVector:Dot(last.LookVector) > 0.9999 then
                    still += 0.05
                else
                    still = 0
                end
                last = leaf.CFrame
            end
        end
        if isOpen.Value then
            return true
        end
        local char, _, root = getChar()
        if not root then
            return false
        end
        local rcf, rsz = room:GetBoundingBox()
        local rel = rcf:PointToObjectSpace(root.Position)
        local inside = math.abs(rel.X) <= rsz.X / 2 and math.abs(rel.Z) <= rsz.Z / 2
        local dp = door:GetPivot().Position
        local toDoor = Vector3.new(dp.X - rcf.Position.X, 0, dp.Z - rcf.Position.Z)
        toDoor = toDoor.Magnitude > 0.1 and toDoor.Unit or Vector3.new(1, 0, 0)
        local side = inside and -1 or 1
        local stand
        for _, dist in ipairs({ 3.5, 4.5, 5.5 }) do
            local floor = groundBelow(dp.X + toDoor.X * dist * side, dp.Y, dp.Z + toDoor.Z * dist * side, { char, door })
            if floor then
                stand = floor
                break
            end
        end
        if not stand then
            return false
        end
        setStatus("Going to the stock room door")
        walkAgents = COOK_AGENTS
        local reached = walkTo(stand, true)
        walkAgents = nil
        if not (reached or walkNear(stand)) then
            return false
        end
        for _ = 1, 3 do
            if not alive() then
                return false
            end
            local gens = JobHandler.Shared.InteractionData:GetData(door, LocalPlayer, {})
            local cb
            for _, gen in ipairs(type(gens) == "table" and gens or {}) do
                if type(gen) == "function" then
                    local ok, text, _, f = pcall(gen)
                    if ok and text == "I_Open" and type(f) == "function" then
                        cb = f
                        break
                    end
                end
            end
            if not cb then
                if isOpen.Value then
                    break
                end
                task.wait(0.3)
            else
                if not gameSafe(cb) then
                    unsafe("Stopped: unsafe cook state")
                    return false
                end
                setStatus("Opening the stock room door")
                pause(0.2, 0.4)
                pcall(cb)
                local t0 = os.clock()
                while alive() and os.clock() - t0 < 2 and not isOpen.Value do
                    task.wait(0.1)
                end
                if isOpen.Value then
                    break
                end
            end
        end
        if not isOpen.Value then
            return false
        end
        settled()
        pause(0.2, 0.4)
        return true
    end

    local function takeBox(lc, from)
        if equippedName() == "Closed Cardboard Box" then
            return true
        end
        local k = kitchen()
        local boxes = k and k:FindFirstChild("IngredientBoxes")
        if not boxes then
            return false
        end
        if myWeld() then
            leave(from)
            settle()
        end
        local _, _, root = getChar()
        if not root then
            return false
        end
        local list = {}
        for _, b in ipairs(boxes:GetChildren()) do
            local p = b:GetPivot().Position
            if p.Y < 3 then
                table.insert(list, { b = b, d = (p - root.Position).Magnitude, p = p })
            end
        end
        table.sort(list, function(a, b)
            return a.d < b.d
        end)
        setStatus("Getting a box")
        for i = 1, math.min(#list, 4) do
            if not alive() then
                return false
            end
            if not openStorageDoor() then
                return false
            end
            if walkNear(list[i].p) then
                local cb = callbackFor(list[i].b, "I_Take")
                if cb and iceCall(cb) then
                    local t0 = os.clock()
                    while os.clock() - t0 < 3 and equippedName() ~= "Closed Cardboard Box" do
                        task.wait(0.1)
                    end
                    if equippedName() == "Closed Cardboard Box" then
                        progress()
                        return true
                    end
                end
            end
        end
        return false
    end

    -- fills every container of the station's Restockable group
    local function restock(lc, st, label)
        pace = 1
        local rs = st.StationModel.Containers:FindFirstChild("Restockable")
        if not rs then
            return false
        end
        if rs:GetAttribute("Full") then
            return true
        end
        setStatus("Restocking " .. label)
        if not takeBox(lc, st) then
            return false
        end
        local anchor = rs:FindFirstChild("Interaction")
        local pos = anchor and anchor:IsA("BasePart") and anchor.Position or rs:GetPivot().Position
        -- the patties: on the open floor in front of the bin, as far out from the counter as the cook stands at the grill
        -- (live: Frying_02 bin 199.9,307.2 -> 199.9,302.7), never beside / onto the grill
        local front = false
        if st.RootName == "Frying" then
            pcall(function()
                local ap, lt = st.AttachPosition, st.LookTarget
                local L = Vector3.new(lt.Position.X - ap.X, 0, lt.Position.Z - ap.Z).Unit
                local spot = Vector3.new(pos.X, 0, pos.Z) - L * Vector3.new(pos.X - ap.X, 0, pos.Z - ap.Z):Dot(L)
                local floor, open = groundBelow(spot.X, pos.Y + 3, spot.Z, { LocalPlayer.Character })
                if floor and open then
                    walkAgents = COOK_AGENTS
                    front = walkTo(floor, true)
                    walkAgents = nil
                end
            end)
            walkAgents = nil
        end
        if not front then
            walkNear(pos, st.RootName == "Frying") -- (the patties: only on the open floor, never onto the grill)
        end
        local cb
        for _ = 1, 6 do
            cb = callbackFor(rs, "I_Restock")
            if cb then
                break
            end
            task.wait(0.2)
        end
        if not (cb and iceCall(cb)) then
            return false
        end
        local t0 = os.clock()
        while os.clock() - t0 < 4 and equippedName() == "Closed Cardboard Box" do
            task.wait(0.1)
        end
        progress()
        pause(0.2, 0.4)
        return equippedName() ~= "Closed Cardboard Box"
    end

    -- Orders
    local function readOrders(sideIdx)
        local k = kitchen()
        local screen = k and k:FindFirstChild(sideIdx == 1 and "RightOrderScreen" or "LeftOrderScreen")
        local gui = screen and screen:FindFirstChild("SurfaceGui") and screen.SurfaceGui:FindFirstChild("Background")
        local trays = k and k:FindFirstChild("Trays") and k.Trays:FindFirstChild(sideIdx == 1 and "Right" or "Left")
        local out = {}
        if not (gui and trays) then
            return out
        end
        for _, slot in ipairs(gui:GetChildren()) do
            if slot:IsA("GuiObject") then
                local bn = slot:FindFirstChild("BurgerNumber")
                local tl = bn and bn:FindFirstChildWhichIsA("TextLabel", true)
                local num = tl and tonumber(tl.Text)
                local content = slot:FindFirstChild("Ingredients") and slot.Ingredients:FindFirstChild("Content")
                local tray
                for _, t in ipairs(trays:GetChildren()) do
                    if t:GetAttribute("OrderID") == num then
                        tray = t
                    end
                end
                if num and content and tray then
                    local frames = {}
                    for i, f in ipairs(content:GetChildren()) do
                        if f.Name == "Ingredient" then
                            table.insert(frames, { f = f, i = i })
                        end
                    end
                    table.sort(frames, function(a, b)
                        if a.f.LayoutOrder ~= b.f.LayoutOrder then
                            return a.f.LayoutOrder < b.f.LayoutOrder
                        end
                        return a.i < b.i
                    end)
                    local order = { num = num, tray = tray, ingredients = {}, total = 0 }
                    for _, e in ipairs(frames) do
                        local icon = e.f:FindFirstChild("ImageLabel")
                        local id = icon and tostring(icon.Image):match("%d+")
                        local at = e.f:FindFirstChild("Amount")
                        local atl = at and at:FindFirstChildWhichIsA("TextLabel", true)
                        local count = atl and tonumber(tostring(atl.Text):match("%d+")) or 1
                        local name = id and ICON[id]
                        if not name then
                            order.unknown = id or "?"
                        else
                            table.insert(order.ingredients, { name = name, count = count })
                            order.total += count
                        end
                    end
                    -- trays can share a SideSnapTarget, so the side is read from this order's own icon; the game
                    -- only takes it through the spot under this tray, while that spot is on for the same side
                    local side = slot:FindFirstChild("Side")
                    local icon = side and side.Visible and side:FindFirstChild("ImageLabel")
                    order.sideName = icon and ICON[icon.Image:match("%d+")]
                    local fryer = k.Workstations.DeepFrying:FindFirstChild("DeepFrying_0" .. sideIdx)
                    local ai = fryer and fryer:FindFirstChild("ActiveIngredients")
                    local collider = tray:FindFirstChild("CheckCollider")
                    -- the spot the game linked to this tray. Several trays can share one, and it asks for one side for all
                    -- of them (live: 4 trays waited on one spot under a tray that wanted another side, so the whole side of
                    -- the kitchen stood still; one of the side it asked for completed all 4). So what it asks for is served
                    local oc = tray:FindFirstChild("Order Content")
                    local link = tray:FindFirstChild("SideSnapTarget", true)
                    link = link and link:IsA("ObjectValue") and link.Value
                    local asked = link and link:GetAttribute("Active") and link:GetAttribute("RequiredName")
                    if ai and link and link.Parent == ai and asked and asked ~= "" then
                        order.sideTarget, order.sideName, order.linked = link, asked, true
                    end
                    for _, spot in ipairs(not order.linked and ai and collider and ai:GetChildren() or {}) do
                        if spot.Name == "Tray" and ((spot.Position - collider.Position) * Vector3.new(1, 0, 1)).Magnitude < 0.6
                            and spot:GetAttribute("Active") and spot:GetAttribute("RequiredName") == order.sideName then
                            order.sideTarget = spot
                        end
                    end
                    order.needBurger = not (oc and oc:FindFirstChild("Burger"))
                    local hasSide = false
                    for _, c in ipairs(oc and oc:GetChildren() or {}) do
                        if c.Name == order.sideName or (order.linked and c.Name ~= "Burger") then
                            hasSide = true
                        end
                    end
                    order.needSide = order.sideTarget ~= nil and not hasSide
                    table.insert(out, order)
                end
            end
        end
        table.sort(out, function(a, b)
            return a.num < b.num
        end)
        return out
    end

    local function describe(order)
        local parts = {}
        for _, it in ipairs(order.ingredients) do
            table.insert(parts, it.count .. "x " .. (it.name:gsub(" %b[]", "")))
        end
        return "#" .. order.num .. " " .. table.concat(parts, ", ") .. (order.sideName and (" + " .. order.sideName) or "")
    end

    -- Station jobs
    local function ensureAt(lc, st, label)
        if atStation(st) and lc.CurrentWorkStationName == st.RootName and lc.CurrentWorkStationIndexName == st.Name then
            if dragContainer() ~= aiOf(st) then
                ensureDrag(st)
            end
            return true
        end
        return enter(lc, st, label)
    end

    local function chopVeg(lc, st, wants)
        pace = 1
        local label = "the Chopping station"
        local ok, why = ensureAt(lc, st, label)
        if not ok then
            return false, why
        end
        clean(st)
        local ai = aiOf(st)
        local board = ai:FindFirstChild("CuttingBoard")
        local left = {}
        for _, c in ipairs(ai:GetChildren()) do
            if c:IsA("Part") and c:GetAttribute("ModelVariant") == "Raw" then
                table.insert(left, c)
            elseif board and c == board then
                for _, d in ipairs(c:GetChildren()) do
                    if d:IsA("Part") and d:GetAttribute("ModelVariant") == "Raw" then
                        table.insert(left, d)
                    end
                end
            end
        end
        -- a veggie left on the board (shift ended mid-chop): let the game's chop finish, re-chop a raw one, trash anything
        -- else, and only take a new veggie once the board is clear
        if board and #board:GetChildren() > 0 then
            setStatus("Chopping the veggie left on the board")
            local tw = os.clock()
            while alive() and LF:IsRunning() and os.clock() - tw < 4 do
                task.wait(0.1)
            end
            task.wait(0.3)
        end
        for _, obj in ipairs(left) do
            if not alive() then
                return false
            end
            if board and obj.Parent and obj:GetAttribute("ModelVariant") == "Raw" and obj:GetAttribute("CanChop") ~= false
                and grab(st, obj) then
                dropInto(st, obj, board, false)
                local t0 = os.clock()
                while alive() and os.clock() - t0 < 14 and obj.Parent do
                    task.wait(0.1)
                end
            end
        end
        if board then
            for _, obj in ipairs(board:GetChildren()) do
                if not alive() then
                    return false
                end
                if obj:IsA("BasePart") and obj.Parent == board then
                    setStatus("Throwing out the veggie left on the board")
                    trashObj(st, obj)
                    pause(0.2, 0.4)
                end
            end
            if alive() and board:GetAttribute("Occupied") and #board:GetChildren() > 0 then
                return false, "the chopping board is not clear"
            end
        end
        for name, n in pairs(wants) do
            for _ = 1, n do
                if not alive() then
                    return false
                end
                if not ensureAt(lc, st, label) then
                    return false, "lost the station"
                end
                local m = container(st, name)
                if not (m and amountOf(st, name) > 0 and board) then
                    return false, "raw vegetables are empty"
                end
                setStatus("Chopping " .. (name:gsub(" %b[]", "")))
                local obj = spawnObj(st, m)
                if not obj then
                    return false, "could not take a vegetable"
                end
                dropInto(st, obj, board, false)
                local t0 = os.clock()
                while alive() and os.clock() - t0 < 14 and obj.Parent do
                    task.wait(0.1)
                end
                if obj.Parent then
                    return false, "the vegetable was not chopped"
                end
                progress()
                pause(0.3, 0.6)
            end
        end
        return true
    end

    local function fryerButton(id)
        local main = LocalPlayer:FindFirstChild("PlayerGui") and LocalPlayer.PlayerGui:FindFirstChild("MainGUI")
        local g = main and main:FindFirstChild("ToggleDeepFryerFrame")
        local content = g and g:FindFirstChild("Content")
        local f = content and content:FindFirstChild(tostring(id))
        return f and f:FindFirstChild("Button", true)
    end

    -- Ready side to the tray that needs it
    local function deliverSide(lc, st, order)
        local label = "the Deep-Fry station"
        local entered, enterWhy = ensureAt(lc, st, label)
        if not entered then
            return false, enterWhy
        end
        -- the spot changed since the order was read: it can't take this side now, so nothing is spawned
        local spot = order.sideTarget
        if not (spot:GetAttribute("Active") and spot:GetAttribute("RequiredName") == order.sideName) then
            return true
        end
        local m = container(st, order.sideName .. " [Ready]")
        if not (m and amountOf(st, order.sideName .. " [Ready]") > 0) then
            return false
        end
        setStatus("Putting " .. order.sideName .. " on tray #" .. order.num)
        pace = 0.7
        local obj = spawnObj(st, m)
        if not obj then
            return false
        end
        if obj:GetAttribute("ModelVariant") == "Burned" then
            -- burned food is never put on a tray
            warn("[Legit Farm Job] cook: a burned " .. order.sideName .. " came out of the stock, it is thrown away")
            trashObj(st, obj)
            return false
        end
        dropInto(st, obj, order.sideTarget, false)
        local oc = order.tray:FindFirstChild("Order Content")
        -- two trays can share one side spot, and the game may put the side on the other one (live: #12's Onion Rings went
        -- onto #10's tray and both orders were completed). On any tray it is accepted: only checking this order's tray
        -- waited 5 s, counted the order as failed and threw the accepted side away when it was still there
        local function accepted()
            return (oc and oc:FindFirstChild(order.sideName) ~= nil)
                or (obj.Parent ~= nil and obj.Parent.Name == "Order Content")
        end
        local done = accepted()
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 5 and not done do
            task.wait(0.1)
            done = accepted()
        end
        if not done and obj.Parent then
            trashObj(st, obj)
        end
        progress()
        return done
    end

    local function basketOfTarget(st, tgt)
        local fb = st.StationModel:FindFirstChild("FryerBaskets")
        for _, b in ipairs(fb and fb:GetChildren() or {}) do
            local d = (b:GetPivot().Position - tgt.Position) * Vector3.new(1, 0, 1)
            if d.Magnitude < 1 then
                return b
            end
        end
    end

    local function raiseBasket(b)
        local t0 = os.clock()
        while alive() and b:GetAttribute("Busy") == true and os.clock() - t0 < 4 do
            task.wait(0.1)
        end
        if b:GetAttribute("Value") ~= true then
            return true
        end
        local btn = fryerButton(b:GetAttribute("ID"))
        if not btn then
            return false
        end
        if btn:GetAttribute("Value") ~= true then
            btn:SetAttribute("Value", true)
            task.wait(0.3)
        end
        btn:SetAttribute("Value", false)
        t0 = os.clock()
        while alive() and os.clock() - t0 < 4 do
            if b:GetAttribute("Value") ~= true and b:GetAttribute("Busy") ~= true then
                pause(0.2, 0.4)
                return true
            end
            task.wait(0.1)
        end
        return false
    end

    local function freeFryTarget(st, ai, deep)
        local lowered
        for _, t in ipairs(ai:GetChildren()) do
            if t.Name == "Fryer" and t:GetAttribute("Occupied") ~= true then
                local busy = false
                for _, c in ipairs(t:GetChildren()) do
                    if c:IsA("Part") and c:GetAttribute("ModelVariant") then
                        busy = true
                    end
                end
                if not busy then
                    if not deep then
                        return t
                    end
                    local b = basketOfTarget(st, t)
                    if b and b:GetAttribute("Busy") ~= true then
                        if b:GetAttribute("Value") ~= true then
                            return t
                        end
                        lowered = lowered or t
                    end
                end
            end
        end
        return lowered
    end

    local function newJob(st, label, deep, wants, suffix)
        local j = { st = st, label = label, deep = deep, queue = {}, active = {}, fails = 0, blocked = 0, cleaned = false,
            cook = deep and 5.6 or 5, burn = deep and 10.6 or 10 }
        for name, n in pairs(wants) do
            for _ = 1, n do
                table.insert(j.queue, name .. suffix)
            end
        end
        return j
    end

    -- the first thing of this job that is done (or gone)
    local function readyEntry(j)
        for _, e in ipairs(j.active) do
            local v = e.obj.Parent and e.obj:GetAttribute("ModelVariant")
            if not e.obj.Parent or v == "Cooked" or v == "Burned" then
                return e
            end
        end
    end

    local function adopt(j)
        for _, t in ipairs(aiOf(j.st):GetChildren()) do
            if t.Name == "Fryer" then
                for _, d in ipairs(t:GetChildren()) do
                    local v = d:IsA("Part") and d:GetAttribute("ModelVariant")
                    if v == "Cooked" or v == "Raw" then
                        local known = false
                        for _, e in ipairs(j.active) do
                            if e.obj == d then
                                known = true
                            end
                        end
                        if not known then
                            local name = d.Name .. " [Raw]"
                            table.insert(j.active, {
                                obj = d, name = name, basket = j.deep and basketOfTarget(j.st, t) or nil,
                                t0 = v == "Cooked" and os.clock() - 100 or os.clock() - 1,
                            })
                            local qi = table.find(j.queue, name)
                            if qi then
                                table.remove(j.queue, qi)
                            end
                        end
                    end
                end
            end
        end
    end

    local function loadOne(j)
        pace = 0.55
        local st = j.st
        local ai = aiOf(st)
        local name = j.queue[1]
        local m = container(st, name)
        if not m or amountOf(st, name) <= 0 then
            return false, "empty"
        end
        local tgt = freeFryTarget(st, ai, j.deep)
        if not tgt then
            return false, "full"
        end
        local basket
        if j.deep then
            basket = basketOfTarget(st, tgt)
            if not (basket and raiseBasket(basket)) then
                return false, "basket"
            end
        end
        setStatus((j.deep and "Deep-frying " or "Frying ") .. (name:gsub(" %b[]", "")))
        local obj = spawnObj(st, m)
        if not obj then
            return false, "spawn"
        end
        local placed = false
        for _ = 1, 3 do
            dropInto(st, obj, tgt, false)
            local t0 = os.clock()
            while alive() and os.clock() - t0 < 1.5 and obj.Parent do
                if obj.Parent == tgt then
                    placed = true
                    break
                end
                task.wait(0.05)
            end
            if placed or not obj.Parent or not alive() then
                break
            end
            if not grab(st, obj) then
                break
            end
        end
        if not placed then
            if obj.Parent and alive() then
                trashObj(st, obj)
            end
            return false, "not placed"
        end
        table.remove(j.queue, 1)
        local e = { obj = obj, t0 = os.clock(), name = name }
        if j.deep then
            pause(0.3, 0.55)
            local btn = fryerButton(basket:GetAttribute("ID"))
            if not btn then
                table.insert(j.active, e)
                return false, "no fryer switch"
            end
            for try = 1, 2 do
                btn:SetAttribute("Value", true)
                local t0 = os.clock()
                while alive() and os.clock() - t0 < 2.5 and basket:GetAttribute("Value") ~= true do
                    task.wait(0.05)
                end
                if basket:GetAttribute("Value") == true or not alive() then
                    break
                end
                btn:SetAttribute("Value", false) -- the basket did not go down: switch again
                task.wait(0.4)
            end
            e.basket = basket
            e.t0 = os.clock()
        end
        table.insert(j.active, e)
        progress()
        return true
    end

    local function serve(j)
        pace = 0.55
        local st = j.st
        local ai = aiOf(st)
        for i = #j.active, 1, -1 do
            local e = j.active[i]
            local obj = e.obj
            local v = obj.Parent and obj:GetAttribute("ModelVariant")
            if not obj.Parent then
                table.remove(j.active, i)
            elseif v == "Cooked" then
                setStatus(j.deep and "Raising the basket" or "Taking out the cooked patty")
                pause(0.1, 0.3)
                if j.deep then
                    local btn = e.basket and fryerButton(e.basket:GetAttribute("ID"))
                    if e.basket and e.basket:GetAttribute("Value") ~= true then
                        trashObj(st, obj)
                    elseif btn then
                        btn:SetAttribute("Value", false)
                    end
                    local t0 = os.clock()
                    while os.clock() - t0 < 3 and obj.Parent do
                        task.wait(0.1)
                    end
                else
                    if grab(st, obj) then
                        if obj:GetAttribute("ModelVariant") == "Burned" then
                            trashObj(st, obj)
                            if e.name then
                                table.insert(j.queue, e.name)
                            end
                        else
                            local cont = ai:FindFirstChild("Containers_Cooked")
                            if cont then
                                dropInto(st, obj, cont, false)
                            else
                                dropObj(st)
                            end
                        end
                    end
                    local t0 = os.clock()
                    while os.clock() - t0 < 2 and obj.Parent do
                        task.wait(0.05)
                    end
                end
                table.remove(j.active, i)
                progress()
            elseif v == "Burned" then
                setStatus("Throwing away a burned " .. obj.Name)
                if j.deep then
                    local btn = e.basket and fryerButton(e.basket:GetAttribute("ID"))
                    if btn and e.basket:GetAttribute("Value") == true then
                        btn:SetAttribute("Value", false)
                    end
                    task.wait(1.2)
                    if obj.Parent then
                        trashObj(st, obj)
                    end
                else
                    trashObj(st, obj)
                end
                if e.name then
                    table.insert(j.queue, e.name)
                end
                table.remove(j.active, i)
            end
        end
    end

    local function canLoad(j)
        return #j.queue > 0 and #j.active < 4 and freeFryTarget(j.st, aiOf(j.st), j.deep) ~= nil
    end

    local function runJob(lc, j)
        local deadline = os.clock() + 120
        while alive() and os.clock() < deadline do
            if #j.queue == 0 and #j.active == 0 then
                return true
            end
            local here, hereWhy = ensureAt(lc, j.st, j.label)
            if not here then
                j.lost = (j.lost or 0) + 1
                if hereWhy == "taken" or j.lost >= 4 then
                    return false, hereWhy == "taken" and "taken" or "lost the station"
                end
                task.wait(0.4)
                continue
            end
            if j.deep then
                for _, e in ipairs(j.active) do
                    if e.basket and e.obj.Parent and e.obj:GetAttribute("ModelVariant") == "Raw"
                        and e.basket:GetAttribute("Value") ~= true and e.basket:GetAttribute("Busy") ~= true then
                        local btn = fryerButton(e.basket:GetAttribute("ID"))
                        if btn then
                            pace = 0.55
                            setStatus("Starting the deep fryer")
                            pause(0.2, 0.4)
                            btn:SetAttribute("Value", true)
                            e.t0 = os.clock()
                        end
                    end
                end
            end
            if readyEntry(j) then
                serve(j)
            elseif canLoad(j) then
                local ok, why = loadOne(j)
                if not ok then
                    if why == "empty" then
                        return false, j.deep and "raw sides are empty" or "raw patties are empty"
                    end
                    j.fails += 1
                    if why == "full" then
                        clean(j.st)
                    end
                    if j.fails >= 3 and #j.active == 0 then
                        return false, "could not load the fryer"
                    end
                    task.wait(0.2)
                else
                    j.fails = 0
                end
            else
                if #j.queue > 0 and #j.active == 0 then
                    j.fails += 1
                    clean(j.st)
                    if j.fails >= 3 then
                        return false, "could not load the fryer"
                    end
                end
                task.wait(0.1) -- cooking: waiting for it to be done
            end
        end
        return false, "the frying did not finish"
    end

    local function fryAll(lc, plans)
        local jobs = {}
        for i, pl in ipairs(plans) do
            local other = i > 1 and " on the other side" or ""
            table.insert(jobs, newJob(pl.S.fry, "the Frying station" .. other, false, pl.fryWants, ""))
            table.insert(jobs, newJob(pl.S.deep, "the Deep-Fry station" .. other, true, pl.fryRawWants, " [Raw]"))
        end
        local deadline = os.clock() + 300
        local idleSince
        while alive() and os.clock() < deadline do
            local now = os.clock()
            local nextJob, remaining
            for _, j in ipairs(jobs) do
                if #j.queue > 0 or #j.active > 0 then
                    remaining = true
                    if j.blocked <= now and not nextJob then
                        nextJob = j
                    end
                end
            end
            if not remaining then
                break
            end
            if not nextJob then
                idleSince = idleSince or now
                if now - idleSince > 12 then
                    return false, "taken"
                end
                task.wait(0.3)
            else
                idleSince = nil
                local ok, why = ensureAt(lc, nextJob.st, nextJob.label)
                if not ok then
                    nextJob.blocked = os.clock() + (why == "taken" and 4 or 2)
                    if why ~= "taken" then
                        nextJob.fails += 1
                        warn("[Legit Farm Job] cook: could not use " .. nextJob.label .. " (" .. tostring(why) .. ")")
                        if nextJob.fails >= 3 then
                            return false, "could not load the fryer"
                        end
                    end
                    task.wait(0.2)
                else
                    if not nextJob.cleaned then
                        nextJob.cleaned = true
                        clean(nextJob.st)
                        adopt(nextJob)
                    end
                    local rok, rwhy = runJob(lc, nextJob)
                    if not rok then
                        return false, rwhy
                    end
                end
            end
        end
        for _, j in ipairs(jobs) do
            if #j.queue > 0 or #j.active > 0 then
                return false, "the frying did not finish"
            end
        end
        return true
    end

    local function addToStack(st, name, stackRoot)
        local ai = aiOf(st)
        local newStack = name == "Bottom Bun [Raw]"
        local m = container(st, name)
        if not (m and amountOf(st, name) > 0) then
            return false, name .. " is empty"
        end
        local obj = spawnObj(st, m)
        if not obj then
            return false, "could not take " .. name
        end
        local function findTop()
            local top, best = nil, 0
            for _, t in ipairs(ai:GetChildren()) do
                if t.Name == "Target" and (not stackRoot or t == stackRoot) then
                    local cur, depth = t, 0
                    while true do
                        local nxt
                        for _, c in ipairs(cur:GetChildren()) do
                            if c:IsA("Part") and c:GetAttribute("Stackable") and c:GetAttribute("ModelVariant") then
                                nxt = c
                                break
                            end
                        end
                        if not nxt then
                            break
                        end
                        cur = nxt
                        depth += 1
                    end
                    if depth > best then
                        top, best = cur, depth
                    end
                end
            end
            return top
        end
        local function rootOf(p) -- the Target a stacked part belongs to
            local c = p
            while c and c.Parent ~= ai do
                c = c.Parent
            end
            return c
        end
        for attempt = 1, 3 do
            local top = (not newStack) and findTop() or nil
            local expectedRoot
            if top then
                expectedRoot = rootOf(top)
                dropInto(st, obj, top, true)
            else
                local tgt = freeTarget(ai, "Target")
                if not tgt then
                    dropObj(st)
                    return false, "no free place on the board"
                end
                expectedRoot = tgt
                dropInto(st, obj, tgt, false)
            end
            local t0 = os.clock()
            while alive() and os.clock() - t0 < 2.5 and obj.Parent and not (obj.Parent ~= ai and obj.Parent ~= MouseIgnore and obj:GetAttribute("Snapped")) do
                task.wait(0.05)
            end
            if not obj.Parent then
                return true, nil, stackRoot
            end
            if obj:GetAttribute("Snapped") then
                -- seen live: the top bun that finishes the burger is moved by the game into the new Burger (its
                -- ObjectModel), whose part is not under the Target yet for a moment - read then it looked like another
                -- stack, the top bun (already part of the burger) was picked up again and a whole move was spent on it
                -- (the burger handed in 5.7 s after it appeared instead of ~1.3 s). So it settles first, and a part that
                -- is inside a finished burger counts as placed
                local function inBurger()
                    local c = obj.Parent
                    while c and c ~= ai do
                        if c:IsA("BasePart") and c:GetAttribute("FinishedBurger") then
                            return true
                        end
                        c = c.Parent
                    end
                    return false
                end
                local ts = os.clock()
                while obj.Parent and not rootOf(obj) and os.clock() - ts < 0.5 do
                    task.wait(0.03)
                end
                if rootOf(obj) == expectedRoot or inBurger() then
                    return true, nil, expectedRoot
                end
                warn("[Legit Farm Job] cook: " .. name .. " snapped onto another stack, it is put down again")
            end
            if not (alive() and grab(st, obj)) then
                break
            end
            pause(0.2, 0.4)
        end
        if obj.Parent and not obj:GetAttribute("Snapped") then
            return false, name .. " did not stay on the board"
        end
        if obj.Parent then
            return false, name .. " ended up on another stack"
        end
        return true
    end

    -- Burgers
    local function burgerBurned(b)
        for _, d in ipairs(b:GetDescendants()) do
            if d:IsA("Part") and d:GetAttribute("Stackable") and d:GetAttribute("ModelVariant") == "Burned" then
                return true
            end
        end
        return false
    end

    local function leftoverBurgers(ai)
        local out = {}
        for _, c in ipairs(ai:GetChildren()) do
            if c:IsA("Part") and c:GetAttribute("FinishedBurger") then
                table.insert(out, c)
            elseif c:IsA("Part") and c.Name ~= "Fryer" and c.Name ~= "Tray" then
                for _, d in ipairs(c:GetChildren()) do
                    if d:IsA("Part") and d:GetAttribute("FinishedBurger") then
                        table.insert(out, d)
                    end
                end
            end
        end
        return out
    end

    local function popupColor(st)
        local ai = aiOf(st)
        local pop = ai and ai:FindFirstChild("FinishedTarget") and ai.FinishedTarget:FindFirstChildOfClass("BillboardGui")
        local fr = pop and pop:FindFirstChild("Frame") and pop.Frame:FindFirstChild("Frame")
        if not fr then
            return nil
        end
        if fr.BackgroundColor3 == Color3.new(0, 1, 0) then
            return "green"
        elseif fr.BackgroundColor3 == Color3.new(1, 0, 0) then
            return "red"
        end
    end

    -- finished burger -> when it appeared on the board
    local burgerSeen = setmetatable({}, { __mode = "k" })

    local function deliver(st, burger)
        local ai = aiOf(st)
        local ft = ai:FindFirstChild("FinishedTarget")
        if not (ft and burger.Parent) then
            return false, "could not pick up the burger"
        end
        -- seen live (the burger left on the board): a burger picked up 0.6 s after it appeared had its drag ended by the game
        -- at once and fell loose on the board, not on the hand-in spot, and the popup still green from the burger before
        -- counted it as handed in. So: picked up 0.8 s after it appeared at the earliest (the old pace that worked; the
        -- game keeps it Anchored until it is picked up, so that is no signal), and handed in only when it really sits on the
        -- hand-in spot (FinishedTarget) - else picked up again
        local function onSpot()
            return burger.Parent == ft or (burger.Parent ~= nil and burger.Parent.Name == "Order Content")
        end
        -- which column of the board's 4 spots it was built on, seen from the character (live: Assembly_02 T1 / T2 left,
        -- T3 / T4 right; the hand-in cubby is on the left column's side). Built on a left spot it goes straight into the
        -- cubby; built on a right spot it first goes in front of the opening (the little hop), as before
        local leftSide = false
        pcall(function()
            local root = burger
            while root.Parent and root.Parent ~= ai do
                root = root.Parent
            end
            local ap, lt = st.AttachPosition, st.LookTarget
            local f = typeof(lt) == "Instance" and Vector3.new(lt.Position.X - ap.X, 0, lt.Position.Z - ap.Z) or Vector3.zero
            if root.Parent == ai and root.Name == "Target" and f.Magnitude > 0.1 then
                local right = f.Unit:Cross(Vector3.yAxis)
                local sum, n = 0, 0
                for _, t in ipairs(ai:GetChildren()) do
                    if t.Name == "Target" and t:IsA("BasePart") then
                        sum += (t.Position - ap):Dot(right)
                        n += 1
                    end
                end
                leftSide = n > 0 and (root.Position - ap):Dot(right) < sum / n
            end
        end)
        for try = 1, 3 do
            local seen = burgerSeen[burger]
            while seen and alive() and burger.Parent and not onSpot() and os.clock() - seen < 0.8 do
                task.wait(0.03)
            end
            if not (burger.Parent and grab(st, burger)) then
                return false, "could not pick up the burger"
            end
            -- the hand-in spot sits in a cubby walled on 3 sides ("Sepreating Wall"), open toward its own board (where the
            -- character stands): live, a straight diagonal line caught the burger on the end of the wall between the two
            -- cubbies, it hung there until the move timed out and was dropped next to the spot. So it is first brought in
            -- front of the opening, then straight in
            local rel = ft.CFrame:VectorToObjectSpace(st.AttachPosition - ft.Position)
            local out = math.abs(rel.X) > math.abs(rel.Z) and ft.CFrame.RightVector * math.sign(rel.X)
                or ft.CFrame.LookVector * -math.sign(rel.Z)
            local entry = snapPos(burger, ft, false) + out * 1.4
            local from = burger.Position
            local te = os.clock()
            while not (leftSide and try == 1) and alive() and burger.Parent and os.clock() - te < 0.6 do
                local a = math.min((os.clock() - te) / 0.2, 1)
                aim = { part = ft, pos = from:Lerp(entry, a * a * (3 - 2 * a)) }
                if a >= 1 and (burger.Position - entry).Magnitude < 0.35 then
                    break
                end
                RunService.Heartbeat:Wait()
            end
            moveObj(burger, ft, false)
            pause(0.12, 0.28)
            local held = DS:GetDraggedObject() == burger
            dropObj(st)
            pause(0.1, 0.25)
            local ts = os.clock()
            while held and alive() and burger.Parent and not onSpot() and os.clock() - ts < 1.5 do
                task.wait(0.05)
            end
            if onSpot() or not burger.Parent or not alive() then
                break
            end
            warn("[Legit Farm Job] cook: the burger fell next to the hand-in spot (try " .. try .. "), it is picked up again")
        end
        if burger.Parent and not onSpot() then
            return false, "the burger is not on the hand-in spot"
        end
        local t0 = os.clock()
        local sawGreen, sawRed = false, false
        while alive() and os.clock() - t0 < 15 do
            if not burger.Parent or burger.Parent.Name == "Order Content" then
                progress()
                return true
            end
            local c = burger.Parent == ft and popupColor(st)
            if c == "green" then
                sawGreen = true
            elseif c == "red" then
                sawRed = true
            end
            if sawRed and burger.Parent == ft and os.clock() - t0 > 0.6 then
                return false, "wrong"
            end
            if not sawGreen and not sawRed and os.clock() - t0 > 4 then
                break
            end
            task.wait(0.05)
        end
        if sawGreen then
            progress()
            return true
        end
        return false, sawRed and "wrong" or "unknown"
    end

    -- the ticket of this order as it is now (nil when it is gone)
    local function openOrder(st, order)
        for _, o in ipairs(readOrders(st.Index)) do
            if o.num == order.num then
                return o
            end
        end
    end

    local rejected = setmetatable({}, { __mode = "k" })

    local function handIn(st, burger, why)
        local last
        for attempt = 1, 3 do
            local ok, res = deliver(st, burger)
            if ok then
                return true
            end
            last = res
            if res ~= "wrong" and res ~= "unknown" then
                return false, res
            end
            if res == "wrong" and attempt >= 2 then
                break
            end
            pause(0.5, 0.9)
        end
        if last == "unknown" then
            return false, "unknown"
        end
        local stack = {}
        for _, d in ipairs(burger:GetDescendants()) do
            if d:IsA("Part") and d:GetAttribute("Stackable") then
                table.insert(stack, { y = d.Position.Y, name = d.Name, variant = d:GetAttribute("ModelVariant") })
            end
        end
        table.sort(stack, function(x, y)
            return x.y < y.y
        end)
        local names, burned = {}, false
        for _, p in ipairs(stack) do
            table.insert(names, p.name .. "[" .. tostring(p.variant) .. "]")
            if p.variant == "Burned" then
                burned = true
            end
        end
        local open, matches = {}, false
        for _, o in ipairs(readOrders(st.Index)) do
            if o.needBurger then
                local it = {}
                local want = { "Bottom Bun" }
                for _, ing in ipairs(o.ingredients) do
                    table.insert(it, ing.count .. "x" .. (ing.name:gsub(" %b[]", "")))
                    for _ = 1, ing.count do
                        table.insert(want, (ing.name:gsub(" %b[]", "")))
                    end
                end
                table.insert(want, "Top Bun")
                table.insert(open, "#" .. o.num .. " " .. table.concat(it, "+"))
                if #want == #stack then
                    local same = true
                    for i, w in ipairs(want) do
                        if stack[i].name ~= w then
                            same = false
                        end
                    end
                    matches = matches or same
                end
            end
        end
        rejected[burger] = (rejected[burger] or 0) + 1
        local keep = matches and not burned and rejected[burger] < 3
        warn("[Legit Farm Job] cook: the game turned down the burger (" .. tostring(why) .. "): " .. table.concat(names, ", ")
            .. " | open orders: " .. table.concat(open, " ; ") .. " | made like an open order: " .. tostring(matches)
            .. " | turned down " .. rejected[burger] .. "x | " .. (keep and "it is kept" or "it is thrown away"))
        if keep then
            return false, "rejected"
        end
        if burger.Parent then
            trashObj(st, burger)
        end
        return false, "wrong"
    end

    local function assemble(lc, st, order)
        pace = 0.8
        local label = "the Assembly station"
        local entered, enterWhy = ensureAt(lc, st, label)
        if not entered then
            return false, enterWhy or "no station"
        end
        local cur = openOrder(st, order)
        if not cur or not cur.needBurger then
            return true
        end
        order = cur
        clean(st, true)
        local ai = aiOf(st)
        for _, b in ipairs(leftoverBurgers(ai)) do
            if not alive() then
                return false, "stopped"
            end
            if burgerBurned(b) then
                setStatus("Throwing away a burned leftover burger")
                trashObj(st, b)
            else
                setStatus("Checking a leftover burger")
                if handIn(st, b, "leftover") then
                    pause(0.3, 0.6)
                end
            end
        end
        cur = openOrder(st, order)
        if not cur or not cur.needBurger then
            progress()
            return true
        end
        order = cur
        local before = {}
        for _, b in ipairs(leftoverBurgers(ai)) do
            before[b] = true
        end
        local list = { "Bottom Bun [Raw]" }
        for _, it in ipairs(order.ingredients) do
            for _ = 1, it.count do
                table.insert(list, it.name)
            end
        end
        table.insert(list, "Top Bun [Raw]")
        for _ = 1, 3 do
            local stale = false
            for _, t in ipairs(ai:GetChildren()) do
                if t.Name == "Target" then
                    for _, c in ipairs(t:GetChildren()) do
                        if c:IsA("Part") and c:GetAttribute("ModelVariant") then
                            stale = true
                        end
                    end
                end
            end
            if not stale or not alive() then
                break
            end
            clean(st, true)
            pause(0.3, 0.5)
        end
        local stackRoot
        setStatus("Assembling " .. describe(order))
        for i, name in ipairs(list) do
            if not alive() then
                return false, "stopped"
            end
            if i > 1 and not openOrder(st, order) then
                clean(st, true)
                return true
            end
            if not ensureAt(lc, st, label) then
                return false, "lost the station"
            end
            local ok, why, r = addToStack(st, name, stackRoot)
            -- a topping that did not go on is tried again on the same stack (its bin restocked first when it ran empty)
            -- instead of the whole stack going in the trash; only after that is the stack given up
            for _ = 1, 2 do
                if ok or not alive() then
                    break
                end
                warn("[Legit Farm Job] cook: " .. tostring(why) .. ", " .. name .. " is tried again on the same stack")
                if why == name .. " is empty" then
                    restock(lc, st, label)
                    pace = 0.8 -- (the assemble pace, restocking sets its own)
                end
                if not ensureAt(lc, st, label) then
                    return false, "lost the station"
                end
                if DS:GetDraggedObject() then
                    dropObj(st)
                end
                pause(0.3, 0.6)
                ok, why, r = addToStack(st, name, stackRoot)
            end
            if not ok then
                clean(st, true)
                return false, why
            end
            stackRoot = stackRoot or r
            pause(0.3, 0.6)
        end
        local burger
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 12 and not burger do
            for _, b in ipairs(leftoverBurgers(ai)) do
                if not before[b] then
                    burger = b
                    burgerSeen[b] = burgerSeen[b] or os.clock()
                    break
                end
            end
            task.wait(0.1)
        end
        if not burger then
            if alive() then
                local seen = {}
                for _, t in ipairs(ai:GetChildren()) do
                    if t.Name == "Target" then
                        local chain = {}
                        local c2 = t
                        for _ = 1, 14 do
                            local nx
                            for _, c in ipairs(c2:GetChildren()) do
                                if c:IsA("Part") and c:GetAttribute("Stackable") then
                                    nx = c
                                    break
                                end
                            end
                            if not nx then
                                break
                            end
                            table.insert(chain, nx.Name .. "[" .. tostring(nx:GetAttribute("ModelVariant")) .. "]")
                            c2 = nx
                        end
                        if #chain > 0 then
                            table.insert(seen, table.concat(chain, ">"))
                        end
                    end
                end
                warn("[Legit Farm Job] cook: no burger appeared for " .. describe(order) .. " after 12 s; the stack was: " .. table.concat(seen, " | "))
                clean(st, true)
            end
            return false, "the burger was not finished"
        end
        pause(0.1, 0.25)
        local made, madeNames = 0, {}
        for _, d in ipairs(burger:GetDescendants()) do
            if d:IsA("Part") and d:GetAttribute("ModelVariant") then
                made += 1
                table.insert(madeNames, d.Name .. "[" .. tostring(d:GetAttribute("ModelVariant")) .. "]")
            end
        end
        if made ~= #list then
            warn("[Legit Farm Job] cook: the burger for " .. describe(order) .. " holds " .. made .. " of " .. #list .. " ingredients ("
                .. table.concat(madeNames, ", ") .. "), it is thrown away")
            trashObj(st, burger)
            return false, "the burger was incomplete"
        end
        if burgerBurned(burger) then
            warn("[Legit Farm Job] cook: a burned patty ended up in the burger for " .. describe(order) .. ", it is thrown away")
            trashObj(st, burger)
            return false, "the burger had a burned patty"
        end
        local ok, why = handIn(st, burger, describe(order))
        if ok then
            progress()
            return true
        end
        if why == "wrong" or why == "rejected" then
            return false, "the burger was not accepted"
        end
        return false, "the burger was not taken (" .. tostring(why) .. ")"
    end

    -- One pass over the tickets of one side
    local function failed(order)
        failCount[order.num] = (failCount[order.num] or 0) + 1
        if failCount[order.num] >= 3 then
            badOrder[order.num] = os.clock() + 90
            failCount[order.num] = 0
        end
    end

    -- Other players working as cook: which side each one works on. Between two stations (walking, fetching a box) a player
    -- is at no station, so the side is remembered until they leave the job or use no station for a minute
    local workers = {} -- player -> { idx, last (last seen at a station), turn (since when at a station of the other side) }
    local function trackWorkers(lc)
        local sideOf = {}
        for _, group in pairs(lc.WorkStations) do
            for _, st in pairs(group) do
                if type(st) == "table" and st.StationPart then
                    sideOf[st.StationPart] = st.Index
                end
            end
        end
        local now = os.clock()
        local stats = ReplicatedStorage:FindFirstChild("Stats")
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                local s = stats and stats:FindFirstChild(plr.Name)
                local job = s and s:FindFirstChild("Job")
                local idx
                if plr.Character and not (job and job.Value ~= COOK_ID) then
                    local ok, w = pcall(function()
                        return JobHandler.Shared.AttachService:GetAttachWeld(plr.Character)
                    end)
                    idx = ok and w and w.Part1 and sideOf[w.Part1] or nil
                end
                local e = workers[plr]
                if not plr.Character or (job and job.Value ~= COOK_ID) or (e and now - e.last > 60) then
                    workers[plr] = nil
                elseif idx then
                    if not e then
                        workers[plr] = { idx = idx, last = now }
                    else
                        e.last = now
                        if e.idx == idx then
                            e.turn = nil
                        else
                            e.turn = e.turn or now
                            if now - e.turn > 5 then
                                e.idx, e.turn = idx, nil
                            end
                        end
                    end
                elseif e then
                    e.turn = nil
                end
            end
        end
        for plr in pairs(workers) do
            if plr.Parent ~= Players then
                workers[plr] = nil
            end
        end
    end

    local function workersOn(idx)
        local n = 0
        for _, e in pairs(workers) do
            if e.idx == idx then
                n += 1
            end
        end
        return n
    end

    local function takenSides(lc)
        trackWorkers(lc)
        local n = {}
        for idx = 1, 2 do
            n[idx] = workersOn(idx)
            for _, root in ipairs({ "Assembly", "Chopping", "Frying", "DeepFrying" }) do
                local st = stationOf(lc, root, idx)
                if st and takenByOther(st) then
                    n[idx] += 1
                end
            end
        end
        return n
    end

    local function problem(what, why)
        if why == "taken" then
            setStatus("Another player is using the " .. what .. " station, waiting")
            progress()
        else
            setStatus(what .. " problem (" .. tostring(why) .. ")")
        end
    end

    local function needRestock(st, wants)
        for name, n in pairs(wants) do
            if amountOf(st, name) < n then
                return true
            end
        end
        return false
    end

    -- full batches, the order the player's own account (munchlaxlv100) worked in, watched live for 12 minutes
    local PATTY_FULL, CHOP_FULL, SIDE_FULL = 5, 10, 3
    local function fillFry(S, wants)
        for _, name in ipairs({ "Meat Patty [Cooked]", "Plantbased Patty [Cooked]" }) do
            local need = PATTY_FULL - amountOf(S.asm, name)
            local raw = (name:gsub("%[Cooked%]", "[Raw]"))
            if need > (wants[raw] or 0) then
                wants[raw] = need
            end
        end
    end

    local function fillChop(S, wants)
        for _, name in ipairs({ "Lettuce [Chopped]", "Tomato [Chopped]", "Onion [Chopped]" }) do
            local raws = math.floor((CHOP_FULL - amountOf(S.asm, name)) / 2)
            local raw = (name:gsub("%[Chopped%]", "[Raw]"))
            if raws > (wants[raw] or 0) then
                wants[raw] = raws
            end
        end
    end

    local function sideStations(lc, idx)
        local S = {
            asm = stationOf(lc, "Assembly", idx),
            chop = stationOf(lc, "Chopping", idx),
            fry = stationOf(lc, "Frying", idx),
            deep = stationOf(lc, "DeepFrying", idx),
        }
        if S.asm and S.chop and S.fry and S.deep then
            return S
        end
    end

    local function planSide(lc, idx)
        local S = {
            asm = stationOf(lc, "Assembly", idx),
            chop = stationOf(lc, "Chopping", idx),
            fry = stationOf(lc, "Frying", idx),
            deep = stationOf(lc, "DeepFrying", idx),
        }
        if not (S.asm and S.chop and S.fry and S.deep) then
            return nil
        end
        local now = os.clock()
        local pending = {}
        for _, o in ipairs(readOrders(idx)) do
            if o.unknown then
                if not warnedIcon[o.unknown .. ":" .. o.num] then
                    warnedIcon[o.unknown .. ":" .. o.num] = true
                    warn("[Legit Farm Job] cook: order #" .. o.num .. " has an ingredient icon the script does not know (" .. tostring(o.unknown) .. ")")
                end
                setStatus("Unknown ingredient on order #" .. o.num .. ", see console")
            elseif (o.needBurger or o.needSide) and not (badOrder[o.num] and badOrder[o.num] > now) then
                table.insert(pending, o)
            end
        end
        if #pending == 0 then
            return nil
        end
        local batch, tot = {}, {}
        for _, o in ipairs(pending) do
            local add, ok = {}, true
            if o.needBurger then
                for _, it in ipairs(o.ingredients) do
                    add[it.name] = (add[it.name] or 0) + it.count
                end
                add["Bottom Bun [Raw]"] = 1
                add["Top Bun [Raw]"] = 1
                for name, n in pairs(add) do
                    if (tot[name] or 0) + n > 10 then
                        ok = false
                    end
                end
            end
            if ok or #batch == 0 then
                for name, n in pairs(add) do
                    tot[name] = (tot[name] or 0) + n
                end
                table.insert(batch, o)
            end
            if #batch >= 4 then
                break
            end
        end
        local pl = { idx = idx, S = S, batch = batch, oldest = pending[1].num, fryWants = {}, chopWants = {}, fryRawWants = {}, rawWants = {} }
        for name, n in pairs(tot) do
            if name:find("Patty") then
                local deficit = n - amountOf(S.asm, name)
                if deficit > 0 then
                    pl.fryWants[(name:gsub("%[Cooked%]", "[Raw]"))] = deficit
                end
            elseif name:find("%[Chopped%]") and not name:find("Cheese") then
                local have = amountOf(S.asm, name)
                local deficit = n - have
                if deficit > 0 then
                    local raws = math.min(math.ceil(deficit / 2), math.max(1, math.floor((10 - have) / 2)))
                    pl.chopWants[(name:gsub("%[Chopped%]", "[Raw]"))] = raws
                end
            end
        end
        local sideNeed, counted = {}, {}
        for _, o in ipairs(batch) do
            if o.needSide and not counted[o.sideTarget] then -- (a shared spot takes one side for all its trays)
                counted[o.sideTarget] = true
                sideNeed[o.sideName] = (sideNeed[o.sideName] or 0) + 1
            end
        end
        for name, n in pairs(sideNeed) do
            local deficit = n - amountOf(S.deep, name .. " [Ready]")
            if deficit > 0 then
                -- a full fryer batch (the player's own account put 3 of a side in at once)
                local want = math.max(deficit, SIDE_FULL - amountOf(S.deep, name .. " [Ready]"))
                pl.fryRawWants[name] = want
                pl.rawWants[name .. " [Raw]"] = want
            end
        end
        -- full batches when it is cooking / chopping anyway (the player's own account: 5 meat + 5 plant-based patties on
        -- the grill, every vegetable chopped up to ~10), instead of only what these orders still need
        if next(pl.fryWants) then
            fillFry(S, pl.fryWants)
        end
        if next(pl.chopWants) then
            fillChop(S, pl.chopWants)
        end
        pl.asmWants = {}
        for name, n in pairs(tot) do
            if name:find("Bun") or name:find("Cheese") then
                pl.asmWants[name] = n
            end
        end
        return pl
    end

    local function finishSide(lc, pl)
        local S = pl.S
        local fresh = {}
        for _, o in ipairs(readOrders(pl.idx)) do
            fresh[o.num] = o
        end
        local batch, tot = {}, {}
        for _, o in ipairs(pl.batch) do
            local f = fresh[o.num]
            if f and not f.unknown and (f.needBurger or f.needSide) then
                table.insert(batch, f)
                if f.needBurger then
                    for _, it in ipairs(f.ingredients) do
                        tot[it.name] = (tot[it.name] or 0) + it.count
                    end
                    tot["Bottom Bun [Raw]"] = (tot["Bottom Bun [Raw]"] or 0) + 1
                    tot["Top Bun [Raw]"] = (tot["Top Bun [Raw]"] or 0) + 1
                end
            end
        end
        if #batch == 0 then
            return true
        end
        if not alive() then
            return false
        end
        -- 2. vegetables
        if next(pl.chopWants) then
            if needRestock(S.chop, pl.chopWants) and not restock(lc, S.chop, "the Chopping station") then
                return false
            end
            if not alive() then
                return false
            end
            local ok, why = chopVeg(lc, S.chop, pl.chopWants)
            if not ok then
                problem("Chopping", why)
                task.wait(1)
                return false
            end
        end
        if not alive() then
            return false
        end
        -- 3. buns / cheese, then every burger of this side (the player's own account: all burgers first, then the sides)
        local asmWants = {}
        for name, n in pairs(tot) do
            if name:find("Bun") or name:find("Cheese") then
                asmWants[name] = n
            end
        end
        if needRestock(S.asm, asmWants) and not restock(lc, S.asm, "the Assembly station") then
            return false
        end
        for _, o in ipairs(batch) do
            if not alive() then
                return false
            end
            if o.needBurger then
                local ok, why = assemble(lc, S.asm, o)
                if ok then
                    failCount[o.num] = 0
                elseif why == "taken" then
                    problem("Assembly", why)
                    task.wait(1)
                    return false
                else
                    setStatus("Burger problem (" .. tostring(why) .. ")")
                    failed(o)
                    task.wait(0.5)
                end
            end
        end
        if not alive() then
            return false
        end
        -- 4. then the sides that are ready go on the trays
        for _, o in ipairs(batch) do
            if not alive() then
                return false
            end
            -- (read again: a side put on a shared spot can have completed this order too)
            o = o.needSide and openOrder(S.asm, o)
            if o and o.needSide then
                local ok, why = deliverSide(lc, S.deep, o)
                if not ok then
                    if why == "taken" then
                        problem("Deep-Fry", why)
                        task.wait(1)
                        return false
                    end
                    failed(o)
                end
            end
        end
        for _, e in ipairs({ { S.fry, "the Frying station", 1 }, { S.chop, "the Chopping station", 1 }, { S.deep, "the Deep-Fry station", 1 }, { S.asm, "the Assembly station", 2 } }) do
            if not alive() then
                return false
            end
            local rs = e[1].StationModel.Containers:FindFirstChild("Restockable")
            local low = false
            if rs and not rs:GetAttribute("Full") then
                for _, m in ipairs(rs:GetChildren()) do
                    local a = m:GetAttribute("Amount")
                    if a and a <= e[3] then
                        low = true
                    end
                end
            end
            if low then
                restock(lc, e[1], e[2])
            end
        end
        return true
    end

    local function cycle(lc)
        local taken = takenSides(lc)
        setStatus("Reading the orders")
        local plans = {}
        for idx = 1, 2 do
            plans[idx] = planSide(lc, idx)
        end
        -- another player works one side: only the other side is worked, until they leave the job
        local on1, on2 = workersOn(1), workersOn(2)
        if (on1 > 0) ~= (on2 > 0) then
            local theirs = on1 > 0 and 1 or 2
            plans[theirs] = nil
            if not plans[3 - theirs] and stationOf(lc, "Assembly", 1) and stationOf(lc, "Assembly", 2) then
                setStatus("Another player works the " .. (theirs == 1 and "right" or "left") .. " side, waiting for orders on the other")
                progress()
                task.wait(1)
                return
            end
        end
        if not (plans[1] or plans[2]) then
            if not stationOf(lc, "Assembly", 1) or not stationOf(lc, "Assembly", 2) then
                setStatus("Waiting for the kitchen")
                task.wait(1)
                return
            end
            setStatus("Waiting for orders")
            progress()
            task.wait(1)
            return
        end
        local order = {}
        for idx = 1, 2 do
            if plans[idx] then
                table.insert(order, idx)
            end
        end
        table.sort(order, function(a, b)
            if taken[a] ~= taken[b] then
                return taken[a] < taken[b]
            end
            return a ~= side and b == side -- the sides take turns: the one that was not worked last goes first
        end)
        local active = { plans[order[1]] }
        if order[2] and taken[order[1]] == 0 and taken[order[2]] == 0 then
            table.insert(active, plans[order[2]])
        end
        local names = {}
        for _, pl in ipairs(active) do
            local n = {}
            for _, o in ipairs(pl.batch) do
                table.insert(n, "#" .. o.num)
            end
            table.insert(names, table.concat(n, ", "))
        end
        setStatus("Orders: " .. table.concat(names, " | "))
        -- the other side's grill / chopping board right after this side's (the player's own account: Frying_01 then
        -- Frying_02, Chopping_01 then Chopping_02), when nobody else works that side
        local other
        if #active == 1 then
            local oi = active[1].idx == 1 and 2 or 1
            local OS = taken[oi] == 0 and sideStations(lc, oi)
            if OS then
                other = { idx = oi, S = OS, fryWants = {}, chopWants = {}, fryRawWants = {}, rawWants = {}, asmWants = {} }
                if next(active[1].fryWants) then
                    fillFry(OS, other.fryWants)
                end
                if next(active[1].chopWants) then
                    fillChop(OS, other.chopWants)
                end
            end
        end
        -- every station that needs a box, one box after another in one trip first (the player carried box after box)
        local trip = {}
        for _, pl in ipairs(other and { active[1], other } or active) do
            for _, e in ipairs({ { pl.S.fry, pl.fryWants, "the Frying station" }, { pl.S.deep, pl.rawWants, "the Deep-Fry station" },
                { pl.S.chop, pl.chopWants, "the Chopping station" }, { pl.S.asm, pl.asmWants, "the Assembly station" } }) do
                if next(e[2]) and needRestock(e[1], e[2]) then
                    table.insert(trip, e)
                end
            end
        end
        for _, e in ipairs(trip) do
            if not alive() then
                return
            end
            restock(lc, e[1], e[3])
        end
        local anyFry = false
        for _, pl in ipairs(active) do
            if next(pl.fryWants) and needRestock(pl.S.fry, pl.fryWants) and not restock(lc, pl.S.fry, "the Frying station") then
                return
            end
            if not alive() then
                return
            end
            if next(pl.rawWants) and needRestock(pl.S.deep, pl.rawWants) and not restock(lc, pl.S.deep, "the Deep-Fry station") then
                return
            end
            if not alive() then
                return
            end
            if next(pl.fryWants) or next(pl.fryRawWants) then
                anyFry = true
            end
        end
        if anyFry then
            local fryPlans = active
            if other and next(other.fryWants) and not needRestock(other.S.fry, other.fryWants) then
                fryPlans = { active[1], other }
            end
            local ok, why = fryAll(lc, fryPlans)
            if not ok then
                problem("Frying", why)
                task.wait(1)
                return
            end
        end
        -- the vegetables of this side, then the other side's board right after, then the burgers and sides
        if other and next(other.chopWants) and next(active[1].chopWants) and not needRestock(other.S.chop, other.chopWants) then
            if not alive() then
                return
            end
            local okC = true
            if needRestock(active[1].S.chop, active[1].chopWants) then
                okC = restock(lc, active[1].S.chop, "the Chopping station")
            end
            if okC then
                local ok1, why1 = chopVeg(lc, active[1].S.chop, active[1].chopWants)
                if ok1 then
                    active[1].chopWants = {}
                    local ok2, why2 = chopVeg(lc, other.S.chop, other.chopWants)
                    if not ok2 then
                        problem("Chopping", why2)
                    end
                else
                    problem("Chopping", why1)
                end
            end
        end
        for _, pl in ipairs(active) do
            if not alive() then
                return
            end
            if pl ~= active[1] then
                if workersOn(pl.idx) > 0 and workersOn(3 - pl.idx) == 0 then
                    break -- somebody started on that side meanwhile
                end
                setStatus("Switching to the " .. (pl.idx == 1 and "right" or "left") .. " side")
            end
            if not finishSide(lc, pl) then
                -- tried once more next time; failing again, the other side gets its turn
                sideFails += 1
                if sideFails >= 2 then
                    side, sideFails = pl.idx, 0
                end
                return
            end
            side, sideFails = pl.idx, 0
        end
        progress()
    end

    -- Entry points
    local busy = false

    -- stuck watchdog (seen: the cook stuck at the Assembly board between the ingredient bins): an ingredient / burger held
    -- in the drag for 10 s (putting one in place takes ~1-3 s) or a minigame open for 8 s is stuck. It is let go with the
    -- game's own stopDrag / LineFollow:Cleanup; the step that waited on it then fails and the cook goes on
    local watching = false
    local function startWatchdog()
        if watching then
            return
        end
        watching = true
        task.spawn(function()
            local held, heldSince, lfSince = nil, 0, nil
            while hooked and running and farming do
                local lcNow = lineCook()
                if lcNow then
                    pcall(trackWorkers, lcNow)
                end
                local okD, obj = pcall(function()
                    return DS:GetDraggedObject()
                end)
                obj = okD and obj or nil
                if obj ~= held then
                    held, heldSince = obj, os.clock()
                elseif obj and os.clock() - heldSince > 10 then
                    warn("[Legit Farm Job] cook: " .. tostring(obj) .. " was held for 10 s (stuck), it is let go")
                    aim = nil
                    pcall(dropObj, nil)
                    held = nil
                end
                local okL, lfOn = pcall(function()
                    return LF:IsRunning()
                end)
                if okL and lfOn then
                    lfSince = lfSince or os.clock()
                    if os.clock() - lfSince > 8 then
                        warn("[Legit Farm Job] cook: a minigame stayed open for 8 s (stuck), it is closed")
                        pcall(function()
                            LF:Cleanup()
                        end)
                        lfSince = nil
                    end
                else
                    lfSince = nil
                end
                task.wait(0.5)
            end
            watching = false
        end)
    end

    local function stepInner()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(COOK_ID) then
            setStatus("Start the Fast Food Worker job first")
            task.wait(1)
            return
        end
        local _, hum = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        if autoJumpWas == nil then
            autoJumpWas = hum.AutoJumpEnabled
        end
        hum.AutoJumpEnabled = false
        if not init() then
            setStatus("Cook modules not found")
            task.wait(2)
            return
        end
        local lc = lineCook()
        if not lc then
            setStatus("Waiting for the kitchen")
            task.wait(1)
            return
        end
        installHooks()
        startWatchdog()
        if os.clock() - lastStep > 5 then
            progress()
        end
        lastStep = os.clock()
        if os.clock() - lastProgress > 90 then
            setStatus("Stuck, resetting")
            aim = nil
            pcall(function()
                dropObj(nil)
            end)
            leave(nil)
            table.clear(badOrder)
            table.clear(failCount)
            handlerCache = nil
            progress()
            task.wait(1)
            return
        end
        local ok, err = pcall(cycle, lc)
        if not ok then
            warn("[Legit Farm Job] cook: " .. tostring(err))
            setStatus("Error, retrying")
            aim = nil
            task.wait(1.5)
        end
        task.wait(0.1)
    end

    function C.step()
        busy = true
        local ok, err = pcall(stepInner)
        busy = false
        if not ok then
            error(err, 0)
        end
    end

    function C.forceEnd()
        local t0 = os.clock()
        while busy and os.clock() - t0 < 6 do
            task.wait(0.05)
        end
        C.stop()
        if not isWorkingJob(COOK_ID) then
            return true
        end
        local stats = ReplicatedStorage:FindFirstChild("Stats")
        stats = stats and stats:FindFirstChild(LocalPlayer.Name)
        local activity = stats and stats:FindFirstChild("Activity")
        local act0 = activity and activity.Value
        local function ended()
            if activity then
                return activity.Value ~= act0 and not isWorkingJob(COOK_ID)
            end
            return not isWorkingJob(COOK_ID)
        end
        local function attachSomewhere()
            local lc = lineCook()
            local _, _, root = getChar()
            if not (lc and root) then
                return false
            end
            local okHeld, held = pcall(function()
                return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
            end)
            if okHeld and held and held.Name == "Closed Cardboard Box" then
                pcall(function()
                    JobHandler.Shared.EquipmentService:UnequipItem(LocalPlayer, "Closed Cardboard Box", true)
                end)
                task.wait(0.6)
            end
            local list = {}
            for _, group in pairs(lc.WorkStations) do
                for _, st in pairs(group) do
                    if not takenByOther(st) then
                        table.insert(list, { st = st, d = (st.AttachPosition - root.Position).Magnitude })
                    end
                end
            end
            table.sort(list, function(a, b)
                return a.d < b.d
            end)
            for i = 1, math.min(#list, 3) do
                local st = list[i].st
                local cb = callbackFor(st.StationModel:FindFirstChild("InteractionRoot"))
                if cb and gameSafe(cb) then
                    pcall(cb)
                    local t1 = os.clock()
                    while os.clock() - t1 < 4 and not atStation(st) do
                        task.wait(0.1)
                    end
                    if atStation(st) then
                        return true
                    end
                end
            end
            return false
        end
        if not myWeld() then
            local _, hum0, root0 = getChar()
            if hum0 and root0 then
                hum0:MoveTo(root0.Position)
            end
            attachSomewhere()
        end
        local done = false
        for _ = 1, 3 do
            local _, _, root = getChar()
            if not ended() then
                if not (root and iceInsideArea(root.Position)) then
                    pcall(function()
                        JobHandler:RequestStopWorking()
                    end)
                    task.wait(0.5)
                end
                if not ended() then
                    pcall(function()
                        JobHandler:StopWorking()
                    end)
                end
            end
            local t1 = os.clock()
            while os.clock() - t1 < 1.2 and not ended() do
                task.wait(0.1)
            end
            if ended() then
                done = true
                break
            end
            if not myWeld() then
                attachSomewhere()
            end
        end
        return done
    end

    function C.stop()
        pcall(function()
            if DS and DS:GetDraggedObject() then
                dropObj(nil)
            end
        end)
        removeHooks()
        handlerCache = nil
        if autoJumpWas ~= nil then
            local _, h0 = getChar()
            if h0 then
                h0.AutoJumpEnabled = autoJumpWas
            end
            autoJumpWas = nil
        end
        progress()
    end

    return C
end)()

-- Mood Station: Auto Mood, one pass on the player's own plot - bathtub + TV (Hygiene, Fun), bed (Energy),
-- fridge quick meal Pears (Hunger). Everything is the game's own menus / buttons; walking is Humanoid:MoveTo
-- along pathfinding waypoints.
NC.mood = (function()
    local M = {}
    local MOODS = { "Fun", "Hygiene", "Hunger", "Energy" }
    local target = { Fun = 100, Hygiene = 100, Hunger = 100, Energy = 100 }
    local on, gen = false, 0
    local statusLabel, lastStatus, toggleObj
    local finishing = false

    local function status(text)
        if statusLabel and text ~= lastStatus then
            lastStatus = text
            withUiIdentity(function()
                statusLabel:Set("Status: " .. text)
            end)
        end
    end

    local function moodValue(name)
        local stats = ReplicatedStorage:FindFirstChild("Stats")
        local me = stats and stats:FindFirstChild(LocalPlayer.Name)
        local md = me and me:FindFirstChild("MoodData")
        local v = md and md:FindFirstChild(name)
        return v and v.Value or nil
    end

    local function reached(name)
        local v = moodValue(name)
        return v ~= nil and v >= math.min(target[name], 99.5)
    end

    local function safe()
        return DataService.FireServer == origFireServer and DataService.InvokeServer == origInvokeServer
    end

    -- the objects on the player's own plot, by the game's item types
    local function findObjects()
        local plots = workspace:FindFirstChild("Plots")
        local plot = plots and plots:FindFirstChild("Plot_" .. LocalPlayer.Name)
        local house = plot and plot:FindFirstChild("House")
        local found = {}
        if not house then
            return found
        end
        local _, _, root = getChar()
        local function consider(kind, obj)
            local p = obj:GetPivot().Position
            local d = root and (p - root.Position).Magnitude or 0
            if not found[kind] or d < found[kind].d then
                found[kind] = { obj = obj, d = d }
            end
        end
        local function check(obj)
            local ok, it = pcall(function()
                return JobHandler.Items:GetItem(obj.Name)
            end)
            if not (ok and it) then
                return
            end
            local function is(t)
                local okT, r = pcall(function()
                    return it:IsType(t)
                end)
                return okT and r
            end
            if is("Bathtub") then
                consider("tub", obj)
            elseif is("TV") then
                consider("tv", obj)
            elseif is("Fridge") and obj:FindFirstChild("AttachPos") then
                consider("fridge", obj)
            elseif it.Type == "Beds" then
                consider("bed", obj)
            end
        end
        for _, group in ipairs(house:GetChildren()) do
            for _, obj in ipairs(group:GetChildren()) do
                if obj:FindFirstChild("ObjectModel") then
                    check(obj)
                end
                local ih = obj:FindFirstChild("ItemHolder")
                if ih then
                    for _, it in ipairs(ih:GetChildren()) do
                        if it:FindFirstChild("ObjectModel") then
                            check(it)
                        end
                    end
                end
            end
        end
        return {
            tub = found.tub and found.tub.obj,
            tv = found.tv and found.tv.obj,
            bed = found.bed and found.bed.obj,
            fridge = found.fridge and found.fridge.obj,
        }
    end

    -- Walking: Humanoid:MoveTo along PathfindingService waypoints, the next waypoint is taken before the current
    -- one is reached so it keeps walking
    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    local function walkPath(goal, alive)
        for _ = 1, 3 do
            local _, hum, root = getChar()
            if not (hum and root) or not alive() then
                return false
            end
            if (flat(root.Position) - flat(goal)).Magnitude <= 1.5 then
                return true
            end
            -- a path with no jumps first (a jump in a tight room is a hop onto the bed / stand next to the goal), the
            -- jumping agent only when there is no other way; a path request that hangs counts as no path after 3 s
            local path
            for _, cfg in ipairs(AGENT_TRIES) do
                local p = PathfindingService:CreatePath(cfg)
                local done, ok = false, false
                task.spawn(function()
                    ok = pcall(function()
                        p:ComputeAsync(root.Position, goal)
                    end)
                    done = true
                end)
                local tc = os.clock()
                while not done and os.clock() - tc < 3 and alive() do
                    task.wait(0.05)
                end
                if done and ok and p.Status == Enum.PathStatus.Success then
                    path = p
                    break
                end
            end
            if not path then
                return false
            end
            local wps = path:GetWaypoints()
            local blocked = false
            for i = 2, #wps do
                local wp = wps[i].Position
                if wps[i].Action == Enum.PathWaypointAction.Jump then
                    hum.Jump = true
                    -- (the control script resets Jump every frame: the jump state is set directly. Found live: getting
                    -- out of the tub left the character standing in its basin, where only a path with a jump gets out,
                    -- and a jump that did not happen walked it into the tub's side until the stall check gave up)
                    if hum.FloorMaterial ~= Enum.Material.Air then
                        hum:ChangeState(Enum.HumanoidStateType.Jumping)
                    end
                end
                hum:MoveTo(wp)
                local r = i < #wps and 2 or 1.2
                local t0, ref, refT = os.clock(), root.Position, os.clock()
                while true do
                    if not alive() then
                        return false
                    end
                    if (flat(root.Position) - flat(wp)).Magnitude <= r then
                        break
                    end
                    if os.clock() - t0 > 4 then
                        blocked = true
                        break
                    end
                    if os.clock() - refT > 0.8 then
                        if (flat(root.Position) - flat(ref)).Magnitude < 0.5 then
                            blocked = true
                            break
                        end
                        ref, refT = root.Position, os.clock()
                    end
                    RunService.Heartbeat:Wait()
                end
                if blocked then
                    break
                end
            end
            if (flat(root.Position) - flat(goal)).Magnitude <= 2 then
                -- (found live: a walk that ended with a jump "arrived" in the air, and the bed's "Sleep" clicked 0.2 s
                -- later did not take; it is used once the character stands again)
                local tl = os.clock()
                while hum.FloorMaterial == Enum.Material.Air and os.clock() - tl < 1 and alive() do
                    task.wait(0.05)
                end
                return true
            end
        end
        return false
    end

    -- floor spots around a point next to the object, nearest first; the first one with a path is walked
    local function walkNear(obj, center, alive, maxR)
        -- the object's own footprint (+ room for the character): spots under / inside it can't be stood on (seen
        -- live: the ring around a long tub's middle put spots under the tub, pathfinding still said Success)
        local okB, bcf, bsz = pcall(function()
            local om = obj:FindFirstChild("ObjectModel")
            if om and om:IsA("Model") then
                return om:GetBoundingBox()
            end
            return obj.CFrame, obj.Size
        end)
        local function underObj(p)
            if not (okB and bcf) then
                return false
            end
            local rel = bcf:PointToObjectSpace(p)
            return math.abs(rel.X) < bsz.X / 2 + 1.2 and math.abs(rel.Z) < bsz.Z / 2 + 1.2
        end
        -- up to 3 rounds: if no spot works, step away from the object and scan again from there
        for round = 1, 3 do
            local char, hum, root = getChar()
            if not (root and alive()) then
                return false
            end
            local params = RaycastParams.new()
            params.FilterType = Enum.RaycastFilterType.Exclude
            params.FilterDescendantsInstances = { char, obj }
            -- a spot must be the floor itself, not the top of other furniture: in a tight layout (tub, TV stand, bed and
            -- fridge side by side) a ring spot could land on the stand / bed next to it, and the walk hopped onto it or
            -- pushed into it
            local house = obj:FindFirstAncestor("House")
            local function onFurniture(inst)
                if not house then
                    return false
                end
                for _, folder in ipairs({ "Objects", "Counters", "FrontObjects" }) do
                    local f = house:FindFirstChild(folder)
                    if f and inst:IsDescendantOf(f) then
                        return true
                    end
                end
                return inst:FindFirstAncestor("ItemHolder") ~= nil
            end
            local spots = {}
            for _, r in ipairs({ 2.5, 3.5, 4.5, 5.5, 6.5 }) do
                if not maxR or r <= maxR then
                    for k = 0, 11 do
                        local a = k * math.pi / 6
                        local h = workspace:Raycast(Vector3.new(center.X + math.cos(a) * r, center.Y + 4, center.Z + math.sin(a) * r),
                            Vector3.new(0, -12, 0), params)
                        if h and h.Instance.CanCollide and h.Position.Y < center.Y + 1 and not underObj(h.Position)
                            and not onFurniture(h.Instance) then
                            -- (found live: ranked by the walk first, it stopped on the near side 6+ studs from the tub's
                            -- seat and "Use" did not take from there; the ring nearest the object comes first now, the
                            -- walk only decides within a ring)
                            table.insert(spots, { p = h.Position, d = r * 10 + (h.Position - root.Position).Magnitude })
                        end
                    end
                end
            end
            table.sort(spots, function(a, b)
                return a.d < b.d
            end)
            local tries = 0
            for _, s in ipairs(spots) do
                if not alive() or tries >= 6 then
                    break
                end
                tries += 1
                if walkPath(s.p, alive) then
                    return true
                end
            end
            if round < 3 and alive() and hum then
                local away = flat(root.Position) - flat(center)
                away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
                walkPath(root.Position + away * 3, alive)
            end
        end
        return false
    end

    -- the game's own interaction menu of an object
    local function closeMenu()
        pcall(function()
            InteractionHandler:CloseMenu()
        end)
    end

    local function clickMenu(obj, text)
        if not (InteractionHandler and safe()) then
            return false
        end
        closeMenu()
        local ok, m = pcall(function()
            return InteractionHandler:ShowMenu(obj)
        end)
        local idx
        if ok and type(m) == "table" and type(m.Buttons) == "table" then
            for k, v in pairs(m.Buttons) do
                if tostring(v.Text or ""):gsub("%[ICON:%d+%]", "") == text then
                    idx = k
                end
            end
        end
        if not idx then
            closeMenu()
            return false
        end
        task.spawn(function()
            pcall(function()
                m:Click(idx)
            end)
        end)
        return true
    end

    local function attached()
        local ok, w = pcall(function()
            return JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
        end)
        return ok and w ~= nil
    end

    -- jumping while attached is the game's own way out (CharacterHandler detaches on Jump)
    local function jumpOut(alive)
        local t0 = os.clock()
        while attached() and os.clock() - t0 < 4 do
            local _, hum = getChar()
            if hum then
                hum.Jump = true
            end
            task.wait(0.3)
        end
        return not attached()
    end

    local function waitFor(cond, timeout, alive)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.1)
        end
        return cond()
    end

    local function tvOn(tv)
        local od = tv and tv:FindFirstChild("ObjectData")
        local v = od and od:FindFirstChild("IsOn")
        return v and v.Value == true
    end

    -- 1. bathtub + TV until Hygiene and Fun reach their targets
    local function doBath(o, alive)
        if reached("Hygiene") and reached("Fun") then
            return true
        end
        if not o.tub then
            status("No bathtub found on your plot")
            task.wait(2)
            return false
        end
        local ap = o.tub:FindFirstChild("AttachPos1")
        status("Walking to the " .. o.tub.Name)
        if not walkNear(o.tub, ap and ap.WorldPosition or o.tub:GetPivot().Position, alive) then
            status("Can't reach the " .. o.tub.Name)
            task.wait(2)
            return false
        end
        local uses = 0
        local lastFun, funT, watchAt = moodValue("Fun") or 0, os.clock(), 0
        -- the TV is given up (the tub goes on for Hygiene) when it can't be turned on from the tub after 3 tries or Fun
        -- has not gone up for 20 s while watching; with no TV, Fun is only waited for while it is still going up - so the
        -- tub never waits for a Fun that can't come (it could sit there forever before)
        local tvTries, tvGiveUp = 0, false
        local riseT, riseFun = os.clock(), moodValue("Fun") or 0 -- (when Fun last went up: only a real rise moves it)
        local function funDone()
            local f = moodValue("Fun") or 0
            if f > riseFun + 0.2 then
                riseFun, riseT = f, os.clock()
            end
            if reached("Fun") then
                return true
            end
            if not o.tv or tvGiveUp then
                return os.clock() - riseT > 20
            end
            return false
        end
        while alive() and not (reached("Hygiene") and funDone()) do
            if not attached() then
                if uses >= 3 then
                    status("Can't get in the " .. o.tub.Name)
                    task.wait(2)
                    return false
                end
                uses += 1
                if uses > 1 then
                    -- the last try did not get in: closer first (the spot could be just out of reach)
                    status("Walking closer to the " .. o.tub.Name)
                    walkNear(o.tub, ap and ap.WorldPosition or o.tub:GetPivot().Position, alive, 3.5)
                end
                status("Getting in the " .. o.tub.Name)
                clickMenu(o.tub, "Use")
                waitFor(attached, 6, alive)
                closeMenu()
                watchAt = 0
                riseT = os.clock()
            elseif o.tv and not tvGiveUp and not reached("Fun") and not tvOn(o.tv) then
                tvTries += 1
                if tvTries > 3 then
                    tvGiveUp = true
                    riseT = os.clock()
                    status("The TV can't be turned on from the " .. o.tub.Name .. ", Hygiene only")
                else
                    status("Turning on the TV")
                    clickMenu(o.tv, "Turn On")
                    waitFor(function()
                        return tvOn(o.tv)
                    end, 3, alive)
                    closeMenu()
                    watchAt = 0
                end
            elseif o.tv and not tvGiveUp and not reached("Fun") and watchAt > 0 and os.clock() - riseT > 20 then
                tvGiveUp = true
                riseT = os.clock()
                status("Fun is not going up from the TV, Hygiene only")
            elseif o.tv and not tvGiveUp and not reached("Fun") and (watchAt == 0 or (os.clock() - funT > 5 and os.clock() - watchAt > 5)) then
                status("Watching TV")
                clickMenu(o.tv, "Watch")
                task.wait(1)
                closeMenu()
                watchAt, funT, lastFun = os.clock(), os.clock(), moodValue("Fun") or 0
            else
                local fun = moodValue("Fun") or 0
                if fun > lastFun + 0.2 then
                    lastFun, funT = fun, os.clock()
                end
                status(string.format("In the tub: Hygiene %d%%, Fun %d%%", math.floor(moodValue("Hygiene") or 0), math.floor(fun)))
                task.wait(0.3)
            end
        end
        if not alive() then
            return false
        end
        status("Getting out of the " .. o.tub.Name)
        jumpOut(alive)
        task.wait(0.6)
        if o.tv and tvOn(o.tv) then
            status("Turning off the TV")
            clickMenu(o.tv, "Turn Off")
            waitFor(function()
                return not tvOn(o.tv)
            end, 3, alive)
            closeMenu()
        end
        return true
    end

    -- 2. bed until Energy reaches its target
    local function doBed(o, alive)
        if reached("Energy") then
            return true
        end
        if not o.bed then
            status("No bed found on your plot")
            task.wait(2)
            return false
        end
        local ap = o.bed:FindFirstChild("AttachPos1")
        status("Walking to the " .. o.bed.Name)
        if not walkNear(o.bed, ap and ap.WorldPosition or o.bed:GetPivot().Position, alive) then
            status("Can't reach the " .. o.bed.Name)
            task.wait(2)
            return false
        end
        local uses = 0
        while alive() and not reached("Energy") do
            if not attached() then
                if uses >= 3 then
                    status("Can't get in the " .. o.bed.Name)
                    task.wait(2)
                    return false
                end
                uses += 1
                if uses > 1 then
                    -- the last try did not get in: closer first (the spot could be just out of reach)
                    status("Walking closer to the " .. o.bed.Name)
                    walkNear(o.bed, ap and ap.WorldPosition or o.bed:GetPivot().Position, alive, 3.5)
                end
                status("Going to sleep")
                clickMenu(o.bed, "Sleep")
                waitFor(attached, 6, alive)
                closeMenu()
            else
                status(string.format("Sleeping: Energy %d%%", math.floor(moodValue("Energy") or 0)))
                task.wait(0.3)
            end
        end
        if not alive() then
            return false
        end
        status("Getting out of the " .. o.bed.Name)
        jumpOut(alive)
        task.wait(0.6)
        return true
    end

    local function equippedName()
        local ok, eq = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and eq and tostring(eq) or nil
    end

    local function eating()
        local ok, r = pcall(function()
            return JobHandler.Shared.FoodService:IsEating(LocalPlayer.Character)
        end)
        return ok and r
    end

    -- the Quick Meals list's own Take button of a row (the game's ListFrameHandler handler)
    -- the fridge's own "Take Quick Meal" (InteractionData) asks CookingUI:ShowQuickFoodFrame() for the pick, then
    -- sends {Type = "TakeQuickFood", Name = pick._itemName} itself. For that one call the pick is answered with the
    -- item (the same entry the list returns), so the list window (and its blur) never opens; the original function
    -- is put back right away.
    local function takeQuickMeal(fridge, item, alive)
        local CU = JobHandler.Modules and JobHandler.Modules.CookingUI
        local orig = type(CU) == "table" and rawget(CU, "ShowQuickFoodFrame")
        local okI, it = pcall(function()
            return JobHandler.Items:GetItem(item)
        end)
        if not (type(orig) == "function" and not (isexecutorclosure and isexecutorclosure(orig)) and okI and it and safe()) then
            return false
        end
        local used = false
        CU.ShowQuickFoodFrame = function()
            used = true
            CU.ShowQuickFoodFrame = orig
            -- the server first puts the character at the fridge and only then waits for the pick (seen live: an
            -- instant answer was missed and left the character stuck at the fridge), so answer after that, like a
            -- player picking from the list
            local t0 = os.clock()
            while not attached() and os.clock() - t0 < 3 do
                task.wait(0.05)
            end
            task.wait(0.4)
            return { _itemName = item }
        end
        local clicked = clickMenu(fridge, "Take Quick Meal")
        if clicked then
            waitFor(function()
                return used
            end, 4, alive)
        end
        if CU.ShowQuickFoodFrame ~= orig then
            CU.ShowQuickFoodFrame = orig
        end
        return clicked and used
    end

    -- "Eat All": the hotbar's hold action of the equipped food (the game's own Food module)
    local function eatAll()
        local ed = HotbarUI.EquipData
        local f = type(ed) == "table" and ed.HoldFunction
        if not (f and ed.Name == "Pear" and cleanSafe(f)) then
            return false
        end
        task.spawn(function()
            pcall(function()
                HotbarUI:DoEquipHoldAction()
            end)
        end)
        return true
    end

    -- 3. fridge quick meal Pears until Hunger reaches its target
    local function doFood(o, alive)
        if reached("Hunger") then
            return true
        end
        if not o.fridge then
            status("No fridge found on your plot")
            task.wait(2)
            return false
        end
        local fails = 0
        while alive() and not reached("Hunger") do
            if fails >= 3 then
                status("Can't get a Pear from the " .. o.fridge.Name)
                task.wait(2)
                return false
            end
            local _, _, root = getChar()
            local ap = o.fridge:FindFirstChild("AttachPos")
            local center = ap and ap.WorldPosition or o.fridge:GetPivot().Position
            if root and (flat(root.Position) - flat(center)).Magnitude > 5 then
                status("Walking to the " .. o.fridge.Name)
                if not walkNear(o.fridge, center, alive) then
                    status("Can't reach the " .. o.fridge.Name)
                    task.wait(2)
                    return false
                end
            end
            if equippedName() ~= "Pear" then
                status("Taking a Pear")
                local okTake = takeQuickMeal(o.fridge, "Pear", alive)
                closeMenu()
                if not (okTake and waitFor(function()
                    return equippedName() == "Pear"
                end, 5, alive)) then
                    if attached() then
                        jumpOut(alive) -- never left standing at the fridge
                    end
                    fails += 1
                    task.wait(1)
                    continue
                end
            end
            status(string.format("Eating a Pear: Hunger %d%%", math.floor(moodValue("Hunger") or 0)))
            if not eatAll() then
                fails += 1
                task.wait(1)
                continue
            end
            waitFor(eating, 3, alive)
            if waitFor(function()
                return equippedName() ~= "Pear" and not eating()
            end, 20, alive) then
                fails = 0
            else
                fails += 1
            end
            task.wait(0.3)
        end
        return alive()
    end

    local function doneText()
        local same = true
        for _, n in ipairs(MOODS) do
            if target[n] ~= target.Fun then
                same = false
            end
        end
        if same then
            return "Your moods are all at " .. target.Fun .. "%"
        end
        return string.format("Your moods are at their targets: Fun %d%%, Hygiene %d%%, Hunger %d%%, Energy %d%%",
            target.Fun, target.Hygiene, target.Hunger, target.Energy)
    end

    local function setToggle(v)
        if toggleObj then
            withUiIdentity(function()
                toggleObj:Set(v)
            end)
        end
    end

    function M.stop(text)
        on = false
        gen += 1
        closeMenu()
        stopWalk()
        if attached() then
            pcall(function()
                JobHandler.Modules.CharacterHandler:Detach()
            end)
        end
        status(text or "Idle")
    end

    function M.start()
        if on then
            return
        end
        on = true
        gen += 1
        local myGen = gen
        local function alive()
            return running and on and gen == myGen
        end
        task.spawn(function()
            local ok, err = pcall(function()
                local o = findObjects()
                local steps = { doBath, doBed, doFood }
                for _, step in ipairs(steps) do
                    if not alive() then
                        return
                    end
                    step(o, alive)
                end
                if alive() then
                    -- one pass only: done, the toggle goes off and the result stays on the status line
                    on = false
                    finishing = true
                    setToggle(false)
                    finishing = false
                    stopWalk()
                    status(doneText())
                end
            end)
            if not ok then
                warn("[Legit Farm Job] auto mood: " .. tostring(err))
                if gen == myGen then
                    M.stop("Error, stopped")
                    finishing = true
                    setToggle(false)
                    finishing = false
                end
            end
        end)
    end

    function M.shutdown()
        if on then
            M.stop()
        end
        on = false
        gen += 1
    end

    function M.buildUI(tab)
        tab:CreateSection("Mood targets")
        for _, n in ipairs(MOODS) do
            tab:CreateSlider({
                Name = n,
                Range = { 1, 100 },
                Increment = 1,
                Suffix = "%",
                CurrentValue = target[n],
                Flag = "LFJ_Mood_" .. n,
                Callback = function(v)
                    target[n] = math.clamp(math.floor(tonumber(v) or 100), 1, 100)
                end,
            })
        end
        tab:CreateSection("Auto Mood")
        toggleObj = tab:CreateToggle({
            Name = "Auto Mood",
            CurrentValue = false,
            Flag = "LFJ_AutoMood",
            Callback = function(value)
                if finishing then
                    return
                end
                if value then
                    M.start()
                elseif on then
                    M.stop("Idle")
                end
            end,
        })
        statusLabel = tab:CreateLabel("Status: Idle")
        -- Auto Mood On Breaks (works with the Jobs tab's Break Options, NC.breaks)
        tab:CreateSection("Auto Mood On Breaks")
        tab:CreateToggle({
            Name = "Auto Mood On Breaks",
            CurrentValue = false,
            Flag = "LFJ_MoodOnBreaks",
            Callback = function(value)
                NC.moodOnBreaks = value
                if not value and NC.breaks then
                    pcall(NC.breaks.moodOff)
                end
            end,
        })
    end

    -- (for the Break Options cycle) Auto Mood running, any mood under its target, and the toggle turned on / off
    function M.isOn()
        return on
    end
    function M.needs()
        for _, n in ipairs(MOODS) do
            if not reached(n) then
                return true
            end
        end
        return false
    end
    function M.setOn(v)
        setToggle(v)
    end

    return M
end)()

-- the plot's ground: its own Ground part (250 x 250), else the biggest "Ground" in GroundParts (several pieces live; the
-- first one found was a small piece at the far edge). Used by Auto Store and the roommate plots.
function NC.plotGroundPart(plot)
    local g = plot and plot:FindFirstChild("Ground")
    if g and g:IsA("BasePart") then
        return g
    end
    local gp = plot and plot:FindFirstChild("GroundParts")
    local best
    for _, c in ipairs(gp and gp:GetChildren() or {}) do
        if c.Name == "Ground" and c:IsA("BasePart") and (not best or c.Size.X * c.Size.Z > best.Size.X * best.Size.Z) then
            best = c
        end
    end
    return best
end

-- Auto Store (food on the player's own plot): the same storing as the roommate section below (NC.shared), on the
-- player's own plot - food on tables / counters and on the floor, the tray filled to 21, every side of a table tried,
-- walking inside the fence only (jumps when blocked), never turning itself off
NC.store = (function()
    local S = {}
    local CoreGui = game:GetService("CoreGui")
    local UserInputService = game:GetService("UserInputService")
    local ESP_FILL, ESP_FILL_T = Color3.fromRGB(255, 120, 120), 0.55
    local HOVER_FILL, HOVER_FILL_T = Color3.fromRGB(255, 30, 30), 0.1

    local plot
    local foods, labelOf, partOf = {}, {}, {}
    local selected = {} -- food part -> true
    local known = setmetatable({}, { __mode = "k" })
    -- food dropped from the list while selected (streamed out of this client / moved): selected again when it is back
    local streamedOut = setmetatable({}, { __mode = "k" })
    local deselectedKinds = {}
    local labelStore, labelSeq = setmetatable({}, { __mode = "k" }), {}
    local SELECT_ALL, DESELECT_ALL = "Select All", "Deselect All"
    local highlights = {}
    local badUntil = {} -- food part -> time it may be tried again
    local unreachable = setmetatable({}, { __mode = "k" })
    local failCount = setmetatable({}, { __mode = "k" })
    local trayMax
    local TRAY_MAX = 21
    local dropdown, statusLabel, lastStatus, toggleObj
    local suppress, espOn, storing, finishing, pending = false, false, false, false, false
    local plotConns, inputConns = {}, {}
    local espFolder, hovered
    local uiDirty = false
    local toPlotAt = 0
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Include

    -- while it finishes (turned off with food on the tray) only the trip to the fridge counts as running: the grab loop
    -- and anything it is in the middle of stop at once (seen live: the grab loop went on during that trip, walked back
    -- to the food and turned the character around)
    local finishThread
    local function active()
        return running and (storing or (finishing and coroutine.running() == finishThread))
    end

    local function status(text)
        if statusLabel and text ~= lastStatus then
            lastStatus = text
            withUiIdentity(function()
                statusLabel:Set("Status: " .. text)
            end)
        end
    end

    local function tr(key, fallback)
        local ok, s = pcall(function()
            return JobHandler.Modules.TranslationHandler:Format(key)
        end)
        return ok and type(s) == "string" and s ~= "" and s or fallback
    end

    -- Food on the plot
    -- food put down on the floor is a part straight in a House group (House.Objects), not in an ItemHolder
    local function onFloor(part)
        local g = part.Parent
        return g ~= nil and g.Parent ~= nil and g.Parent.Name == "House" and g.Parent.Parent == plot
    end

    local function foodData(part)
        if part:IsA("BasePart") and part.Parent and (part.Parent.Name == "ItemHolder" or onFloor(part)) then
            local ok, it = pcall(function()
                return JobHandler.Items:GetItem(part.Name)
            end)
            if ok and it and it.Type == "Food" then
                return it
            end
        end
    end

    local function findPlot()
        local plots = workspace:FindFirstChild("Plots")
        return plots and plots:FindFirstChild("Plot_" .. LocalPlayer.Name)
    end

    local function collect()
        local out = {}
        local house = plot and plot:FindFirstChild("House")
        if not house then
            return out
        end
        local function scan(holder)
            for _, f in ipairs(holder:GetChildren()) do
                if foodData(f) then
                    table.insert(out, f)
                end
            end
        end
        for _, group in ipairs(house:GetChildren()) do
            local h = group:FindFirstChild("ItemHolder")
            if h then
                scan(h)
            end
            for _, obj in ipairs(group:GetChildren()) do
                local ih = obj:FindFirstChild("ItemHolder")
                if ih then
                    scan(ih)
                elseif foodData(obj) then
                    table.insert(out, obj)
                end
            end
        end
        return out
    end

    local function relabel(list)
        -- sort keys read once per part (reading Name / Position inside the sort was a freeze on every grab)
        local key = {}
        for _, p in ipairs(list) do
            local pos = p.Position
            key[p] = { p.Name, pos.X, pos.Z }
        end
        table.sort(list, function(a, b)
            local ka, kb = key[a], key[b]
            if ka[1] ~= kb[1] then
                return ka[1] < kb[1]
            end
            if math.abs(ka[2] - kb[2]) > 0.01 then
                return ka[2] < kb[2]
            end
            return ka[3] < kb[3]
        end)
        local newCount = {}
        for _, p in ipairs(list) do
            if not labelStore[p] then
                newCount[key[p][1]] = (newCount[key[p][1]] or 0) + 1
            end
        end
        for _, p in ipairs(list) do
            if not labelStore[p] then
                local name = key[p][1]
                local seq = (labelSeq[name] or 0) + 1
                labelSeq[name] = seq
                labelStore[p] = (seq == 1 and newCount[name] == 1) and name or (name .. " #" .. seq)
            end
        end
        labelOf, partOf = {}, {}
        for _, p in ipairs(list) do
            labelOf[p] = labelStore[p]
            partOf[labelStore[p]] = p
        end
        foods = list
    end

    local function dropdownFrame()
        local ok, frame = pcall(function()
            for _, root in ipairs({ gethui and gethui() or CoreGui, CoreGui }) do
                local rf = root:FindFirstChild("Rayfield")
                local el = rf and rf:FindFirstChild("Main") and rf.Main:FindFirstChild("Elements")
                local page = el and el:FindFirstChild("Auto Store")
                local d = page and page:FindFirstChild("Food on your plot")
                if d then
                    return d
                end
            end
        end)
        return ok and frame or nil
    end

    local function decorate()
        local frame = dropdownFrame()
        local list = frame and frame:FindFirstChild("List")
        if not list then
            return
        end
        for _, row in ipairs(list:GetChildren()) do
            local part = row:IsA("Frame") and partOf[row.Name]
            if part and not row:FindFirstChild("FoodIcon") then
                local ok, it = pcall(function()
                    return JobHandler.Items:GetItem(part.Name)
                end)
                local title = row:FindFirstChild("Title")
                if ok and it and it.Icon and title then
                    local img = Instance.new("ImageLabel")
                    img.Name = "FoodIcon"
                    img.BackgroundTransparency = 1
                    img.Image = "rbxassetid://" .. tostring(it.Icon)
                    img.Size = UDim2.fromOffset(26, 26)
                    img.AnchorPoint = Vector2.new(0, 0.5)
                    img.Position = UDim2.new(0, 10, 0.5, 0)
                    img.Parent = row
                    title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 34, title.Position.Y.Scale, title.Position.Y.Offset)
                    title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 34, title.Size.Y.Scale, title.Size.Y.Offset)
                end
            end
        end
    end

    -- box adornments: Highlight is capped at 31 and SelectionBox lags with thousands
    local function styleNormal(h)
        h.Color3, h.Transparency = ESP_FILL, ESP_FILL_T
    end

    local function styleHover(h)
        h.Color3, h.Transparency = HOVER_FILL, HOVER_FILL_T
    end

    local function setHover(p)
        if hovered == p then
            return
        end
        local old = hovered
        hovered = p
        local o = old and highlights[old]
        if o then
            styleNormal(o)
        end
        local n = p and highlights[p]
        if n then
            styleHover(n)
        end
    end

    local function rebuildRay()
        local list = {}
        for p in pairs(highlights) do
            table.insert(list, p)
        end
        rayParams.FilterDescendantsInstances = list
        if hovered and not highlights[hovered] then
            hovered = nil
        end
    end

    local function syncESP()
        for p, h in pairs(highlights) do
            if not (espOn and selected[p] and p.Parent) then
                h:Destroy()
                highlights[p] = nil
            end
        end
        if espOn then
            if not (espFolder and espFolder.Parent) then
                espFolder = Instance.new("Folder")
                espFolder.Name = "LFJ_FoodESP"
                espFolder.Parent = gethui and gethui() or CoreGui
            end
            for p in pairs(selected) do
                if p.Parent and not highlights[p] then
                    local h = Instance.new("BoxHandleAdornment")
                    h.Adornee = p
                    h.AlwaysOnTop = true
                    h.ZIndex = 1
                    local model = p:FindFirstChild("ObjectModel")
                    local okBox, cf, size = pcall(function()
                        if model and model:IsA("Model") then
                            return model:GetBoundingBox()
                        end
                    end)
                    if okBox and cf and size then
                        h.CFrame = p.CFrame:ToObjectSpace(cf)
                        h.Size = size
                    else
                        h.Size = Vector3.new(1.2, 1.2, 1.2)
                    end
                    styleNormal(h)
                    h.Parent = espFolder
                    highlights[p] = h
                end
            end
        end
        rebuildRay()
        if not espOn then
            hovered = nil
        end
    end

    local function updateHover()
        if not espOn or next(highlights) == nil then
            setHover(nil)
            return
        end
        local cam = workspace.CurrentCamera
        if not cam then
            return
        end
        local loc = UserInputService:GetMouseLocation()
        local ray = cam:ViewportPointToRay(loc.X, loc.Y)
        local res = workspace:Raycast(ray.Origin, ray.Direction * 300, rayParams)
        local found
        local inst = res and res.Instance
        for _ = 1, 8 do
            if not inst then
                break
            end
            if highlights[inst] then
                found = inst
                break
            end
            inst = inst.Parent
        end
        setHover(found)
    end

    local function setDropdownSelection()
        if not dropdown then
            return
        end
        local current = {}
        for _, p in ipairs(foods) do
            if selected[p] then
                table.insert(current, labelOf[p])
            end
        end
        suppress = true
        withUiIdentity(function()
            dropdown:Set(current)
        end)
        suppress = false
    end

    local function deselect(p)
        if selected[p] then
            selected[p] = nil
            deselectedKinds[p.Name] = true
            setDropdownSelection()
            syncESP()
        end
    end

    local function selectAll(on)
        for _, p in ipairs(foods) do
            selected[p] = on or nil
            deselectedKinds[p.Name] = (not on) or nil
        end
        setDropdownSelection()
        syncESP()
    end

    local function refresh()
        pending = false
        local list = collect()
        relabel(list)
        for _, p in ipairs(list) do
            if not known[p] then
                known[p] = true
                if not deselectedKinds[p.Name] then
                    selected[p] = true
                end
            elseif streamedOut[p] then
                -- the same food back after the game streamed it out of this client (StreamingEnabled) / it was moved:
                -- selected again (it was dropped from the list when it left, and a food seen before was never selected
                -- again: no ESP, never stored)
                streamedOut[p] = nil
                selected[p] = true
            end
        end
        for p in pairs(selected) do
            if not (p.Parent and labelOf[p]) then
                selected[p] = nil
            end
        end
        if dropdown then
            if running and (storing or finishing) then
                -- rebuilding thousands of dropdown rows freezes the game for seconds; done once storing ends
                uiDirty = true
            else
                uiDirty = false
                local options = { SELECT_ALL, DESELECT_ALL }
                for _, p in ipairs(foods) do
                    table.insert(options, labelOf[p])
                end
                suppress = true
                withUiIdentity(function()
                    dropdown:Refresh(options)
                end)
                suppress = false
                decorate()
                setDropdownSelection()
            end
        end
        syncESP()
    end

    -- food that was only taken away (a grab) is dropped from the lists without scanning / sorting the whole plot again
    local removedPending, fullPending = {}, false
    local function quickRemove()
        pending = false
        local gone = removedPending
        removedPending = {}
        if next(gone) == nil then
            return
        end
        local keep = {}
        local frame = dropdownFrame()
        local list = frame and frame:FindFirstChild("List")
        for _, p in ipairs(foods) do
            if gone[p] then
                local l = labelOf[p]
                labelOf[p] = nil
                if selected[p] then
                    streamedOut[p] = true
                end
                selected[p] = nil
                if l then
                    partOf[l] = nil
                    local row = list and list:FindFirstChild(l)
                    if row then
                        row.Visible = false -- the dropdown row of a taken food (the next full refresh rebuilds the list)
                    end
                end
            else
                keep[#keep + 1] = p
            end
        end
        foods = keep
        syncESP()
    end

    local function scheduleRefresh(removed)
        if removed then
            removedPending[removed] = true
        else
            fullPending = true
        end
        if pending or not running then
            return
        end
        pending = true
        task.delay(0.4, function()
            if running then
                if fullPending then
                    fullPending = false
                    table.clear(removedPending)
                    refresh()
                else
                    quickRemove()
                end
            else
                pending = false
            end
        end)
    end

    local function watchPlot()
        for _, c in ipairs(plotConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(plotConns)
        plot = findPlot()
        if plot then
            table.insert(plotConns, plot.DescendantAdded:Connect(function(d)
                if d.Parent and (d.Parent.Name == "ItemHolder" or (d:IsA("BasePart") and onFloor(d))) then
                    scheduleRefresh()
                end
            end))
            table.insert(plotConns, plot.DescendantRemoving:Connect(function(d)
                if d.Parent and (d.Parent.Name == "ItemHolder" or (d:IsA("BasePart") and onFloor(d))) then
                    scheduleRefresh(d)
                end
            end))
        end
        local plots = workspace:FindFirstChild("Plots")
        if plots then
            table.insert(plotConns, plots.ChildAdded:Connect(function(c)
                if c.Name == "Plot_" .. LocalPlayer.Name then
                    watchPlot()
                end
            end))
        end
        scheduleRefresh()
    end

    local function flat(v)
        return Vector3.new(v.X, 0, v.Z)
    end

    -- the plot's ground (NC.plotGroundPart)
    local function groundPart()
        return NC.plotGroundPart(plot)
    end

    -- the fenced yard of the plot: walking never goes outside it
    local bounds
    local function plotBounds()
        if bounds and bounds.plot == plot then
            return bounds.box
        end
        local house = plot and plot:FindFirstChild("House")
        local fences = house and house:FindFirstChild("Fences")
        local x0, x1, z0, z1
        for _, d in ipairs(fences and fences:GetDescendants() or {}) do
            if d:IsA("BasePart") then
                local p, s = d.Position, d.Size
                local ex = (math.abs(d.CFrame.RightVector.X) * s.X + math.abs(d.CFrame.UpVector.X) * s.Y + math.abs(d.CFrame.LookVector.X) * s.Z) / 2
                local ez = (math.abs(d.CFrame.RightVector.Z) * s.X + math.abs(d.CFrame.UpVector.Z) * s.Y + math.abs(d.CFrame.LookVector.Z) * s.Z) / 2
                x0 = math.min(x0 or p.X - ex, p.X - ex)
                x1 = math.max(x1 or p.X + ex, p.X + ex)
                z0 = math.min(z0 or p.Z - ez, p.Z - ez)
                z1 = math.max(z1 or p.Z + ez, p.Z + ez)
            end
        end
        local box = x0 and { x0 = x0, x1 = x1, z0 = z0, z1 = z1 } or nil
        -- a few loose fence pieces are not a fenced yard: then the plot's ground is the limit
        if not box or box.x1 - box.x0 < 20 or box.z1 - box.z0 < 20 then
            local g = groundPart()
            if g and g:IsA("BasePart") then
                box = { x0 = g.Position.X - g.Size.X / 2, x1 = g.Position.X + g.Size.X / 2, z0 = g.Position.Z - g.Size.Z / 2, z1 = g.Position.Z + g.Size.Z / 2 }
            end
        end
        if box then
            bounds = { plot = plot, box = box }
        end
        return box
    end

    -- a table that sits in an opening of the fence is part of the food area: while a food on it is the target, that
    -- table's footprint counts as inside
    local extraZone
    local function inside(v, pad, mainOnly)
        local b = plotBounds()
        if not b or (v.X > b.x0 + pad and v.X < b.x1 - pad and v.Z > b.z0 + pad and v.Z < b.z1 - pad) then
            return true
        end
        local z = not mainOnly and extraZone or nil
        return z ~= nil and v.X > z.x0 + pad and v.X < z.x1 - pad and v.Z > z.z0 + pad and v.Z < z.z1 - pad
    end

    local function tableZone(food)
        local obj = food.Parent and food.Parent.Name == "ItemHolder" and food.Parent.Parent
        local x0, x1, z0, z1
        for _, d in ipairs(obj and obj:GetDescendants() or {}) do
            if d.Name == "PlaceAll" and d:IsA("BasePart") then
                local cf, s = d.CFrame, d.Size
                local ex = (math.abs(cf.RightVector.X) * s.X + math.abs(cf.UpVector.X) * s.Y + math.abs(cf.LookVector.X) * s.Z) / 2
                local ez = (math.abs(cf.RightVector.Z) * s.X + math.abs(cf.UpVector.Z) * s.Y + math.abs(cf.LookVector.Z) * s.Z) / 2
                x0 = math.min(x0 or cf.X - ex, cf.X - ex)
                x1 = math.max(x1 or cf.X + ex, cf.X + ex)
                z0 = math.min(z0 or cf.Z - ez, cf.Z - ez)
                z1 = math.max(z1 or cf.Z + ez, cf.Z + ez)
            end
        end
        return x0 and { x0 = x0 - 1.5, x1 = x1 + 1.5, z0 = z0 - 1.5, z1 = z1 + 1.5 } or nil
    end

    local function pathInside(p)
        for i, wp in ipairs(p:GetWaypoints()) do
            if i > 1 and not inside(wp.Position, 0.8) then
                return false
            end
        end
        return true
    end

    -- the player's control script resets Humanoid.Jump every frame, so the jump state is set directly
    local function hop(hum)
        hum.Jump = true
        if hum.FloorMaterial ~= Enum.Material.Air then
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end

    local function walkTo(goal, within)
        within = within or 2.5
        local hopped = false
        for _ = 1, 3 do
            local _, hum, root = getChar()
            if not hum then
                return false
            end
            if (flat(root.Position) - flat(goal)).Magnitude <= within then
                return true
            end
            local startIn = inside(root.Position, 0)
            local path
            for _, cfg in ipairs(AGENT_TRIES) do
                local p = PathfindingService:CreatePath(cfg)
                -- a path request can hang forever: give it 4 s, then count it as no path
                local done, ok = false, false
                local from = root.Position
                task.spawn(function()
                    ok = pcall(function()
                        p:ComputeAsync(from, goal)
                    end)
                    done = true
                end)
                local tc = os.clock()
                while not done and active() and os.clock() - tc < 4 do
                    task.wait(0.05)
                end
                ok = done and ok
                if ok and p.Status == Enum.PathStatus.Success and (not startIn or pathInside(p)) then
                    path = p
                    break
                end
                task.wait(0.1)
            end
            if not path then
                -- wedged between objects (no path from here): hop toward the goal once, over or onto what is in the
                -- way, then plan again from where it lands
                if hopped then
                    return false
                end
                hopped = true
                local dir = flat(goal) - flat(root.Position)
                dir = dir.Magnitude > 0.1 and dir.Unit or root.CFrame.LookVector
                hum:MoveTo(root.Position + dir * 4)
                hop(hum)
                local th = os.clock()
                while active() and os.clock() - th < 0.9 do
                    RunService.Heartbeat:Wait()
                end
                if not active() then
                    return false
                end
                continue
            end
            local wps = path:GetWaypoints()
            for i, wp in ipairs(wps) do
                if not active() then
                    return false
                end
                if i > 1 then
                    if wp.Action == Enum.PathWaypointAction.Jump then
                        hum.Jump = true
                    end
                    local finished, reached = false, false
                    local conn = hum.MoveToFinished:Connect(function(ok)
                        finished, reached = true, ok
                    end)
                    hum:MoveTo(wp.Position)
                    local t0, refPos, refT = os.clock(), root.Position, os.clock()
                    local jumps = 0
                    while active() and not finished and os.clock() - t0 < 3 do
                        local rp = root.Position
                        if i < #wps and (flat(rp) - flat(wp.Position)).Magnitude <= 1.8 then
                            reached = true
                            break
                        end
                        if os.clock() - refT > 0.8 then
                            if (flat(rp) - flat(refPos)).Magnitude < 0.5 then
                                -- blocked by objects: jump over or onto them (twice at most), then re-plan
                                if jumps >= 2 then
                                    break
                                end
                                jumps += 1
                                hum:MoveTo(wp.Position)
                                hop(hum)
                                t0 += 0.8
                            end
                            refPos, refT = rp, os.clock()
                        end
                        RunService.Heartbeat:Wait()
                    end
                    conn:Disconnect()
                    if not reached then
                        break
                    end
                end
            end
            local _, _, r2 = getChar()
            if r2 and (flat(r2.Position) - flat(goal)).Magnitude <= within + 0.5 then
                return true
            end
            task.wait(0.1)
        end
        return false
    end

    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    local function holding()
        local ok, n, isTray = pcall(function()
            local ES = JobHandler.Shared.EquipmentService
            local tray = ES:HasTray(LocalPlayer)
            if tray then
                local content = tray:FindFirstChild("_trayContent")
                return content and #content:GetChildren() or 0, true
            end
            local eq = ES:GetEquipped(LocalPlayer)
            if eq then
                local it = JobHandler.Items:GetItem(tostring(eq))
                if it and it.Type == "Food" then
                    return 1, false
                end
            end
            return 0, false
        end)
        if ok then
            return n, isTray
        end
        return 0, false
    end

    local function menuOf(obj)
        pcall(function()
            InteractionHandler:CloseMenu()
        end)
        local ok, m = pcall(function()
            return InteractionHandler:ShowMenu(obj)
        end)
        return ok and type(m) == "table" and m or nil
    end

    local function buttonIndex(menu, text, exact)
        for k, v in pairs(menu.Buttons) do
            local t = tostring(v.Text or ""):gsub("%[ICON:%d+%]", "")
            if exact and t == text or (not exact and t:find(text, 1, true)) then
                return k
            end
        end
    end

    local function closeMenu()
        pcall(function()
            InteractionHandler:CloseMenu()
        end)
    end

    local function standPoints(part)
        local char, _, root = getChar()
        local out = {}
        if not root then
            return out
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { char }
        local pos = part.Position
        local skip = { char }
        -- food lying on the floor sits at ground height: ground just has to be below its top
        local groundBelow = onFloor(part) and pos.Y + 0.5 or pos.Y - 0.5
        local function floorFood(inst)
            local a = inst
            while a and a ~= plot do
                if a:IsA("BasePart") and onFloor(a) and foodData(a) then
                    return a
                end
                a = a.Parent
            end
        end
        -- the game lets you take food from about 10 studs, and tables are 15 wide: the middle of a table is only
        -- reachable from the aisle 8-9 studs away. One spot per side (the closest one), so a blocked side falls back
        -- to another.
        for a = 0, 315, 45 do
            local found, top, topR = false, nil, nil
            for _, r in ipairs({ 2.2, 3, 4, 5, 6, 7, 8, 8.75 }) do
                local x = pos.X + math.cos(math.rad(a)) * r
                local z = pos.Z + math.sin(math.rad(a)) * r
                -- other food on the floor is not ground: look through it
                local hit, ff
                for _ = 1, 6 do
                    hit = workspace:Raycast(Vector3.new(x, pos.Y + 1, z), Vector3.new(0, -16, 0), params)
                    ff = hit and floorFood(hit.Instance)
                    if hit and (hit.Instance:FindFirstAncestor("ItemHolder") or ff) then
                        table.insert(skip, ff or hit.Instance)
                        params.FilterDescendantsInstances = skip
                    else
                        break
                    end
                end
                if hit and hit.Position.Y < groundBelow and hit.Instance.CanCollide and not hit.Instance:FindFirstAncestor("ItemHolder") and not ff
                    and inside(hit.Position, 1, true) then
                    table.insert(out, { hit.Position, r * 100 + (hit.Position - root.Position).Magnitude })
                    found = true
                    break
                elseif not top and extraZone and hit and hit.Instance.Name == "PlaceAll" and math.abs(hit.Position.Y - pos.Y) < 0.6
                    and inside(hit.Position, 1) then
                    top = hit.Position
                    topR = r
                end
            end
            if not found and top then
                -- food on a table that fills a fence opening: stand on that table
                table.insert(out, { top, 1000 + topR * 100 + (top - root.Position).Magnitude })
            end
        end
        table.sort(out, function(p, q)
            return p[2] < q[2]
        end)
        return out
    end

    local function take(part)
        local before = holding()
        if before >= TRAY_MAX then
            return false, "full"
        end
        local sawTake = false
        for _ = 1, 3 do
            if not active() then
                return false, "stopped"
            end
            if not part.Parent then
                return true
            end
            local m = menuOf(part)
            local idx = m and buttonIndex(m, tr("I_Take", "Take"), true)
            if idx then
                sawTake = true
                status("Taking " .. part.Name)
                pcall(function()
                    m:Click(idx)
                end)
                local t0 = os.clock()
                while active() and os.clock() - t0 < (before > 0 and 2 or 3) do
                    if not part.Parent or holding() > before then
                        closeMenu()
                        task.wait(0.4 + math.random() * 0.3)
                        return true
                    end
                    task.wait(0.1)
                end
                if before > 0 and active() then
                    -- one take with no answer is not a full tray (a slow answer / food someone else took): the loop only
                    -- calls the tray full when two different foods are refused at the same count
                    closeMenu()
                    return false, "full"
                end
            else
                task.wait(0.3)
            end
            closeMenu()
        end
        return false, sawTake and "failed" or "range"
    end

    local function nearestFridge()
        local house = plot and plot:FindFirstChild("House")
        local _, _, root = getChar()
        if not (house and root) then
            return nil
        end
        local best, bd
        for _, group in ipairs(house:GetChildren()) do
            for _, obj in ipairs(group:GetChildren()) do
                if obj:FindFirstChild("AttachPos") then
                    local ok, isFridge = pcall(function()
                        local it = JobHandler.Items:GetItem(obj.Name)
                        return it and it:IsType("Fridge")
                    end)
                    if ok and isFridge then
                        local d = (obj:GetPivot().Position - root.Position).Magnitude
                        if not bd or d < bd then
                            best, bd = obj, d
                        end
                    end
                end
            end
        end
        return best
    end

    -- Fast Store: the tray stored one food at a time with the fridge's own "Store..." menu (one entry per food on the
    -- tray) instead of its "Store All" (measured live: Store All waits 0.7-1.2 s per food on the server, 10 foods 9.6 s;
    -- one at a time 18 foods in 1.9 s, every one stored). The next food is only stored once the one before has left the
    -- tray, so it never goes faster than the game takes them; false when it stalls (Store All then does the rest)
    local fastMode = false
    local function storeEach(fridge)
        status("Storing the food one by one")
        local allText = tr("I_StoreAll", "Store All")
        local stalls = 0
        local t0 = os.clock()
        while active() and holding() > 0 and os.clock() - t0 < 60 do
            local before = holding()
            local names = {}
            pcall(function()
                local trayObj = JobHandler.Shared.EquipmentService:HasTray(LocalPlayer)
                local content = trayObj and trayObj:FindFirstChild("_trayContent")
                for _, f in ipairs(content and content:GetChildren() or {}) do
                    names[f.Name] = true
                end
            end)
            local m = menuOf(fridge)
            local si = m and buttonIndex(m, tr("I_Store", "Store"), false)
            local idx
            if si then
                pcall(function()
                    m:Click(si)
                end)
                -- the food entries of the store menu: a food on the tray by its name, else any entry that is not
                -- Store All / More...
                local tw = os.clock()
                while active() and not idx and os.clock() - tw < 1.5 do
                    -- (only once the store menu is showing - it has Store All: seen live, picking from the fridge's main
                    -- menu before it changed clicked "Take Ingredients" and opened the Cooking Ingredients window)
                    local other, inStore, food
                    for k, v in pairs(m.Buttons) do
                        local t = tostring(v.Text or ""):gsub("%[ICON:%d+%]", "")
                        if t == allText then
                            inStore = true
                        elseif names[t] then
                            food = food or k
                        elseif not other and t ~= "" and not t:find("Store", 1, true) and not t:find("More", 1, true) then
                            other = k
                        end
                    end
                    idx = inStore and (food or other) or nil
                    if not idx then
                        task.wait(0.03)
                    end
                end
            end
            if idx then
                pcall(function()
                    m:Click(idx)
                end)
                local tc = os.clock()
                while active() and holding() >= before and os.clock() - tc < 2 do
                    task.wait(0.03)
                end
            end
            closeMenu()
            if holding() >= before then
                -- not taken (menu not ready / turned down): a little slower, Store All after a few
                stalls += 1
                if stalls >= 4 then
                    return false
                end
                task.wait(0.3)
            else
                stalls = 0
            end
        end
        closeMenu()
        return holding() == 0
    end

    local function storeAll()
        local fridge = nearestFridge()
        if not fridge then
            status("No fridge found on the plot")
            task.wait(2)
            return false
        end
        status("Walking to the fridge")
        local ap = fridge:FindFirstChild("AttachPos")
        if not (ap and walkTo(ap.WorldPosition, 1.5)) then
            return false
        end
        if fastMode and storeEach(fridge) then
            return true
        end
        local m = menuOf(fridge)
        local idx = m and buttonIndex(m, tr("I_Store", "Store"), false)
        if not idx then
            closeMenu()
            task.wait(0.5)
            return false
        end
        status("Storing the food")
        pcall(function()
            m:Click(idx)
        end)
        local t0 = os.clock()
        while active() and os.clock() - t0 < 2.5 do
            local all = buttonIndex(m, tr("I_StoreAll", "Store All"), false)
            if all then
                pcall(function()
                    m:Click(all)
                end)
                break
            end
            if holding() == 0 then
                break
            end
            task.wait(0.1)
        end
        t0 = os.clock()
        while active() and os.clock() - t0 < 60 do
            local weld = JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
            if holding() == 0 and not weld then
                break
            end
            task.wait(0.2)
        end
        closeMenu()
        return holding() == 0
    end

    local function targets()
        local out = {}
        local now = os.clock()
        for _, p in ipairs(foods) do
            if selected[p] and p.Parent and not unreachable[p] and not (badUntil[p] and badUntil[p] > now) and p:GetAttribute("_updateModel") ~= -1 then
                table.insert(out, p)
            end
        end
        return out
    end

    -- on the plot = over its ground or near it
    local function plotGround()
        return groundPart()
    end

    local function atPlot()
        if not plot then
            return false
        end
        local _, _, root = getChar()
        local g = plotGround()
        if not (root and g) then
            return false
        end
        local rel = g.CFrame:PointToObjectSpace(root.Position)
        return math.abs(rel.X) < g.Size.X / 2 + 40 and math.abs(rel.Z) < g.Size.Z / 2 + 40
    end

    -- walking only, never a teleport: toward the plot along pathfinding waypoints
    local function goToPlot()
        if os.clock() - toPlotAt < 3 then
            return
        end
        toPlotAt = os.clock()
        local g = plotGround()
        local _, _, root = getChar()
        if not (g and root) then
            status("Walk to your plot")
            return
        end
        status("Walking to your plot")
        local c = g.Position
        local d = flat(root.Position) - flat(c)
        local edge = d.Magnitude > 1 and flat(c) + d.Unit * math.min(d.Magnitude, g.Size.X / 2 - 10) or flat(c)
        if not walkTo(Vector3.new(edge.X, g.Position.Y + 3, edge.Z), 4) and active() then
            status("Walk to your plot (no path from here)")
        end
    end

    local function loop()
        local full = false
        while active() do
            local _, hum, root = getChar()
            if not hum then
                status("Waiting for character")
                task.wait(1)
            elseif not atPlot() then
                if not plot then
                    watchPlot()
                end
                goToPlot()
                task.wait(0.5)
            else
                local list = targets()
                local held = holding()
                -- the tray holds 21: at 21 it goes to the fridge, it never tries to take a 22nd ("Your tray is full")
                if held >= TRAY_MAX then
                    full = true
                end
                -- food that is only skipped for a few seconds is still to be taken: the tray is not stored half full
                local waiting = false
                if #list == 0 and held > 0 and not full then
                    local now = os.clock()
                    for _, p in ipairs(foods) do
                        if selected[p] and p.Parent and not unreachable[p] and badUntil[p] and badUntil[p] > now then
                            waiting = true
                            break
                        end
                    end
                end
                if waiting then
                    status("Waiting to try the skipped food again (" .. held .. " on the tray)")
                    task.wait(0.5)
                elseif full or (#list == 0 and held > 0) then
                    if storeAll() then
                        full = false
                        trayMax = nil
                    else
                        task.wait(1)
                    end
                elseif #list > 0 then
                    local best, bd
                    for _, p in ipairs(list) do
                        local d = (p.Position - root.Position).Magnitude
                        if not bd or d < bd then
                            best, bd = p, d
                        end
                    end
                    status("Walking to the " .. best.Name)
                    local taken, why = false, "range"
                    local tries = 0
                    extraZone = (not inside(best.Position, 0)) and tableZone(best) or nil
                    local grabbed = taken or why ~= "range"
                    local spots = grabbed and {} or standPoints(best)
                    if #spots == 0 and not grabbed then
                        -- no walkable spot inside the fence
                        unreachable[best] = inside(best.Position, 0) and "blocked" or "outside"
                    end
                    for _, sp in ipairs(spots) do
                        if not active() or tries >= 4 then
                            break
                        end
                        if walkTo(sp[1], 1.2) then
                            tries += 1
                            taken, why = take(best)
                            if taken or why ~= "range" then
                                break
                            end
                        end
                    end
                    extraZone = nil
                    if not taken and active() and not unreachable[best] then
                        if why == "full" then
                            -- trayMax: { n = tray count, p = the food refused at it }; a second, different food refused
                            -- at the same count = the tray is full
                            local n = holding()
                            if type(trayMax) == "table" and trayMax.n == n and (trayMax.p ~= best or #list <= 1) then
                                full = true
                            else
                                trayMax = { n = n, p = best }
                                badUntil[best] = os.clock() + 5
                            end
                        else
                            -- every side was tried: after 3 rounds give up on it instead of looping
                            failCount[best] = (failCount[best] or 0) + 1
                            if failCount[best] >= 3 then
                                unreachable[best] = inside(best.Position, 0) and "blocked" or "outside"
                            else
                                badUntil[best] = os.clock() + 10
                            end
                        end
                    end
                else
                    local left, outsideN, blockedN = 0, 0, 0
                    for _, p in ipairs(foods) do
                        if selected[p] and p.Parent then
                            if unreachable[p] == "outside" then
                                outsideN += 1
                            elseif unreachable[p] then
                                blockedN += 1
                            else
                                left += 1
                            end
                        end
                    end
                    local skipText = (outsideN > 0 and (outsideN .. " skipped, outside the fence") or "")
                        .. (outsideN > 0 and blockedN > 0 and ", " or "")
                        .. (blockedN > 0 and (blockedN .. " skipped, no way to reach them") or "")
                    if left == 0 and outsideN + blockedN == 0 then
                        status("All selected food is stored")
                    elseif left == 0 then
                        status("Stored everything it can reach: " .. skipText)
                    else
                        status("Can't reach " .. left .. " selected food, trying again" .. (skipText ~= "" and (", " .. skipText) or ""))
                    end
                    task.wait(1)
                end
            end
            task.wait()
        end
    end

    function S.stop(reason)
        storing = false
        stopWalk()
        closeMenu()
        local ok, weld = pcall(function()
            return JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
        end)
        if ok and weld and weld.Part1 and plot and weld.Part1:IsDescendantOf(plot) then
            pcall(function()
                JobHandler.Modules.CharacterHandler:Detach()
            end)
        end
        status(reason or "Idle")
        -- food still on the tray when it is turned off goes into the fridge first
        if running and not finishing and holding() > 0 and plot and atPlot() then
            finishing = true
            task.spawn(function()
                finishThread = coroutine.running()
                pcall(storeAll)
                finishThread = nil
                finishing = false
                if not storing then
                    stopWalk()
                    status(reason or "Idle")
                    if uiDirty then
                        scheduleRefresh()
                    end
                end
            end)
        elseif uiDirty then
            scheduleRefresh()
        end
    end

    function S.setToggle(v)
        if toggleObj then
            withUiIdentity(function()
                toggleObj:Set(v)
            end)
        end
    end

    function S.shutdown()
        storing, finishing, espOn = false, false, false
        stopWalk()
        closeMenu()
        syncESP()
        for _, c in ipairs(plotConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(plotConns)
        for _, c in ipairs(inputConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(inputConns)
        if espFolder then
            espFolder:Destroy()
            espFolder = nil
        end
    end

    function S.buildUI()
        local MoodTab = Window:CreateTab("Mood Station", "smile")
        NC.mood.buildUI(MoodTab)

        local StoreTab = Window:CreateTab("Auto Store", "package")
        StoreTab:CreateSection("Auto Store food on your plot")
        StoreTab:CreateLabel("Works on your own plot: food on a table and a fridge. Select food, then turn Auto Store on.")
        dropdown = StoreTab:CreateDropdown({
            Name = "Food on your plot",
            Options = {},
            CurrentOption = {},
            MultipleOptions = true,
            Flag = "LFJ_StoreFood",
            Callback = function(option)
                if suppress then
                    return
                end
                local opts = type(option) == "table" and option or { option }
                local set, wantAll, wantNone = {}, false, false
                for _, label in ipairs(opts) do
                    if label == SELECT_ALL then
                        wantAll = true
                    elseif label == DESELECT_ALL then
                        wantNone = true
                    else
                        set[label] = true
                    end
                end
                if wantAll or wantNone then
                    selectAll(wantAll)
                    return
                end
                for _, p in ipairs(foods) do
                    local now = set[labelOf[p]] == true
                    if selected[p] and not now then
                        deselectedKinds[p.Name] = true
                    elseif now and not selected[p] then
                        deselectedKinds[p.Name] = nil
                    end
                    selected[p] = now or nil
                end
                syncESP()
            end,
        })
        StoreTab:CreateToggle({
            Name = "Food ESP",
            CurrentValue = false,
            Flag = "LFJ_StoreESP",
            Callback = function(value)
                espOn = value
                syncESP()
                updateHover()
            end,
        })
        toggleObj = StoreTab:CreateToggle({
            Name = "Auto Store",
            CurrentValue = false,
            Flag = "LFJ_StoreRun",
            Callback = function(value)
                if value then
                    if storing then
                        return
                    end
                    storing = true
                    task.spawn(function()
                        -- an error never turns it off: the loop starts again until the toggle is turned off
                        while storing and running do
                            local ok, err = pcall(loop)
                            if not ok then
                                warn("[Legit Farm Job] auto store: " .. tostring(err))
                                status("Error, retrying")
                                stopWalk()
                                closeMenu()
                                task.wait(1)
                            end
                        end
                    end)
                elseif storing then
                    S.stop()
                end
            end,
        })
        StoreTab:CreateToggle({
            Name = "Fast Store",
            CurrentValue = false,
            Flag = "LFJ_StoreFast",
            Callback = function(value)
                fastMode = value -- the tray stored one food at a time instead of Store All
            end,
        })
        statusLabel = StoreTab:CreateLabel("Status: Idle")

        StoreTab:CreateSection("Roommate permissions")
        StoreTab:CreateLabel("This area only works if you give me Roommate or any higher permissions.")
        NC.shared.buildUI(StoreTab)

        -- hover and Ctrl + click on a highlighted food
        local lastMove = 0
        table.insert(inputConns, UserInputService.InputChanged:Connect(function(input)
            if espOn and input.UserInputType == Enum.UserInputType.MouseMovement then
                local now = os.clock()
                if now - lastMove > 0.04 then
                    lastMove = now
                    updateHover()
                end
            end
        end))
        table.insert(inputConns, UserInputService.InputBegan:Connect(function(input)
            if espOn and hovered and input.UserInputType == Enum.UserInputType.MouseButton1
                and (UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)) then
                updateHover()
                if hovered then
                    deselect(hovered)
                end
            end
        end))
        watchPlot()
    end

    return S
end)()

-- Auto Store (roommate plots)
NC.shared = (function()
    local M = {}
    local CoreGui = game:GetService("CoreGui")
    local UserInputService = game:GetService("UserInputService")
    local PermissionService = require(ReplicatedStorage.Modules.PermissionService)
    local ESP_FILL, ESP_FILL_T = Color3.fromRGB(255, 120, 120), 0.55
    local HOVER_FILL, HOVER_FILL_T = Color3.fromRGB(255, 30, 30), 0.1
    local ROOMMATE, OWNER = 5, 7

    local access = {}
    local target, plot
    local playerByLabel = {}
    local foods, labelOf, partOf = {}, {}, {}
    local selected, highlights, badUntil = {}, {}, {}
    local unreachable = setmetatable({}, { __mode = "k" })
    local failCount = setmetatable({}, { __mode = "k" })
    local labelStore, labelSeq = setmetatable({}, { __mode = "k" }), {}
    local known = setmetatable({}, { __mode = "k" })
    -- food dropped from the list while selected (streamed out of this client / moved): selected again when it is back
    local streamedOut = setmetatable({}, { __mode = "k" })
    local deselectedKinds = {}
    local SELECT_ALL, DESELECT_ALL = "Select All", "Deselect All"
    local trayMax
    local TRAY_MAX = 21
    local playerDD, foodDD, espToggle, storeToggle, statusLabel, lastStatus
    local playerFrame, foodFrame, espFrame, storeFrame, statusFrame
    local suppress, espOn, storing, finishing, pending = false, false, false, false, false
    local plotConns, inputConns = {}, {}
    local espFolder, hovered
    local lastOptions = ""
    local uiDirty = false
    local generation = 0
    local toPlotAt = 0
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Include

    -- while it finishes (turned off with food on the tray) only the trip to the fridge counts as running: the grab loop
    -- and anything it is in the middle of stop at once (seen live: the grab loop went on during that trip, walked back
    -- to the food and turned the character around)
    local finishThread
    local function active()
        return running and (storing or (finishing and coroutine.running() == finishThread))
    end

    local function status(text)
        if statusLabel and text ~= lastStatus then
            lastStatus = text
            withUiIdentity(function()
                statusLabel:Set("Status: " .. text)
            end)
        end
    end

    local function tr(key, fallback)
        local ok, s = pcall(function()
            return JobHandler.Modules.TranslationHandler:Format(key)
        end)
        return ok and type(s) == "string" and s ~= "" and s or fallback
    end

    local function labelFor(plr)
        return plr.DisplayName .. " (@" .. plr.Name .. ")"
    end

    local function headshot(plr)
        return "rbxthumb://type=AvatarHeadShot&id=" .. plr.UserId .. "&w=150&h=150"
    end

    -- Permissions
    local function levelOf(plr)
        local ok, lvl = pcall(function()
            if PermissionService:IsLoaded(plr) then
                return PermissionService:GetPermission(LocalPlayer, plr)
            end
        end)
        return ok and type(lvl) == "number" and lvl or nil
    end

    local function levelName(lvl)
        local ok, names = pcall(function()
            return PermissionService:GetPermissionNames()
        end)
        return ok and type(names) == "table" and names[lvl] or tostring(lvl)
    end

    local function notify(plr, title, content)
        task.spawn(function()
            withUiIdentity(function()
                Rayfield:Notify({ Title = title, Content = content, Duration = 8 })
            end)
            task.wait(0.15)
            pcall(function()
                for _, root in ipairs({ gethui and gethui() or CoreGui, CoreGui }) do
                    local rf = root:FindFirstChild("Rayfield")
                    local box = rf and rf:FindFirstChild("Notifications")
                    local frame = box and box:FindFirstChild(title)
                    local icon = frame and frame:FindFirstChild("Icon")
                    if icon then
                        icon.Image = headshot(plr)
                        icon.ImageColor3 = Color3.new(1, 1, 1)
                        icon.Visible = true
                        return
                    end
                end
            end)
        end)
    end

    -- Food on the selected player's plot
    -- food put down on the floor is a part straight in a House group (House.Objects), not in an ItemHolder
    local function onFloor(part)
        local g = part.Parent
        return g ~= nil and g.Parent ~= nil and g.Parent.Name == "House" and g.Parent.Parent == plot
    end

    local function foodData(part)
        if part:IsA("BasePart") and part.Parent and (part.Parent.Name == "ItemHolder" or onFloor(part)) then
            local ok, it = pcall(function()
                return JobHandler.Items:GetItem(part.Name)
            end)
            if ok and it and it.Type == "Food" then
                return it
            end
        end
    end

    local function collect()
        local out = {}
        local house = plot and plot:FindFirstChild("House")
        if not house then
            return out
        end
        local function scan(holder)
            for _, f in ipairs(holder:GetChildren()) do
                if foodData(f) then
                    table.insert(out, f)
                end
            end
        end
        for _, group in ipairs(house:GetChildren()) do
            local h = group:FindFirstChild("ItemHolder")
            if h then
                scan(h)
            end
            for _, obj in ipairs(group:GetChildren()) do
                local ih = obj:FindFirstChild("ItemHolder")
                if ih then
                    scan(ih)
                elseif foodData(obj) then
                    table.insert(out, obj)
                end
            end
        end
        return out
    end

    local function relabel(list)
        -- sort keys read once per part (seen live: reading Name / Position inside the sort for 6160 foods took 348 ms,
        -- a freeze on every grab)
        local key = {}
        for _, p in ipairs(list) do
            local pos = p.Position
            key[p] = { p.Name, pos.X, pos.Z }
        end
        table.sort(list, function(a, b)
            local ka, kb = key[a], key[b]
            if ka[1] ~= kb[1] then
                return ka[1] < kb[1]
            end
            if math.abs(ka[2] - kb[2]) > 0.01 then
                return ka[2] < kb[2]
            end
            return ka[3] < kb[3]
        end)
        local newCount = {}
        for _, p in ipairs(list) do
            if not labelStore[p] then
                newCount[key[p][1]] = (newCount[key[p][1]] or 0) + 1
            end
        end
        for _, p in ipairs(list) do
            if not labelStore[p] then
                local name = key[p][1]
                local seq = (labelSeq[name] or 0) + 1
                labelSeq[name] = seq
                labelStore[p] = (seq == 1 and newCount[name] == 1) and name or (name .. " #" .. seq)
            end
        end
        labelOf, partOf = {}, {}
        for _, p in ipairs(list) do
            labelOf[p] = labelStore[p]
            partOf[labelStore[p]] = p
        end
        foods = list
    end

    local function decorateRows(frame, iconOf)
        local list = frame and frame:FindFirstChild("List")
        if not list then
            return
        end
        for _, row in ipairs(list:GetChildren()) do
            local image = row:IsA("Frame") and not row:FindFirstChild("RowIcon") and iconOf(row.Name)
            local title = row:FindFirstChild("Title")
            if image and title then
                local img = Instance.new("ImageLabel")
                img.Name = "RowIcon"
                img.BackgroundTransparency = 1
                img.Image = image
                img.Size = UDim2.fromOffset(26, 26)
                img.AnchorPoint = Vector2.new(0, 0.5)
                img.Position = UDim2.new(0, 10, 0.5, 0)
                img.Parent = row
                title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 34, title.Position.Y.Scale, title.Position.Y.Offset)
                title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 34, title.Size.Y.Scale, title.Size.Y.Offset)
            end
        end
    end

    local function decorateFood()
        decorateRows(foodFrame, function(label)
            local part = partOf[label]
            local ok, it = pcall(function()
                return part and JobHandler.Items:GetItem(part.Name)
            end)
            return ok and it and it.Icon and ("rbxassetid://" .. tostring(it.Icon)) or nil
        end)
    end

    local function decoratePlayers()
        decorateRows(playerFrame, function(label)
            local plr = playerByLabel[label]
            return plr and headshot(plr) or nil
        end)
    end

    -- box adornments: Highlight is capped at 31 and SelectionBox lags with thousands
    local function styleNormal(h)
        h.Color3, h.Transparency = ESP_FILL, ESP_FILL_T
    end

    local function styleHover(h)
        h.Color3, h.Transparency = HOVER_FILL, HOVER_FILL_T
    end

    local function setHover(p)
        if hovered == p then
            return
        end
        local old = hovered
        hovered = p
        local o = old and highlights[old]
        if o then
            styleNormal(o)
        end
        local n = p and highlights[p]
        if n then
            styleHover(n)
        end
    end

    local function rebuildRay()
        local list = {}
        for p in pairs(highlights) do
            table.insert(list, p)
        end
        rayParams.FilterDescendantsInstances = list
        if hovered and not highlights[hovered] then
            hovered = nil
        end
    end

    local function syncESP()
        for p, h in pairs(highlights) do
            if not (espOn and selected[p] and p.Parent) then
                h:Destroy()
                highlights[p] = nil
            end
        end
        if espOn then
            if not (espFolder and espFolder.Parent) then
                espFolder = Instance.new("Folder")
                espFolder.Name = "LFJ_SharedFoodESP"
                espFolder.Parent = gethui and gethui() or CoreGui
            end
            for p in pairs(selected) do
                if p.Parent and not highlights[p] then
                    local h = Instance.new("BoxHandleAdornment")
                    h.Adornee = p
                    h.AlwaysOnTop = true
                    h.ZIndex = 1
                    local model = p:FindFirstChild("ObjectModel")
                    local okBox, cf, size = pcall(function()
                        if model and model:IsA("Model") then
                            return model:GetBoundingBox()
                        end
                    end)
                    if okBox and cf and size then
                        h.CFrame = p.CFrame:ToObjectSpace(cf)
                        h.Size = size
                    else
                        h.Size = Vector3.new(1.2, 1.2, 1.2)
                    end
                    styleNormal(h)
                    h.Parent = espFolder
                    highlights[p] = h
                end
            end
        end
        rebuildRay()
        if not espOn then
            hovered = nil
        end
    end

    local function updateHover()
        if not espOn or next(highlights) == nil then
            setHover(nil)
            return
        end
        local cam = workspace.CurrentCamera
        if not cam then
            return
        end
        local loc = UserInputService:GetMouseLocation()
        local ray = cam:ViewportPointToRay(loc.X, loc.Y)
        local res = workspace:Raycast(ray.Origin, ray.Direction * 300, rayParams)
        local found
        local inst = res and res.Instance
        for _ = 1, 8 do
            if not inst then
                break
            end
            if highlights[inst] then
                found = inst
                break
            end
            inst = inst.Parent
        end
        setHover(found)
    end

    local function setFoodSelection()
        if not foodDD then
            return
        end
        local current = {}
        for _, p in ipairs(foods) do
            if selected[p] then
                table.insert(current, labelOf[p])
            end
        end
        suppress = true
        withUiIdentity(function()
            foodDD:Set(current)
        end)
        suppress = false
    end

    local function deselect(p)
        if selected[p] then
            selected[p] = nil
            deselectedKinds[p.Name] = true
            setFoodSelection()
            syncESP()
        end
    end

    local function selectAll(on)
        for _, p in ipairs(foods) do
            selected[p] = on or nil
            deselectedKinds[p.Name] = (not on) or nil
        end
        setFoodSelection()
        syncESP()
    end

    local function refreshFood()
        pending = false
        local list = collect()
        relabel(list)
        for _, p in ipairs(list) do
            if not known[p] then
                known[p] = true
                if not deselectedKinds[p.Name] then
                    selected[p] = true
                end
            elseif streamedOut[p] or (not selected[p] and not deselectedKinds[p.Name]) then
                -- (also any food on the plot whose kind was never deselected: it is always selected, however it lost it)
                -- the same food back after the game streamed it out of this client (StreamingEnabled) / it was moved:
                -- selected again (it was dropped from the list when it left, and a food seen before was never selected
                -- again: no ESP, never stored)
                streamedOut[p] = nil
                selected[p] = true
            end
        end
        for p in pairs(selected) do
            if not (p.Parent and labelOf[p]) then
                -- gone from the plot for now (streamed out / moved): selected again when it is back. Seen live after a
                -- long run: a full refresh dropped foods here without this mark (the quick removal that sets it was
                -- skipped in favour of the full refresh), so all 66 foods left on the plot were known but none selected:
                -- no ESP, never stored, and "All selected food is stored"
                streamedOut[p] = true
                selected[p] = nil
            end
        end
        if foodDD then
            if running and (storing or finishing) then
                -- rebuilding thousands of dropdown rows freezes the game for seconds; do it once storing ends
                uiDirty = true
            else
                uiDirty = false
                local options = { SELECT_ALL, DESELECT_ALL }
                for _, p in ipairs(foods) do
                    table.insert(options, labelOf[p])
                end
                suppress = true
                withUiIdentity(function()
                    foodDD:Refresh(options)
                end)
                suppress = false
                decorateFood()
                setFoodSelection()
            end
        end
        syncESP()
    end

    -- food that was only taken away (a grab) is dropped from the lists without scanning / sorting the whole plot again
    -- (seen live: that full refresh was a ~400 ms freeze after every grab with 6160 foods on the plot)
    local removedPending, fullPending = {}, false
    local function quickRemove()
        pending = false
        local gone = removedPending
        removedPending = {}
        if next(gone) == nil then
            return
        end
        local keep = {}
        local list = foodFrame and foodFrame:FindFirstChild("List")
        for _, p in ipairs(foods) do
            if gone[p] then
                local l = labelOf[p]
                labelOf[p] = nil
                if selected[p] then
                    streamedOut[p] = true
                end
                selected[p] = nil
                if l then
                    partOf[l] = nil
                    local row = list and list:FindFirstChild(l)
                    if row then
                        row.Visible = false -- the dropdown row of a taken food (the next full refresh rebuilds the list)
                    end
                end
            else
                keep[#keep + 1] = p
            end
        end
        foods = keep
        syncESP()
    end

    local function scheduleRefresh(removed)
        if removed then
            removedPending[removed] = true
        else
            fullPending = true
        end
        if pending or not running then
            return
        end
        pending = true
        task.delay(0.4, function()
            if running then
                if fullPending then
                    fullPending = false
                    table.clear(removedPending)
                    refreshFood()
                else
                    quickRemove()
                end
            else
                pending = false
            end
        end)
    end

    local function watchPlot()
        for _, c in ipairs(plotConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(plotConns)
        plot = nil
        if not target then
            return
        end
        local who = target
        local plots = workspace:FindFirstChild("Plots")
        plot = plots and plots:FindFirstChild("Plot_" .. who.Name)
        if plot then
            table.insert(plotConns, plot.DescendantAdded:Connect(function(d)
                if d.Parent and (d.Parent.Name == "ItemHolder" or (d:IsA("BasePart") and onFloor(d))) then
                    scheduleRefresh()
                end
            end))
            table.insert(plotConns, plot.DescendantRemoving:Connect(function(d)
                if d.Parent and (d.Parent.Name == "ItemHolder" or (d:IsA("BasePart") and onFloor(d))) then
                    scheduleRefresh(d)
                end
            end))
        end
        if plots then
            table.insert(plotConns, plots.ChildAdded:Connect(function(c)
                if target == who and c.Name == "Plot_" .. who.Name then
                    watchPlot()
                end
            end))
        end
        scheduleRefresh()
    end

    -- Walking and the game's own menus (same as section #1)
    local function flat(v)
        return Vector3.new(v.X, 0, v.Z)
    end

    -- the plot's ground (NC.plotGroundPart)
    local function groundPart()
        return NC.plotGroundPart(plot)
    end

    -- the fenced yard of the plot: walking never goes outside it
    local bounds
    local function plotBounds()
        if bounds and bounds.plot == plot then
            return bounds.box
        end
        local house = plot and plot:FindFirstChild("House")
        local fences = house and house:FindFirstChild("Fences")
        local x0, x1, z0, z1
        for _, d in ipairs(fences and fences:GetDescendants() or {}) do
            if d:IsA("BasePart") then
                local p, s = d.Position, d.Size
                local ex = (math.abs(d.CFrame.RightVector.X) * s.X + math.abs(d.CFrame.UpVector.X) * s.Y + math.abs(d.CFrame.LookVector.X) * s.Z) / 2
                local ez = (math.abs(d.CFrame.RightVector.Z) * s.X + math.abs(d.CFrame.UpVector.Z) * s.Y + math.abs(d.CFrame.LookVector.Z) * s.Z) / 2
                x0 = math.min(x0 or p.X - ex, p.X - ex)
                x1 = math.max(x1 or p.X + ex, p.X + ex)
                z0 = math.min(z0 or p.Z - ez, p.Z - ez)
                z1 = math.max(z1 or p.Z + ez, p.Z + ez)
            end
        end
        local box = x0 and { x0 = x0, x1 = x1, z0 = z0, z1 = z1 } or nil
        -- a few loose fence pieces are not a fenced yard: then the plot's ground is the limit
        if not box or box.x1 - box.x0 < 20 or box.z1 - box.z0 < 20 then
            local g = groundPart()
            if g and g:IsA("BasePart") then
                box = { x0 = g.Position.X - g.Size.X / 2, x1 = g.Position.X + g.Size.X / 2, z0 = g.Position.Z - g.Size.Z / 2, z1 = g.Position.Z + g.Size.Z / 2 }
            end
        end
        if box then
            bounds = { plot = plot, box = box }
        end
        return box
    end

    -- a table that sits in an opening of the fence is part of the food area: while a food
    -- on it is the target, that table's footprint counts as inside
    local extraZone
    local function inside(v, pad, mainOnly)
        local b = plotBounds()
        if not b or (v.X > b.x0 + pad and v.X < b.x1 - pad and v.Z > b.z0 + pad and v.Z < b.z1 - pad) then
            return true
        end
        local z = not mainOnly and extraZone or nil
        return z ~= nil and v.X > z.x0 + pad and v.X < z.x1 - pad and v.Z > z.z0 + pad and v.Z < z.z1 - pad
    end

    local function tableZone(food)
        local obj = food.Parent and food.Parent.Name == "ItemHolder" and food.Parent.Parent
        local x0, x1, z0, z1
        for _, d in ipairs(obj and obj:GetDescendants() or {}) do
            if d.Name == "PlaceAll" and d:IsA("BasePart") then
                local cf, s = d.CFrame, d.Size
                local ex = (math.abs(cf.RightVector.X) * s.X + math.abs(cf.UpVector.X) * s.Y + math.abs(cf.LookVector.X) * s.Z) / 2
                local ez = (math.abs(cf.RightVector.Z) * s.X + math.abs(cf.UpVector.Z) * s.Y + math.abs(cf.LookVector.Z) * s.Z) / 2
                x0 = math.min(x0 or cf.X - ex, cf.X - ex)
                x1 = math.max(x1 or cf.X + ex, cf.X + ex)
                z0 = math.min(z0 or cf.Z - ez, cf.Z - ez)
                z1 = math.max(z1 or cf.Z + ez, cf.Z + ez)
            end
        end
        return x0 and { x0 = x0 - 1.5, x1 = x1 + 1.5, z0 = z0 - 1.5, z1 = z1 + 1.5 } or nil
    end

    local function pathInside(p)
        for i, wp in ipairs(p:GetWaypoints()) do
            if i > 1 and not inside(wp.Position, 0.8) then
                return false
            end
        end
        return true
    end

    -- the player's control script resets Humanoid.Jump every frame (seen live: Jump = true did nothing),
    -- so the jump state is set directly
    local function hop(hum)
        hum.Jump = true
        if hum.FloorMaterial ~= Enum.Material.Air then
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end

    -- the path to walk: the first agent whose path is not a long way round, else the shortest one found. Seen live: the
    -- wide agent's path from the food 21 studs from the fridge went round the whole house (442 studs, a 77 s trip) while
    -- the smaller agents' paths were 59 / 35 studs; the walk used to take the first path found. Second value: its length
    local function planShortest(from, goal, startIn)
        local best, bestLen
        local direct = (goal - from).Magnitude
        for _, cfg in ipairs(AGENT_TRIES) do
            local p = PathfindingService:CreatePath(cfg)
            -- a path request can hang forever (seen live): give it 4 s, then count it as no path
            local done, ok = false, false
            task.spawn(function()
                ok = pcall(function()
                    p:ComputeAsync(from, goal)
                end)
                done = true
            end)
            local tc = os.clock()
            while not done and active() and os.clock() - tc < 4 do
                task.wait(0.05)
            end
            ok = done and ok
            if ok and p.Status == Enum.PathStatus.Success and (not startIn or pathInside(p)) then
                local wps, len = p:GetWaypoints(), 0
                for i = 2, #wps do
                    len += (wps[i].Position - wps[i - 1].Position).Magnitude
                end
                if not bestLen or len < bestLen then
                    best, bestLen = p, len
                end
                if len <= direct * 1.6 + 20 then
                    break
                end
            end
            if not active() then
                break
            end
            task.wait(0.1)
        end
        return best, bestLen
    end

    -- abort (optional): the walk stops as soon as it is true (the fridge it walks to was taken meanwhile)
    local function walkTo(goal, within, abort)
        within = within or 2.5
        local hopped = false
        for _ = 1, 3 do
            local _, hum, root = getChar()
            if not hum or (abort and abort()) then
                return false
            end
            if (flat(root.Position) - flat(goal)).Magnitude <= within then
                return true
            end
            local path = planShortest(root.Position, goal, inside(root.Position, 0))
            if not path then
                -- wedged between objects (no path from here): hop toward the goal once, over or onto
                -- what is in the way, then plan again from where it lands
                if hopped then
                    return false
                end
                hopped = true
                local dir = flat(goal) - flat(root.Position)
                dir = dir.Magnitude > 0.1 and dir.Unit or root.CFrame.LookVector
                hum:MoveTo(root.Position + dir * 4)
                hop(hum)
                local th = os.clock()
                while active() and os.clock() - th < 0.9 do
                    RunService.Heartbeat:Wait()
                end
                if not active() then
                    return false
                end
                continue
            end
            local wps = path:GetWaypoints()
            for i, wp in ipairs(wps) do
                if not active() or (abort and abort()) then
                    return false
                end
                if i > 1 then
                    if wp.Action == Enum.PathWaypointAction.Jump then
                        hum.Jump = true
                    end
                    local finished, reached = false, false
                    local conn = hum.MoveToFinished:Connect(function(ok)
                        finished, reached = true, ok
                    end)
                    hum:MoveTo(wp.Position)
                    local t0, refPos, refT = os.clock(), root.Position, os.clock()
                    local jumps = 0
                    while active() and not finished and os.clock() - t0 < 3 do
                        local rp = root.Position
                        if i < #wps and (flat(rp) - flat(wp.Position)).Magnitude <= 1.8 then
                            reached = true
                            break
                        end
                        if os.clock() - refT > 0.8 then
                            if (flat(rp) - flat(refPos)).Magnitude < 0.5 then
                                -- blocked by objects: jump over or onto them (twice at most), then re-plan
                                if jumps >= 2 then
                                    break
                                end
                                jumps += 1
                                hum:MoveTo(wp.Position)
                                hop(hum)
                                t0 += 0.8
                            end
                            refPos, refT = rp, os.clock()
                        end
                        RunService.Heartbeat:Wait()
                    end
                    conn:Disconnect()
                    if not reached then
                        break
                    end
                end
            end
            local _, _, r2 = getChar()
            if r2 and (flat(r2.Position) - flat(goal)).Magnitude <= within + 0.5 then
                return true
            end
            task.wait(0.1)
        end
        return false
    end

    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    local function holding()
        local ok, n, isTray = pcall(function()
            local ES = JobHandler.Shared.EquipmentService
            local tray = ES:HasTray(LocalPlayer)
            if tray then
                local content = tray:FindFirstChild("_trayContent")
                return content and #content:GetChildren() or 0, true
            end
            local eq = ES:GetEquipped(LocalPlayer)
            if eq then
                local it = JobHandler.Items:GetItem(tostring(eq))
                if it and it.Type == "Food" then
                    return 1, false
                end
            end
            return 0, false
        end)
        if ok then
            return n, isTray
        end
        return 0, false
    end

    local function menuOf(obj)
        pcall(function()
            InteractionHandler:CloseMenu()
        end)
        local ok, m = pcall(function()
            return InteractionHandler:ShowMenu(obj)
        end)
        return ok and type(m) == "table" and m or nil
    end

    local function buttonIndex(menu, text, exact)
        for k, v in pairs(menu.Buttons) do
            local t = tostring(v.Text or ""):gsub("%[ICON:%d+%]", "")
            if exact and t == text or (not exact and t:find(text, 1, true)) then
                return k
            end
        end
    end

    local function closeMenu()
        pcall(function()
            InteractionHandler:CloseMenu()
        end)
    end

    local function standPoints(part)
        local char, _, root = getChar()
        local out = {}
        if not root then
            return out
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { char }
        local pos = part.Position
        local skip = { char }
        -- food lying on the floor sits at ground height: ground just has to be below its top
        local groundBelow = onFloor(part) and pos.Y + 0.5 or pos.Y - 0.5
        local function floorFood(inst)
            local a = inst
            while a and a ~= plot do
                if a:IsA("BasePart") and onFloor(a) and foodData(a) then
                    return a
                end
                a = a.Parent
            end
        end
        -- the game lets you take food from about 10 studs, and tables are 15 wide: the
        -- middle of a table is only reachable from the aisle 8-9 studs away.
        -- One spot per side (the closest one), so a blocked side falls back to another.
        for a = 0, 315, 45 do
            local found, top, topR = false, nil, nil
            for _, r in ipairs({ 2.2, 3, 4, 5, 6, 7, 8, 8.75 }) do
                local x = pos.X + math.cos(math.rad(a)) * r
                local z = pos.Z + math.sin(math.rad(a)) * r
                -- other food on the floor is not ground: look through it
                local hit, ff
                for _ = 1, 6 do
                    hit = workspace:Raycast(Vector3.new(x, pos.Y + 1, z), Vector3.new(0, -16, 0), params)
                    ff = hit and floorFood(hit.Instance)
                    if hit and (hit.Instance:FindFirstAncestor("ItemHolder") or ff) then
                        table.insert(skip, ff or hit.Instance)
                        params.FilterDescendantsInstances = skip
                    else
                        break
                    end
                end
                if hit and hit.Position.Y < groundBelow and hit.Instance.CanCollide and not hit.Instance:FindFirstAncestor("ItemHolder") and not ff
                    and inside(hit.Position, 1, true) then
                    table.insert(out, { hit.Position, r * 100 + (hit.Position - root.Position).Magnitude })
                    found = true
                    break
                elseif not top and extraZone and hit and hit.Instance.Name == "PlaceAll" and math.abs(hit.Position.Y - pos.Y) < 0.6
                    and inside(hit.Position, 1) then
                    top = hit.Position
                    topR = r
                end
            end
            if not found and top then
                -- food on a table that fills a fence opening: stand on that table
                table.insert(out, { top, 1000 + topR * 100 + (top - root.Position).Magnitude })
            end
        end
        table.sort(out, function(p, q)
            return p[2] < q[2]
        end)
        return out
    end

    local function take(part)
        local before = holding()
        if before >= TRAY_MAX then
            return false, "full"
        end
        local sawTake = false
        for _ = 1, 3 do
            if not active() then
                return false, "stopped"
            end
            if not part.Parent then
                return true
            end
            local m = menuOf(part)
            local idx = m and buttonIndex(m, tr("I_Take", "Take"), true)
            if idx then
                sawTake = true
                status("Taking " .. part.Name)
                pcall(function()
                    m:Click(idx)
                end)
                local t0 = os.clock()
                while active() and os.clock() - t0 < (before > 0 and 2 or 3) do
                    if not part.Parent or holding() > before then
                        closeMenu()
                        task.wait(0.4 + math.random() * 0.3)
                        return true
                    end
                    task.wait(0.1)
                end
                if before > 0 and active() then
                    -- one take with no answer is not a full tray (a slow answer / food someone else took): the loop only
                    -- calls the tray full when two different foods are refused at the same count
                    closeMenu()
                    return false, "full"
                end
            else
                task.wait(0.3)
            end
            closeMenu()
        end
        return false, sawTake and "failed" or "range"
    end

    -- Ultra Grab. Measured live: Takes sent back to back with no wait were all taken (10 in 0.61 s, then 11 more up to
    -- exactly 21 in 0.74 s, no tray full), where Fast Grab waits for each one to land (~0.15-0.2 s each)
    local ultraGrab = false
    -- the last batch: Takes sent that may still land (seen live: a batch's late ones landed after the wait gave up, the next
    -- batch counted the tray without them and went past 21 - "too much food on your tray")
    local grabSent = { n = 0, base = 0, t = 0 }
    -- every selected food in reach from here (8 studs, taken live from 9) taken in one go, never more than the tray
    -- still holds; returns how many landed and how many were sent (the ones that did not land are simply tried again)
    local function grabAll(list, root)
        local expect = holding()
        if os.clock() - grabSent.t < 3 then
            expect = math.max(expect, grabSent.base + grabSent.n)
        end
        local room = TRAY_MAX - expect
        local near = {}
        for _, p in ipairs(list) do
            if p.Parent then
                local d = (p.Position - root.Position).Magnitude
                if d <= 8 then
                    table.insert(near, { p = p, d = d })
                end
            end
        end
        table.sort(near, function(a, b)
            return a.d < b.d
        end)
        local before = holding()
        local sent = 0
        for _, e in ipairs(near) do
            if sent >= room or not active() then
                break
            end
            local m = menuOf(e.p)
            local idx = m and buttonIndex(m, tr("I_Take", "Take"), true)
            if idx then
                pcall(function()
                    m:Click(idx)
                end)
                sent += 1
            end
        end
        closeMenu()
        if sent == 0 then
            return 0, 0
        end
        grabSent.n, grabSent.base, grabSent.t = sent, before, os.clock()
        status("Taking " .. sent .. " food at once")
        -- until all have landed, or the tray count has not moved for 0.8 s
        local t0, last, lastT = os.clock(), holding(), os.clock()
        while active() and holding() - before < sent and os.clock() - t0 < 3 do
            local n = holding()
            if n ~= last then
                last, lastT = n, os.clock()
            elseif os.clock() - lastT > 0.8 then
                break
            end
            task.wait()
        end
        if holding() - before >= sent then
            grabSent.t = 0 -- (all landed: nothing still on its way)
        end
        return holding() - before, sent
    end

    -- every fridge on the plot. Found live: a player viewing a fridge's storage is attached to it - its
    -- AttachPos._attachOccupied (ObjectValue) holds that player - and the fridge then offers nothing (no Store); such a
    -- fridge is busy
    local function fridges()
        local house = plot and plot:FindFirstChild("House")
        local out = {}
        for _, group in ipairs(house and house:GetChildren() or {}) do
            for _, obj in ipairs(group:GetChildren()) do
                if obj:FindFirstChild("AttachPos") then
                    local ok, isFridge = pcall(function()
                        local it = JobHandler.Items:GetItem(obj.Name)
                        return it and it:IsType("Fridge")
                    end)
                    if ok and isFridge then
                        table.insert(out, obj)
                    end
                end
            end
        end
        return out
    end

    local function fridgeBusy(f)
        local occ = f.Parent and f.AttachPos:FindFirstChild("_attachOccupied")
        local v = occ and occ.Value
        return not f.Parent or (v ~= nil and v ~= LocalPlayer)
    end

    -- Fridge ESP: a box on every fridge of the plot like Food ESP's (blue = free, orange = busy), kept up to date
    local fridgeEsp, fridgeBoxes, fridgeFolder = false, {}, nil
    local FRIDGE_FREE, FRIDGE_BUSY = Color3.fromRGB(110, 190, 255), Color3.fromRGB(255, 160, 50)
    local function syncFridgeESP()
        local want = {}
        if fridgeEsp then
            for _, f in ipairs(fridges()) do
                want[f] = true
            end
        end
        for f, h in pairs(fridgeBoxes) do
            if not (want[f] and f.Parent) then
                h:Destroy()
                fridgeBoxes[f] = nil
            end
        end
        if next(want) and not (fridgeFolder and fridgeFolder.Parent) then
            fridgeFolder = Instance.new("Folder")
            fridgeFolder.Name = "LFJ_SharedFridgeESP"
            fridgeFolder.Parent = gethui and gethui() or CoreGui
        end
        for f in pairs(want) do
            local h = fridgeBoxes[f]
            if not h then
                h = Instance.new("BoxHandleAdornment")
                h.Adornee = f
                h.AlwaysOnTop = true
                h.ZIndex = 1
                local model = f:FindFirstChild("ObjectModel")
                local okBox, cf, size = pcall(function()
                    if model and model:IsA("Model") then
                        return model:GetBoundingBox()
                    end
                end)
                if okBox and cf and size then
                    h.CFrame = f.CFrame:ToObjectSpace(cf)
                    h.Size = size
                else
                    h.Size = f.Size
                end
                h.Transparency = ESP_FILL_T
                h.Parent = fridgeFolder
                fridgeBoxes[f] = h
            end
            h.Color3 = fridgeBusy(f) and FRIDGE_BUSY or FRIDGE_FREE
        end
    end

    -- the free fridge with the shortest walk (the path's own length; seen live: the nearest fridge was picked by the
    -- straight line with no busy check, so with munchlaxlv100 at that fridge it walked there, got no Store, and tried the
    -- same fridge again). Second value: a fridge is there but every one is busy
    local function nearestFridge()
        local _, _, root = getChar()
        if not root then
            return nil
        end
        local best, bd, anyBusy
        local free = {}
        for _, f in ipairs(fridges()) do
            if fridgeBusy(f) then
                anyBusy = true
            else
                table.insert(free, f)
            end
        end
        if #free == 1 then
            return free[1], anyBusy -- (one free fridge: no need to measure the walk)
        end
        for _, f in ipairs(free) do
            do
                local goal = f.AttachPos.WorldPosition
                local _, len = planShortest(root.Position, goal, inside(root.Position, 0))
                local d = len or (goal - root.Position).Magnitude + 1000 -- (no path found: last)
                if not bd or d < bd then
                    best, bd = f, d
                end
            end
        end
        return best, anyBusy
    end

    -- Fast Store: the tray stored one food at a time with the fridge's own "Store..." menu (one entry per food on the
    -- tray) instead of its "Store All" (measured live: Store All waits 0.7-1.2 s per food on the server, 10 foods 9.6 s;
    -- one at a time 18 foods in 1.9 s, every one stored). The next food is only stored once the one before has left the
    -- tray, so it never goes faster than the game takes them; false when it stalls (Store All then does the rest)
    local fastMode = false
    local function storeEach(fridge)
        status("Storing the food one by one")
        local allText = tr("I_StoreAll", "Store All")
        local stalls = 0
        local t0 = os.clock()
        while active() and holding() > 0 and os.clock() - t0 < 60 do
            local before = holding()
            local names = {}
            pcall(function()
                local trayObj = JobHandler.Shared.EquipmentService:HasTray(LocalPlayer)
                local content = trayObj and trayObj:FindFirstChild("_trayContent")
                for _, f in ipairs(content and content:GetChildren() or {}) do
                    names[f.Name] = true
                end
            end)
            local m = menuOf(fridge)
            local si = m and buttonIndex(m, tr("I_Store", "Store"), false)
            local idx
            if si then
                pcall(function()
                    m:Click(si)
                end)
                -- the food entries of the store menu: a food on the tray by its name, else any entry that is not
                -- Store All / More...
                local tw = os.clock()
                while active() and not idx and os.clock() - tw < 1.5 do
                    -- (only once the store menu is showing - it has Store All: seen live, picking from the fridge's main
                    -- menu before it changed clicked "Take Ingredients" and opened the Cooking Ingredients window)
                    local other, inStore, food
                    for k, v in pairs(m.Buttons) do
                        local t = tostring(v.Text or ""):gsub("%[ICON:%d+%]", "")
                        if t == allText then
                            inStore = true
                        elseif names[t] then
                            food = food or k
                        elseif not other and t ~= "" and not t:find("Store", 1, true) and not t:find("More", 1, true) then
                            other = k
                        end
                    end
                    idx = inStore and (food or other) or nil
                    if not idx then
                        task.wait(0.03)
                    end
                end
            end
            if idx then
                pcall(function()
                    m:Click(idx)
                end)
                local tc = os.clock()
                while active() and holding() >= before and os.clock() - tc < 2 do
                    task.wait(0.03)
                end
            end
            closeMenu()
            if holding() >= before then
                -- not taken (menu not ready / turned down): a little slower, Store All after a few
                stalls += 1
                if stalls >= 4 then
                    return false
                end
                task.wait(0.3)
            else
                stalls = 0
            end
        end
        closeMenu()
        return holding() == 0
    end

    -- Ultra Store: like Fast Store one food per menu entry, but the fridge's Store menu is opened once and every food entry
    -- of it is clicked one right after another, then the menu opened again for the rest (measured live: the menu's entries
    -- stay usable after a click; 21 stored in 1.47-1.63 s, Fast Store 1.85-2.37 s). Only entries whose text is a food on
    -- the tray are ever clicked, never anything else of the fridge's menu ("Take Ingredients" opens the Cooking
    -- Ingredients window); false when it stalls (Store All then does the rest)
    local ultraStore = false
    local function storeUltra(fridge)
        status("Storing the food (Ultra Store)")
        local allText = tr("I_StoreAll", "Store All")
        local stalls = 0
        local t0 = os.clock()
        while active() and holding() > 0 and os.clock() - t0 < 30 do
            local left = {} -- food name -> how many of it are on the tray
            pcall(function()
                local trayObj = JobHandler.Shared.EquipmentService:HasTray(LocalPlayer)
                local content = trayObj and trayObj:FindFirstChild("_trayContent")
                for _, f in ipairs(content and content:GetChildren() or {}) do
                    left[f.Name] = (left[f.Name] or 0) + 1
                end
            end)
            local start = holding()
            local m = menuOf(fridge)
            local si = m and buttonIndex(m, tr("I_Store", "Store"), false)
            local ready = false
            if si then
                pcall(function()
                    m:Click(si)
                end)
                local tw = os.clock()
                while active() and os.clock() - tw < 1.5 do
                    for _, v in pairs(m.Buttons) do
                        if tostring(v.Text or ""):gsub("%[ICON:%d+%]", "") == allText then
                            ready = true
                        end
                    end
                    if ready then
                        break
                    end
                    task.wait(0.03)
                end
            end
            -- every entry of this menu that is a food on the tray (never more of a food than the tray holds) clicked one
            -- right after another, then a wait until they have left the tray (measured live: one at a time, waiting for each,
            -- was no faster than Fast Store - 2.4-3.8 s a tray against 1.9-2.4 s)
            local sent = 0
            if ready then
                for k, v in pairs(m.Buttons) do
                    local t = tostring(v.Text or ""):gsub("%[ICON:%d+%]", "")
                    if (left[t] or 0) > 0 and active() then
                        left[t] -= 1
                        sent += 1
                        pcall(function()
                            m:Click(k)
                        end)
                    end
                end
            end
            -- until they have all left the tray, or the count has not moved for 0.12 s (a store lands in ~0.1 s)
            local tc, last, lastT = os.clock(), holding(), os.clock()
            while active() and sent > 0 and start - holding() < sent and os.clock() - tc < 2 do
                local n = holding()
                if n ~= last then
                    last, lastT = n, os.clock()
                elseif os.clock() - lastT > 0.12 then
                    break
                end
                task.wait()
            end
            closeMenu()
            -- some of that menu's clicks were not stored (seen live with the last few foods: 4 clicked, 2 stored, then 2 -> 1,
            -- each round ~0.4 s): the rest goes one food per menu like Fast Store (~0.1 s each, measured live)
            if sent > 0 and holding() > 0 and start - holding() < sent and start - holding() > 0 then
                return storeEach(fridge)
            end
            if holding() >= start then
                stalls += 1
                if stalls >= 3 then
                    return false
                end
                task.wait(0.2)
            else
                stalls = 0
            end
        end
        closeMenu()
        return holding() == 0
    end

    local function storeAll()
        -- a fridge taken while walking to it: the walk stops there and goes to the next free one
        local fridge, ap
        for _ = 1, 4 do
            local anyBusy
            fridge, anyBusy = nearestFridge()
            if not fridge then
                status(anyBusy and "Every fridge is in use, waiting" or "No fridge found on that plot")
                task.wait(anyBusy and 0.5 or 2)
                return false
            end
            status("Walking to the fridge")
            ap = fridge:FindFirstChild("AttachPos")
            local f = fridge
            if ap and walkTo(ap.WorldPosition, 1.5, function()
                return fridgeBusy(f)
            end) and not fridgeBusy(f) then
                break
            end
            if not (active() and fridgeBusy(f)) then
                return false
            end
            fridge = nil
        end
        if not fridge then
            return false
        end
        if ultraStore and storeUltra(fridge) then
            return true
        end
        if fastMode and storeEach(fridge) then
            return true
        end
        local m = menuOf(fridge)
        local idx = m and buttonIndex(m, tr("I_Store", "Store"), false)
        if not idx then
            closeMenu()
            task.wait(0.5)
            return false
        end
        status("Storing the food")
        pcall(function()
            m:Click(idx)
        end)
        local t0 = os.clock()
        while active() and os.clock() - t0 < 2.5 do
            local all = buttonIndex(m, tr("I_StoreAll", "Store All"), false)
            if all then
                pcall(function()
                    m:Click(all)
                end)
                break
            end
            if holding() == 0 then
                break
            end
            task.wait(0.1)
        end
        t0 = os.clock()
        while active() and os.clock() - t0 < 60 do
            local weld = JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
            if holding() == 0 and not weld then
                break
            end
            task.wait(0.2)
        end
        closeMenu()
        return holding() == 0
    end

    local function targets()
        local out = {}
        local now = os.clock()
        for _, p in ipairs(foods) do
            if selected[p] and p.Parent and not unreachable[p] and not (badUntil[p] and badUntil[p] > now) and p:GetAttribute("_updateModel") ~= -1 then
                table.insert(out, p)
            end
        end
        return out
    end

    -- on the plot = over its ground (250 x 250) or near it
    local function plotGround()
        return groundPart()
    end

    local function atPlot()
        if not plot then
            return false
        end
        local _, _, root = getChar()
        local g = plotGround()
        if not (root and g) then
            return false
        end
        local rel = g.CFrame:PointToObjectSpace(root.Position)
        return math.abs(rel.X) < g.Size.X / 2 + 40 and math.abs(rel.Z) < g.Size.Z / 2 + 40
    end

    -- walking only, never a teleport: toward the plot along pathfinding waypoints
    local function goToPlot()
        if os.clock() - toPlotAt < 3 then
            return
        end
        toPlotAt = os.clock()
        local g = plotGround()
        local _, _, root = getChar()
        if not (g and root) then
            status("Walk to " .. (target and target.DisplayName or "the") .. "'s plot")
            return
        end
        status("Walking to the plot")
        local c = g.Position
        local d = flat(root.Position) - flat(c)
        local edge = d.Magnitude > 1 and flat(c) + d.Unit * math.min(d.Magnitude, g.Size.X / 2 - 10) or flat(c)
        if not walkTo(Vector3.new(edge.X, g.Position.Y + 3, edge.Z), 4) and active() then
            status("Walk to " .. (target and target.DisplayName or "the") .. "'s plot (no path from here)")
        end
    end

    local function loop()
        local full = false
        while active() do
            local _, hum, root = getChar()
            if not (target and target.Parent and access[target]) then
                status("No access to that plot")
                task.wait(1)
            elseif not hum then
                status("Waiting for character")
                task.wait(1)
            elseif not atPlot() then
                if not plot then
                    watchPlot()
                end
                goToPlot()
                task.wait(0.5)
            else
                local list = targets()
                local held = holding()
                -- the tray holds 21: at 21 it goes to the fridge, it never tries to take a 22nd ("Your tray is full")
                if held >= TRAY_MAX then
                    full = true
                end
                -- food that is only skipped for a few seconds is still to be taken: the tray is not stored half full
                local waiting = false
                if #list == 0 and held > 0 and not full then
                    local now = os.clock()
                    for _, p in ipairs(foods) do
                        if selected[p] and p.Parent and not unreachable[p] and badUntil[p] and badUntil[p] > now then
                            waiting = true
                            break
                        end
                    end
                end
                if waiting then
                    status("Waiting to try the skipped food again (" .. held .. " on the tray)")
                    task.wait(0.5)
                elseif full or (#list == 0 and held > 0) then
                    if storeAll() then
                        full = false
                        trayMax = nil
                    else
                        task.wait(1)
                    end
                elseif #list > 0 then
                    local best, bd
                    for _, p in ipairs(list) do
                        local d = (p.Position - root.Position).Magnitude
                        if not bd or d < bd then
                            best, bd = p, d
                        end
                    end
                    status("Walking to the " .. best.Name)
                    local taken, why = false, "range"
                    local tries = 0
                    extraZone = (not inside(best.Position, 0)) and tableZone(best) or nil
                    -- (Ultra Grab: everything in reach from right here in one go)
                    if ultraGrab and select(2, grabAll(list, root)) > 0 then
                        taken = true
                    end
                    local grabbed = taken or why ~= "range"
                    local spots = grabbed and {} or standPoints(best)
                    if #spots == 0 and not grabbed then
                        -- no walkable spot inside the fence
                        unreachable[best] = inside(best.Position, 0) and "blocked" or "outside"
                    end
                    for _, sp in ipairs(spots) do
                        if not active() or tries >= 4 then
                            break
                        end
                        if walkTo(sp[1], 1.2) then
                            tries += 1
                            if ultraGrab and select(2, grabAll(list, root)) > 0 then
                                taken = true
                                break
                            end
                            taken, why = take(best)
                            if taken or why ~= "range" then
                                break
                            end
                        end
                    end
                    extraZone = nil
                    if not taken and active() and not unreachable[best] then
                        if why == "full" then
                            -- trayMax here: { n = tray count, p = the food refused at it }; a second, different food
                            -- refused at the same count = the tray is full
                            local n = holding()
                            if type(trayMax) == "table" and trayMax.n == n and (trayMax.p ~= best or #list <= 1) then
                                full = true
                            else
                                trayMax = { n = n, p = best }
                                badUntil[best] = os.clock() + 5
                            end
                        else
                            -- every side was tried: after 3 rounds give up on it instead of looping
                            failCount[best] = (failCount[best] or 0) + 1
                            if failCount[best] >= 3 then
                                unreachable[best] = inside(best.Position, 0) and "blocked" or "outside"
                            else
                                badUntil[best] = os.clock() + 10
                            end
                        end
                    end
                else
                    local left, outsideN, blockedN = 0, 0, 0
                    for _, p in ipairs(foods) do
                        if selected[p] and p.Parent then
                            if unreachable[p] == "outside" then
                                outsideN += 1
                            elseif unreachable[p] then
                                blockedN += 1
                            else
                                left += 1
                            end
                        end
                    end
                    local skipText = (outsideN > 0 and (outsideN .. " skipped, outside the fence") or "")
                        .. (outsideN > 0 and blockedN > 0 and ", " or "")
                        .. (blockedN > 0 and (blockedN .. " skipped, no way to reach them") or "")
                    if left == 0 and outsideN + blockedN == 0 then
                        status("All selected food is stored")
                    elseif left == 0 then
                        status("Stored everything it can reach: " .. skipText)
                    else
                        status("Can't reach " .. left .. " selected food, trying again" .. (skipText ~= "" and (", " .. skipText) or ""))
                    end
                    task.wait(1)
                end
            end
            task.wait()
        end
    end

    local function setToggle(v)
        if storeToggle then
            withUiIdentity(function()
                storeToggle:Set(v)
            end)
        end
    end

    local function stop(reason)
        storing = false
        stopWalk()
        closeMenu()
        local ok, weld = pcall(function()
            return JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
        end)
        if ok and weld and weld.Part1 and plot and weld.Part1:IsDescendantOf(plot) then
            pcall(function()
                JobHandler.Modules.CharacterHandler:Detach()
            end)
        end
        status(reason or "Idle")
        if running and not finishing and holding() > 0 and target and target.Parent and access[target] and plot then
            finishing = true
            task.spawn(function()
                finishThread = coroutine.running()
                pcall(storeAll)
                finishThread = nil
                finishing = false
                if not storing then
                    stopWalk()
                    status(reason or "Idle")
                    if uiDirty then
                        scheduleRefresh()
                    end
                end
            end)
        elseif uiDirty then
            scheduleRefresh()
        end
    end

    local function showTarget(on)
        for _, f in pairs({ foodFrame, espFrame, M.fridgeEspFrame, storeFrame, M.ultraGrabFrame, M.fastFrame, M.ultraStoreFrame, statusFrame }) do
            if f then
                f.Visible = on
            end
        end
    end

    local function setTarget(plr)
        if target == plr then
            return
        end
        if storing then
            stop("Idle")
            setToggle(false)
        end
        target = plr
        table.clear(selected)
        table.clear(badUntil)
        table.clear(unreachable)
        table.clear(failCount)
        table.clear(labelStore)
        table.clear(labelSeq)
        table.clear(known)
        table.clear(deselectedKinds)
        syncESP()
        showTarget(plr ~= nil)
        watchPlot()
    end

    local function refreshPlayers()
        local list = {}
        for plr in pairs(access) do
            if plr.Parent then
                table.insert(list, plr)
            end
        end
        table.sort(list, function(a, b)
            return a.DisplayName:lower() < b.DisplayName:lower()
        end)
        local labels, key = {}, {}
        table.clear(playerByLabel)
        for _, plr in ipairs(list) do
            local label = labelFor(plr)
            playerByLabel[label] = plr
            table.insert(labels, label)
            table.insert(key, label)
        end
        local sig = table.concat(key, "|")
        if sig ~= lastOptions then
            lastOptions = sig
            if playerDD then
                suppress = true
                withUiIdentity(function()
                    playerDD:Refresh(labels)
                    if not (target and access[target]) then
                        playerDD:Set({})
                    end
                end)
                suppress = false
                decoratePlayers()
            end
        end
        if playerFrame then
            playerFrame.Visible = #list > 0
        end
        -- while Auto Store runs the target is kept (the loop waits for access), it never turns itself off
        if target and not (target.Parent and access[target]) and not (storing or finishing) then
            setTarget(nil)
        end
    end

    local function pollAccess()
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                local lvl = levelOf(plr)
                local new = lvl and lvl >= ROOMMATE and lvl < OWNER and lvl or nil
                local old = access[plr]
                if new and not old then
                    notify(plr, levelName(new) .. " access given", labelFor(plr) .. " gave you " .. levelName(new) .. " access")
                elseif new and old and new ~= old then
                    notify(plr, "Access changed", labelFor(plr) .. " changed your access: " .. levelName(old) .. " -> " .. levelName(new))
                elseif old and not new then
                    notify(plr, "Access removed", labelFor(plr) .. " took away your access" .. (lvl and (" (now " .. levelName(lvl) .. ")") or ""))
                end
                -- no answer (permissions not loaded / the call failed) is not a removal: only a real level changes it
                if lvl then
                    access[plr] = new
                end
            end
        end
    end

    -- access gone: Auto Store stays on and waits ("No access to that plot") until it is back
    local function onAccessLost(plr)
        if plr == target and (storing or finishing) then
            stopWalk()
            closeMenu()
        end
    end

    function M.shutdown()
        generation += 1
        storing, finishing, espOn = false, false, false
        stopWalk()
        closeMenu()
        syncESP()
        fridgeEsp = false
        pcall(syncFridgeESP)
        if fridgeFolder then
            fridgeFolder:Destroy()
            fridgeFolder = nil
        end
        for _, c in ipairs(plotConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(plotConns)
        for _, c in ipairs(inputConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(inputConns)
        if espFolder then
            espFolder:Destroy()
            espFolder = nil
        end
    end

    -- Fridge log: when Auto Store starts, a row per selected food on the plot (with its icon): how many the owner's fridge
    -- holds now -> how many it should hold once these are stored, and the fridge's count as it goes; a count that drops
    -- (food gone from the fridge) is shown on the row and warned in the console. Found live: the fridge's contents are the
    -- owner's inventory (ReplicatedStorage.Stats.<owner>.Inventory.<food> = count); the fridge's Store adds to it, its Take
    -- removes from it
    local fridgeLog = { rows = {}, gen = 0, FILE = "LFJ_FridgeLog.json" }
    -- what was put in each player's fridge, kept in a file (and getgenv) so it is still there after a rejoin:
    -- { [owner name] = { [food] = { n = highest count seen in their fridge, t = os.time() } } }
    do
        local HttpService = game:GetService("HttpService")
        fridgeLog.data = getgenv().LFJ_FridgeLog
        if type(fridgeLog.data) ~= "table" then
            fridgeLog.data = {}
            pcall(function()
                if isfile and isfile(fridgeLog.FILE) then
                    local t = HttpService:JSONDecode(readfile(fridgeLog.FILE))
                    if type(t) == "table" then
                        fridgeLog.data = t
                    end
                end
            end)
            getgenv().LFJ_FridgeLog = fridgeLog.data
        end
        function fridgeLog.save()
            if fridgeLog.saving then
                return
            end
            fridgeLog.saving = true
            task.delay(3, function()
                fridgeLog.saving = false
                pcall(function()
                    if writefile then
                        writefile(fridgeLog.FILE, HttpService:JSONEncode(fridgeLog.data))
                    end
                end)
            end)
        end
    end
    function fridgeLog.record(owner, name, n)
        if n <= 0 then
            return -- (nothing of it in the fridge yet: nothing to log)
        end
        local d = fridgeLog.data[owner.Name] or {}
        fridgeLog.data[owner.Name] = d
        local e = d[name]
        if not e or n > e.n then
            d[name] = { n = n, t = os.time() }
            fridgeLog.save()
        end
    end
    -- a food count in a logged fridge went down: why, from what can be seen right then. Found live: the only way food
    -- leaves a fridge is its "Take" (TakeFridgeContent -> RemoveFromInventory, one at a time, into the taker's hand), and
    -- nothing on the client spoils / expires stored food
    function fridgeLog.reason(owner, name, from, to)
        local holder
        for _, p in ipairs(Players:GetPlayers()) do
            pcall(function()
                local ES = JobHandler.Shared.EquipmentService
                local e = ES:GetEquipped(p)
                if e and tostring(e) == name then
                    holder = holder or p
                end
                local tray = ES:HasTray(p)
                local content = tray and tray:FindFirstChild("_trayContent")
                for _, f in ipairs(content and content:GetChildren() or {}) do
                    if f.Name == name then
                        holder = holder or p
                    end
                end
            end)
        end
        local diff = from - to
        if holder then
            return "taken out by " .. holder.DisplayName .. " (@" .. holder.Name .. "), seen holding it"
        elseif diff >= 3 then
            return string.format("%d removed at once with nobody holding it: removed by the game, not taken by a player (a save rollback / reset of %s's data)", diff, owner.Name)
        end
        return "taken out, nobody seen holding it (eaten right away, or taken by someone out of view)"
    end
    function fridgeLog.event(owner, name, from, to, reason)
        local d = fridgeLog.data[owner.Name] or {}
        fridgeLog.data[owner.Name] = d
        d._events = type(d._events) == "table" and d._events or {}
        table.insert(d._events, 1, { f = name, a = from, b = to, r = reason, t = os.time() })
        while #d._events > 40 do
            table.remove(d._events)
        end
        fridgeLog.save()
        warn(string.format("[Legit Farm Job] fridge log: %s in %s's fridge went from %d to %d - %s", name, owner.Name, from, to, reason))
    end
    function fridgeLog.count(owner, name)
        local st = ReplicatedStorage:FindFirstChild("Stats")
        local inv = st and st:FindFirstChild(owner.Name)
        inv = inv and inv:FindFirstChild("Inventory")
        local v = inv and inv:FindFirstChild(name)
        return v and v:IsA("ValueBase") and tonumber(v.Value) or 0
    end
    function fridgeLog.text(r, name)
        return string.format("%s: %d → %d | in the fridge now: %d%s", name, r.base, r.expect, r.now,
            r.lost > 0 and string.format(" | %d gone from the fridge", r.lost) or "")
    end
    function fridgeLog.row(name)
        local r = fridgeLog.rows[name]
        if r then
            if r.frame then
                r.frame.Visible = true
            end
            return r
        end
        if not (fridgeLog.tab and fridgeLog.add) then
            return nil
        end
        local label, frame = fridgeLog.add(function()
            return fridgeLog.tab:CreateLabel(name)
        end)
        r = { label = label, frame = frame }
        -- the food's icon in front of it, like the food dropdown's rows
        pcall(function()
            local it = JobHandler.Items:GetItem(name)
            local title = frame and frame:FindFirstChild("Title")
            if it and it.Icon and title then
                local img = Instance.new("ImageLabel")
                img.Name = "RowIcon"
                img.BackgroundTransparency = 1
                img.Image = "rbxassetid://" .. tostring(it.Icon)
                img.Size = UDim2.fromOffset(24, 24)
                img.AnchorPoint = Vector2.new(0, 0.5)
                img.Position = UDim2.new(0, 10, 0.5, 0)
                img.Parent = frame
                title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 30, title.Position.Y.Scale, title.Position.Y.Offset)
                title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 30, title.Size.Y.Scale, title.Size.Y.Offset)
            end
        end)
        fridgeLog.rows[name] = r
        return r
    end
    function fridgeLog.hide()
        for _, r in pairs(fridgeLog.rows) do
            r.active = false
            if r.frame then
                r.frame.Visible = false
            end
        end
    end
    function fridgeLog.start(owner)
        fridgeLog.gen += 1
        local myGen = fridgeLog.gen
        fridgeLog.hide()
        local onPlot = {}
        for _, p in ipairs(foods) do
            if selected[p] and p.Parent then
                onPlot[p.Name] = (onPlot[p.Name] or 0) + 1
            end
        end
        withUiIdentity(function()
            if fridgeLog.headerFrame then
                fridgeLog.headerFrame.Visible = true
            end
            if fridgeLog.header then
                fridgeLog.header:Set("Fridge log (" .. owner.DisplayName .. "'s fridge): before → after storing")
            end
            for name, n in pairs(onPlot) do
                local r = fridgeLog.row(name)
                if r then
                    r.base = fridgeLog.count(owner, name)
                    r.expect, r.now, r.lost, r.active = r.base + n, r.base, 0, true
                    fridgeLog.record(owner, name, r.base)
                    r.label:Set(fridgeLog.text(r, name))
                end
            end
        end)
        task.spawn(function()
            while running and fridgeLog.gen == myGen and target == owner do
                for name, r in pairs(fridgeLog.rows) do
                    if r.active then
                        local c = fridgeLog.count(owner, name)
                        if c ~= r.now then
                            if c < r.now then
                                r.lost += r.now - c -- (the reason is worked out and logged by the fridge watcher)
                            end
                            r.now = c
                            fridgeLog.record(owner, name, c)
                            withUiIdentity(function()
                                r.label:Set(fridgeLog.text(r, name))
                            end)
                        end
                    end
                end
                task.wait(1)
            end
        end)
    end

    -- Fridge Logs tab: every food saved for a player, the count stored -> the count in their fridge now (read from their
    -- inventory while they are in the server), and how many are gone
    local logTab = { rows = {} }
    function logTab.owners()
        local list = {}
        for name in pairs(fridgeLog.data) do
            table.insert(list, name)
        end
        table.sort(list, function(a, b)
            return a:lower() < b:lower()
        end)
        return list
    end
    -- the Player dropdown shows "DisplayName (@username)" with the profile picture (a saved owner who is not in the
    -- server is looked up once; the list is redrawn when that answer comes); the log itself stays keyed by username
    logTab.nameByLabel, logTab.idByLabel = {}, {}
    function logTab.labelOf(name)
        local id, display = NC.userByName(name, function()
            if logTab.redraw then
                logTab.redraw()
            end
        end)
        local label = (display or name) .. " (@" .. name .. ")"
        logTab.nameByLabel[label] = name
        logTab.idByLabel[label] = id
        return label
    end
    function logTab.ownerLabels()
        local out = {}
        for _, name in ipairs(logTab.owners()) do
            table.insert(out, logTab.labelOf(name))
        end
        return out
    end
    function logTab.nameOf(label)
        return logTab.nameByLabel[label] or label
    end
    function logTab.render(ownerName)
        if not (logTab.tab and logTab.summary) then
            return
        end
        logTab.shown = ownerName
        local d = ownerName and fridgeLog.data[ownerName] or {}
        local plr = ownerName and Players:FindFirstChild(ownerName)
        local foodsList = {}
        for name, e in pairs(d) do
            if type(e) == "table" and (e.n or 0) > 0 then
                table.insert(foodsList, name)
            end
        end
        table.sort(foodsList)
        local gone, last = 0, 0
        -- every logged food lower than stored = the whole save went back, not single takes
        logTab.allDown = false
        if plr and #foodsList > 1 then
            local down = 0
            for _, name in ipairs(foodsList) do
                if fridgeLog.count(plr, name) < d[name].n then
                    down += 1
                end
            end
            logTab.allDown = down == #foodsList
        end
        withUiIdentity(function()
            for _, r in pairs(logTab.rows) do
                if r.frame then
                    r.frame.Visible = false
                end
            end
            for _, name in ipairs(foodsList) do
                local e = d[name]
                last = math.max(last, e.t or 0)
                local r = logTab.rows[name]
                if not r then
                    local before = {}
                    for _, c in ipairs(logTab.page and logTab.page:GetChildren() or {}) do
                        before[c] = true
                    end
                    local label = logTab.tab:CreateLabel(name)
                    local frame
                    for _, c in ipairs(logTab.page and logTab.page:GetChildren() or {}) do
                        if not before[c] and c:IsA("GuiObject") then
                            frame = c
                        end
                    end
                    r = { label = label, frame = frame }
                    pcall(function()
                        local it = JobHandler.Items:GetItem(name)
                        local title = frame and frame:FindFirstChild("Title")
                        if it and it.Icon and title then
                            local img = Instance.new("ImageLabel")
                            img.Name = "RowIcon"
                            img.BackgroundTransparency = 1
                            img.Image = "rbxassetid://" .. tostring(it.Icon)
                            img.Size = UDim2.fromOffset(24, 24)
                            img.AnchorPoint = Vector2.new(0, 0.5)
                            img.Position = UDim2.new(0, 10, 0.5, 0)
                            img.Parent = frame
                            title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 30, title.Position.Y.Scale, title.Position.Y.Offset)
                            title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 30, title.Size.Y.Scale, title.Size.Y.Offset)
                        end
                    end)
                    logTab.rows[name] = r
                end
                if r.frame then
                    r.frame.Visible = true
                end
                local text
                if plr then
                    local now = fridgeLog.count(plr, name)
                    local miss = math.max(e.n - now, 0)
                    gone += miss
                    local why = ""
                    if miss > 0 then
                        -- the reason seen when it went down, else it went while nothing was watching
                        for _, ev in ipairs(type(d._events) == "table" and d._events or {}) do
                            if ev.f == name then
                                why = ": " .. ev.r
                                break
                            end
                        end
                        if why == "" then
                            why = ": gone while the script was not watching (after " .. os.date("%b %d %I:%M %p", e.t or 0) .. ")"
                                .. (logTab.allDown and ", every logged food went down - looks like a save rollback" or "")
                        end
                    end
                    text = string.format("%s: %d stored → %d in the fridge now%s", name, e.n, now,
                        miss > 0 and string.format(" | %d DISAPPEARED%s", miss, why) or " | all there")
                else
                    text = string.format("%s: %d stored (fridge not visible: not in this server)", name, e.n)
                end
                r.label:Set(text)
            end
            local summary
            if not ownerName then
                summary = "No fridge logged yet: food stored with Auto Store (Roommate permissions) shows up here"
            else
                local who = plr and (plr.DisplayName .. " (@" .. ownerName .. ")") or ("@" .. ownerName)
                summary = string.format("%s: %d foods logged, last stored %s", who, #foodsList,
                    last > 0 and os.date("%b %d %I:%M %p", last) or "?")
                    .. (plr and (gone > 0 and string.format(" | %d gone from the fridge", gone) or " | nothing gone") or " | not in this server")
            end
            logTab.summary:Set(summary)
            -- Disappearances: what went down while it was watched, newest first, with the reason
            local evs = type(d._events) == "table" and d._events or {}
            if logTab.evHeader then
                logTab.evHeader:Set(#evs > 0 and ("Disappearances (" .. #evs .. "), newest first:") or "Disappearances: none seen")
            end
            logTab.evRows = logTab.evRows or {}
            for i = 1, math.max(#evs, #logTab.evRows) do
                local ev = evs[i]
                local r = logTab.evRows[i]
                if ev and not r and i <= 20 then
                    local before = {}
                    for _, c in ipairs(logTab.page and logTab.page:GetChildren() or {}) do
                        before[c] = true
                    end
                    local label = logTab.tab:CreateLabel("")
                    local frame
                    for _, c in ipairs(logTab.page and logTab.page:GetChildren() or {}) do
                        if not before[c] and c:IsA("GuiObject") then
                            frame = c
                        end
                    end
                    r = { label = label, frame = frame }
                    logTab.evRows[i] = r
                end
                if r then
                    if r.frame then
                        r.frame.Visible = ev ~= nil
                    end
                    if ev then
                        r.label:Set(string.format("%s - %s: %d → %d, %s", os.date("%b %d %I:%M %p", ev.t or 0), ev.f, ev.a, ev.b, ev.r))
                    end
                end
            end
        end)
        return gone
    end

    function M.buildUI(StoreTab)
        local page
        for _, root in ipairs({ gethui and gethui() or CoreGui, CoreGui }) do
            local rf = root:FindFirstChild("Rayfield")
            local el = rf and rf:FindFirstChild("Main") and rf.Main:FindFirstChild("Elements")
            page = page or (el and el:FindFirstChild("Auto Store"))
        end
        local function add(create)
            local before = {}
            for _, c in ipairs(page and page:GetChildren() or {}) do
                before[c] = true
            end
            local obj = create()
            local frame
            for _, c in ipairs(page and page:GetChildren() or {}) do
                if not before[c] and c:IsA("GuiObject") then
                    frame = c
                end
            end
            return obj, frame
        end
        playerDD, playerFrame = add(function()
            return StoreTab:CreateDropdown({
                Name = "Player who gave you access",
                Options = {},
                CurrentOption = {},
                MultipleOptions = false,
                Flag = "LFJ_SharedPlayer",
                Callback = function(option)
                    if suppress then
                        return
                    end
                    local label = type(option) == "table" and option[1] or option
                    local plr = label and playerByLabel[label]
                    if plr and access[plr] then
                        setTarget(plr)
                    end
                end,
            })
        end)
        foodDD, foodFrame = add(function()
            return StoreTab:CreateDropdown({
                Name = "Food on their plot",
                Options = {},
                CurrentOption = {},
                MultipleOptions = true,
                Flag = "LFJ_SharedFood",
                Callback = function(option)
                    if suppress then
                        return
                    end
                    local opts = type(option) == "table" and option or { option }
                    local set, wantAll, wantNone = {}, false, false
                    for _, label in ipairs(opts) do
                        if label == SELECT_ALL then
                            wantAll = true
                        elseif label == DESELECT_ALL then
                            wantNone = true
                        else
                            set[label] = true
                        end
                    end
                    if wantAll or wantNone then
                        selectAll(wantAll)
                        return
                    end
                    for _, p in ipairs(foods) do
                        local now = set[labelOf[p]] == true
                        if selected[p] and not now then
                            deselectedKinds[p.Name] = true
                        elseif now and not selected[p] then
                            deselectedKinds[p.Name] = nil
                        end
                        selected[p] = now or nil
                    end
                    syncESP()
                end,
            })
        end)
        espToggle, espFrame = add(function()
            return StoreTab:CreateToggle({
                Name = "Food ESP",
                CurrentValue = false,
                Flag = "LFJ_SharedESP",
                Callback = function(value)
                    espOn = value
                    syncESP()
                    updateHover()
                end,
            })
        end)
        local _, fridgeEspFrame = add(function()
            return StoreTab:CreateToggle({
                Name = "Fridge ESP",
                CurrentValue = false,
                Flag = "LFJ_SharedFridgeESP",
                Callback = function(value)
                    fridgeEsp = value
                    pcall(syncFridgeESP)
                    if value then
                        local g = generation
                        task.spawn(function()
                            while fridgeEsp and running and generation == g do
                                task.wait(0.5)
                                pcall(syncFridgeESP)
                            end
                        end)
                    end
                end,
            })
        end)
        M.fridgeEspFrame = fridgeEspFrame
        storeToggle, storeFrame = add(function()
            return StoreTab:CreateToggle({
                Name = "Auto Store",
                CurrentValue = false,
                Flag = "LFJ_SharedRun",
                Callback = function(value)
                    if value then
                        if storing or not (target and access[target]) then
                            if not (target and access[target]) then
                                setToggle(false)
                            end
                            return
                        end
                        storing = true
                        pcall(fridgeLog.start, target)
                        -- the plot is scanned again every 5 s while it runs (not only when the game reports a change), so
                        -- the food left on it is always what the script works from and what the status counts
                        task.spawn(function()
                            while storing and running do
                                task.wait(5)
                                if storing and running then
                                    scheduleRefresh()
                                end
                            end
                        end)
                        task.spawn(function()
                            -- an error never turns it off: the loop starts again until the toggle is turned off
                            while storing and running do
                                local ok, err = pcall(loop)
                                if not ok then
                                    warn("[Legit Farm Job] auto store (shared): " .. tostring(err))
                                    status("Error, retrying")
                                    stopWalk()
                                    closeMenu()
                                    task.wait(1)
                                end
                            end
                        end)
                    elseif storing then
                        stop("Idle")
                    end
                end,
            })
        end)
        local _, ultraGrabFrame = add(function()
            return StoreTab:CreateToggle({
                Name = "Ultra Grab",
                CurrentValue = false,
                Flag = "LFJ_SharedUltraGrab",
                Callback = function(value)
                    ultraGrab = value -- every food in reach taken in one go
                end,
            })
        end)
        M.ultraGrabFrame = ultraGrabFrame
        local _, fastFrame = add(function()
            return StoreTab:CreateToggle({
                Name = "Fast Store",
                CurrentValue = false,
                Flag = "LFJ_SharedFast",
                Callback = function(value)
                    fastMode = value -- the tray stored one food at a time instead of Store All
                end,
            })
        end)
        M.fastFrame = fastFrame
        local _, ultraStoreFrame = add(function()
            return StoreTab:CreateToggle({
                Name = "Ultra Store",
                CurrentValue = false,
                Flag = "LFJ_SharedUltraStore",
                Callback = function(value)
                    ultraStore = value -- the tray stored from one Store menu, one food right after another
                end,
            })
        end)
        M.ultraStoreFrame = ultraStoreFrame
        statusLabel, statusFrame = add(function()
            return StoreTab:CreateLabel("Status: Idle")
        end)
        -- Tray: how many foods are on the tray, shown while there is a tray (it starts at 0 with a new tray and the line
        -- goes away once everything is stored and the tray is gone)
        local trayLabel, trayFrame = add(function()
            return StoreTab:CreateLabel("Tray: 0")
        end)
        if trayFrame then
            trayFrame.Visible = false
        end
        local trayGen = generation
        task.spawn(function()
            local lastText, lastVis
            while running and generation == trayGen do
                local has = false
                pcall(function()
                    has = JobHandler.Shared.EquipmentService:HasTray(LocalPlayer) and true or false
                end)
                local vis = has and statusFrame ~= nil and statusFrame.Visible
                local text = "Tray: " .. (has and holding() or 0)
                if trayFrame and vis ~= lastVis then
                    lastVis = vis
                    trayFrame.Visible = vis
                end
                if vis and text ~= lastText then
                    lastText = text
                    withUiIdentity(function()
                        trayLabel:Set(text)
                    end)
                end
                task.wait(0.2)
            end
        end)
        fridgeLog.header, fridgeLog.headerFrame = add(function()
            return StoreTab:CreateLabel("Fridge log: turn Auto Store on to see each food's fridge count (before → after)")
        end)
        fridgeLog.tab, fridgeLog.add = StoreTab, add
        if fridgeLog.headerFrame then
            fridgeLog.headerFrame.Visible = false -- (shown once Auto Store starts for a player)
        end
        -- the Fridge Logs tab (right after the Auto Store tab)
        local LogTab = Window:CreateTab("Fridge Logs", "clipboard-list")
        logTab.tab = LogTab
        for _, root in ipairs({ gethui and gethui() or CoreGui, CoreGui }) do
            local rf = root:FindFirstChild("Rayfield")
            local el = rf and rf:FindFirstChild("Main") and rf.Main:FindFirstChild("Elements")
            logTab.page = logTab.page or (el and el:FindFirstChild("Fridge Logs"))
        end
        LogTab:CreateSection("Food put in a fridge with Auto Store (Roommate permissions)")
        local owners = logTab.ownerLabels()
        logTab.dropdown = LogTab:CreateDropdown({
            Name = "Player",
            Options = owners,
            CurrentOption = owners[1] and { owners[1] } or {},
            MultipleOptions = false,
            Flag = "LFJ_FridgeLogPlayer",
            Callback = function(option)
                local label = type(option) == "table" and option[1] or option
                local name = label and logTab.nameOf(label)
                if name and fridgeLog.data[name] then
                    logTab.render(name)
                end
            end,
        })
        NC.playerDropdownIcons("Fridge Logs", "Player", function(label)
            local id = logTab.idByLabel[label]
            return id and NC.headshot(id) or nil
        end)
        -- redrawn once after looked-up names come in (at most every 0.5 s), keeping the shown player
        local redrawing = false
        function logTab.redraw()
            if redrawing then
                return
            end
            redrawing = true
            task.delay(0.5, function()
                redrawing = false
                pcall(function()
                    local list = logTab.ownerLabels()
                    withUiIdentity(function()
                        logTab.dropdown:Refresh(list)
                        if logTab.shown then
                            logTab.dropdown:Set({ logTab.labelOf(logTab.shown) })
                        end
                    end)
                end)
            end)
        end
        LogTab:CreateButton({
            Name = "Check now",
            Callback = function()
                local list = logTab.ownerLabels()
                withUiIdentity(function()
                    logTab.dropdown:Refresh(list)
                    if logTab.shown then
                        logTab.dropdown:Set({ logTab.labelOf(logTab.shown) })
                    end
                end)
                logTab.render(logTab.shown or logTab.owners()[1])
            end,
        })
        logTab.summary = LogTab:CreateLabel("Fridge log")
        logTab.evHeader = LogTab:CreateLabel("Disappearances: none seen")
        logTab.evRows = {}
        for i = 1, 10 do
            local before = {}
            for _, c in ipairs(logTab.page and logTab.page:GetChildren() or {}) do
                before[c] = true
            end
            local label = LogTab:CreateLabel("")
            local frame
            for _, c in ipairs(logTab.page and logTab.page:GetChildren() or {}) do
                if not before[c] and c:IsA("GuiObject") then
                    frame = c
                end
            end
            if frame then
                frame.Visible = false
            end
            logTab.evRows[i] = { label = label, frame = frame }
        end
        logTab.render(owners[1])
        -- the fridge watcher: every logged fridge whose owner is in the server, checked every 2 s (with or without Auto
        -- Store on); a count that goes down is logged with its reason
        local watchGen = generation
        task.spawn(function()
            local seen = {}
            while running and generation == watchGen do
                for ownerName, d in pairs(fridgeLog.data) do
                    local plr = Players:FindFirstChild(ownerName)
                    if plr then
                        seen[ownerName] = seen[ownerName] or {}
                        local changed = false
                        for name, e in pairs(d) do
                            if type(e) == "table" and (e.n or 0) > 0 then
                                local c = fridgeLog.count(plr, name)
                                local prev = seen[ownerName][name]
                                if prev and c < prev then
                                    pcall(fridgeLog.event, plr, name, prev, c, fridgeLog.reason(plr, name, prev, c))
                                    changed = true
                                end
                                seen[ownerName][name] = c
                            end
                        end
                        if changed and logTab.shown == ownerName then
                            pcall(logTab.render, ownerName)
                        end
                    else
                        seen[ownerName] = nil
                    end
                end
                task.wait(2)
            end
        end)
        showTarget(false)
        if playerFrame then
            playerFrame.Visible = false
        end

        local lastMove = 0
        table.insert(inputConns, UserInputService.InputChanged:Connect(function(input)
            if espOn and input.UserInputType == Enum.UserInputType.MouseMovement then
                local now = os.clock()
                if now - lastMove > 0.04 then
                    lastMove = now
                    updateHover()
                end
            end
        end))
        table.insert(inputConns, UserInputService.InputBegan:Connect(function(input)
            if espOn and hovered and input.UserInputType == Enum.UserInputType.MouseButton1
                and (UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)) then
                updateHover()
                if hovered then
                    deselect(hovered)
                end
            end
        end))
        table.insert(inputConns, Players.PlayerRemoving:Connect(function(plr)
            if access[plr] then
                notify(plr, "Access ended", labelFor(plr) .. " left the game")
                access[plr] = nil
                onAccessLost(plr)
                refreshPlayers()
            end
        end))

        local myGeneration = generation
        task.spawn(function()
            while running and generation == myGeneration do
                local before = target
                local had = {}
                for plr in pairs(access) do
                    had[plr] = true
                end
                local ok, err = pcall(pollAccess)
                if not ok then
                    warn("[Legit Farm Job] access check: " .. tostring(err))
                end
                -- access given (again) by a player whose fridge is logged: the Fridge Logs tab checks it right away
                for plr in pairs(access) do
                    if not had[plr] and fridgeLog.data[plr.Name] then
                        local okR, gone = pcall(logTab.render, plr.Name)
                        pcall(function()
                            withUiIdentity(function()
                                logTab.dropdown:Refresh(logTab.ownerLabels())
                                logTab.dropdown:Set({ logTab.labelOf(plr.Name) })
                            end)
                        end)
                        if okR and type(gone) == "number" then
                            notify(plr, "Fridge log checked", labelFor(plr) .. "'s fridge: "
                                .. (gone > 0 and (gone .. " stored foods are gone (see the Fridge Logs tab)") or "everything stored is still there"))
                        end
                    end
                end
                if before and not access[before] then
                    onAccessLost(before)
                end
                pcall(refreshPlayers)
                task.wait(1)
            end
        end)
    end

    return M
end)()

-- Pizza Planet - Pizza Baker
NC.pizza = (function()
    local P = {}
    local TOPPING = { Ham = 4, Pepperoni = 5, Vegetable = 6 }
    local AGENTS = {
        { AgentRadius = 1, AgentHeight = 4, AgentCanJump = false },
        { AgentRadius = 0.5, AgentHeight = 4, AgentCanJump = false },
    }
    local STAND_OFFSETS = {
        -- first choice: closer to the counter (the user's pick; live the old first spot was 4.54 studs from the counter's
        -- Base at all 4 stations, this one is 2.2), the others as before
        Vector3.new(-4.85, 0, -3.65),
        Vector3.new(-6.5, 0, -5.3), Vector3.new(-5.5, 0, -4.3), Vector3.new(-7.5, 0, -6.3),
        Vector3.new(-6.5, 0, -3.3), Vector3.new(-4.5, 0, -6.3),
    }
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end
    local lastProgress = os.clock()
    local standOf, crateStandOf, busyUntil, restockOff, lastWarn = {}, {}, {}, {}, {}

    local function alive()
        return running and farming and isWorkingJob(PIZZA_ID)
    end

    local function progress()
        lastProgress = os.clock()
    end

    local function pause(a, b)
        local t = a + math.random() * (b - a)
        local t0 = os.clock()
        while os.clock() - t0 < t and running and farming do
            task.wait(0.03)
        end
    end

    local function waitUntil(cond, timeout)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.05)
        end
        return cond()
    end

    local function warnOnce(key, text)
        if not lastWarn[key] or os.clock() - lastWarn[key] > 30 then
            lastWarn[key] = os.clock()
            warn("[Legit Farm Job] pizza: " .. text)
        end
    end

    local function unsafe()
        farming = false
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(false)
            end)
        end
        outerSetStatus("Stopped: unsafe pizza state")
    end

    local function fd(a, b)
        return Vector2.new(a.X - b.X, a.Z - b.Z).Magnitude
    end

    local function jobModule()
        local ok, mod = pcall(function()
            return JobHandler:GetCurJobModule()
        end)
        return ok and type(mod) == "table" and mod or nil
    end

    -- the shift ends when the player is further than ShiftRadius from the AreaBlock, so every point stays well inside it
    local function inArea(p, margin)
        local mod = jobModule()
        local ab = mod and mod.AreaBlock
        local r = mod and mod.ShiftRadius
        if not (ab and r) then
            return false
        end
        return (ab.Position - (p + Vector3.new(0, 3.5, 0))).Magnitude <= r - margin
    end

    local function kitchen()
        local mod = jobModule()
        local model = mod and mod.Model
        if typeof(model) ~= "Instance" then
            model = workspace:FindFirstChild("Environment")
            for _, n in ipairs({ "Locations", "City", "PizzaPlanet" }) do
                model = model and model:FindFirstChild(n)
            end
        end
        local interior = model and model:FindFirstChild("Interior")
        if not interior then
            return nil
        end
        return interior:FindFirstChild("BakerWorkstations"), interior:FindFirstChild("IngredientCrates"), model
    end

    local function floorAt(x, z)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { LocalPlayer.Character }
        local hit = workspace:Raycast(Vector3.new(x, 8, z), Vector3.new(0, -12, 0), params)
        return hit and hit.Position.Y or nil
    end

    local function planPath(root, target)
        for _, cfg in ipairs(AGENTS) do
            local path = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                path:ComputeAsync(root.Position, target)
            end)
            if ok and path.Status == Enum.PathStatus.Success then
                local wps = path:GetWaypoints()
                local good = #wps > 0
                for _, wp in ipairs(wps) do
                    if wp.Action == Enum.PathWaypointAction.Jump or not inArea(wp.Position, 5) then
                        good = false
                        break
                    end
                end
                if good then
                    return wps
                end
            end
            task.wait(0.05)
        end
    end

    local function walkTo(target)
        for _ = 1, 3 do
            local _, hum, root = getChar()
            if not hum then
                return false
            end
            if fd(root.Position, target) < 1.5 then
                return true
            end
            local wps = planPath(root, target)
            if not wps then
                return false
            end
            local blocked = false
            for i, wp in ipairs(wps) do
                if not alive() then
                    return false
                end
                if i > 1 then
                    hum:MoveTo(wp.Position)
                    local t0 = os.clock()
                    local ref, refT = root.Position, t0
                    while alive() and os.clock() - t0 < 4 do
                        if fd(root.Position, wp.Position) <= 1.5 then
                            break
                        end
                        if os.clock() - refT > 0.8 then
                            if fd(root.Position, ref) < 0.5 then
                                blocked = true
                                break
                            end
                            ref, refT = root.Position, os.clock()
                        end
                        RunService.Heartbeat:Wait()
                    end
                    if blocked then
                        break
                    end
                end
            end
            progress()
            if not blocked and fd(root.Position, target) < 3 then
                return true
            end
        end
        return false
    end

    local function standPoint(w, root)
        if standOf[w] then
            return standOf[w]
        end
        local ctr = w.CounterTop.Position
        for _, off in ipairs(STAND_OFFSETS) do
            local x, z = ctr.X + off.X, ctr.Z + off.Z
            local y = floorAt(x, z)
            if y and y < 2 then
                local p = Vector3.new(x, y, z)
                if planPath(root, p) then
                    standOf[w] = p
                    return p
                end
            end
        end
    end

    local function crateStand(crate, root)
        if crateStandOf[crate] then
            return crateStandOf[crate]
        end
        local pos = crate:GetPivot().Position
        for k = 0, 7 do
            local a = k * math.pi / 4
            local x, z = pos.X + math.cos(a) * 4.5, pos.Z + math.sin(a) * 4.5
            local y = floorAt(x, z)
            if y and y < 2 then
                local p = Vector3.new(x, y, z)
                if planPath(root, p) then
                    crateStandOf[crate] = p
                    return p
                end
            end
        end
    end

    -- the game's own interaction callbacks (registered per Ingredients model: 1 Dough, 2 Sauce, 3 Cheese, 4 Ham, 5 Pepperoni,
    -- 6 Vegetables, 7 Restock; a crate has one: I_Take)
    local function callGen(obj, index)
        local reg = getInteractRegistry()
        local entry = reg and obj and reg[obj]
        local gens = entry and entry[1]
        local gen = type(gens) == "table" and gens[index]
        if type(gen) ~= "function" then
            return false
        end
        local ok, text, _, cb = pcall(gen)
        if not (ok and text and type(cb) == "function") then
            return false
        end
        if not cleanSafe(cb) then
            unsafe()
            return false
        end
        pcall(cb)
        return true
    end

    local function pressDone(w)
        local display = w:FindFirstChild("OrderDisplay")
        local main = display and display:FindFirstChild("DisplayMain")
        local gui = main and main:FindFirstChild("BakerGUI")
        local frame = gui and gui:FindFirstChild("Frame")
        local btn = frame and frame:FindFirstChild("Done")
        if not btn then
            return false
        end
        for _, c in ipairs(getconnections(btn.Activated)) do
            local fn = c.Function
            if type(fn) == "function" then
                if not cleanSafe(fn) then
                    unsafe()
                    return false
                end
                pcall(fn)
                return true
            end
        end
        -- mobile: found live (Delta), the game connects Done.Activated only for the "Default" (PC) input type; on touch it
        -- adds Done as the "B_Done" interaction of the station's OrderDisplay instead (PizzaPlanetBaker module)
        local reg = getInteractRegistry()
        local entry = reg and reg[display]
        local gens = entry and entry[1]
        for _, gen in ipairs(type(gens) == "table" and gens or {}) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == "B_Done" and type(cb) == "function" then
                    if not cleanSafe(cb) then
                        unsafe()
                        return false
                    end
                    pcall(cb)
                    return true
                end
            end
        end
        return false
    end

    local function orderOf(w)
        local o = w:FindFirstChild("Order")
        return o and o.Value or ""
    end

    local function leftOf(w)
        local o = w:FindFirstChild("Order")
        local l = o and o:FindFirstChild("IngredientsLeft")
        return l and l.Value or 0
    end

    local function pending(w)
        local v = orderOf(w)
        return v ~= "" and v ~= "true" and v ~= "false"
    end

    local function shown(w, name)
        local p = w:FindFirstChild("Pizza")
        local part = p and p:FindFirstChild(name)
        return part ~= nil and part.Transparency < 0.5
    end

    local function holding()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e ~= nil and tostring(e) == "Ingredient Crate"
    end

    local function dropCrate()
        if holding() then
            pcall(function()
                JobHandler.Shared.EquipmentService:UnequipItem(LocalPlayer, "Ingredient Crate")
            end)
        end
    end

    local function otherUser(w)
        local iu = w:FindFirstChild("InUse")
        local u = iu and iu.Value
        if typeof(u) == "Instance" and u:IsA("Player") and u ~= LocalPlayer and u.Parent == Players then
            local r = u.Character and u.Character:FindFirstChild("HumanoidRootPart")
            if r and (r.Position - w.CounterTop.Position).Magnitude < 16 then
                return u
            end
        end
    end

    local function crowded(p)
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                local r = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
                if r and fd(r.Position, p) < 3 then
                    return true
                end
            end
        end
        return false
    end

    -- another player working at a station: the game marks it in InUse, and a player standing at the baker side is seen as well
    local function userOf(w)
        local u = otherUser(w)
        if u then
            return u
        end
        local sp = standOf[w]
        if sp then
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LocalPlayer then
                    local r = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
                    if r and fd(r.Position, sp) < 5 and math.abs(r.Position.Y - sp.Y) < 6 then
                        return plr
                    end
                end
            end
        end
    end

    local function makePizza(w)
        local order = orderOf(w)
        local topIdx = TOPPING[order]
        if order ~= "Cheese" and not topIdx then
            return false, "unknown order " .. tostring(order)
        end
        local ing = w:FindFirstChild("Ingredients")
        if not ing then
            return false, "no ingredients"
        end
        if shown(w, "Dough") then
            callGen(ing, 1) -- the dough button toggles: an unfinished selection is cleared
            waitUntil(function()
                return not shown(w, "Dough")
            end, 2)
            if shown(w, "Dough") then
                return false, "could not clear the pizza"
            end
        end
        local steps = {
            { 1, "Dough", "Adding the dough" },
            { 2, "Sauce", "Adding the tomato sauce" },
            { 3, "Cheese", "Adding the cheese" },
        }
        if topIdx then
            steps[4] = { topIdx, order, "Adding the " .. order:lower() }
        end
        setStatus("Making a " .. order .. " pizza")
        for n, s in ipairs(steps) do
            if not alive() then
                return false, "stopped"
            end
            if orderOf(w) ~= order then
                return false, "the order changed"
            end
            local user = userOf(w)
            if user then
                return false, "used by " .. user.DisplayName
            end
            setStatus(s[3])
            if not callGen(ing, s[1]) then
                return false, "step " .. s[2] .. " not available"
            end
            if not waitUntil(function()
                return shown(w, s[2])
            end, 2.5) then
                return false, s[2] .. " was not added"
            end
            progress()
            if n < #steps then
                pause(0.4, 0.8)
            end
        end
        if not alive() then
            return false, "stopped"
        end
        pause(0.9, 1.1)
        local before = leftOf(w)
        setStatus("Submitting the " .. order .. " pizza")
        if not pressDone(w) then
            return false, "no Done button"
        end
        local result
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 4 do
            local v = orderOf(w)
            if v == "true" or v == "false" then
                result = v
                break
            end
            task.wait(0.05)
        end
        waitUntil(function()
            local v = orderOf(w)
            return v ~= "true" and v ~= "false"
        end, 4)
        progress()
        if result == "true" or (result == nil and leftOf(w) < before) then
            return true
        end
        return false, result == "false" and "the pizza was not accepted" or "no answer"
    end

    local function restock(w, name)
        local before = leftOf(w)
        local _, crates = kitchen()
        local _, _, root = getChar()
        if not (crates and root) then
            return false, "no kitchen"
        end
        if not holding() then
            setStatus("Getting an Ingredient Crate")
            local list = {}
            for _, c in ipairs(crates:GetChildren()) do
                table.insert(list, { c = c, d = (c:GetPivot().Position - root.Position).Magnitude })
            end
            table.sort(list, function(a, b)
                return a.d < b.d
            end)
            local got = false
            for i = 1, math.min(#list, 3) do
                if not alive() then
                    return false, "stopped"
                end
                local c = list[i].c
                local sp = c.Parent == crates and crateStand(c, root)
                if sp and walkTo(sp) then
                    pause(0.2, 0.5)
                    if callGen(c, 1) and waitUntil(holding, 3) then
                        got = true
                        break
                    end
                end
            end
            if not got then
                return false, "no crate"
            end
        end
        setStatus("Restocking " .. name)
        local _, _, root2 = getChar()
        local sp = root2 and standPoint(w, root2)
        if not (sp and walkTo(sp)) then
            dropCrate()
            return false, "no path"
        end
        pause(0.2, 0.5)
        callGen(w:FindFirstChild("Ingredients"), 7)
        local ok = waitUntil(function()
            return leftOf(w) > before
        end, 4)
        dropCrate()
        progress()
        return ok, ok and nil or "the stock did not change"
    end

    local function serve(w, name)
        local _, _, root = getChar()
        if not root then
            return
        end
        local sp = standPoint(w, root)
        if not sp then
            setStatus("No path to " .. name)
            busyUntil[w] = os.clock() + 8
            return
        end
        if crowded(sp) then
            setStatus("Someone is next to " .. name .. ", waiting")
            busyUntil[w] = os.clock() + 3
            return
        end
        setStatus("Walking to " .. name)
        if not walkTo(sp) then
            busyUntil[w] = os.clock() + 5
            return
        end
        local user = userOf(w)
        if user then
            setStatus("Station is used by " .. user.DisplayName .. ", waiting")
            busyUntil[w] = os.clock() + 3
            return
        end
        if leftOf(w) < 1 then
            local ok, why = restock(w, name)
            if not ok then
                setStatus("Restock problem (" .. tostring(why) .. ")")
                warnOnce("restock" .. name, "restock of " .. name .. " failed: " .. tostring(why))
                busyUntil[w] = os.clock() + 6
                return
            end
        end
        if not alive() or not pending(w) then
            return
        end
        local ok, why = makePizza(w)
        if not ok then
            if alive() then
                setStatus("Pizza problem (" .. tostring(why) .. ")")
                warnOnce("make" .. name, name .. ": " .. tostring(why))
                busyUntil[w] = os.clock() + 4
            end
            return
        end
        if leftOf(w) < 1 and not (restockOff[w] and os.clock() < restockOff[w]) then
            local ok2 = restock(w, name)
            if not ok2 and leftOf(w) >= 1 then
                restockOff[w] = os.clock() + 90
            end
        end
    end

    function P.step()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(PIZZA_ID) then
            setStatus("Start the Pizza Planet - Pizza Baker job first")
            task.wait(1)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        local stations, _, model = kitchen()
        if not stations then
            setStatus("Waiting for the kitchen")
            task.wait(1)
            return
        end
        if os.clock() - lastProgress > 60 then
            setStatus("Stuck, resetting")
            dropCrate()
            table.clear(busyUntil)
            table.clear(restockOff)
            table.clear(standOf)
            table.clear(crateStandOf)
            local spot = model and model:FindFirstChild("WorkTeleport_PizzaPlanetBaker")
            if spot then
                walkTo(Vector3.new(spot.Position.X, spot.Position.Y, spot.Position.Z))
            end
            progress()
            task.wait(1)
            return
        end
        local now = os.clock()
        local list, usedBy = {}, nil
        for i, w in ipairs(stations:GetChildren()) do
            if pending(w) and not (busyUntil[w] and busyUntil[w] > now) then
                local u = userOf(w)
                if u then
                    usedBy = "Station " .. i .. " is used by " .. u.DisplayName
                else
                    table.insert(list, { w = w, i = i, d = (w.CounterTop.Position - root.Position).Magnitude })
                end
            end
        end
        if #list == 0 then
            setStatus(usedBy or "Waiting for orders")
            progress()
            task.wait(0.5)
            return
        end
        table.sort(list, function(a, b)
            return a.d < b.d
        end)
        serve(list[1].w, "station " .. list[1].i)
        task.wait(0.1)
    end

    function P.stop()
        pcall(dropCrate)
        table.clear(busyUntil)
        table.clear(restockOff)
        table.clear(standOf)
        table.clear(crateStandOf)
        progress()
    end

    return P
end)()

-- Teacher - High School
NC.teacher = (function()
    local T = {}
    local TASK = { DISCIPLINE = 1, HALL_PASS = 2, LECTURE = 3 }
    -- a wide agent that never jumps: the path keeps clear of desk corners and never goes over furniture
    local AGENTS = {
        { AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 2, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
    }
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end
    local lastProgress = os.clock()
    local floorRef
    local seenAt, badUntil, warned = {}, {}, {}
    local hooked, origShapes, shapesModule
    local autoJumpWas

    local function alive()
        return running and farming and isWorkingJob(TEACHER_ID)
    end

    local function progress()
        lastProgress = os.clock()
    end

    local function pause(a, b)
        local t = a + math.random() * (b - a)
        local t0 = os.clock()
        while os.clock() - t0 < t and running and farming do
            task.wait(0.03)
        end
    end

    local function waitUntil(cond, timeout)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.05)
        end
        return cond()
    end

    local function warnOnce(key, text)
        if not warned[key] or os.clock() - warned[key] > 30 then
            warned[key] = os.clock()
            warn("[Legit Farm Job] teacher: " .. text)
        end
    end

    local function unsafe()
        farming = false
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(false)
            end)
        end
        outerSetStatus("Stopped: unsafe teacher state")
    end

    local function fd(a, b)
        return Vector2.new(a.X - b.X, a.Z - b.Z).Magnitude
    end

    local function gameplay()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "SchoolArea", "School", "Interior", "Floor2", "Teacher1", "Interior", "Gameplay" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    local function areaBlock()
        local ok, mod = pcall(function()
            return JobHandler:GetCurJobModule()
        end)
        if ok and type(mod) == "table" and mod.AreaBlock and mod.ShiftRadius then
            return mod.AreaBlock, mod.ShiftRadius
        end
    end

    -- inside the classroom box and well inside the shift radius (the shift ends further out)
    local function inRoom(p)
        local ab, radius = areaBlock()
        if not ab then
            return false
        end
        local v = ab.CFrame:Inverse() * p
        return math.abs(v.X) <= ab.Size.X * 0.5 + 2 and math.abs(v.Z) <= ab.Size.Z * 0.5 + 2
            and (ab.Position - (p + Vector3.new(0, 3.5, 0))).Magnitude <= radius - 5
    end

    local function castParams()
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        local G = gameplay()
        local desks = G and G:FindFirstChild("Desks")
        if desks then
            for _, d in ipairs(desks:GetChildren()) do
                local npc = d:FindFirstChild("NPC")
                if npc then
                    table.insert(ignore, npc)
                end
            end
        end
        params.FilterDescendantsInstances = ignore
        return params
    end

    local function floorAt(x, z, params)
        local hit = workspace:Raycast(Vector3.new(x, (floorRef or 44) + 6, z), Vector3.new(0, -12, 0), params)
        return hit and hit.Position or nil
    end

    -- the body of the character (about 1.8 wide) moved from one waypoint to the next: any solid hit means a desk or chair is in the way
    local function blockedBetween(params, a, b)
        local d = b - a
        if d.Magnitude < 0.05 then
            return false
        end
        local ok, hit = pcall(function()
            return workspace:Blockcast(CFrame.new(a + Vector3.new(0, 1.8, 0)), Vector3.new(3, 2.6, 3), d, params)
        end)
        return not ok or (hit ~= nil and hit.Instance.CanCollide)
    end

    -- a path is only used when it is flat, jump free, inside the room and nothing solid is between two waypoints
    local function pathGood(wps, params)
        if #wps == 0 then
            return false
        end
        for i, wp in ipairs(wps) do
            if wp.Action == Enum.PathWaypointAction.Jump or not inRoom(wp.Position) then
                return false
            end
            if i > 1 and floorRef and math.abs(wp.Position.Y - floorRef) > 0.9 then
                return false
            end
            if i > 1 and blockedBetween(params, wps[i - 1].Position, wp.Position) then
                return false
            end
        end
        return true
    end

    local function planPath(from, target)
        local params = castParams()
        for _, cfg in ipairs(AGENTS) do
            local path = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                path:ComputeAsync(from, target)
            end)
            if ok and path.Status == Enum.PathStatus.Success then
                local wps = path:GetWaypoints()
                if pathGood(wps, params) then
                    return wps
                end
            end
            task.wait(0.05)
        end
    end

    -- free floor points in the aisles between the desk rows and columns: a path that is blocked directly is tried through one of them
    local function buildHubs(desks)
        local xs, zs, seenX, seenZ = {}, {}, {}, {}
        for _, d in ipairs(desks:GetChildren()) do
            local o = d:FindFirstChild("Origin")
            if o then
                local x, z = math.floor(o.Position.X + 0.5), math.floor(o.Position.Z + 0.5)
                if not seenX[x] then
                    seenX[x] = true
                    table.insert(xs, o.Position.X)
                end
                if not seenZ[z] then
                    seenZ[z] = true
                    table.insert(zs, o.Position.Z)
                end
            end
        end
        table.sort(xs)
        table.sort(zs)
        local hx, hz = { xs[1] - 4.75 }, { zs[1] - 4.5 }
        for i = 1, #xs - 1 do
            table.insert(hx, (xs[i] + xs[i + 1]) / 2)
        end
        for i = 1, #zs - 1 do
            table.insert(hz, (zs[i] + zs[i + 1]) / 2)
        end
        table.insert(hx, xs[#xs] + 4.75)
        table.insert(hz, zs[#zs] + 4.5)
        local params = castParams()
        local hubs = {}
        for _, x in ipairs(hx) do
            for _, z in ipairs(hz) do
                local p = floorAt(x, z, params)
                if p and math.abs(p.Y - floorRef) <= 0.9 and inRoom(p) then
                    table.insert(hubs, p)
                end
            end
        end
        return hubs
    end

    local hubs

    local function viaHub(from, target)
        if not hubs then
            return nil
        end
        local list = {}
        for _, h in ipairs(hubs) do
            table.insert(list, { h = h, s = fd(from, h) + fd(h, target) })
        end
        table.sort(list, function(a, b)
            return a.s < b.s
        end)
        for i = 1, math.min(#list, 6) do
            local w1 = planPath(from, list[i].h)
            if w1 then
                local w2 = planPath(list[i].h, target)
                if w2 then
                    return w1, w2
                end
            end
        end
    end

    local elevated

    local function followPath(wps, abort)
        local _, hum, root = getChar()
        if not hum then
            return "stopped"
        end
        for i, wp in ipairs(wps) do
            if not alive() or (abort and abort()) then
                return "stopped"
            end
            if i > 1 then
                hum:MoveTo(wp.Position)
                local t0 = os.clock()
                local ref, refT = root.Position, t0
                while alive() and os.clock() - t0 < 4 do
                    if fd(root.Position, wp.Position) <= 1.5 then
                        break
                    end
                    if abort and abort() then
                        return "stopped"
                    end
                    -- never on or against furniture: climbing or standing higher than the floor means stop at once
                    if elevated() then
                        hum:MoveTo(root.Position)
                        return "blocked"
                    end
                    if os.clock() - refT > 0.8 then
                        if fd(root.Position, ref) < 0.5 then
                            return "blocked"
                        end
                        ref, refT = root.Position, os.clock()
                    end
                    RunService.Heartbeat:Wait()
                end
            end
        end
        progress()
        return "done"
    end

    local function attached()
        local ok, weld = pcall(function()
            return JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
        end)
        return ok and weld ~= nil
    end

    -- on or against furniture: climbing, or standing higher than the floor allows (the board holds the character higher on purpose)
    function elevated()
        local _, hum, root = getChar()
        if not (hum and root and floorRef) or attached() then
            return false
        end
        return hum:GetState() == Enum.HumanoidStateType.Climbing or root.Position.Y > floorRef + 3.6
    end

    -- off the furniture by walking (never jumping) to the nearest aisle point; the character drops back to the floor
    local function getDown()
        local _, hum, root = getChar()
        if not (hum and root) then
            return
        end
        setStatus("Getting down from the furniture")
        hum:MoveTo(root.Position)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 0.4 and elevated() do
            task.wait(0.05)
        end
        for _ = 1, 4 do
            if not (alive() and elevated()) then
                break
            end
            local best, bd
            for _, h in ipairs(hubs or {}) do
                local d = fd(root.Position, h)
                if not bd or d < bd then
                    best, bd = h, d
                end
            end
            if best then
                hum:MoveTo(best)
            end
            local t1 = os.clock()
            while alive() and os.clock() - t1 < 1.5 and elevated() do
                task.wait(0.05)
            end
        end
        hum:MoveTo(root.Position)
        progress()
    end

    local function walkTo(target, abort, first)
        for _ = 1, 3 do
            local _, hum, root = getChar()
            if not hum then
                return false
            end
            if fd(root.Position, target) < 1.2 then
                return true
            end
            local wps = first or planPath(root.Position, target)
            first = nil
            local second
            if not wps then
                wps, second = viaHub(root.Position, target)
            end
            if not wps then
                return false, "no path"
            end
            local r = followPath(wps, abort)
            if r == "done" and second then
                r = followPath(second, abort)
            end
            if r == "stopped" then
                return false, "stopped"
            end
            if r == "done" and fd(root.Position, target) < 3 then
                return true
            end
        end
        return false
    end

    -- a free floor spot near `center`, reachable by a clean path, nearest ring first
    local function standNear(center, radii)
        local _, _, root = getChar()
        if not root then
            return nil
        end
        local params = castParams()
        local overlap = OverlapParams.new()
        overlap.FilterType = Enum.RaycastFilterType.Exclude
        overlap.FilterDescendantsInstances = params.FilterDescendantsInstances
        local cands = {}
        for _, r in ipairs(radii) do
            for k = 0, 11 do
                local a = k * math.pi / 6
                local p = floorAt(center.X + math.cos(a) * r, center.Z + math.sin(a) * r, params)
                if p and (not floorRef or math.abs(p.Y - floorRef) <= 0.9) and inRoom(p) then
                    local blocked = false
                    for _, part in ipairs(workspace:GetPartBoundsInBox(CFrame.new(p + Vector3.new(0, 2.9, 0)), Vector3.new(4.4, 4.4, 4.4), overlap)) do
                        if part.CanCollide then
                            blocked = true
                            break
                        end
                    end
                    if not blocked then
                        table.insert(cands, { p = p, s = r * 1.5 + fd(root.Position, p) * 0.3 })
                    end
                end
            end
        end
        table.sort(cands, function(x, y)
            return x.s < y.s
        end)
        for i = 1, math.min(#cands, 8) do
            local wps = planPath(root.Position, cands[i].p)
            if wps then
                return cands[i].p, wps
            end
        end
        -- no clean direct path: the walk will go through an aisle point
        return cands[1] and cands[1].p or nil
    end

    local function callByText(obj, wanted)
        local reg = getInteractRegistry()
        local entry = reg and obj and reg[obj]
        local gens = entry and entry[1]
        if type(gens) ~= "table" then
            return false
        end
        for _, gen in ipairs(gens) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text and type(cb) == "function" and (not wanted or text == wanted) then
                    if not cleanSafe(cb) then
                        unsafe()
                        return false
                    end
                    pcall(cb)
                    return true, text
                end
            end
        end
        return false
    end

    local function hasHallPass()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e ~= nil and tostring(e) == "Hall Pass"
    end

    local function dropHallPass()
        if hasHallPass() then
            pcall(function()
                JobHandler.Shared.EquipmentService:UnequipItem(LocalPlayer, "Hall Pass")
            end)
        end
    end

    -- the board game is solved the same way the cook's line game is: after a short, human time its own callback is called
    local function installHook()
        if hooked then
            return true
        end
        local ok, LF = pcall(function()
            return require(PlayerModules:WaitForChild("_UI", 5):WaitForChild("MinigameHandler", 5):WaitForChild("LineFollow", 5))
        end)
        if not (ok and LF and type(LF.LaunchGameShapes) == "function") then
            return false
        end
        shapesModule, origShapes = LF, LF.LaunchGameShapes
        hooked = true
        LF.LaunchGameShapes = function(self, cb, ...)
            local res = table.pack(origShapes(self, cb, ...))
            task.delay(2.4 + math.random() * 1.2, function()
                if hooked and farming and LF:IsRunning() then
                    pcall(cb)
                    pcall(function()
                        LF:Cleanup()
                    end)
                end
            end)
            return table.unpack(res, 1, res.n)
        end
        return true
    end

    local function removeHook()
        if not hooked then
            return
        end
        hooked = false
        pcall(function()
            shapesModule.LaunchGameShapes = origShapes
        end)
    end

    local function taskOf(desk)
        return desk:GetAttribute("TaskID")
    end

    local function npcPos(desk)
        local npc = desk:FindFirstChild("NPC")
        local pp = npc and npc.PrimaryPart
        return pp and pp.Position or desk:GetPivot().Position
    end

    local function goNear(center, radii, abort)
        local spot, wps = standNear(center, radii)
        if not spot then
            return false, "no clear spot"
        end
        return walkTo(spot, abort, wps)
    end

    local function numberOf(desk)
        return tostring(desk:GetAttribute("ID") or "?")
    end

    local function doDiscipline(desk, G)
        local want = TASK.DISCIPLINE
        local function gone()
            return taskOf(desk) ~= want
        end
        setStatus("Walking to student " .. numberOf(desk) .. " (messing around)")
        local ok = goNear(npcPos(desk), { 4.5, 5.5 }, gone)
        if gone() then
            return true
        end
        if not ok then
            return false, "no path"
        end
        setStatus("Scolding student " .. numberOf(desk))
        if not callByText(desk, "I_Scold") then
            return false, "scold not available"
        end
        return waitUntil(function()
            return taskOf(desk) == -1
        end, 4)
    end

    local function doHallPass(desk, G)
        local want = TASK.HALL_PASS
        local function gone()
            return taskOf(desk) ~= want
        end
        if not hasHallPass() then
            local best, bd
            local _, _, root = getChar()
            for _, st in ipairs(G["Hall Pass Stations"]:GetChildren()) do
                local d = root and (st:GetPivot().Position - root.Position).Magnitude or 0
                if not bd or d < bd then
                    best, bd = st, d
                end
            end
            if not best then
                return false, "no hall pass station"
            end
            setStatus("Getting a hall pass")
            local ok = goNear(best:GetPivot().Position, { 3, 4.5, 6 }, gone)
            if gone() then
                return true
            end
            if not ok then
                return false, "no path to the hall pass station"
            end
            local got = false
            for _ = 1, 2 do
                if callByText(best, "I_Take") and waitUntil(hasHallPass, 2.5) then
                    got = true
                    break
                end
            end
            if not got then
                return false, "no hall pass received"
            end
            progress()
        end
        setStatus("Bringing the hall pass to student " .. numberOf(desk))
        local ok = goNear(npcPos(desk), { 4.5, 5.5 }, gone)
        if gone() then
            return true
        end
        if not ok then
            return false, "no path"
        end
        setStatus("Giving the hall pass to student " .. numberOf(desk))
        if not callByText(desk, "I_Give") then
            return false, "give not available"
        end
        return waitUntil(function()
            return taskOf(desk) == -1
        end, 4)
    end

    local function doLecture(desk, G)
        local want = TASK.LECTURE
        local function gone()
            return taskOf(desk) ~= want
        end
        local board = G:FindFirstChild("Board")
        if not board then
            return false, "no board"
        end
        setStatus("Walking to student " .. numberOf(desk) .. " (confused)")
        local ok = goNear(npcPos(desk), { 4.5, 5.5 }, gone)
        if gone() then
            return true
        end
        if not ok then
            return false, "no path"
        end
        -- the game starts the lecture itself once the student is close and then offers the board
        local reg = getInteractRegistry()
        if not waitUntil(function()
            return gone() or (reg and reg[board] ~= nil)
        end, 6) then
            return false, "the student did not start the lecture"
        end
        if gone() then
            return true
        end
        setStatus("Walking to the board")
        local ok2 = goNear(board:GetPivot().Position, { 4, 5.5, 7 }, gone)
        if gone() then
            return true
        end
        if not ok2 then
            return false, "no path to the board"
        end
        setStatus("Using the board for student " .. numberOf(desk))
        if not callByText(board, "B_Interact") then
            return false, "board not available"
        end
        return waitUntil(function()
            return gone()
        end, 20) and taskOf(desk) == -1
    end

    -- a request the game has no known handler for: whatever interaction the desk offers is used, otherwise it is reported
    local function doUnknown(desk, G)
        local t = taskOf(desk)
        setStatus("Checking an unknown request (" .. tostring(t) .. ") at student " .. numberOf(desk))
        warnOnce("unknown" .. tostring(t), "unknown task id " .. tostring(t) .. " at desk " .. numberOf(desk))
        goNear(npcPos(desk), { 4.5, 5.5 }, function()
            return taskOf(desk) ~= t
        end)
        if taskOf(desk) ~= t then
            return true
        end
        if callByText(desk, nil) then
            return waitUntil(function()
                return taskOf(desk) ~= t
            end, 4)
        end
        return false, "no interaction for task " .. tostring(t)
    end

    function T.step()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(TEACHER_ID) then
            setStatus("Start the Teacher - High School job first")
            task.wait(1)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        if autoJumpWas == nil then
            autoJumpWas = hum.AutoJumpEnabled
        end
        hum.AutoJumpEnabled = false
        local G = gameplay()
        local desks = G and G:FindFirstChild("Desks")
        if not (desks and G:FindFirstChild("Hall Pass Stations")) then
            setStatus("Waiting for the classroom")
            task.wait(1)
            return
        end
        if not installHook() then
            setStatus("Waiting for the board game")
            task.wait(1)
            return
        end
        if not floorRef then
            local first = desks:GetChildren()[1]
            local o = first and first:FindFirstChild("Origin")
            if o then
                local p = floorAt(o.Position.X + 4.7, o.Position.Z, castParams())
                floorRef = p and p.Y or o.Position.Y + 0.3
            end
            if not floorRef then
                task.wait(1)
                return
            end
        end
        if not hubs then
            hubs = buildHubs(desks)
        end
        if elevated() then
            getDown()
            return
        end
        if os.clock() - lastProgress > 60 then
            setStatus("Stuck, resetting")
            dropHallPass()
            table.clear(badUntil)
            table.clear(seenAt)
            floorRef = nil
            hubs = nil
            progress()
            task.wait(1)
            return
        end
        local now = os.clock()
        local list = {}
        for _, desk in ipairs(desks:GetChildren()) do
            local t = taskOf(desk)
            if type(t) == "number" and t > 0 then
                seenAt[desk] = seenAt[desk] or now
                if not (badUntil[desk] and badUntil[desk] > now) then
                    table.insert(list, { desk = desk, t = seenAt[desk], d = (npcPos(desk) - root.Position).Magnitude })
                end
            else
                seenAt[desk] = nil
            end
        end
        if #list == 0 then
            setStatus("Waiting for students")
            progress()
            task.wait(0.3)
            return
        end
        -- the request that has been waiting longest first
        table.sort(list, function(a, b)
            if a.t ~= b.t then
                return a.t < b.t
            end
            return a.d < b.d
        end)
        local desk = list[1].desk
        local t = taskOf(desk)
        local ok, why
        if t == TASK.DISCIPLINE then
            ok, why = doDiscipline(desk, G)
        elseif t == TASK.HALL_PASS then
            ok, why = doHallPass(desk, G)
        elseif t == TASK.LECTURE then
            ok, why = doLecture(desk, G)
        else
            ok, why = doUnknown(desk, G)
        end
        if alive() then
            if ok then
                progress()
                seenAt[desk] = nil
                pause(0.1, 0.3)
            else
                warnOnce("fail" .. numberOf(desk), "student " .. numberOf(desk) .. ": " .. tostring(why))
                setStatus("Could not reach student " .. numberOf(desk) .. " (" .. tostring(why) .. "), trying again soon")
                badUntil[desk] = os.clock() + 3
                pause(0.5, 1)
            end
        end
    end

    function T.stop()
        removeHook()
        pcall(dropHallPass)
        if autoJumpWas ~= nil then
            local _, h0 = getChar()
            if h0 then
                h0.AutoJumpEnabled = autoJumpWas
            end
            autoJumpWas = nil
        end
        table.clear(seenAt)
        table.clear(badUntil)
        floorRef = nil
        hubs = nil
        progress()
    end

    return T
end)()

-- Others tab: Remove Build Mode Barrier. Workspace.Plots.Plot_<name>.Barrier (tag "PlotBarrier", made on this client by
-- PlotService:CreateBarrier) is taken out of the workspace (this client only) the moment it appears; off puts it back.
NC.troll = (function()
    local M = {}
    local CS = game:GetService("CollectionService")
    local PlotService = require(ReplicatedStorage.Modules.PlotService)
    local PermissionService = require(ReplicatedStorage.Modules.PermissionService)
    local on, gen = false, 0
    local selected
    local byLabel = {}
    local conns = {}
    local dropdown, statusLabel, lastStatus, toggleObj
    local kept -- { model = removed Barrier, plot = its plot }
    local addConn
    local suppress = false

    local function status(text)
        if statusLabel and text ~= lastStatus then
            lastStatus = text
            withUiIdentity(function()
                statusLabel:Set("Status: " .. text)
            end)
        end
    end

    local function plotOf(plr)
        local plots = workspace:FindFirstChild("Plots")
        return plots and plots:FindFirstChild("Plot_" .. plr.Name)
    end

    local function building(plr, plot)
        local ok, bp = pcall(function()
            return PlotService:GetBuildPlot(plr)
        end)
        return ok and plot ~= nil and bp == plot
    end

    -- the tag fires while the Barrier is still being parented (it can't be removed yet, and its Main box pushes a character
    -- inside it down through the floor), so its solid parts are made non-solid at once and solid again when put back
    local solid = setmetatable({}, { __mode = "k" })
    local safe -- { cf = root CFrame the moment a barrier appeared around this character, t = when }

    local function soften(b)
        for _, p in ipairs(b:GetDescendants()) do
            if p:IsA("BasePart") and p.CanCollide then
                solid[p] = true
                p.CanCollide = false
            end
        end
    end

    local function harden(b)
        for _, p in ipairs(b:GetDescendants()) do
            if p:IsA("BasePart") and solid[p] then
                solid[p] = nil
                p.CanCollide = true
            end
        end
    end

    -- out of the workspace, kept to be put back
    local function park(b)
        pcall(soften, b)
        if kept and kept.model ~= b then
            pcall(function()
                kept.model:Destroy() -- an older one: the game replaced it
            end)
        end
        kept = { model = b, plot = b.Parent }
        b.Parent = nil
    end

    local function insideBox(model)
        local main = model:FindFirstChild("Main")
        local _, _, root = getChar()
        if not (main and root) then
            return false
        end
        local rel = main.CFrame:PointToObjectSpace(root.Position)
        return math.abs(rel.X) < main.Size.X / 2 + 3 and math.abs(rel.Z) < main.Size.Z / 2 + 3
    end

    -- the kept barrier goes back to its plot (only while that player is still building, and only once this character
    -- is outside it: put back around the character it would push it under the ground)
    local function restore(myGen)
        local k = kept
        if not k then
            return
        end
        task.spawn(function()
            while running and kept == k and not on and gen == myGen do
                local owner = k.plot and k.plot.Parent and Players:FindFirstChild((k.plot.Name:gsub("^Plot_", "")))
                if not (owner and building(owner, k.plot)) or k.plot:FindFirstChild("Barrier") then
                    pcall(function()
                        k.model:Destroy()
                    end)
                    kept = nil
                    return
                end
                if not insideBox(k.model) then
                    pcall(harden, k.model)
                    k.model.Parent = k.plot
                    kept = nil
                    status("Idle (barrier put back)")
                    return
                end
                status("Barrier comes back once you are out of the plot")
                task.wait(0.3)
            end
        end)
    end

    local function setToggle(v)
        if toggleObj then
            suppress = true
            withUiIdentity(function()
                toggleObj:Set(v)
            end)
            suppress = false
        end
    end


    -- [BETA]: Avoid Teleport. The server moves a player without build permission to the plot spawn (AttachService:MovePlayer)
    -- and sends a "MoveTo" event. While on: a jump from the plot onto its spawn spot is undone in the same frame, and that
    -- MoveTo is dropped from DataService's event list (every other MoveTo goes to the game's handler). Off restores both.
    local avoid = { count = 0 }
    local avoidLabel

    local function avoidStatus(text)
        if avoidLabel and text ~= avoid.lastText then
            avoid.lastText = text
            task.spawn(withUiIdentity, function()
                avoidLabel:Set("Avoid Teleport: " .. text)
            end)
        end
    end

    -- nothing here may yield (PlotService:GetPlotSpawn waits up to 30 s on a plot that is not streamed in), so the
    -- spawn spot is worked out from the plot's own parts: House.FrontObjects.AttachPos (the game's "Spawn" front
    -- object) * (0, 5, 6), and "on the plot" is a point inside the plot's Ground part (250 x 250)
    local function avoidInside(ground, position)
        local rel = ground.CFrame:PointToObjectSpace(position)
        return math.abs(rel.X) < ground.Size.X / 2 and math.abs(rel.Z) < ground.Size.Z / 2
    end

    local function avoidPlotAt(position)
        local plots = workspace:FindFirstChild("Plots")
        for _, plot in ipairs(plots and plots:GetChildren() or {}) do
            if plot.Name ~= "Plot_" .. LocalPlayer.Name then
                local house = plot:FindFirstChild("House")
                local front = house and house:FindFirstChild("FrontObjects")
                local ap = front and front:FindFirstChild("AttachPos")
                local ground = plot:FindFirstChild("Ground")
                if ap and ap:IsA("BasePart") and ground and ground:IsA("BasePart") and avoidInside(ground, position) then
                    return plot, ground, ap
                end
            end
        end
    end

    local function avoidFrame()
        local _, _, root = getChar()
        if not root then
            avoid.at = nil
            return
        end
        local now = os.clock()
        local p = root.Position
        local l = avoid.at
        local j = avoid.jump
        -- the jump itself: from the plot straight onto its spawn spot between two frames
        if not j and l and now - l.t < 0.5 and l.ap.Parent then
            local sp = (l.ap.CFrame * CFrame.new(0, 5, 6)).Position
            if Vector3.new(p.X - sp.X, 0, p.Z - sp.Z).Magnitude < 3 and math.abs(p.Y - sp.Y) < 8
                and (p - l.cf.Position).Magnitude > 6 then
                j = { plot = l.plot, ap = l.ap, cf = l.cf, vel = l.vel, t = now }
                avoid.jump = j
            end
        end
        -- it is undone whatever the reason. Found live: the owner's "Kick Out" (InteractionData: IsOnPlot ->
        -- AttachService:MovePlayer(player, PlotSpawn * CFrame.new(0, 0, 6))) is the very same move with no build mode
        -- and no block behind it, and on going into build mode the move arrives a few frames before
        -- PlotService:GetBuildPlot says so here - so no reason is asked for: a jump from the plot straight onto its
        -- spawn spot between two frames is only ever this move
        if j then
            avoid.jump = nil
            root.CFrame = j.cf
            root.AssemblyLinearVelocity = j.vel
            if l then
                l.t = now
            end
            avoid.count += 1
            avoidStatus("On (" .. avoid.count .. " teleports stopped)")
            return
        end
        if now - (avoid.scanAt or 0) > 0.25 then
            avoid.scanAt = now
            avoid.plot, avoid.ground, avoid.ap = avoidPlotAt(p)
        end
        -- (a drop of more than 4 studs since the last frame is not walking: a push through the plot's floor is never
        -- remembered as the place to be put back to)
        if avoid.plot and avoid.ground.Parent and avoidInside(avoid.ground, p)
            and not (l and now - l.t < 0.5 and p.Y < l.cf.Position.Y - 4) then
            l = l or {}
            l.plot, l.ap, l.cf, l.vel, l.t = avoid.plot, avoid.ap, root.CFrame, root.AssemblyLinearVelocity, now
            avoid.at = l
        end
    end

    -- the "MoveTo" that goes with that move: the spawn spot of the plot this character was on a moment ago
    local function avoidSkip(a)
        local pos = type(a) == "table" and a.Pos
        local l = avoid.at
        if typeof(pos) ~= "CFrame" or not (l and os.clock() - l.t < 1.5 and l.ap.Parent) then
            return false
        end
        return ((l.ap.CFrame * CFrame.new(0, 5, 6)).Position - pos.Position).Magnitude < 8
    end

    function M.avoidSet(v)
        if not v then
            if avoid.list and avoid.wrap then
                for i, f in ipairs(avoid.list) do
                    if f == avoid.wrap then
                        avoid.list[i] = avoid.orig
                    end
                end
            end
            avoid.list, avoid.orig, avoid.wrap = nil, nil, nil
            for _, c in ipairs(avoid.conns or {}) do
                c:Disconnect()
            end
            avoid.conns, avoid.at, avoid.plot, avoid.ground, avoid.ap = nil, nil, nil, nil, nil
            avoid.jump = nil
            avoidStatus("Idle")
            return true
        end
        if avoid.wrap then
            return true
        end
        local reg
        for _, u in pairs(debug.getupvalues(net.HookEvent)) do
            if type(u) == "table" and type(rawget(u, "MoveTo")) == "table" then
                reg = u
            end
        end
        local list = reg and reg.MoveTo
        for i, f in ipairs(list or {}) do
            local ok, src = pcall(debug.info, f, "s")
            if type(f) == "function" and not isexecutorclosure(f) and ok and tostring(src):find("CharacterHandler") then
                avoid.list, avoid.orig = list, f
                avoid.wrap = function(a, ...)
                    if avoid.wrap and avoidSkip(a) then
                        return
                    end
                    return f(a, ...)
                end
                list[i] = avoid.wrap
                -- PreRender as well as Heartbeat: the jump is undone before the frame it arrived in is drawn
                avoid.conns = {
                    RunService.Heartbeat:Connect(avoidFrame),
                    RunService.PreRender:Connect(avoidFrame),
                }
                avoidStatus("On (" .. avoid.count .. " teleports stopped)")
                return true
            end
        end
        avoidStatus("The game's MoveTo handler was not found")
        return false
    end

    -- Auto Unblock. A block gives the plot Workspace.Plots.Plot_<owner>.BlockPart (tag "PlotBarrier", same Main part as the
    -- build barrier, made on this client). While on it is taken out the frame its tag is added; off puts back the ones whose
    -- block still stands.
    local unblock = { on = false, gen = 0, kept = {}, count = 0 }
    local unblockLabel

    function M.blockedOn(owner)
        local ok, r = pcall(function()
            return PermissionService:PlayerIsBlocked(LocalPlayer, owner)
        end)
        return ok and r == true
    end

    local function unblockStatus(text)
        if unblockLabel and text ~= unblock.lastText then
            unblock.lastText = text
            task.spawn(withUiIdentity, function()
                unblockLabel:Set("Auto Unblock: " .. text)
            end)
        end
    end

    local function unblockOwner(plot)
        local plots = workspace:FindFirstChild("Plots")
        return plots ~= nil and plot.Parent == plots and Players:FindFirstChild((plot.Name:gsub("^Plot_", ""))) or nil
    end

    local function unblockIs(b)
        local plots = workspace:FindFirstChild("Plots")
        return b.Name == "BlockPart" and b:IsA("Model") and b.Parent ~= nil and plots ~= nil and b.Parent.Parent == plots
    end

    local function unblockPark(b)
        local plot = b.Parent
        local old = unblock.kept[plot]
        if old and old ~= b then
            pcall(function()
                old:Destroy() -- an older one: the game made a new one
            end)
        end
        unblock.kept[plot] = b
        b.Parent = nil
        unblock.count += 1
    end

    function M.unblockSet(v)
        unblock.gen += 1
        local myGen = unblock.gen
        if unblock.conn then
            unblock.conn:Disconnect()
            unblock.conn = nil
        end
        unblock.on = v and true or false
        if v then
            unblock.conn = CS:GetInstanceAddedSignal("PlotBarrier"):Connect(function(b)
                if unblock.on and unblock.gen == myGen and unblockIs(b) then
                    pcall(unblockPark, b)
                end
            end)
            task.spawn(function()
                while running and unblock.on and unblock.gen == myGen do
                    for _, b in ipairs(CS:GetTagged("PlotBarrier")) do
                        if unblockIs(b) then
                            pcall(unblockPark, b)
                        end
                    end
                    local n = 0
                    for plot, b in pairs(unblock.kept) do
                        local owner = unblockOwner(plot)
                        if owner and M.blockedOn(owner) then
                            n += 1
                        else
                            unblock.kept[plot] = nil -- not blocked any more: the game has no barrier there either
                            pcall(function()
                                b:Destroy()
                            end)
                        end
                    end
                    unblockStatus(n > 0 and ("Blocked barrier removed on " .. n .. (n == 1 and " plot" or " plots"))
                        or "On (waiting for a Blocked barrier)")
                    task.wait(0.1)
                end
            end)
            return
        end
        -- off: every kept barrier goes back to its plot while the block still stands (once this character is outside
        -- it, like the build barrier: put back around the character it would push it under the ground)
        for plot, b in pairs(unblock.kept) do
            unblock.kept[plot] = nil
            task.spawn(function()
                while unblock.gen == myGen do
                    local owner = unblockOwner(plot)
                    if not (owner and M.blockedOn(owner)) or plot:FindFirstChild("BlockPart") then
                        pcall(function()
                            b:Destroy()
                        end)
                        return
                    end
                    if not running or not insideBox(b) then
                        b.Parent = plot
                        return
                    end
                    task.wait(0.3)
                end
                -- turned on again before it was back: kept again
                if unblock.on and not unblock.kept[plot] and not plot:FindFirstChild("BlockPart") then
                    unblock.kept[plot] = b
                else
                    pcall(function()
                        b:Destroy()
                    end)
                end
            end)
        end
        unblockStatus("Idle")
    end

    -- only players who own a plot in this server (a build barrier is always on a plot), never the one leaving right now
    local function labels(leaving)
        table.clear(byLabel)
        local out = {}
        local plots = workspace:FindFirstChild("Plots")
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= leaving and plots and plots:FindFirstChild("Plot_" .. plr.Name) then
                local l = plr.DisplayName .. " (@" .. plr.Name .. ")"
                byLabel[l] = plr
                table.insert(out, l)
            end
        end
        table.sort(out, function(a, b)
            return a:lower() < b:lower()
        end)
        return out
    end

    -- the list again; the picked player stays picked while still listed, else the pick is cleared (shown and kept)
    local function refresh(leaving)
        local keep = selected
        local list = labels(leaving)
        if dropdown then
            withUiIdentity(function()
                dropdown:Refresh(list)
                local label
                for l, plr in pairs(byLabel) do
                    if plr == keep then
                        label = l
                    end
                end
                if label then
                    dropdown:Set({ label })
                else
                    selected = nil
                    dropdown:Set({})
                end
            end)
        end
    end

    function M.stop(text)
        on = false
        gen += 1
        if addConn then
            addConn:Disconnect()
            addConn = nil
        end
        status(text or "Idle")
        safe = nil
        for _, b in ipairs(CS:GetTagged("PlotBarrier")) do
            if b.Name == "Barrier" then
                pcall(harden, b) -- (one made non-solid that is still standing is solid again)
            end
        end
        restore(gen)
    end

    function M.start()
        if on then
            return
        end
        local plr = selected
        local plot = plr and plr.Parent == Players and plotOf(plr)
        if not plot then
            status("Select a player first")
            setToggle(false)
            return
        end
        on = true
        gen += 1
        local myGen = gen
        -- a barrier is taken away in the same frame it is added (the server sends a new one now and then, and a new
        -- one every time the player goes into build mode again: the toggle stays on and waits for that)
        addConn = CS:GetInstanceAddedSignal("PlotBarrier"):Connect(function(b)
            if on and gen == myGen and b.Name == "Barrier" and b.Parent == plot then
                local _, _, root = getChar()
                if root and insideBox(b) then
                    safe = { cf = root.CFrame, t = os.clock() } -- (before any push: this runs as it is added)
                end
                -- non-solid first (inside park), and if it cannot be taken out while it is being parented, right after
                if not pcall(park, b) then
                    task.defer(function()
                        if on and gen == myGen and b.Parent == plot then
                            pcall(park, b)
                        end
                    end)
                end
            end
        end)
        local b = plot:FindFirstChild("Barrier")
        if b and CS:HasTag(b, "PlotBarrier") and building(plr, plot) then
            pcall(park, b)
        end
        task.spawn(function()
            local idleSince
            while running and on and gen == myGen do
                if selected ~= plr or plr.Parent ~= Players then
                    M.stop("Idle")
                    setToggle(false)
                    return
                end
                -- emergency only: a barrier appeared around this character a moment ago and it is now well under
                -- where it stood (pushed through the floor - nothing to walk back up on under a plot): put back
                -- exactly where it stood
                local _, _, root = getChar()
                if safe and os.clock() - safe.t > 3 then
                    safe = nil
                end
                if safe and root then
                    local p, s = root.Position, safe.cf.Position
                    if p.Y < s.Y - 5 and Vector3.new(p.X - s.X, 0, p.Z - s.Z).Magnitude < 8 then
                        root.CFrame = safe.cf
                        root.AssemblyLinearVelocity = Vector3.zero
                        safe = nil
                    end
                end
                if building(plr, plot) then
                    idleSince = nil
                    local b2 = plot:FindFirstChild("Barrier")
                    if b2 and CS:HasTag(b2, "PlotBarrier") then
                        pcall(park, b2)
                    end
                    status("Barrier removed for " .. plr.DisplayName)
                else
                    -- out of build mode: stays on, the game removes its barrier itself, so the kept one is dropped
                    idleSince = idleSince or os.clock()
                    if kept and kept.plot == plot and os.clock() - idleSince > 1 then
                        local k = kept
                        kept = nil
                        pcall(function()
                            k.model:Destroy()
                        end)
                    end
                    status("Waiting for " .. plr.DisplayName .. " to enter build mode")
                end
                task.wait(0.2)
            end
        end)
    end

    function M.shutdown()
        M.stop()
        pcall(M.avoidSet, false)
        pcall(M.unblockSet, false)
        if M.autoDoorsOff then
            pcall(M.autoDoorsOff) -- (the automatic doors: our prompt, its loop and the doors' prompt back)
        end
        for _, c in ipairs(conns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        table.clear(conns)
    end

    function M.buildUI(tab)
        tab:CreateSection("Build Mode Barrier")
        dropdown = tab:CreateDropdown({
            Name = "Player",
            Options = labels(),
            CurrentOption = {},
            MultipleOptions = false,
            Flag = "LFJ_TrollPlayer",
            Callback = function(option)
                local l = type(option) == "table" and option[1] or option
                selected = l and byLabel[l] or nil
            end,
        })
        NC.playerDropdownIcons("Others", "Player", function(label)
            local plr = byLabel[label]
            return plr and NC.headshot(plr.UserId) or nil
        end)
        toggleObj = tab:CreateToggle({
            Name = "Remove Build Mode Barrier",
            CurrentValue = false,
            Flag = "LFJ_TrollBarrier",
            Callback = function(v)
                if suppress then
                    return
                end
                if v then
                    M.start()
                elseif on then
                    M.stop()
                end
            end,
        })
        tab:CreateToggle({
            Name = "Auto Unblock",
            CurrentValue = false,
            Flag = "LFJ_TrollAutoUnblock",
            Callback = function(v)
                M.unblockSet(v)
            end,
        })
        local avoidToggle
        avoidToggle = tab:CreateToggle({
            Name = "[BETA]: Avoid Teleport",
            CurrentValue = false,
            Flag = "LFJ_TrollAvoidTeleport",
            Callback = function(v)
                if not M.avoidSet(v) and v and avoidToggle then
                    task.defer(withUiIdentity, function()
                        avoidToggle:Set(false)
                    end)
                end
            end,
        })
        statusLabel = tab:CreateLabel("Status: Idle")
        unblockLabel = tab:CreateLabel("Auto Unblock: Idle")
        avoidLabel = tab:CreateLabel("Avoid Teleport: Idle")
        -- Doors / Lights control (this client only). Found live: a plot door's state is its ObjectData.IsOpen (BoolValue)
        -- and a light's is ObjectData.IsOn; the game's own I_Open / I_Close / I_TurnOn ask the server, which flips that
        -- value, and the game's PlotEffectHandler plays the door swing / switches the light whenever the value changes.
        -- So the value is changed here on this client only: the game's own animation plays, nothing is sent, nothing is
        -- moved, hidden or remade (tested without permission: the door swung open 159 degrees and back)
        local function setAll(valueName, itemType, value)
            local n = 0
            local plots = workspace:FindFirstChild("Plots")
            for _, plot in ipairs(plots and plots:GetChildren() or {}) do
                for _, od in ipairs(plot:GetDescendants()) do
                    if od.Name == "ObjectData" then
                        local v = od:FindFirstChild(valueName)
                        if v and v:IsA("BoolValue") and v.Value ~= value then
                            local ok, isType = pcall(function()
                                local it = JobHandler.Items:GetItem(od.Parent.Name)
                                return it and it:IsType(itemType)
                            end)
                            if ok and isType then
                                v.Value = value
                                n += 1
                            end
                        end
                    end
                end
            end
            return n
        end
        local doorLabel, lightLabel
        local function report(label, text)
            if label then
                withUiIdentity(function()
                    label:Set(text)
                end)
            end
        end
        tab:CreateSection("Doors control")
        tab:CreateButton({
            Name = "Open all Doors",
            Callback = function()
                report(doorLabel, "Opened " .. setAll("IsOpen", "Doors", true) .. " doors (only you see it)")
            end,
        })
        tab:CreateButton({
            Name = "Close all Doors",
            Callback = function()
                report(doorLabel, "Closed " .. setAll("IsOpen", "Doors", false) .. " doors (only you see it)")
            end,
        })
        doorLabel = tab:CreateLabel("Doors: client sided, only you see it")
        tab:CreateSection("Lights control")
        tab:CreateButton({
            Name = "Turn On all Lights",
            Callback = function()
                report(lightLabel, "Turned on " .. setAll("IsOn", "Lighting", true) .. " lights (only you see it)")
            end,
        })
        tab:CreateButton({
            Name = "Turn Off all Lights",
            Callback = function()
                report(lightLabel, "Turned off " .. setAll("IsOn", "Lighting", false) .. " lights (only you see it)")
            end,
        })
        lightLabel = tab:CreateLabel("Lights: client sided, only you see it")

        -- Automatic Door & Light control: our own prompt shaped like the game's InteractIndicator (TweenSize 36 / 1, Out Quad
        -- 0.05 s, key E / tap); the game's prompt is left out with OverrideInteractRadius = -1 (this client only)
        tab:CreateSection("[CLIENTSIDED] Automatic door and light control")
        local UserInputService = game:GetService("UserInputService")
        local A = { sel = {}, byLabel = {}, attr = {}, doors = {}, conns = {}, on = false, gen = 0 }
        local AUTO_DD = "Players"
        local autoDD, autoStatus, autoLast
        local function autoSetStatus(text)
            if autoStatus and text ~= autoLast then
                autoLast = text
                withUiIdentity(function()
                    autoStatus:Set("Status: " .. text)
                end)
            end
        end
        local function autoLabels()
            table.clear(A.byLabel)
            local out = {}
            local plots = workspace:FindFirstChild("Plots")
            for _, plr in ipairs(Players:GetPlayers()) do
                -- only players who own a plot in this server (their doors and lights are on it)
                if plots and plots:FindFirstChild("Plot_" .. plr.Name) then
                    local l = plr.DisplayName .. " (@" .. plr.Name .. ")"
                    A.byLabel[l] = plr
                    table.insert(out, l)
                end
            end
            table.sort(out, function(a, b)
                return a:lower() < b:lower()
            end)
            return out
        end
        -- each player row gets the player's profile picture (like the roommate player list)
        local function autoDecorate()
            pcall(function()
                local rf = (gethui and gethui() or game:GetService("CoreGui")):FindFirstChild("Rayfield") or game:GetService("CoreGui"):FindFirstChild("Rayfield")
                -- (on this tab's page only: the Plot tab has a "Players" dropdown too)
                local page = rf.Main.Elements:FindFirstChild("Others")
                local frame = page and page:FindFirstChild(AUTO_DD)
                local list = frame and frame:FindFirstChild("List")
                for _, row in ipairs(list and list:GetChildren() or {}) do
                    local plr = row:IsA("Frame") and A.byLabel[row.Name]
                    local title = row:FindFirstChild("Title")
                    if plr and title and not row:FindFirstChild("RowIcon") then
                        local img = Instance.new("ImageLabel")
                        img.Name = "RowIcon"
                        img.BackgroundTransparency = 1
                        img.Image = "rbxthumb://type=AvatarHeadShot&id=" .. plr.UserId .. "&w=150&h=150"
                        img.Size = UDim2.fromOffset(26, 26)
                        img.AnchorPoint = Vector2.new(0, 0.5)
                        img.Position = UDim2.new(0, 10, 0.5, 0)
                        img.Parent = row
                        title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 34, title.Position.Y.Scale, title.Position.Y.Offset)
                        title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 34, title.Size.Y.Scale, title.Size.Y.Offset)
                    end
                end
            end)
        end
        local function autoRefresh(leaving)
            local labels = autoLabels()
            if leaving then
                for l, p in pairs(A.byLabel) do
                    if p == leaving then
                        A.byLabel[l] = nil
                        table.remove(labels, table.find(labels, l))
                    end
                end
                A.sel[leaving] = nil
            end
            local keep = {}
            for _, l in ipairs(labels) do
                if A.sel[A.byLabel[l]] then
                    table.insert(keep, l)
                end
            end
            if autoDD then
                withUiIdentity(function()
                    autoDD:Refresh(labels)
                    autoDD:Set(keep)
                end)
            end
            task.defer(autoDecorate)
        end
        autoDD = tab:CreateDropdown({
            Name = AUTO_DD,
            Options = autoLabels(),
            CurrentOption = {},
            MultipleOptions = true,
            Flag = "LFJ_TrollAutoPlayers",
            Callback = function(option)
                local opts = type(option) == "table" and option or { option }
                table.clear(A.sel)
                for _, l in ipairs(opts) do
                    local plr = A.byLabel[l]
                    if plr then
                        A.sel[plr] = true
                    end
                end
            end,
        })
        task.defer(autoDecorate)
        table.insert(conns, Players.PlayerAdded:Connect(function()
            autoRefresh()
        end))
        table.insert(conns, Players.PlayerRemoving:Connect(function(plr)
            autoRefresh(plr)
        end))

        -- our prompt: the game prompt's size, position and animation, drawn like a Rayfield element (the window's own
        -- element colours, 1 px stroke, 9 px corners, Gotham Medium) - plain frames, no images
        local function promptColors()
            local bg, stroke, text = Color3.fromRGB(35, 35, 35), Color3.fromRGB(50, 50, 50), Color3.fromRGB(240, 240, 240)
            pcall(function()
                local rf = (gethui and gethui() or game:GetService("CoreGui")):FindFirstChild("Rayfield") or game:GetService("CoreGui"):FindFirstChild("Rayfield")
                local el = rf.Main.Elements.Others:FindFirstChild("Automatic Open doors")
                bg = el.BackgroundColor3
                stroke = el:FindFirstChildOfClass("UIStroke").Color
                text = el.Title.TextColor3
            end)
            return bg, stroke, text
        end
        local function buildPrompt()
            local bg, strokeColor, textColor = promptColors()
            local sg = Instance.new("ScreenGui")
            sg.Name = "LFJ_AutoDoorPrompt"
            sg.IgnoreGuiInset = true
            sg.ResetOnSpawn = false
            local b = Instance.new("ImageButton")
            b.Name = "Prompt"
            b.Visible = false
            b.AnchorPoint = Vector2.new(0.5, 0.5)
            b.Size = UDim2.fromOffset(1, 1)
            b.BackgroundColor3 = bg
            b.BackgroundTransparency = 0
            b.AutoButtonColor = false
            b.Image = ""
            b.ZIndex = 2
            b.Parent = sg
            local corner = Instance.new("UICorner")
            corner.CornerRadius = UDim.new(0, 9)
            corner.Parent = b
            local stroke = Instance.new("UIStroke")
            stroke.Color = strokeColor
            stroke.Thickness = 1
            stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
            stroke.Parent = b
            -- the label's strip behind the key box (the game's Shadow strip: from the box's middle to past the text)
            local sh = Instance.new("Frame")
            sh.Name = "Shadow"
            sh.BackgroundColor3 = bg
            sh.BackgroundTransparency = 0
            sh.Size = UDim2.new(2.38888884, 0, 1, 0)
            sh.Position = UDim2.new(0.5, 0, 0, 0)
            sh.ZIndex = 1
            sh.Parent = b
            local c2 = corner:Clone()
            c2.Parent = sh
            local s2 = stroke:Clone()
            s2.Parent = sh
            local key = Instance.new("TextLabel")
            key.Name = "Keybind"
            key.BackgroundTransparency = 1
            key.Size = UDim2.new(1, 0, 1, 0)
            key.Text = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled and "" or "E"
            key.TextColor3 = textColor
            key.TextScaled = false
            key.TextSize = 32
            key.FontFace = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Medium)
            key.ZIndex = 3
            key.Parent = b
            local t = Instance.new("TextLabel")
            t.Name = "TextLabel"
            t.BackgroundTransparency = 1
            t.AnchorPoint = Vector2.new(0, 0.5)
            t.Size = UDim2.new(0, 2000, 0.7, 0)
            t.Position = UDim2.new(1, 7, 0.5, 0)
            t.Text = "Open"
            t.TextColor3 = textColor
            t.TextSize = 28
            t.FontFace = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Medium)
            t.TextXAlignment = Enum.TextXAlignment.Left
            t.ZIndex = 3
            t.Parent = b
            -- the strip ends a little past the text (Gotham is wider than the game's font), in box widths so the
            -- show / hide size tween shrinks it with the box
            local function fit()
                local w = t.TextBounds.X
                if w > 0 then
                    sh.Size = UDim2.new(math.max(2.38888884, (18 + 7 + w + 12) / 36), 0, 1, 0) -- (36 = the shown box)
                end
            end
            t:GetPropertyChangedSignal("TextBounds"):Connect(fit)
            pcall(function()
                if protectgui then
                    protectgui(sg)
                elseif syn and syn.protect_gui then
                    syn.protect_gui(sg)
                end
            end)
            sg.Parent = gethui and gethui() or game:GetService("CoreGui")
            return sg, b, t
        end

        -- one automatic prompt per kind (doors / lights), built the same way; a press only acts for the kind whose
        -- object is nearest when both are in range
        local autos = {}
        local function makeAuto(cfg)
            local S = { attr = {}, items = {}, conns = {}, on = false, gen = 0, dist = math.huge }
            table.insert(autos, S)
            function S.off()
                S.on = false
                S.gen += 1
                S.dist = math.huge
                for _, c in ipairs(S.conns) do
                    pcall(function()
                        c:Disconnect()
                    end)
                end
                table.clear(S.conns)
                for part, old in pairs(S.attr) do
                    pcall(function()
                        part:SetAttribute("OverrideInteractRadius", old ~= false and old or nil)
                    end)
                end
                table.clear(S.attr)
                table.clear(S.items)
                if S.gui then
                    pcall(function()
                        S.gui:Destroy()
                    end)
                    S.gui = nil
                end
            end
            function S.start()
                if S.on then
                    return
                end
                S.on = true
                S.gen += 1
                local myGen = S.gen
                local sg, btn, txt = buildPrompt()
                sg.Name = cfg.guiName
                S.gui = sg
                local current, shown = nil, false
                local function setShown(v)
                    if shown == v then
                        return
                    end
                    shown = v
                    if v then
                        btn.Visible = true
                        btn:TweenSize(UDim2.fromOffset(36, 36), Enum.EasingDirection.Out, Enum.EasingStyle.Quad, 0.05, true)
                    else
                        btn:TweenSize(UDim2.fromOffset(1, 1), Enum.EasingDirection.Out, Enum.EasingStyle.Quad, 0.05, true, function(st)
                            if st == Enum.TweenStatus.Completed and not shown then
                                btn.Visible = false
                            end
                        end)
                    end
                end
                local function press(fromKey)
                    local e = current
                    if not (shown and e and e.v.Parent) then
                        return
                    end
                    if fromKey then
                        for _, o in ipairs(autos) do
                            if o ~= S and o.on and o.dist < S.dist then
                                return -- (the other kind's object is nearer: its prompt takes the key)
                            end
                        end
                    end
                    e.v.Value = not e.v.Value -- (this client only: the game's own swing / light switch plays)
                end
                -- the objects of the selected players' plots (the game's own prompt left out for them)
                local function rescan()
                    local plots = workspace:FindFirstChild("Plots")
                    local want = {}
                    local list = {}
                    for plr in pairs(A.sel) do
                        local plot = plots and plots:FindFirstChild("Plot_" .. plr.Name)
                        for _, od in ipairs(plot and plot:GetDescendants() or {}) do
                            if od.Name == "ObjectData" then
                                local v = od:FindFirstChild(cfg.valueName)
                                local part = od.Parent
                                if v and v:IsA("BoolValue") and part:IsA("BasePart") then
                                    local ok, isType = pcall(function()
                                        local it = JobHandler.Items:GetItem(part.Name)
                                        return it and it:IsType(cfg.itemType)
                                    end)
                                    if ok and isType then
                                        local om = part:FindFirstChild("ObjectModel")
                                        local origin = om and om:FindFirstChild("Origin")
                                        want[part] = true
                                        table.insert(list, { part = part, v = v, origin = origin and origin:IsA("BasePart") and origin or part })
                                        if S.attr[part] == nil then
                                            local old = part:GetAttribute("OverrideInteractRadius")
                                            if old == nil then
                                                old = false -- (no attribute before: it is removed again)
                                            end
                                            S.attr[part] = old
                                            part:SetAttribute("OverrideInteractRadius", -1)
                                        end
                                    end
                                end
                            end
                        end
                    end
                    for part, old in pairs(S.attr) do
                        if not want[part] then
                            pcall(function()
                                part:SetAttribute("OverrideInteractRadius", old ~= false and old or nil)
                            end)
                            S.attr[part] = nil
                        end
                    end
                    S.items = list
                    local n = 0
                    for _ in pairs(A.sel) do
                        n += 1
                    end
                    cfg.status(n == 0 and "No player selected" or (#list .. " " .. cfg.noun .. " on " .. n .. " selected plot" .. (n == 1 and "" or "s")))
                end
                table.insert(S.conns, btn.Activated:Connect(function()
                    press(false)
                end))
                table.insert(S.conns, UserInputService.InputBegan:Connect(function(input, gp)
                    if not gp and input.KeyCode == Enum.KeyCode.E then
                        press(true)
                    end
                end))
                local lastScan = 0
                table.insert(S.conns, RunService.RenderStepped:Connect(function()
                    if not (running and S.on and S.gen == myGen) then
                        return
                    end
                    local now = os.clock()
                    if now - lastScan > 1 then
                        lastScan = now
                        rescan()
                    end
                    -- the game's own pick (InteractionHandler getInteractions, found live): only objects in the
                    -- character's 6 x 6 chunk and the 8 around it; each Origin in a frame with the camera's rotation at the
                    -- character + 1.5 up must be in front (Z <= 0) and score |(X, Y, Z * 0.1)| <= 6; the lowest score
                    -- of all (doors and lights together) is the one prompt shown
                    local _, _, root = getChar()
                    local cam = workspace.CurrentCamera
                    local best, bd
                    if root and cam then
                        local rp = root.Position
                        local ref = cam.CFrame - cam.CFrame.Position + rp + Vector3.new(0, 1.5, 0)
                        local cx, cz = math.floor(rp.X / 6), math.floor(rp.Z / 6)
                        for _, e in ipairs(S.items) do
                            local p = e.origin.Position
                            if math.abs(math.floor(p.X / 6) - cx) <= 1 and math.abs(math.floor(p.Z / 6) - cz) <= 1 then
                                local rel = ref:PointToObjectSpace(p)
                                if rel.Z <= 0 then
                                    local score = (rel * Vector3.new(1, 1, 0.1)).Magnitude
                                    if score <= 6 and (not bd or score < bd) then
                                        best, bd = e, score
                                    end
                                end
                            end
                        end
                    end
                    -- shown only when no other kind has a better pick right now
                    if best then
                        for _, o in ipairs(autos) do
                            if o ~= S and o.on and o.dist < bd then
                                best = nil
                                break
                            end
                        end
                    end
                    local sp, onScreen
                    if best then
                        local v3, vis = cam:WorldToViewportPoint(best.origin.Position)
                        sp, onScreen = v3, vis
                    end
                    S.dist = bd or math.huge
                    current = best
                    if best and onScreen then
                        btn.Position = UDim2.fromOffset(sp.X, sp.Y)
                        txt.Text = best.v.Value and cfg.onText or cfg.offText
                        setShown(true)
                    else
                        setShown(false)
                    end
                end))
                rescan()
            end
            return S
        end

        -- doors (which one shows is the game's own pick, in makeAuto)
        local doorAuto = makeAuto({
            guiName = "LFJ_AutoDoorPrompt",
            valueName = "IsOpen",
            itemType = "Doors",
            noun = "doors",
            onText = "Close",
            offText = "Open",
            status = function(text)
                autoSetStatus(text)
            end,
        })
        -- lights (the same pick, together with the doors)
        local lightStatus, lightLast
        local lightAuto = makeAuto({
            guiName = "LFJ_AutoLightPrompt",
            valueName = "IsOn",
            itemType = "Lighting",
            noun = "lights",
            onText = "Turn Off",
            offText = "Turn On",
            status = function(text)
                if lightStatus and text ~= lightLast then
                    lightLast = text
                    withUiIdentity(function()
                        lightStatus:Set("Status: " .. text)
                    end)
                end
            end,
        })
        M.autoDoorsOff = function()
            doorAuto.off()
            lightAuto.off()
        end

        tab:CreateToggle({
            Name = "Automatic Open doors",
            CurrentValue = false,
            Flag = "LFJ_TrollAutoDoors",
            Callback = function(v)
                if v then
                    doorAuto.start()
                else
                    doorAuto.off()
                    autoSetStatus("Idle")
                end
            end,
        })
        autoStatus = tab:CreateLabel("Status: Idle")
        autoLast = "Idle"
        tab:CreateToggle({
            Name = "Automatic Turn On lights",
            CurrentValue = false,
            Flag = "LFJ_TrollAutoLights",
            Callback = function(v)
                if v then
                    lightAuto.start()
                else
                    lightAuto.off()
                    if lightStatus then
                        lightLast = "Idle"
                        withUiIdentity(function()
                            lightStatus:Set("Status: Idle")
                        end)
                    end
                end
            end,
        })
        lightStatus = tab:CreateLabel("Status: Idle")
        lightLast = "Idle"

        -- [CLIENTSIDED] furniture and TVs on the selected players' plots (own function: its own locals). Found live on a
        -- plot with no permission: the game's I_Sit is refused on this client and AttachService:Attach is server only,
        -- so sitting / sleeping / bathing is drawn here. A weld to the (anchored) furniture grounds the character and
        -- its position stops replicating (others saw it lying beside the bed / floating), so the character is held by
        -- AlignPosition + AlignOrientation instead (checked live: on the AttachService spot, 0 studs off, not grounded)
        ;(function()
            local AttachService = require(ReplicatedStorage.Modules.AttachService)
            local TypeService = require(ReplicatedStorage.Modules.TypeService)
            local AnimHolder = ReplicatedStorage.Modules.AnimationService.AnimationHolder

            local function selCount()
                local n = 0
                for _ in pairs(A.sel) do
                    n += 1
                end
                return n
            end
            local function plural(n, word)
                return n .. " " .. word .. (n == 1 and "" or "s")
            end
            local function hideGamePrompt(S, part)
                if S.attr[part] == nil then
                    local old = part:GetAttribute("OverrideInteractRadius")
                    if old == nil then
                        old = false -- (no attribute before: it is removed again)
                    end
                    S.attr[part] = old
                    part:SetAttribute("OverrideInteractRadius", -1)
                end
            end
            local function restorePrompts(S, want)
                for part, old in pairs(S.attr) do
                    if not (want and want[part]) then
                        pcall(function()
                            part:SetAttribute("OverrideInteractRadius", old ~= false and old or nil)
                        end)
                        S.attr[part] = nil
                    end
                end
            end
            local function makeLabelSetter()
                local L = { label = nil, last = nil }
                function L.set(text)
                    if L.label and text ~= L.last then
                        L.last = text
                        withUiIdentity(function()
                            L.label:Set("Status: " .. text)
                        end)
                    end
                end
                return L
            end
            -- our prompt with the door prompt's show / hide animation
            local function makePrompt(name)
                local sg, btn, txt = buildPrompt()
                sg.Name = name
                local P = { sg = sg, btn = btn, txt = txt, shown = false }
                function P.set(v)
                    if P.shown == v then
                        return
                    end
                    P.shown = v
                    if v then
                        btn.Visible = true
                        btn:TweenSize(UDim2.fromOffset(36, 36), Enum.EasingDirection.Out, Enum.EasingStyle.Quad, 0.05, true)
                    else
                        btn:TweenSize(UDim2.fromOffset(1, 1), Enum.EasingDirection.Out, Enum.EasingStyle.Quad, 0.05, true, function(st)
                            if st == Enum.TweenStatus.Completed and not P.shown then
                                btn.Visible = false
                            end
                        end)
                    end
                end
                return P
            end
            -- the game's own pick (as makeAuto): 6 x 6 chunk + the 8 around it, in front of the camera-rotated frame at
            -- the character + 1.5 up, score |(X, Y, Z * 0.1)| <= 6, lowest wins; then given up when another kind
            -- (doors / lights / furniture / TV) has a better pick
            local function pick(S, root, cam)
                local best, bd
                local rp = root.Position
                local ref = cam.CFrame - cam.CFrame.Position + rp + Vector3.new(0, 1.5, 0)
                local cx, cz = math.floor(rp.X / 6), math.floor(rp.Z / 6)
                for _, e in ipairs(S.items) do
                    local p = e.att and e.att.WorldPosition or e.origin.Position
                    if math.abs(math.floor(p.X / 6) - cx) <= 1 and math.abs(math.floor(p.Z / 6) - cz) <= 1 then
                        local rel = ref:PointToObjectSpace(p)
                        if rel.Z <= 0 then
                            local score = (rel * Vector3.new(1, 1, 0.1)).Magnitude
                            if score <= 6 and (not bd or score < bd) then
                                best, bd = e, score
                            end
                        end
                    end
                end
                S.dist = bd or math.huge
                if best then
                    for _, o in ipairs(autos) do
                        if o ~= S and o.on and o.dist < bd then
                            return nil
                        end
                    end
                end
                return best
            end
            local function keyTaken(S)
                for _, o in ipairs(autos) do
                    if o ~= S and o.on and o.dist < S.dist then
                        return true
                    end
                end
                return false
            end

            -- ===== Sit / Sleep / Use =====
            local F = { attr = {}, items = {}, conns = {}, on = false, gen = 0, dist = math.huge }
            table.insert(autos, F)
            local fStatus = makeLabelSetter()
            local kindCache = setmetatable({}, { __mode = "k" })
            local KINDS = {
                Sit = { anim = "Sit", noun = "seat" },
                Sleep = { anim = "Sleep", noun = "bed" },
                Use = { anim = "Bath", noun = "tub" },
            }
            local function kindOf(part)
                local k = kindCache[part]
                if k == nil then
                    k = false
                    pcall(function()
                        if TypeService:ObjectIsAnyType(part, "Chairs", "Stool", "Ottoman", "Chair", "Comfort", "SittingStool") then
                            k = "Sit"
                        elseif TypeService:ObjectIsAnyType(part, "Beds") then
                            k = "Sleep"
                        elseif TypeService:ObjectIsAnyType(part, "Bathtub") then
                            k = "Use"
                        end
                    end)
                    kindCache[part] = k
                end
                return k
            end
            local held -- { e, folder, att, noclip, track, collide = {part = old}, conns }
            local function release(jump)
                local h = held
                if not h then
                    return
                end
                held = nil
                for _, c in ipairs(h.conns) do
                    pcall(function()
                        c:Disconnect()
                    end)
                end
                pcall(function()
                    h.track:Stop()
                end)
                pcall(function()
                    h.folder:Destroy()
                end)
                pcall(function()
                    h.att:Destroy()
                end)
                for p, old in pairs(h.collide) do
                    pcall(function()
                        p.CanCollide = old
                    end)
                end
                local _, hum = getChar()
                if hum and hum == h.hum then
                    hum.PlatformStand = false
                    if jump then
                        hum:ChangeState(Enum.HumanoidStateType.Jumping)
                    end
                end
            end
            local function hold(e)
                local char, hum, root = getChar()
                local animator = hum and hum:FindFirstChildOfClass("Animator")
                if not (char and animator and e.att.Parent) then
                    return
                end
                release(false)
                local target = AttachService:GetAttachCFrame(e.att) * CFrame.new(0, AttachService:CalculateSeatOffset(char), 0)
                local h = { e = e, hum = hum, collide = {}, conns = {} }
                h.folder = Instance.new("Folder")
                h.folder.Name = "LFJ_FurnitureHold"
                h.att = Instance.new("Attachment")
                h.att.Name = "LFJ_FurnitureAtt"
                h.att.Parent = root
                local ap = Instance.new("AlignPosition")
                ap.Mode = Enum.PositionAlignmentMode.OneAttachment
                ap.Attachment0 = h.att
                ap.RigidityEnabled = true
                ap.Position = target.Position
                ap.Parent = h.folder
                local ao = Instance.new("AlignOrientation")
                ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
                ao.Attachment0 = h.att
                ao.RigidityEnabled = true
                ao.CFrame = target - target.Position
                ao.Parent = h.folder
                h.folder.Parent = root
                hum.PlatformStand = true
                for _, p in ipairs(char:GetDescendants()) do
                    if p:IsA("BasePart") then
                        h.collide[p] = p.CanCollide
                    end
                end
                table.insert(h.conns, RunService.Stepped:Connect(function()
                    for p in pairs(h.collide) do
                        if p.Parent then
                            p.CanCollide = false
                        end
                    end
                end))
                h.track = animator:LoadAnimation(AnimHolder[KINDS[e.kind].anim])
                h.track:Play()
                table.insert(h.conns, UserInputService.JumpRequest:Connect(function()
                    release(true)
                end))
                table.insert(h.conns, hum.Died:Connect(function()
                    release(false)
                end))
                table.insert(h.conns, e.att.AncestryChanged:Connect(function()
                    if not e.att:IsDescendantOf(workspace) then
                        release(true)
                    end
                end))
                held = h
            end
            local function fRescan()
                local plots = workspace:FindFirstChild("Plots")
                local want, list = {}, {}
                local count = { Sit = 0, Sleep = 0, Use = 0 }
                for plr in pairs(A.sel) do
                    local plot = plots and plots:FindFirstChild("Plot_" .. plr.Name)
                    for _, a in ipairs(plot and plot:GetDescendants() or {}) do
                        if a:IsA("Attachment") and a.Name:sub(1, 9) == "AttachPos" and a.Parent:IsA("BasePart") then
                            local part = a.Parent
                            local k = kindOf(part)
                            if k then
                                want[part] = true
                                count[k] += 1
                                table.insert(list, { part = part, att = a, kind = k })
                                hideGamePrompt(F, part)
                            end
                        end
                    end
                end
                restorePrompts(F, want)
                F.items = list
                local n = selCount()
                if held then
                    fStatus.set((held.e.kind == "Sit" and "Sitting on " or held.e.kind == "Sleep" and "Sleeping in " or "Using ") .. held.e.part.Name)
                elseif n == 0 then
                    fStatus.set("No player selected")
                else
                    fStatus.set(plural(count.Sit, "seat") .. ", " .. plural(count.Sleep, "bed") .. ", " .. plural(count.Use, "tub") .. " on " .. plural(n, "selected plot"))
                end
            end
            function F.off()
                F.on = false
                F.gen += 1
                F.dist = math.huge
                release(true)
                for _, c in ipairs(F.conns) do
                    pcall(function()
                        c:Disconnect()
                    end)
                end
                table.clear(F.conns)
                restorePrompts(F)
                table.clear(F.items)
                if F.prompt then
                    pcall(function()
                        F.prompt.sg:Destroy()
                    end)
                    F.prompt = nil
                end
            end
            function F.start()
                if F.on then
                    return
                end
                F.on = true
                F.gen += 1
                local myGen = F.gen
                local P = makePrompt("LFJ_AutoFurniturePrompt")
                F.prompt = P
                local current
                local function press(fromKey)
                    local e = current
                    if not (P.shown and e and e.att.Parent) or held then
                        return
                    end
                    if fromKey and keyTaken(F) then
                        return
                    end
                    P.set(false)
                    hold(e)
                    fRescan()
                end
                table.insert(F.conns, P.btn.Activated:Connect(function()
                    press(false)
                end))
                table.insert(F.conns, UserInputService.InputBegan:Connect(function(input, gp)
                    if not gp and input.KeyCode == Enum.KeyCode.E then
                        press(true)
                    end
                end))
                local lastScan = 0
                table.insert(F.conns, RunService.RenderStepped:Connect(function()
                    if not (running and F.on and F.gen == myGen) then
                        return
                    end
                    local now = os.clock()
                    if now - lastScan > 1 then
                        lastScan = now
                        fRescan()
                    end
                    local _, _, root = getChar()
                    local cam = workspace.CurrentCamera
                    local best
                    if held or not (root and cam) then
                        F.dist = math.huge -- (seated: no prompt, the jump key gets up)
                    else
                        best = pick(F, root, cam)
                    end
                    current = best
                    local sp, onScreen
                    if best then
                        sp, onScreen = cam:WorldToViewportPoint(best.att.WorldPosition)
                    end
                    if best and onScreen then
                        P.btn.Position = UDim2.fromOffset(sp.X, sp.Y)
                        P.txt.Text = best.kind
                        P.set(true)
                    else
                        P.set(false)
                    end
                end))
                fRescan()
            end

            -- ===== TV: Turn On, then Interact -> Watch / Turn Off / Change Volume / Change Channel =====
            -- the game's steps (InteractionData, found live): volume +25 and past 100 back to 0; channel +1 and past
            -- the count back to 1, the count = TVGui's children, one less outside Christmas; TVEffects shows the
            -- Channel<N> screen and scales its sounds by Volume / 100
            local T = { attr = {}, items = {}, conns = {}, on = false, gen = 0, dist = math.huge, saved = {} }
            table.insert(autos, T)
            local tStatus = makeLabelSetter()
            local watching -- { cam type, conn }
            local function stopWatch()
                local w = watching
                if not w then
                    return
                end
                watching = nil
                pcall(function()
                    w.conn:Disconnect()
                end)
                local cam = workspace.CurrentCamera
                if cam then
                    cam.CameraType = w.camType
                end
            end
            local function channelCount()
                local n = #ReplicatedStorage.GameObjects.TVGui:GetChildren()
                local xmas = false
                pcall(function()
                    xmas = require(ReplicatedStorage.Modules.SeasonalService):Is("Christmas")
                end)
                return xmas and n or n - 1
            end
            local function restoreTV(part)
                local s = T.saved[part]
                if s then
                    T.saved[part] = nil
                    pcall(function()
                        s.od.Volume.Value = s.volume
                        s.od.Channel.Value = s.channel
                        s.od.IsOn.Value = s.isOn
                    end)
                end
            end
            local function tRescan()
                local plots = workspace:FindFirstChild("Plots")
                local want, list = {}, {}
                for plr in pairs(A.sel) do
                    local plot = plots and plots:FindFirstChild("Plot_" .. plr.Name)
                    for _, od in ipairs(plot and plot:GetDescendants() or {}) do
                        if od.Name == "ObjectData" then
                            local isOn, ch, vol = od:FindFirstChild("IsOn"), od:FindFirstChild("Channel"), od:FindFirstChild("Volume")
                            local part = od.Parent
                            if isOn and ch and vol and isOn:IsA("BoolValue") and ch:IsA("IntValue") and vol:IsA("IntValue") and part:IsA("BasePart") then
                                local om = part:FindFirstChild("ObjectModel")
                                local origin = om and om:FindFirstChild("Origin")
                                want[part] = true
                                table.insert(list, { part = part, od = od, origin = origin and origin:IsA("BasePart") and origin or part })
                                if not T.saved[part] then
                                    T.saved[part] = { od = od, isOn = isOn.Value, channel = ch.Value, volume = vol.Value }
                                end
                                hideGamePrompt(T, part)
                            end
                        end
                    end
                end
                for part in pairs(T.saved) do
                    if not want[part] then
                        restoreTV(part)
                    end
                end
                restorePrompts(T, want)
                T.items = list
                local n = selCount()
                if watching then
                    tStatus.set("Watching " .. watching.name)
                else
                    tStatus.set(n == 0 and "No player selected" or (plural(#list, "TV") .. " on " .. plural(n, "selected plot")))
                end
            end
            -- the Interact menu, laid out and animated like the game's circle menu (InteractionHandler): button k of n at angle
            -- (k-1)/n, Radius = max(70, ceil(n/4) * 41), width = text width + 20; open / close tween 0.2 s; round close button.
            local function buildMenu(P)
                local bg, strokeColor, textColor = promptColors()
                local font = Font.new("rbxasset://fonts/families/GothamSSm.json", Enum.FontWeight.Medium)
                local SIZE, PAD, RADIUS, TWEEN = 36, 5, 70, 0.2
                local center = Instance.new("Frame")
                center.Name = "Center"
                center.Visible = false
                center.BackgroundTransparency = 1
                center.Size = UDim2.fromOffset(0, 0)
                center.ZIndex = 5
                center.Parent = P.sg
                local measure = Instance.new("TextLabel")
                measure.Name = "Measure"
                measure.BackgroundTransparency = 1
                measure.TextTransparency = 1
                measure.Size = UDim2.fromOffset(1000, SIZE)
                measure.Position = UDim2.fromOffset(-3000, -3000)
                measure.TextSize = 20
                measure.FontFace = font
                measure.Parent = P.sg
                local function addLook(g, round)
                    g.BackgroundColor3 = bg
                    g.AutoButtonColor = false
                    g.Text = ""
                    local c = Instance.new("UICorner")
                    c.CornerRadius = round and UDim.new(1, 0) or UDim.new(0, 9)
                    c.Parent = g
                    local s = Instance.new("UIStroke")
                    s.Color = strokeColor
                    s.Thickness = 1
                    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
                    s.Parent = g
                end
                local Mn = { center = center, buttons = {}, open = false }
                for i = 1, 4 do
                    local b = Instance.new("TextButton")
                    b.Name = "Button" .. i
                    b.AnchorPoint = Vector2.new(0.5, 0.5)
                    b.Size = UDim2.fromOffset(1, 1)
                    b.ClipsDescendants = true
                    b.Visible = false
                    b.ZIndex = 6
                    addLook(b)
                    local l = Instance.new("TextLabel")
                    l.Name = "TextLabel"
                    l.BackgroundTransparency = 1
                    l.AnchorPoint = Vector2.new(0.5, 0.5)
                    l.Position = UDim2.fromScale(0.5, 0.5)
                    l.Size = UDim2.new(1, -8, 1, -4)
                    l.TextSize = 20
                    l.FontFace = font
                    l.TextColor3 = textColor
                    l.ZIndex = 7
                    l.Parent = b
                    b.Parent = center
                    local e = { b = b, l = l, w = 1 }
                    b.MouseEnter:Connect(function()
                        if Mn.open then
                            b.ZIndex = 10
                            l.ZIndex = 11
                            b:TweenSize(UDim2.fromOffset(e.w + PAD * 0.75, SIZE + PAD * 0.75), Enum.EasingDirection.InOut, Enum.EasingStyle.Quad, TWEEN / 4, true)
                        end
                    end)
                    b.MouseLeave:Connect(function()
                        if Mn.open then
                            b.ZIndex = 6
                            l.ZIndex = 7
                            b:TweenSize(UDim2.fromOffset(e.w, SIZE), Enum.EasingDirection.InOut, Enum.EasingStyle.Quad, TWEEN / 4, true)
                        end
                    end)
                    Mn.buttons[i] = e
                end
                local x = Instance.new("TextButton")
                x.Name = "Close"
                x.AnchorPoint = Vector2.new(0.5, 0.5)
                x.Size = UDim2.fromOffset(1, 1)
                x.Visible = false
                x.ZIndex = 6
                addLook(x, true)
                local icon = Instance.new("ImageLabel")
                icon.BackgroundTransparency = 1
                icon.AnchorPoint = Vector2.new(0.5, 0.5)
                icon.Position = UDim2.fromScale(0.5, 0.5)
                icon.Size = UDim2.fromScale(0.95, 0.95)
                icon.ImageColor3 = textColor
                icon.ZIndex = 7
                pcall(function()
                    local src = LocalPlayer.PlayerScripts.Modules.InteractionHandler.RoundButton.CloseIcon
                    icon.Image = src.Image
                    icon.ImageRectOffset = src.ImageRectOffset -- (a sprite sheet: the X is one cell of it)
                    icon.ImageRectSize = src.ImageRectSize
                end)
                icon.Parent = x
                x.Parent = center
                Mn.close = x
                function Mn.show(texts)
                    Mn.open = true
                    center.Visible = true
                    local n = #texts
                    local radius = math.max(RADIUS, math.ceil(n / 4) * (SIZE + PAD))
                    for k, e in ipairs(Mn.buttons) do
                        local text = texts[k]
                        e.b.Visible = text ~= nil
                        if text then
                            e.l.Text = text
                            measure.Text = text
                            e.w = measure.TextBounds.X + 20
                            local v = (k - 1) / n
                            local sx = math.sin(v * math.pi * 2)
                            local sy = v > 0.5 and (1 - v) * 2 or v * 2
                            local side = sx > 0.05 and 1 or (sx < -0.05 and -1 or 0)
                            e.b.ZIndex = 6
                            e.l.ZIndex = 7
                            e.b.Size = UDim2.fromOffset(1, 1)
                            e.b.Position = UDim2.fromOffset(0, 0)
                            e.b:TweenSizeAndPosition(UDim2.fromOffset(e.w, SIZE), UDim2.fromOffset(sx * radius + e.w * 0.5 * side, -radius + sy * radius * 2), Enum.EasingDirection.Out, Enum.EasingStyle.Quad, TWEEN, true)
                        end
                    end
                    x.Visible = true
                    x.Size = UDim2.fromOffset(1, 1)
                    x.Position = UDim2.fromOffset(0, 0)
                    x:TweenSizeAndPosition(UDim2.fromOffset(42, 42), UDim2.fromOffset(0, 0), Enum.EasingDirection.Out, Enum.EasingStyle.Quad, TWEEN, true)
                end
                function Mn.hide()
                    if not Mn.open then
                        return
                    end
                    Mn.open = false
                    local first = true
                    for _, g in ipairs({ Mn.buttons[1].b, Mn.buttons[2].b, Mn.buttons[3].b, Mn.buttons[4].b, x }) do
                        g:TweenSizeAndPosition(UDim2.fromOffset(1, 1), UDim2.fromOffset(0, 0), Enum.EasingDirection.In, Enum.EasingStyle.Quad, TWEEN, true, first and function(st)
                            if st == Enum.TweenStatus.Completed and not Mn.open then
                                center.Visible = false
                            end
                        end or nil)
                        first = false
                    end
                end
                return Mn
            end
            function T.off()
                T.on = false
                T.gen += 1
                T.dist = math.huge
                stopWatch()
                for _, c in ipairs(T.conns) do
                    pcall(function()
                        c:Disconnect()
                    end)
                end
                table.clear(T.conns)
                for part in pairs(T.saved) do
                    restoreTV(part)
                end
                restorePrompts(T)
                table.clear(T.items)
                if T.prompt then
                    pcall(function()
                        T.prompt.sg:Destroy()
                    end)
                    T.prompt = nil
                end
            end
            function T.start()
                if T.on then
                    return
                end
                T.on = true
                T.gen += 1
                local myGen = T.gen
                local P = makePrompt("LFJ_AutoTVPrompt")
                T.prompt = P
                local Mn = buildMenu(P)
                local current, menuFor
                local function closeMenu()
                    menuFor = nil
                    Mn.hide()
                end
                -- (the game's menu stays open while the character is within InteractionData.INTERACTION_DISTANCE of it)
                local reach = 10
                pcall(function()
                    reach = require(ReplicatedStorage.Modules.InteractionData).INTERACTION_DISTANCE or 10
                end)
                local function watch(e)
                    stopWatch()
                    local cam = workspace.CurrentCamera
                    local _, hum, root = getChar()
                    if not (cam and hum and root) then
                        return
                    end
                    local tv = e.origin.Position
                    local flat = Vector3.new(root.Position.X - tv.X, 0, root.Position.Z - tv.Z)
                    local dir = flat.Magnitude > 0.1 and flat.Unit or Vector3.new(0, 0, 1)
                    watching = { camType = cam.CameraType, name = e.part.Name }
                    cam.CameraType = Enum.CameraType.Scriptable
                    -- (between the TV and the character, so the head does not block the screen)
                    local back = math.clamp(flat.Magnitude - 2, 2.5, 7)
                    cam.CFrame = CFrame.lookAt(tv + dir * back + Vector3.new(0, 0.5, 0), tv)
                    -- (until the character moves or jumps: input, or over 1 stud from where it stood)
                    local from = Vector3.new(root.Position.X, 0, root.Position.Z)
                    watching.conn = RunService.RenderStepped:Connect(function()
                        local _, h, r = getChar()
                        if not (h and r) or h.MoveDirection.Magnitude > 0.05 or h.Jump or (Vector3.new(r.Position.X, 0, r.Position.Z) - from).Magnitude > 1 or not e.part.Parent then
                            stopWatch()
                        end
                    end)
                end
                local actions = {
                    function(e)
                        watch(e)
                    end,
                    function(e)
                        e.od.IsOn.Value = false
                    end,
                    function(e)
                        local v = e.od.Volume.Value + 25
                        e.od.Volume.Value = v > 100 and 0 or v
                    end,
                    function(e)
                        local c = e.od.Channel.Value + 1
                        e.od.Channel.Value = c > channelCount() and 1 or c
                    end,
                }
                -- the game's places (seen in its menu): Turn Off on top, Watch right, Change Channel below, Change
                -- Volume left
                local order = { 2, 1, 4, 3 }
                local function texts(e)
                    local all = {
                        "Watch",
                        "Turn Off",
                        "Change Volume (" .. math.round(e.od.Volume.Value) .. "%)",
                        "Change Channel (" .. e.od.Channel.Value .. ")",
                    }
                    local t = {}
                    for k, a in ipairs(order) do
                        t[k] = all[a]
                    end
                    return t
                end
                for k, e in ipairs(Mn.buttons) do
                    table.insert(T.conns, e.b.Activated:Connect(function()
                        local m = menuFor
                        if not Mn.open then
                            return
                        end
                        closeMenu()
                        if m and m.part.Parent then
                            actions[order[k]](m) -- (this client only: the game's TVEffects reacts)
                        end
                    end))
                end
                table.insert(T.conns, Mn.close.Activated:Connect(function()
                    closeMenu()
                end))
                local function press(fromKey)
                    local e = current
                    if not (P.shown and e and e.part.Parent) then
                        return
                    end
                    if fromKey and keyTaken(T) then
                        return
                    end
                    if not e.od.IsOn.Value then
                        closeMenu()
                        e.od.IsOn.Value = true
                    else
                        menuFor = e
                        P.set(false) -- (the game hides its prompt while its menu is open)
                        Mn.show(texts(e))
                    end
                end
                table.insert(T.conns, P.btn.Activated:Connect(function()
                    press(false)
                end))
                table.insert(T.conns, UserInputService.InputBegan:Connect(function(input, gp)
                    if not gp and input.KeyCode == Enum.KeyCode.E then
                        press(true)
                    end
                end))
                local lastScan = 0
                table.insert(T.conns, RunService.RenderStepped:Connect(function()
                    if not (running and T.on and T.gen == myGen) then
                        return
                    end
                    local now = os.clock()
                    if now - lastScan > 1 then
                        lastScan = now
                        tRescan()
                    end
                    local _, _, root = getChar()
                    local cam = workspace.CurrentCamera
                    -- the open menu follows the TV on screen and closes like the game's (out of reach, Scriptable
                    -- camera, TV gone or off); no prompt meanwhile
                    if menuFor then
                        if watching or not (root and cam) or not menuFor.part.Parent or not menuFor.od.IsOn.Value
                            or cam.CameraType == Enum.CameraType.Scriptable
                            or (root.Position - menuFor.origin.Position).Magnitude >= reach then
                            closeMenu()
                        else
                            local v3, vis = cam:WorldToViewportPoint(menuFor.origin.Position)
                            Mn.center.Visible = vis
                            Mn.center.Position = UDim2.fromOffset(v3.X, v3.Y)
                            current = nil
                            T.dist = math.huge
                            P.set(false)
                            return
                        end
                    end
                    local best
                    if watching or not (root and cam) then
                        T.dist = math.huge
                    else
                        best = pick(T, root, cam)
                    end
                    current = best
                    local sp, onScreen
                    if best then
                        sp, onScreen = cam:WorldToViewportPoint(best.origin.Position)
                    end
                    if best and onScreen then
                        P.btn.Position = UDim2.fromOffset(sp.X, sp.Y)
                        P.txt.Text = best.od.IsOn.Value and "Interact" or "Turn On"
                        P.set(true)
                    else
                        P.set(false)
                    end
                end))
                tRescan()
            end

            local prevOff = M.autoDoorsOff
            M.autoDoorsOff = function()
                prevOff()
                F.off()
                T.off()
            end

            tab:CreateSection("[CLIENTSIDED] Furniture")
            tab:CreateToggle({
                Name = "Automatic Sit / Sleep / Use",
                CurrentValue = false,
                Flag = "LFJ_TrollAutoFurniture",
                Callback = function(v)
                    if v then
                        F.start()
                    else
                        F.off()
                        fStatus.set("Idle")
                    end
                end,
            })
            fStatus.label = tab:CreateLabel("Status: Idle")
            fStatus.last = "Idle"
            tab:CreateToggle({
                Name = "Automatic TV",
                CurrentValue = false,
                Flag = "LFJ_TrollAutoTV",
                Callback = function(v)
                    if v then
                        T.start()
                    else
                        T.off()
                        tStatus.set("Idle")
                    end
                end,
            })
            tStatus.label = tab:CreateLabel("Status: Idle")
            tStatus.last = "Idle"
        end)()
        -- a build barrier left on another player's plot when nobody builds there any more (seen live: munchlaxlv100 out
        -- of build mode, PlotService:GetBuildPlot = nil, the Barrier still standing) is taken off with the game's own
        -- PlotService:RemoveBarrier, the same call its "RemoveBarriers" event uses
        task.spawn(function()
            while running do
                pcall(function()
                    local plots = workspace:FindFirstChild("Plots")
                    for _, b in ipairs(CS:GetTagged("PlotBarrier")) do
                        local plot = b.Parent
                        local owner = plot and plot.Parent == plots and b.Name == "Barrier"
                            and Players:FindFirstChild((plot.Name:gsub("^Plot_", "")))
                        if owner and owner ~= LocalPlayer then
                            local builders = PlotService:GetPlotBuilders(plot)
                            if builders and #builders == 0 then
                                PlotService:RemoveBarrier(plot)
                            end
                        end
                    end
                end)
                task.wait(1)
            end
        end)
        table.insert(conns, Players.PlayerAdded:Connect(function()
            refresh()
        end))
        -- (the leaving player is left out by name: Players:GetPlayers() can still have them at this moment)
        table.insert(conns, Players.PlayerRemoving:Connect(function(plr)
            refresh(plr)
        end))
        -- a plot appearing / going redraws the list (half a second after, once for a burst of changes)
        local plotsFolder = workspace:FindFirstChild("Plots")
        if plotsFolder then
            local pendingPlots = false
            local function plotsChanged()
                if pendingPlots then
                    return
                end
                pendingPlots = true
                task.delay(0.5, function()
                    pendingPlots = false
                    if running then
                        pcall(refresh)
                        pcall(autoRefresh)
                    end
                end)
            end
            table.insert(conns, plotsFolder.ChildAdded:Connect(plotsChanged))
            table.insert(conns, plotsFolder.ChildRemoved:Connect(plotsChanged))
        end
    end

    return M
end)()

-- Auto Cook (own plot): ingredients from the fridge's "Take Ingredients" (CookingUI:ShowIngredientFrame answered), each
-- CookRecipe step is the counter's / stove's own menu option, QTEs answered via MinigameHandler.QTE, food stored in the fridge.
NC.autocook = (function()
    local M = {}
    local QTEMod = PlayerModules:WaitForChild("_UI"):WaitForChild("MinigameHandler"):WaitForChild("QTE")
    -- the lock the game's own build menu shows on locked items (MainGUI.BuildMenu ... LockedLabel)
    local LOCK_IMAGE = "rbxassetid://2826726111"
    local autoStore = true
    local on, gen = false, 0
    local popupsOn = false
    local qteConn
    local selected = {} -- item name -> true
    local byLabel, labelOf, foods = {}, {}, {}
    local dropdown, statusLabel, lastStatus, toggleObj
    local suppress = false
    local lastSkill
    local qty = {} -- item name -> how many to cook (default 1)
    local runTag -- "Garden Salad 1/2" while Auto Cook runs
    local baseStatus -- the status text without the tag (the countdown redraws it every second)
    -- the food being cooked now: { it, total, doneBefore (step time already done), stepStart, stepDur }
    local cooking

    local function status(text)
        baseStatus = text
        if on and runTag then
            text = text .. " [" .. runTag .. "]"
        end
        if statusLabel and text ~= lastStatus then
            lastStatus = text
            withUiIdentity(function()
                statusLabel:Set("Status: " .. text)
            end)
        end
    end

    local function cookSkill()
        local st = ReplicatedStorage:FindFirstChild("Stats")
        st = st and st:FindFirstChild(LocalPlayer.Name)
        local sd = st and st:FindFirstChild("SkillData")
        local v = sd and sd:FindFirstChild("Cooking")
        return v and v.Value or 0
    end

    local function needLevel(it)
        return tonumber(it.CookSkill) or 0
    end

    -- the cooking pop-ups: answered after a short, human time (both the tap button and the key button)
    local function updateQTE()
        local want = popupsOn or on
        if want and not qteConn then
            qteConn = QTEMod.ChildAdded:Connect(function(b)
                if b:IsA("BindableEvent") then
                    -- answered right away: deferred so the game's QTE thread is already waiting on the event (it
                    -- reaches Event:wait() without yielding after parenting it), fired again each frame until the QTE
                    -- has taken it (it destroys the event then)
                    task.defer(function()
                        for _ = 1, 30 do
                            if not ((popupsOn or on) and b.Parent == QTEMod) then
                                return
                            end
                            pcall(function()
                                b:Fire(true)
                            end)
                            RunService.Heartbeat:Wait()
                        end
                    end)
                end
            end)
        elseif not want and qteConn then
            qteConn:Disconnect()
            qteConn = nil
        end
    end

    -- Food list (the same list the fridge shows)
    local function loadFoods()
        table.clear(foods)
        table.clear(byLabel)
        table.clear(labelOf)
        local ok = pcall(function()
            for _, it in pairs(JobHandler.Items.CookableFoods) do
                if it.CookRecipe and not it.IsQuickFood and not it:IsHidden(LocalPlayer) then
                    table.insert(foods, it)
                end
            end
        end)
        if not ok then
            return {}
        end
        table.sort(foods, function(a, b)
            if needLevel(a) ~= needLevel(b) then
                return needLevel(a) < needLevel(b)
            end
            return a.Name < b.Name
        end)
        local labels = {}
        for _, it in ipairs(foods) do
            local okN, n = pcall(function()
                return JobHandler.Modules.TranslationHandler:FormatItem(it.CookName or it.Name)
            end)
            local label = okN and type(n) == "string" and n ~= "" and n or it.Name
            if byLabel[label] then
                label = it.Name
            end
            byLabel[label], labelOf[it.Name] = it, label
            table.insert(labels, label)
        end
        return labels
    end

    local function dropdownFrame()
        for _, root in ipairs({ gethui and gethui() or game:GetService("CoreGui"), game:GetService("CoreGui") }) do
            local rf = root:FindFirstChild("Rayfield")
            local el = rf and rf:FindFirstChild("Main") and rf.Main:FindFirstChild("Elements")
            local page = el and el:FindFirstChild("Auto Cook")
            local d = page and page:FindFirstChild("Food")
            if d then
                return d
            end
        end
    end

    -- how long one of a food takes: the game's own duration of each step of its CookRecipe (FoodService.CookActions;
    -- "A/B" = the shorter one)
    local function cookTime(it)
        local total = 0
        pcall(function()
            local CA = JobHandler.Shared.FoodService.CookActions
            for _, s in ipairs(it.CookRecipe or {}) do
                local best
                for _, n in ipairs(type(s) == "table" and s or { s }) do
                    local d = CA[n] and CA[n].Duration
                    if d and (not best or d < best) then
                        best = d
                    end
                end
                total += best or 0
            end
        end)
        return total
    end

    local function fmtTime(s)
        s = math.floor(s + 0.5)
        return string.format("%d:%02d", s // 60, s % 60)
    end

    -- icon in front of every food, a lock behind the ones above the player's cooking level
    local uiIdentity
    local function decorate()
        uiIdentity()
        local frame = dropdownFrame()
        local list = frame and frame:FindFirstChild("List")
        if not list then
            return
        end
        local skill = cookSkill()
        for _, row in ipairs(list:GetChildren()) do
            local it = row:IsA("Frame") and byLabel[row.Name]
            local title = it and row:FindFirstChild("Title")
            if it and title then
                if not row:FindFirstChild("FoodIcon") and it.Icon then
                    local img = Instance.new("ImageLabel")
                    img.Name = "FoodIcon"
                    img.BackgroundTransparency = 1
                    img.Image = "rbxassetid://" .. tostring(it.Icon)
                    img.Size = UDim2.fromOffset(26, 26)
                    img.AnchorPoint = Vector2.new(0, 0.5)
                    img.Position = UDim2.new(0, 10, 0.5, 0)
                    img.Parent = row
                    title.Position = UDim2.new(title.Position.X.Scale, title.Position.X.Offset + 34, title.Position.Y.Scale, title.Position.Y.Offset)
                    title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 34, title.Size.Y.Scale, title.Size.Y.Offset)
                end
                -- cook time (the game's step durations, FoodService.CookActions) x quantity, and the quantity box of a
                -- selected food
                local timer = row:FindFirstChild("CookTimer")
                if not timer then
                    title.Size = UDim2.new(title.Size.X.Scale, title.Size.X.Offset - 110, title.Size.Y.Scale, title.Size.Y.Offset)
                    timer = Instance.new("TextLabel")
                    timer.Name = "CookTimer"
                    timer.BackgroundTransparency = 1
                    timer.Font = title.Font
                    timer.TextSize = 13
                    timer.TextColor3 = title.TextColor3
                    timer.TextTransparency = 0.25
                    timer.TextXAlignment = Enum.TextXAlignment.Right
                    timer.Size = UDim2.fromOffset(70, 20)
                    timer.AnchorPoint = Vector2.new(1, 0.5)
                    timer.Position = UDim2.new(1, -84, 0.5, 0)
                    timer.Parent = row
                    local box = Instance.new("TextBox")
                    box.Name = "CookQty"
                    box.ZIndex = 60 -- above the row's Interact button, so a click goes into the box
                    box.BackgroundColor3 = Color3.fromRGB(45, 45, 45)
                    box.BorderSizePixel = 0
                    box.Font = title.Font
                    box.TextSize = 14
                    box.TextColor3 = Color3.new(1, 1, 1)
                    box.ClearTextOnFocus = false
                    box.Text = tostring(qty[it.Name] or 1)
                    box.Size = UDim2.fromOffset(36, 24)
                    box.AnchorPoint = Vector2.new(1, 0.5)
                    box.Position = UDim2.new(1, -42, 0.5, 0)
                    Instance.new("UICorner", box).CornerRadius = UDim.new(0, 4)
                    local st = Instance.new("UIStroke", box)
                    st.Color = Color3.fromRGB(90, 90, 90)
                    st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
                    box.Parent = row
                    box.FocusLost:Connect(function()
                        local n = math.clamp(math.floor(tonumber(box.Text) or qty[it.Name] or 1), 1, 99)
                        qty[it.Name] = n
                        box.Text = tostring(n)
                        timer.Text = fmtTime(cookTime(it) * n)
                    end)
                end
                local box = row:FindFirstChild("CookQty")
                box.Visible = selected[it.Name] == true
                if not (cooking and cooking.it == it) then -- (the food being cooked shows its countdown)
                    timer.Text = fmtTime(cookTime(it) * (selected[it.Name] and qty[it.Name] or 1))
                end
                local lock = row:FindFirstChild("LockIcon")
                if not lock then
                    lock = Instance.new("ImageLabel")
                    lock.Name = "LockIcon"
                    lock.BackgroundTransparency = 1
                    lock.Image = LOCK_IMAGE
                    lock.ImageColor3 = Color3.fromRGB(200, 200, 200)
                    lock.Size = UDim2.fromOffset(22, 22)
                    lock.AnchorPoint = Vector2.new(1, 0.5)
                    lock.Position = UDim2.new(1, -12, 0.5, 0)
                    lock.Parent = row
                end
                lock.Visible = needLevel(it) > skill
            end
        end
    end

    -- Walking: Humanoid:MoveTo along PathfindingService waypoints, the next waypoint taken before the current one
    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    local function walkTo(goal, alive)
        for _ = 1, 3 do
            local _, hum, root = getChar()
            if not (hum and root) or not alive() then
                return false
            end
            if (flat(root.Position) - flat(goal)).Magnitude <= 2 then
                return true
            end
            local wps
            for _, cfg in ipairs(AGENT_TRIES) do
                local p = PathfindingService:CreatePath(cfg)
                local ok = pcall(function()
                    p:ComputeAsync(root.Position, goal)
                end)
                if ok and p.Status == Enum.PathStatus.Success then
                    wps = p:GetWaypoints()
                    break
                end
            end
            -- no path (the goal sits right at the appliance): walk straight at it
            local pts = {}
            if wps then
                for i = 2, #wps do
                    pts[#pts + 1] = wps[i].Position
                end
            else
                pts[1] = goal
            end
            local blocked = false
            for i, wp in ipairs(pts) do
                hum:MoveTo(wp)
                local r = i < #pts and 2 or 1.2
                local ref, refT, t0 = root.Position, os.clock(), os.clock()
                while true do
                    if not alive() then
                        return false
                    end
                    if (flat(root.Position) - flat(wp)).Magnitude <= r or (flat(root.Position) - flat(goal)).Magnitude <= 2 then
                        break
                    end
                    if os.clock() - t0 > 5 then
                        blocked = true
                        break
                    end
                    if os.clock() - refT > 0.8 then
                        if (flat(root.Position) - flat(ref)).Magnitude < 0.5 then
                            blocked = true
                            break
                        end
                        ref, refT = root.Position, os.clock()
                    end
                    RunService.Heartbeat:Wait()
                end
                if blocked or (flat(root.Position) - flat(goal)).Magnitude <= 2 then
                    break
                end
            end
            if (flat(root.Position) - flat(goal)).Magnitude <= 2.5 then
                return true
            end
        end
        return false
    end

    local function walkToObj(obj, alive)
        local ap = obj:FindFirstChild("AttachPos")
        local goal = ap and ap:IsA("Attachment") and ap.WorldPosition or obj:GetPivot().Position
        return walkTo(goal, alive)
    end

    -- The game's own menus
    local function closeMenu()
        pcall(function()
            InteractionHandler:CloseMenu()
        end)
    end

    local function plain(t)
        return (tostring(t or ""):gsub("%[ICON:%d+%]", ""))
    end

    local function tr(key, fallback)
        local ok, s = pcall(function()
            return JobHandler.Modules.TranslationHandler:Format(key)
        end)
        return ok and type(s) == "string" and s ~= "" and s ~= key and s or fallback
    end

    local function clickMenu(obj, match)
        if not (InteractionHandler and DataService.FireServer == origFireServer and DataService.InvokeServer == origInvokeServer) then
            return false
        end
        closeMenu()
        local ok, m = pcall(function()
            return InteractionHandler:ShowMenu(obj)
        end)
        local idx
        if ok and type(m) == "table" and type(m.Buttons) == "table" then
            for k, v in pairs(m.Buttons) do
                if match(plain(v.Text)) then
                    idx = k
                end
            end
        end
        if not idx then
            closeMenu()
            return false
        end
        task.spawn(function()
            pcall(function()
                m:Click(idx)
            end)
        end)
        return true
    end

    -- the options an object offers right now (the game's InteractionData texts, no menu opened)
    local function options(obj)
        local out = {}
        pcall(function()
            for _, g in ipairs(JobHandler.Shared.InteractionData:GetData(obj, LocalPlayer, {}) or {}) do
                if type(g) == "function" then
                    local okG, text = pcall(g)
                    if okG and text then
                        table.insert(out, plain(text))
                    end
                end
            end
        end)
        return out
    end

    local function attached()
        local ok, w = pcall(function()
            return JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character)
        end)
        return ok and w ~= nil
    end

    local function equipped()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e or nil
    end

    local function waitFor(cond, timeout, alive)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.1)
        end
        return cond()
    end

    -- Kitchen objects on the player's own plot
    local function kitchen()
        local plots = workspace:FindFirstChild("Plots")
        local plot = plots and plots:FindFirstChild("Plot_" .. LocalPlayer.Name)
        local house = plot and plot:FindFirstChild("House")
        local fridges, stations = {}, {}
        for _, group in ipairs(house and house:GetChildren() or {}) do
            for _, obj in ipairs(group:GetChildren()) do
                if obj:FindFirstChild("ObjectModel") and obj:FindFirstChild("AttachPos") then
                    local ok, it = pcall(function()
                        return JobHandler.Items:GetItem(obj.Name)
                    end)
                    if ok and it then
                        local okF, isFridge = pcall(function()
                            return it:IsType("Fridge")
                        end)
                        if okF and isFridge then
                            table.insert(fridges, obj)
                        elseif it.Type == "Counters" or it.Type == "Appliances" then
                            table.insert(stations, obj)
                        end
                    end
                end
            end
        end
        local _, _, root = getChar()
        local function byDist(a, b)
            return root and (a:GetPivot().Position - root.Position).Magnitude < (b:GetPivot().Position - root.Position).Magnitude
        end
        if root then
            table.sort(fridges, byDist)
            table.sort(stations, byDist)
        end
        return fridges[1], stations
    end

    local function stepNames(it, progress)
        local s = it.CookRecipe and it.CookRecipe[progress + 1]
        if s == nil then
            return nil
        end
        return type(s) == "table" and s or { s }
    end

    -- 1. ingredients out of the fridge (the fridge's own "Take Ingredients"; its picker is answered with the food)
    local function takeIngredients(fridge, it, alive)
        local CU = JobHandler.Modules and JobHandler.Modules.CookingUI
        local orig = type(CU) == "table" and rawget(CU, "ShowIngredientFrame")
        if not (type(orig) == "function" and not (isexecutorclosure and isexecutorclosure(orig))) then
            return false
        end
        local used = false
        CU.ShowIngredientFrame = function()
            used = true
            CU.ShowIngredientFrame = orig
            -- answered once the server has put the character at the fridge (like a player picking from the list)
            local t0 = os.clock()
            while not attached() and os.clock() - t0 < 3 do
                task.wait(0.05)
            end
            task.wait(0.4)
            return { _itemName = it.Name }
        end
        local clicked = clickMenu(fridge, function(t)
            return t == tr("I_TakeIngredients", "Take Ingredients") or t == "Take Ingredients"
        end)
        if clicked then
            waitFor(function()
                return used
            end, 4, alive)
        end
        if CU.ShowIngredientFrame ~= orig then
            CU.ShowIngredientFrame = orig
        end
        closeMenu()
        return clicked and waitFor(function()
            local e = equipped()
            local fi = e and e:FindFirstChild("FoodIngredient")
            return fi ~= nil and fi.Value == it.Name and not attached()
        end, 6, alive)
    end

    -- 2. one step of the recipe on a counter / appliance that offers it
    local function doStep(stations, it, names, alive)
        local wanted = {}
        for _, n in ipairs(names) do
            wanted[tr("I_Cooking" .. n, n)] = n
            wanted[n] = n
        end
        local station, stepName
        for _, obj in ipairs(stations) do
            for _, t in ipairs(options(obj)) do
                if wanted[t] then
                    station, stepName = obj, wanted[t]
                    break
                end
            end
            if station then
                break
            end
        end
        if not station then
            status("No counter / appliance here can " .. table.concat(names, " or ") .. " (" .. it.Name .. ")")
            return false, "no station"
        end
        local action = JobHandler.Shared.FoodService.CookActions[stepName] or {}
        status(stepName .. ": walking to the " .. station.Name)
        if not walkToObj(station, alive) then
            return false, "can't reach the " .. station.Name
        end
        local e0 = equipped()
        local cp0 = e0 and e0:FindFirstChild("CookProgress") and e0.CookProgress.Value
        status(stepName .. " (" .. it.Name .. ")")
        if not clickMenu(station, function(t)
            return wanted[t] ~= nil
        end) then
            return false, stepName .. " not offered"
        end
        local od = station:FindFirstChild("ObjectData")
        local cf = od and od:FindFirstChild("CookingFood")
        -- started: attached to it, or the food is left in it
        if not waitFor(function()
            return attached() or (cf and cf.Value ~= "") or (e0 and e0.Parent == nil)
        end, 4, alive) then
            closeMenu()
            return false, stepName .. " did not start"
        end
        if cooking then
            -- the countdown runs from here (the step has started) for the step's own duration
            cooking.stepStart, cooking.stepDur = os.clock(), action.Duration or 0
        end
        closeMenu()
        if attached() then
            status(stepName .. " (" .. it.Name .. "), answering the pop-ups")
            waitFor(function()
                return not attached()
            end, (action.Duration or 30) * 3 + 20, alive)
        end
        if cf and cf.Value ~= "" and not equipped() then
            -- left in the appliance: taken out when it is done (the appliance adds TakeFoodEvent)
            status(stepName .. ": waiting for the " .. it.Name .. " in the " .. station.Name)
            if not waitFor(function()
                return od:FindFirstChild("TakeFoodEvent") ~= nil
            end, 600, alive) then
                return false, stepName .. " did not finish"
            end
            task.wait(0.3 + math.random() * 0.3)
            if not walkToObj(station, alive) then
                return false, "can't reach the " .. station.Name
            end
            status("Taking the " .. it.Name .. " out of the " .. station.Name)
            clickMenu(station, function(t)
                return t == tr("I_Take", "Take") or t == "Take"
            end)
            waitFor(function()
                return equipped() ~= nil and not attached()
            end, 6, alive)
            closeMenu()
        end
        -- the food comes back into the hand a moment after the step ends (seen live: nothing equipped right at the end
        -- of a Fry)
        local function changed()
            local e1 = equipped()
            local cp1 = e1 and e1:FindFirstChild("CookProgress")
            return e1 ~= nil and e1 ~= e0 or (e1 ~= nil and (cp1 == nil or cp1.Value ~= cp0))
        end
        return waitFor(changed, 5, alive), stepName .. " gave nothing"
    end

    -- 3. the finished food into the fridge (the fridge's own "Store")
    local function storeFood(fridge, alive)
        status("Walking to the " .. fridge.Name)
        if not walkToObj(fridge, alive) then
            return false
        end
        status("Storing the food")
        clickMenu(fridge, function(t)
            return t == tr("I_Store", "Store") or t == "Store"
        end)
        local ok = waitFor(function()
            return equipped() == nil and not attached()
        end, 8, alive)
        closeMenu()
        return ok
    end

    local function cookOne(it, alive)
        local fridge, stations = kitchen()
        if not fridge then
            status("No fridge found on your plot")
            return false
        end
        if needLevel(it) > cookSkill() then
            status(it.Name .. " is locked (cooking level " .. needLevel(it) .. ")")
            return false
        end
        local e = equipped()
        local fi = e and e:FindFirstChild("FoodIngredient")
        -- already holding this food (its ingredients, or the cooked food itself) goes on from there
        if e and not (fi and fi.Value == it.Name) and not (tostring(e) == it.Name and not e:FindFirstChild("CookProgress")) then
            status("Put away what you are holding first")
            return false
        end
        if not e then
            status("Walking to the " .. fridge.Name)
            if not walkToObj(fridge, alive) then
                status("Can't reach the " .. fridge.Name)
                return false
            end
            status("Taking the " .. it.Name .. " ingredients")
            if not takeIngredients(fridge, it, alive) then
                if alive() then
                    status("Could not take the " .. it.Name .. " ingredients (money / level?)")
                end
                return false
            end
        end
        for _ = 1, 12 do
            if not alive() then
                return false
            end
            e = equipped()
            local cp = e and e:FindFirstChild("CookProgress")
            if not e then
                return false
            end
            if not cp then
                break -- cooked
            end
            local names = stepNames(it, cp.Value)
            if not names then
                break
            end
            local ok, why = doStep(stations, it, names, alive)
            if cooking and cooking.stepStart then
                cooking.doneBefore += cooking.stepDur
                cooking.stepStart = nil
            end
            if not ok then
                if alive() then
                    status(it.Name .. ": " .. tostring(why))
                end
                return false
            end
            task.wait(0.3 + math.random() * 0.3)
        end
        e = equipped()
        if not (e and not e:FindFirstChild("CookProgress")) then
            return false
        end
        if not autoStore then
            return true, "kept"
        end
        return storeFood(fridge, alive)
    end

    local function setToggle(v)
        if toggleObj then
            suppress = true
            withUiIdentity(function()
                toggleObj:Set(v)
            end)
            suppress = false
        end
    end

    function M.stop(text)
        on = false
        gen += 1
        updateQTE()
        closeMenu()
        stopWalk()
        status(text or "Idle")
        if cooking then
            cooking = nil
            pcall(decorate) -- the countdown row shows its cook time again
        end
    end

    function M.start()
        if on then
            return
        end
        -- each selected food as many times as its quantity, in list order (Garden Salad x2, then Gelatin Cake x5 ...)
        local list, nth = {}, {}
        for _, it in ipairs(foods) do
            if selected[it.Name] then
                local n = qty[it.Name] or 1
                for k = 1, n do
                    table.insert(list, it)
                    nth[#list] = k .. "/" .. n
                end
            end
        end
        if #list == 0 then
            status("Select food first")
            setToggle(false)
            return
        end
        on = true
        gen += 1
        local myGen = gen
        local function alive()
            return running and on and gen == myGen
        end
        updateQTE()
        task.spawn(function()
            local ok, err = pcall(function()
                local done, failed, kept = 0, 0, nil
                for i, it in ipairs(list) do
                    if not alive() then
                        return
                    end
                    local tag = it.Name .. " " .. nth[i]
                    cooking = { it = it, total = cookTime(it), doneBefore = 0 }
                    local cur = cooking
                    runTag = tag .. ", " .. fmtTime(cur.total) .. " left"
                    -- live countdown: time left on this food (runs while a step is cooking, holds while walking),
                    -- on its row in the list and in the status; it stops at 0:00 when the food is done
                    task.spawn(function()
                        while alive() and cooking == cur do
                            local used = cur.doneBefore
                            if cur.stepStart then
                                used += math.min(os.clock() - cur.stepStart, cur.stepDur)
                            end
                            local text = fmtTime(math.max(cur.total - used, 0)) .. " left"
                            runTag = tag .. ", " .. text
                            pcall(function()
                                uiIdentity()
                                local frame = dropdownFrame()
                                local row = frame and frame.List:FindFirstChild(labelOf[it.Name] or "")
                                local timer = row and row:FindFirstChild("CookTimer")
                                if timer then
                                    timer.Text = text
                                end
                            end)
                            if baseStatus then
                                status(baseStatus)
                            end
                            task.wait(0.25)
                        end
                    end)
                    local ok, how = cookOne(it, alive)
                    cooking = nil
                    pcall(decorate) -- the row shows its cook time again
                    if ok then
                        done += 1
                        if how == "kept" then
                            -- Auto Store off: the food stays in hand, and no more ingredients can be taken while holding it
                            kept = it
                            break
                        end
                    else
                        failed += 1
                        task.wait(2)
                    end
                end
                if alive() then
                    if kept then
                        M.stop("Done: " .. kept.Name .. " cooked, in your hand (Auto Store is off)"
                            .. (#list > done + failed and ", the rest needs Auto Store on" or ""))
                    else
                        M.stop(("Done: %d cooked and stored%s"):format(done, failed > 0 and (", " .. failed .. " not") or ""))
                    end
                    setToggle(false)
                end
            end)
            if not ok then
                warn("[Legit Farm Job] auto cook: " .. tostring(err))
                if gen == myGen then
                    M.stop("Error, stopped")
                    setToggle(false)
                end
            end
        end)
    end

    function M.shutdown()
        popupsOn = false
        if on then
            M.stop()
        end
        on = false
        gen += 1
        updateQTE()
    end

    -- the game calls that build the food list drop this thread's identity; Rayfield needs it back
    function uiIdentity()
        if setIdentity and UI_IDENTITY then
            pcall(setIdentity, UI_IDENTITY)
        end
    end

    function M.buildUI(tab)
        local labels = loadFoods()
        uiIdentity()
        tab:CreateSection("Auto Cook")
        dropdown = tab:CreateDropdown({
            Name = "Food",
            Options = labels,
            CurrentOption = {},
            MultipleOptions = true,
            Flag = "LFJ_CookFood",
            Callback = function(option)
                local opts = type(option) == "table" and option or { option }
                table.clear(selected)
                for _, l in ipairs(opts) do
                    local it = byLabel[l]
                    if it then
                        selected[it.Name] = true
                    end
                end
                pcall(decorate) -- quantity boxes on the selected foods
            end,
        })
        toggleObj = tab:CreateToggle({
            Name = "Auto Cook",
            CurrentValue = false,
            Flag = "LFJ_AutoCook",
            Callback = function(v)
                if suppress then
                    return
                end
                if v then
                    M.start()
                elseif on then
                    M.stop("Idle")
                end
            end,
        })
        tab:CreateToggle({
            Name = "Auto Store",
            CurrentValue = true,
            Flag = "LFJ_CookAutoStore",
            Callback = function(v)
                autoStore = v
            end,
        })
        statusLabel = tab:CreateLabel("Status: Idle")
        tab:CreateSection("Cooking pop-ups")
        tab:CreateToggle({
            Name = "Auto Complete Cooking Popups",
            CurrentValue = false,
            Flag = "LFJ_CookPopups",
            Callback = function(v)
                popupsOn = v
                updateQTE()
            end,
        })
        decorate()
        -- the locks follow the cooking level
        task.spawn(function()
            while running do
                local s = cookSkill()
                if s ~= lastSkill then
                    lastSkill = s
                    pcall(decorate)
                end
                task.wait(2)
            end
        end)
    end

    return M
end)()

-- BFF Supermarket - Cashier (job id SupermarketCashier). Registers: Supermarket.Interior.CashierWorkstations; per register
-- BagHolder, Bags, DroppedFood ("I_Scan") and CashierGUI.Frame.Done. Bag boxes: Supermarket.Geometry.Crates "BagCrate".
NC.market = (function()
    local K = {}
    local JOB = "SupermarketCashier"
    local station -- the one register of this shift
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end

    local function alive()
        return running and farming
    end

    local function pause(a, b)
        local t = a + math.random() * (b - a)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < t do
            task.wait(0.03)
        end
    end

    local function waitUntil(cond, timeout)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.05)
        end
        return cond()
    end

    local function market()
        local env = workspace:FindFirstChild("Environment")
        local n = env
        for _, name in ipairs({ "Locations", "City", "Supermarket" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    -- the game's own interaction callback of an object (only the game's closures, checked like every other job)
    local function callback(obj, wanted)
        local reg = getInteractRegistry()
        local entry = reg and obj and reg[obj]
        local gens = entry and entry[1]
        for _, gen in ipairs(type(gens) == "table" and gens or {}) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == wanted and type(cb) == "function" then
                    return cb
                end
            end
        end
    end

    local function use(cb)
        if not cleanSafe(cb) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            outerSetStatus("Stopped: unsafe supermarket state")
            return false
        end
        pcall(cb)
        return true
    end

    local function floorAt(x, z, y)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        params.FilterDescendantsInstances = ignore
        local h = workspace:Raycast(Vector3.new(x, y + 6, z), Vector3.new(0, -14, 0), params)
        return h and h.Position
    end

    -- the cashier's spot: on the far side of the scanner from the customers (live: register 1 scanner 491.6,-710.8,
    -- customers at x 487-488, the shift started walking in at 497,-713)
    local function standOf(w)
        local scanner = w:FindFirstChild("Scanner")
        local cust = w:FindFirstChild("CustomerTarget_2") or w:FindFirstChild("CustomerTarget_1")
        if not (scanner and cust) then
            return nil
        end
        local d = Vector3.new(scanner.Position.X - cust.Position.X, 0, scanner.Position.Z - cust.Position.Z)
        d = d.Magnitude > 0.1 and d.Unit or Vector3.new(1, 0, 0)
        local p = scanner.Position + d * 3.6
        return floorAt(p.X, p.Z, scanner.Position.Y) or Vector3.new(p.X, scanner.Position.Y - 1.9, p.Z)
    end

    local function takenByOther(w)
        local u = w:FindFirstChild("InUse") and w.InUse.Value
        if typeof(u) == "Instance" and u ~= LocalPlayer and u.Parent == Players then
            return true
        end
        local sp = standOf(w)
        for _, plr in ipairs(Players:GetPlayers()) do
            local r = plr ~= LocalPlayer and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
            if r and sp and (Vector3.new(r.Position.X, 0, r.Position.Z) - Vector3.new(sp.X, 0, sp.Z)).Magnitude < 4 then
                return true
            end
        end
        return false
    end

    -- one of the 4 registers at random (a free one), kept for the whole shift
    local function pickStation()
        local sm = market()
        local ws = sm and sm:FindFirstChild("Interior") and sm.Interior:FindFirstChild("CashierWorkstations")
        local free = {}
        for _, w in ipairs(ws and ws:GetChildren() or {}) do
            if w:FindFirstChild("BagHolder") and w:FindFirstChild("DroppedFood") and not takenByOther(w) then
                table.insert(free, w)
            end
        end
        if #free == 0 then
            return nil
        end
        return free[math.random(#free)]
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    -- walking: the script's own walkTo (Humanoid:MoveTo along pathfinding waypoints, the next waypoint taken before
    -- the current one is reached, so it does not stop and start)
    local function walk(goal)
        for _ = 1, 3 do
            if not alive() then
                return false
            end
            local _, _, root = getChar()
            if root and flatDist(root.Position, goal) < 2 then
                return true
            end
            if walkTo(goal) then
                return true
            end
            task.wait(0.3)
        end
        local _, _, root = getChar()
        return root ~= nil and flatDist(root.Position, goal) < 3
    end

    local function openBag(w)
        for _, b in ipairs(w.Bags:GetChildren()) do
            if b.Transparency == 0 and #b:GetChildren() <= 3 then
                return b
            end
        end
    end

    local function equippedName()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e and tostring(e) or nil
    end

    -- the register is out of bags: the BAGS boxes ("BagCrate"), Take, back to the register, Restock
    local function refill(w, stand)
        local sm = market()
        local crates = sm and sm:FindFirstChild("Geometry") and sm.Geometry:FindFirstChild("Crates")
        local _, _, root = getChar()
        if not (crates and root) then
            return false
        end
        if equippedName() ~= "BFF Bags" then
            local list = {}
            for _, c in ipairs(crates:GetChildren()) do
                if c.Name == "BagCrate" then
                    table.insert(list, { c = c, d = (c:GetPivot().Position - root.Position).Magnitude })
                end
            end
            table.sort(list, function(a, b)
                return a.d < b.d
            end)
            local got = false
            for _, e in ipairs(list) do
                if not alive() or got then
                    break
                end
                local p = e.c:GetPivot().Position
                setStatus("Out of bags: walking to the BAGS boxes")
                for _, off in ipairs({ { 0, 3.5 }, { 3.5, 0 }, { -3.5, 0 }, { 0, -3.5 }, { 0, 5 }, { 5, 0 }, { -5, 0 }, { 0, -5 } }) do
                    local spot = floorAt(p.X + off[1], p.Z + off[2], p.Y)
                    if spot and math.abs(spot.Y - root.Position.Y + 3) < 2.5 and walk(spot) then
                        local cb = callback(e.c, "I_Take")
                        if cb then
                            setStatus("Taking bags")
                            pause(0.2, 0.4)
                            if not use(cb) then
                                return false
                            end
                            got = waitUntil(function()
                                return equippedName() == "BFF Bags"
                            end, 3)
                        end
                        break
                    end
                end
            end
            if not got then
                setStatus("Could not take bags, trying again")
                return false
            end
        end
        setStatus("Bringing the bags to the register")
        if not walk(stand) then
            return false
        end
        local before = w.BagsLeft.Value
        local cb
        waitUntil(function()
            cb = callback(w.BagHolder, "I_Restock")
            return cb ~= nil
        end, 3)
        if not cb then
            return false
        end
        setStatus("Restocking the bags")
        pause(0.2, 0.4)
        if not use(cb) then
            return false
        end
        return waitUntil(function()
            return w.BagsLeft.Value > before
        end, 4)
    end

    function K.step()
        if not farming then
            task.wait(0.3)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        if not (station and station.Parent) then
            -- back after Auto Farm was off: the register it worked at last, when its customer is still there (and no
            -- other player works it); otherwise one at random as before
            local last = K.last
            if last and last.Parent and last:FindFirstChild("Occupied") and last.Occupied.Value and not takenByOther(last) then
                station = last
            else
                station = pickStation()
            end
            K.last = station
            if not station then
                setStatus("No free register, waiting")
                task.wait(1.5)
                return
            end
        end
        local w = station
        local stand = standOf(w)
        if not stand then
            setStatus("Register not found, waiting")
            task.wait(1)
            return
        end
        if flatDist(root.Position, stand) > 3 then
            setStatus("Walking to the register")
            if not walk(stand) then
                setStatus("Can't reach the register, retrying")
                task.wait(1)
            end
            return
        end
        if not isWorkingJob(JOB) then
            -- the shift starts by itself at the register
            setStatus("Starting the shift at the register")
            waitUntil(function()
                return isWorkingJob(JOB)
            end, 3)
            return
        end
        local npc = w.Occupied.Value
        local items = w.DroppedFood:GetChildren()
        if w.BagsLeft.Value < 1 and not openBag(w) then
            if not refill(w, stand) then
                task.wait(1)
            end
            return
        end
        if not npc then
            setStatus("Waiting for customer")
            task.wait(0.3)
            return
        end
        local st = npc:FindFirstChild("Status")
        if not st then
            task.wait(0.2)
            return
        end
        if #items > 0 then
            -- 1. a bag (again when the open one is full: 3 items)
            if not openBag(w) then
                local cb = callback(w.BagHolder, "I_Take")
                if not cb then
                    setStatus("Waiting for a bag")
                    task.wait(0.3)
                    return
                end
                setStatus("Taking a bag")
                if not use(cb) then
                    return
                end
                waitUntil(function()
                    return openBag(w) ~= nil
                end, 3)
                pause(0.35, 0.6)
                return
            end
            -- 2. scan the items one by one, at a person's pace
            local scanned = st:FindFirstChild("ScannedObjects")
            local before = scanned and scanned.Value or 0
            for _, item in ipairs(items) do
                local cb = item.Parent and callback(item, "I_Scan")
                if cb then
                    setStatus("Scanning " .. item.Name)
                    if not use(cb) then
                        return
                    end
                    waitUntil(function()
                        return item.Parent == nil or (scanned and scanned.Value > before)
                    end, 3)
                    pause(0.45, 0.75)
                    return
                end
            end
            task.wait(0.2)
            return
        end
        -- 3. every item scanned and the customer has put everything down: Done
        local placed = st:FindFirstChild("PlacedObjects")
        local scanned = st:FindFirstChild("ScannedObjects")
        if st.Value == "placed" and placed and scanned and scanned.Value >= placed.Value then
            local done = w.Display:FindFirstChild("Screen") and w.Display.Screen:FindFirstChild("CashierGUI")
            done = done and done:FindFirstChild("Frame") and done.Frame:FindFirstChild("Done")
            local ok, conns = pcall(getconnections, done and done.Activated)
            local fn = ok and conns and conns[1] and conns[1].Function
            if not fn then
                task.wait(0.3)
                return
            end
            pause(0.4, 0.7)
            setStatus("Pressing Done")
            if not cleanSafe(fn) then
                use(fn) -- (stops Auto Farm with the unsafe status)
                return
            end
            task.spawn(function()
                pcall(fn)
            end)
            waitUntil(function()
                return w.Occupied.Value ~= npc or st.Value == "true" or st.Value == "false"
            end, 4)
            if st.Value == "false" then
                warn("[Legit Farm Job] supermarket: the order was not accepted")
                setStatus("Order not accepted, next customer")
            else
                setStatus("Order done")
            end
            waitUntil(function()
                return w.Occupied.Value ~= npc
            end, 6)
            return
        end
        setStatus("Waiting for the customer to put everything down")
        task.wait(0.2)
    end

    function K.stop()
        station = nil
    end

    return K
end)()

-- Hairdresser - Stylez Hair Studio (job id StylezHairdresser). Stations: StylezHairStudio.Interior.HairdresserWorkstations,
-- Mirror HairdresserGUI (Style / Color Next / Back, Done). The order is the customer's bubble: colour matched by tint,
-- style icons learned from the game's answer and saved in LFJ_HairIcons.json.
NC.hair = (function()
    local H = {}
    local JOB = "StylezHairdresser"
    local COLOR_ICON = "2132263837"
    local station
    -- set once the character stands at its station with the shift running: from then on it stays there (a customer at
    -- another station, e.g. one sent there by another player starting a shift, no longer moves it)
    local locked = false
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end

    local function alive()
        return running and farming
    end

    local function pause(a, b)
        local t = a + math.random() * (b - a)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < t do
            task.wait(0.03)
        end
    end

    local function waitUntil(cond, timeout)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.05)
        end
        return cond()
    end

    -- style icon -> style name (seen and matched live), plus whatever was learned from the game's answers
    local HttpService = game:GetService("HttpService")
    local FILE = "LFJ_HairIcons.json"
    local known = getgenv().LFJ_HairIcons
    if type(known) ~= "table" then
        known = { map = {}, wrong = {} }
        pcall(function()
            if isfile and isfile(FILE) then
                local t = HttpService:JSONDecode(readfile(FILE))
                if type(t) == "table" and type(t.map) == "table" then
                    known = { map = t.map, wrong = type(t.wrong) == "table" and t.wrong or {} }
                end
            end
        end)
        getgenv().LFJ_HairIcons = known
    end
    -- all 10 (3 matched by sight, 7 learned live from the game's answers; every one confirmed by an accepted haircut)
    for id, name in pairs({
        ["2134784092"] = "Afro", ["2134784330"] = "Bun", ["2134784513"] = "Charming", ["2134922767"] = "Combed",
        ["2134784698"] = "Curly", ["2134784889"] = "Headband", ["2134785130"] = "Long", ["2134785777"] = "Messy",
        ["2134785997"] = "Pigtails", ["2134786236"] = "Sideswept",
    }) do
        known.map[id] = known.map[id] or name
    end

    local function saveKnown()
        pcall(function()
            if writefile then
                writefile(FILE, HttpService:JSONEncode(known))
            end
        end)
    end

    local function studio()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "City", "StylezHairStudio" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    local function frameOf(w)
        local gui = w:FindFirstChild("Mirror") and w.Mirror:FindFirstChild("HairdresserGUI")
        return gui and gui:FindFirstChild("Frame")
    end

    -- the game's handler of a button (its Activated connection), only the game's own closure
    local function buttonFn(btn)
        local ok, conns = pcall(getconnections, btn and btn.Activated)
        local c = ok and conns and conns[1]
        return c and c.Function
    end

    -- mobile (the game's InputManager:GetInputType() is not "Default", seen live on Delta: "Touch"): the mirror's buttons
    -- get no handlers; the game registers a job interaction on the Workstation model instead, "T_ChangeHair" (Style_Next),
    -- "T_ChangeHairColor" (Color_Next), "B_Done" (Done), each callback calling the same doAction. Only used when the
    -- mirror's Done button has no handler, so PC is unchanged.
    local function mobileCb(w, key)
        local reg = getInteractRegistry()
        local entry = reg and reg[w]
        for _, gen in ipairs(type(entry) == "table" and type(entry[1]) == "table" and entry[1] or {}) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == key and type(cb) == "function" then
                    return cb
                end
            end
        end
    end

    -- the game's doAction state: current customer, style list, color list, current pick
    local function stateOf(w)
        local f = frameOf(w)
        local fn = buttonFn(f and f:FindFirstChild("Done")) or mobileCb(w, "B_Done")
        if not fn then
            return nil
        end
        local okU, ups = pcall(debug.getupvalues, fn)
        local doAction
        for _, v in pairs(okU and ups or {}) do
            if type(v) == "function" then
                doAction = v
            end
        end
        if not doAction then
            return nil
        end
        local st = {}
        for _, v in pairs(debug.getupvalues(doAction)) do
            if type(v) == "table" then
                if #v == 2 and type(v[1]) == "number" and type(v[2]) == "number" then
                    st.pick = v
                elseif typeof(v[1]) == "Instance" and v[1].Parent then
                    if v[1].Parent.Name == "Styles" then
                        st.styles = v
                    elseif v[1].Parent.Name == "Colors" then
                        st.colors = v
                    end
                end
            elseif typeof(v) == "Instance" and v.Name:find("Customer") then
                st.customer = v
            end
        end
        if st.pick and st.styles and st.colors then
            return st
        end
    end

    local function floorAt(x, z, y)
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        params.FilterDescendantsInstances = ignore
        local h = workspace:Raycast(Vector3.new(x, y + 6, z), Vector3.new(0, -14, 0), params)
        return h and h.Position
    end

    -- the hairdresser's spot: 3.5 studs behind the customer's stool (away from the mirror the customer faces)
    local function standOf(w)
        local stool, mirror = w:FindFirstChild("Stool"), w:FindFirstChild("Mirror")
        if not (stool and mirror) then
            return nil
        end
        local s = stool:GetPivot().Position
        local d = Vector3.new(s.X - mirror.Position.X, 0, s.Z - mirror.Position.Z)
        d = d.Magnitude > 0.1 and d.Unit or Vector3.new(0, 0, -1)
        local p = s + d * 3.5
        return floorAt(p.X, p.Z, s.Y) or Vector3.new(p.X, s.Y - 2, p.Z)
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    local function takenByOther(w)
        local u = w:FindFirstChild("InUse") and w.InUse.Value
        if typeof(u) == "Instance" and u ~= LocalPlayer and u.Parent == Players then
            return true
        end
        local sp = standOf(w)
        for _, plr in ipairs(Players:GetPlayers()) do
            local r = plr ~= LocalPlayer and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
            if r and sp and flatDist(r.Position, sp) < 4 then
                return true
            end
        end
        return false
    end

    local function pickStation()
        local s = studio()
        local ws = s and s:FindFirstChild("Interior") and s.Interior:FindFirstChild("HairdresserWorkstations")
        local free = {}
        for _, w in ipairs(ws and ws:GetChildren() or {}) do
            -- (the mirror's HairdresserGUI only exists once the shift has started, so it is not required here)
            if w:FindFirstChild("Mirror") and w:FindFirstChild("Stool") and w:FindFirstChild("Occupied") and not takenByOther(w) then
                table.insert(free, w)
            end
        end
        -- a customer already sitting and waiting (e.g. after Auto Farm was off and the job left): that station first
        for _, w in ipairs(free) do
            local npc = w.Occupied.Value
            local o = npc and npc:FindFirstChild("Order")
            if o and o.Value == "" then
                return w
            end
        end
        return #free > 0 and free[math.random(#free)] or nil
    end

    -- one continuous walk through all the given points (bottom opening, middle, station spot): every leg is planned
    -- first (PathfindingService), the waypoints are joined into one line, and the character follows it with
    -- Humanoid:MoveTo toward a point a little ahead on that line, so it never stops at a leg's end or a waypoint.
    -- Only when it makes no headway (stuck) is the rest planned again from where it is.
    local HAIR_AGENTS = {
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 1, AgentHeight = 5, AgentCanJump = false },
    }
    local function walkVia(points, retarget)
        for _ = 1, 3 do
            if not alive() then
                return false
            end
            local _, hum, root = getChar()
            if not (hum and root) then
                return false
            end
            local goal = points[#points]
            if flatDist(root.Position, goal) < 1.5 then
                return true
            end
            -- plan every remaining leg
            local line, from = { root.Position }, root.Position
            local legEnd = {}
            for li, g in ipairs(points) do
                legEnd[li] = #line
                if flatDist(from, g) > 1 then
                    local path
                    for _, cfg in ipairs(HAIR_AGENTS) do
                        local p = PathfindingService:CreatePath(cfg)
                        local ok = pcall(function()
                            p:ComputeAsync(from, g)
                        end)
                        if ok and p.Status == Enum.PathStatus.Success then
                            path = p
                            break
                        end
                    end
                    if not path then
                        return false
                    end
                    for i, wp in ipairs(path:GetWaypoints()) do
                        if i > 1 then
                            line[#line + 1] = wp.Position
                        end
                    end
                    from = g
                end
                legEnd[li] = #line
            end
            -- follow the line: aim 3 studs ahead of the character's place on it
            local seg, stuck = 1, false
            local ref, refT = root.Position, os.clock()
            local lastAim, lastMoveT, lastCheck = nil, 0, os.clock()
            while alive() do
                local p = root.Position
                if flatDist(p, goal) <= 1.2 then
                    break
                end
                -- the customer sat at another station while walking: that walk starts at once, still moving (no stop)
                if retarget and os.clock() - lastCheck > 0.25 then
                    lastCheck = os.clock()
                    if retarget() then
                        return "retarget"
                    end
                end
                while seg < #line - 1 do
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                    if t >= 1 or flatDist(p, b) <= 1.5 then
                        seg += 1
                    else
                        break
                    end
                end
                local a, b = line[seg], line[seg + 1] or line[seg]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                local cur, left, aim = a:Lerp(b, t), 3, line[#line]
                local k = seg
                while k < #line do
                    local nxt = line[k + 1]
                    local d = flatDist(cur, nxt)
                    if d >= left then
                        aim = cur:Lerp(nxt, d > 1e-6 and left / d or 1)
                        break
                    end
                    left -= d
                    cur = nxt
                    k += 1
                end
                if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.5 then
                    hum:MoveTo(aim)
                    lastAim, lastMoveT = aim, os.clock()
                end
                if os.clock() - refT > 0.9 then
                    if flatDist(p, ref) < 0.5 then
                        stuck = true
                        break
                    end
                    ref, refT = p, os.clock()
                end
                RunService.Heartbeat:Wait()
            end
            if not alive() then
                return false
            end
            if not stuck then
                -- the last 1.2 studs onto the spot itself
                hum:MoveTo(goal)
                local t0 = os.clock()
                while alive() and os.clock() - t0 < 1.5 and flatDist(root.Position, goal) > 0.8 do
                    RunService.Heartbeat:Wait()
                end
                return true
            end
            -- stuck: the legs not yet finished are planned again from here
            local rest = {}
            for li, g in ipairs(points) do
                if legEnd[li] > seg then
                    rest[#rest + 1] = g
                end
            end
            points = #rest > 0 and rest or { goal }
        end
        local _, _, root = getChar()
        return root ~= nil and flatDist(root.Position, points[#points]) < 3
    end

    -- the request in the customer's bubble: style icon id, color tint
    local function readRequest(npc)
        local head = npc and npc:FindFirstChild("Head")
        -- every bubble on the head (seen live after leaving and coming back: a leftover bubble without the icons next
        -- to the game's new one), else the customer's own icon frame
        local f
        for _, b in ipairs(head and head:GetChildren() or {}) do
            if b.Name == "ChatBubble" then
                f = b:FindFirstChild(" ", true)
                if f then
                    break
                end
            end
        end
        f = f or (npc and npc:FindFirstChild(" "))
        if not f then
            return nil
        end
        local styleId, tint
        for _, ic in ipairs(f:GetChildren()) do
            if ic:IsA("ImageLabel") and ic.Visible then
                local id = tostring(ic.Image):match("%d+")
                if id == COLOR_ICON then
                    tint = ic.ImageColor3
                elseif id then
                    styleId = id
                end
            end
        end
        if styleId and tint then
            return styleId, tint
        end
    end

    local function colorIndex(colors, tint)
        local best, bd
        for i, c in ipairs(colors) do
            local v = c.Value.Color
            local d = math.abs(v.R - tint.R) + math.abs(v.G - tint.G) + math.abs(v.B - tint.B)
            if not bd or d < bd then
                best, bd = i, d
            end
        end
        return best
    end

    -- the style for an icon: known, or the first style not yet tied to another icon and not already wrong for it
    local function styleIndex(styles, iconId)
        local name = known.map[iconId]
        if not name then
            local used = {}
            for _, n in pairs(known.map) do
                used[n] = true
            end
            local wrong = known.wrong[iconId] or {}
            for _, s in ipairs(styles) do
                if not used[s.Name] and not wrong[s.Name] then
                    name = s.Name
                    break
                end
            end
            if not name then
                for _, s in ipairs(styles) do
                    if not wrong[s.Name] then
                        name = s.Name
                        break
                    end
                end
            end
        end
        for i, s in ipairs(styles) do
            if s.Name == name then
                return i, known.map[iconId] ~= nil
            end
        end
        return 1, false
    end

    local function press(btn, mobileFn)
        local fn = buttonFn(btn) or mobileFn
        if not fn then
            return false
        end
        if not cleanSafe(fn) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            outerSetStatus("Stopped: unsafe hairdresser state")
            return false
        end
        task.spawn(function()
            pcall(fn)
        end)
        return true
    end

    -- arrows to the wanted index (the shorter way round), at a person's pace
    local function cycle(w, group, which, want)
        local f = frameOf(w)
        local g = f and f:FindFirstChild(group)
        for _ = 1, 15 do
            if not alive() then
                return false
            end
            local st = stateOf(w)
            if not st then
                return false
            end
            local cur, n = st.pick[which], which == 1 and #st.styles or #st.colors
            if cur == want then
                return true
            end
            local fwd = (want - cur) % n
            local btn = g and g:FindFirstChild(fwd <= n - fwd and "Next" or "Back")
            -- mobile: no button handlers, only the game's "Next" interaction (forward only)
            local mob = not buttonFn(btn) and mobileCb(w, group == "Style" and "T_ChangeHair" or "T_ChangeHairColor") or nil
            if not press(btn, mob) then
                return false
            end
            waitUntil(function()
                local s2 = stateOf(w)
                return s2 and s2.pick[which] ~= cur
            end, 1)
            pause(0.3, 0.5)
        end
        local st = stateOf(w)
        return st ~= nil and st.pick[which] == want
    end

    function H.step()
        if not farming then
            task.wait(0.3)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        if not (station and station.Parent) then
            locked = false
            station = pickStation()
            if not station then
                setStatus("No free station, waiting")
                task.wait(1.5)
                return
            end
        end
        -- the customer sits where the game sends it, not always at the station picked (seen: walking through the middle
        -- sent one to station 2 while station 4 was picked): with nobody at this station, a customer waiting at another
        -- station no other player works is served there instead - only on the way in, before the character has settled
        -- at its station
        local function switchToCustomer()
            if locked or station.Occupied.Value then
                return false
            end
            local ws = station.Parent
            for i, other in ipairs(ws and ws:GetChildren() or {}) do
                local npc2 = other ~= station and other:FindFirstChild("Occupied") and other.Occupied.Value
                local o2 = npc2 and npc2:FindFirstChild("Order")
                if o2 and o2.Value == "" and other:FindFirstChild("Mirror") and other:FindFirstChild("Stool") and not takenByOther(other) then
                    station = other
                    setStatus("Customer at station " .. i .. ", going there")
                    return true
                end
            end
            return false
        end
        switchToCustomer()
        local w = station
        local stand = standOf(w)
        if not stand then
            setStatus("Station not found, waiting")
            task.wait(1)
            return
        end
        if flatDist(root.Position, stand) > 2.5 then
            setStatus("Walking to the station")
            -- seen live: the waiting area is behind a partition (x ~ -60, z -324..-340) with an opening at each end; the
            -- path finder takes the top one, which runs past station 4's drawer, and the character got stuck there
            -- (-64,-319.5) every time. So from the waiting side it walks through the bottom opening (-61,-343) and the
            -- open middle of the studio (Interior.Floor's centre); every station's spot faces the middle
            local s = studio()
            local fl = s and s:FindFirstChild("Interior") and s.Interior:FindFirstChild("Floor")
            local mid = fl and floorAt(fl.Position.X, fl.Position.Z, stand.Y + 1)
            local via = {}
            if root.Position.X > -60 then
                local gate = floorAt(-61, -343, stand.Y + 1)
                if gate then
                    via[#via + 1] = gate
                end
            end
            if mid and flatDist(root.Position, mid) > 3 then
                via[#via + 1] = mid
            end
            via[#via + 1] = stand
            -- (one continuous walk, no stop at the opening or the middle)
            if not walkVia(via, switchToCustomer) then
                setStatus("Can't reach the station, retrying")
                task.wait(1)
            end
            return
        end
        if not isWorkingJob(JOB) then
            setStatus("Starting the shift at the station")
            waitUntil(function()
                return isWorkingJob(JOB)
            end, 3)
            return
        end
        locked = true
        local npc = w.Occupied.Value
        local order = npc and npc:FindFirstChild("Order")
        if not (npc and order and order.Value == "") then
            setStatus("Waiting for customer")
            task.wait(0.3)
            return
        end
        local st = stateOf(w)
        local styleId, tint = readRequest(npc)
        if not (st and st.customer == npc and styleId and tint) then
            setStatus("Reading the request")
            task.wait(0.2)
            return
        end
        local ci = colorIndex(st.colors, tint)
        local si, sure = styleIndex(st.styles, styleId)
        local styleName, colorName = st.styles[si].Name, st.colors[ci].Name
        setStatus("Request: " .. styleName .. (sure and "" or " (trying)") .. ", " .. colorName)
        pause(0.4, 0.7)
        if not cycle(w, "Style", 1, si) then
            task.wait(0.5)
            return
        end
        pause(0.2, 0.4)
        if not cycle(w, "Color", 2, ci) then
            task.wait(0.5)
            return
        end
        pause(0.4, 0.7)
        if not (npc.Parent and order.Value == "" and w.Occupied.Value == npc) then
            return
        end
        setStatus("Pressing Done")
        local f = frameOf(w)
        if not press(f and f:FindFirstChild("Done"), mobileCb(w, "B_Done")) then
            return
        end
        waitUntil(function()
            return order.Value ~= "" or w.Occupied.Value ~= npc
        end, 5)
        if order.Value == "true" then
            if not known.map[styleId] then
                known.map[styleId] = styleName
                saveKnown()
            end
            setStatus("Haircut done")
        elseif order.Value == "false" then
            if not known.map[styleId] then
                known.wrong[styleId] = known.wrong[styleId] or {}
                known.wrong[styleId][styleName] = true
                saveKnown()
            elseif known.map[styleId] == styleName then
                warn("[Legit Farm Job] hairdresser: " .. styleName .. " / " .. colorName .. " was not accepted")
            end
            setStatus("Haircut not accepted, next customer")
        end
        waitUntil(function()
            return w.Occupied.Value ~= npc
        end, 6)
    end

    function H.stop()
        station = nil
        locked = false
    end

    return H
end)()

-- Fisherman - Fishing Hut (job id HutFisherman). Cast / Pull are the Fishing Rod's own hotbar function; Cast needs water
-- 12 studs ahead. A bite is the rod's "Pos" dropping 1 stud under the surface; a Pull then catches the fish.
NC.fish = (function()
    local F = {}
    local JOB = "HutFisherman"
    local WATER_DIR = Vector3.new(-1, 0, 0)
    local AGENTS = {
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 1, AgentHeight = 5, AgentCanJump = false },
    }
    local spot, watchRod, watchConn, baseY, pulled, castAt
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end

    local function alive()
        return running and farming and isWorkingJob(JOB)
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    local function rodData()
        local ed = HotbarUI.EquipData
        if type(ed) == "table" and ed.Name == "Fishing Rod" and type(ed.Function) == "function" then
            return ed
        end
    end

    local function caught()
        local ok, n = pcall(function()
            return JobHandler:GetCurJobModule().TasksPerformed
        end)
        return ok and tonumber(n) or 0
    end

    -- the rod's own Cast / Pull (only the game's closure)
    local function use(ed)
        if not cleanSafe(ed.Function) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            outerSetStatus("Stopped: unsafe fishing state")
            return false
        end
        task.spawn(function()
            pcall(ed.Function)
        end)
        return true
    end

    -- the bobber going under: pulled the moment the rod's Pos drops under the water surface it landed on
    local function watch()
        local char = LocalPlayer.Character
        local rod = char and char:FindFirstChild("Fishing Rod")
        if rod == watchRod and watchConn then
            return
        end
        if watchConn then
            watchConn:Disconnect()
            watchConn = nil
        end
        watchRod = rod
        local pos = rod and rod:FindFirstChild("Pos")
        if not pos then
            return
        end
        watchConn = pos.Changed:Connect(function(v)
            if not (running and farming) then
                return
            end
            if v.X == 0 and v.Y == 0 and v.Z == 0 then
                baseY = nil -- line pulled in
                return
            end
            if not baseY then
                baseY = v.Y -- where the bobber landed (the water surface)
                return
            end
            if v.Y < baseY - 0.5 and not pulled then
                local ed = rodData()
                if ed and ed.Title == "I_Pull" then
                    pulled = true
                    use(ed)
                end
            end
        end)
    end

    -- the shore spot: going from the hut toward the water, the first sand spot the game's cast ray reaches water from,
    -- 2 studs further (live: x -340, the water starts at -348)
    local function findSpot()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "Beach", "FishingHut", "Origin" }) do
            n = n and n:FindFirstChild(name)
        end
        if not n then
            return nil
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.IgnoreWater = false
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        params.FilterDescendantsInstances = ignore
        local base = n.Position - Vector3.new(0, 0, 3)
        for k = 20, 140 do
            local p = base + WATER_DIR * k
            local g = workspace:Raycast(Vector3.new(p.X, 60, p.Z), Vector3.new(0, -120, 0), params)
            if g and g.Instance == workspace.Terrain then
                if g.Material == Enum.Material.Water then
                    return nil
                end
                local a = Vector3.new(p.X, g.Position.Y + 3, p.Z) + WATER_DIR * 12
                local w = workspace:Raycast(a, Vector3.new(0, -20, 0), params)
                if w and w.Instance == workspace.Terrain and w.Material == Enum.Material.Water then
                    -- on toward the water to the last sand before it (live: sand -347, water from -348), half a stud
                    -- back from it: right where the sand meets the water, so the cast lands well out in the water
                    local last = g.Position
                    for s = 0.5, 30, 0.5 do
                        local q = p + WATER_DIR * s
                        local g2 = workspace:Raycast(Vector3.new(q.X, 60, q.Z), Vector3.new(0, -120, 0), params)
                        if not g2 or g2.Material == Enum.Material.Water then
                            break
                        end
                        last = g2.Position
                    end
                    return last - WATER_DIR * 0.5
                end
            end
        end
    end

    -- walking: Humanoid:MoveTo toward a point 2 studs ahead on the pathfinding line (out of the hut door, along the dock,
    -- down the stair platform, over the sand), so it never stops at a waypoint; no headway for 0.9 s -> planned again
    local function planPath(from, goal)
        for _, cfg in ipairs(AGENTS) do
            local p = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                p:ComputeAsync(from, goal)
            end)
            if ok and p.Status == Enum.PathStatus.Success then
                local wps = p:GetWaypoints()
                local jump = false
                for _, w in ipairs(wps) do
                    if w.Action == Enum.PathWaypointAction.Jump then
                        jump = true
                    end
                end
                if not jump and #wps > 0 and flatDist(wps[#wps].Position, goal) < 3 then
                    return wps
                end
            end
        end
    end

    local function walk(goal)
        for _ = 1, 4 do
            if not alive() then
                return false
            end
            local _, hum, root = getChar()
            if not (hum and root) then
                return false
            end
            if flatDist(root.Position, goal) <= 1.2 then
                return true
            end
            local wps = planPath(root.Position, goal)
            if not wps then
                return false
            end
            local line = { root.Position }
            for i = 2, #wps do
                line[#line + 1] = wps[i].Position
            end
            local seg, stuck = 1, false
            local ref, refT = root.Position, os.clock()
            local lastAim, lastMoveT = nil, 0
            while alive() do
                local p = root.Position
                if flatDist(p, goal) <= 1.2 then
                    break
                end
                while seg < #line - 1 do
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                    if t >= 1 or flatDist(p, b) <= 1.2 then
                        seg += 1
                    else
                        break
                    end
                end
                local a, b = line[seg], line[seg + 1] or line[seg]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                local cur, left, aim = a:Lerp(b, t), 2, line[#line]
                local k = seg
                while k < #line do
                    local nxt = line[k + 1]
                    local d = flatDist(cur, nxt)
                    if d >= left then
                        aim = cur:Lerp(nxt, d > 1e-6 and left / d or 1)
                        break
                    end
                    left -= d
                    cur = nxt
                    k += 1
                end
                if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.5 then
                    hum:MoveTo(aim)
                    lastAim, lastMoveT = aim, os.clock()
                end
                if os.clock() - refT > 0.9 then
                    if flatDist(p, ref) < 0.5 then
                        stuck = true
                        break
                    end
                    ref, refT = p, os.clock()
                end
                RunService.Heartbeat:Wait()
            end
            if not stuck then
                return alive() and flatDist(root.Position, goal) <= 1.5
            end
        end
        return false
    end

    -- turned toward the water by a short step that way (the cast goes where the character faces)
    local function face()
        local _, hum, root = getChar()
        if not (hum and root) or root.CFrame.LookVector:Dot(WATER_DIR) > 0.95 then
            return
        end
        hum:MoveTo(root.Position + WATER_DIR * 1.5)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < 1 and root.CFrame.LookVector:Dot(WATER_DIR) < 0.95 do
            RunService.Heartbeat:Wait()
        end
        hum:MoveTo(root.Position)
    end

    function F.step()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(JOB) then
            setStatus("Start the Fisherman job first")
            task.wait(1)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        local ed = rodData()
        if not ed then
            setStatus("Waiting for the Fishing Rod")
            task.wait(0.3)
            return
        end
        watch()
        spot = spot or findSpot()
        if not spot then
            setStatus("No fishing spot found, waiting")
            task.wait(2)
            return
        end
        if flatDist(root.Position, spot) > 2.5 then
            if ed.Title == "I_Pull" then
                pulled = true
                use(ed) -- the line comes in before walking
                task.wait(1.5)
                return
            end
            setStatus("Walking to the water")
            if walk(spot) then
                face()
            elseif farming then
                setStatus("Can't reach the water, retrying")
                spot = nil
                task.wait(1)
            end
            return
        end
        if ed.Title == "I_Cast" then
            face()
            setStatus("Casting")
            baseY, pulled = nil, false
            if not use(ed) then
                return
            end
            local t0 = os.clock()
            while alive() and os.clock() - t0 < 2.5 and ed.Title == "I_Cast" and HotbarUI.EquipData == ed do
                task.wait()
            end
            if ed.Title == "I_Cast" and HotbarUI.EquipData == ed then
                -- the cast did not reach water from here: 1.5 studs closer to it (never into it)
                spot = spot + WATER_DIR * 1.5
                hum:MoveTo(spot)
                local t1 = os.clock()
                while alive() and os.clock() - t1 < 1.5 and flatDist(root.Position, spot) > 0.8 do
                    RunService.Heartbeat:Wait()
                end
            end
            castAt = os.clock()
            return
        end
        if ed.Title == "I_Pull" then
            setStatus(string.format("Waiting for a bite (%d caught)", caught()))
            if not pulled and castAt and os.clock() - castAt > 60 then
                pulled = true
                use(ed) -- no bite for a minute: in and cast again
            end
            task.wait()
            return
        end
        task.wait() -- the cast / pull animation is playing
    end

    function F.stop()
        if watchConn then
            watchConn:Disconnect()
            watchConn = nil
        end
        watchRod, spot, baseY, pulled, castAt = nil, nil, nil, nil, nil
    end

    return F
end)()

-- Mechanic - Mike's Motors (job id MikesMechanic). Stations: MikesMotors.Interior.MechanicWorkstations; TireRacks,
-- PaintingEquipment and OilCans ("I_Take"); Done is the Display's MechanicGUI.Frame.Done. The order is the customer's bubble.
-- A customer is sent to a station within ~9.3 studs of its CustomerTarget, so walking keeps KEEP studs from other stations.
NC.mech = (function()
    local M = {}
    local JOB = "MikesMechanic"
    local COLOR_ICON = "2132263837"
    local WHEEL_ICON = { ["12137510276"] = "Classic", ["12137513113"] = "Moped", ["12137509899"] = "Bloxster" }
    local KEEP = 10.5
    -- a wide agent first: the path keeps clear of the drawers, stools, racks and bikes (seen live: brushing past them made
    -- the character stop and start)
    -- (radius 1.5 first: the player's way between station 1's drawer and the Classic rack is 3.8 studs wide, a radius 2
    -- agent did not fit and was sent round the far side of the rack into it)
    local AGENTS = {
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 2, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 1, AgentHeight = 5, AgentCanJump = false },
    }
    local station
    local standCache, warmed = {}, {}
    local orders = setmetatable({}, { __mode = "k" }) -- customer -> its request, read once from the bubble
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end

    local function alive()
        return running and farming and isWorkingJob(JOB)
    end

    local function pause(a, b)
        local t = a + math.random() * (b - a)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < t do
            task.wait(0.03)
        end
    end

    local function waitUntil(cond, timeout)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.05)
        end
        return cond()
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    local function interior()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "City", "MikesMotors", "Interior" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    -- station 1 is the one next to the tire racks (largest X), then on along the row
    local function stations()
        local I = interior()
        local ws = I and I:FindFirstChild("MechanicWorkstations")
        local list = {}
        for _, w in ipairs(ws and ws:GetChildren() or {}) do
            if w:FindFirstChild("CustomerTarget") and w:FindFirstChild("Lift") and w:FindFirstChild("Occupied") then
                table.insert(list, w)
            end
        end
        table.sort(list, function(a, b)
            return a.CustomerTarget.Position.X > b.CustomerTarget.Position.X
        end)
        return list
    end

    -- the game's own interaction callback of an object (only the game's closures, checked like every other job)
    local function callback(obj, wanted)
        local reg = getInteractRegistry()
        local entry = reg and obj and reg[obj]
        local gens = entry and entry[1]
        for _, gen in ipairs(type(gens) == "table" and gens or {}) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == wanted and type(cb) == "function" then
                    return cb
                end
            end
        end
    end

    local function use(cb)
        if not cleanSafe(cb) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            outerSetStatus("Stopped: unsafe mechanic state")
            return false
        end
        task.spawn(function()
            pcall(cb)
        end)
        return true
    end

    local function equipped()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e or nil
    end

    local function ignoreList()
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        return ignore
    end

    -- a free floor spot (nothing solid where the character would stand)
    -- the garage floor's height (the tire racks stand on it: live 0.41, the floor 0.50)
    local floorRef
    local function freeFloor(p, room)
        if not floorRef then
            local I = interior()
            local r = I and I:FindFirstChild("TireRacks") and I.TireRacks:GetChildren()[1]
            floorRef = r and r:GetPivot().Position.Y
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignoreList()
        local h = workspace:Raycast(Vector3.new(p.X, p.Y + 6, p.Z), Vector3.new(0, -14, 0), params)
        -- only the floor itself: a hit on top of a rack / table / stool is no spot to walk to (seen live: a corridor point
        -- on top of the Classic rack, the walk aimed at it and stood still)
        if not h or (floorRef and h.Position.Y > floorRef + 1.2) then
            return nil
        end
        local op = OverlapParams.new()
        op.FilterType = Enum.RaycastFilterType.Exclude
        op.FilterDescendantsInstances = params.FilterDescendantsInstances
        op.RespectCanCollide = true
        -- (room: the free width around the spot; walk points get 3.6 so nothing stands right next to them)
        local wdt = room or 2.4
        if #workspace:GetPartBoundsInBox(CFrame.new(h.Position + Vector3.new(0, 2.6, 0)), Vector3.new(wdt, 4, wdt), op) > 0 then
            return nil
        end
        return h.Position
    end

    local function takenByOther(w)
        local u = w:FindFirstChild("InUse") and w.InUse.Value
        if typeof(u) == "Instance" and u ~= LocalPlayer and u.Parent == Players then
            return true
        end
        for _, plr in ipairs(Players:GetPlayers()) do
            local r = plr ~= LocalPlayer and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
            if r and flatDist(r.Position, w.CustomerTarget.Position) < 10 then
                return true
            end
        end
        return false
    end

    -- closest flat distance of a point to the CustomerTarget of every station except `own`
    local function nearOther(p, own, list)
        local best = math.huge
        for _, w in ipairs(list) do
            if w ~= own then
                best = math.min(best, flatDist(p, w.CustomerTarget.Position))
            end
        end
        return best
    end

    -- the mechanic's spot: beside the lift on the customer's side of the bike, where the player stands working it by hand
    -- (watched live at station 1: 284.2,-305.3 = 3.7 studs beside the lift's middle, 1.1 toward the customer), within reach
    -- of the Done check (10 studs of the CustomerTarget); where that is too close to another station, the nearest spot that
    -- keeps clear of it
    local function standOf(w, list)
        if standCache[w] then
            return standCache[w]
        end
        local lc, ls = w.Lift:GetBoundingBox()
        local ct = w.CustomerTarget.Position
        local best, bestScore
        for _, side in ipairs({ 1, -1 }) do
            for _, dz in ipairs({ -1.1, 0, 1.5, 3 }) do
                local p = lc.Position + lc.RightVector * side * (ls.X / 2 + 2.45) + lc.LookVector * dz
                local f = freeFloor(Vector3.new(p.X, ct.Y, p.Z))
                if f and flatDist(f, ct) <= 8.5 then
                    local clear = nearOther(f, w, list)
                    local score = clear >= KEEP + 0.5 and 100 - math.abs(dz + 1.1) + math.min(clear, 30) * 0.01 or clear
                    if not bestScore or score > bestScore then
                        best, bestScore = f, score
                    end
                end
            end
        end
        standCache[w] = best
        return best
    end

    -- in front of a rack (racks face their LookVector), or on the room side of a table item (paint, oil)
    local function rackStand(rack)
        local cf, sz = rack:GetBoundingBox()
        local look = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
        look = look.Magnitude > 0.01 and look.Unit or Vector3.new(-1, 0, 0)
        for _, d in ipairs({ 2, 2.6, 3.2 }) do
            local f = freeFloor(cf.Position + look * (sz.Z / 2 + d))
            if f then
                return f
            end
        end
    end

    local function tableStand(item, list)
        local p = item:GetPivot().Position
        local c = Vector3.zero
        for _, w in ipairs(list) do
            c += w.CustomerTarget.Position
        end
        c /= math.max(#list, 1)
        local d = Vector3.new(c.X - p.X, 0, c.Z - p.Z)
        d = math.abs(d.X) > math.abs(d.Z) and Vector3.new(math.sign(d.X), 0, 0) or Vector3.new(0, 0, math.sign(d.Z))
        for _, k in ipairs({ 3.2, 3.8, 4.4 }) do
            local f = freeFloor(p + d * k)
            if f then
                return f, d
            end
        end
    end

    -- Walking: the path (PathfindingService) is only used when every point on it keeps KEEP studs from the other stations
    -- (a point already closer at the start may not get closer); otherwise it goes along the wall corridor
    -- and never over the lift pad of a station it does not work at (seen live: walking over station 1's pad with a wheel
    -- started station 1 and sent a customer there), whoever works it; a pad it already stands on may be walked off
    local pads = {} -- every station's lift footprint { w, cf, size }, set each step
    local function onPad(p, own, skip)
        for _, pd in ipairs(pads) do
            if pd.w ~= own and pd ~= skip then
                local rel = pd.cf:PointToObjectSpace(p)
                if math.abs(rel.X) < pd.size.X / 2 + 1.5 and math.abs(rel.Z) < pd.size.Z / 2 + 1.5 then
                    return pd
                end
            end
        end
    end

    local function pathOK(wps, own, list, from)
        local startPad = onPad(from, own)
        for i = 2, #wps do
            if wps[i].Action == Enum.PathWaypointAction.Jump then
                return false
            end
            local a, b = wps[i - 1].Position, wps[i].Position
            local n = math.max(1, math.ceil(flatDist(a, b)))
            for k = 0, n do
                local p = a:Lerp(b, k / n)
                if onPad(p, own, startPad) then
                    return false
                end
                for _, w in ipairs(list) do
                    if w ~= own then
                        local ct = w.CustomerTarget.Position
                        if flatDist(p, ct) < math.min(KEEP, flatDist(from, ct) - 0.05) then
                            return false
                        end
                    end
                end
            end
        end
        return true
    end

    -- straight when the way is clear (a character-sized box cast along it hits nothing solid): walked like a player walks.
    -- Seen live: between station 1's drawer and the Classic rack the floor is open (x 288-291), yet every path agent was
    -- routed round the far side of the rack and into it
    local function straight(from, to, own, list)
        local d = Vector3.new(to.X - from.X, 0, to.Z - from.Z)
        if d.Magnitude < 0.5 then
            return { from, to }
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignoreList()
        params.RespectCanCollide = true
        local y = (floorRef or math.min(from.Y, to.Y)) + 2.6
        local ok, hit = pcall(function()
            return workspace:Blockcast(CFrame.new(from.X, y, from.Z), Vector3.new(2.2, 3.6, 2.2), d, params)
        end)
        if not ok or hit then
            return nil
        end
        local wps = {
            { Position = Vector3.new(from.X, from.Y, from.Z), Action = Enum.PathWaypointAction.Walk },
            { Position = Vector3.new(to.X, to.Y, to.Z), Action = Enum.PathWaypointAction.Walk },
        }
        if not pathOK(wps, own, list, from) then
            return nil
        end
        return { from, to }
    end

    local function plan(from, to, own, list)
        local s = straight(from, to, own, list)
        if s then
            return s
        end
        for _, cfg in ipairs(AGENTS) do
            local p = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                p:ComputeAsync(from, to)
            end)
            if ok and p.Status == Enum.PathStatus.Success then
                local wps = p:GetWaypoints()
                if #wps > 0 and flatDist(wps[#wps].Position, to) < 3 and pathOK(wps, own, list, from) then
                    local pts = {}
                    for _, wp in ipairs(wps) do
                        pts[#pts + 1] = wp.Position
                    end
                    return pts
                end
            end
        end
    end

    local corridorZ, wallSign = nil, 1
    -- the whole line from `from` to `to`: straight when it keeps away from the other stations, else via the corridor
    local function route(from, to, own, list)
        -- to / from the paint table and the oil cans (by the wall) it always goes round by the wall, never across the middle
        -- of the garage (the player's green path); the way back is the same way
        -- (a spot on the wall side of the corridor line is the paint table / oil cans)
        local wall = corridorZ ~= nil and ((to.Z - corridorZ) * wallSign > 2 or (from.Z - corridorZ) * wallSign > 2)
        if not wall then
            local direct = plan(from, to, own, list)
            if direct or not corridorZ then
                return direct
            end
        end
        local line = { from }
        -- a corridor point on free floor with room around it (seen live: a stool stands in the wall line at x 282-286 and
        -- the Classic rack from x 290; walking to a point next to the rack ran the character into it). The line moves
        -- toward the wall beside the drawers of stations 2 / 3, like the player's own (z -294 by the racks, -291.6 there)
        local function corridorAt(x, y)
            for _, dx in ipairs({ 0, -1.5, 1.5, -3, 3, -4.5, 4.5, -6, 6 }) do
                for _, dz in ipairs({ 0, 1, 2, -1 }) do
                    local f = freeFloor(Vector3.new(x + dx, y, corridorZ + dz), 3.6)
                    if f then
                        return f
                    end
                end
            end
            return Vector3.new(x, y, corridorZ)
        end
        -- into / out of a spot from its open side (seen live: station 1 reached between its lift and its drawer came 10.45
        -- studs from station 2; round the drawer's far side it is 13.6): the spot itself first, then spots 4.5 studs around
        -- it, the one furthest from the other stations first
        -- (only spots clear of the other stations, the one on the way to `toward` first, so it is no detour)
        local function sides(p, toward)
            local out = {}
            for k = 0, 7 do
                local a = k * math.pi / 4
                local f = freeFloor(p + Vector3.new(math.cos(a) * 4.5, 0, math.sin(a) * 4.5))
                if f and nearOther(f, own, list) >= KEEP then
                    table.insert(out, { p = f, s = flatDist(f, toward) })
                end
            end
            table.sort(out, function(x, y)
                return x.s < y.s
            end)
            table.insert(out, 1, { p = p })
            -- the station's own spot is left / reached on its open side, straight out from the lift (the player's green path
            -- at station 1: out past the drawer's far end, never between the lift and the drawer)
            local mine = own and standCache[own]
            if mine and flatDist(p, mine) < 2 then
                local lc = own.Lift:GetBoundingBox()
                local outward = Vector3.new(p.X - lc.Position.X, 0, p.Z - lc.Position.Z)
                if outward.Magnitude > 0.1 then
                    -- (out from the lift and toward the wall, like the player: station 1 284,-305 -> 288.9,-301.8; straight
                    -- out from the lift is where the customers queue and stand in the way)
                    local f = freeFloor(p + outward.Unit * 5 + Vector3.new(0, 0, wallSign * 3.5), 3.6)
                    if f and nearOther(f, own, list) >= KEEP and not onPad(f, own) then
                        table.insert(out, 1, { p = f })
                    end
                end
            end
            return out
        end
        local legs = {}
        local function legTo(a, b)
            if flatDist(a, b) <= 1 then
                return { a }
            end
            return plan(a, b, own, list)
        end
        local function add(leg)
            for k = 2, #leg do
                line[#line + 1] = leg[k]
            end
        end
        -- out: from -> (side) -> corridor
        local exitC
        for i, d in ipairs(sides(from, to)) do
            if i > 5 then
                break
            end
            local c = corridorAt(d.p.X, d.p.Y)
            local l1 = legTo(from, d.p)
            local l2 = l1 and legTo(d.p, c)
            if l1 and l2 then
                table.insert(legs, l1)
                table.insert(legs, l2)
                exitC = c
                break
            end
        end
        if not exitC then
            return nil
        end
        -- in: corridor -> (side) -> to
        for i, a in ipairs(sides(to, exitC)) do
            if i > 5 then
                break
            end
            local c = corridorAt(a.p.X, a.p.Y)
            local l3 = legTo(exitC, c)
            local l4 = l3 and legTo(c, a.p)
            local l5 = l4 and legTo(a.p, to)
            if l3 and l4 and l5 then
                for _, leg in ipairs(legs) do
                    add(leg)
                end
                add(l3)
                add(l4)
                add(l5)
                return line
            end
        end
        return nil
    end

    -- planned once per pair of spots (bike <-> rack / paint / oil) and kept: a trip never stops to plan its way
    local routeCache = {}
    local function preplan(from, to, own, list)
        local key = string.format("%d,%d>%d,%d", math.floor(from.X + 0.5), math.floor(from.Z + 0.5), math.floor(to.X + 0.5), math.floor(to.Z + 0.5))
        for _, s in ipairs(list) do
            key ..= "|" .. math.floor(s.CustomerTarget.Position.X) -- (planned again when the stations kept away from change)
        end
        local h = routeCache[key]
        if h and (not h.done or h.line) then
            return h
        end
        h = { done = false }
        routeCache[key] = h
        task.spawn(function()
            local ok, line = pcall(route, from, to, own, list)
            h.line = ok and line or nil
            h.done = true
        end)
        return h
    end

    -- follows the line with Humanoid:MoveTo toward a point 3 studs ahead on it, so it never stops at a waypoint; returns
    -- once within `within` of the goal (still moving: the next walk takes over at once). No headway for 0.9 s -> planned again
    -- arrive (optional): done as soon as it is true, still walking (an item is taken once it is within reach)
    local function walk(goal, within, own, list, pre, abort, arrive)
        for attempt = 1, 4 do
            if not alive() or (abort and abort()) then
                return false
            end
            local _, hum, root = getChar()
            if not (hum and root) then
                return false
            end
            if flatDist(root.Position, goal) <= within or (arrive and arrive(root.Position)) then
                return true
            end
            local line
            if pre and attempt == 1 then
                local t0 = os.clock()
                while not pre.done and os.clock() - t0 < 3 do
                    RunService.Heartbeat:Wait()
                end
                line = pre.line
                if line and flatDist(line[1], root.Position) > 6 then
                    line = nil
                end
            end
            line = line or route(root.Position, goal, own, list)
            if not line then
                -- no way that keeps clear of the other stations from right here: a step toward the corridor, then again
                if corridorZ then
                    hum:MoveTo(Vector3.new(root.Position.X, root.Position.Y, root.Position.Z + math.sign(corridorZ - root.Position.Z) * 2))
                    task.wait(0.4)
                end
                continue
            end
            local seg, stuck = 1, false
            local ref, refT = root.Position, os.clock()
            local lastAim, lastMoveT = nil, 0
            while alive() and not (abort and abort()) do
                local p = root.Position
                if flatDist(p, goal) <= within or (arrive and arrive(p)) then
                    return true
                end
                while seg < #line - 1 do
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                    if t >= 1 or flatDist(p, b) <= 1.5 then
                        seg += 1
                    else
                        break
                    end
                end
                local a, b = line[seg], line[seg + 1] or line[seg]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                local cur, left, aim = a:Lerp(b, t), 3, line[#line]
                local k = seg
                while k < #line do
                    local nxt = line[k + 1]
                    local d = flatDist(cur, nxt)
                    if d >= left then
                        aim = cur:Lerp(nxt, d > 1e-6 and left / d or 1)
                        break
                    end
                    left -= d
                    cur = nxt
                    k += 1
                end
                -- a point ahead right where the character already is (waypoints bunched up) is no aim: on to the next waypoint,
                -- only ever forward along the line (seen live: aiming at its own spot it stood still; picking points either way
                -- made it twitch back and forth at a corner)
                if flatDist(p, aim) < 1.5 and flatDist(p, goal) > within then
                    if seg < #line - 1 then
                        seg += 1
                        aim = line[seg + 1]
                    else
                        aim = goal -- (the path ends a little short of the goal: straight on to it)
                    end
                end
                -- the game's take / bike actions end the current MoveTo (seen live: a 0.8 s stand after every wheel): it is given
                -- again the moment the character is not moving (its speed; MoveDirection reads 0 under MoveTo here, so going by it
                -- gave a new MoveTo every frame and the character twitched)
                local spd = Vector3.new(root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z).Magnitude
                if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.5
                    or (spd < 2 and os.clock() - lastMoveT > 0.15) then
                    hum:MoveTo(aim)
                    lastAim, lastMoveT = aim, os.clock()
                end
                if os.clock() - refT > 0.9 then
                    if flatDist(p, ref) < 0.5 then
                        stuck = true
                        break
                    end
                    ref, refT = p, os.clock()
                end
                RunService.Heartbeat:Wait()
            end
            if not stuck then
                return false
            end
            table.clear(routeCache) -- something stands in the way now: the kept ways are planned again
        end
        return false
    end

    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    -- the request in the customer's bubble, read once: { wheels = { front, back }, color = Color3?, oil = bool }
    local function readOrder(npc)
        local head = npc:FindFirstChild("Head")
        local f
        for _, b in ipairs(head and head:GetChildren() or {}) do
            if b.Name == "ChatBubble" then
                f = b:FindFirstChild(" ", true)
                if f then
                    break
                end
            end
        end
        f = f or npc:FindFirstChild(" ")
        if not f then
            return nil
        end
        local icons = {}
        for i, ic in ipairs(f:GetChildren()) do
            if ic:IsA("ImageLabel") and ic.Visible then
                table.insert(icons, { ic = ic, i = i })
            end
        end
        if #icons == 0 then
            return nil
        end
        table.sort(icons, function(a, b)
            if a.ic.LayoutOrder ~= b.ic.LayoutOrder then
                return a.ic.LayoutOrder < b.ic.LayoutOrder
            end
            if a.ic.AbsolutePosition.X ~= b.ic.AbsolutePosition.X then
                return a.ic.AbsolutePosition.X < b.ic.AbsolutePosition.X
            end
            return a.i < b.i
        end)
        local order = { wheels = {}, oil = false }
        for _, e in ipairs(icons) do
            local id = tostring(e.ic.Image):match("%d+")
            if id == COLOR_ICON then
                order.color = e.ic.ImageColor3
            elseif WHEEL_ICON[id] then
                table.insert(order.wheels, WHEEL_ICON[id])
            else
                order.oil = true
                order.oilIcon = id
            end
        end
        return order
    end

    local function describe(order)
        local out = {}
        for i, wt in ipairs(order.wheels) do
            table.insert(out, (i == 1 and "front " or "back ") .. wt)
        end
        if order.oil then
            table.insert(out, "oil")
        end
        if order.paint then
            table.insert(out, order.paint.Name .. " paint")
        end
        return table.concat(out, ", ")
    end

    local function paintFor(I, color)
        local best, bd
        for _, p in ipairs(I.PaintingEquipment:GetChildren()) do
            local can = p:FindFirstChild("Can")
            if can then
                local c = can.BrickColor.Color
                local d = math.abs(c.R - color.R) + math.abs(c.G - color.G) + math.abs(c.B - color.B)
                if not bd or d < bd then
                    best, bd = p, d
                end
            end
        end
        return best
    end

    -- the game's handler of the Done button (only the game's closure); mobile: the Screen's "B_Done" interaction
    local function pressDone(w)
        local screen = w:FindFirstChild("Display") and w.Display:FindFirstChild("Screen")
        local gui = screen and screen:FindFirstChild("MechanicGUI")
        local btn = gui and gui:FindFirstChild("Frame") and gui.Frame:FindFirstChild("Done")
        local ok, conns = pcall(getconnections, btn and btn.Activated)
        local fn = ok and conns and conns[1] and conns[1].Function or callback(screen, "B_Done")
        if not fn then
            return false
        end
        return use(fn)
    end

    -- one trip: walk to the item, take it, straight back to the bike (no stop) and use it on the bike
    local spent -- the item last used on the bike: the game takes it out of the hand a moment later, it is never used again
    local function trip(ctx, item, stand, isHeld, action)
        local w, npc, list, bike = ctx.w, ctx.npc, ctx.list, ctx.stand
        local function gone()
            return w.Occupied.Value ~= npc or npc.Parent == nil
        end
        local function held()
            local e = equipped()
            return e ~= nil and e ~= spent and isHeld()
        end
        if not held() then
            -- both legs are planned before setting off (the way back while walking there), so nothing stops to plan
            local _, _, r0 = getChar()
            local there = r0 and preplan(flatDist(r0.Position, bike) < 4 and bike or r0.Position, stand, w, list)
            local back = preplan(stand, bike, w, list)
            setStatus("Walking to the " .. ctx.label)
            -- taken from where the player takes it by hand (watched live: racks ~4 studs, oil ~4.6, paint ~6.4 from the item)
            local itemPos = item:GetPivot().Position
            local reach = ctx.label:find("paint", 1, true) and 5.5 or 4.5
            if not walk(stand, 1.6, w, list, there, gone, function(p)
                return flatDist(p, itemPos) <= reach
            end) then
                return false, gone() and "customer left" or "can't reach the " .. ctx.label
            end
            -- a wheel / painter the game is still putting away (it unequips 1 s / 3 s after the bike is done): by the time
            -- the item is reached it is gone; only something else still in hand is put away
            if not waitUntil(function()
                return equipped() == nil
            end, 1.5) then
                pcall(function()
                    JobHandler.Shared.EquipmentService:UnequipItem(LocalPlayer, nil, false)
                end)
                waitUntil(function()
                    return equipped() == nil
                end, 1.5)
            end
            local cb
            waitUntil(function()
                cb = callback(item, "I_Take")
                return cb ~= nil
            end, 2)
            if not cb then
                return false, "the " .. ctx.label .. " can't be taken"
            end
            setStatus("Taking the " .. ctx.label)
            -- at a person's pace, like the other jobs: a short stop at the item to take it (watched live: the player stands
            -- 0.4-1.0 s at the rack / paint / oil while taking)
            stopWalk()
            pause(0.25, 0.45)
            local _, _, rT = getChar()
            local takeDist = rT and flatDist(rT.Position, item:GetPivot().Position) or -1
            if not use(cb) then
                return false, "unsafe"
            end
            pause(0.2, 0.35)
            setStatus("Bringing the " .. ctx.label .. " to the bike")
            if not walk(bike, 1.6, w, list, back, gone) then
                return false, gone() and "customer left" or "can't reach the bike"
            end
            if not waitUntil(held, 2.5) then
                local e = equipped()
                return false, string.format("the %s did not come into the hand (holding %s %s, spent %s, taken %.1f studs away)",
                    ctx.label, tostring(e), tostring(e and e:GetAttribute("_wheelType")), tostring(e ~= nil and e == spent), takeDist)
            end
        elseif flatDist(select(3, getChar()).Position, bike) > 2 then
            if not walk(bike, 1.6, w, list, nil, gone) then
                return false, "can't reach the bike"
            end
        end
        local cb
        waitUntil(function()
            cb = callback(npc:FindFirstChild("Vehicle"), action)
            return cb ~= nil or gone()
        end, 2.5)
        if not cb then
            return false, gone() and "customer left" or action .. " not offered"
        end
        stopWalk()
        pause(0.2, 0.4)
        spent = equipped()
        if not use(cb) then
            return false, "unsafe"
        end
        -- a wheel is put on with the game's ReplaceMotorcycleWheel animation (1 s, measured live): the next walk starts once
        -- it has finished and the wheel is on (seen live: walking off at 0.9 s, 1.7 studs gone before the wheel was on)
        if action == "I_ChangeFrontWheel" or action == "I_ChangeBackWheel" then
            local _, hum = getChar()
            local animator = hum and hum:FindFirstChildOfClass("Animator")
            local function fitting()
                for _, tr in ipairs(animator and animator:GetPlayingAnimationTracks() or {}) do
                    if tr.Name == "ReplaceMotorcycleWheel" then
                        return true
                    end
                end
                return false
            end
            waitUntil(fitting, 0.5)
            waitUntil(function()
                return not fitting() and equipped() ~= spent
            end, 2)
            pause(0.1, 0.2)
        end
        return true
    end

    local function serve(w, npc, order, list)
        local I = interior()
        local bike = standOf(w, list)
        local steps = {}
        local function wheelHeld(wt)
            return function()
                local e = equipped()
                return e ~= nil and e:GetAttribute("_wheelType") == wt
            end
        end
        for i, wt in ipairs(order.wheels) do
            local rack = I.TireRacks:FindFirstChild(wt)
            table.insert(steps, { item = rack, stand = rack and rackStand(rack), held = wheelHeld(wt), label = wt .. " wheel",
                action = i == 1 and "I_ChangeFrontWheel" or "I_ChangeBackWheel" })
        end
        if order.oil then
            local _, _, root = getChar()
            local can, cd
            for _, c in ipairs(I.OilCans:GetChildren()) do
                local d = root and flatDist(c:GetPivot().Position, root.Position) or 0
                if not cd or d < cd then
                    can, cd = c, d
                end
            end
            table.insert(steps, { item = can, stand = can and tableStand(can, list), label = "oil", action = "I_FillOil",
                held = function()
                    return tostring(equipped()) == "Oil Can"
                end })
        end
        if order.paint then
            -- last: the game puts the painter away 3 s after spraying, which would also take away the next item
            table.insert(steps, { item = order.paint, stand = tableStand(order.paint, list), label = order.paint.Name .. " paint",
                action = "I_Paint", held = function()
                    local e = equipped()
                    local can = e and tostring(e) == "Spray Painter" and e:FindFirstChild("Can")
                    local mine = order.paint:FindFirstChild("Can")
                    return can ~= nil and mine ~= nil and can.BrickColor == mine.BrickColor
                end })
        end
        order.step = order.step or 1
        while order.step <= #steps do
            local s = steps[order.step]
            if not (s.item and s.stand) then
                return false, "no spot for the " .. s.label
            end
            local ok, why = trip({ w = w, npc = npc, list = list, stand = bike, label = s.label }, s.item, s.stand, s.held, s.action)
            if not ok then
                return false, why
            end
            order.step += 1
        end
        -- the game finishes the last change before the order counts (wheel 1 s, paint 3 s; seen live: Done pressed earlier
        -- was ignored or turned down): it is in hand until then
        setStatus("Finishing the bike")
        waitUntil(function()
            return equipped() == nil
        end, 4.5)
        local _, _, root = getChar()
        if root and flatDist(root.Position, bike) > 2 then
            walk(bike, 1.6, w, list)
        end
        pause(0.7, 1.1) -- a look at the finished bike before Done (the player: ~1.5 s)
        if w.Occupied.Value ~= npc then
            return false, "customer left"
        end
        setStatus("Pressing Done")
        local orderValue = npc:FindFirstChild("Order")
        if not pressDone(w) then
            return false, "no Done button"
        end
        waitUntil(function()
            return not orderValue or orderValue.Value ~= "" or w.Occupied.Value ~= npc
        end, 6)
        if orderValue and orderValue.Value == "" and w.Occupied.Value == npc then
            -- no answer: the game no longer counts what was done on this bike (seen live: a customer still there from
            -- before the shift started again). The request is done once more; still no answer -> wait for the next customer
            order.noAnswer = (order.noAnswer or 0) + 1
            order.step = 1
            if order.noAnswer >= 2 then
                order.dead = true
            end
            return false, "no answer to Done"
        end
        if orderValue and orderValue.Value == "false" then
            warn("[Legit Farm Job] mechanic: the order was not accepted (" .. describe(order)
                .. (order.oilIcon and (", oil icon " .. order.oilIcon) or "") .. ")")
            setStatus("Order not accepted, next customer")
        else
            setStatus("Order done")
        end
        waitUntil(function()
            return w.Occupied.Value ~= npc
        end, 6)
        return true
    end

    function M.step()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(JOB) then
            setStatus("Start the Mechanic - Mike's Motors job first")
            task.wait(1)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        local I = interior()
        local list = stations()
        if not (I and #list > 0 and I:FindFirstChild("TireRacks") and I:FindFirstChild("PaintingEquipment") and I:FindFirstChild("OilCans")) then
            setStatus("Waiting for the garage")
            task.wait(1)
            return
        end
        if not corridorZ then
            local p = I.PaintingEquipment:GetChildren()[1]
            local f, d
            if p then
                f, d = tableStand(p, list)
            end
            if f then
                corridorZ = f.Z + d.Z * 4.3 -- (watched live: the player walks the wall line at z -294 .. -291.6)
                wallSign = -d.Z
            end
        end
        -- station 1 unless another player works it; back to station 1 when it is free and this one has no customer
        -- the station it works is only given up when the game marks another player on it (InUse): another player just
        -- walking past (seen live with two accounts: the other one passing station 1 on its way to the racks, 2.2 studs from
        -- its customer spot) sent this one off to station 3
        local function usedByOther(s)
            local u = s:FindFirstChild("InUse") and s.InUse.Value
            return typeof(u) == "Instance" and u ~= LocalPlayer and u.Parent == Players
        end
        local mine = station and station.Parent and not usedByOther(station)
        if mine and not station.Occupied.Value then
            -- no customer here: a station before it in the order that is free is used instead
            for _, s in ipairs(list) do
                if s == station then
                    break
                end
                if not takenByOther(s) and standOf(s, list) then
                    mine = false
                    break
                end
            end
        end
        if not mine then
            local pick
            for _, w in ipairs(list) do
                if not takenByOther(w) and standOf(w, list) then
                    pick = w
                    break
                end
            end
            station = pick
        end
        local w = station
        if not w then
            setStatus("No free station, waiting")
            task.wait(1.5)
            return
        end
        local idx = table.find(list, w) or 0
        local stand = standOf(w, list)
        -- the stations walking keeps away from: the free ones only (a station another player works gets no customer
        -- from this character; seen live with a player at station 1: keeping away from it made 8 s detours to the racks)
        if #pads ~= #list then
            table.clear(pads)
            for _, s in ipairs(list) do
                local cf, size = s.Lift:GetBoundingBox()
                table.insert(pads, { w = s, cf = cf, size = size })
            end
        end
        local guarded = {}
        for _, s in ipairs(list) do
            if s == w or not takenByOther(s) then
                table.insert(guarded, s)
            end
        end
        list = guarded
        local npc = w.Occupied.Value
        if not npc then
            if flatDist(root.Position, stand) > 2 then
                setStatus("Walking to station " .. idx)
                if not walk(stand, 1.2, w, list) and farming then
                    setStatus("Can't reach station " .. idx .. ", retrying")
                    standCache[w] = nil
                    task.wait(1)
                end
                return
            end
            stopWalk()
            setStatus("Waiting for customer at station " .. idx)
            -- every way from this bike to the racks, paint and oil is planned while waiting (kept for the shift)
            -- (one at a time, so the client never plans many paths at once)
            if not warmed[w] then
                warmed[w] = true
                task.spawn(function()
                    for _, folder in ipairs({ "TireRacks", "PaintingEquipment", "OilCans" }) do
                        for _, it in ipairs(I[folder]:GetChildren()) do
                            local s = folder == "TireRacks" and rackStand(it) or tableStand(it, list)
                            for _, pair in ipairs(s and { { stand, s }, { s, stand } } or {}) do
                                local h = preplan(pair[1], pair[2], w, list)
                                while running and not h.done do
                                    task.wait(0.05)
                                end
                            end
                        end
                    end
                end)
            end
            task.wait(0.3)
            return
        end
        local orderValue = npc:FindFirstChild("Order")
        if not (orderValue and orderValue.Value == "") then
            setStatus("Waiting for the next customer")
            task.wait(0.3)
            return
        end
        local order = orders[npc]
        if not order then
            order = readOrder(npc)
            if not order then
                if flatDist(root.Position, stand) > 2 then
                    walk(stand, 1.2, w, list)
                end
                setStatus("Reading the request")
                task.wait(0.2)
                return
            end
            order.paint = order.color and paintFor(I, order.color)
            orders[npc] = order
            setStatus("Request: " .. describe(order))
            -- this order's ways (bike -> item -> bike) are planned now, one after another, while the request is read (seen
            -- live: a way to the wall still being planned when the walk started = a 0.9 s stand at the bike)
            do
                local items = {}
                for _, wt in ipairs(order.wheels) do
                    local rack = I.TireRacks:FindFirstChild(wt)
                    table.insert(items, rack and rackStand(rack))
                end
                if order.oil then
                    local can, cd
                    for _, c in ipairs(I.OilCans:GetChildren()) do
                        local d = flatDist(c:GetPivot().Position, root.Position)
                        if not cd or d < cd then
                            can, cd = c, d
                        end
                    end
                    table.insert(items, can and tableStand(can, list))
                end
                if order.paint then
                    table.insert(items, (tableStand(order.paint, list)))
                end
                local glist = list
                task.spawn(function()
                    for _, s in ipairs(items) do
                        for _, pair in ipairs({ { stand, s }, { s, stand } }) do
                            local h = preplan(pair[1], pair[2], w, glist)
                            while running and not h.done do
                                task.wait(0.03)
                            end
                        end
                    end
                end)
            end
            pause(0.6, 1) -- reading the request
        end
        if order.dead then
            setStatus("Customer is not answering, waiting for the next one")
            if flatDist(root.Position, stand) > 2 then
                walk(stand, 1.2, w, list)
            end
            task.wait(0.5)
            return
        end
        setStatus("Request: " .. describe(order))
        local ok, why = serve(w, npc, order, list)
        -- seen live: after the shift was started again the game refused every take (even its own E menu); leaving the job
        -- (the game's own teleport to the plot) and coming back (the game's own GoToWork) fixes it
        if not ok and tostring(why):find("did not come into the hand", 1, true) then
            M.takeFails = (M.takeFails or 0) + 1
        elseif ok then
            M.takeFails = 0
        end
        if (M.takeFails or 0) >= 3 and farming then
            M.takeFails = 0
            setStatus("Grabbing is not working: leaving the job and coming back")
            pcall(function()
                require(PlayerModules:WaitForChild("HouseHandler")):ToPlot(LocalPlayer)
            end)
            local t0 = os.clock()
            task.wait(2)
            while running and farming and os.clock() - t0 < 30 and JobHandler.Modules.LoadingHandler:IsLoadingAny() do
                task.wait(0.5)
            end
            task.wait(1)
            if running and farming then
                pcall(function()
                    JobHandler:GoToWork(JOB)
                end)
                t0 = os.clock()
                task.wait(2)
                while running and farming and os.clock() - t0 < 30 and not (isWorkingJob(JOB) and not JobHandler.Modules.LoadingHandler:IsLoadingAny()) do
                    task.wait(0.5)
                end
            end
            M.stop()
            return
        end
        if not ok and alive() then
            setStatus("Mechanic problem (" .. tostring(why) .. "), retrying")
            warn("[Legit Farm Job] mechanic: " .. tostring(why))
            task.wait(0.5)
        end
    end

    function M.stop()
        station = nil
        table.clear(standCache)
        table.clear(warmed)
        table.clear(routeCache)
        corridorZ, spent, wallSign = nil, nil, 1
    end

    return M
end)()

-- Stocker - BFF Supermarket (job id SupermarketStocker). Crates: Supermarket.Geometry.Crates "Crate" ("I_Take" in the stock
-- room); shelves: Supermarket.Interior.Shelves with IsEmpty ("I_Restock"). The shift ends off Supermarket.Exterior.Floor.
NC.stock = (function()
    local K = {}
    local JOB = "SupermarketStocker"
    local AGENTS = {
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 1, AgentHeight = 5, AgentCanJump = false },
    }
    local target -- the shelf being stocked now (one at a time)
    local routeCache = {}
    local nextPre -- { goal, h }: the way on, planned during the take / restock, used by the next walk
    local function preFor(goal, from, preplanFn)
        if nextPre and (Vector3.new(nextPre.goal.X, 0, nextPre.goal.Z) - Vector3.new(goal.X, 0, goal.Z)).Magnitude < 1 then
            local h = nextPre.h
            nextPre = nil
            return h
        end
        return preplanFn(from, goal)
    end
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end

    local function alive()
        return running and farming and isWorkingJob(JOB)
    end

    local function pause(a, b)
        local t = a + math.random() * (b - a)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < t do
            task.wait(0.03)
        end
    end

    local function waitUntil(cond, timeout)
        local t0 = os.clock()
        while alive() and os.clock() - t0 < timeout do
            if cond() then
                return true
            end
            task.wait(0.05)
        end
        return cond()
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    local function market()
        local n = workspace:FindFirstChild("Environment")
        for _, name in ipairs({ "Locations", "City", "Supermarket" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    -- the stock room: the same box test the game's own isInWarehouse does with the job's AreaBlock
    local function inStockRoom(p)
        local ok, inside = pcall(function()
            local ab = JobHandler:GetCurJobModule().AreaBlock
            local v = ab.CFrame:Inverse() * p
            return math.abs(v.X) < ab.Size.X * 0.5 and math.abs(v.Z) < ab.Size.Z * 0.5
        end)
        return ok and inside
    end

    -- on the shop's floor (Exterior.Floor: leaving it ends the shift), `inset` studs in from its edge
    local function onShopFloor(p, inset)
        local sm = market()
        local f = sm and sm:FindFirstChild("Exterior") and sm.Exterior:FindFirstChild("Floor")
        if not f then
            return true
        end
        return math.abs(p.X - f.Position.X) < f.Size.X * 0.5 - inset and math.abs(p.Z - f.Position.Z) < f.Size.Z * 0.5 - inset
    end

    local function callback(obj, wanted)
        local reg = getInteractRegistry()
        local entry = reg and obj and reg[obj]
        local gens = entry and entry[1]
        for _, gen in ipairs(type(gens) == "table" and gens or {}) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == wanted and type(cb) == "function" then
                    return cb
                end
            end
        end
    end

    local function use(cb)
        if not cleanSafe(cb) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            outerSetStatus("Stopped: unsafe stocker state")
            return false
        end
        task.spawn(function()
            pcall(cb)
        end)
        return true
    end

    local function holding()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and tostring(e) == "Food Crate"
    end

    local function handsFree()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and e == nil
    end

    local function ignoreList()
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        return ignore
    end

    -- a free floor spot near p (the floor itself - live 19.7 on the shop floor, 20.1 in the stock room - nothing solid where
    -- the character would stand)
    local function freeFloor(p)
        local sm = market()
        local fl = sm and sm:FindFirstChild("Exterior") and sm.Exterior:FindFirstChild("Floor")
        local floorY = fl and fl.Position.Y + fl.Size.Y / 2 or p.Y
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignoreList()
        local h = workspace:Raycast(Vector3.new(p.X, floorY + 6, p.Z), Vector3.new(0, -14, 0), params)
        if not h or math.abs(h.Position.Y - floorY) > 1.5 then
            return nil
        end
        local op = OverlapParams.new()
        op.FilterType = Enum.RaycastFilterType.Exclude
        op.FilterDescendantsInstances = params.FilterDescendantsInstances
        op.RespectCanCollide = true
        if #workspace:GetPartBoundsInBox(CFrame.new(h.Position + Vector3.new(0, 2.6, 0)), Vector3.new(2.4, 4, 2.4), op) > 0 then
            return nil
        end
        return h.Position
    end

    local function crates()
        local sm = market()
        local folder = sm and sm:FindFirstChild("Geometry") and sm.Geometry:FindFirstChild("Crates")
        local out = {}
        for _, c in ipairs(folder and folder:GetChildren() or {}) do
            if c.Name == "Crate" then
                table.insert(out, c)
            end
        end
        return out
    end

    local function emptyShelves()
        local sm = market()
        local folder = sm and sm:FindFirstChild("Interior") and sm.Interior:FindFirstChild("Shelves")
        local out = {}
        for _, s in ipairs(folder and folder:GetChildren() or {}) do
            local e = s:FindFirstChild("IsEmpty")
            if e and e.Value then
                table.insert(out, s)
            end
        end
        return out
    end

    -- where to stand for a crate: on the stock room floor beside it, the side nearest to `from`
    local function crateStand(crate, from)
        local p = crate:GetPivot().Position
        local best, bd
        for k = 0, 7 do
            local a = k * math.pi / 4
            local f = freeFloor(p + Vector3.new(math.cos(a) * 4, 0, math.sin(a) * 4))
            if f and inStockRoom(f) then
                local d = flatDist(f, from)
                if not bd or d < bd then
                    best, bd = f, d
                end
            end
        end
        return best
    end

    -- spots / shelves a walk could not reach (seen live: the side spot between two fridges by the back wall has free
    -- floor but no path in; the fridge's front does): left out for a while, the next side / shelf is used
    local badStand, badShelf = {}, setmetatable({}, { __mode = "k" })
    local function standKey(p)
        return math.floor(p.X + 0.5) .. "," .. math.floor(p.Z + 0.5)
    end

    -- where to stand for a shelf: in front of one of its sides, on the shop floor and outside the stock room, the one
    -- nearest to `from` (a wall behind a wall aisle is no spot: off the shop floor)
    -- (measured from the shelf's own surface, a ray toward it from 8 directions: the island aisles are 17 studs across and
    -- turned, their box put the spot 14 studs from the middle where Restock did nothing; 2.2 studs from the edge = 8.9 from
    -- the middle worked live). Returns the spot and the surface point it faces.
    local function shelfStand(shelf, from)
        local cf = shelf:GetBoundingBox()
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Include
        rp.FilterDescendantsInstances = { shelf }
        local best, bestHit, bd
        for k = 0, 7 do
            local a = k * math.pi / 4
            local d = Vector3.new(math.cos(a), 0, math.sin(a))
            local h = workspace:Raycast(cf.Position + d * 20, -d * 20, rp)
            if h then
                for _, gap in ipairs({ 2.2, 3 }) do
                    local f = freeFloor(h.Position + d * gap)
                    if f and onShopFloor(f, 2) and not inStockRoom(f) and not (badStand[standKey(f)] and badStand[standKey(f)] > os.clock()) then
                        local dist = flatDist(f, from)
                        if not bd or dist < bd then
                            best, bestHit, bd = f, h.Position, dist
                        end
                        break
                    end
                end
            end
        end
        return best, bestHit
    end

    -- Walking: PathfindingService waypoints followed with Humanoid:MoveTo toward a point 3 studs ahead, only ever forward
    -- along the line; MoveTo given again only when the character has stopped (its speed)
    local function plan(from, to)
        for _, cfg in ipairs(AGENTS) do
            local p = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                p:ComputeAsync(from, to)
            end)
            if ok and p.Status == Enum.PathStatus.Success then
                local wps = p:GetWaypoints()
                if #wps > 0 and flatDist(wps[#wps].Position, to) < 3 then
                    local pts, good = {}, true
                    for _, wp in ipairs(wps) do
                        pts[#pts + 1] = wp.Position
                        if not onShopFloor(wp.Position, 0.5) then
                            good = false -- (off the shop floor the shift ends)
                        end
                    end
                    if good then
                        return pts
                    end
                end
            end
        end
    end

    -- planned before it is needed (the way on while the current walk / take / restock happens), kept per pair of spots
    local function preplan(from, to)
        local key = string.format("%d,%d>%d,%d", math.floor(from.X + 0.5), math.floor(from.Z + 0.5), math.floor(to.X + 0.5), math.floor(to.Z + 0.5))
        local h = routeCache[key]
        if h and (not h.done or h.line) then
            return h
        end
        h = { done = false }
        routeCache[key] = h
        task.spawn(function()
            local ok, line = pcall(plan, from, to)
            h.line = ok and line or nil
            h.done = true
        end)
        return h
    end

    local function walk(goal, within, pre, arrive)
        for attempt = 1, 4 do
            if not alive() then
                return false
            end
            local _, hum, root = getChar()
            if not (hum and root) then
                return false
            end
            if flatDist(root.Position, goal) <= within or (arrive and arrive(root.Position)) then
                return true
            end
            local line
            if pre and attempt == 1 then
                local t0 = os.clock()
                while not pre.done and os.clock() - t0 < 3 do
                    RunService.Heartbeat:Wait()
                end
                line = pre.line
                if line and flatDist(line[1], root.Position) > 6 then
                    line = nil
                end
            end
            line = line or plan(root.Position, goal)
            if not line then
                task.wait(0.3)
                continue
            end
            local seg, stuck = 1, false
            local ref, refT = root.Position, os.clock()
            local lastAim, lastMoveT = nil, 0
            while alive() do
                local p = root.Position
                if flatDist(p, goal) <= within or (arrive and arrive(p)) then
                    return true
                end
                while seg < #line - 1 do
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                    if t >= 1 or flatDist(p, b) <= 1.5 then
                        seg += 1
                    else
                        break
                    end
                end
                local a, b = line[seg], line[seg + 1] or line[seg]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                local cur, left, aim = a:Lerp(b, t), 3, line[#line]
                local k = seg
                while k < #line do
                    local nxt = line[k + 1]
                    local d = flatDist(cur, nxt)
                    if d >= left then
                        aim = cur:Lerp(nxt, d > 1e-6 and left / d or 1)
                        break
                    end
                    left -= d
                    cur = nxt
                    k += 1
                end
                if flatDist(p, aim) < 1.5 and flatDist(p, goal) > within then
                    if seg < #line - 1 then
                        seg += 1
                        aim = line[seg + 1]
                    else
                        aim = goal
                    end
                end
                local spd = Vector3.new(root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z).Magnitude
                if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.5
                    or (spd < 2 and os.clock() - lastMoveT > 0.15) then
                    hum:MoveTo(aim)
                    lastAim, lastMoveT = aim, os.clock()
                end
                if os.clock() - refT > 0.9 then
                    if flatDist(p, ref) < 0.5 then
                        stuck = true
                        break
                    end
                    ref, refT = p, os.clock()
                end
                RunService.Heartbeat:Wait()
            end
            if not stuck then
                return false
            end
            table.clear(routeCache)
        end
        return false
    end

    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    local function nearestShelf(list, from)
        local best, bs, bh, bd
        for _, s in ipairs(list) do
            if not (badShelf[s] and badShelf[s] > os.clock()) then
                local st, hit = shelfStand(s, from)
                if st then
                    local d = flatDist(st, from)
                    if not bd or d < bd then
                        best, bs, bh, bd = s, st, hit, d
                    end
                end
            end
        end
        return best, bs, bh
    end

    -- the stock room's doorway: where the path from the last restock spot (open shop floor) to the spot the first box
    -- was taken from (open floor in the room) enters the room - live 543.0,-779.8 / 542.8,-782.1, the west wall is open
    -- from z -786 to -781 (paths from the room's / the shop's middle had no start: a crate pile / a shelf stands there).
    -- The crates all have the same name ("Crate") and no attributes; the piles by the doorway are told apart only by where
    -- they stand: left z -772..-777 and right z -792..-795 at x 541-548, the others at x 561-565 and 577-583 (the back)
    local doorway, roomSpot, shopSpot
    local function doorwayPoint()
        if doorway or not (roomSpot and shopSpot) then
            return doorway
        end
        local p = PathfindingService:CreatePath({ AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false })
        local okP = pcall(function()
            p:ComputeAsync(shopSpot, roomSpot)
        end)
        if okP and p.Status == Enum.PathStatus.Success then
            for _, wp in ipairs(p:GetWaypoints()) do
                if inStockRoom(wp.Position) then
                    doorway = wp.Position
                    break
                end
            end
        end
        return doorway
    end

    local tookOne = false -- the first box after Auto Farm is turned on is the one nearest the character
    local function nearestCrate(from)
        -- after the first box: only the piles by the doorway (within 16 studs of it; the nearest other crate is 19 away),
        -- the crate nearest the doorway (seen live: coming back from a shelf it walked to the back of the stock room)
        local door = tookOne and doorwayPoint()
        if door then
            local best, bs, bd
            for _, c in ipairs(crates()) do
                local d = flatDist(c:GetPivot().Position, door)
                if d <= 16 and (not bd or d < bd) then
                    local st = crateStand(c, door)
                    if st then
                        best, bs, bd = c, st, d
                    end
                end
            end
            if best then
                return best, bs
            end
        end
        local best, bs, bd
        for _, c in ipairs(crates()) do
            local d = flatDist(c:GetPivot().Position, from)
            if not bd or d < bd then
                local st = crateStand(c, from)
                if st then
                    best, bs, bd = c, st, d
                end
            end
        end
        return best, bs
    end

    local function isEmpty(s)
        local e = s and s.Parent and s:FindFirstChild("IsEmpty")
        return e ~= nil and e.Value
    end

    function K.step()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(JOB) then
            setStatus("Start the Stocker - BFF Supermarket job first")
            task.wait(1)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        if not market() then
            setStatus("Waiting for the supermarket")
            task.wait(1)
            return
        end
        if holding() then
            -- a box in hand: to the shelf being stocked (another empty one when that one was stocked meanwhile)
            if not isEmpty(target) then
                target = nil
            end
            local stand, surface
            if target then
                -- (the spot whose way was planned while taking the box)
                if nextPre and nextPre.shelf == target then
                    stand, surface = nextPre.goal, nextPre.surface
                else
                    stand, surface = shelfStand(target, root.Position)
                end
            else
                target, stand, surface = nearestShelf(emptyShelves(), root.Position)
            end
            if not (target and stand and surface) then
                setStatus("No shelf needs stock, waiting")
                task.wait(0.5)
                return
            end
            local shelf = target
            setStatus("Bringing the box to " .. shelf.Name)
            -- (restocked as soon as the shelf's surface is within reach, still walking up to it)
            if not walk(stand, 1.5, preFor(stand, root.Position, preplan), function(p)
                return flatDist(p, surface) <= 3 and not inStockRoom(p)
            end) then
                if farming and not isEmpty(shelf) then
                    target = nil -- (stocked by someone else on the way)
                elseif farming then
                    -- that spot is left out; the shelf's next side is tried, and with no side left the shelf for a while
                    badStand[standKey(stand)] = os.clock() + 60
                    nextPre = nil
                    local _, _, r2 = getChar()
                    if not (r2 and shelfStand(shelf, r2.Position)) then
                        badShelf[shelf] = os.clock() + 30
                        target = nil
                    end
                    setStatus("Can't reach " .. shelf.Name .. " from there, trying another way")
                end
                return
            end
            if not isEmpty(shelf) then
                target = nil
                return
            end
            local cb
            waitUntil(function()
                cb = callback(shelf, "I_Restock")
                return cb ~= nil
            end, 2)
            if not cb then
                setStatus("Restock is not offered at " .. shelf.Name .. ", retrying")
                task.wait(0.5)
                return
            end
            -- the next crate's way is planned while restocking (no stop to plan after it)
            shopSpot = shopSpot or stand
            local _, cs = nearestCrate(root.Position)
            if cs then
                nextPre = { goal = cs, h = preplan(root.Position, cs) }
                -- and the box after it to its shelf (seen live: a long way to a far fridge still being planned when the
                -- box was taken = a 2 s stand in the stock room)
                local others = {}
                for _, s in ipairs(emptyShelves()) do
                    if s ~= shelf then
                        table.insert(others, s)
                    end
                end
                local _, s2 = nearestShelf(others, cs)
                if s2 then
                    preplan(cs, s2)
                end
            end
            setStatus("Restocking " .. shelf.Name)
            stopWalk()
            pause(0.2, 0.35)
            if not use(cb) then
                return
            end
            waitUntil(function()
                return not isEmpty(shelf) or not holding()
            end, 3)
            if isEmpty(shelf) and holding() then
                -- not taken (too far from it): that spot is left out, another side of the shelf next
                badStand[standKey(stand)] = os.clock() + 60
                nextPre = nil
                setStatus("Restock did not take at " .. shelf.Name .. ", another side")
                return
            end
            target = nil
            return
        end
        -- empty hands: a box from the stock room, then on to the empty shelf nearest to it
        local list = emptyShelves()
        if #list == 0 then
            setStatus("No shelf needs stock, waiting")
            task.wait(0.5)
            return
        end
        if not handsFree() then
            setStatus("Put away what you are holding first")
            task.wait(1)
            return
        end
        local crate, cstand = nearestCrate(root.Position)
        if not (crate and cstand) then
            setStatus("No box found in the stock room, waiting")
            task.wait(1)
            return
        end
        local cpos = crate:GetPivot().Position
        -- the shelf for this box is chosen now and its way planned while walking to the box
        local shelf, sstand, ssurface = nearestShelf(list, cstand)
        local shelfPre = sstand and preplan(cstand, sstand)
        setStatus("Walking to the stock")
        if not walk(cstand, 1.5, preFor(cstand, root.Position, preplan), function(p)
            return flatDist(p, cpos) <= 4.5 and inStockRoom(p)
        end) then
            if farming then
                setStatus("Can't reach the stock, retrying")
                task.wait(0.5)
            end
            return
        end
        local cb
        waitUntil(function()
            cb = crate.Parent and callback(crate, "I_Take")
            return cb ~= nil
        end, 1.5)
        if not cb then
            return -- (taken by someone else / just taken: the next one)
        end
        setStatus("Taking a box")
        stopWalk()
        pause(0.2, 0.35)
        if not use(cb) then
            return
        end
        target = shelf
        tookOne = true
        roomSpot = roomSpot or cstand
        if shelfPre then
            nextPre = { goal = sstand, h = shelfPre, shelf = shelf, surface = ssurface }
        end
        if not waitUntil(holding, 2) then
            -- (seen live right after a shift starts: the game ignores the first takes for a few seconds)
            setStatus("The box was not handed over, trying again")
            task.wait(1)
        end
    end

    function K.stop()
        target = nil
        nextPre = nil
        tookOne, doorway, roomSpot, shopSpot = false, nil, nil, nil
        table.clear(routeCache)
    end

    return K
end)()

-- Miner - The Bloxburg Cave (job id CaveMiner). Blocks "x:layer:z" in workspace._game (layer 1 = top); "I_Mine" plays
-- MineBlock and the server removes the block ~5.1 s later. TNT is skipped. Mined from up to 9.1 studs.
NC.miner = (function()
    local M = {}
    local JOB = "CaveMiner"
    local REACH = 9 -- from the character's middle to the block's middle (mined live from 9.1)
    local AGENTS = {
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = true },
        { AgentRadius = 1, AgentHeight = 5, AgentCanJump = true },
    }
    local bad = setmetatable({}, { __mode = "k" }) -- block -> time it may be tried again
    local folderCache
    local outerSetStatus = setStatus
    local function setStatus(text)
        if farming then
            outerSetStatus(text)
        end
    end

    local function alive()
        return running and farming and isWorkingJob(JOB)
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    -- the Folder in workspace._game the game makes the blocks in
    local function blockFolder()
        if folderCache and folderCache.Parent then
            return folderCache
        end
        local g = workspace:FindFirstChild("_game")
        for _, c in ipairs(g and g:GetChildren() or {}) do
            local f = c:IsA("Folder") and c:GetChildren()[1]
            if f and f.Name:match("^%-?%d+:%-?%d+:%-?%d+$") then
                folderCache = c
                return c
            end
        end
    end

    local function layerOf(b)
        return tonumber(b.Name:match("^%-?%d+:(%-?%d+):")) or 0
    end

    -- MinerBlocks 10: the only Wood (Bright red) block
    local function isTNT(b)
        local pp = b.PrimaryPart
        return pp == nil or pp.Material == Enum.Material.Wood or pp.BrickColor == BrickColor.new("Bright red")
    end

    local function mineCallback(b)
        local reg = getInteractRegistry()
        local entry = reg and reg[b]
        for _, gen in ipairs(type(entry) == "table" and type(entry[1]) == "table" and entry[1] or {}) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == "I_Mine" and type(cb) == "function" then
                    return cb
                end
            end
        end
    end

    local function use(cb)
        if not cleanSafe(cb) then
            farming = false
            if FarmToggle then
                withUiIdentity(function()
                    FarmToggle:Set(false)
                end)
            end
            outerSetStatus("Stopped: unsafe miner state")
            return false
        end
        task.spawn(function()
            pcall(cb)
        end)
        return true
    end

    local function hop(hum)
        hum.Jump = true
        if hum.FloorMaterial ~= Enum.Material.Air then
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end

    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    local function ignoreList()
        local ignore = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then
                table.insert(ignore, plr.Character)
            end
        end
        return ignore
    end

    -- close to a block (right next to it, not mined from the edge of the reach - the user), in reach, and not standing on
    -- top of it (mining the block under the feet drops the character into the hole)
    local CLOSE = 6
    local function inReach(p, b)
        local c = b.PrimaryPart.Position
        local fd = flatDist(p, c)
        return fd <= CLOSE and (p - c).Magnitude <= REACH and not (fd < 2.6 and p.Y > c.Y)
    end

    -- where to stand for a block: the top of whatever is next to it (a block or the floor at the edge), one block off
    -- each side along the mine's own grid (seen live: the mine is turned ~105 degrees, steps along the world axes put the
    -- spots between blocks and the walk stood and jumped at the edge)
    local mineBase
    local function standSpots(b, from)
        local c = b.PrimaryPart.Position
        if not (mineBase and mineBase.Parent) then
            local n = workspace:FindFirstChild("Environment")
            for _, name in ipairs({ "Locations", "Mountains", "Cave", "Static_MinerCave", "Geometry", "MineBase" }) do
                n = n and n:FindFirstChild(name)
            end
            mineBase = n
        end
        local ax = mineBase and mineBase.CFrame.RightVector or Vector3.xAxis
        local az = mineBase and mineBase.CFrame.LookVector or Vector3.zAxis
        ax = Vector3.new(ax.X, 0, ax.Z).Unit * 4
        az = Vector3.new(az.X, 0, az.Z).Unit * 4
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignoreList()
        local out = {}
        for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }) do
            local q = c + ax * o[1] + az * o[2]
            local h = workspace:Raycast(Vector3.new(q.X, c.Y + 10, q.Z), Vector3.new(0, -30, 0), params)
            if h and h.Instance.CanCollide and h.Position.Y <= c.Y + 3.5 and h.Position.Y >= c.Y - 6 then
                local hb = h.Instance:FindFirstAncestorOfClass("Model")
                if not (hb and hb.Parent == b.Parent and isTNT(hb)) then
                    table.insert(out, { p = h.Position, d = (h.Position - from).Magnitude })
                end
            end
        end
        table.sort(out, function(a, q)
            return a.d < q.d
        end)
        return out
    end

    local function plan(from, to)
        for _, cfg in ipairs(AGENTS) do
            local p = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                p:ComputeAsync(from, to)
            end)
            if ok and p.Status == Enum.PathStatus.Success then
                local wps = p:GetWaypoints()
                if #wps > 0 and flatDist(wps[#wps].Position, to) < 3 then
                    return wps
                end
            end
        end
    end

    -- Humanoid:MoveTo toward a point 3 studs ahead on the pathfinding line (only ever forward along it), a jump at the
    -- path's jump waypoints; done as soon as `arrive` is true (still walking). No headway for 0.9 s (on a floating block,
    -- a ledge, between blocks): a jump toward the goal, then planned again from where it lands
    local function walk(goal, arrive, abort, tries)
        for attempt = 1, tries or 4 do
            if not alive() or (abort and abort()) then
                return false
            end
            local _, hum, root = getChar()
            if not (hum and root) then
                return false
            end
            if arrive(root.Position) then
                return true
            end
            -- walking toward the goal while the path is planned (seen live: the first path after the mine is made takes
            -- seconds; standing still for it, then jumping, was the stop at the start)
            if attempt == 1 then
                hum:MoveTo(goal)
            end
            local wps = plan(root.Position, goal)
            if not wps then
                -- no path from here (standing on a block in the air / boxed in): straight at the goal, a jump only when
                -- that makes no headway, then planned again
                hum:MoveTo(goal)
                local t0, ref, refT = os.clock(), root.Position, os.clock()
                while alive() and os.clock() - t0 < 3 do
                    if arrive(root.Position) then
                        return true
                    end
                    if os.clock() - refT > 0.6 then
                        if flatDist(root.Position, ref) < 0.5 then
                            hop(hum)
                            hum:MoveTo(goal)
                        end
                        ref, refT = root.Position, os.clock()
                    end
                    RunService.Heartbeat:Wait()
                end
                continue
            end
            local line, jumpAt = {}, {}
            for i, w in ipairs(wps) do
                line[i] = w.Position
                jumpAt[i] = w.Action == Enum.PathWaypointAction.Jump
            end
            local seg, stuck = 1, false
            local ref, refT = root.Position, os.clock()
            local lastAim, lastMoveT = nil, 0
            while alive() and not (abort and abort()) do
                local p = root.Position
                if arrive(p) then
                    return true
                end
                while seg < #line - 1 do
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                    if t >= 1 or flatDist(p, b) <= 1.5 then
                        seg += 1
                    else
                        break
                    end
                end
                -- a jump waypoint coming up (a step up onto a block): jump when close to it
                local nextI = seg + 1
                if jumpAt[nextI] and flatDist(p, line[nextI]) < 3 then
                    jumpAt[nextI] = false
                    hop(hum)
                end
                local a, b = line[seg], line[seg + 1] or line[seg]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                local cur, left, aim = a:Lerp(b, t), 3, line[#line]
                local k = seg
                while k < #line do
                    local nxt = line[k + 1]
                    local d = flatDist(cur, nxt)
                    if d >= left then
                        aim = cur:Lerp(nxt, d > 1e-6 and left / d or 1)
                        break
                    end
                    left -= d
                    cur = nxt
                    k += 1
                end
                if flatDist(p, aim) < 1.5 then
                    if seg < #line - 1 then
                        seg += 1
                        aim = line[seg + 1]
                    else
                        aim = goal
                    end
                end
                local spd = Vector3.new(root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z).Magnitude
                if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.5
                    or (spd < 2 and os.clock() - lastMoveT > 0.15) then
                    hum:MoveTo(aim)
                    lastAim, lastMoveT = aim, os.clock()
                end
                if os.clock() - refT > 0.9 then
                    if flatDist(p, ref) < 0.5 then
                        stuck = true
                        break
                    end
                    ref, refT = p, os.clock()
                end
                RunService.Heartbeat:Wait()
            end
            if not stuck then
                return false
            end
            -- stuck: a jump toward the next point, then planned again
            hum:MoveTo(line[math.min(seg + 1, #line)])
            hop(hum)
            local t0 = os.clock()
            while alive() and os.clock() - t0 < 0.6 do
                RunService.Heartbeat:Wait()
            end
        end
        return false
    end

    -- the block to mine next: the top layer first (the mine stays level, no deep holes / blocks left in the air), the
    -- nearest one of it; TNT never
    local function pickBlock(folder, root)
        local now = os.clock()
        local best, bestLayer, bestD
        -- a block with TNT on the straight line to it comes last (seen live: walking straight at it ran into the TNT and
        -- the character stood while a way round was planned, boxed in by the TNT)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Include
        rp.FilterDescendantsInstances = { folder }
        local function tntInWay(b)
            local from = root.Position
            local to = b.PrimaryPart.Position
            local h = workspace:Raycast(from, to - from, rp)
            local m = h and h.Instance:FindFirstAncestorOfClass("Model")
            return m ~= nil and m ~= b and isTNT(m)
        end
        for _, b in ipairs(folder:GetChildren()) do
            if b.PrimaryPart and not isTNT(b) and not (bad[b] and bad[b] > now) then
                local layer = layerOf(b)
                local d = (b.PrimaryPart.Position - root.Position).Magnitude
                if (not best or layer <= bestLayer) and tntInWay(b) then
                    d += 100
                end
                if not best or layer < bestLayer or (layer == bestLayer and d < bestD) then
                    best, bestLayer, bestD = b, layer, d
                end
            end
        end
        return best
    end

    -- a block of the layer being mined that can be mined from right here (watched live: a player's farm stands at one spot
    -- and mines everything in reach before moving on), the nearest; one layer at a time, TNT never
    local function pickInReach(folder, root, layer)
        local now = os.clock()
        local p = root.Position
        local best, bestD
        for _, b in ipairs(folder:GetChildren()) do
            if b.PrimaryPart and layerOf(b) == layer and not isTNT(b) and not (bad[b] and bad[b] > now) and inReach(p, b) then
                local d = (b.PrimaryPart.Position - p).Magnitude
                if not best or d < bestD then
                    best, bestD = b, d
                end
            end
        end
        return best
    end

    -- straight at the block until it is in reach (the user: no going round by the sides); false when that makes no headway
    local function straightTo(b, hum, root)
        local c = b.PrimaryPart.Position
        local t0, ref, refT = os.clock(), root.Position, os.clock()
        local hops = 0
        hum:MoveTo(Vector3.new(c.X, root.Position.Y, c.Z))
        while alive() and b.Parent and os.clock() - t0 < 6 do
            if inReach(root.Position, b) then
                return true
            end
            if os.clock() - refT > 0.6 then
                if flatDist(root.Position, ref) < 0.5 then
                    -- below the level of the layer being mined (in a deeper hole): jumps up the step on the way (the
                    -- user: allowed to jump when not on the right layer level)
                    if hops < 3 and root.Position.Y - 3 < c.Y - 3 then
                        hops += 1
                        hop(hum)
                        hum:MoveTo(Vector3.new(c.X, root.Position.Y, c.Z))
                    else
                        return false
                    end
                end
                ref, refT = root.Position, os.clock()
            end
            RunService.Heartbeat:Wait()
        end
        return inReach(root.Position, b)
    end

    local function hasPickaxe()
        local ok, e = pcall(function()
            return JobHandler.Shared.EquipmentService:GetEquipped(LocalPlayer)
        end)
        return ok and tostring(e) == "Pickaxe"
    end

    function M.step()
        if not farming then
            task.wait(0.3)
            return
        end
        if not isWorkingJob(JOB) then
            setStatus("Start the Miner - The Bloxburg Cave job first")
            task.wait(1)
            return
        end
        local _, hum, root = getChar()
        if not hum then
            setStatus("Waiting for character")
            task.wait(1)
            return
        end
        if not hasPickaxe() then
            setStatus("Waiting for the Pickaxe")
            task.wait(0.5)
            return
        end
        local folder = blockFolder()
        if not folder then
            setStatus("Waiting for the mine")
            task.wait(1)
            return
        end
        local b = pickBlock(folder, root)
        b = b and pickInReach(folder, root, layerOf(b)) or b
        if not b then
            setStatus("No block to mine, waiting")
            task.wait(0.5)
            return
        end
        local function gone()
            return b.Parent == nil
        end
        if not inReach(root.Position, b) then
            setStatus("Walking to a block (layer " .. layerOf(b) .. ")")
            local reached = straightTo(b, hum, root)
            for i, sp in ipairs(reached and {} or standSpots(b, root.Position)) do
                if i > 2 or not alive() then
                    break
                end
                if walk(sp.p, function(p)
                    return inReach(p, b)
                end, gone, 2) then
                    reached = true
                    break
                end
                if gone() then
                    return
                end
            end
            if not reached then
                if alive() and not gone() then
                    -- (a block left in the air / walled in: skipped for a while, the mining goes on - not walked back to
                    -- every few seconds)
                    bad[b] = os.clock() + 60
                    setStatus("Can't reach that block, another one")
                end
                return
            end
        end
        local cb = mineCallback(b)
        if not cb then
            bad[b] = os.clock() + 3
            return
        end
        setStatus("Mining (layer " .. layerOf(b) .. ")")
        -- the MineBlock animation stops when the character moves (StopOnMove; seen live: mined while still sliding, the
        -- animation stopped 0.4 s in and the block was never taken), so the mine starts once the character is at rest
        stopWalk()
        -- (the game stops it once the character is 1 stud from where it started, falling counted too: on the ground and
        -- still first)
        local ts = os.clock()
        while alive() and os.clock() - ts < 1
            and (root.AssemblyLinearVelocity.Magnitude > 0.5 or hum.FloorMaterial == Enum.Material.Air) do
            RunService.Heartbeat:Wait()
        end
        if not use(cb) then
            return
        end
        -- the MineBlock animation runs until the server removes the block (~5 s); the next block right after
        local animator = hum:FindFirstChildOfClass("Animator")
        local function mining()
            for _, tr in ipairs(animator and animator:GetPlayingAnimationTracks() or {}) do
                if tr.Animation and tostring(tr.Animation.AnimationId):find("14625391605", 1, true) then
                    return true
                end
            end
            return false
        end
        local t0, sawAnim = os.clock(), false
        while alive() and b.Parent and os.clock() - t0 < 8 do
            if mining() then
                sawAnim = true
            elseif sawAnim and os.clock() - t0 > 0.5 then
                -- the animation was cut short (the block stays): mined again right away, not waited on
                break
            end
            task.wait(0.05)
        end
        if b.Parent and alive() then
            M.fails = (M.fails or 0) + 1
            if M.fails >= 2 then
                M.fails = 0
                bad[b] = os.clock() + 10 -- the server did not take it
            end
            -- (the game's mine of it may still be waiting on the server: let that finish before trying again)
            local tw = os.clock()
            while alive() and b.Parent and not mineCallback(b) and os.clock() - tw < 6 do
                task.wait(0.05)
            end
        else
            M.fails = 0
            -- a short look before the next block, at a person's pace (the user: not long, not instant)
            local tp = os.clock() + 0.4 + math.random() * 0.4
            while alive() and os.clock() < tp do
                task.wait(0.05)
            end
        end
    end

    function M.stop()
        table.clear(bad)
        folderCache = nil
    end

    return M
end)()

local hookConns = {}
local function hook(name, fn)
    local ok, handle = pcall(function()
        return net:HookEvent(name, fn)
    end)
    if ok and (type(handle) == "function" or typeof(handle) == "RBXScriptConnection") then
        table.insert(hookConns, handle)
    end
end

hook("TreeFalling", function(data)
    pcall(function()
        if not running or not data or not data.Tree then
            return
        end
        fallen[data.Tree] = os.clock() + TREE_COOLDOWN
    end)
end)

hook("TreeRespawning", function(data)
    pcall(function()
        if not running or not data or not data.Tree then
            return
        end
        fallen[data.Tree] = nil
    end)
end)

hook("TaxiJobPathTask", function(data)
    pcall(function()
        if running and type(data) == "table" and type(data.Path) == "table" and typeof(data.SpotCF) == "CFrame" then
            taxiTask = data
            taxiSerial += 1
            taxiSlowUntil = 0
        end
    end)
end)

hook("TaxiSlowDown", function()
    pcall(function()
        if running then
            taxiSlowUntil = os.clock() + 4
        end
    end)
end)

-- Farm loop
local function stopWalking()
    local _, hum, root = getChar()
    if hum and root then
        hum:MoveTo(root.Position)
    end
end

local endingShift = false
local function endShiftNow()
    pcall(function()
        local jobId = JOB_IDS[selectedJob]
        if not isWorkingJob(jobId) then
            return
        end
        task.wait(0.3)
        if selectedJob == "Fast Food Worker - Burger Cook" then
            NC.cook.forceEnd()
            return
        end
        if jobId == CASH_ID then
            cashLeave() -- let go of the register first
        end
        if jobId == ICE_ID or jobId == CASH_ID then
            local _, _, root = getChar()
            if root and iceInsideArea(root.Position) then
                return
            end
        end
        JobHandler:RequestStopWorking()
        task.wait(0.5)
        if isWorkingJob(jobId) then
            JobHandler:StopWorking()
        end
    end)
end

local function endShift()
    if endingShift then
        return
    end
    endingShift = true
    task.spawn(endShiftNow)
    endingShift = false
end

-- Force End Shift (any job): the job's JobArea part (CanTouch off, this client only) so the shift doesn't restart, the game's
-- own StopWorking ends it, and the part reacts again once the character has walked out. No teleport.
NC.forceEndOn = false
function NC.forceEndRestore()
    local ab = NC.forceEndArea
    NC.forceEndArea = nil
    if ab then
        pcall(function()
            ab.CanTouch = true
        end)
    end
end
function NC.forceEndShift()
    task.spawn(function()
        pcall(function()
            if not JobHandler:IsWorking() then
                return
            end
            local mod = JobHandler:GetCurJobModule()
            local ab = mod and mod.AreaBlock
            NC.forceEndRestore()
            if typeof(ab) == "Instance" and ab:IsA("BasePart") then
                ab.CanTouch = false
                NC.forceEndArea = ab
            end
            -- let go of a station / seat / vehicle first (the game's own detach)
            pcall(function()
                if JobHandler.Shared.AttachService:GetAttachWeld(LocalPlayer.Character) then
                    JobHandler.Modules.CharacterHandler:Detach()
                end
            end)
            for _ = 1, 3 do
                pcall(function()
                    JobHandler:StopWorking()
                end)
                local t0 = os.clock()
                while os.clock() - t0 < 1.5 and JobHandler:IsWorking() do
                    task.wait(0.1)
                end
                if not JobHandler:IsWorking() then
                    break
                end
            end
            if not ab or NC.forceEndArea ~= ab then
                return
            end
            -- the area part reacts again once the character is out of it (re-entering starts a shift as usual)
            while running and NC.forceEndArea == ab do
                local _, _, root = getChar()
                if root and ab.Parent then
                    local rel = ab.CFrame:PointToObjectSpace(root.Position)
                    local half = ab.Size / 2
                    if math.abs(rel.X) > half.X + 3 or math.abs(rel.Y) > half.Y + 3 or math.abs(rel.Z) > half.Z + 3 then
                        NC.forceEndRestore()
                        break
                    end
                end
                task.wait(0.2)
            end
        end)
    end)
end

local function farmStep()
    if not farming then
        task.wait(0.3)
        return
    end
    if not isWorkingWoodcutter() then
        setStatus("Start the Lovely Lumber job first")
        task.wait(1)
        return
    end
    local char, hum, root = getChar()
    if not hum then
        setStatus("Waiting for character")
        task.wait(1)
        return
    end
    local tree = findTree(root.Position)
    if not tree then
        setStatus("No standing trees, waiting")
        task.wait(2)
        return
    end
    setStatus("Walking to tree")
    local origin = tree.Origin.Position
    local away = Vector3.new(root.Position.X - origin.X, 0, root.Position.Z - origin.Z)
    away = away.Magnitude > 0.1 and away.Unit or Vector3.new(0, 0, 1)
    local stand = groundPoint(origin.X + away.X * STAND_DISTANCE, origin.Z + away.Z * STAND_DISTANCE, origin.Y, char)
    local ok, reason = walkTo(stand)
    if ok then
        setStatus("Chopping tree")
        if not chopTree(tree) then
            fallen[tree] = os.clock() + 20
        end
        task.wait(0.2 + math.random() * 0.6)
    elseif farming then
        setStatus(reason == "no path" and "No path to tree, trying another" or "Got stuck, trying another tree")
        fallen[tree] = os.clock() + BAD_TREE_COOLDOWN
        task.wait(1)
    end
end

local function farmLoop()
    while running do
        local ok, err = pcall(selectedJob == JANITOR_NAME and janitorStep or selectedJob == TAXI_NAME and taxiStep
            or selectedJob == ICE_NAME and iceStep or selectedJob == CASH_NAME and cashStep
            or selectedJob == "Fast Food Worker - Burger Cook" and NC.cook.step or selectedJob == PIZZA_NAME and NC.pizza.step
            or selectedJob == TEACHER_NAME and NC.teacher.step or selectedJob == "BFF Supermarket" and NC.market.step
            or selectedJob == "Hairdresser - Stylez Hair Studio" and NC.hair.step
            or selectedJob == "Fisherman - Fishing Hut" and NC.fish.step
            or selectedJob == "Mechanic - Mike's Motors" and NC.mech.step
            or selectedJob == "Stocker - BFF Supermarket" and NC.stock.step
            or selectedJob == "Miner - The Bloxburg Cave" and NC.miner.step or farmStep)
        if not ok then
            warn("[Legit Farm Job] " .. tostring(err))
            setStatus("Error, retrying")
            task.wait(2)
        else
            task.wait() -- every iteration yields at least once
        end
    end
end

-- UI
JobsTab:CreateDropdown({
    Name = "Select Job",
    Options = { JOB_NAME, JANITOR_NAME, TAXI_NAME, ICE_NAME, CASH_NAME, "Fast Food Worker - Burger Cook", PIZZA_NAME, TEACHER_NAME, "BFF Supermarket", "Hairdresser - Stylez Hair Studio", "Fisherman - Fishing Hut", "Mechanic - Mike's Motors", "Stocker - BFF Supermarket", "Miner - The Bloxburg Cave" },
    CurrentOption = {},
    MultipleOptions = false,
    Flag = "LFJ_Job",
    Callback = function(option)
        selectedJob = type(option) == "table" and option[1] or option
    end,
})

local teleporting = false

JobsTab:CreateButton({
    Name = "Teleport to Job",
    Callback = function()
        local jobId = JOB_IDS[selectedJob]
        if not jobId then
            Rayfield:Notify({
                Title = "Legit Farm Job [Undetected]",
                Content = "Select a job in the dropdown first.",
                Duration = 4,
            })
            return
        end
        if teleporting then
            return
        end
        local okOngoing, ongoing = pcall(function()
            return JobHandler:HasOngoingJob()
        end)
        if okOngoing and ongoing then
            Rayfield:Notify({
                Title = "Legit Farm Job [Undetected]",
                Content = "End your current shift first.",
                Duration = 4,
            })
            return
        end
        teleporting = true
        task.spawn(function()
            local ok, err = pcall(function()
                return JobHandler:GoToWork(jobId)
            end)
            if not ok then
                warn("[Legit Farm Job] teleport failed: " .. tostring(err))
            end
            teleporting = false
        end)
    end,
})

JobsTab:CreateSection("Farm")

FarmToggle = JobsTab:CreateToggle({
    Name = "Auto Farm",
    CurrentValue = false,
    Flag = "LFJ_Farm",
    Callback = function(value)
        if value and not JOB_IDS[selectedJob] then
            Rayfield:Notify({
                Title = "Legit Farm Job [Undetected]",
                Content = "Select a job in the dropdown first.",
                Duration = 4,
            })
            farming = false
            return
        end
        local wasFarming = farming
        farming = value
        if not value then
            releaseDrive()
            pcall(NC.cook.stop)
            pcall(NC.pizza.stop)
            pcall(NC.teacher.stop)
            pcall(NC.market.stop)
            pcall(NC.hair.stop)
            pcall(NC.fish.stop)
            pcall(NC.mech.stop)
            pcall(NC.stock.stop)
            pcall(NC.miner.stop)
            pcall(findTrash, nil, true)
            if selectedJob ~= "Fast Food Worker - Burger Cook" then
                stopWalking()
            end
            setStatus("Idle")
            if wasFarming then
                if NC.forceEndOn then
                    NC.forceEndShift()
                else
                    endShift()
                end
            end
        end
    end,
})

NC.forceEndToggle = JobsTab:CreateToggle({
    Name = "Force End Shift",
    CurrentValue = false,
    Flag = "LFJ_ForceEndShift",
    Callback = function(value)
        NC.forceEndOn = value
        if NC.breaks and NC.breaks.save then
            NC.breaks.save() -- (kept in the Jobs settings file, put back when the script starts)
        end
    end,
})

StatusLabel = JobsTab:CreateLabel("Status: Idle")

-- Farming Limit + Break Options (Jobs tab). Found live: the shift's earnings are the game's own top bar
-- (PlayerGui.TopbarGui.Topbar.Header.JobHeader.EarningsContainer.ValueLabel, reset each shift); the loading screen is
-- PlayerGui.LoadingGui (there and Enabled while loading, removed after); the teleports are the game's own
-- JobHandler:GoToWork(job id) and HouseHandler:ToPlot(player), the same calls as the Teleport to Job / Plot buttons.
NC.breaks = (function()
    local B = {}
    local cfg = { amountOn = false, timeOn = false, amount = 100000, minutes = 60, breaksOn = false, farmMin = 30, breakMin = 5 }
    -- Saved settings (Jobs tab only: Farming Limit, Break Options, Force End Shift) in the executor's workspace file
    -- LFJ_JobsSettings.json. Rayfield's own config saving (ConfigurationSaving / SaveConfiguration) saves the flags of
    -- every tab together and loads them all back by running their callbacks, so it is not used. A missing, empty or
    -- broken file means the defaults; loading only sets the values (nothing is started), and a change is written at most
    -- once every 0.5 s
    local HttpService = game:GetService("HttpService")
    local SAVE_FILE = "LFJ_JobsSettings.json"
    local saved = {}
    pcall(function()
        if isfile and readfile and isfile(SAVE_FILE) then
            local t = HttpService:JSONDecode(readfile(SAVE_FILE))
            if type(t) == "table" then
                saved = t
            end
        end
    end)
    local function savedNum(v, default)
        v = tonumber(v)
        return v and v >= 1 and v < 1e12 and math.floor(v) or default
    end
    cfg.amountOn, cfg.timeOn, cfg.breaksOn = saved.amountOn == true, saved.timeOn == true, saved.breaksOn == true
    cfg.amount, cfg.minutes = savedNum(saved.amount, 100000), savedNum(saved.minutes, 60)
    cfg.farmMin, cfg.breakMin = savedNum(saved.farmMin, 30), savedNum(saved.breakMin, 5)
    local loadingSaved, savePending = true, false
    function B.save()
        if loadingSaved or savePending then
            return
        end
        savePending = true
        task.delay(0.5, function()
            savePending = false
            pcall(function()
                if writefile then
                    writefile(SAVE_FILE, HttpService:JSONEncode({
                        amountOn = cfg.amountOn, timeOn = cfg.timeOn, amount = cfg.amount, minutes = cfg.minutes,
                        breaksOn = cfg.breaksOn, farmMin = cfg.farmMin, breakMin = cfg.breakMin,
                        forceEnd = NC.forceEndOn == true,
                    }))
                end
            end)
        end)
    end
    local session = { farmTime = 0, bank = 0, base = 0, last = 0 } -- this Auto Farm run (kept through breaks)
    local phase = "idle" -- idle / farm / break (the break covers ending the shift, the plot, the way back)
    local gen = 0 -- a new number stops a running break cycle
    local expect -- the Auto Farm value this module is setting itself (anything else is the user)
    local farmStart, breakLabel, lastBreakText, moodStarted
    local suffix, limitNote = "", nil
    local pg = LocalPlayer:WaitForChild("PlayerGui")

    local function fmt(n)
        local s = tostring(math.floor(n))
        while true do
            local k
            s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
            if k == 0 then
                return s
            end
        end
    end
    local function clock(sec)
        sec = math.max(0, math.floor(sec + 0.5))
        return string.format("%d:%02d", sec // 60, sec % 60)
    end
    local function earnings()
        local ok, v = pcall(function()
            local t = pg.TopbarGui.Topbar.Header.JobHeader.EarningsContainer.ValueLabel.Text
            return tonumber((t:gsub("[^%d]", "")))
        end)
        return ok and v or nil
    end
    local function working()
        local ok, w = pcall(function()
            return JobHandler:IsWorking()
        end)
        return ok and w
    end
    local function setFarm(v)
        expect = v
        if FarmToggle then
            withUiIdentity(function()
                FarmToggle:Set(v)
            end)
        end
    end
    local function setBreakText(text)
        if breakLabel and text ~= lastBreakText then
            lastBreakText = text
            withUiIdentity(function()
                breakLabel:Set(text)
            end)
        end
    end
    -- the loading screen of a teleport: seen, then gone (or never shown within 3 s)
    local function waitLoaded(alive)
        local t0, seen = os.clock(), false
        while alive() and os.clock() - t0 < 45 do
            local lg = pg:FindFirstChild("LoadingGui")
            local showing = lg ~= nil and lg.Enabled
            if showing then
                seen = true
            elseif seen or os.clock() - t0 > 3 then
                return true
            end
            task.wait(0.2)
        end
        return false
    end
    local function stopMood()
        if moodStarted then
            moodStarted = false
            if NC.mood.isOn() then
                NC.mood.setOn(false)
            end
        end
    end
    function B.moodOff()
        stopMood()
    end
    local function abort()
        gen += 1
        stopMood()
        phase = "idle"
    end

    -- the break: end the shift, the plot (Auto Mood while it lasts), back to the same job, Auto Farm on again
    local function cycle(myGen)
        local function alive()
            return running and gen == myGen and cfg.breaksOn
        end
        local job = selectedJob
        local jobId = JOB_IDS[job]
        phase = "break"
        setBreakText("Farm time is up: ending the shift")
        setFarm(false)
        local t0 = os.clock()
        while alive() and working() and os.clock() - t0 < 8 do
            task.wait(0.2)
        end
        if not alive() then
            return
        end
        local breakEnd = os.clock() + cfg.breakMin * 60
        setBreakText("Teleporting to your plot")
        task.spawn(function()
            pcall(function()
                require(PlayerModules:WaitForChild("HouseHandler")):ToPlot(LocalPlayer)
            end)
        end)
        task.wait(0.5)
        waitLoaded(alive)
        while alive() and os.clock() < breakEnd do
            local left = breakEnd - os.clock()
            if NC.moodOnBreaks and NC.mood then
                if left > 5 then
                    if not NC.mood.isOn() and NC.mood.needs() then
                        moodStarted = true
                        NC.mood.setOn(true)
                    end
                    setBreakText("On break: " .. clock(left) .. " left | Auto Mood " .. (NC.mood.isOn() and "running" or "waiting (moods at target)"))
                else
                    stopMood()
                    setBreakText("On break: " .. clock(left) .. " left | Auto Mood stopped")
                end
            else
                setBreakText("On break: " .. clock(left) .. " left")
            end
            task.wait(0.25)
        end
        stopMood()
        if not alive() then
            return
        end
        selectedJob = job
        setBreakText("Break over: teleporting back to " .. tostring(job))
        task.spawn(function()
            pcall(function()
                JobHandler:GoToWork(jobId)
            end)
        end)
        task.wait(0.5)
        waitLoaded(alive)
        local t1 = os.clock()
        while alive() and not working() and os.clock() - t1 < 5 do
            task.wait(0.2)
        end
        if not alive() then
            return
        end
        task.wait(1)
        farmStart = os.clock()
        phase = "farm"
        setFarm(true)
    end

    local function suffixText()
        local parts = {}
        if limitNote then
            table.insert(parts, limitNote)
        elseif farming then
            if cfg.timeOn then
                table.insert(parts, clock(cfg.minutes * 60 - session.farmTime) .. " left")
            end
            if cfg.amountOn then
                table.insert(parts, "$" .. fmt(math.max(0, cfg.amount - (session.bank + session.last - session.base))) .. " left")
            end
        end
        return #parts > 0 and (" (Limit: " .. table.concat(parts, ", ") .. ")") or ""
    end

    -- the Status line shows the limit after the job's own text
    if StatusLabel and type(StatusLabel.Set) == "function" then
        local origSet = StatusLabel.Set
        StatusLabel.Set = function(self, text, ...)
            return origSet(self, tostring(text) .. suffix, ...)
        end
    end

    task.spawn(function()
        local wasFarming, lastT = farming, os.clock()
        while running do
            local now = os.clock()
            local dt = now - lastT
            lastT = now
            -- Auto Farm turned on / off: by this module (expect) or by the user
            if farming ~= wasFarming then
                if expect == farming then
                    expect = nil
                    if farming and phase == "farm" then
                        farmStart = now
                    end
                elseif farming then
                    -- started by the user: a new run (a break cycle in the way stops)
                    abort()
                    local v = earnings() or 0
                    session = { farmTime = 0, bank = 0, base = v, last = v }
                    limitNote = nil
                    farmStart = now
                    phase = "farm"
                else
                    -- stopped by the user: the breaks stop too
                    abort()
                end
                wasFarming = farming
            end
            if farming then
                session.farmTime += dt
                local v = earnings()
                if v then
                    if v < session.last then
                        session.bank += session.last - session.base -- (a new shift: the counter starts at 0)
                        session.base = 0
                    end
                    session.last = v
                end
                local earned = session.bank + session.last - session.base
                local why
                if cfg.timeOn and session.farmTime >= cfg.minutes * 60 then
                    why = "time limit reached (" .. cfg.minutes .. " min)"
                elseif cfg.amountOn and earned >= cfg.amount then
                    why = "amount reached ($" .. fmt(earned) .. ")"
                end
                if why then
                    abort()
                    limitNote = why
                    suffix = suffixText()
                    setFarm(false)
                    pcall(function()
                        Rayfield:Notify({ Title = "Legit Farm Job [Undetected]", Content = "Farming Limit: " .. why .. ", Auto Farm turned off.", Duration = 6 })
                    end)
                elseif cfg.breaksOn and phase == "farm" and farmStart then
                    local left = cfg.farmMin * 60 - (now - farmStart)
                    if left <= 0 then
                        gen += 1
                        local myGen = gen
                        task.spawn(function()
                            local ok, err = pcall(cycle, myGen)
                            if not ok then
                                warn("[Legit Farm Job] breaks: " .. tostring(err))
                            end
                            if gen == myGen and phase == "break" then
                                phase = "idle"
                            end
                        end)
                    else
                        setBreakText("Farming: " .. clock(left) .. " left until the shift ends")
                    end
                end
            end
            if phase ~= "break" and not (farming and cfg.breaksOn) then
                setBreakText(working() and (farming and "Farming" or "On the job, Auto Farm off") or "Not working!")
            end
            local s = suffixText()
            if s ~= suffix then
                suffix = s
                withUiIdentity(function()
                    StatusLabel:Set("Status: " .. (lastStatus or "Idle"))
                end)
            end
            task.wait(0.25)
        end
    end)

    -- a number box with - and + buttons (a Rayfield input; the buttons are added to its row)
    local function numberInput(tab, name, default, step, minV, flag, onChange)
        local value = default
        local obj
        local busy = false
        local function show()
            if obj then
                busy = true
                withUiIdentity(function()
                    obj:Set(fmt(value))
                end)
                busy = false
            end
        end
        obj = tab:CreateInput({
            Name = name,
            CurrentValue = fmt(default),
            PlaceholderText = fmt(default),
            RemoveTextAfterFocusLost = false,
            Flag = flag,
            Callback = function(text)
                if busy then
                    return
                end
                local n = tonumber((tostring(text):gsub("[^%d]", "")))
                value = math.max(minV, n or value)
                onChange(value)
                task.defer(show)
            end,
        })
        pcall(function()
            local rf
            for _, root in ipairs({ gethui and gethui() or game:GetService("CoreGui"), game:GetService("CoreGui") }) do
                rf = rf or root:FindFirstChild("Rayfield")
            end
            local row
            for _, pgEl in ipairs(rf.Main.Elements:GetChildren()) do
                local r = pgEl:FindFirstChild(name)
                if r and r:FindFirstChild("InputFrame") then
                    row = r
                end
            end
            local box = row.InputFrame
            box.AnchorPoint = Vector2.new(1, 0.5)
            box.Position = UDim2.new(1, -38, 0.5, 0)
            local function button(text)
                local b = Instance.new("TextButton")
                b.Name = text == "-" and "Minus" or "Plus"
                b.Text = text
                b.AnchorPoint = Vector2.new(1, 0.5)
                b.Size = UDim2.fromOffset(26, 26)
                b.BackgroundTransparency = 1
                b.TextColor3 = row.Title.TextColor3
                b.Font = row.Title.Font
                b.TextSize = 18
                b.Parent = row
                return b
            end
            local minus, plus = button("-"), button("+")
            plus.Position = UDim2.new(1, -8, 0.5, 0)
            local function place()
                minus.Position = UDim2.new(1, -42 - box.AbsoluteSize.X, 0.5, 0)
            end
            place()
            box:GetPropertyChangedSignal("AbsoluteSize"):Connect(place)
            minus.MouseButton1Click:Connect(function()
                value = math.max(minV, value - step)
                onChange(value)
                show()
            end)
            plus.MouseButton1Click:Connect(function()
                value += step
                onChange(value)
                show()
            end)
        end)
        return obj
    end

    function B.buildUI(tab)
        tab:CreateSection("Farming Limit")
        tab:CreateToggle({
            Name = "Stop after reaching amount",
            CurrentValue = cfg.amountOn,
            Flag = "LFJ_LimitAmountOn",
            Callback = function(v)
                cfg.amountOn = v
                limitNote = nil
                B.save()
            end,
        })
        tab:CreateToggle({
            Name = "Stop after time",
            CurrentValue = cfg.timeOn,
            Flag = "LFJ_LimitTimeOn",
            Callback = function(v)
                cfg.timeOn = v
                limitNote = nil
                B.save()
            end,
        })
        numberInput(tab, "Amount to reach ($)", cfg.amount, 1000, 1, "LFJ_LimitAmount", function(v)
            cfg.amount = v
            B.save()
        end)
        numberInput(tab, "Time till stop (min)", cfg.minutes, 1, 1, "LFJ_LimitMinutes", function(v)
            cfg.minutes = v
            B.save()
        end)
        tab:CreateSection("Break Options")
        tab:CreateToggle({
            Name = "Take Breaks",
            CurrentValue = cfg.breaksOn,
            Flag = "LFJ_TakeBreaks",
            Callback = function(v)
                cfg.breaksOn = v
                if v then
                    farmStart = os.clock()
                    if farming then
                        phase = "farm"
                    end
                else
                    abort()
                end
                B.save()
            end,
        })
        numberInput(tab, "Farm duration (min)", cfg.farmMin, 1, 1, "LFJ_BreakFarmMin", function(v)
            cfg.farmMin = v
            B.save()
        end)
        numberInput(tab, "Break duration (min)", cfg.breakMin, 1, 1, "LFJ_BreakMin", function(v)
            cfg.breakMin = v
            B.save()
        end)
        -- the saved Force End Shift state (its toggle only sets NC.forceEndOn: nothing starts)
        if saved.forceEnd == true and NC.forceEndToggle then
            withUiIdentity(function()
                NC.forceEndToggle:Set(true)
            end)
        end
        loadingSaved = false
        breakLabel = tab:CreateLabel("Not working!")
        lastBreakText = "Not working!"
        pcall(function()
            local rf = (gethui and gethui() or game:GetService("CoreGui")):FindFirstChild("Rayfield") or game:GetService("CoreGui"):FindFirstChild("Rayfield")
            for _, d in ipairs(rf.Main.Elements:GetDescendants()) do
                if d:IsA("TextLabel") and d.Name == "Title" and d.Text == "Not working!" then
                    d.TextXAlignment = Enum.TextXAlignment.Center
                end
            end
        end)
    end

    return B
end)()
NC.breaks.buildUI(JobsTab)

-- Plot tab
local PlotTab = Window:CreateTab("Plot", "map-pin")
PlotTab:CreateSection("Visit a Plot")

local playerByLabel = {}
local selectedPlayerLabel
local plotConns = {}

local function playerOptions(leaving)
    table.clear(playerByLabel)
    local labels = {}
    local plots = workspace:FindFirstChild("Plots")
    for _, plr in ipairs(Players:GetPlayers()) do
        -- only players who own a plot in this server are listed (nobody else can be teleported to); the list is redrawn
        -- when a plot appears or goes (Plots.ChildAdded / ChildRemoved below) and when players join / leave
        if plr ~= leaving and plots and plots:FindFirstChild("Plot_" .. plr.Name) then
            local label = plr.DisplayName .. " (@" .. plr.Name .. ")"
            playerByLabel[label] = plr
            table.insert(labels, label)
        end
    end
    table.sort(labels, function(a, b)
        return a:lower() < b:lower()
    end)
    return labels
end

local PlayerDropdown = PlotTab:CreateDropdown({
    Name = "Players",
    Options = playerOptions(),
    CurrentOption = {},
    MultipleOptions = false,
    Flag = "LFJ_PlotPlayer",
    Callback = function(option)
        selectedPlayerLabel = type(option) == "table" and option[1] or option
    end,
})
NC.playerDropdownIcons("Plot", "Players", function(label)
    local plr = playerByLabel[label]
    return plr and NC.headshot(plr.UserId) or nil
end)

local function refreshPlayers(leaving)
    local labels = playerOptions(leaving)
    withUiIdentity(function()
        PlayerDropdown:Refresh(labels)
        if selectedPlayerLabel and not playerByLabel[selectedPlayerLabel] then
            selectedPlayerLabel = nil -- the selected player left
            PlayerDropdown:Set({})
        end
    end)
end

table.insert(plotConns, Players.PlayerAdded:Connect(function()
    refreshPlayers()
end))
table.insert(plotConns, Players.PlayerRemoving:Connect(function(plr)
    refreshPlayers(plr)
end))
do
    local plots = workspace:FindFirstChild("Plots")
    if plots then
        local pending = false
        local function plotsChanged()
            if pending then
                return
            end
            pending = true
            task.delay(0.5, function()
                pending = false
                local keep = selectedPlayerLabel and playerByLabel[selectedPlayerLabel]
                local labels = playerOptions()
                withUiIdentity(function()
                    PlayerDropdown:Refresh(labels)
                    if keep then
                        local found = false
                        for label, plr in pairs(playerByLabel) do
                            if plr == keep then
                                selectedPlayerLabel = label
                                PlayerDropdown:Set({ label })
                                found = true
                                break
                            end
                        end
                        if not found then
                            selectedPlayerLabel = nil -- (the picked player has no plot any more: not listed)
                            PlayerDropdown:Set({})
                        end
                    end
                end)
            end)
        end
        table.insert(plotConns, plots.ChildAdded:Connect(plotsChanged))
        table.insert(plotConns, plots.ChildRemoved:Connect(plotsChanged))
    end
end

local teleportingPlot = false
PlotTab:CreateButton({
    Name = "Teleport to Plot",
    Callback = function()
        local target = selectedPlayerLabel and playerByLabel[selectedPlayerLabel]
        if not target or target.Parent ~= Players then
            Rayfield:Notify({
                Title = "Legit Farm Job [Undetected]",
                Content = "Select a player in the dropdown first.",
                Duration = 4,
            })
            return
        end
        if teleportingPlot then
            return
        end
        teleportingPlot = true
        task.spawn(function()
            local ok, err = pcall(function()
                return require(PlayerModules:WaitForChild("HouseHandler")):ToPlot(target)
            end)
            if not ok then
                warn("[Legit Farm Job] plot teleport failed: " .. tostring(err))
            elseif err == nil then
                -- the server answers with nothing when the player owns no plot in this server
                pcall(function()
                    withUiIdentity(function()
                        Rayfield:Notify({
                            Title = "Legit Farm Job [Undetected]",
                            Content = target.DisplayName .. " has no plot in this server any more.",
                            Duration = 5,
                        })
                    end)
                end)
            end
            teleportingPlot = false
        end)
    end,
})

-- Winter Event: Seasonal Minigames. Found live (WinterEventHandler, SeasonalMinigamesHandler / SeasonalMinigamesService and
-- the four minigame handlers): the area is Workspace._game.SeasonalMinigamesArea (TouchCollider), reached with the game's
-- WinterEventHandler:GoToEventArea("WinterActivities") (the hub's Seasonal Minigames button). State:
-- ReplicatedStorage.Modules.EventService.WinterEventService.SeasonalMinigameState (HasOngoingMinigame, CurrentMinigameIndex
-- 1-4 = Arctic Art, Frosty Friends, Snowball Skirmish, Skating Spotlight, PrepMinigameIndex 60 s before a start, Group_Tasks,
-- DataValues.<UserId>_Tasks); each minigame is 180 s of play + 120 s of break, from server time. Every action is the game's
-- own interaction (InteractionHandler registry) / QTE / snowball throw, never a direct server call.
NC.winter = (function()
    local W = { on = false, gen = 0 }
    local ORDER = { "ArcticArt", "FrostyFriends", "SnowballSkirmish", "SkatingSpotlight" }
    local LABEL = {
        ArcticArt = "Arctic Art",
        FrostyFriends = "Frosty Friends",
        SnowballSkirmish = "Snowball Skirmish",
        SkatingSpotlight = "Skating Spotlight",
    }
    local enabled = { ArcticArt = true, FrostyFriends = true, SnowballSkirmish = true, SkatingSpotlight = true }
    -- no jumping in the planned paths (live, jump paths climbed onto things); a jump only when the walk is really stuck
    local AGENTS = {
        { AgentRadius = 2, AgentHeight = 5, AgentCanJump = false },
        { AgentRadius = 1.5, AgentHeight = 5, AgentCanJump = false },
    }
    local CollectionService = game:GetService("CollectionService")
    local statusLabel, lastText
    local WEH, Equipment, QTEMod
    local qteConn
    local bad = setmetatable({}, { __mode = "k" }) -- object -> time it may be tried again
    local lastTeleport = 0

    local function setStatus(text)
        if statusLabel and text ~= lastText then
            lastText = text
            withUiIdentity(function()
                statusLabel:Set("Status: " .. text)
            end)
        end
    end

    local function alive(g)
        return running and W.on and W.gen == g
    end

    local function pause(a, b)
        task.wait(a + math.random() * (b - a))
    end

    local function flatDist(a, b)
        return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
    end

    local function mods()
        if not WEH then
            pcall(function()
                WEH = require(PlayerModules:WaitForChild("_Event", 5):WaitForChild("WinterEventHandler", 5))
            end)
        end
        if not Equipment then
            pcall(function()
                Equipment = require(ReplicatedStorage.Modules:WaitForChild("EquipmentService", 5))
            end)
        end
        if not QTEMod then
            QTEMod = PlayerModules:FindFirstChild("_UI") and PlayerModules._UI:FindFirstChild("MinigameHandler")
            QTEMod = QTEMod and QTEMod:FindFirstChild("QTE")
        end
        return WEH ~= nil and WEH.SeasonalMinigames ~= nil and Equipment ~= nil
    end

    local function state()
        local n = ReplicatedStorage:FindFirstChild("Modules")
        for _, name in ipairs({ "EventService", "WinterEventService", "SeasonalMinigameState" }) do
            n = n and n:FindFirstChild(name)
        end
        return n
    end

    -- the minigame being played now (nil in the break)
    local function current()
        local st = state()
        local on = st and st:FindFirstChild("HasOngoingMinigame")
        local idx = st and st:FindFirstChild("CurrentMinigameIndex")
        if on and idx and on.Value and idx.Value >= 1 then
            return ORDER[idx.Value]
        end
    end

    local function inArea()
        local ok, v = pcall(function()
            return WEH.SeasonalMinigames._isInArea == true
        end)
        return ok and v
    end

    local function collider()
        local a = workspace:FindFirstChild("_game")
        a = a and a:FindFirstChild("SeasonalMinigamesArea")
        return a and a:FindFirstChild("TouchCollider")
    end

    local function equipped()
        local ok, e = pcall(function()
            return Equipment:GetEquipped(LocalPlayer)
        end)
        return ok and e or nil
    end

    -- the child of a minigame spot that carries the game's interaction. Found live: a spot can hold several models of the
    -- same name with only one registered (FindFirstChild gave a leftover one, so the interaction never ran)
    local function liveChild(o, name)
        local reg = getInteractRegistry()
        local first
        for _, c in ipairs(o:GetChildren()) do
            if c.Name == name then
                if reg and reg[c] then
                    return c
                end
                first = first or c
            end
        end
        return reg == nil and first or nil
    end

    -- the game's own interaction on `obj` whose text is `want` (the same callback the prompt runs)
    local function interact(obj, want)
        local reg = getInteractRegistry()
        local entry = reg and reg[obj]
        local gens = entry and entry[1]
        if type(gens) ~= "table" then
            return false
        end
        for _, gen in ipairs(gens) do
            if type(gen) == "function" then
                local ok, text, _, cb = pcall(gen)
                if ok and text == want and type(cb) == "function" then
                    return (pcall(cb))
                end
            end
        end
        return false
    end

    local function timeText()
        local ok, idx, e, active = pcall(function()
            return WEH.SeasonalMinigames.Service:ResolveCycle()
        end)
        if not ok then
            return ""
        end
        if active then
            return math.max(0, math.floor(180 - e)) .. " s left"
        end
        return LABEL[ORDER[idx % #ORDER + 1]] .. " in " .. math.max(0, math.floor(300 - e)) .. " s"
    end

    local function tasksText()
        local st = state()
        local mine = st and st:FindFirstChild("DataValues") and st.DataValues:FindFirstChild(LocalPlayer.UserId .. "_Tasks")
        local group = st and st:FindFirstChild("Group_Tasks")
        return (mine and mine.Value or 0) .. "/12, group " .. (group and group.Value or 0) .. "/36"
    end

    -- Walking: Humanoid:MoveTo toward a point 3 studs ahead on the pathfinding line (only ever forward along it), a jump
    -- at the path's jump waypoints; done as soon as `arrive` is true. No headway for 0.9 s: a jump, then planned again
    local function hop(hum)
        hum.Jump = true
        if hum.FloorMaterial ~= Enum.Material.Air then
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end

    local function plan(from, to)
        for _, cfg in ipairs(AGENTS) do
            local p = PathfindingService:CreatePath(cfg)
            local ok = pcall(function()
                p:ComputeAsync(from, to)
            end)
            if ok and p.Status == Enum.PathStatus.Success then
                local wps = p:GetWaypoints()
                if #wps > 0 and flatDist(wps[#wps].Position, to) < 3 then
                    return wps
                end
            end
        end
    end

    local function stopWalk()
        local _, hum, root = getChar()
        if hum and root then
            hum:MoveTo(root.Position)
        end
    end

    -- Found live: the minigame props (citizens, bags, ice blocks) are made on this
    -- client only, solid, and pathfinding does not see them (a path planned across a citizen went straight through it),
    -- so the walk climbed onto citizens / bags and ran into ice blocks. They are collected here as circles and the planned
    -- line is bent round them before walking (never a reaction while walking)
    local PROP_TAGS = {
        { "FrostyFriends:NPC", "NPC" },
        { "FrostyFriends:Bag", "Bag" },
        { "ArcticArt:IceBlock", "IceBlock" },
    }
    -- a served / hit citizen is taken off its spot for ~5 s and put back there (seen live: the walk went through the
    -- empty spot and climbed the citizen when it came back), so a citizen's spot stays blocked while it is away
    local function propObstacles(skip)
        local out = {}
        for _, t in ipairs(PROP_TAGS) do
            for _, o in ipairs(CollectionService:GetTagged(t[1])) do
                local m = o:FindFirstChild(t[2])
                if t[1] == "ArcticArt:IceBlock" and o:IsA("BasePart") then
                    -- an ice block spot is always blocked (found in the game's ArcticArtHandler: a finished block sinks
                    -- into the ground and leaves a solid MeltedPile 7.9 studs wide, and 5 s later a new block rises there
                    -- over 3 s - a path planned while the spot was empty walked into it); every model on the spot counts
                    table.insert(out, { p = o.Position, r = 4.8 })
                    for _, c in ipairs(o:GetChildren()) do
                        if c:IsA("Model") and c ~= skip then
                            local ok, cf, size = pcall(c.GetBoundingBox, c)
                            if ok then
                                table.insert(out, { p = cf.Position, r = math.max(size.X, size.Z) / 2 + 1.8 })
                            end
                        end
                    end
                elseif m and m:IsA("Model") then
                    if m ~= skip then
                        local ok, cf, size = pcall(m.GetBoundingBox, m)
                        if ok then
                            table.insert(out, { p = cf.Position, r = math.max(size.X, size.Z) / 2 + 1.8 })
                        end
                    end
                elseif t[2] == "NPC" and o:IsA("BasePart") and not o:GetAttribute("Destroying") then
                    table.insert(out, { p = o.Position, r = 3.6 })
                end
            end
        end
        -- the area's own small decor (live: an "Open Cardboard Box" in AreaAssets.Decor was climbed; pathfinding does not
        -- see it either); the big pieces (ground, rink) are left out
        local decor = workspace:FindFirstChild("_game")
        for _, name in ipairs({ "SeasonalMinigamesArea", "AreaAssets", "Decor" }) do
            decor = decor and decor:FindFirstChild(name)
        end
        for _, m in ipairs(decor and decor:GetChildren() or {}) do
            if m:IsA("Model") or m:IsA("BasePart") then
                local ok, cf, size = pcall(function()
                    if m:IsA("Model") then
                        return m:GetBoundingBox()
                    end
                    return m.CFrame, m.Size
                end)
                if ok and size.X < 14 and size.Z < 14 and size.Y > 0.4 then
                    table.insert(out, { p = cf.Position, r = math.max(size.X, size.Z) / 2 + 1.8 })
                end
            end
        end
        return out
    end

    local floorParams = RaycastParams.new()
    floorParams.FilterType = Enum.RaycastFilterType.Exclude
    local function floorY(pos)
        floorParams.FilterDescendantsInstances = { LocalPlayer.Character, workspace:FindFirstChild("MouseIgnore") }
        local h = workspace:Raycast(Vector3.new(pos.X, pos.Y + 6, pos.Z), Vector3.new(0, -14, 0), floorParams)
        return h and h.Position.Y
    end

    -- a spot that is outside every prop and on the same floor level as `ref` (no ledge, nothing to climb)
    local function freeSpot(pt, ref, obs)
        for _, o in ipairs(obs) do
            if flatDist(pt, o.p) < o.r then
                return false
            end
        end
        local y = floorY(pt)
        return y ~= nil and ref ~= nil and math.abs(y - ref) <= 1.2
    end

    -- the area's own client-side things of any shape (found live in Snowball Skirmish: Decor.Fencing.IceCastle, 32 x 32,
    -- and the AreaAssets snow mounds up to 2.2 studs high, with citizens standing on them; pathfinding sees none of
    -- them): every line piece is swept with a box the size of the character, from knee to head height, against
    -- SeasonalMinigamesArea.AreaAssets; a piece that hits gets a side point (2.5-8 studs off where it hits) whose two new
    -- pieces sweep clear
    local castParams = RaycastParams.new()
    castParams.FilterType = Enum.RaycastFilterType.Include
    local function sweepHit(a, b, fy)
        local d = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
        if d.Magnitude < 0.3 then
            return nil
        end
        local o = Vector3.new(a.X, fy + 2.4, a.Z)
        local ok, hit = pcall(function()
            return workspace:Blockcast(CFrame.lookAt(o, o + d), Vector3.new(2.6, 3.2, 1), d, castParams)
        end)
        return ok and hit or nil
    end
    local function castClean(line)
        for i = 1, #line - 1 do
            local fy = floorY(line[i])
            if fy and sweepHit(line[i], line[i + 1], fy) then
                return false
            end
        end
        return true
    end
    local function detourCast(line)
        local assets = workspace:FindFirstChild("_game")
        assets = assets and assets:FindFirstChild("SeasonalMinigamesArea")
        assets = assets and assets:FindFirstChild("AreaAssets")
        if not assets then
            return line
        end
        -- everything of the area except its ground pieces (Decor.Ground: live, the Snow patch lying across the end of the
        -- walkway into the area was gone round, pulling the walk off to the side by the lamp post)
        local list = {}
        for _, c in ipairs(assets:GetChildren()) do
            if c.Name == "Decor" then
                for _, d in ipairs(c:GetChildren()) do
                    if d.Name ~= "Ground" then
                        table.insert(list, d)
                    end
                end
            else
                table.insert(list, c)
            end
        end
        castParams.FilterDescendantsInstances = list
        for _ = 1, 12 do
            local fixed = false
            for i = 1, #line - 1 do
                local a, b = line[i], line[i + 1]
                local fy = floorY(a)
                local hit = fy and sweepHit(a, b, fy)
                if hit then
                    local d = Vector3.new(b.X - a.X, 0, b.Z - a.Z).Unit
                    local perp = Vector3.new(-d.Z, 0, d.X)
                    local hp = Vector3.new(hit.Position.X, a.Y, hit.Position.Z)
                    for _, k in ipairs({ 2.5, 4, 6, 8 }) do
                        for _, s in ipairs({ 1, -1 }) do
                            local c = hp + perp * (k * s) - d * 1.5
                            local cy = floorY(c)
                            if cy and math.abs(cy - fy) <= 1.2 and not sweepHit(a, c, fy) and not sweepHit(c, b, fy) then
                                table.insert(line, i + 1, c)
                                fixed = true
                                break
                            end
                        end
                        if fixed then
                            break
                        end
                    end
                    if fixed then
                        break
                    end
                end
            end
            if not fixed then
                break
            end
        end
        return line
    end

    -- a line piece that crosses a prop gets a point beside the prop (the side it passes on, else the other side)
    local function detour(line, obs)
        if #obs == 0 then
            line = detourCast(line)
            return line, castClean(line)
        end
        for _ = 1, 16 do
            local fixed = false
            for i = 1, #line - 1 do
                local a, b = line[i], line[i + 1]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                if l2 > 0.01 then
                    for _, o in ipairs(obs) do
                        local t = Vector3.new(o.p.X - a.X, 0, o.p.Z - a.Z):Dot(ab) / l2
                        if t > 0 and t < 1 and flatDist(a, o.p) >= o.r and flatDist(b, o.p) >= o.r then
                            local q = a + (b - a) * t
                            local off = Vector3.new(q.X - o.p.X, 0, q.Z - o.p.Z)
                            if off.Magnitude < o.r then
                                local side = off.Magnitude > 0.05 and off.Unit or Vector3.new(-ab.Z, 0, ab.X).Unit
                                local ref = floorY(q)
                                for _, s in ipairs({ side, -side }) do
                                    local pt = o.p + s * (o.r + 0.5)
                                    pt = Vector3.new(pt.X, q.Y, pt.Z)
                                    if freeSpot(pt, ref, obs) then
                                        table.insert(line, i + 1, pt)
                                        fixed = true
                                        break
                                    end
                                end
                                if fixed then
                                    break
                                end
                            end
                        end
                    end
                end
                if fixed then
                    break
                end
            end
            if not fixed then
                break
            end
        end
        line = detourCast(line)
        -- clean = no piece still crosses a prop (none was left that could not be gone round)
        for i = 1, #line - 1 do
            local a, b = line[i], line[i + 1]
            local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
            local l2 = ab:Dot(ab)
            if l2 > 0.01 then
                for _, o in ipairs(obs) do
                    local t = Vector3.new(o.p.X - a.X, 0, o.p.Z - a.Z):Dot(ab) / l2
                    if t > 0 and t < 1 and flatDist(a, o.p) >= o.r and flatDist(b, o.p) >= o.r
                        and flatDist(a + (b - a) * t, o.p) < o.r - 0.6 then
                        return line, false
                    end
                end
            end
        end
        return line, castClean(line)
    end

    -- where to stand for a citizen / ice block: on a ring round it, outside every other prop and on the character's own
    -- floor level, the nearest such spot (another side when the near one is blocked or on a ledge)
    local function standSpot(center, r, skip, from)
        local obs = propObstacles(skip)
        local ref = floorY(from)
        local best, bd
        for k = 0, 11 do
            local ang = k * math.pi / 6
            local pt = center + Vector3.new(math.cos(ang), 0, math.sin(ang)) * r
            pt = Vector3.new(pt.X, from.Y, pt.Z)
            if freeSpot(pt, ref, obs) then
                local d = flatDist(pt, from)
                if not bd or d < bd then
                    best, bd = pt, d
                end
            end
        end
        return best
    end

    -- the size of a prop model on the ground (half its width) + room for the character. Live, a ring of +2.2 with 1.5 of
    -- arrival slack ended 2.3 studs from a citizen's middle, touching its feet: +2.8 with 1.0 slack keeps ~3.5 off
    local function propRing(m)
        local ok, _, size = pcall(m.GetBoundingBox, m)
        return ok and math.max(size.X, size.Z) / 2 + 2.8 or 4.5
    end

    -- Skating input. Found live (HotbarUI.EquippedModules.IceSkates): on Ice Skates the game's own glide sets the
    -- character's velocity every physics step from the player's move input (PlayerModule controls :GetMoveVector(),
    -- camera-relative) and calls Humanoid:Move itself, so a MoveTo alone left the skater at 4-5 studs/s (WalkSpeed 14).
    -- While skating, the direction to the next waypoint is given as that move input (what holding the key does); it is
    -- taken away as soon as Skating Spotlight is not being played here
    local controls, skateVec, skateOn = nil, Vector3.zero, false
    local function setSkateInput(dir, mag)
        if not controls then
            pcall(function()
                controls = require(LocalPlayer:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule")):GetControls()
            end)
        end
        if not controls then
            return
        end
        local cam = workspace.CurrentCamera
        if dir and cam then
            local look = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
            if look.Magnitude < 0.01 then
                look = Vector3.new(cam.CFrame.UpVector.X, 0, cam.CFrame.UpVector.Z)
            end
            look = look.Unit
            -- mag (0-1) = how hard the key is held: the skates' target speed is mag x WalkSpeed
            skateVec = Vector3.new(dir:Dot(look:Cross(Vector3.yAxis)), 0, -dir:Dot(look)) * (mag or 1)
            if not skateOn then
                controls.GetMoveVector = function()
                    local v = skateVec
                    return { X = v.X, Y = 0, Z = v.Z, Magnitude = v.Magnitude, Unit = v.Magnitude > 0 and v.Unit or v }
                end
                skateOn = true
            end
        else
            skateVec = Vector3.zero
            if skateOn then
                controls.GetMoveVector = nil
                skateOn = false
            end
        end
    end

    -- path smoothing for the walk into the area: a waypoint is skipped when the straight stretch past it is clear (a box
    -- the size of the character, knee to head, against everything in the world - lamp posts too) and the floor under it
    -- stays at the same level. Found live: PathfindingService's path from the walkway into the area went up the walkway's
    -- side first and then along the area's edge (an L), though the straight middle line was clear
    local function clearStraight(a, b)
        local fy = floorY(a)
        if not fy then
            return false
        end
        local d = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
        if d.Magnitude < 0.5 then
            return true
        end
        local o = Vector3.new(a.X, fy + 2.4, a.Z)
        local ok, hit = pcall(function()
            return workspace:Blockcast(CFrame.lookAt(o, o + d), Vector3.new(3, 3.2, 1), d, floorParams)
        end)
        if not ok or hit then
            return false
        end
        for t = 3, d.Magnitude, 3 do
            local y = floorY(a + d.Unit * t)
            if not y or math.abs(y - fy) > 1.2 then
                return false
            end
        end
        return true
    end
    local function smoothLine(line)
        local out, i = { line[1] }, 1
        while i < #line do
            local j = #line
            while j > i + 1 and not clearStraight(line[i], line[j]) do
                j -= 1
            end
            table.insert(out, line[j])
            i = j
        end
        return out
    end

    local function walk(goal, arrive, g, abort, skip, strict, smooth)
        for _ = 1, 4 do
            if not alive(g) or (abort and abort()) then
                return false
            end
            local _, hum, root = getChar()
            if not (hum and root) then
                return false
            end
            if arrive(root.Position) then
                return true
            end
            local wps = plan(root.Position, goal)
            local line = {}
            if wps then
                for i, w in ipairs(wps) do
                    line[i] = w.Position
                end
            else
                line = { root.Position, goal }
            end
            if smooth then
                floorParams.FilterDescendantsInstances = { LocalPlayer.Character, workspace:FindFirstChild("MouseIgnore") }
                line = smoothLine(line)
            end
            local clean
            line, clean = detour(line, propObstacles(skip))
            if not clean and strict then
                -- no way round the props to this spot: not forced through (the caller picks another target)
                return false
            end
            local seg, stuck, replan = 1, false, false
            local ref, refT = root.Position, os.clock()
            local lastAim, lastMoveT, lastProps = nil, 0, os.clock()
            while alive(g) and not (abort and abort()) do
                local p = root.Position
                if arrive(p) then
                    return true
                end
                -- the props are looked at again every 0.5 s: a new one across the rest of the way (an ice block rising,
                -- a sculpture appearing, a citizen back on its spot) means the way is planned again from here
                if clean and os.clock() - lastProps > 0.5 then
                    lastProps = os.clock()
                    local obs = propObstacles(skip)
                    local a = p
                    for k = seg + 1, #line do
                        local b = line[k]
                        local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                        local l2 = ab:Dot(ab)
                        if l2 > 0.01 then
                            for _, o in ipairs(obs) do
                                local t = Vector3.new(o.p.X - a.X, 0, o.p.Z - a.Z):Dot(ab) / l2
                                if t > 0 and t < 1 and flatDist(a, o.p) >= o.r and flatDist(b, o.p) >= o.r
                                    and flatDist(a + (b - a) * t, o.p) < o.r - 0.6 then
                                    replan = true
                                    break
                                end
                            end
                        end
                        if replan then
                            break
                        end
                        a = b
                    end
                    if replan then
                        break
                    end
                end
                while seg < #line - 1 do
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                    if t >= 1 or flatDist(p, b) <= 1.5 then
                        seg += 1
                    else
                        break
                    end
                end
                local a, b = line[seg], line[seg + 1] or line[seg]
                local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                local l2 = ab:Dot(ab)
                local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                local cur, left, aim = a:Lerp(b, t), 3, line[#line]
                local k = seg
                while k < #line do
                    local nxt = line[k + 1]
                    local d = flatDist(cur, nxt)
                    if d >= left then
                        aim = cur:Lerp(nxt, d > 1e-6 and left / d or 1)
                        break
                    end
                    left -= d
                    cur = nxt
                    k += 1
                end
                if flatDist(p, aim) < 1.5 then
                    if seg < #line - 1 then
                        seg += 1
                        aim = line[seg + 1]
                    else
                        aim = goal
                    end
                end
                local spd = Vector3.new(root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z).Magnitude
                if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.5
                    or (spd < 2 and os.clock() - lastMoveT > 0.15) then
                    hum:MoveTo(aim)
                    lastAim, lastMoveT = aim, os.clock()
                end
                if os.clock() - refT > 0.9 then
                    if flatDist(p, ref) < 0.5 then
                        stuck = true
                        break
                    end
                    ref, refT = p, os.clock()
                end
                RunService.Heartbeat:Wait()
            end
            if replan then
                continue
            end
            if not stuck then
                return false
            end
            -- really stuck (no headway for 0.9 s): one jump toward the next point, then planned again
            hum:MoveTo(line[math.min(seg + 1, #line)])
            hop(hum)
            local t0 = os.clock()
            while alive(g) and os.clock() - t0 < 0.6 do
                RunService.Heartbeat:Wait()
            end
        end
        return false
    end

    -- where to walk into the area: up the middle of the walkway the character stands on. Found live: the arrival spot is
    -- on RoadsNetwork.Sidewalk.Sidewalk_0 (24.5 x 70, turned 45 degrees) and the old target, the nearest point 10 studs
    -- inside the area's box, was off to the walkway's side by the lamp posts, with the walk stopping on the boundary. So:
    -- the walkway's long middle line, followed toward the area until 20 studs inside it on every side (live, 12 ended
    -- only ~10 in from the near edge); without a long walkway underfoot, the area's middle
    local function entryGoal(col, root)
        floorParams.FilterDescendantsInstances = { LocalPlayer.Character, workspace:FindFirstChild("MouseIgnore") }
        local h = workspace:Raycast(root.Position, Vector3.new(0, -10, 0), floorParams)
        local part = h and h.Instance
        local axis
        if part and part:IsA("BasePart") then
            if part.Size.Z > part.Size.X * 2 then
                axis = part.CFrame.LookVector
            elseif part.Size.X > part.Size.Z * 2 then
                axis = part.CFrame.RightVector
            end
        end
        local function deepInside(pt)
            local rel = col.CFrame:PointToObjectSpace(pt)
            return math.abs(rel.X) <= col.Size.X / 2 - 20 and math.abs(rel.Z) <= col.Size.Z / 2 - 20
        end
        if axis then
            axis = Vector3.new(axis.X, 0, axis.Z).Unit
            if axis:Dot(col.Position - root.Position) < 0 then
                axis = -axis
            end
            local o = part.Position
            local start = Vector3.new(o.X, root.Position.Y, o.Z)
                + axis * Vector3.new(root.Position.X - o.X, 0, root.Position.Z - o.Z):Dot(axis)
            for t = 0, 200, 2 do
                local pt = start + axis * t
                if deepInside(pt) then
                    -- first onto the middle line a few studs ahead (live, from an arrival spot 6 studs off it the path
                    -- cut the corner up the walkway's side to the area's edge), then along it
                    return pt, start + axis * math.min(4, t)
                end
            end
        end
        return Vector3.new(col.Position.X, root.Position.Y, col.Position.Z)
    end

    -- into the minigame area: the game's teleport when far away (waits for its loading screen to be gone), then walked in
    -- up the middle of the walkway (entryGoal) to a spot 20 studs inside the area, not stopping at its edge
    local function ensureArea(g)
        if inArea() then
            return true
        end
        local col = collider()
        local _, _, root = getChar()
        if not (col and root) then
            return false
        end
        if flatDist(root.Position, col.Position) > 250 then
            if os.clock() - lastTeleport < 20 then
                return false
            end
            lastTeleport = os.clock()
            setStatus("Teleporting to the Seasonal Minigames")
            pcall(function()
                WEH:GoToEventArea("WinterActivities")
            end)
            local t0 = os.clock()
            while alive(g) and os.clock() - t0 < 30 do
                local lg = LocalPlayer.PlayerGui:FindFirstChild("LoadingGui")
                if not (lg and lg.Enabled) then
                    break
                end
                task.wait(0.25)
            end
            task.wait(1)
            _, _, root = getChar()
            if not (alive(g) and root) then
                return false
            end
        end
        local goal, onLine = entryGoal(col, root)
        setStatus("Walking into the minigame area")
        if onLine then
            walk(onLine, function(p)
                return flatDist(p, onLine) < 2
            end, g, nil, nil, nil, true)
        end
        walk(goal, function(p)
            return flatDist(p, goal) < 3
        end, g, nil, nil, nil, true)
        stopWalk()
        return inArea()
    end

    local function notStill(name)
        return function()
            return current() ~= name
        end
    end

    -- walks to a free side of a prop (standSpot) along the prop-aware line; false when there is no way there. The prop
    -- itself stays an obstacle on the way (live: a spot on its far side was walked to straight across it); the spot is
    -- outside its circle (ring 2.8 vs 1.8 room)
    -- reach (optional): done as soon as the prop is within this flat distance (Arctic Art: in sculpting reach), so the
    -- walk never goes round the prop to reach one exact spot on its ring
    local function approach(m, center, g, mini, reach)
        local _, _, root = getChar()
        if not root then
            return false
        end
        if reach and flatDist(root.Position, center) <= reach then
            return true
        end
        local spot = standSpot(center, propRing(m), m, root.Position)
        if not spot then
            return false
        end
        return walk(spot, function(p)
            return flatDist(p, spot) <= 1 or (reach ~= nil and flatDist(p, center) <= reach)
        end, g, notStill(mini), nil, true)
    end

    local function playingTracks()
        local set = {}
        local _, hum = getChar()
        local an = hum and hum:FindFirstChildOfClass("Animator")
        for _, tr in ipairs(an and an:GetPlayingAnimationTracks() or {}) do
            set[tr] = true
        end
        return set
    end

    -- the animation track the sculpt started (by its name, else the first new track that does not loop), until it ends
    local function waitCarve(before, g, early)
        local _, hum = getChar()
        local an = hum and hum:FindFirstChildOfClass("Animator")
        if not an then
            return false
        end
        local track
        local t0 = os.clock()
        while alive(g) and not track and os.clock() - t0 < 1 do
            local fallback
            for _, tr in ipairs(an:GetPlayingAnimationTracks()) do
                if not before[tr] then
                    if tr.Animation and tr.Animation.Name:find("Carve", 1, true) then
                        track = tr
                        break
                    elseif not tr.Looped then
                        fallback = fallback or tr
                    end
                end
            end
            track = track or fallback
            if not track then
                task.wait(0.05)
            end
        end
        if not track then
            return false
        end
        -- early (the last cut): done at 80% of the animation, when a player walks off (measured live: ~0.9-1.1 s after
        -- the last cut began, the carve being 1.13 s)
        t0 = os.clock()
        while alive(g) and track.IsPlaying and os.clock() - t0 < 5
            and not (early and track.Length > 0 and track.TimePosition >= track.Length * 0.8) do
            task.wait(0.03)
        end
        return true
    end

    -- Arctic Art: ArcticArt:IceBlock spots, each with an IceBlock (State 0-2 = can be sculpted, 3 = done; Special = 2
    -- points); "I_Sculpt" three times (Disabled for ~0.3 s after each), the game sends the finished sculpture itself
    local function arcticStep(g, root)
        local best, bs
        for _, o in ipairs(CollectionService:GetTagged("ArcticArt:IceBlock")) do
            local ib = liveChild(o, "IceBlock")
            local s = ib and ib:GetAttribute("State")
            if ib and not o:GetAttribute("Destroying") and type(s) == "number" and s >= 0 and s < 3
                and not (bad[ib] and bad[ib] > os.clock()) then
                local score = flatDist(o.Position, root.Position) - (ib:GetAttribute("Special") and 40 or 0) - (s > 0 and 20 or 0)
                if not bs or score < bs then
                    best, bs = o, score
                end
            end
        end
        if not best then
            setStatus("Arctic Art: waiting for an ice block (" .. timeText() .. ")")
            task.wait(0.5)
            return
        end
        local ib = liveChild(best, "IceBlock")
        setStatus("Arctic Art: sculpting " .. (ib:GetAttribute("Special") and "a special block" or "an ice block")
            .. " (" .. tasksText() .. ", " .. timeText() .. ")")
        local okBox, box = pcall(ib.GetBoundingBox, ib)
        -- walked only until the block is in sculpting reach (its ring + 1 stud, inside the game's 10-stud prompt range)
        local center = okBox and Vector3.new(box.Position.X, best.Position.Y, box.Position.Z)
        if not (center and approach(ib, center, g, "ArcticArt", propRing(ib) + 1)) then
            bad[ib] = os.clock() + 5
            return
        end
        stopWalk()
        -- sculpted the moment the game's prompt is there: the I_Sculpt prompt is offered again as soon as the block's
        -- Disabled attribute clears (0.4 s after a cut), not after the 1.13 s carve animation
        for _ = 1, 8 do
            local s = ib:GetAttribute("State")
            if not (alive(g) and ib.Parent) or type(s) ~= "number" or s < 0 or s >= 3 then
                break
            end
            if not ib:GetAttribute("Disabled") then
                local before = s == 2 and playingTracks()
                if not interact(ib, "I_Sculpt") then
                    bad[ib] = os.clock() + 5
                    break
                end
                if s == 2 then
                    -- the last cut: the game's shatter / reveal comes 0.5 s after State 3, inside this carve animation,
                    -- so it is left at 80% of it (measured live: the player walks off ~0.9-1.1 s after the last cut began)
                    waitCarve(before, g, true)
                    break
                end
            end
            local t0 = os.clock()
            while alive(g) and os.clock() - t0 < 0.3 and not ib:GetAttribute("Disabled") do
                task.wait() -- (the cut sets Disabled at once)
            end
            while alive(g) and os.clock() - t0 < 2 and ib:GetAttribute("Disabled") do
                task.wait()
            end
            pause(0.02, 0.08)
        end
    end

    -- Frosty Friends: FrostyFriends:Bag spots (a "Bag" with ClothingID; taken with "I_Take") and FrostyFriends:NPC spots (an
    -- "NPC" whose ClothingID is the bubble, Special = VIP; given with "I_Give" while holding the same ClothingID)
    local function frostyStep(g, root)
        local held = equipped()
        local heldId = held and held:GetAttribute("ClothingID")
        local npcs = {}
        for _, o in ipairs(CollectionService:GetTagged("FrostyFriends:NPC")) do
            local m = liveChild(o, "NPC")
            if m and not o:GetAttribute("Disabled") and not o:GetAttribute("Destroying") and m:GetAttribute("ClothingID")
                and not (bad[m] and bad[m] > os.clock()) then
                table.insert(npcs, { o = o, m = m, id = m:GetAttribute("ClothingID"), sp = m:GetAttribute("Special") })
            end
        end
        if heldId then
            local best, bs
            for _, n in ipairs(npcs) do
                if n.id == heldId then
                    local score = flatDist(n.o.Position, root.Position) - (n.sp and 40 or 0)
                    if not bs or score < bs then
                        best, bs = n, score
                    end
                end
            end
            if not best then
                setStatus("Frosty Friends: waiting for a citizen who wants this (" .. timeText() .. ")")
                task.wait(0.5)
                return
            end
            setStatus("Frosty Friends: giving to " .. (best.sp and "a VIP" or "a citizen") .. " (" .. tasksText() .. ", " .. timeText() .. ")")
            if not approach(best.m, best.o.Position, g, "FrostyFriends") then
                bad[best.m] = os.clock() + 5
                return
            end
            stopWalk()
            pause(0.2, 0.45)
            if best.m:GetAttribute("ClothingID") == heldId and not best.o:GetAttribute("Disabled") then
                interact(best.m, "I_Give")
                local t0 = os.clock()
                repeat
                    task.wait(0.1)
                until not alive(g) or os.clock() - t0 > 3 or equipped() ~= held
            end
            pause(0.3, 0.6)
            return
        end
        -- not holding a bag: the bag + citizen pair with the shortest walk (a VIP counts 40 studs nearer)
        local bestBag, bestScore
        for _, o in ipairs(CollectionService:GetTagged("FrostyFriends:Bag")) do
            local bag = liveChild(o, "Bag")
            local id = bag and bag:GetAttribute("ClothingID")
            if id and not (o:GetAttribute("Equipped") or o:GetAttribute("DelaySpawn") or o:GetAttribute("Destroying")
                or o:GetAttribute("Disabled")) and not (bad[bag] and bad[bag] > os.clock()) then
                local d1 = flatDist(o.Position, root.Position)
                for _, n in ipairs(npcs) do
                    if n.id == id then
                        local score = d1 + flatDist(o.Position, n.o.Position) - (n.sp and 40 or 0)
                        if not bestScore or score < bestScore then
                            bestBag, bestScore = o, score
                        end
                    end
                end
            end
        end
        if not bestBag then
            setStatus("Frosty Friends: waiting for a bag (" .. timeText() .. ")")
            task.wait(0.5)
            return
        end
        local bag = liveChild(bestBag, "Bag")
        setStatus("Frosty Friends: taking a bag (" .. tasksText() .. ", " .. timeText() .. ")")
        if not approach(bag, bestBag.Position, g, "FrostyFriends") then
            bad[bag] = os.clock() + 5
            return
        end
        stopWalk()
        pause(0.15, 0.35)
        if not interact(bag, "I_Take") then
            bad[bag] = os.clock() + 3
            return
        end
        local t0 = os.clock()
        repeat
            task.wait(0.1)
            local e = equipped()
            if e and e:GetAttribute("ClothingID") then
                break
            end
        until not alive(g) or os.clock() - t0 > 3
    end

    -- Snowball Skirmish. Found live (SnowballSkirmishHandler / SnowballSkirmishService and logged throws): a throw
    -- sends only { Type = "SnowballSkirmish:ThrowSnowball" }, no aim data. The server picks the citizen from where the
    -- character stands and faces: a near one in front (hit up to 27 degrees off, never at 46 or more) within 30 studs.
    -- The citizens on the forts (4.5 studs higher) were hit from the ground from 7.6 to 18 studs, missed at 6 and 22+.
    -- The forts, rocks and bushes are made on this client and appear with the round, sometimes around where the
    -- character stands (live: a bush left it in a pocket of ground with no way out and it stood the whole round). So
    -- walking uses a map of the ground made once per round, and a character off the main ground first walks out.
    -- (PathfindingService took 129 ms on average and up to 1.7 s a request here with frames frozen: it is only used to
    -- walk out of a pocket, with a time limit.)
    local snow = (function()
        local ITEM = "SnowballSkirmishSnowball"
        local CELL, EDGE = 1.5, 2.5 -- grid size, studs kept inside the TouchCollider
        local SAFE, TOO_CLOSE, KEEP = 6, 4.5, 3.8 -- throwing distance floor, step back under, citizen radius on paths
        local WIDE = 1000 -- cell key = ix * WIDE + iz
        local map, mapKey -- this round's ground: open / main cells, citizen spots
        local learned = {} -- cells a walk snagged against: closed on later rounds' maps too
        local side, done, tries, missed = "left", {}, {}, {} -- missed: citizen spot -> places a throw failed from
        local lastGood, lastLeft, seenAt = os.clock(), 0, nil
        local gy = 0 -- the area's ground level (AreaAssets.Origin)
        local refused, forceMove = 0, false -- throws that left the ball in the hand; a walk asked for by the watchdog
        local autoJumpWas
        local rayParams = RaycastParams.new()
        rayParams.FilterType = Enum.RaycastFilterType.Exclude
        rayParams.RespectCanCollide = true
        local overParams = OverlapParams.new()
        overParams.FilterType = Enum.RaycastFilterType.Exclude
        overParams.RespectCanCollide = true
        local shotParams = RaycastParams.new()
        shotParams.FilterType = Enum.RaycastFilterType.Exclude

        -- seconds of this round still to play, from the game's own clock (0 = not being played)
        local function remaining()
            local ok, left = pcall(function()
                local S = WEH.SeasonalMinigames
                local i, e, active = S.Service:ResolveCycle()
                local duration = S.Config.MinigameDuration
                if ORDER[i] == "SnowballSkirmish" then
                    seenAt = nil
                    return active and duration - e or 0
                end
                -- the client's clock is behind / ahead of the server's state: counted from when the state said it began
                if current() == "SnowballSkirmish" then
                    seenAt = seenAt or os.clock()
                    return math.max(0, duration - (os.clock() - seenAt))
                end
                seenAt = nil
                return 0
            end)
            return ok and left or 0
        end
        local function over(g)
            return not alive(g) or current() ~= "SnowballSkirmish" or remaining() <= 0
        end

        local function assets()
            local a = workspace:FindFirstChild("_game")
            a = a and a:FindFirstChild("SeasonalMinigamesArea")
            return a and a:FindFirstChild("AreaAssets")
        end

        -- what the ground / space tests look through: players, the snowballs, the citizens and the piles
        local function refreshFilters()
            local list = { workspace:FindFirstChild("MouseIgnore") }
            for _, p in ipairs(Players:GetPlayers()) do
                if p.Character then
                    table.insert(list, p.Character)
                end
            end
            local shot = table.clone(list)
            for _, o in ipairs(CollectionService:GetTagged("SnowballSkirmish:SnowballPile")) do
                table.insert(list, o)
                table.insert(shot, o)
            end
            for _, o in ipairs(CollectionService:GetTagged("SnowballSkirmish:NPC")) do
                table.insert(list, o)
            end
            rayParams.FilterDescendantsInstances = list
            overParams.FilterDescendantsInstances = list
            shotParams.FilterDescendantsInstances = shot
        end

        local function floorAt(p)
            local h = workspace:Raycast(Vector3.new(p.X, gy + 5.6, p.Z), Vector3.new(0, -10, 0), rayParams)
            return h and h.Position.Y
        end

        local function cellOf(p)
            return math.floor((p.X - map.x0) / CELL), math.floor((p.Z - map.z0) / CELL)
        end
        local function keyOf(p)
            local ix, iz = cellOf(p)
            if ix >= 0 and iz >= 0 and ix < map.nx and iz < map.nz then
                return ix * WIDE + iz
            end
        end
        local function pointOf(k, y)
            return Vector3.new(map.x0 + (k // WIDE + 0.5) * CELL, y, map.z0 + (k % WIDE + 0.5) * CELL)
        end

        -- the round's ground, made once (a few milliseconds a frame): "open" = floor at ground level (never a rock or a
        -- fort) with nothing solid from knee to head and clear of the citizen spots and piles; "main" = the largest
        -- connected piece of it, which is where all walking happens
        local function buildMap(g)
            local col = collider()
            local m = {
                open = {}, main = {}, citizens = {},
                x0 = col.Position.X - col.Size.X / 2 + EDGE, z0 = col.Position.Z - col.Size.Z / 2 + EDGE,
                nx = math.floor((col.Size.X - 2 * EDGE) / CELL), nz = math.floor((col.Size.Z - 2 * EDGE) / CELL),
            }
            local circles = {}
            for _, o in ipairs(CollectionService:GetTagged("SnowballSkirmish:NPC")) do
                if o.Position.Y - gy <= 2 then
                    table.insert(m.citizens, o.Position)
                    table.insert(circles, { p = o.Position, r = KEEP })
                end
            end
            for _, o in ipairs(CollectionService:GetTagged("SnowballSkirmish:SnowballPile")) do
                if o.Position.Y - gy <= 2 then
                    table.insert(circles, { p = o.Position, r = 2 })
                end
            end
            local box = Vector3.new(1.6, 3.6, 1.6)
            local frame = os.clock()
            for ix = 0, m.nx - 1 do
                for iz = 0, m.nz - 1 do
                    local x, z = m.x0 + (ix + 0.5) * CELL, m.z0 + (iz + 0.5) * CELL
                    local blocked = false
                    for _, c in ipairs(circles) do
                        if (x - c.p.X) ^ 2 + (z - c.p.Z) ^ 2 < c.r * c.r then
                            blocked = true
                            break
                        end
                    end
                    if not blocked then
                        local y = floorAt(Vector3.new(x, gy, z))
                        if y and y <= gy + 1.5 and #workspace:GetPartBoundsInBox(CFrame.new(x, y + 2.9, z), box, overParams) == 0 then
                            m.open[ix * WIDE + iz] = true
                        end
                    end
                end
                if os.clock() - frame > 0.008 then
                    task.wait()
                    if over(g) then
                        return
                    end
                    frame = os.clock()
                end
            end
            for k in pairs(learned) do
                m.open[k] = nil
            end
            local seen, biggest = {}, {}
            for k in pairs(m.open) do
                if not seen[k] then
                    seen[k] = true
                    local piece, head = { k }, 1
                    while piece[head] do
                        local c = piece[head]
                        head += 1
                        for _, d in ipairs({ WIDE, -WIDE, 1, -1 }) do
                            if m.open[c + d] and not seen[c + d] then
                                seen[c + d] = true
                                table.insert(piece, c + d)
                            end
                        end
                    end
                    if #piece > #biggest then
                        biggest = piece
                    end
                end
            end
            for _, k in ipairs(biggest) do
                m.main[k] = true
            end
            map = m
        end

        local function nearestCitizen(p)
            local d = math.huge
            for _, q in ipairs(map.citizens) do
                d = math.min(d, flatDist(p, q))
            end
            return d
        end
        local function onMain(p)
            local ix, iz = cellOf(p)
            for dx = -1, 1 do
                for dz = -1, 1 do
                    if map.main[(ix + dx) * WIDE + iz + dz] then
                        return true
                    end
                end
            end
            return false
        end
        local function nearestMain(p, ok)
            local best, bd
            for k in pairs(map.main) do
                local q = pointOf(k, p.Y)
                local d = flatDist(p, q)
                if (not bd or d < bd) and (not ok or ok(q)) then
                    best, bd = q, d
                end
            end
            return best
        end

        -- no closed cell beside it (a character is wider than a cell: walked right along a wall it snags on it)
        local function roomy(k)
            return map.open[k + WIDE] and map.open[k - WIDE] and map.open[k + 1] and map.open[k - 1]
        end

        local function lineOpen(a, b)
            local d = flatDist(a, b)
            for i = 1, math.ceil(d / 0.75) do
                local k = keyOf(a:Lerp(b, math.min(i * 0.75 / d, 1)))
                if not (k and map.main[k]) then
                    return false
                end
            end
            return true
        end

        -- walking distance from `from` to every cell it can reach, in one pass (Dijkstra, 8 ways, no corner cutting):
        -- one search answers every spot / pile, instead of a path request for each
        -- (its tables are reused: a fresh set for every search was garbage to collect all round)
        local dist, came, heapD, heapK = {}, {}, {}, {}
        local floodMap, floodKey, size = nil, nil, 0
        local function push(d, k)
            size += 1
            local i = size
            while i > 1 and heapD[i // 2] > d do
                heapD[i], heapK[i] = heapD[i // 2], heapK[i // 2]
                i //= 2
            end
            heapD[i], heapK[i] = d, k
        end
        local function pop()
            local topD, topK = heapD[1], heapK[1]
            local d, k = heapD[size], heapK[size]
            size -= 1
            local i = 1
            while i * 2 <= size do
                local c = i * 2
                if c < size and heapD[c + 1] < heapD[c] then
                    c += 1
                end
                if heapD[c] >= d then
                    break
                end
                heapD[i], heapK[i] = heapD[c], heapK[c]
                i = c
            end
            heapD[i], heapK[i] = d, k
            return topD, topK
        end
        local function flood(from)
            local ix, iz = cellOf(from)
            -- the same search as last time (same map, same cell) is not made again
            if floodMap == map and floodKey == ix * WIDE + iz then
                return dist, came
            end
            floodMap, floodKey, size = map, ix * WIDE + iz, 0
            table.clear(dist)
            table.clear(came)
            for r = 0, 3 do
                for dx = -r, r do
                    for dz = -r, r do
                        local k = (ix + dx) * WIDE + iz + dz
                        if math.max(math.abs(dx), math.abs(dz)) == r and map.main[k] then
                            dist[k] = flatDist(from, pointOf(k, from.Y))
                            push(dist[k], k)
                        end
                    end
                end
                if size > 0 then
                    break
                end
            end
            local main = map.main
            while size > 0 do
                local d, k = pop()
                if d <= dist[k] then
                    for dx = -1, 1 do
                        for dz = -1, 1 do
                            local n = k + dx * WIDE + dz
                            if (dx ~= 0 or dz ~= 0) and main[n] and (dx == 0 or dz == 0 or (main[k + dx * WIDE] and main[k + dz])) then
                                -- (a cell along a wall costs more, so the way keeps off walls where it can)
                                local nd = d + ((dx ~= 0 and dz ~= 0) and CELL * 1.414 or CELL) + (roomy(n) and 0 or 1.2)
                                if not dist[n] or nd < dist[n] then
                                    dist[n], came[n] = nd, k
                                    push(nd, n)
                                end
                            end
                        end
                    end
                end
            end
            return dist, came
        end

        -- waypoints from `from` to `goal` out of a flood, straightened where the way is open
        local function pathTo(dist, came, from, goal)
            local k = keyOf(goal)
            if not (k and dist[k]) then
                local best, bd
                for _, d in ipairs({ WIDE, -WIDE, 1, -1, WIDE + 1, WIDE - 1, -WIDE + 1, -WIDE - 1 }) do
                    local n = (k or 0) + d
                    if k and dist[n] and (not bd or dist[n] < bd) then
                        best, bd = n, dist[n]
                    end
                end
                k = best
                if not k then
                    return nil
                end
            end
            local pts = {}
            while k do
                table.insert(pts, 1, pointOf(k, from.Y))
                k = came[k]
            end
            table.insert(pts, 1, from)
            if lineOpen(pts[#pts], goal) then
                table.insert(pts, goal)
            end
            -- straightened only over stretches that stay off the walls
            local function straight(a, b)
                if not lineOpen(a, b) then
                    return false
                end
                local d = flatDist(a, b)
                for s = 1, math.floor(d) - 1 do
                    local k = keyOf(a:Lerp(b, s / d))
                    if not (k and roomy(k)) then
                        return false
                    end
                end
                return true
            end
            -- (looked for forwards from each point: backwards from the far end tried every long stretch first)
            local out, i = { from }, 1
            while i < #pts do
                local j = i + 1
                while j < #pts and straight(pts[i], pts[j + 1]) do
                    j += 1
                end
                table.insert(out, pts[j])
                i = j
            end
            return out
        end

        -- off the main ground (something appeared around the character): walk out to it, by the game's pathfinder when
        -- it answers within 1.5 s, else straight at it, jumping only when stuck; another way when that one fails
        local function escape(g)
            local tried = {}
            for attempt = 1, 6 do
                local _, hum, root = getChar()
                if over(g) or not hum or onMain(root.Position) then
                    return
                end
                local goal = nearestMain(root.Position, function(q)
                    for _, t in ipairs(tried) do
                        if flatDist(q, t) < 4 then
                            return false
                        end
                    end
                    return true
                end)
                if not goal then
                    return
                end
                table.insert(tried, goal)
                setStatus("Snowball Skirmish: walking out of a blocked spot (" .. timeText() .. ")")
                local points = {}
                if attempt <= 2 then
                    local wps, answered
                    local asking = task.spawn(function()
                        wps = plan(root.Position, goal)
                        answered = true
                    end)
                    local t0 = os.clock()
                    while not answered and os.clock() - t0 < 1.5 do
                        task.wait(0.05)
                    end
                    if not answered then
                        pcall(task.cancel, asking)
                    end
                    for i = 2, wps and #wps or 0 do
                        table.insert(points, wps[i].Position)
                    end
                end
                table.insert(points, goal)
                for _, point in ipairs(points) do
                    hum:MoveTo(point)
                    local ref, refT, t0, jumped = root.Position, os.clock(), os.clock(), false
                    while not over(g) and flatDist(root.Position, point) > 1 and os.clock() - t0 < 3 do
                        if os.clock() - refT > 0.6 then
                            if flatDist(root.Position, ref) < 0.4 then
                                if jumped then
                                    break
                                end
                                jumped = true
                                hop(hum)
                                hum:MoveTo(point)
                            end
                            ref, refT = root.Position, os.clock()
                        end
                        RunService.Heartbeat:Wait()
                    end
                    if flatDist(root.Position, point) > 1.5 then
                        break
                    end
                end
            end
        end

        -- Humanoid:MoveTo toward a point 2 studs ahead on the path. No headway for 0.8 s: planned again; the second time
        -- the ground ahead is closed on the map and the character jumps (only when really stuck)
        local function walkTo(g, goal, arrive, limit)
            local deadline = os.clock() + math.min(limit, math.max(remaining(), 0))
            for attempt = 1, 4 do
                local _, hum, root = getChar()
                if over(g) or not hum or not map then
                    break
                end
                if arrive(root.Position) then
                    stopWalk()
                    return true
                end
                if not onMain(root.Position) then
                    escape(g)
                end
                local dist, came = flood(root.Position)
                local line = pathTo(dist, came, root.Position, goal)
                if not line or #line < 2 then
                    break
                end
                local seg, stuck, aim = 1, false, line[2]
                local ref, refT, lastMoveT, lastAim = root.Position, os.clock(), 0, nil
                while not over(g) and os.clock() < deadline do
                    local p = root.Position
                    if arrive(p) or flatDist(p, line[#line]) < 0.6 then
                        stopWalk()
                        return arrive(p)
                    end
                    while seg < #line - 1 do
                        local a, b = line[seg], line[seg + 1]
                        local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                        local l2 = ab:Dot(ab)
                        local t = l2 > 1e-6 and Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2 or 1
                        if t >= 1 or flatDist(p, b) <= 1 then
                            seg += 1
                        else
                            break
                        end
                    end
                    local a, b = line[seg], line[seg + 1]
                    local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
                    local l2 = ab:Dot(ab)
                    local t = l2 > 1e-6 and math.clamp(Vector3.new(p.X - a.X, 0, p.Z - a.Z):Dot(ab) / l2, 0, 1) or 1
                    local cur, left, k = a:Lerp(b, t), 2, seg
                    aim = line[#line]
                    while k < #line do
                        local d = flatDist(cur, line[k + 1])
                        if d >= left then
                            aim = cur:Lerp(line[k + 1], d > 1e-6 and left / d or 1)
                            break
                        end
                        left -= d
                        cur = line[k + 1]
                        k += 1
                    end
                    if not lastAim or flatDist(aim, lastAim) > 0.3 or os.clock() - lastMoveT > 0.25 then
                        hum:MoveTo(aim)
                        lastAim, lastMoveT = aim, os.clock()
                    end
                    if os.clock() - refT > 0.8 then
                        if flatDist(p, ref) < 0.5 then
                            stuck = true
                            break
                        end
                        ref, refT = p, os.clock()
                    end
                    RunService.Heartbeat:Wait()
                end
                if not stuck or not map then
                    break
                end
                local toward = Vector3.new(aim.X - root.Position.X, 0, aim.Z - root.Position.Z)
                local ahead = toward.Magnitude > 0.1 and keyOf(root.Position + toward.Unit * 1.5)
                if ahead then
                    map.open[ahead], map.main[ahead] = nil, nil
                    learned[ahead] = true
                    floodKey = nil
                end
                if attempt >= 2 then
                    hop(hum)
                end
                -- off the wall before planning again: to open ground a few studs away (not the cell it is stuck in)
                local stuckAt = root.Position
                local back = nearestMain(stuckAt, function(q)
                    local k = keyOf(q)
                    return flatDist(q, stuckAt) >= 2.5 and k ~= nil and roomy(k)
                end)
                if back then
                    hum:MoveTo(back)
                    task.wait(0.5)
                end
            end
            stopWalk()
            return false
        end

        local function holding()
            local e = equipped()
            return e ~= nil and e.Name == ITEM
        end
        -- a snowball the game will not throw (live: 16 throws in a row left it in the hand, no new one was taken and
        -- nothing was hit): put away, a fresh one is taken
        local function discard()
            refused = 0
            pcall(function()
                Equipment:UnequipItem(LocalPlayer, ITEM, true)
            end)
            task.wait(0.4)
        end

        local function citizens()
            local col = collider()
            local list = {}
            for _, o in ipairs(CollectionService:GetTagged("SnowballSkirmish:NPC")) do
                local m = o:FindFirstChild("NPC")
                local hrp = m and m:FindFirstChild("HumanoidRootPart")
                table.insert(list, {
                    o = o,
                    m = m,
                    p = hrp and hrp.Position or o.Position + Vector3.new(0, 3.2, 0),
                    up = o.Position.Y - gy > 2, -- on a fort
                    ready = hrp ~= nil and not m:GetAttribute("Hit") and not o:GetAttribute("Destroying"),
                    vip = m ~= nil and m:GetAttribute("Special") == true,
                    -- left = the area's -Z half (on the left walking in from the walkway), right = the +Z half
                    side = col.CFrame:PointToObjectSpace(o.Position).Z < 0 and "left" or "right",
                })
            end
            return list
        end

        -- the game's own throw: on touch the interaction button's action while a ball is held, else the InputBegan
        -- listener (from this script's thread getconnections only gives its function when read as identity 2)
        local function throw()
            local thrown
            local ok, button = pcall(function()
                return InteractionHandler.InteractionButton.StartAction
            end)
            if ok and type(button) == "function" and tostring(debug.info(button, "s")):find("SnowballSkirmishHandler", 1, true) then
                task.spawn(button)
                return "button"
            end
            if setIdentity then
                pcall(setIdentity, 2)
            end
            pcall(function()
                for _, c in ipairs(getconnections(game:GetService("UserInputService").InputBegan)) do
                    local f = c.Function
                    if f and islclosure(f) and not isexecutorclosure(f)
                        and tostring(debug.info(f, "s")):find("SnowballSkirmishHandler", 1, true) then
                        thrown = "input"
                        task.spawn(f, { UserInputType = Enum.UserInputType.MouseButton1, KeyCode = Enum.KeyCode.ButtonR2 }, false)
                    end
                end
            end)
            if setIdentity and UI_IDENTITY then
                pcall(setIdentity, UI_IDENTITY)
            end
            return thrown
        end

        local function shotClear(from, c)
            local a = Vector3.new(from.X, from.Y + 1.5, from.Z)
            local h = workspace:Spherecast(a, 0.6, c.p - a, shotParams)
            return h == nil or h.Instance:IsDescendantOf(c.o)
        end
        -- another citizen nearer and about in line would take the ball instead
        local function rival(from, c, list)
            local d = flatDist(from, c.p)
            local dir = Vector3.new(c.p.X - from.X, 0, c.p.Z - from.Z).Unit
            for _, o in ipairs(list) do
                if o.o ~= c.o and o.ready and flatDist(from, o.p) < d
                    and Vector3.new(o.p.X - from.X, 0, o.p.Z - from.Z).Unit:Dot(dir) > 0.77 then
                    return true
                end
            end
            return false
        end

        -- where to throw at `c` from: here when it already works, else the best reachable spot. Four choices, each
        -- looser than the one before, so there is a spot even when the first choice has none: the middle of the range
        -- with a clear line (also from 3 studs further in, where the turn ends); other distances with a clear line; a
        -- place already missed from; and last, close to the citizen whatever the line
        local function throwSpot(root, c, list)
            local here = root.Position
            local function used(p)
                for _, q in ipairs(missed[c.o] or {}) do
                    if flatDist(p, q) < 4 then
                        return true
                    end
                end
                return false
            end
            local lo, hi = c.up and 9 or 10, c.up and 17 or 22
            local d = flatDist(here, c.p)
            if d >= lo and d <= hi and onMain(here) and not used(here) and nearestCitizen(here) >= SAFE
                and not rival(here, c, list) and shotClear(here, c) then
                return here, 0
            end
            local dist = flood(here)
            local tiers = {
                { c.up and { 14, 12, 16, 11 } or { 17, 15, 19, 13, 21 }, both = true, fresh = true },
                { c.up and { 12, 10, 9, 13, 15, 17 } or { 14, 11, 9, 16, 20, 23 }, fresh = true },
                { c.up and { 12, 10, 9, 14, 16 } or { 15, 11, 9, 13, 19 } },
                { { 9, 10, 8.5, 11, 12 }, blind = true },
            }
            for number, tier in ipairs(tiers) do
                local cands = {}
                for _, r in ipairs(tier[1]) do
                    for k = 0, 35 do
                        local a = k * math.pi / 18
                        local p = Vector3.new(c.p.X + math.cos(a) * r, here.Y, c.p.Z + math.sin(a) * r)
                        local key = keyOf(p)
                        if key and dist[key] and nearestCitizen(p) >= SAFE and not (tier.fresh and used(p)) then
                            table.insert(cands, { p = p, s = dist[key] + math.abs(r - tier[1][1])
                                + (rival(p, c, list) and 40 or 0) + (not tier.fresh and used(p) and 20 or 0) })
                        end
                    end
                end
                table.sort(cands, function(a, b)
                    return a.s < b.s
                end)
                for i = 1, math.min(#cands, 80) do
                    local p = cands[i].p
                    if tier.blind then
                        return p, number
                    end
                    local y = floorAt(p)
                    if y then
                        local from = Vector3.new(p.X, y + 3, p.Z)
                        local toward = Vector3.new(c.p.X - p.X, 0, c.p.Z - p.Z).Unit
                        if shotClear(from, c) and (not tier.both or shotClear(from + toward * 3, c)) then
                            return p, number
                        end
                    end
                end
            end
        end

        -- the citizen to throw at: this side's not yet done (VIPs count 15 studs nearer); with none left there, the
        -- other side. So the left side is finished first, then the right, and so on
        local function pickTarget(root, list)
            for _ = 1, 2 do
                local best, bs
                for _, c in ipairs(list) do
                    if c.side == side and c.ready and not done[c.o] and not (bad[c.o] and bad[c.o] > os.clock()) then
                        local s = flatDist(root.Position, c.p) - (c.vip and 15 or 0)
                        if not bs or s < bs then
                            best, bs = c, s
                        end
                    end
                end
                if best then
                    return best
                end
                side = side == "left" and "right" or "left"
                table.clear(done)
                table.clear(tries)
                table.clear(missed)
            end
        end

        -- a snowball from the pile with the shortest walk (and near the next target) among those that can be reached
        local function takeBall(g, root, target)
            local here = root.Position
            local dist = flood(here)
            local best, model, spot, bs
            for _, o in ipairs(CollectionService:GetTagged("SnowballSkirmish:SnowballPile")) do
                local m = liveChild(o, "SnowballPile")
                if m and (o:GetAttribute("Count") or 5) > 0 and not o:GetAttribute("Disabled") and not o:GetAttribute("Destroying")
                    and not (bad[o] and bad[o] > os.clock()) and o.Position.Y - gy <= 2 then
                    local stand, walkd
                    if flatDist(here, o.Position) <= 7 then
                        stand, walkd = here, 0
                    else
                        for _, r in ipairs({ 3, 4.5, 6 }) do
                            for k = 0, 15 do
                                local a = k * math.pi / 8
                                local p = Vector3.new(o.Position.X + math.cos(a) * r, here.Y, o.Position.Z + math.sin(a) * r)
                                local key = keyOf(p)
                                if key and dist[key] and (not walkd or dist[key] < walkd) and nearestCitizen(p) >= SAFE then
                                    stand, walkd = p, dist[key]
                                end
                            end
                        end
                    end
                    local s = stand and walkd + (target and flatDist(o.Position, target.p) * 0.6 or 0)
                    if s and (not bs or s < bs) then
                        best, model, spot, bs = o, m, stand, s
                    end
                end
            end
            if not best then
                setStatus("Snowball Skirmish: waiting for a snowball pile (" .. timeText() .. ")")
                local near = nearestCitizen(here) < SAFE and nearestMain(here, function(q)
                    return nearestCitizen(q) >= SAFE
                end)
                if near then
                    walkTo(g, near, function(p)
                        return flatDist(p, near) <= 1
                    end, 4)
                end
                task.wait(0.3)
                return
            end
            setStatus("Snowball Skirmish: getting a snowball (" .. tasksText() .. ", " .. timeText() .. ")")
            if spot ~= here and not walkTo(g, spot, function(p)
                return flatDist(p, best.Position) <= 6.5 and nearestCitizen(p) >= TOO_CLOSE
            end, flatDist(here, spot) / 6 + 5) then
                if not over(g) then
                    bad[best] = os.clock() + 8
                end
                return
            end
            if over(g) or not interact(model, "I_Take") then
                bad[best] = os.clock() + 4
                return
            end
            local t0 = os.clock()
            while not holding() and os.clock() - t0 < 2 and not over(g) do
                task.wait(0.05)
            end
            if not holding() then
                bad[best] = os.clock() + 6
            end
        end

        local function failed(c)
            tries[c.o] = (tries[c.o] or 0) + 1
            if tries[c.o] >= 3 then
                done[c.o] = true -- given up until the next pass over this side
            end
        end

        local function throwAt(g, root, hum, c, list)
            local spot, choice = throwSpot(root, c, list)
            if not spot then
                bad[c.o] = os.clock() + 3
                failed(c)
                return
            end
            local far = flatDist(root.Position, spot)
            -- a throw that can't happen before the round ends is not started
            if far / 10 + 1 > remaining() then -- (WalkSpeed 10 in the area)
                setStatus("Snowball Skirmish: round ending (" .. timeText() .. ")")
                task.wait(0.2)
                return
            end
            setStatus("Snowball Skirmish: " .. side .. " side, " .. (c.vip and "a VIP" or "a citizen")
                .. (c.up and " on the fort" or "") .. " (" .. tasksText() .. ", " .. timeText() .. ")")
            local function standing()
                return c.m.Parent == c.o and not c.m:GetAttribute("Hit")
            end
            if far > 1 and not walkTo(g, spot, function(p)
                return flatDist(p, spot) <= 1 or not standing()
            end, far / 6 + 5) then
                if not over(g) then
                    failed(c)
                end
                return
            end
            if over(g) or not standing() then
                return
            end
            -- face it: a short step toward it until the character looks right at it
            local function off()
                local d = Vector3.new(c.p.X - root.Position.X, 0, c.p.Z - root.Position.Z).Unit
                local look = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z).Unit
                return math.deg(math.acos(math.clamp(look:Dot(d), -1, 1))), d
            end
            local t0 = os.clock()
            local nearest = c.up and 8 or TOO_CLOSE -- (a fort citizen was missed from 6, hit from 7.6)
            while os.clock() - t0 < 1.2 and not over(g) and flatDist(root.Position, c.p) > nearest do
                local angle, d = off()
                if angle <= 8 then
                    break
                end
                hum:MoveTo(root.Position + d * 1.2)
                RunService.Heartbeat:Wait()
            end
            stopWalk()
            task.wait(0.1)
            if over(g) or not standing() or not holding() then
                return
            end
            local function missedHere()
                missed[c.o] = missed[c.o] or {}
                table.insert(missed[c.o], root.Position)
                failed(c)
            end
            if off() > 20 or flatDist(root.Position, c.p) > 29 or (choice < 4 and not shotClear(root.Position, c)) then
                missedHere()
                return
            end
            local before = {}
            for _, o in ipairs(citizens()) do
                if o.ready then
                    before[o.m] = o
                end
            end
            local how = throw()
            if not how then
                discard()
                return
            end
            local got
            t0 = os.clock()
            while not got and os.clock() - t0 < 1.6 and alive(g) do
                for m, o in pairs(before) do
                    if m:GetAttribute("Hit") then
                        got = o
                        break
                    end
                end
                task.wait(0.05)
            end
            if got then
                lastGood = os.clock()
                refused = 0
                if got.side == side then
                    done[got.o] = true
                end
            elseif holding() then
                refused += 1
                if refused >= 2 then
                    discard()
                end
            else
                refused = 0
            end
            if not got or got.o ~= c.o then
                missedHere()
            end
            pause(0.15, 0.35)
        end

        local function forget()
            table.clear(done)
            table.clear(tries)
            table.clear(missed)
            table.clear(bad)
            refused = 0
            lastGood = os.clock()
        end

        local function step(g, root, hum)
            local a = assets()
            local origin = a and a:FindFirstChild("Origin")
            local left = remaining()
            if not (origin and collider()) or left <= 0 then
                task.wait(0.2)
                return
            end
            gy = origin.Position.Y
            -- a new round: a fresh map of the ground, the left side first
            if left > lastLeft + 5 or mapKey ~= origin then
                mapKey, map = origin, nil
                forget()
                side = "left"
            end
            lastLeft = left
            if autoJumpWas == nil then
                autoJumpWas = hum.AutoJumpEnabled
            end
            hum.AutoJumpEnabled = false -- (mobile: no automatic hop onto rocks)
            refreshFilters()
            -- nothing hit for 25 s: the ground is looked at again and what was ruled out forgotten
            if map and os.clock() - lastGood > 25 then
                map = nil
                forget()
                side = side == "left" and "right" or "left"
                if holding() then
                    discard()
                end
            end
            if not map then
                buildMap(g)
                return
            end
            if not onMain(root.Position) then
                escape(g)
                return
            end
            if forceMove then
                forceMove = false
                local from = root.Position
                local other = nearestMain(from, function(q)
                    return flatDist(q, from) > 6 and nearestCitizen(q) >= SAFE
                end)
                if other then
                    walkTo(g, other, function(p)
                        return flatDist(p, other) <= 1
                    end, 4)
                end
                return
            end
            -- too close to a citizen: back to clear ground first
            if nearestCitizen(root.Position) < TOO_CLOSE then
                local spot = nearestMain(root.Position, function(q)
                    return nearestCitizen(q) >= SAFE
                end)
                if spot then
                    setStatus("Snowball Skirmish: stepping back (" .. timeText() .. ")")
                    walkTo(g, spot, function(p)
                        return flatDist(p, spot) <= 1
                    end, 4)
                    return
                end
            end
            local list = citizens()
            local target = pickTarget(root, list)
            if not holding() then
                if left > 3 then
                    takeBall(g, root, target)
                else
                    setStatus("Snowball Skirmish: round ending (" .. timeText() .. ")")
                    task.wait(0.2)
                end
            elseif target then
                throwAt(g, root, hum, target, list)
            else
                setStatus("Snowball Skirmish: waiting for a citizen (" .. timeText() .. ")")
                task.wait(0.2)
            end
        end

        -- for the watchdog: the next step starts over and walks somewhere else first
        local function recover()
            map = nil
            forceMove = true
            forget()
        end

        local function release()
            map, mapKey = nil, nil -- (nothing of a round is kept after it)
            forceMove = false
            if autoJumpWas ~= nil then
                local _, hum = getChar()
                if hum then
                    hum.AutoJumpEnabled = autoJumpWas
                end
                autoJumpWas = nil
            end
        end


        return { step = step, release = release, recover = recover, remaining = remaining }
    end)()

    -- the trick prompt is the game's QTE (MinigameHandler.QTE, 3 s): answered through its own BindableEvent after a short,
    -- human time, only while Skating Spotlight is played here
    local function setQTE(want)
        if want and not qteConn and QTEMod then
            qteConn = QTEMod.ChildAdded:Connect(function(b)
                if b:IsA("BindableEvent") then
                    task.delay(0.25 + math.random() * 0.45, function()
                        for _ = 1, 30 do
                            if not (W.on and qteConn and b.Parent == QTEMod) then
                                return
                            end
                            pcall(function()
                                b:Fire(true)
                            end)
                            RunService.Heartbeat:Wait()
                        end
                    end)
                end
            end)
        elseif not want and qteConn then
            qteConn:Disconnect()
            qteConn = nil
        end
    end

    -- Skating Spotlight: Ice Skates are put on by the game in the area; the spotlights are made on this client in
    -- workspace.MouseIgnore.SkatingSpotlightZones (sparkling = its SpecialParticleEmitter on, counts double); skating within
    -- 10 studs of one starts the trick prompt (at most every 3.1 s)
    local function skateBounds()
        for _, v in ipairs(CollectionService:GetTagged("SeasonalMinigames:SkatingSpotlight")) do
            if v.Name == "SpotlightBounds" and v:IsA("BasePart") then
                return v
            end
        end
    end

    -- the spotlight to skate to: the nearest, a sparkling one counts 30 studs nearer
    local function pickZone(root)
        local folder = workspace:FindFirstChild("MouseIgnore") and workspace.MouseIgnore:FindFirstChild("SkatingSpotlightZones")
        local best, bs, bestSp
        for _, z in ipairs(folder and folder:GetChildren() or {}) do
            if z:IsA("Model") and not (bad[z] and bad[z] > os.clock()) then
                local sp = false
                for _, d in ipairs(z:GetDescendants()) do
                    if d.Name == "SpecialParticleEmitter" and d:IsA("ParticleEmitter") and d.Enabled then
                        sp = true
                        break
                    end
                end
                local score = flatDist(z:GetPivot().Position, root.Position) - (sp and 30 or 0)
                if not bs or score < bs then
                    best, bs, bestSp = z, score, sp
                end
            end
        end
        return best, bestSp
    end

    local TRICKS = { IceSkate_Spin = true, IceSkate_Spiral = true, IceSkate_WaltzJump = true, IceSkate_BunnyHop = true,
        IceSkate_Slip = true }
    local function trickPlaying(hum)
        local an = hum:FindFirstChildOfClass("Animator")
        for _, tr in ipairs(an and an:GetPlayingAnimationTracks() or {}) do
            if tr.Animation and TRICKS[tr.Animation.Name] then
                return true
            end
        end
        return false
    end

    -- a point kept 6 studs inside the rink (SpotlightBounds); spotlights are made 10 inside it, so they are never moved
    local function insideRink(bounds, pt)
        if not bounds then
            return pt
        end
        local rel = bounds.CFrame:PointToObjectSpace(pt)
        local hx, hz = math.max(bounds.Size.X / 2 - 6, 0), math.max(bounds.Size.Z / 2 - 6, 0)
        local q = bounds.CFrame:PointToWorldSpace(Vector3.new(math.clamp(rel.X, -hx, hx), rel.Y, math.clamp(rel.Z, -hz, hz)))
        return Vector3.new(q.X, pt.Y, q.Z)
    end

    -- one frame of steering toward `to` on the skates. Found live (IceSkates glide): above 5 studs/s the skates turn at
    -- most 120 degrees a second (a ~7-stud circle at full speed, bigger than the arrival ring: the circling), at or under
    -- 5 they face the input at once, and input straight against the glide brakes (fast). So: brake when going fast (over
    -- 7) the wrong way or when close, and within 14 studs hold the key only part way (target speed ~4.5)
    local function steer(p, vel, to, goalDist)
        local d = Vector3.new(to.X - p.X, 0, to.Z - p.Z)
        -- slowing down goes by the distance to the spotlight itself, not to the next waypoint (live, the waypoint 4 studs
        -- ahead kept it at ~4 studs/s the whole way)
        local dist = goalDist or d.Magnitude
        if d.Magnitude < 0.2 then
            setSkateInput(nil)
            return
        end
        local dir = d.Unit
        local fv = Vector3.new(vel.X, 0, vel.Z)
        local spd = fv.Magnitude
        -- (braking only above 7: live, braking at 5-7 met the skates' own speed already at 5, where they turn to the input
        -- at once, so the "brake" sent the skater backwards and it stood jittering 10 studs from the spotlight)
        if spd > 7 and (fv.Unit:Dot(dir) < 0.75 or dist < 14) then
            setSkateInput(-fv.Unit)
        elseif dist < 14 then
            setSkateInput(dir, 0.32)
        else
            setSkateInput(dir)
        end
    end

    -- Skating: to the spotlight (path waypoints, kept inside the rink), slowing near it so it never circles; in it, held
    -- on the spot (input toward its middle, barely pressed) until the trick is done - the spotlight gone (trick landed)
    -- and the trick / slip animation over - and only then on to the next one. Without skates (off the ice) it walks back
    -- onto the ice
    local function skatingStep(g, root, hum)
        local char = LocalPlayer.Character
        local bounds = skateBounds()
        if not (char and char:FindFirstChild("Ice Skates")) then
            setSkateInput(nil)
            if bounds and flatDist(root.Position, bounds.Position) > 8 then
                setStatus("Skating Spotlight: walking back onto the ice (" .. timeText() .. ")")
                local c = Vector3.new(bounds.Position.X, root.Position.Y, bounds.Position.Z)
                walk(c, function(p)
                    local ch = LocalPlayer.Character
                    return flatDist(p, c) <= 8 or (ch ~= nil and ch:FindFirstChild("Ice Skates") ~= nil)
                end, g, notStill("SkatingSpotlight"))
                stopWalk()
            else
                setStatus("Skating Spotlight: waiting for the skates (" .. timeText() .. ")")
                task.wait(0.5)
            end
            return
        end
        local target, sp = pickZone(root)
        if not target then
            setSkateInput(nil)
            setStatus("Skating Spotlight: waiting for a spotlight (" .. timeText() .. ")")
            task.wait(0.3)
            return
        end
        setStatus("Skating Spotlight: skating to " .. (sp and "a sparkling spotlight" or "a spotlight")
            .. " (" .. tasksText() .. ", " .. timeText() .. ")")
        local c = insideRink(bounds, target:GetPivot().Position)
        local line = {}
        local wps = plan(root.Position, c)
        for i, w in ipairs(wps or {}) do
            line[i] = insideRink(bounds, w.Position)
        end
        if #line < 2 then
            line = { root.Position, c }
        end
        local function onSkates()
            return char.Parent ~= nil and char:FindFirstChild("Ice Skates") ~= nil
        end
        local function still()
            return alive(g) and current() == "SkatingSpotlight" and onSkates()
        end
        local seg, t0, lastMove, arrived = 1, os.clock(), 0, false
        while still() and target.Parent and os.clock() - t0 < 10 do
            local p = root.Position
            if flatDist(p, c) <= 4 then
                arrived = true
                break
            end
            while seg < #line - 1 and flatDist(p, line[seg + 1]) < 3 do
                seg += 1
            end
            local aim = flatDist(p, c) < 14 and c or line[math.min(seg + 1, #line)]
            steer(p, root.AssemblyLinearVelocity, aim, flatDist(p, c))
            if os.clock() - lastMove > 1 then
                hum:MoveTo(aim)
                lastMove = os.clock()
            end
            RunService.Heartbeat:Wait()
        end
        if not arrived then
            if target.Parent then
                bad[target] = os.clock() + 4
            end
            return
        end
        -- on the spot until the trick is done: the spotlight gone (landed) or 4 s without it going, then the trick /
        -- slip animation finished
        -- while the trick plays: the key let go, gliding out slowly (the player's way, measured live: stopped at the
        -- spotlight, then a smooth glide out). Found live: holding the input toward the spotlight's middle made the skater
        -- pass it and flip round (at 5 studs/s or less the skates face the input at once) - forward, back, forward. Only
        -- near the rink's edge is it pointed back toward the middle; a fast arrival is still braked
        local function hold()
            local p = root.Position
            local fv = Vector3.new(root.AssemblyLinearVelocity.X, 0, root.AssemblyLinearVelocity.Z)
            if fv.Magnitude > 7 then
                setSkateInput(-fv.Unit)
                return
            end
            if bounds then
                local rel = bounds.CFrame:PointToObjectSpace(p)
                if math.abs(rel.X) > bounds.Size.X / 2 - 8 or math.abs(rel.Z) > bounds.Size.Z / 2 - 8 then
                    local m = Vector3.new(bounds.Position.X - p.X, 0, bounds.Position.Z - p.Z)
                    if m.Magnitude > 0.5 then
                        setSkateInput(m.Unit, 0.05)
                        return
                    end
                end
            end
            setSkateInput(nil)
        end
        local tw = os.clock()
        while still() and target.Parent and os.clock() - tw < 4 do
            hold()
            RunService.Heartbeat:Wait()
        end
        tw = os.clock()
        while still() and os.clock() - tw < 7 and (trickPlaying(hum) or os.clock() - tw < 0.4) do
            hold()
            RunService.Heartbeat:Wait()
        end
        if target.Parent then
            bad[target] = os.clock() + 4
        end
    end

    local STEPS = {
        ArcticArt = arcticStep,
        FrostyFriends = frostyStep,
        SnowballSkirmish = snow.step,
        SkatingSpotlight = skatingStep,
    }

    local function loop(g)
        while alive(g) do
            local ok, err = pcall(function()
                local cur = current()
                setQTE(cur == "SkatingSpotlight" and enabled.SkatingSpotlight)
                if cur ~= "SkatingSpotlight" or not enabled.SkatingSpotlight or not inArea() then
                    setSkateInput(nil)
                end
                if cur ~= "SnowballSkirmish" or not enabled.SnowballSkirmish then
                    snow.release()
                end
                if not cur then
                    if ensureArea(g) then
                        setStatus("Waiting: " .. timeText())
                    end
                    task.wait(1)
                elseif not enabled[cur] then
                    setStatus(LABEL[cur] .. " is turned off (" .. timeText() .. ")")
                    task.wait(1)
                elseif not inArea() then
                    ensureArea(g)
                    task.wait(0.3)
                else
                    local _, hum, root = getChar()
                    if hum and root then
                        STEPS[cur](g, root, hum)
                    else
                        task.wait(0.5)
                    end
                end
            end)
            if not ok then
                setSkateInput(nil)
                warn("[Legit Farm Job] winter event: " .. tostring(err))
                task.wait(1)
            end
        end
    end

    local loopThread
    -- Snowball Skirmish is being played but the character has not moved for 4 s: the loop is started afresh by itself
    -- (and walks somewhere else first), whatever held it up - no toggling or moving it by hand
    local function watchdog(run)
        local ref, since = nil, os.clock()
        while running and W.on and W.run == run do
            task.wait(0.5)
            local _, _, root = getChar()
            if root and current() == "SnowballSkirmish" and enabled.SnowballSkirmish and snow.remaining() > 6 then
                if not ref or flatDist(root.Position, ref) > 1.5 then
                    ref, since = root.Position, os.clock()
                elseif os.clock() - since > 4 and W.run == run then
                    since = os.clock()
                    W.gen += 1
                    pcall(task.cancel, loopThread)
                    snow.recover()
                    stopWalk()
                    loopThread = task.spawn(loop, W.gen)
                end
            else
                ref = nil
            end
        end
    end

    function W.start()
        if W.on then
            return
        end
        if not mods() then
            setStatus("The Winter Event is not running")
            return false
        end
        if farming then
            setStatus("Turn off Auto Farm first")
            return false
        end
        W.on = true
        W.gen += 1
        local g = W.gen
        table.clear(bad)
        W.run = (W.run or 0) + 1
        loopThread = task.spawn(loop, g)
        task.spawn(watchdog, W.run)
        return true
    end

    function W.stop()
        local was = W.on
        W.on = false
        W.gen += 1
        setQTE(false)
        setSkateInput(nil)
        snow.release()
        if was then
            stopWalk()
        end
    end

    -- "2 minutes and 23 seconds" / "45 seconds"
    local function long(s)
        s = math.max(0, math.floor(s))
        local m, sec = s // 60, s % 60
        local secText = sec .. (sec == 1 and " second" or " seconds")
        if m == 0 then
            return secText
        end
        return m .. (m == 1 and " minute" or " minutes") .. " and " .. secText
    end

    -- the time of day on this computer's clock, e.g. "5:00 PM"
    local function dayTime(t)
        local d = os.date("*t", math.floor(t + 0.5))
        local h = d.hour % 12
        return string.format("%d:%02d %s", h == 0 and 12 or h, d.min, d.hour < 12 and "AM" or "PM")
    end

    function W.buildUI(tab)
        tab:CreateSection("Seasonal Minigames")
        local toggle
        toggle = tab:CreateToggle({
            Name = "Auto Seasonal Minigames",
            CurrentValue = false,
            Flag = "LFJ_WinterAuto",
            Callback = function(v)
                if v then
                    if W.start() == false then
                        task.defer(function()
                            withUiIdentity(function()
                                toggle:Set(false)
                            end)
                        end)
                    end
                else
                    W.stop()
                    setStatus("Idle")
                end
            end,
        })
        local teleporting = false
        tab:CreateButton({
            Name = "Teleport to Seasonal Minigames",
            Callback = function()
                if teleporting or not mods() then
                    return
                end
                local okOngoing, ongoing = pcall(function()
                    return JobHandler:HasOngoingJob()
                end)
                if okOngoing and ongoing then
                    Rayfield:Notify({
                        Title = "Legit Farm Job [Undetected]",
                        Content = "End your current shift first.",
                        Duration = 4,
                    })
                    return
                end
                teleporting = true
                task.spawn(function()
                    pcall(function()
                        WEH:GoToEventArea("WinterActivities")
                    end)
                    teleporting = false
                end)
            end,
        })
        statusLabel = tab:CreateLabel("Status: Idle")
        lastText = "Idle"
        -- the schedule, from the game's own clock (Service:ResolveCycle on workspace:GetServerTimeNow(): the minigame of
        -- this 300 s slot, seconds into it, being played or not; Config.MinigameDuration 180, Intermission 120): what runs
        -- now, the time of day it ends and a live countdown, then what is next and when it starts. Updated every second
        tab:CreateSection("Schedule")
        local schedLabels, schedLast = {}, {}
        for i = 1, #ORDER + 1 do
            schedLabels[i] = tab:CreateLabel("...")
        end
        local function setLine(i, text)
            if schedLast[i] ~= text then
                schedLast[i] = text
                withUiIdentity(function()
                    schedLabels[i]:Set(text)
                end)
            end
        end
        task.spawn(function()
            while running do
                if mods() then
                    local ok, idx, e, active, dur, slot = pcall(function()
                        local S = WEH.SeasonalMinigames
                        local i, el, act = S.Service:ResolveCycle()
                        return i, el, act, S.Config.MinigameDuration, S.Service:GetCycleDuration()
                    end)
                    if ok and idx then
                        local now = os.time()
                        if active then
                            local left = dur - e
                            setLine(1, "Now: " .. LABEL[ORDER[idx]] .. " - ends at " .. dayTime(now + left))
                            setLine(2, "Time left: " .. long(left))
                        else
                            setLine(1, "Now: break - no minigame running")
                            setLine(2, "Break ends at " .. dayTime(now + slot - e) .. " (" .. long(slot - e) .. " left)")
                        end
                        for k = 1, #ORDER - 1 do
                            local step = k
                            local name = LABEL[ORDER[(idx - 1 + step) % #ORDER + 1]]
                            local startIn = step * slot - e
                            setLine(k + 2, (k == 1 and "Next: " or "Then: ") .. name .. " - starts at " .. dayTime(now + startIn)
                                .. " (in " .. long(startIn) .. ")")
                        end
                    end
                end
                task.wait(1)
            end
        end)
        tab:CreateSection("Minigames to play")
        for _, name in ipairs(ORDER) do
            tab:CreateToggle({
                Name = LABEL[name],
                CurrentValue = true,
                Flag = "LFJ_Winter" .. name,
                Callback = function(v)
                    enabled[name] = v
                end,
            })
        end
    end

    return W
end)()

-- tab order: Jobs, Plot, Mood Station, Auto Store + Fridge Logs (NC.store.buildUI), Auto Cook, Winter Event, Student Farm,
-- Others, Theme
NC.store.buildUI()

NC.autocook.buildUI(Window:CreateTab("Auto Cook", "chef-hat"))

NC.winter.buildUI(Window:CreateTab("Winter Event", "snowflake"))

Window:CreateTab("Student Farm", "graduation-cap"):CreateLabel("Coming soon...")

NC.troll.buildUI(Window:CreateTab("Others", "wand-sparkles"))
-- Theme tab: Rayfield's own Window.ModifyTheme(theme table / name) recolors the open window (background, top bar, tabs,
-- elements, toggles, sliders, dropdowns, text). The window was made without a theme = Rayfield's "Default".
NC.theme = (function()
    local T = {}
    local function themed(over)
        local base = {}
        for k, v in pairs(type(Rayfield.Theme) == "table" and Rayfield.Theme.Default or {}) do
            base[k] = v
        end
        for k, v in pairs(over) do
            base[k] = v
        end
        return base
    end
    local rgb = Color3.fromRGB
    -- one dark, slightly tinted base, quiet outlines, and a single accent for what is on / selected
    -- Christmas: pine base, wine-red top bar, cranberry accent, snow-white selected tab, a thin gold ring on toggles that
    -- are on
    local CHRISTMAS = themed({
        TextColor = rgb(238, 234, 224),
        Background = rgb(12, 26, 20), Topbar = rgb(96, 22, 32), Shadow = rgb(5, 12, 9),
        NotificationBackground = rgb(12, 26, 20), NotificationActionsBackground = rgb(238, 234, 224),
        TabBackground = rgb(20, 40, 31), TabStroke = rgb(36, 62, 49), TabBackgroundSelected = rgb(238, 234, 224),
        TabTextColor = rgb(200, 212, 204), SelectedTabTextColor = rgb(96, 22, 32),
        ElementBackground = rgb(18, 36, 28), ElementBackgroundHover = rgb(23, 44, 35),
        SecondaryElementBackground = rgb(15, 31, 24), ElementStroke = rgb(34, 58, 46), SecondaryElementStroke = rgb(27, 48, 38),
        SliderBackground = rgb(92, 28, 36), SliderProgress = rgb(191, 45, 58), SliderStroke = rgb(214, 76, 88),
        ToggleBackground = rgb(14, 29, 22), ToggleEnabled = rgb(191, 45, 58), ToggleDisabled = rgb(66, 84, 75),
        ToggleEnabledStroke = rgb(214, 76, 88), ToggleDisabledStroke = rgb(86, 104, 95),
        ToggleEnabledOuterStroke = rgb(196, 164, 98), ToggleDisabledOuterStroke = rgb(36, 60, 48),
        DropdownSelected = rgb(28, 54, 42), DropdownUnselected = rgb(18, 36, 28),
        InputBackground = rgb(14, 29, 22), InputStroke = rgb(40, 66, 53), PlaceholderColor = rgb(140, 156, 147),
    })
    -- Halloween: ash-black base, burnt-pumpkin top bar, pumpkin accent, a dim violet ring on toggles that are on
    local HALLOWEEN = themed({
        TextColor = rgb(236, 226, 212),
        Background = rgb(16, 14, 17), Topbar = rgb(64, 30, 10), Shadow = rgb(7, 6, 8),
        NotificationBackground = rgb(16, 14, 17), NotificationActionsBackground = rgb(240, 126, 36),
        TabBackground = rgb(26, 22, 28), TabStroke = rgb(40, 34, 43), TabBackgroundSelected = rgb(240, 126, 36),
        TabTextColor = rgb(196, 186, 178), SelectedTabTextColor = rgb(28, 16, 6),
        ElementBackground = rgb(24, 21, 26), ElementBackgroundHover = rgb(30, 26, 33),
        SecondaryElementBackground = rgb(19, 17, 21), ElementStroke = rgb(39, 33, 43), SecondaryElementStroke = rgb(31, 27, 35),
        SliderBackground = rgb(98, 48, 16), SliderProgress = rgb(240, 126, 36), SliderStroke = rgb(255, 158, 72),
        ToggleBackground = rgb(18, 16, 20), ToggleEnabled = rgb(240, 126, 36), ToggleDisabled = rgb(72, 66, 78),
        ToggleEnabledStroke = rgb(255, 158, 72), ToggleDisabledStroke = rgb(92, 85, 99),
        ToggleEnabledOuterStroke = rgb(112, 74, 140), ToggleDisabledOuterStroke = rgb(40, 35, 45),
        DropdownSelected = rgb(36, 30, 40), DropdownUnselected = rgb(24, 21, 26),
        InputBackground = rgb(18, 16, 20), InputStroke = rgb(46, 39, 51), PlaceholderColor = rgb(150, 140, 150),
    })

    -- Rayfield's ChangeTheme leaves some parts in the old colours (found in its source): the tab buttons (only coloured
    -- when made / clicked), sliders, dropdown option rows, and it gives labels the element colour instead of the label
    -- colour. Those are repainted here with the same theme keys Rayfield uses for them.
    local current = type(Rayfield.Theme) == "table" and Rayfield.Theme.Default or nil
    local function repaint(th, prev)
        local rf
        for _, root in ipairs({ gethui and gethui() or game:GetService("CoreGui"), game:GetService("CoreGui") }) do
            rf = rf or root:FindFirstChild("Rayfield")
        end
        local main = rf and rf:FindFirstChild("Main")
        if not (main and main:FindFirstChild("Elements") and main:FindFirstChild("TabList")) then
            return
        end
        local isDefault = type(Rayfield.Theme) == "table" and th == Rayfield.Theme.Default
        local page = main.Elements:FindFirstChildOfClass("UIPageLayout")
        local cur = page and page.CurrentPage
        for _, b in ipairs(main.TabList:GetChildren()) do
            if b:IsA("Frame") and b.Name ~= "Template" and b:FindFirstChild("Title") then
                local sel = cur ~= nil and cur.Name == b.Name
                b.BackgroundColor3 = sel and th.TabBackgroundSelected or th.TabBackground
                b.Title.TextColor3 = sel and th.SelectedTabTextColor or th.TabTextColor
                if b:FindFirstChild("Image") then
                    b.Image.ImageColor3 = sel and th.SelectedTabTextColor or th.TabTextColor
                end
                if b:FindFirstChild("UIStroke") then
                    b.UIStroke.Color = th.TabStroke
                end
            end
        end
        for _, pg in ipairs(main.Elements:GetChildren()) do
            for _, el in ipairs(pg:GetChildren()) do
                if el:IsA("Frame") then
                    if el.Name == "Label" and el:FindFirstChild("UIStroke") then
                        el.BackgroundColor3 = th.SecondaryElementBackground
                        el.UIStroke.Color = th.SecondaryElementStroke
                    end
                    local m = el:FindFirstChild("Main")
                    if m and m:FindFirstChild("Progress") then
                        m.BackgroundColor3 = th.SliderBackground
                        if m:FindFirstChild("UIStroke") then
                            m.UIStroke.Color = th.SliderStroke
                        end
                        m.Progress.BackgroundColor3 = th.SliderProgress
                        if m.Progress:FindFirstChild("UIStroke") then
                            m.Progress.UIStroke.Color = th.SliderStroke
                        end
                        if m:FindFirstChild("Shadow") then
                            m.Shadow.Visible = isDefault
                        end
                    end
                    local sw = el:FindFirstChild("Switch")
                    if sw and sw:FindFirstChild("Shadow") and isDefault then
                        sw.Shadow.Visible = true
                    end
                    local list = el:FindFirstChild("List")
                    if list then
                        for _, o in ipairs(list:GetChildren()) do
                            if o:IsA("Frame") and o.Name ~= "Template" and o.Name ~= "Placeholder" then
                                local wasSel = prev ~= nil and o.BackgroundColor3 == prev.DropdownSelected
                                o.BackgroundColor3 = wasSel and th.DropdownSelected or th.DropdownUnselected
                            end
                        end
                    end
                end
            end
        end
    end

    local function apply(theme)
        withUiIdentity(function()
            local th = type(theme) == "table" and theme or (type(Rayfield.Theme) == "table" and Rayfield.Theme[theme])
            Window.ModifyTheme(theme)
            if th then
                local prev = current
                current = th
                task.delay(0.1, function()
                    withUiIdentity(function()
                        repaint(th, prev)
                    end)
                end)
            end
        end)
    end

    -- Auto Save Config (Theme tab only): the picked theme is kept in the file LFJ_Theme.json and put back when the
    -- script is executed again (after a rejoin too)
    local HttpService = game:GetService("HttpService")
    local CONFIG_FILE = "LFJ_Theme.json"
    local THEMES = { Christmas = CHRISTMAS, Halloween = HALLOWEEN, Default = "Default" }
    local config = { autoSave = true, theme = "Default" }
    pcall(function()
        if isfile and isfile(CONFIG_FILE) then
            local t = HttpService:JSONDecode(readfile(CONFIG_FILE))
            if type(t) == "table" then
                config.autoSave = t.autoSave ~= false
                config.theme = THEMES[t.theme] and t.theme or "Default"
            end
        end
    end)
    local function saveConfig()
        pcall(function()
            if writefile then
                writefile(CONFIG_FILE, HttpService:JSONEncode(config))
            end
        end)
    end
    local function pick(name)
        apply(THEMES[name])
        config.theme = name
        if config.autoSave then
            saveConfig()
        end
    end

    function T.buildUI(tab)
        tab:CreateSection("Theme")
        tab:CreateButton({
            Name = "Christmas Theme",
            Callback = function()
                pick("Christmas")
            end,
        })
        tab:CreateButton({
            Name = "Halloween Theme",
            Callback = function()
                pick("Halloween")
            end,
        })
        tab:CreateButton({
            Name = "Revert to Original Theme",
            Callback = function()
                pick("Default")
            end,
        })
        tab:CreateSection("Config")
        tab:CreateToggle({
            Name = "Auto Save Config",
            CurrentValue = config.autoSave,
            Flag = "LFJ_ThemeAutoSave",
            Callback = function(value)
                config.autoSave = value
                if value then
                    saveConfig()
                else
                    -- off: the next execute starts in the original theme
                    local keep = config.theme
                    config.theme = "Default"
                    saveConfig()
                    config.theme = keep
                end
            end,
        })
        -- the saved theme back on this execute
        if config.autoSave and config.theme ~= "Default" then
            task.delay(0.5, function()
                apply(THEMES[config.theme])
            end)
        end
    end

    return T
end)()
NC.theme.buildUI(Window:CreateTab("Theme", "palette"))

-- Anti AFK
NC.afk = (function()
    local A = {}
    local conn
    function A.stop()
        if conn then
            pcall(function()
                conn:Disconnect()
            end)
            conn = nil
        end
    end
    local bb = game:GetService("VirtualUser")
    conn = LocalPlayer.Idled:Connect(function()
        bb:CaptureController()
        bb:ClickButton2(Vector2.new())
    end)
    return A
end)()

-- On the ground at every job: found live, the game's teleport to a job (GoToWork) puts the character on the job's
-- WorkTeleport_<job> part (Environment.Locations..., 4 x 0.2 x 4, Transparency 1 but CanCollide true) lying on the floor,
-- so the character stood 0.29 studs above the floor (Pizza Baker) until it walked off. Those parts stop colliding on this
-- client only (they are invisible and only mark the teleport spot); new ones that stream in get the same.
NC.pads = (function()
    local P = {}
    local changed, conn = {}, nil
    local function fix(d)
        if d:IsA("BasePart") and d.CanCollide and d.Name:sub(1, 13) == "WorkTeleport_" then
            d.CanCollide = false
            changed[d] = true
        end
    end
    pcall(function()
        local env = workspace:WaitForChild("Environment", 10)
        for _, d in ipairs(env:GetDescendants()) do
            fix(d)
        end
        conn = env.DescendantAdded:Connect(fix)
    end)
    function P.stop()
        if conn then
            conn:Disconnect()
            conn = nil
        end
        for d in pairs(changed) do
            pcall(function()
                d.CanCollide = true
            end)
        end
        table.clear(changed)
    end
    return P
end)()

-- The game's money counter (CurrencyUI) connects a new listener to its Visual<currency> value at every payment and never
-- removes one. Found live: 4600 of them after a long session, all run on every frame of the count-up, 3 freezes of ~140 ms
-- after each payment. The used ones are removed at every payment; the game connects a new one for the next count-up and
-- sets the final amount itself
NC.counter = (function()
    local M = {}
    local conns, clearing, stopped = {}, {}, false
    local function clear(value)
        if clearing[value] then
            return
        end
        clearing[value] = true
        pcall(function()
            for i, c in ipairs(getconnections(value.Changed)) do
                c:Disconnect()
                if i % 50 == 0 then -- (a big pile is removed over several frames, so removing it does not freeze either)
                    task.wait()
                end
            end
        end)
        clearing[value] = nil
    end
    task.spawn(function()
        pcall(function()
            local ui = LocalPlayer.PlayerScripts.Modules:WaitForChild("_UI", 10):WaitForChild("HUDHandler", 10):WaitForChild("CurrencyUI", 10)
            local stats = ReplicatedStorage:WaitForChild("Stats", 10):WaitForChild(LocalPlayer.Name, 10)
            for _, name in ipairs({ "Money", "Blockbux", "SchoolCredits" }) do
                local value, stat = ui:WaitForChild("Visual" .. name, 5), stats:FindFirstChild(name)
                if value and stat and not stopped then
                    clear(value)
                    table.insert(conns, stat.Changed:Connect(function()
                        clear(value)
                    end))
                end
            end
        end)
    end)
    function M.stop()
        stopped = true
        for _, c in ipairs(conns) do
            c:Disconnect()
        end
        table.clear(conns)
    end
    return M
end)()

-- Cleanup
getgenv().LegitFarmJob = function()
    local wasFarming = farming
    farming = false
    releaseDrive()
    if selectedJob ~= "Fast Food Worker - Burger Cook" then
        stopWalking()
    end
    if wasFarming then
        endShiftNow()
    end
    running = false
    pcall(NC.cook.stop)
    pcall(NC.pizza.stop)
    pcall(NC.teacher.stop)
    pcall(NC.market.stop)
    pcall(NC.hair.stop)
    pcall(NC.fish.stop)
    pcall(NC.mech.stop)
    pcall(NC.stock.stop)
    pcall(NC.miner.stop)
    pcall(findTrash, nil, true)
    pcall(NC.troll.shutdown)
    pcall(NC.autocook.shutdown)
    pcall(NC.winter.stop)
    pcall(NC.mood.shutdown)
    pcall(NC.store.shutdown)
    pcall(NC.shared.shutdown)
    pcall(NC.afk.stop)
    pcall(NC.forceEndRestore)
    pcall(NC.pads.stop)
    pcall(NC.counter.stop)
    for _, conn in ipairs(plotConns) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    if selectedJob ~= "Fast Food Worker - Burger Cook" then
        stopWalking()
    end
    for _, handle in ipairs(hookConns) do
        pcall(function()
            if type(handle) == "function" then
                handle()
            else
                handle:Disconnect()
            end
        end)
    end
    table.clear(hookConns)
    if farmThread and coroutine.status(farmThread) ~= "dead" and farmThread ~= coroutine.running() then
        pcall(task.cancel, farmThread)
    end
    table.clear(treeCache)
    table.clear(fallen)
    pcall(function()
        Rayfield:Destroy()
    end)
    getgenv().LegitFarmJob = nil
end

farmThread = task.spawn(farmLoop)
