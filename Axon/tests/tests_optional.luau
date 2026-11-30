--// Axon Optional Tests: Timeouts and Listing Semantics \\--

-- Focused optional scenarios:
-- - InvokeMain/InvokeProcessor timeouts when no processor can handle requests
-- - GetActiveProcessorList with allOrNothing=true returns available processors when count exceeds actual
-- - Note: Deterministic retry/backoff simulation requires service mocking and is not executed here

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
    for _, Axon in axons do pcall(function() Axon.BindToClose() end) end
end

local function contains(tbl: { any }, value: any): boolean
    for _, v in tbl do if v == value then return true end end
    return false
end

local UnitTest = {
    Name = "Axon Optional Timeouts & Listing",
    Description = [[
Covers Invoke* timeout behavior in absence of processors and verifies allOrNothing listing behavior.
Retry/backoff simulation would require service stubbing to deterministically force transient failures.
    ]],
    ShouldRun = true,
    TestCases = {
        {
            Name = "Centralized: InvokeMain times out when no main server",
            Description = "Disable main eligibility and invoke with short expiration; expect Timeout result.",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local ax, _ = newAxonClone("OPT_TM_MAIN")
                local ok, res = pcall(function()
                    local q = ax.CreateCentralizedQueue("opt_timeout_main")
                    q:SetLifecycleAutomation(false)
                    q:SetCanBeMainServer(false)
                    assert(q:Init(nil))

                    local gotOk, gotRes
                    task.defer(function()
                        gotOk, gotRes = q:InvokeMain("val", nil, 1)
                    end)

                    local deadline = os.clock() + 3
                    repeat task.wait(0.1) until gotOk ~= nil or os.clock() > deadline
                    q:Shutdown(nil)
                    return gotOk == false and gotRes == "Timeout"
                end)
                cleanupAxons({ ax })
                if not ok then error(res) end
                return res
            end,
        },
        {
            Name = "Distributed: InvokeProcessor times out when no processors",
            Description = "Disable both main and processor eligibility; invoke with short expiration; expect Timeout.",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local ax, _ = newAxonClone("OPT_TM_PROC")
                local ok, res = pcall(function()
                    local q = ax.CreateDistributedQueue("opt_timeout_proc", 1)
                    q:SetLifecycleAutomation(false)
                    q:SetCanBeMainServer(false)
                    q:SetCanBeProcessor(false)
                    assert(q:Init(nil))

                    local gotOk, gotRes
                    task.defer(function()
                        gotOk, gotRes = q:InvokeProcessor("job", nil, 1)
                    end)

                    local deadline = os.clock() + 3
                    repeat task.wait(0.1) until gotOk ~= nil or os.clock() > deadline
                    q:Shutdown(nil)
                    return gotOk == false and gotRes == "Timeout"
                end)
                cleanupAxons({ ax })
                if not ok then error(res) end
                return res
            end,
        },
        {
            Name = "Distributed: GetActiveProcessorList(allOrNothing=true) returns available list",
            Description = "Main with two processors; request count larger than actual with allOrNothing=true should return present processors.",
            ShouldRun = true,
            Expected = true,
            Function = function()
                local axMain, _ = newAxonClone("OPT_LIST_MAIN")
                local axP1, _ = newAxonClone("OPT_LIST_P1")
                local axP2, _ = newAxonClone("OPT_LIST_P2")
                local ok, res = pcall(function()
                    local id = "opt_list_allornothing"
                    local qM = axMain.CreateDistributedQueue(id, 2)
                    qM:SetLifecycleAutomation(false)
                    assert(qM:Init(nil))
                    assert(qM:UpdateSession(nil))
                    assert(qM:IsMainServer())

                    local q1 = axP1.CreateDistributedQueue(id, 2)
                    q1:SetLifecycleAutomation(false)
                    q1:SetCanBeMainServer(false)
                    assert(q1:Init(nil))
                    assert(q1:UpdateSession(nil))

                    local q2 = axP2.CreateDistributedQueue(id, 2)
                    q2:SetLifecycleAutomation(false)
                    q2:SetCanBeMainServer(false)
                    assert(q2:Init(nil))
                    assert(q2:UpdateSession(nil))

                    assert(qM:UpdateProcessorDistribution())

                    local deadline = os.clock() + 5
                    repeat task.wait(0.1) until (q1:IsActiveProcessor() or q2:IsActiveProcessor()) or os.clock() > deadline

                    local list = qM:GetActiveProcessorList(10, true)
                    local okList = type(list) == "table" and (contains(list, "OPT_LIST_P1") or contains(list, "OPT_LIST_P2")) and contains(list, "MAIN_SERVER_LOCK") and #list >= 2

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
        {
            Name = "Retry/backoff simulation (documented only)",
            Description = "Deterministic simulation of transient service failures requires mocking MemoryStore/MessagingService; skipped.",
            ShouldRun = false,
            Expected = true,
            Function = function()
                return true
            end,
        },
    },
}

return UnitTest
