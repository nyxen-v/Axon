--// Axon Constructor/Factory Unit Tests \\--

-- ASSUMPTION: A ModuleScript named "Axon" (or a Folder named "Axon" containing a ModuleScript named "init")
--             exists in the DataModel (e.g., ReplicatedStorage, ServerScriptService, or alongside this test).
--             We locate it at runtime; each test clones it and requires the clone for isolation.
-- ASSUMPTION: Tests run on the server with Roblox services available. No external network calls are needed here.
-- ASSUMPTION: We only exercise constructor/factory APIs in this file; other categories are covered separately.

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
	-- If they are physically the same or simple equal primitives, they are equal.
	if a == b then return true end

	local typeA = type(a)
	local typeB = type(b)

	-- If types are different, they can't be equal.
	if typeA ~= typeB then return false end

	if typeA == "number" and a ~= a then
		-- Special case for NaN, which is not equal to itself.
		return b ~= b
	end

	-- If types are not 'table' and they failed the initial 'a == b' check, they are not equal.
	if typeA ~= "table" then return false end

	-- Check for previously compared pair to handle cycles
	if visited then
		local visitedA = visited[a] :: table
		if visitedA and visitedA[b] then return true end
	end

	-- Check if all keys in 'a' also exist in 'b'.
	for k in a do
		if b[k] == nil then return false end
	end

	visited = visited or {}
	local visitedA = visited[a]
	if visitedA then
		(visitedA :: table)[b] = true
	else
		visitedA = {
			[b] = true,
		}
		visited[a] = visitedA
	end

	-- Recursively check if values for all keys in 'b' are deeply equal to those in 'a'.
	for k, v in b do
		if not deepEqual(v, a[k], visited) then return false end
	end

	-- If all checks pass, the tables are deeply equal.
	return true
end

local function findAxonModule(): ModuleScript
	-- Try common locations and near this test script.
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

	error("Axon ModuleScript not found. -- ASSUMPTION: Place a ModuleScript named 'Axon' (or Folder 'Axon' with child 'init') in ReplicatedStorage/ServerScriptService or alongside this test.")
end

local function withAxon<T...>(fn: (any, ModuleScript, T...) -> any, ...: T...): any
	-- Helper to clone and require Axon per test; always performs teardown.
	local axonModule = findAxonModule()
	local clone = axonModule:Clone()
	local Axon = require(clone)
	local ok, result = pcall(fn, Axon, clone, ...)
	-- Teardown: cancel background threads and cleanup any queues within this clone
	pcall(function()
		Axon.BindToClose()
	end)
	if not ok then error(result) end
	return result
end

local function expectErrorContains(f: () -> (), needle: string): boolean
	local ok, err = pcall(f)
	if ok then return false end
	local s = tostring(err)
	return s:find(needle, 1, true) ~= nil
end

--// Tests \\--

local UnitTest = {
	Name = "Axon Constructor/Factory API",
	Description = [[
Validates creation and module-level configuration APIs:
- CreateCentralizedQueue, CreateDistributedQueue
- SetServerId, SetRetryableErrors, SetLogSuppression, AddLogCallback

Each test clones the Axon module to simulate isolated servers and uses BindToClose() in teardown to avoid leaks.
	]],
	ShouldRun = true,
	TestCases = {
		{
			Name = "SetServerId: accepts non-empty string",
			Description = "Ensures SetServerId accepts a valid string and doesn't throw; covers happy path.",
			ShouldRun = true,
			Input = { "ServerA" },
			Expected = true,
			Function = function(serverId: string)
				return withAxon(function(Axon)
					Axon.SetServerId(serverId)
					return true
				end)
			end,
		},
		{
			Name = "SetServerId: rejects non-string",
			Description = "Catches type validation: non-string should error with exact message.", -- bug/edge: strict type guard
			ShouldRun = true,
			Input = { 123 },
			Expected = true,
			Function = function(v: any)
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.SetServerId(v :: any)
					end, "Server ID must be a string.")
				end)
			end,
		},
		{
			Name = "SetServerId: rejects empty string",
			Description = "Covers boundary empty string input validation.",
			ShouldRun = true,
			Input = { "" },
			Expected = true,
			Function = function(v: string)
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.SetServerId(v)
					end, "Server ID cannot be an empty string.")
				end)
			end,
		},

		{
			Name = "SetRetryableErrors: accepts plain string array",
			Description = "Happy path: plain list of strings updates configuration without throwing.",
			ShouldRun = true,
			Input = { { "Timeout", "Throttled" } },
			Expected = true,
			Function = function(arr: { string })
				return withAxon(function(Axon)
					Axon.SetRetryableErrors(arr)
					return true
				end)
			end,
		},
		{
			Name = "SetRetryableErrors: rejects non-table",
			Description = "Type validation for config: must be a table.", -- bug/edge: wrong type
			ShouldRun = true,
			Input = { "oops" },
			Expected = true,
			Function = function(v: any)
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.SetRetryableErrors(v)
					end, "Expected a table of retryable errors.")
				end)
			end,
		},
		{
			Name = "SetRetryableErrors: rejects table with metatable",
			Description = "Guards against non-plain tables with metatable.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local t = setmetatable({ "A" }, {})
					return expectErrorContains(function()
						Axon.SetRetryableErrors(t :: any)
					end, "Retryable errors must be a plain table without metatable.")
				end)
			end,
		},
		{
			Name = "SetRetryableErrors: rejects non-string elements",
			Description = "Validates element type enforcement.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local t = { "A", 5 }
					return expectErrorContains(function()
						Axon.SetRetryableErrors(t :: any)
					end, "Retryable errors must be an array of string.")
				end)
			end,
		},

		{
			Name = "SetLogSuppression: accepts integers 1..5",
			Description = "Covers allowed range and integer constraint.",
			ShouldRun = true,
			Input = { 1 },
			Expected = true,
			Function = function(level: number)
				return withAxon(function(Axon)
					Axon.SetLogSuppression(level)
					return true
				end)
			end,
		},
		{
			Name = "SetLogSuppression: rejects out-of-range",
			Description = "Lower bound guard (<1) and upper bound guard (>5).",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local a = expectErrorContains(function()
						Axon.SetLogSuppression(0)
					end, "Log level must be an integer between 1 and 5.")
					local b = expectErrorContains(function()
						Axon.SetLogSuppression(6)
					end, "Log level must be an integer between 1 and 5.")
					return a and b
				end)
			end,
		},
		{
			Name = "SetLogSuppression: rejects non-number",
			Description = "Type validation: level must be a number.",
			ShouldRun = true,
			Input = { "3" },
			Expected = true,
			Function = function(v: any)
				-- Covers: type guard for non-number levels.
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.SetLogSuppression(v)
					end, "Log level must be a number.")
				end)
			end,
		},
		{
			Name = "SetLogSuppression: rejects non-integer",
			Description = "Ensures integers only (level // 1 ~= level).",
			ShouldRun = true,
			Input = { 2.5 },
			Expected = true,
			Function = function(v: number)
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.SetLogSuppression(v)
					end, "Log level must be an integer between 1 and 5.")
				end)
			end,
		},

		{
			Name = "AddLogCallback: callback invoked on warning",
			Description = "Registers a callback and triggers a LOG_WARNING via duplicate queue creation.", -- edge: ensures callback path works when severity not suppressed
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: callback pipeline triggers on LOG_WARNING and disconnect is idempotent.
				return withAxon(function(Axon)
					local calls = {}
					local disconnect = Axon.AddLogCallback(function(msg: string, severity: number)
						table.insert(calls, { msg, severity })
					end)
					-- Trigger a warning by creating the same queue twice
					local q1 = Axon.CreateCentralizedQueue("dup-id")
					local _ = Axon.CreateCentralizedQueue("dup-id")
					-- Cleanup queues so we don't leak state in this clone
					q1:Shutdown(nil)
					-- Disconnect twice to ensure idempotence doesn't throw
					disconnect()
					disconnect()
					-- At least one callback with severity 4 (LOG_WARNING) is expected
					for _, rec in calls do
						if rec[2] == 4 then return true end
					end
					return false
				end)
			end,
		},

		{
			Name = "CreateCentralizedQueue: returns instance with defaults",
			Description = "Happy path: creates queue with ClassName/InstanceId and tostring formatting.",
			ShouldRun = true,
			Input = { "alpha" },
			Expected = true,
			Function = function(id: string)
				-- Covers: basic properties set and __tostring contract.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue(id)
					local ok1 = q.ClassName == "CentralizedQueue" and q.InstanceId == id
					local ok2 = tostring(q) == ("CentralizedQueue_" .. id)
					q:Shutdown(nil)
					return ok1 and ok2
				end)
			end,
		},
		{
			Name = "CreateCentralizedQueue: rejects non-string id",
			Description = "Type validation for instanceId propagated to constructor.",
			ShouldRun = true,
			Input = { 123 },
			Expected = true,
			Function = function(id: any)
				-- Covers: type guard on instanceId rejects non-strings.
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.CreateCentralizedQueue(id)
					end, "InstanceId must be a string.")
				end)
			end,
		},
		{
			Name = "CreateCentralizedQueue: rejects id longer than 21",
			Description = "Boundary on MAX_INSTANCE_ID_LENGTH constraint.",
			ShouldRun = true,
			Input = { string.rep("x", 22) },
			Expected = true,
			Function = function(id: string)
				-- Covers: boundary for MAX_INSTANCE_ID_LENGTH (21) enforced with error.
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.CreateCentralizedQueue(id)
					end, "exceeds maximum length of 21 characters.")
				end)
			end,
		},
		{
			Name = "CreateDistributedQueue: returns instance with defaults",
			Description = "Happy path for distributed; respects defaultMaxQueueProcessor when provided.",
			ShouldRun = true,
			Input = { "beta", 3 },
			Expected = true,
			Function = function(id: string, maxProc: number)
				-- Covers: DistributedQueue sets ClassName/InstanceId and defaultMaxQueueProcessor applied.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue(id, maxProc)
					local ok1 = q.ClassName == "DistributedQueue" and q.InstanceId == id
					local ok2 = q.MaxQueueProcessor == maxProc
					q:Shutdown(nil)
					return ok1 and ok2
				end)
			end,
		},
		{
			Name = "CreateDistributedQueue: default max is -1 when omitted",
			Description = "Ensures NO_LIMIT default is applied when defaultMaxQueueProcessor is not provided.",
			ShouldRun = true,
			Input = { "gamma" },
			Expected = true,
			Function = function(id: string)
				-- Covers: default parameter path sets MaxQueueProcessor to -1.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue(id)
					local ok = (q.MaxQueueProcessor == -1)
					q:Shutdown(nil)
					return ok
				end)
			end,
		},
		{
			Name = "CreateDistributedQueue: rejects non-string id",
			Description = "Type validation mirrors centralized queue.",
			ShouldRun = true,
			Input = { 999 },
			Expected = true,
			Function = function(id: any)
				-- Covers: type guard on instanceId for distributed constructor.
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.CreateDistributedQueue(id, 2)
					end, "InstanceId must be a string.")
				end)
			end,
		},
		{
			Name = "CreateDistributedQueue: rejects id longer than 21",
			Description = "Boundary length validation, same as centralized.",
			ShouldRun = true,
			Input = { string.rep("y", 30) },
			Expected = true,
			Function = function(id: string)
				-- Covers: same length constraint for distributed queue IDs.
				return withAxon(function(Axon)
					return expectErrorContains(function()
						Axon.CreateDistributedQueue(id, 2)
					end, "exceeds maximum length of 21 characters.")
				end)
			end,
		},
		{
			Name = "Create*Queue: same instanceId returns same proxy (per clone)",
			Description = "Verifies per-module singleton behavior; duplicate creation returns same object.",
			ShouldRun = true,
			Input = { "single" },
			Expected = true,
			Function = function(id: string)
				-- Covers: BaseQueueMap returns same proxy for duplicate creates in same clone.
				return withAxon(function(Axon)
					local a = Axon.CreateCentralizedQueue(id)
					local b = Axon.CreateCentralizedQueue(id)
					local same = (a == b)
					a:Shutdown(nil)
					return same
				end)
			end,
		},
		{
			Name = "Create*Queue: different clones are isolated",
			Description = "Two module clones with same instanceId should produce distinct proxies (isolation across servers).",
			ShouldRun = true,
			Input = { "isolation-id" },
			Expected = true,
			Function = function(id: string)
				-- Covers: separate module clones produce distinct queue proxies even for same instanceId.
				-- Create two separate clones to simulate different server instances
				local mod = findAxonModule()
				local cloneA = mod:Clone()
				local cloneB = mod:Clone()
				local AxonA = require(cloneA)
				local AxonB = require(cloneB)
				AxonA.SetServerId("ServerA")
				AxonB.SetServerId("ServerB")
				local qA = AxonA.CreateCentralizedQueue(id)
				local qB = AxonB.CreateCentralizedQueue(id)
				local isolated = (qA ~= qB)
				qA:Shutdown(nil)
				pcall(function() AxonA.BindToClose() end)
				qB:Shutdown(nil)
				pcall(function() AxonB.BindToClose() end)
				return isolated
			end,
		},

		{
			Name = "BindToClose: idempotent and safe without active queues",
			Description = "Calling BindToClose multiple times should not throw; no active queues edge case.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: graceful shutdown handler is idempotent and handles 0 ActiveSessionQueues.
				return withAxon(function(Axon)
					Axon.BindToClose()
					Axon.BindToClose()
					return true
				end)
			end,
		},
		{
			Name = "Queue objects are read-only (except invoke handlers)",
			Description = "Setting read-only properties (e.g., ClassName) should error; OnMainInvoke assignment allowed.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: __newindex guard prevents arbitrary property sets; OnMainInvoke explicitly allowed.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("ro")
					local okErr = expectErrorContains(function()
						(q :: any).ClassName = "Hack"
					end, "Cannot set ClassName")
					q.OnMainInvoke = function(value) return value end
					q:Shutdown(nil)
					return okErr
				end)
			end,
		},
	},
}

return UnitTest

