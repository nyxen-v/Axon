--// Axon Event/Listener Unit Tests \\--

-- ASSUMPTION: A ModuleScript named "Axon" (or a Folder named "Axon" with an "init" ModuleScript)
--             exists in ReplicatedStorage/ServerScriptService/ServerStorage or alongside this test.
-- ASSUMPTION: Callbacks are fired in registration order (confirmed by user). We verify ordering.
-- ASSUMPTION: We manually control lifecycle by calling SetLifecycleAutomation(false) and then using Init/UpdateSession/ProcessQueue.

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
	local axonModule = findAxonModule()
	local clone = axonModule:Clone()
	local Axon = require(clone)
	local ok, result = pcall(fn, Axon, clone, ...)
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

local function drainQueue(q): ()
	-- Utility to run ProcessQueue a few times to ensure items are drained deterministically.
	for _ = 1, 5 do
		q:ProcessQueue(nil)
		task.wait()
	end
end

--// Tests \\--

local UnitTest = {
	Name = "Axon Events & Listeners",
	Description = [[
Validates event/listener APIs: AddPrimaryCallback, AddProcessorCallback, OnRoleChanged, SubscribeToCustomMessages.
Manual lifecycle is used to deterministically control UpdateSession and ProcessQueue.
	]],
	ShouldRun = true,
	TestCases = {
		{
			Name = "AddPrimaryCallback: single callback invoked on primary queue",
			Description = "Registers one callback and ensures it is invoked when processing primary queue items.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: basic callback invocation and manual processing with lifecycle disabled.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("evt1")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil)) -- become main server deterministically
					local hits = {}
					q:AddPrimaryCallback(function(v)
						table.insert(hits, v)
					end)
					assert(q:AddToPrimaryQueue("A", 1, nil, nil))
					drainQueue(q)
					q:Shutdown(nil)
					return deepEqual(hits, { "A" })
				end)
			end,
		},
		{
			Name = "AddPrimaryCallback: registration order preserved",
			Description = "Two callbacks are invoked in registration order (higher priority items first).",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: registration order guarantee and priority ordering of items.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("evt2")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local order = {}
					q:AddPrimaryCallback(function(v) table.insert(order, "A:" .. v) end)
					q:AddPrimaryCallback(function(v) table.insert(order, "B:" .. v) end)
					-- Enqueue values with different priorities; higher priority must be processed first
					q:AddToPrimaryQueue("low", 1, nil, nil)
					q:AddToPrimaryQueue("high", 10, nil, nil)
					drainQueue(q)
					q:Shutdown(nil)
					-- Expected processing order: "high" then "low"; and within each value, callbacks A then B
					return deepEqual(order, { "A:high", "B:high", "A:low", "B:low" })
				end)
			end,
		},
		{
			Name = "AddPrimaryCallback: disconnect removes only target and is idempotent",
			Description = "Ensure disconnect stops further invocation for that callback, and double-disconnect doesn't error.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: disconnect behavior and idempotence.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("evt3")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local hits = {}
					local function cb(v) table.insert(hits, v) end
					local disc = q:AddPrimaryCallback(cb)
					q:AddToPrimaryQueue(1, 5, nil, nil)
					drainQueue(q)
					disc(); disc() -- idempotent
					q:AddToPrimaryQueue(2, 5, nil, nil)
					drainQueue(q)
					q:Shutdown(nil)
					return deepEqual(hits, { 1 })
				end)
			end,
		},
		{
			Name = "AddPrimaryCallback: one throws, others still run",
			Description = "A failing callback must not block other callbacks or subsequent processing.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: resilience to exceptions in callbacks (task.spawn per callback).
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("evt4")
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil))
					local hits = {}
					q:AddPrimaryCallback(function()
						error("boom")
					end)
					q:AddPrimaryCallback(function(v)
						table.insert(hits, v)
					end)
					q:AddToPrimaryQueue("ok", 1, nil, nil)
					drainQueue(q)
					q:Shutdown(nil)
					return deepEqual(hits, { "ok" })
				end)
			end,
		},

		{
			Name = "AddProcessorCallback: single callback invoked on processor queue",
			Description = "DistributedQueue with NO_LIMIT becomes processor; processing invokes registered callback.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: processor callback on NO_LIMIT distributed queue.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("evt5", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil)) -- With NO_LIMIT, becomes processor
					local hits = {}
					q:AddProcessorCallback(function(v) table.insert(hits, v) end)
					q:AddToProcessorQueue("P", 7, nil)
					drainQueue(q)
					q:Shutdown(nil)
					return deepEqual(hits, { "P" })
				end)
			end,
		},
		{
			Name = "AddProcessorCallback: registration order and priority respected",
			Description = "Two callbacks fire in registration order; higher-priority items first.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: registration order and item priority on processor queue.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("evt6", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					local order = {}
					q:AddProcessorCallback(function(v) table.insert(order, "A:" .. v) end)
					q:AddProcessorCallback(function(v) table.insert(order, "B:" .. v) end)
					q:AddToProcessorQueue("low", 1, nil)
					q:AddToProcessorQueue("high", 50, nil)
					drainQueue(q)
					q:Shutdown(nil)
					return deepEqual(order, { "A:high", "B:high", "A:low", "B:low" })
				end)
			end,
		},
		{
			Name = "AddProcessorCallback: disconnect and exception resilience",
			Description = "Disconnect removes target; throwing callback does not block others.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: disconnect and exception behavior for processor callbacks.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("evt7", -1)
					q:SetLifecycleAutomation(false)
					assert(q:Init(nil))
					local hits = {}
					local disc = q:AddProcessorCallback(function(v) table.insert(hits, "X:" .. v) end)
					q:AddProcessorCallback(function() error("boom2") end)
					disc(); disc()
					q:AddProcessorCallback(function(v) table.insert(hits, "Y:" .. v) end)
					q:AddToProcessorQueue("Z", 3, nil)
					drainQueue(q)
					q:Shutdown(nil)
					return deepEqual(hits, { "Y:Z" })
				end)
			end,
		},

		{
			Name = "OnRoleChanged: centralized transitions MainServer <-> NonProcessorServer",
			Description = "Register before Init; expect role change to MainServer on UpdateSession and back after ReleaseLock.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: role changes on centralized queue with manual update and release.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("evt8")
					q:SetLifecycleAutomation(false)
					local roles = {}
					q:OnRoleChanged(function(role) table.insert(roles, role) end)
					assert(q:Init(nil))
					assert(q:UpdateSession(nil)) -- should become MainServer
					q:ReleaseLock(true, nil) -- back to NonProcessorServer
					-- Allow callbacks to run
					task.wait()
					q:Shutdown(nil)
					-- Expect at least these transitions in order
					return roles[1] == "MainServer" and roles[#roles] == "NonProcessorServer"
				end)
			end,
		},
		{
			Name = "OnRoleChanged: distributed becomes ProcessorServer on Init (NO_LIMIT)",
			Description = "With NO_LIMIT, server becomes ProcessorServer at Init; toggling CanBeProcessor(false) transitions to NonProcessorServer.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: processor role acquisition and revocation notifications.
				return withAxon(function(Axon)
					local q = Axon.CreateDistributedQueue("evt9", -1)
					q:SetLifecycleAutomation(false)
					local roles = {}
					q:OnRoleChanged(function(role) table.insert(roles, role) end)
					assert(q:Init(nil)) -- becomes ProcessorServer
					q:SetCanBeProcessor(false)
					-- UpdateSession not necessary to drop local role, ReleaseLock called by SetCanBeProcessor(false)
					task.wait()
					q:Shutdown(nil)
					return roles[1] == "ProcessorServer" and roles[#roles] == "NonProcessorServer"
				end)
			end,
		},
		{
			Name = "OnRoleChanged: rejects non-function",
			Description = "OnRoleChanged enforces function type; assert exact error message.",
			ShouldRun = true,
			Input = { 5 },
			Expected = true,
			Function = function(v: any)
				-- Covers: argument validation error path.
				return withAxon(function(Axon)
					local q = Axon.CreateCentralizedQueue("evt10")
					return expectErrorContains(function()
						(q :: any):OnRoleChanged(v)
					end, "OnRoleChanged callback must be a function.")
				end)
			end,
		},

		{
			Name = "SubscribeToCustomMessages: round-trip within same instanceId",
			Description = "Subscriber receives custom message published by another clone of same instanceId.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: cross-clone messaging on same instance using MessagingService topics.
				local mod = findAxonModule()
				local cloneA = mod:Clone()
				local cloneB = mod:Clone()
				local AxonA = require(cloneA)
				local AxonB = require(cloneB)
				local qA = AxonA.CreateCentralizedQueue("msgA")
				local qB = AxonB.CreateCentralizedQueue("msgA")
				qA:SetLifecycleAutomation(false)
				qB:SetLifecycleAutomation(false)
				assert(qA:Init(nil))
				assert(qB:Init(nil))
				local received
				qA:SubscribeToCustomMessages(function(msg: { any }) received = msg end)
				assert(qB:PublishCustomMessage({ kind = "ping", n = 1 }, nil))
				-- Allow for message delivery
				local t0 = os.clock()
				while not received and os.clock() - t0 < 3 do task.wait(0.1) end
				qA:Shutdown(nil)
				qB:Shutdown(nil)
				pcall(function() AxonA.BindToClose() end)
				pcall(function() AxonB.BindToClose() end)
				return received ~= nil and received.kind == "ping" and received.n == 1
			end,
		},
		{
			Name = "SubscribeToCustomMessages: different instanceId not received",
			Description = "Messages published to other instanceId must not reach this subscriber.",
			ShouldRun = true,
			Input = {},
			Expected = true,
			Function = function()
				-- Covers: topic scoping by InstanceId prevents cross-instance delivery.
				local mod = findAxonModule()
				local cloneA = mod:Clone()
				local cloneB = mod:Clone()
				local AxonA = require(cloneA)
				local AxonB = require(cloneB)
				local qA = AxonA.CreateCentralizedQueue("msgIsoA")
				local qB = AxonB.CreateCentralizedQueue("msgIsoB") -- different instance
				qA:SetLifecycleAutomation(false)
				qB:SetLifecycleAutomation(false)
				assert(qA:Init(nil))
				assert(qB:Init(nil))
				local received = false
				qA:SubscribeToCustomMessages(function() received = true end)
				assert(qB:PublishCustomMessage({ hello = true }, nil))
				local t0 = os.clock()
				while not received and os.clock() - t0 < 2 do task.wait(0.1) end
				qA:Shutdown(nil)
				qB:Shutdown(nil)
				pcall(function() AxonA.BindToClose() end)
				pcall(function() AxonB.BindToClose() end)
				return received == false
			end,
		},
	},
}

return UnitTest
