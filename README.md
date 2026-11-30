# Axon

A distributed job orchestration framework for Roblox, designed to coordinate workloads across independent game servers while minimizing contention on shared resources.

Axon provides centralized and distributed job queues, lease-based leader election, dynamic worker allocation, fault recovery, and request-response communication through a configurable, typed Luau API.

## Motivation

Roblox experiences operate across multiple independent server instances that often need to coordinate operations involving globally shared resources. Allowing every server to perform these operations independently can introduce unnecessary API requests, resource contention, duplicated work, and coordination complexity.

Axon addresses these challenges by providing a coordination layer built on Roblox's MemoryStore and MessagingService APIs.

Rather than requiring each server to independently manage global operations, Axon allows workloads to be centralized on an elected server or distributed across a configurable pool of processors.

The framework is designed around four principles:

- **Reliability:** Recover from server failures and transient API errors.
- **Efficiency:** Reduce unnecessary polling, contention, and API consumption.
- **Flexibility:** Support different workloads through configurable processing strategies and isolated queue instances.
- **Simplicity:** Abstract distributed coordination behind a small, typed API.

```mermaid
flowchart TD
    A[Job Producers] --> B[Primary Queue]
    A --> C[Processor Queue]

    D[MemoryStore Coordination] --> E[Leader Election]
    D --> F[Processor Allocation]

    E --> G[Main Server]
    F --> H[Processor Pool]

    B --> G
    C --> H

    G <-.-> I[MessagingService]
    H <-.-> I
```

## Features

### Distributed Coordination

- Lease-based main-server election
- Dynamic processor allocation and candidacy priorities
- Automatic role transitions and server recovery
- Server discovery and active server tracking
- Graceful shutdown and lock release

### Job Processing

- Centralized and distributed job queues
- At-least-once processing semantics
- Configurable item expiration and invisibility timeouts
- Priority-based scheduling
- Configurable batching, polling, and read limits
- Exponential backoff and retryable error classification

### Communication

- Cross-server request-response invocation
- Custom message publishing and subscriptions
- Role change notifications

### Developer Experience

- Independent queue instances with workload isolation
- Configurable lifecycle automation
- Typed Luau interfaces
- Extensible logging and configuration
- Small public API surface

## Processing Semantics

### At-Least-Once Processing

Axon uses queue invisibility timeouts to temporarily prevent other workers from retrieving jobs that are currently being processed.

If a worker fails before acknowledging a job, the job may become visible again and be processed by another worker. Consequently, duplicate execution is possible.

Job handlers should therefore be designed to be idempotent whenever possible. Applications requiring exactly-once effects should implement appropriate deduplication or transactional safeguards.

### Ordering

Processing order depends on queue priorities, worker concurrency, batching, and retry behavior. Distributed processing does not inherently guarantee that jobs complete in submission order.

Applications requiring strict ordering should restrict concurrency and implement ordering constraints appropriate to their workload.

### Failure Recovery

Axon uses expiring session locks and distributed role coordination to recover from unavailable servers. Recovery behavior depends on lease expiration, polling configuration, and the availability of the underlying Roblox services.

### Operational Constraints

Axon operates within the quotas, availability constraints, and storage limits of Roblox's infrastructure services. Queue expiration, retry limits, and workload configuration should be selected according to application requirements.

## Design Philosophy

Axon is designed to provide reusable coordination primitives rather than impose a fixed application architecture.

### Configurability over Specialization

Different workloads have different requirements for latency, throughput, concurrency, and reliability. Axon exposes configuration for processor allocation, polling intervals, batching, retries, and lifecycle management so developers can adapt processing behavior to their applications.

### Resource-Aware Processing

Roblox infrastructure APIs impose operational constraints on distributed workloads. Axon uses configurable batching and conditional polling to reduce unnecessary API consumption. Queues are only processed when corresponding handlers are registered.

### Separation of Responsibilities

Centralized processing, distributed execution, server coordination, and cross-server communication are exposed through a unified interface while retaining distinct responsibilities.

### Composability and Isolation

Independent queue instances allow multiple application subsystems to use Axon without sharing the same logical workload or configuration.

## Observability

Axon supports workload statistics using T-Digest, a streaming data structure for approximate quantile estimation.

Rather than retaining every individual observation, T-Digest maintains a compact statistical representation that enables approximate percentile calculations with reduced memory requirements.

This provides a foundation for monitoring workload characteristics and evaluating the effects of different processing configurations.
