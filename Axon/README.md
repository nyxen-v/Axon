# Axon

A fast, server-side job orchestration framework for Roblox. Axon coordinates work across servers using MemoryStore and MessagingService, elects a main server for centralized tasks, and fans out parallel work to distributed processors with at-least-once delivery, retries, and invisibility semantics.


## 🚀 Introduction

Axon helps you structure background work on Roblox servers:

- Elect a single “main” server to coordinate centralized tasks.
- Scale out parallel processing across multiple servers (“processors”).
- Dispatch jobs reliably with retry and invisibility (at-least-once) guarantees.
- Keep queues isolated per "instance id" so multiple systems don’t interfere.

If you’re building leaderboards, matchmaking, shard coordination, webhooks, or any workload that benefits from queueing and cross-server processing, Axon provides the primitives you need with sensible defaults.


## ✨ Features

- Centralized and distributed queues in one library
- Main-server election via MemoryStore locks
- At-least-once processing with invisibility timeouts
- Retries with exponential backoff and configurable retryable errors
- Priority queues and batching
- Request/response style Invoke for returning results to callers
- Server rally and active server counting
- Graceful shutdown and lock release
- Per-instance isolation (multiple independent queue systems)
- Luau types, small API surface

Note: The internal update thread only processes queues when at least one handler is registered for that queue (a callback or an invoke function). This avoids unnecessary polling when nothing would consume items.


## 📦 Installation

Prerequisites:

- Your place must be published to use DataStore/MemoryStore/MessagingService.
- In Studio, enable Game Settings > Security > “Enable Studio Access to API Services”.

Choose one of the following:

1. Wally (recommended)

- Add a dependency to your `wally.toml` (replace the package and version with the published values for Axon):

```toml
[dependencies]
Axon = "owner/axon@^0.3.1"
```

- Run Wally to install, then sync to Roblox (e.g., with Rojo). Require from `ReplicatedStorage.Packages.Axon`.

1. Source include

- Vendor the `src` folder into your game (e.g., as `ReplicatedStorage/Packages/Axon`).
- Require it with `require(ReplicatedStorage.Packages.Axon)`.


## ⚡ Quick Start Example

A minimal distributed queue with a worker and a dispatcher.

```lua
-- ServerScriptService/Example.server.lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Axon = require(ReplicatedStorage.Packages.Axon) -- adjust path if needed

-- Create a distributed queue for your system (instanceId can isolate multiple systems)
local queue = Axon.CreateDistributedQueue("global", 4) -- up to 4 concurrent processors, main server included

-- Register a worker (processor callback)
queue:AddProcessorCallback(function(job)
	print("[Worker] Processing job:", job.kind, job.payload)
	-- do work ...
end)

-- Optionally, a primary (main server) callback for centralized tasks
queue:AddPrimaryCallback(function(job)
	print("[Main] Centralized task:", job.kind)
end)

-- Start Axon for this queue
queue:Init()

-- Dispatch a few jobs to processor workers
for i = 1, 3 do
	queue:AddToProcessorQueue({ kind = "Email", payload = { id = i } })
end

-- Or dispatch a centralized job to the main server
queue:AddToPrimaryQueue({ kind = "Rebalance" })
```


## 🧠 Advanced Usage

### Configure retries

Control retry attempts, backoff, and what errors qualify as retryable.

```lua
local retry = {
	MaxAttempts = 5,
	RetryInterval = 0.5, -- seconds
	ExponentialBackoff = 2,
	RetryableNetworkErrors = { "RequestsOverLimit", "Timeout" },
}

-- Per-call override
queue:AddToProcessorQueue({ kind = "Import" }, 0, nil, retry)

-- Module-wide override
Axon.SetRetryableErrors({ "RequestsOverLimit", "Timeout", "InternalError" })
```

### Invisibility and ordering

Axon uses an invisibility timeout internally to prevent double-processing while a worker handles an item. If you need strict FIFO processing from a single reader, set a poll interval larger than the invisibility timeout so an item won’t reappear early.

```lua
queue:SetPollInterval(31) -- seconds; larger than the invisibility window
```

### Distributed processing controls

Tune throughput, batching, and processor availability.

```lua
-- Adjust read/batch behavior
queue:SetReadCount(100)            -- items per pull
queue:SetMaxReadPerInterval(-1)    -- no per-interval cap
queue:SetBatchEnabled(true)
queue:SetBatchWaitTime(2)

-- Control who can process and how many
queue:UpdateMaxQueueProcessor(8)   -- change max concurrent processors (if not -1 by default)
queue:SetCanBeProcessor(true)      -- opt in/out of processing on this server
queue:SetProcessorCandidacyPriority(10) -- higher numbers = higher priority

-- Role change notifications
queue:OnRoleChanged(function(role)
	print("[Axon] Role changed:", role) -- "MainServer" | "ProcessorServer" | "NonProcessorServer"
end)
```

### Request/response with Invoke

Send a job and get a result back from the handler on the target role.

```lua
-- Invoke the main server and wait for a result
local ok, result = queue:InvokeMain({ action = "Reindex" })
if ok then
	print("Main returned:", result)
else
	warn("InvokeMain failed:", result)
end

-- Invoke a processor
local ok2, out = queue:InvokeProcessor({ userId = 123 })
```


## 📚 API Reference (brief)

Module (constructor):

- `CreateCentralizedQueue(instanceId?: string): CentralizedQueue`
- `CreateDistributedQueue(instanceId?: string, defaultMaxQueueProcessor?: number): DistributedQueue`
- `SetServerId(serverId: string)`
- `SetRetryableErrors(errors: { string })`
- `SetLogSuppression(level: 1..5, suppress?: boolean)`
- `AddLogCallback(cb: (message: string, severity: number) -> ())`
- `BindToClose()`

BaseQueue (shared):

- `AddPrimaryCallback(fn)` — run jobs on the main server
- `AddToPrimaryQueue(value, priority?, expirationTime?, retryConfig?)`
- `InvokeMain(value, priority?, expirationTime?, retryConfig?) -> (boolean, any)`
- `GetQueueSize()`
- `ProcessQueue(retryConfig?)`
- `IsMainServer()` / `GetMainServerId()`
- `GetActiveServerCount(useCache?, retryConfig?)`
- `ReleaseLock(immediateRelease?, retryConfig?)`
- `SetReadCount(n)` / `SetMaxReadPerInterval(n)`
- `SetPollInterval(seconds)`
- `SetBatchEnabled(boolean)` / `SetBatchWaitTime(seconds)`
- `SetItemExpirationTime(seconds)`
- `SetCanBeMainServer(boolean)`
- `SetLifecycleAutomation(boolean)` / `SetAutomaticShutdown(boolean)`
- `SubscribeToCustomMessages(cb)` / `PublishCustomMessage(message, retryConfig?)`
- `UpdateSession(retryConfig?)`
- `Shutdown(retryConfig?)`
- `OnRoleChanged(cb)`
- `Init(retryConfig?)`

DistributedQueue (adds):

- `AddToProcessorQueue(value, priority?, expirationTime?, retryConfig?)`
- `AddProcessorCallback(fn)`
- `InvokeProcessor(value, priority?, expirationTime?, retryConfig?) -> (boolean, any)`
- `UpdateProcessorDistribution()`
- `IsActiveProcessor()`
- `GetActiveProcessorCount()` / `GetActiveProcessorList(count?, allOrNothing?)`
- `UpdateMaxQueueProcessor(concurrency)`
- `SetCanBeProcessor(boolean)`
- `SetProcessorCandidacyPriority(priority)`


## 🤝 Contributing

- Issues and pull requests are welcome.
- Prefer small, focused changes with clear motivation.
- Keep code Luau-typed and run linters (e.g., Selene) if configured (`selene.toml`).
- Add/adjust tests under `tests/` when changing behavior.
- Please describe any API changes in the PR and update this README where relevant.


## 📄 License

TBD — add your license file (e.g., MIT) and update this section to reference `LICENSE`.

---
Questions or ideas? Open an issue or start a discussion — feedback is appreciated.
