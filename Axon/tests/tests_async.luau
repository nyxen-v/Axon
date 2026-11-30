--// Axon Async Operations Unit Tests \\--

-- Deterministic tests for Init, UpdateSession, ProcessQueue, AddTo*Queue, and Invoke* flows.
-- Uses manual lifecycle control and per-test module clones for isolation.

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

local function processNTimes(queue, n)
	for _ = 1, n do queue:ProcessQueue(nil) end
end

local UnitTest = {
	Name = "Axon Async Ops",
	Description = [[
Validates basic async flows: Init, UpdateSession role acquisition, manual ProcessQueue,
AddTo*Queue processing, and Invoke* round-trips using response queue.
	]],
	ShouldRun = true,
	TestCases = {
		-- Guard: methods error before Init
		{
			Name = "Methods reject use before Init",
			Description = "Public methods that require initialization should error with checkInit message.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local cq = Axon.CreateCentralizedQueue("a_guard1")
					local e1 = expectErrorContains(function() cq:GetQueueSize() end, "Queue is not initialized. Call .Init() first.")
					local e2 = expectErrorContains(function() cq:AddToPrimaryQueue(1) end, "Queue is not initialized. Call .Init() first.")
					local e3 = expectErrorContains(function() cq:InvokeMain(1) end, "Queue is not initialized. Call .Init() first.")
					local e4 = expectErrorContains(function() cq:ProcessQueue(nil) end, "Queue is not initialized. Call .Init() first.")
					local e5 = expectErrorContains(function() cq:GetActiveServerCount() end, "Queue is not initialized. Call .Init() first.")
					local e6 = expectErrorContains(function() cq:SubscribeToCustomMessages(function() end) end, "Queue is not initialized. Call .Init() first.")
					local e7 = expectErrorContains(function() cq:PublishCustomMessage({}) end, "Queue is not initialized. Call .Init() first.")
					-- Shutdown is allowed pre-init in implementation, so no check.
					cq:Shutdown(nil)
					return e1 and e2 and e3 and e4 and e5 and e6 and e7
				end)
			end,
		},
		-- Centralized: become main and process primary queue
		{
			Name = "Centralized: UpdateSession elects main; ProcessQueue runs callbacks",
			Description = "Manual lifecycle; add items; process and assert callback order/value count.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("a_c1")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					assert(q:IsMainServer())

					local seen = {}
					q:AddPrimaryCallback(function(v) table.insert(seen, v) end)
					q:AddToPrimaryQueue(1)
					q:AddToPrimaryQueue(2)
					q:AddToPrimaryQueue(3)
					processNTimes(q, 5)
					q:Shutdown(nil)
					return deepEqual(seen, {1,2,3})
				end)
			end,
		},
		-- Centralized: InvokeMain round-trip
		{
			Name = "Centralized: InvokeMain returns handler value",
			Description = "OnMainInvoke returns v*10; invoke and drive processing to complete response.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("a_c2")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					assert(q:IsMainServer())
					q.OnMainInvoke = function(v) return v * 10 end

					local gotOk, gotRes
					task.defer(function()
						gotOk, gotRes = q:InvokeMain(7)
					end)

					-- Drive processing until response reader resumes invoke
					local deadline = os.clock() + 5
					repeat
						q:ProcessQueue(nil)
						task.wait(0.1)
					until gotOk ~= nil or os.clock() > deadline

					q:Shutdown(nil)
					return gotOk == true and gotRes == 70
				end)
			end,
		},
		-- Distributed (NO_LIMIT): processor queue processing
		{
			Name = "Distributed NO_LIMIT: becomes processor; ProcessQueue handles processor items",
			Description = "Init with -1; add items to processor queue; process and assert callbacks.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("a_d1", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:IsActiveProcessor())

					local seen = {}
					q:AddProcessorCallback(function(v) table.insert(seen, v) end)
					q:AddToProcessorQueue("x")
					q:AddToProcessorQueue("y")
					q:AddToProcessorQueue("z")
					processNTimes(q, 5)
					q:Shutdown(nil)
					return deepEqual(seen, {"x","y","z"})
				end)
			end,
		},
		-- Distributed (NO_LIMIT): InvokeProcessor round-trip
		{
			Name = "Distributed NO_LIMIT: InvokeProcessor returns handler value",
			Description = "OnProcessorInvoke echoes string; invoke and drive processing to complete response.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("a_d2", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:IsActiveProcessor())
					q.OnProcessorInvoke = function(v) return v .. "!" end

					local gotOk, gotRes
					task.defer(function()
						gotOk, gotRes = q:InvokeProcessor("hello")
					end)

					local deadline = os.clock() + 5
					repeat
						q:ProcessQueue(nil)
						task.wait(0.1)
					until gotOk ~= nil or os.clock() > deadline

					q:Shutdown(nil)
					return gotOk == true and gotRes == "hello!"
				end)
			end,
		},
		-- Distributed (limited): become main and process primary queue
		{
			Name = "Distributed limited: UpdateSession elects main; ProcessQueue handles primary",
			Description = "concurrency=1; manually become main; add primary items and process.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("a_d3", 1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					assert(q:IsMainServer())

					local seen = {}
					q:AddPrimaryCallback(function(v) table.insert(seen, v) end)
					q:AddToPrimaryQueue(10)
					q:AddToPrimaryQueue(20)
					processNTimes(q, 5)
					q:Shutdown(nil)
					return deepEqual(seen, {10,20})
				end)
			end,
		},
		-- Serialization guard: Add value nil and non-serializable
		{
			Name = "AddToPrimaryQueue rejects nil and non-serializable",
			Description = "checkValue throws for nil and non-JSON-encodable values.",
			ShouldRun = true,
			Expected = true,
			Function = function()
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("a_ser1")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local e1 = expectErrorContains(function() q:AddToPrimaryQueue(nil) end, "Value cannot be nil.")
					local e2 = expectErrorContains(function() q:AddToPrimaryQueue({ bad = function() end }) end, "Value cannot be serialized:")

					q:Shutdown(nil)
					return e1 and e2
				end)
			end,
		},
	},
}

return UnitTest
