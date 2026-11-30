--// Axon Rally and Hints Tests \\--

-- Multi-clone scenarios to validate:
-- - GetActiveServerCount (main and non-main paths)
-- - ProcessHint auto-processing for small batches (Centralized)
-- - Distributed: spawn processors and list them

type TestCase = {
    Name: string?,
    Description: string?,
    ShouldRun: boolean?,
    TestCases: { TestCase }?,
} & {
    Input: { any }?,
    Expected: any?,
    Function: (...any) -> any,
}

-- Utilities
local function findAxonModule(): ModuleScript
    local candidates = {}
    local ok, rs = pcall(game.GetService, game, "ReplicatedStorage")
    local okSss, sss = pcall(game.GetService, game, "ServerScriptService")
    local okSvs, svs = pcall(game.GetService, game, "ServerStorage")
    if ok and rs then table.insert(candidates, rs) end
    if okSss and sss then table.insert(candidates, sss) end
    if okSvs and svs then table.insert(candidates, svs) end
    local ancestor = script:FindFirstAncestorOfClass("Folder")
    if ancestor then table.insert(candidates, ancestor) end
    if script.Parent then table.insert(candidates, script.Parent) end
    for _, container in candidates do
        if not container then continue end
        local mod = container:FindFirstChild("Axon")
        if mod and mod:IsA("ModuleScript") then return mod end
        if mod and mod:IsA("Folder") then
            local init = mod:FindFirstChild("init")
            if init and init:IsA("ModuleScript") then return init end
        end
        local initDirect = container:FindFirstChild("init")
        if initDirect and initDirect:IsA("ModuleScript") then return initDirect end
    end
    error("Axon ModuleScript not found.")
end

local function newAxonClone(serverId: string)
    local axonModule = findAxonModule()
    local clone = axonModule:Clone()
    local Axon = require(clone)
    Axon.SetServerId(serverId)
    return Axon, clone
end

local function cleanupAxons(axons: { any })
    for _, Axon in axons do
        pcall(function() Axon.BindToClose() end)
    end
end

local function contains(tbl: { any }, value: any): boolean
    for _, v in tbl do if v == value then return true end end
    return false
end

local UnitTest = {
    Name = "Axon Rally and Hints",
    Description = [[
Verifies: main and non-main rally counts, ProcessHint-driven processing (Centralized), and
distributed processor listing via UpdateProcessorDistribution.
    ]],
    ShouldRun = true,
    TestCases = {
        -- Main server rally returns >= 1 (single environment => 1)
        {
            Name = "Centralized: GetActiveServerCount from main >= 1",
            Description = "Elect main, call GetActiveServerCount(false).",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local axA, _ = newAxonClone("RALLY_MAIN_A")
                local ok, res = pcall(function()
                    local qA = axA.CreateCentralizedQueue("rally_case_1")
                    qA:SetLifecycleAutomation(false)
                    assert(qA:Init(nil))
                    assert(qA:UpdateSession(nil))
                    assert(qA:IsMainServer())
                    local count = qA:GetActiveServerCount(false)
                    qA:Shutdown(nil)
                    return type(count) == "number" and count >= 1
                end)
                cleanupAxons({ axA })
                if not ok then error(res) end
                return res
            end,
        },

        -- Non-main rally completes when main exists
        {
            Name = "Centralized: GetActiveServerCount from non-main with main present",
            Description = "Two clones: A is main; B is non-main and requests count.",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local axA, _ = newAxonClone("RALLY_MAIN_BA")
                local axB, _ = newAxonClone("RALLY_NONMAIN_BB")
                local ok, res = pcall(function()
                    local id = "rally_case_2"
                    local qA = axA.CreateCentralizedQueue(id)
                    qA:SetLifecycleAutomation(false)
                    assert(qA:Init(nil))
                    assert(qA:UpdateSession(nil))
                    assert(qA:IsMainServer())

                    local qB = axB.CreateCentralizedQueue(id)
                    qB:SetLifecycleAutomation(false)
                    assert(qB:Init(nil))
                    -- qB is not main; request rally count
                    local count = qB:GetActiveServerCount(false)
                    qA:Shutdown(nil)
                    qB:Shutdown(nil)
                    return type(count) == "number" and count >= 1
                end)
                cleanupAxons({ axA, axB })
                if not ok then error(res) end
                return res
            end,
        },

        -- ProcessHint drives processing without manual ProcessQueue (Centralized)
        {
            Name = "Centralized: ProcessHint auto-processes small batch",
            Description = "Main has ReadCount=5; another clone enqueues 1 item; hint triggers processing.",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local axA, _ = newAxonClone("HINT_MAIN_A")
                local axB, _ = newAxonClone("HINT_ENQ_B")
                local ok, res = pcall(function()
                    local id = "hint_case_1"
                    local qA = axA.CreateCentralizedQueue(id)
                    qA:SetLifecycleAutomation(false)
                    assert(qA:Init(nil))
                    assert(qA:UpdateSession(nil))
                    assert(qA:IsMainServer())
                    qA:SetReadCount(5)

                    local seen = {}
                    qA:AddPrimaryCallback(function(v) table.insert(seen, v) end)

                    local qB = axB.CreateCentralizedQueue(id)
                    qB:SetLifecycleAutomation(false)
                    assert(qB:Init(nil))

                    -- Enqueue a single item; publisher should emit ProcessHint
                    assert(qB:AddToPrimaryQueue("poke"))

                    local deadline = os.clock() + 3
                    repeat task.wait(0.1) until #seen > 0 or os.clock() > deadline

                    qA:Shutdown(nil)
                    qB:Shutdown(nil)
                    return #seen == 1 and seen[1] == "poke"
                end)
                cleanupAxons({ axA, axB })
                if not ok then error(res) end
                return res
            end,
        },

        -- Distributed: create processors via UpdateProcessorDistribution and list them
        {
            Name = "Distributed: processors listed after distribution",
            Description = "Main (concurrency=3), two candidates request processing; distribution assigns roles and list includes both.",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local axMain, _ = newAxonClone("DIST_MAIN_A")
                local axP1, _ = newAxonClone("DIST_P1")
                local axP2, _ = newAxonClone("DIST_P2")
                local ok, res = pcall(function()
                    local id = "dist_case_list"
                    local qM = axMain.CreateDistributedQueue(id, 3)
                    qM:SetLifecycleAutomation(false)
                    assert(qM:Init(nil))
                    assert(qM:UpdateSession(nil))
                    assert(qM:IsMainServer())

                    local q1 = axP1.CreateDistributedQueue(id, 3)
                    q1:SetLifecycleAutomation(false)
                    q1:SetCanBeMainServer(false)
                    assert(q1:Init(nil))
                    assert(q1:UpdateSession(nil)) -- enqueues candidacy

                    local q2 = axP2.CreateDistributedQueue(id, 3)
                    q2:SetLifecycleAutomation(false)
                    q2:SetCanBeMainServer(false)
                    assert(q2:Init(nil))
                    assert(q2:UpdateSession(nil)) -- enqueues candidacy

                    -- Main performs distribution once
                    assert(qM:UpdateProcessorDistribution())

                    -- Wait for CreateProcessor messages to take effect
                    local deadline = os.clock() + 5
                    repeat
                        task.wait(0.1)
                    until ((q1:IsActiveProcessor() or q2:IsActiveProcessor()) or os.clock() > deadline)

                    -- List should include both processor ServerIds
                    local list = qM:GetActiveProcessorList(nil, false)
                    local okList = type(list) == "table" and contains(list, "DIST_P1") and contains(list, "DIST_P2") and contains(list, "MAIN_SERVER_LOCK")

                    qM:Shutdown(nil)
                    q1:Shutdown(nil)
                    q2:Shutdown(nil)
                    return okList
                end)
                cleanupAxons({ axMain, axP1, axP2 })
                if not ok then error(res) end
                return res
            end,
        },
    },
}

return UnitTest
