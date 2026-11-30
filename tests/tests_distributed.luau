--// Axon Distributed Queue Specific Tests \\--

-- Deterministic coverage for distributed-only APIs: UpdateMaxQueueProcessor and UpdateProcessorDistribution
-- focusing on input validation, guard conditions, and property updates, without relying on external timing.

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

type table<K = any, V = any> = { [K]: V }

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

local function withAxon<T...>(fn: (any, ModuleScript, T...) -> any, ...: T...): any
	local axonModule = findAxonModule()
	local clone = axonModule:Clone()
	local Axon = require(clone)
	local ok, result = pcall(fn, Axon, clone, ...)
	pcall(function() Axon.BindToClose() end)
	if not ok then error(result) end
	return result
end

local function expectErrorContains(f: () -> (), needle: string): boolean
	local ok, err = pcall(f)
	if ok then return false end
	return tostring(err):find(needle, 1, true) ~= nil
end

local UnitTest = {
	Name = "Axon Distributed Guards",
	Description = [[
Covers distributed-only operations with deterministic expectations:
- UpdateMaxQueueProcessor input validation and guard behavior
- UpdateProcessorDistribution guard behavior
- Successful UpdateMaxQueueProcessor when main server
	]],
	ShouldRun = true,
	TestCases = {
		-- UpdateMaxQueueProcessor input validation
		{
			Name = "UpdateMaxQueueProcessor: rejects invalid inputs",
			Description = "Non-number, -1, and <1 should raise errors.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("d_val1", 1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					local e1 = expectErrorContains(function() (q :: any):UpdateMaxQueueProcessor("x") end, "Concurrency must be a number.")
					local e2 = expectErrorContains(function() q:UpdateMaxQueueProcessor(-1) end, "Concurrency cannot be set to -1.")
					local e3 = expectErrorContains(function() q:UpdateMaxQueueProcessor(0) end, "Invalid Concurrency. Must be >= 1.")
					q:Shutdown(nil)
					return e1 and e2 and e3
				end)
			end,
		},
		-- UpdateMaxQueueProcessor returns false when MaxQueueProcessor is NO_LIMIT
		{
			Name = "UpdateMaxQueueProcessor: returns false when default NO_LIMIT",
			Description = "If queue was created with -1, updating max processor is not applicable.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("d_no_limit", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					local ok = q:UpdateMaxQueueProcessor(2)
					q:Shutdown(nil)
					return ok == false
				end)
			end,
		},
		-- UpdateMaxQueueProcessor returns false if not main server
		{
			Name = "UpdateMaxQueueProcessor: returns false when not main",
			Description = "Disable main eligibility to ensure this server is not main; call should return false.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("d_not_main", 2)
					q:SetLifecycleAutomation(false)
					q:SetCanBeMainServer(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local ok = q:UpdateMaxQueueProcessor(1)
					q:Shutdown(nil)
					return ok == false
				end)
			end,
		},
		-- UpdateMaxQueueProcessor succeeds when main server
		{
			Name = "UpdateMaxQueueProcessor: succeeds when main",
			Description = "Become main with concurrency=1; update to 2 succeeds and property reflects change.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("d_main_update", 1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					assert(q:IsMainServer())
					local ok = q:UpdateMaxQueueProcessor(2)
					local propOk = (q.MaxQueueProcessor == 2)
					q:Shutdown(nil)
					return ok == true and propOk
				end)
			end,
		},
		-- UpdateProcessorDistribution guard: not main => false
		{
			Name = "UpdateProcessorDistribution: returns false when not main",
			Description = "Non-main servers cannot call distribution; should return false deterministically.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("d_dist_guard", 2)
					q:SetLifecycleAutomation(false)
					q:SetCanBeMainServer(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local ok = q:UpdateProcessorDistribution()
					q:Shutdown(nil)
					return ok == false
				end)
			end,
		},
	},
}

return UnitTest
