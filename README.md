# Axon

A server-side job orchestration framework for Roblox, written in Luau. Axon coordinates workloads across independent game servers using MemoryStoreService and MessagingService, providing lease-based leader election, centralized and distributed queues, dynamic worker allocation, and cross-server request/response communication.

## Motivation

Roblox experiences often need to coordinate operations on globally shared resources, such as leaderboards, matchmaking state, or shared data. Having every server perform these operations independently can increase API consumption, contention, and coordination complexity.

Axon provides reusable primitives for centralizing coordination and distributing work across existing game servers. Rather than imposing a particular application architecture, it allows developers to configure processing behavior around their workloads and the constraints of Roblox's infrastructure.

## Features

- **Coordination:** lease-based main-server election, server role transitions, dynamic processor allocation, candidacy priorities, and active server tracking.
- **Job processing:** centralized and distributed queues, priority-based retrieval, configurable batching, polling intervals, read limits, and item expiration.
- **Resilience:** expiring session locks, server replacement, queue invisibility, configurable retries and exponential backoff for supported API operations, and graceful shutdown.
- **Communication:** cross-server request/response invocation, custom messages, and role-change notifications.
- **Developer experience:** typed Luau interfaces, isolated queue instances, configurable lifecycle management, and logging callbacks.

## Architecture

Axon separates coordination from job execution. Each participating server initializes a queue instance with a shared instance ID. Servers can submit jobs regardless of their processing role.

```mermaid
flowchart TD
    A[Participating Roblox servers] -->|Submit jobs| B[Primary queue]
    A -->|Submit jobs| C[Processor queue]
    subgraph MS[MemoryStoreService]
        B
        C
        D[Session leases and processor state]
    end
    D -.->|Leader election| E[Main server]
    D -.->|Worker allocation| F[Processor pool]
    B --> E
    C --> F
    E <-.-> G[MessagingService]
    F <-.-> G
    A <-.-> G
```

The diagram represents logical roles, not dedicated machines. The main server can also participate in distributed processing.

### Queue models

| Queue type | Processing model | Typical use |
| --- | --- | --- |
| `CentralizedQueue` | Primary jobs handled by an elected main server | Shared-resource coordination, aggregation, global state updates |
| `DistributedQueue` | Primary jobs handled by the main server; processor jobs handled by a configurable pool | Parallel workloads, background processing, shared work distribution |

### Coordination and lifecycle

MemoryStore holds temporary coordination state, including session locks and processor information. MessagingService supports coordination messages, role transitions, and processing hints. Expiring leases allow another eligible server to take over when a previous server becomes unavailable.

Distributed queues support configurable processor limits, eligibility, and candidacy priorities. Processor allocation can be adjusted at runtime.

Distinct instance IDs isolate logical queue systems, allowing separate application subsystems to use Axon without sharing the same queue state.

## Installation

Axon runs on Roblox servers. Publish your experience before using live infrastructure services. For Studio testing, enable **Game Settings → Security → Enable Studio Access to API Services** where required. Prefer a separate test experience when experimenting with shared state.

### Wally

Add Axon to the server dependencies in `wally.toml`:

```toml
[server-dependencies]
Axon = "akari-yn/axon@0.4.0"
```

Run `wally install` and sync the generated server packages into your experience (for example, using Rojo). The examples below assume Axon is available at `ServerStorage.Packages.Axon`; adjust the require path to match your project mapping.

### Manual installation

Import the module from `src/` into your experience under a server-only container such as `ServerStorage`, then require it from a server script.

## Quick start

Run the following setup on participating servers. Use the same instance ID across servers that should share work. Register handlers before initializing the queue.

```lua
local ServerStorage = game:GetService("ServerStorage")
local Axon = require(ServerStorage.Packages.Axon)

-- Configure a distributed queue with up to four processors.
local queue = Axon.CreateDistributedQueue("leaderboard-jobs", 4)

queue:AddPrimaryCallback(function(job)
    print("Centralized job:", job.kind)
    -- Coordinate a shared operation here.
end)

queue:AddProcessorCallback(function(job)
    print("Processor job:", job.kind, job.userId)
    -- Perform independent background work here.
end)

queue:Init()

-- Submit jobs in response to application events, as needed.
local submitted = queue:AddToProcessorQueue({
    kind = "RefreshPlayerSummary",
    userId = 123,
})

if not submitted then
    warn("Unable to enqueue processor job")
end

queue:AddToPrimaryQueue({ kind = "RefreshGlobalSummary" })
```

The sample submissions execute whenever the script runs. In production, submit jobs from the application events that actually require them rather than unconditionally on every server startup.

For workloads that need only centralized execution, use `Axon.CreateCentralizedQueue(instanceId)` with a primary callback instead.

## Configuration and advanced usage

### Retries

Override retry behavior for an individual operation or configure the module-wide retryable error list.

```lua
local retry = {
    MaxAttempts = 5,
    RetryInterval = 0.5,
    ExponentialBackoff = 2,
    RetryableNetworkErrors = { "RequestsOverLimit", "Timeout" },
}

queue:AddToProcessorQueue({ kind = "Import" }, 0, nil, retry)

Axon.SetRetryableErrors({ "RequestsOverLimit", "Timeout", "InternalError" })
```

The error strings above are illustrative; configure them to match the errors your workload encounters. API retries are not a substitute for application-level retry handling when a job handler itself fails.

### Throughput and batching

```lua
queue:SetReadCount(100)
queue:SetMaxReadPerInterval(-1) -- no per-interval cap
queue:SetBatchEnabled(true)
queue:SetBatchWaitTime(2)
queue:SetPollInterval(31)
```

Batching trades some latency for fewer individual reads. Poll intervals, batch wait times, and read limits allow applications to balance responsiveness against service quotas. Axon's automatic processing loop skips queues without registered callback or invocation handlers, reducing unnecessary polling.

### Worker allocation

```lua
queue:UpdateMaxQueueProcessor(8)
queue:SetCanBeProcessor(true)
queue:SetProcessorCandidacyPriority(10)

queue:OnRoleChanged(function(role)
    print("Axon role:", role)
end)
```

Higher candidacy priority values allow developers to influence processor selection. Role notifications expose `MainServer`, `ProcessorServer`, and `NonProcessorServer` transitions.

### Request/response invocation

In addition to fire-and-forget callbacks, Axon supports invoking handlers on another server and waiting for a result. Configure handlers on participating servers, preferably before initialization:

```lua
queue.OnMainInvoke = function(request)
    return { action = request.action, accepted = true }
end

queue.OnProcessorInvoke = function(request)
    return { userId = request.userId, processed = true }
end
```

After initialization, invoke the corresponding role:

```lua
local ok, result = queue:InvokeMain({ action = "Refresh" })
if ok then
    print(result)
else
    warn("Invocation failed:", result)
end

local success, output = queue:InvokeProcessor({ userId = 123 })
if success then
    print(output)
end
```

Invocation may yield while waiting for a response and can fail or time out. A timeout does not necessarily mean the remote operation did not execute; callers should account for ambiguous outcomes before retrying side-effecting operations.

## Processing semantics and limitations

Axon is a coordination framework built on temporary Roblox infrastructure, not a durable transactional job scheduler.

- **Queue visibility:** MemoryStore temporarily hides retrieved items. Items not successfully removed may become visible again, so applications should account for redelivery and potential duplicate effects.
- **Job completion:** In the implementation where queue entries are removed before callbacks execute, successful removal does not guarantee successful handler completion. A server failure after removal can lose unfinished work. Applications needing durable completion should maintain their own job state and recovery mechanism.
- **Ordering:** Priorities, batching, concurrent workers, visibility timeouts, and callback scheduling affect execution order. Increasing the poll interval alone does not guarantee strict FIFO completion.
- **Coordination:** Lease expiration enables recovery, but does not provide instantaneous failover or transactional exclusivity over application side effects. Use application-level safeguards for operations that must remain safe across role changes.
- **Expiration and quotas:** Items and coordination state are temporary. Service outages, request quotas, item expiration, and exhausted retries can prevent work from being processed.

Design handlers to be idempotent where practical. Do not assume exactly-once execution, permanent persistence, or guaranteed completion of every submitted job. For critical workflows, use durable application state, deduplication, and reconciliation as appropriate.

## Design decisions

**Configurable primitives over fixed workflows.** Centralized and distributed processing share a common interface, while workload-specific choices such as worker count, polling, batching, and retry behavior remain configurable.

**Resource-aware processing.** Roblox infrastructure requests have operational costs and quotas. Conditional polling, batching, and processing hints help balance latency and request consumption without requiring every server to repeatedly perform the same global operation.

**Separation of responsibilities.** Leader election, worker allocation, job dispatch, and request/response communication are distinct responsibilities behind a unified interface. Application code can focus on its handlers rather than implementing cross-server coordination repeatedly.

**Isolation through composition.** Instance-scoped queues let developers compose multiple independent systems within the same experience.

## API reference

The following is a concise reference for the core API. See `src/` for Luau type definitions and implementation details.

### Module

| API | Purpose |
| --- | --- |
| `CreateCentralizedQueue(instanceId?)` | Create a centralized queue |
| `CreateDistributedQueue(instanceId?, defaultMaxQueueProcessor?)` | Create a distributed queue |
| `SetServerId(serverId)` | Override server identity |
| `SetRetryableErrors(errors)` | Configure default retryable errors |
| `SetLogSuppression(level, suppress?)` | Configure log suppression |
| `AddLogCallback(cb)` | Register a logging callback |
| `BindToClose()` | Perform module shutdown cleanup |

### Shared queue API

| API | Purpose |
| --- | --- |
| `AddPrimaryCallback(fn)` | Register a primary job handler |
| `OnMainInvoke` | Assign a primary invocation handler |
| `AddToPrimaryQueue(value, priority?, expirationTime?, retryConfig?)` | Enqueue a primary job |
| `InvokeMain(value, priority?, expirationTime?, retryConfig?)` | Invoke the main server; returns success and result |
| `GetQueueSize()` | Inspect queue size |
| `ProcessQueue(retryConfig?)` | Trigger processing |
| `IsMainServer()` / `GetMainServerId()` | Inspect the main-server role |
| `GetActiveServerCount(useCache?, retryConfig?)` | Query active server count |
| `ReleaseLock(immediateRelease?, retryConfig?)` | Release coordination lock |
| `SetReadCount(n)` / `SetMaxReadPerInterval(n)` | Configure read limits |
| `SetPollInterval(seconds)` | Configure polling |
| `SetBatchEnabled(enabled)` / `SetBatchWaitTime(seconds)` | Configure batching |
| `SetItemExpirationTime(seconds)` | Configure default item lifetime |
| `SetCanBeMainServer(enabled)` | Configure main-server eligibility |
| `SetLifecycleAutomation(enabled)` | Configure automatic lifecycle management |
| `SetAutomaticShutdown(enabled)` | Configure automatic shutdown |
| `SubscribeToCustomMessages(cb)` | Subscribe to custom messages |
| `PublishCustomMessage(message, retryConfig?)` | Publish a custom message |
| `UpdateSession(retryConfig?)` | Update session coordination state |
| `OnRoleChanged(cb)` | Subscribe to role changes |
| `Init(retryConfig?)` / `Shutdown(retryConfig?)` | Initialize or shut down the queue |

### Distributed queue API

| API | Purpose |
| --- | --- |
| `AddProcessorCallback(fn)` | Register a processor job handler |
| `OnProcessorInvoke` | Assign a processor invocation handler |
| `AddToProcessorQueue(value, priority?, expirationTime?, retryConfig?)` | Enqueue a processor job |
| `InvokeProcessor(value, priority?, expirationTime?, retryConfig?)` | Invoke a processor; returns success and result |
| `UpdateProcessorDistribution()` | Request processor redistribution |
| `IsActiveProcessor()` | Inspect local processor role |
| `GetActiveProcessorCount()` | Query active processor count |
| `GetActiveProcessorList(count?, allOrNothing?)` | Query active processor identities |
| `UpdateMaxQueueProcessor(concurrency)` | Change processor limit |
| `SetCanBeProcessor(enabled)` | Configure processor eligibility |
| `SetProcessorCandidacyPriority(priority)` | Configure candidacy priority |

## Repository and testing

- [`src/`](src/) — library implementation and Luau types.
- [`tests/`](tests/) — test code.
- [`LICENSE`](LICENSE) — MIT license.

When modifying coordination or processing behavior, consider testing concurrent lease acquisition, server replacement, processor limits, role transitions, retry exhaustion, queue expiration, and duplicate delivery. Multi-server integration testing is particularly important for behaviors that depend on live Roblox infrastructure.

## Contributing

Issues and pull requests are welcome. Keep changes focused, preserve the typed API where possible, and include relevant tests and documentation for behavior changes.

## License

Axon is released under the [MIT License](LICENSE).
