--// Axon Synchronous Mutating Setters Unit Tests \\--

-- ASSUMPTION: ModuleScript "Axon" (or Folder "Axon" with child "init") is available in common services or alongside this test.
-- We focus on setter APIs: range/type validation, property updates, and side-effects (role changes, lifecycle, auto-shutdown).

--// Types \\--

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

--// Utilities \\--

local function deepEqual<A, B>(a: any, b: any, visited: table?): boolean
	if a == b then return true end
	local typeA, typeB = type(a), type(b)
	if typeA ~= typeB then return false end
	if typeA == "number" and a ~= a then return b ~= b end
	if typeA ~= "table" then return false end
	if visited then local va = visited[a] :: table; if va and va[b] then return true end end
	for k in a do if b[k] == nil then return false end end
	visited = visited or {}; local va = visited[a]
	if va then (va :: table)[b] = true else va = { [b] = true }; visited[a] = va end
	for k, v in b do if not deepEqual(v, a[k], visited) then return false end end
	return true
end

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
	error("Axon ModuleScript not found. -- ASSUMPTION: Place a ModuleScript named 'Axon' (or Folder 'Axon' with child 'init') in a common service or alongside this test.")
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

--// Tests \\--

local UnitTest = {
	Name = "Axon Setter APIs",
	Description = [[
Validates setters for BaseQueue/CentralizedQueue/DistributedQueue: type/range checks, property updates,
and side effects like role changes and lifecycle/auto-shutdown behavior.
	]],
	ShouldRun = true,
	TestCases = {
		-- SetReadCount
		{
			Name = "SetReadCount: valid and clamp >100 to 100",
			Description = "Sets within range and clamps above API limit; reads property to confirm.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: valid set and clamping behavior.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s1")
					q:SetReadCount(50)
					local ok1 = (q.ReadCount == 50)
					q:SetReadCount(1000) -- clamp to 100
					local ok2 = (q.ReadCount == 100)
					q:Shutdown(nil)
					return ok1 and ok2
				end)
			end,
		},
		{
			Name = "SetReadCount: rejects non-number and <=0",
			Description = "Type validation and lower-bound check for read count.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: error messages for invalid inputs.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s2")
					local e1 = expectErrorContains(function() (q :: any):SetReadCount("x") end, "Read count must be a number.")
					local e2 = expectErrorContains(function() q:SetReadCount(0) end, "Read count must be greater than 0.")
					q:Shutdown(nil)
					return e1 and e2
				end)
			end,
		},

		-- SetMaxReadPerInterval
		{
			Name = "SetMaxReadPerInterval: accepts -1 and positive ints; rejects non-number/0",
			Description = "-1 for NO_LIMIT; positive values permitted; invalid types/0 rejected.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: NO_LIMIT and positive path + error validation.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s3")
					q:SetMaxReadPerInterval(-1)
					local ok1 = (q.MaxReadPerInterval == -1)
					q:SetMaxReadPerInterval(10)
					local ok2 = (q.MaxReadPerInterval == 10)
					local e1 = expectErrorContains(function() (q :: any):SetMaxReadPerInterval("y") end, "Max read per interval must be a number.")
					local e2 = expectErrorContains(function() q:SetMaxReadPerInterval(0) end, "Invalid max read per interval.")
					q:Shutdown(nil)
					return ok1 and ok2 and e1 and e2
				end)
			end,
		},

		-- SetPollInterval
		{
			Name = "SetPollInterval: accepts >0; rejects non-number/<=0",
			Description = "Validates type and lower bound; property reflects update.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: property update and error messages.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s4")
					q:SetPollInterval(2)
					local ok1 = (q.PollInterval == 2)
					local e1 = expectErrorContains(function() (q :: any):SetPollInterval("a") end, "Poll interval must be a number.")
					local e2 = expectErrorContains(function() q:SetPollInterval(0) end, "Poll interval must be greater than 0.")
					q:Shutdown(nil)
					return ok1 and e1 and e2
				end)
			end,
		},

		-- SetBatchEnabled & SetBatchWaitTime
		{
			Name = "SetBatchEnabled/WaitTime: accepts valid; rejects invalid types",
			Description = "Boolean for enabled; number for wait time; properties update.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: type checks and property updates.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s5")
					q:SetBatchEnabled(true)
					local ok1 = (q.BatchEnabled == true)
					local e1 = expectErrorContains(function() (q :: any):SetBatchEnabled(1) end, "Batch enabled must be a boolean.")
					q:SetBatchWaitTime(5)
					local ok2 = (q.BatchWaitTime == 5)
					local e2 = expectErrorContains(function() (q :: any):SetBatchWaitTime("5") end, "Batch wait time must be a number.")
					q:Shutdown(nil)
					return ok1 and ok2 and e1 and e2
				end)
			end,
		},

		-- SetItemExpirationTime
		{
			Name = "SetItemExpirationTime: accepts >0; rejects non-number/<=0",
			Description = "Validates type and lower bound; property updates.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: expiration bounds.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s6")
					q:SetItemExpirationTime(60)
					local ok1 = (q.ItemExpirationTime == 60)
					local e1 = expectErrorContains(function() (q :: any):SetItemExpirationTime("x") end, "Item expiration time must be a number.")
					local e2 = expectErrorContains(function() q:SetItemExpirationTime(0) end, "Item expiration time must be greater than 0.")
					q:Shutdown(nil)
					return ok1 and e1 and e2
				end)
			end,
		},

		-- SetCanBeMainServer (side-effect: release lock if currently main)
		{
			Name = "SetCanBeMainServer(false) releases main lock",
			Description = "Centralized: become main via UpdateSession, then disable and verify IsMainServer = false.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: role side-effect releasing lock when disabling eligibility.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s7")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local wasMain = q:IsMainServer()
					q:SetCanBeMainServer(false)
					task.wait()
					local nowMain = q:IsMainServer()
					q:Shutdown(nil)
					return wasMain and (nowMain == false)
				end)
			end,
		},
		{
			Name = "SetCanBeMainServer: rejects non-boolean",
			Description = "Type validation error message.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: type guard for boolean.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s7b")
					local e = expectErrorContains(function() (q :: any):SetCanBeMainServer(1) end, "Can be main server must be a boolean.")
					q:Shutdown(nil)
					return e
				end)
			end,
		},

		-- SetLifecycleAutomation (both classes have slightly different error messages)
		{
			Name = "SetLifecycleAutomation: rejects non-boolean (Centralized)",
			Description = "CentralizedQueue error message spelling.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: exact error string for CentralizedQueue implementation.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s8")
					local e = expectErrorContains(function() (q :: any):SetLifecycleAutomation(1) end, "AutomateLifecycle must be a boolean.")
					q:Shutdown(nil)
					return e
				end)
			end,
		},
		{
			Name = "SetLifecycleAutomation: rejects non-boolean (Distributed)",
			Description = "DistributedQueue error message spelling.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: exact error string for DistributedQueue implementation.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("s9", -1)
					local e = expectErrorContains(function() (q :: any):SetLifecycleAutomation(1) end, "Automate lifecycle must be a boolean.")
					q:Shutdown(nil)
					return e
				end)
			end,
		},

		-- SetAutomaticShutdown
		{
			Name = "SetAutomaticShutdown(false) prevents BindToClose from destroying queue",
			Description = "Enable lifecycle so queue is active, then disable automatic shutdown and invoke BindToClose.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: auto-shutdown opt-out preserves queue after BindToClose.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s10")
					q:SetLifecycleAutomation(true)
					assert(q:Init(nil))
					q:SetAutomaticShutdown(false)
					Axon.BindToClose()
					local alive = (q.IsDestroyed == false)
					q:Shutdown(nil) -- manual cleanup
					return alive
				end)
			end,
		},
		{
			Name = "SetAutomaticShutdown: rejects non-boolean",
			Description = "Type validation error message.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: type guard for automatic shutdown.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("s10b")
					local e = expectErrorContains(function() (q :: any):SetAutomaticShutdown(0) end, "Automatic shutdown must be a boolean.")
					q:Shutdown(nil)
					return e
				end)
			end,
		},

		-- Distributed: SetCanBeProcessor and SetProcessorCandidacyPriority
		{
			Name = "SetCanBeProcessor(false) releases processor role (NO_LIMIT)",
			Description = "Initialize NO_LIMIT distributed queue; disable processor eligibility and verify inactive.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: role release on disabling processor capability.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("s11", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					local active1 = q:IsActiveProcessor()
					q:SetCanBeProcessor(false)
					task.wait()
					local active2 = q:IsActiveProcessor()
					q:Shutdown(nil)
					return active1 and (active2 == false)
				end)
			end,
		},
		{
			Name = "SetCanBeProcessor: rejects non-boolean",
			Description = "Type validation for distributed setter.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: error on non-boolean argument.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("s12", -1)
					local e = expectErrorContains(function() (q :: any):SetCanBeProcessor(2) end, "Can be processor must be a boolean.")
					q:Shutdown(nil)
					return e
				end)
			end,
		},
		{
			Name = "SetProcessorCandidacyPriority: accepts number; rejects non-number",
			Description = "Distributed candidacy priority setter validation.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: property update and type check for candidacy priority.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("s13", -1)
					q:SetProcessorCandidacyPriority(7)
					local ok = (q.ProcessorCandidacyPriority == 7)
					local e = expectErrorContains(function() (q :: any):SetProcessorCandidacyPriority("hi") end, "Processor candidacy priority must be a number.")
					q:Shutdown(nil)
					return ok and e
				end)
			end,
		},
	},
}

return UnitTest
