--!strict

--[[
	Axon
	---------------------------------------------
	Author: @akari_yn
	Date: 2026-04-18 (Last Updated)
	Version: 0.4.0
 
	Description:
	Axon is a MemoryStore/MessagingService–backed job orchestration library for Roblox servers. It elects a single
	main server for centralized work and coordinates distributed processors for parallel work. Queues are instance-scoped
	and resilient with retry and invisibility (at-least-once) semantics.

	Important Notes:
	- Uses MemoryStoreService (locks, queues) and MessagingService (failover, hints, coordination). Ensure quotas fit your workload.
	- Processing order is only guaranteed if PollInterval is higher than INVISIBILITY_TIMEOUT (true by default); otherwise items may be processed out of order.
	- Distinct instanceId values create isolated queue systems; instances do not see or interfere with each other.
	- INVISIBILITY_TIMEOUT and retry bounds are tuned to prevent duplicate processing.
	- If JobId is empty (e.g., Studio), a GUID is used for the server id unless set manually.
]]

--// Types \\--

type userdata = typeof(newproxy(true))
type unixTimestamp = number -- Represents a Unix timestamp in seconds.

-- A function that processes a value from the queue.
type Callback<T...> = (T...) -> ()
-- A list of callback functions.
type Callbacks<T...> = { Callback<T...> }

-- A function that disconnects a callback or releases a lock.
type DisconnectFunction = () -> ()

type BaseMessage = {
	-- Action: string, -- The type of action this message represents.
	InstanceId: string, -- The unique identifier for the queue instance.
}

type ServerReleasedMessage = BaseMessage & {
	Action: "ServerReleased",
	LastServerId: string, -- The JobId of the server that released its lock.
}

type CreateProcessorMessage = BaseMessage & {
	Action: "CreateProcessor",
	ServerId: string, -- The JobId of the server that is now a processor.
}

type RallyServerCountMessage = BaseMessage & {
	Action: "RallyServerCount",
	FromMainServer: boolean, -- Indicates if this message is from the main server.
}

type UpdateServerCountMessage = BaseMessage & {
	Action: "UpdateServerCount",
	ServerCount: number, -- The current number of active servers.
}

type UpdateMaxQueueProcessorMessage = BaseMessage & {
	Action: "UpdateMaxQueueProcessor",
	MaxQueueProcessor: number, -- The new maximum number of processors for the queue.
}

type EvictProcessorMessage = BaseMessage & {
	Action: "EvictProcessor",
	-- Processors: { string }, -- A list of JobIds for the processors to be evicted.
}

type ProcessHintMessage = BaseMessage & {
	Action: "ProcessHint",
	-- Which queue to hint: Primary (main queue) or Processor (distributed processor queue)
	Queue: "Primary" | "Processor",
}

type CustomMessage<T> = BaseMessage & {
	Action: "Custom",
	Data: T, -- Custom data to be sent with the message.
}

type MessageData =
	| ServerReleasedMessage
	| CreateProcessorMessage
	| RallyServerCountMessage
	| UpdateServerCountMessage
	| UpdateMaxQueueProcessorMessage
	| EvictProcessorMessage
	| ProcessHintMessage
	| CustomMessage<any>

type Message = {
	Data: MessageData,
	Sent: unixTimestamp,
}

type EncodedMessageData = buffer

type EncodedMessage = {
	Data: EncodedMessageData,
	Sent: unixTimestamp,
}

type MainLockInfo = {
	[number]: string | number,
	-- [1] = mainServerJobId (string) -- The JobId of the main server.
	-- [2] = maxQueueProcessor (number) -- The maximum number of processors for the queue.
}

type SortedMapItem = {
	key: string,
	sortKey: (string | number)?,
	value: any,
}

type RetryConfig = {
	MaxAttempts: number?, -- The maximum number of retry attempts.
	RetryInterval: number?, -- The initial wait time (in seconds) before the first retry.
	ExponentialBackoff: number?, -- The multiplier for increasing the wait time between retries.
	RetryableNetworkErrors: { string }?, -- A list of error substrings that should trigger a retry.
}

--// BaseQueue Types

-- Base properties shared by all queue types.
type BaseProperties = {
	-- A unique identifier for this queue instance.
	-- Useful for distinguishing between multiple queues of the same type.
	read InstanceId: string,

	-- The name of the queue class
	read ClassName: string,

	-- Number of items to read in a single API call to the queue backend.
	-- Controls batch size during each polling cycle.
	read ReadCount: number,

	-- Maximum total number of items that can be read during one PollInterval.
	-- Prevents overloading the system in high-traffic scenarios.
	read MaxReadPerInterval: number,

	-- The interval (in seconds) between each polling operation to fetch new queue items.
	-- Determines how frequently the queue is checked for new items.
	read PollInterval: number,

	-- Whether batching is enabled for queue item processing.
	-- If true, the queue will wait for a batch of items before invoking callbacks.
	read BatchEnabled: boolean,

	-- The maximum time (in seconds) to wait for enough items to form a batch before processing.
	-- Helps reduce the number of API calls during low throughput periods.
	read BatchWaitTime: number,

	-- The lifespan (in seconds) of an item in the queue.
	-- Items exceeding this duration without being processed are discarded.
	read ItemExpirationTime: number,

	-- Whether this server is eligible to become the main server.
	read CanBeMainServer: boolean,

	-- Whether the queue should automatically manage its lifecycle (e.g., start processing threads).
	read AutomateLifecycle: boolean,

	-- Whether the queue should automatically shut down when the server is closing.
	read AutomaticShutdown: boolean,

	-- Whether the object has been destroyed.
	read IsDestroyed: boolean,

	OnMainInvoke: ((any) -> any)?,
}

type InternalBaseProperties = {
	[number]: any, -- Used to store internal properties in a table.

	InstanceId: string,
	ClassName: string,
	ReadCount: number,
	MaxReadPerInterval: number,
	PollInterval: number,
	BatchEnabled: boolean,
	AllowPartialBatchResult: boolean,
	BatchWaitTime: number,
	ItemExpirationTime: number,
	CanBeMainServer: boolean,
	AutomateLifecycle: boolean,
	AutomaticShutdown: boolean,
	IsDestroyed: boolean,

	OnMainInvoke: ((any) -> any)?,
}

-- The base interface for all queue objects.
type BaseQueue<self> = {
	-- Registers a callback to execute when an item from this queue is processed.
	-- @param callback The function to execute for each processed item.
	-- @returns A 'disconnect' function that, when called, removes the callback.
	read AddPrimaryCallback: (self: self, callback: (value: any) -> ()) -> DisconnectFunction,

	-- Queues a value to be processed by MainServer with an optional priority.
	-- @param value The value to add to the queue. Must be JSON-serializable.
	-- @param priority A number representing the item's priority. Higher numbers are processed first.
	-- @param expirationTime The time (in seconds) after which the item will expire if not processed.
	-- @yield
	-- @returns `true` if the item was successfully queued, `false` otherwise.
	read AddToPrimaryQueue: (
		self: self,
		value: any,
		priority: number?,
		expirationTime: number?,
		retryConfig: RetryConfig?
	) -> boolean,

	-- Queues a value to be processed by MainServer with an optional priority.
	-- The return value from the callback will be returned to the caller.
	-- @param value The value to add to the queue. Must be JSON-serializable.
	-- @param priority A number representing the item's priority. Higher numbers are processed first.
	-- @param expirationTime The time (in seconds) after which the item will expire if not processed.
	-- @param retryConfig Optional retry configuration overriding module defaults for this call.
	-- @yield
	-- @returns (success, result) where result is the handler's return value or an error string (e.g. "Timeout").
	read InvokeMain: (self: self, value: any, priority: number?, expirationTime: number?, retryConfig: RetryConfig?) -> (boolean, any),

	-- Retrieves the current number of tasks inside the queue.
	-- @returns The number of tasks currently present in the queue, or false on failure.
	read GetQueueSize: (self: self) -> number | false,

	-- The core processing method for the server.
	-- Dequeues and processes items from the queue until it's empty
	-- or a processing limit for a single cycle is reached.
	-- This is intended to be called repeatedly by the server's main loop.
	-- @yield
	-- @returns `true` if items were successfully processed, `false` otherwise.
	read ProcessQueue: (self: self, retryConfig: RetryConfig?) -> boolean,

	-- Checks if this server is currently the main server for the queue.
	-- In a DistributedQueue, the main server is a special processor responsible for managing other processors.
	-- @returns `true` if the current server instance holds the main server lock for this queue, `false` otherwise.
	read IsMainServer: (self: self) -> boolean,

	-- Retrieves the JobId of the server currently designated as the main server.
	-- @returns The JobId of the main server, or `nil` if no main server is elected.
	read GetMainServerId: (self: self) -> string?,

	-- Retrieves a conservative (minimum) estimate of active servers.
	-- Only servers that responded within the last heartbeat window are counted.
	-- @yield
	-- @return number? Minimum number of active servers if successful, `false` otherwise.
	read GetActiveServerCount: (self: self, useCache: boolean?, retryConfig: RetryConfig?) -> number | false,

	-- Voluntarily relinquishes the main server or processor role, allowing another server to take over.
	-- This should be called during graceful shutdown.
	-- @yield if immediateRelease is true or nil.
	-- @param immediateRelease:
	--   `true` = immediately removes the lock from MemoryStore, stopping processing at once.
	--   `false` = stops processing immediately, but the lock key is left to expire naturally.
	read ReleaseLock: (self: self, immediateRelease: boolean?, retryConfig: RetryConfig?) -> (),

	-- Sets the maximum number of items to read from the queue in a single API call.
	-- @param readCount The number of items to read. Must be between 1 and 100.
	read SetReadCount: (self: self, readCount: number) -> (),
	-- Sets the maximum total number of items to read from the queue within one PollInterval.
	-- @param maxReadPerInterval The maximum number of items. Use -1 for no limit.
	read SetMaxReadPerInterval: (self: self, maxReadPerInterval: number) -> (),
	-- Sets the interval (in seconds) at which the queue is polled for new items.
	-- @param pollInterval The polling interval in seconds. Must be greater than 0.
	read SetPollInterval: (self: self, pollInterval: number) -> (),

	-- Enables or disables batching for queue reads.
	-- @param shouldBatch True to enable batching, false to disable.
	read SetBatchEnabled: (self: self, shouldBatch: boolean) -> (),
	-- Sets the maximum wait time (in seconds) for a batch of items to be ready before processing.
	-- @param waitTime The maximum wait time in seconds.
	read SetBatchWaitTime: (self: self, waitTime: number) -> (),

	-- Sets the expiration time (in seconds) for items in the queue.
	-- Items will be automatically removed after this time if not processed.
	-- @param expiration The expiration time in seconds. Must be greater than 0.
	read SetItemExpirationTime: (self: self, expiration: number) -> (),

	-- Sets whether this server is eligible to become the main server. If set to false on the current
	-- main server, it will release its lock.
	-- @param canBeMainServer True if this server can be the main server, false otherwise.
	read SetCanBeMainServer: (self: self, canBeMainServer: boolean) -> (),

	-- Sets whether the queue should automatically manage its lifecycle.
	-- @param automateLifecycle True to enable automatic lifecycle management, false to disable.
	read SetLifecycleAutomation: (self: self, automateLifecycle: boolean) -> (),

	-- Sets whether the queue should automatically shut down when the server is closing.
	-- @param automaticShutdown True to enable automatic shutdown, false to disable.
	read SetAutomaticShutdown: (self: self, automaticShutdown: boolean) -> (),

	-- Subscribes to custom messages sent to this queue.
	-- This allows servers to communicate custom data or actions related to the queue.
	-- @param callback A function that takes a CustomMessage as an argument.
	-- @returns A 'disconnect' function that, when called, removes the subscription.
	read SubscribeToCustomMessages: <U>(self: self, callback: (message: U) -> ()) -> DisconnectFunction,

	-- Publishes a custom message to the queue.
	-- This allows servers to send custom data or actions related to the queue.
	-- @param message The custom message to send.
	-- @yield
	-- @returns `true` if the message was successfully published, `false` otherwise.
	read PublishCustomMessage: <U>(self: self, message: U, retryConfig: RetryConfig?) -> boolean,

	-- Attempts to acquire or refresh the session lock for this server.
	-- For CentralizedQueues, this is the main server election process.
	-- For DistributedQueues, this determines if the server is a main or regular processor.
	-- @yield
	-- @returns `true` if the session was successfully updated, `false` otherwise.
	read UpdateSession: (self: self, retryConfig: RetryConfig?) -> boolean,

	-- Gracefully shuts down the queue on this server, releasing any locks held.
	-- @yield
	read Shutdown: (self: self, retryConfig: RetryConfig?) -> (),

	-- Registers a callback fired whenever this server's role for this queue changes.
	-- Roles:
	--   "MainServer" - this server holds the main lock and coordinates processing
	--   "ProcessorServer" - this server is an active processor (DistributedQueue)
	--   "NonProcessorServer" - this server is not an active processor
	-- The callback is called immediately after the role changes locally.
	-- @param callback Function receiving the new role string.
	-- @return Disconnect function to remove the callback.
	read OnRoleChanged: (
		self: self,
		callback: (role: "MainServer" | "ProcessorServer" | "NonProcessorServer") -> ()
	) -> DisconnectFunction,

	-- Initializes the queue, starting session management and processing threads if applicable.
	-- This must be called before any other methods.
	-- @yield
	-- @returns `true` if the queue was successfully initialized, `false` if it fails or was already initialized.
	read Init: (self: self, retryConfig: RetryConfig?) -> boolean,
} & BaseProperties

--// DistributedQueue Types

-- Properties specific to a DistributedQueue.
type DistributedQueueProperties = {
	read ClassName: "DistributedQueue",

	-- The maximum number of servers that can process the queue simultaneously.
	-- A value of -1 means there is no limit.
	read MaxQueueProcessor: number,
	-- Determines if this server is eligible to become a processor for the queue.
	read CanBeProcessor: boolean,

	-- The current server's priority for processor candidacy. Lower numbers have higher priority.
	read ProcessorCandidacyPriority: number,

	OnProcessorInvoke: ((any) -> any)?,
}

type InternalDistributedQueueProperties = {
	read ClassName: "DistributedQueue",
	MaxQueueProcessor: number,
	CanBeProcessor: boolean,
	ProcessorCandidacyPriority: number,
	OnProcessorInvoke: ((any) -> any)?,
}

-- A queue that can be processed by multiple servers simultaneously.
export type DistributedQueue = {
	-- Adds an item to the processor queue, which is processed by processors servers.
	-- @param value The value to add to the queue. Must be JSON-serializable.
	-- @param priority A number representing the item's priority. Higher numbers are processed first.
	-- @param expirationTime The time (in seconds) after which the item will expire if not processed.
	-- @returns `true` if the item was successfully queued, `false` otherwise.
	read AddToProcessorQueue: (
		self: DistributedQueue,
		value: any,
		priority: number?,
		expirationTime: number?,
		retryConfig: RetryConfig?
	) -> boolean,

	read AddProcessorCallback: (self: DistributedQueue, callback: (value: any) -> ()) -> DisconnectFunction,

	-- Adds an item to the processor queue, which is processed by processors servers.
	-- The return value from the callback will be returned to the caller.
	-- @param value The value to add to the queue. Must be JSON-serializable.
	-- @param priority A number representing the item's priority. Higher numbers are processed first.
	-- @param expirationTime The time (in seconds) after which the item will expire if not processed.
	-- @returns `true` if the item was successfully queued, `false` otherwise, and the return value from the callback or an error message.
	read InvokeProcessor: (
		self: DistributedQueue,
		value: any,
		priority: number?,
		expirationTime: number?,
		retryConfig: RetryConfig?
	) -> (boolean, any),

	-- Updates processor distribution among available servers.
	-- This method should be called when the set of available processors changes
	-- (e.g., a server joins or leaves the cluster) or to periodically rebalance the load.
	-- @returns `true` if the processors are successfully distributed, `false` otherwise.
	read UpdateProcessorDistribution: (self: DistributedQueue) -> boolean,

	-- Checks if the current server is an active processor for the queue.
	-- An active processor is any server (main or regular) that processes items from the queue.
	-- @returns `true` if the current server is an active processor for the queue.
	read IsActiveProcessor: (self: DistributedQueue) -> boolean,

	-- Retrieves the current active processor count for the queue.
	-- @returns The number of active processors currently processing the queue, or nil on failure.
	read GetActiveProcessorCount: (self: DistributedQueue) -> number | false,

	-- Retrieves a list of JobIds for the servers currently processing the queue.
	-- @param count The maximum number of active processors to return. If nil, returns all active processors.
	-- @param allOrNothing:
	--   `true`  = returns nil if any processor cannot be confirmed.
	--   `false` = returns a partial list if some processors cannot be confirmed.
	-- @returns A list of JobIds for the active processors, or false on failure if allOrNothing is true.
	read GetActiveProcessorList: (self: DistributedQueue, count: number?, allOrNothing: boolean?) -> { string } | false,

	-- Sets the maximum number of servers that can process the queue simultaneously.
	-- This can be used to limit the number of concurrent processors for load balancing.
	-- This method will error if the defaultMaxQueueProcessor was set to -1.
	-- @param concurrency The maximum number of processors. Cannot be -1.
	-- @returns `true` if the maximum queue processor was successfully updated, `false` otherwise.
	read UpdateMaxQueueProcessor: (self: DistributedQueue, concurrency: number) -> boolean,

	-- Sets whether this server is eligible to become a processor. If set to false on an active
	-- processor, it will release its lock.
	-- @param canBeProcessor True if this server can be a processor, false otherwise.
	read SetCanBeProcessor: (self: DistributedQueue, canBeProcessor: boolean) -> (),

	-- Sets the priority for the current server's processing role candidacy.
	-- This priority is used to determine which server should become a processor first when a slot is available. Higher numbers have higher priority.
	-- @param priority The candidacy priority.
	read SetProcessorCandidacyPriority: (self: DistributedQueue, priority: number) -> (),
} & BaseQueue<DistributedQueue> & DistributedQueueProperties

--// CentralizedQueue Types

-- Properties specific to a CentralizedQueue.
type CentralizedQueueProperties = {
	read ClassName: "CentralizedQueue",
}

-- A queue that is processed by a single, elected main server.
export type CentralizedQueue = {} & BaseQueue<CentralizedQueue> & CentralizedQueueProperties

--// Constructor Types

-- The public constructor interface for creating queues.
type Constructor = {
	-- Creates a centralized server instance where only one server processes the queue.
	-- An optional `instanceId` can be provided to manage multiple independent systems.
	-- @param instanceId A unique string to identify this queue system. Defaults to "global".
	-- @returns A CentralizedQueue instance.
	read CreateCentralizedQueue: (instanceId: string?) -> CentralizedQueue,

	-- Creates a distributed queue instance that can be processed by multiple servers.
	-- @param instanceId A unique string to identify this queue system. Defaults to "global".
	-- @param defaultMaxQueueProcessor The maximum number of servers that can process the queue simultaneously.
	-- If set to -1, it cannot be changed and there will be no limit on the number of processors.
	-- @returns A DistributedQueue instance.
	read CreateDistributedQueue: (instanceId: string?, defaultMaxQueueProcessor: number?) -> DistributedQueue,

	-- Sets the unique identifier for the current server instance. Defaults to game.JobId.
	-- Must be called before initializing any queues.
	-- @param serverId A unique string to identify this server.
	read SetServerId: (serverId: string) -> (),

	-- Sets the list of network errors that should be retried.
	-- This allows the retry logic to handle specific, known transient errors.
	-- @param errors An array where values are error message substrings.
	read SetRetryableErrors: (errors: { [any]: string }) -> (),

	-- Suppresses logging for a specific severity level.
	-- @param logSeverity The severity level to suppress (1-5).
	-- @param suppress True to suppress logs of this severity, false to enable them.
	read SetLogSuppression: (logSeverity: number, suppress: boolean?) -> (),

	-- Adds a callback function that will be invoked for log messages.
	-- This allows external systems to capture and handle log messages.
	-- @param callback A function that takes a message string and a severity level (1-5).
	read AddLogCallback: (callback: (message: string, severity: number) -> ()) -> DisconnectFunction,

	read BindToClose: () -> (),
}

--// Services \\--

local MemoryStoreService = game:GetService("MemoryStoreService")
local DataStoreService = game:GetService("DataStoreService")
local MessagingService = game:GetService("MessagingService")
local HttpService = game:GetService("HttpService")

--// Variables \\--

local NO_LIMIT = -1

-- Default to automatically managing the queue lifecycle.
local AUTOMATE_LIFECYCLE_BY_DEFAULT = true
local AUTOMATIC_SUBSCRIPTION_DISCONNECT_BY_DEFAULT = true

-- Default to automatically shutting down the queue when the server is closing.
local AUTOMATIC_SHUTDOWN_BY_DEFAULT = true

local RALLY_SERVER_COUNT_TIMEOUT = 10 -- The maximum time (in seconds) to wait for the main server to respond to a rally request.
local RALLY_SERVER_ACKNOWLEDGE_TIMEOUT = 2 -- The time (in seconds) to wait for the main server to acknowledge a rally request.
local RALLY_TIME = 5 -- The time (in seconds) to wait before the main server check responds to the rally request.

local SERVER_COUNT_CACHE_TIME = 60 -- The time (in seconds) to cache the active server count.

-- The duration (in seconds) that items will persist in any queue before expiring (Default: 24 hours).
local DEFAULT_QUEUE_EXPIRATION = 86400
-- The delay (in seconds) for each queue processing thread to wait after it has cleared the queue.
local DEFAULT_QUEUE_POLL_INTERVAL = 1

-- The duration (in seconds) that an item read from a queue is hidden from other read attempts.
local INVISIBILITY_TIMEOUT = 30
-- An estimate of the maximum time it could take to remove an item from a queue after processing.
local AVERAGE_MAX_ITEM_REMOVAL_TIME = 0.5

-- The time (in seconds) the main server lock is held before it needs to be refreshed.
local SESSION_TIMEOUT = 30
-- The interval (in seconds) at which the main server refreshes its lock.
-- Must be less than SESSION_TIMEOUT.
local SESSION_REFRESH_INTERVAL = 12

-- Ensures the session refresh happens before the lock expires, preventing accidental loss of main server status.
assert(SESSION_REFRESH_INTERVAL < SESSION_TIMEOUT, "SESSION_REFRESH_INTERVAL must be less than SESSION_TIMEOUT")

-- The maximum number of times to retry a failing MemoryStore operation.
local MAX_ATTEMPTS = 5
-- The initial wait time (in seconds) before the first retry.
local RETRY_INTERVAL = 0.5
-- The multiplier for increasing the wait time between retries, creating an exponential backoff.
local EXPONENTIAL_BACKOFF = 2

-- This assertion verifies that the system's retry logic won't exceed the invisibility timeout,
-- which is critical for preventing an item from being read by two servers simultaneously.
assert(
	RETRY_INTERVAL * (EXPONENTIAL_BACKOFF ^ (MAX_ATTEMPTS - 1)) -- Maximum retry duration
			+ AVERAGE_MAX_ITEM_REMOVAL_TIME * MAX_ATTEMPTS
		< INVISIBILITY_TIMEOUT,
	"INVISIBILITY_TIMEOUT must be greater than the maximum retry duration plus the average item removal time."
)

-- The maximum number of items that can be read from a MemoryStoreSortedMap in a single operation.
local MAX_MEMORY_STORE_GET_RANGE_COUNT = 200
-- The maximum number of items that can be read from a MemoryStoreQueue in a single operation.
local MAX_MEMORY_STORE_READ_COUNT = 100
-- The number of items to retrieve from a queue in a single read operation.
local DEFAULT_READ_COUNT = MAX_MEMORY_STORE_READ_COUNT
-- The default priority for items added to a queue if not specified.
local DEFAULT_QUEUE_PRIORITY = 0
-- The default priority for processor candidacy in a DistributedQueue.
local DEFAULT_PROCESSOR_CANDIDACY_PRIORITY = DEFAULT_QUEUE_PRIORITY
-- The maximum number of items that can be read from a queue in a single interval.
-- This is set to NO_LIMIT by default, meaning no limit on the number of items read.
local DEFAULT_MAX_READ_PER_INTERVAL = NO_LIMIT
-- The default batch processing behavior for distributed queues.
local ENABLE_BATCH_BY_DEFAULT = false
-- The default wait time (in seconds) for batch processing in distributed queues.
local DEFAULT_BATCH_WAIT_TIME = 30
-- The maximum size (in bytes) for a single item in a MemoryStoreService.
local MAX_ITEM_VALUE_SIZE = 32768 -- 32 KB

-- This assertion ensures the read count does not exceed the MemoryStoreQueue API limit.
assert(DEFAULT_READ_COUNT <= MAX_MEMORY_STORE_READ_COUNT, "DEFAULT_READ_COUNT must be less than or equal to MAX_MEMORY_STORE_READ_COUNT")

-- MessagingService topics for notifying servers of state changes.
local QUEUE_CHANGES_TOPIC = "%s_ServerChanges" :: any
local DISTRIBUTED_QUEUE_CHANGES_TOPIC = QUEUE_CHANGES_TOPIC:format("DistributedQueue") :: string
local CENTRALIZED_QUEUE_CHANGES_TOPIC = QUEUE_CHANGES_TOPIC:format("CentralizedQueue") :: string

local GLOBAL_SERVER_DATASTORE: DataStore
local RALLY_KEY = "%s_%s_RALLY_KEY" :: any -- Format for rally keys, where %s is the queue type and %s is the instance ID.

local MEMORY_STORE_LOCK_FORMAT = `%s_LOCK_%s` :: any -- Format for MemoryStore lock names, where %s is the queue type and %s is the instance ID.
local MEMORY_STORE_PRIMARY_TASK_QUEUE_FORMAT = `%s_TASK_QUEUE_%s_PRIMARY` :: any -- Suffix format for primary queue
local MEMORY_STORE_PROCESSOR_TASK_QUEUE_FORMAT = `%s_TASK_QUEUE_%s_PROCESSOR` :: any -- Suffix format for processor queue
local MEMORY_STORE_PROCESSOR_DISTRIBUTION_QUEUE_FORMAT = `PROCESSOR_DISTRIBUTION_QUEUE_%s` :: any -- Format for processor distribution queues, where %s is the instance ID.
-- Per-server response queue for InvokeMain/InvokeProcessor replies.
local MEMORY_STORE_SERVER_RESPONSE_QUEUE_FORMAT = `AXON_RESP_%s` :: any -- %s is the ServerId

local MAIN_SERVER_LOCK_NAME = "MAIN_SERVER_LOCK" -- The name of the MemoryStore lock for the main server.
local DEFAULT_QUEUE_INSTANCE_ID = "global"

-- The maximum length for an instance ID in queue names.
-- This is used to ensure that memory store names do not exceed Roblox's limits (50 characters).
local MAX_INSTANCE_ID_LENGTH = 21

-- Initialize the global DataStore used for centralized server coordination.
do
	-- Attempt to get the DataStore object; this can error in unpublished places.
	local success, result: any = pcall(function()
		return DataStoreService:GetDataStore("CentralizedServer")
	end)

	if success then
		GLOBAL_SERVER_DATASTORE = result
	else
		if result:find("You must publish this place to the web to access DataStore") then
			error("[Axon] Failed to initialize DataStoreService. Ensure the place is published.")
		else
			error(`[Axon] Failed to initialize DataStoreService: {tostring(result)}`)
		end
	end
end

-- Probe once with GetAsync (no retry) to surface Studio security settings when running locally.
do
	local success, result: string = pcall(GLOBAL_SERVER_DATASTORE.GetAsync, GLOBAL_SERVER_DATASTORE, "AXON_DS_HEALTHCHECK")
	if not success then
		-- Studio security not enabled: Game Settings > Security > Enable Studio Access to API Services
		if result:find("StudioAccessToApisNotAllowed") or result:find("502") or result:find("Studio access to APIs is not allowed.") then
			error(
				"[DataStore] Studio access to APIs is not allowed. Enable 'Enable Studio Access to API Services' in Game Settings > Security."
			)
		else
			warn(result)
		end
	end
end

-- Default settings for server eligibility.
local DEFAULT_CAN_BE_MAIN_SERVER = true -- Default to allowing servers to become the main server.
local DEFAULT_MAX_QUEUE_PROCESSOR = NO_LIMIT -- Default to no limit on the number of servers processing the queue.
local DEFAULT_CAN_BE_PROCESSOR = true -- Default to allowing servers to process the queue.

--// Mapping & State

-- Configuration / Initialization
local INDEX_PROTOTYPE = 1 -- The prototype table for the queue object.
local INDEX_METATABLE = 2 -- The metatable for the queue object.
local INDEX_INITIALIZED = 3 -- A boolean flag indicating if Init() has been called.

-- MemoryStore components
local INDEX_MEMORY_STORE_LOCK = 4 -- The MemoryStore (HashMap or SortedMap) used for session locking.
local INDEX_MEMORY_STORE_QUEUE = 5 -- The MemoryStoreQueue used for items.

-- Server role & distribution
local INDEX_MAIN_SERVER_ID = 6 -- The JobId of the main server instance.
local INDEX_SERVER_ROLE = 7 -- The role of the current server (e.g., MAIN_SERVER, PROCESSOR_SERVER).

-- Callbacks and processing
local INDEX_PRIMARY_CALLBACKS = 8 -- The list of registered callback functions.
local INDEX_PROCESSOR_CALLBACKS = 9 -- The list of registered processor callback functions.
local INDEX_UPDATE_THREAD = 10 -- The coroutine handling queue processing.
local INDEX_DISTRIBUTION_THREAD = 11 -- The coroutine handling processor distribution for DistributedQueues.
local INDEX_UPDATE_FLAG = 12 -- A flag indicating if the update thread is currently running.

-- MessagingService components
local INDEX_SUBSCRIPTION = 13 -- The MessagingService subscription for queue updates.

-- Rally and server count management
local INDEX_SERVER_COUNT = 14 -- The current count of active servers for this queue.
local INDEX_RALLY_LAST_UPDATE = 15 -- The last time the rally server count was updated.
local INDEX_RALLY_THREADS = 16 -- The coroutine handling rally requests for server count updates.

-- Max processor management
local INDEX_UPDATE_MAX_PROCESSOR_THREAD = 17 -- The coroutine handling updates to the maximum number of processors for DistributedQueues.

-- Custom message handling
local INDEX_CUSTOM_MESSAGE_CALLBACKS = 18 -- The list of callbacks for custom messages sent to the queue.

-- Role change callbacks
local INDEX_ROLE_CHANGED_CALLBACKS = 19 -- The list of callbacks invoked when this server's role changes.

-- Additional queues
local INDEX_MEMORY_STORE_PROCESSOR_QUEUE = 20 -- The MemoryStoreQueue used for processor-only items.

-- Represents the different roles a server can have for a given queue.
local NON_PROCESSOR_SERVER = 0 -- Server does not process the queue.
local PROCESSOR_SERVER = 1 -- Server is a regular processor for a DistributedQueue.
local MAIN_SERVER = 2 -- Server is the main processor for a DistributedQueue or CentralizedQueue.

-- Reasons for logging messages.
local LOG_TRACE = 1 -- General informational messages
local LOG_INFO = 2 -- Informational messages that are important for understanding the system state.
local LOG_NETWORK_ISSUE = 3 -- Network-related issues that may affect functionality.
local LOG_WARNING = 4 -- Warnings that may indicate potential issues.
local LOG_FATAL = 5 -- Critical errors that immediate require attention.

-- Main server lock index
local INDEX_MAIN_SERVER_LOCK = 1 -- The index for the main server lock in the MemoryStore.
local INDEX_MAX_QUEUE_PROCESSOR = 2 -- The index for the maximum number of processors in the MemoryStore.

-- Rallying and server count management
local RALLYING_IN_PROGRESS = -1 -- A special value indicating that a rally request is in progress.

-- The unique identifier for the current server instance.
local ServerId: string = game.JobId
if ServerId == "" then
	-- If JobId is empty (e.g., in Studio), generate a random ID.
	ServerId = HttpService:GenerateGUID(false)
end

local ServerSubscription: RBXScriptConnection?
local ServerSubscriptionInProgress: boolean = false -- A flag indicating if the server is currently processing a subscription.
local ServerSubscriptionQueue: { thread } = {}

-- A flag indicating if the server is shutting down.
local ServerShutdownInProgress: boolean = false

-- Maps a queue proxy object to its internal properties table.
local ProxyMap: { [userdata]: InternalBaseProperties & InternalDistributedQueueProperties } = {}
-- Maps a unique queue name (ClassName_InstanceId) to its proxy object to prevent duplicates.
local BaseQueueMap: { [string]: CentralizedQueue | DistributedQueue } = {}

-- The constructor object that will be returned by the module.
local Constructor = {}

-- A list of all active queues that require periodic session updates.
local ActiveSessionQueues: { BaseQueue<any> } = {}
-- Map requestId to thread
local InvokeThreads: { [string]: thread } = {}

-- A list of specific error message substrings that signify transient network issues, which are safe to retry.
-- It can be populated by the user to include any known retryable errors.
local RetryableNetworkErrors: { [any]: string } = {
	--// DataStoreService & MemoryStoreService errors
	"RequestsOverLimit",
	"InternalError",
	"Throttled",
	"PartitionRequestsOverLimit",
	"Timeout",
	"DataUpdateConflict",

	--// MessagingService errors
	"Too many publish request",
}

local SuppressedLogLevels: { [number]: boolean } = {
	[LOG_TRACE] = true,
	[LOG_INFO] = true,
	[LOG_NETWORK_ISSUE] = false,
	[LOG_WARNING] = false,
	[LOG_FATAL] = false,
}

local LogCallbacks: Callbacks<string, number> = {} -- Callbacks for log messages.

local CurrentId = 0
local AvailableIds: { string } = {}
local Base64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

--// Private Functions \\--

local function generateRequestId(): string
	if #AvailableIds > 0 then return table.remove(AvailableIds) :: string end

	CurrentId += 1
	local id = ""
	local n = CurrentId
	repeat
		local index = (n % 64) + 1
		id = string.sub(Base64, index, index) .. id
		n = math.floor(n / 64)
	until n == 0
	return id
end

-- Error sink for fatal log lines (doesn't halt current thread)
-- A utility function to create an error output that can be used without stopping the thread.
local function createErrorOutput(msg: string)
	task.spawn(error, msg :: any, 0)
end

-- A utility function to log messages with optional severity and traceback.
local function logMessage(message: string, severity: number?, includeTraceback: boolean?)
	local messageSeverity = severity or LOG_TRACE

	if SuppressedLogLevels[messageSeverity] then return end -- Skip logging if this severity is suppressed.

	local output, outputFunc: (string) -> ()
	if messageSeverity == LOG_TRACE then
		output = `[Trace] {message}`
		outputFunc = print
	elseif messageSeverity == LOG_INFO then
		output = `[Info] {message}`
		outputFunc = print
	elseif messageSeverity == LOG_NETWORK_ISSUE then
		output = `[Network Issue] {message}`
		outputFunc = print
	elseif messageSeverity == LOG_WARNING then
		output = `[Warning] {message}`
		outputFunc = warn
	elseif messageSeverity == LOG_FATAL then
		output = `[Fatal] {message}`
		outputFunc = createErrorOutput
	else
		error("Invalid severity level. Must be 1 (Info), 2 (Important Info), 3 (Minor Issue), 4 (Warning), or 5 (Error).", 2)
	end

	if includeTraceback then
		output = output .. `\nTraceback: {debug.traceback("", 2)}`
	else
		output = output .. ` - {table.concat(table.pack(debug.info(2, "nl")), ":")}`
	end

	outputFunc(output)
	-- Invoke all registered log callbacks with the message and severity.
	for _, callback in LogCallbacks do
		task.spawn(callback, message, messageSeverity)
	end
end

-- A utility to capture and yield the results of a function call from within a coroutine.
-- This allows `retryAsync` to get the return values from a `pcall`.
local function captureResult<T...>(boolean, ...: T...): T...
	coroutine.yield(boolean)
	coroutine.yield(...)
end

--- Parses and validates a retry configuration, falling back to module defaults when absent.
-- If `retryConfig` is nil, uses MAX_ATTEMPTS, RETRY_INTERVAL, EXPONENTIAL_BACKOFF, and RetryableNetworkErrors.
-- Values are clamped to safe minimums: MaxAttempts >= 1, RetryInterval >= 0, ExponentialBackoff >= 1.
-- The provided RetryableNetworkErrors list is used as-is if supplied; otherwise the module default is returned.
-- @param retryConfig RetryConfig? Optional configuration:
--   - MaxAttempts: number (min 1)
--   - RetryInterval: number (seconds, min 0)
--   - ExponentialBackoff: number (multiplier, min 1)
--   - RetryableNetworkErrors: {string} (error identifiers to retry on)
-- @return number maxAttempts Validated maximum number of attempts (>= 1)
-- @return number retryInterval Validated base delay between attempts in seconds (>= 0)
-- @return number exponentialBackoff Validated exponential backoff multiplier (>= 1)
-- @return {string} retryableNetworkErrors List of retryable network error identifiers
local function parseRetryConfig(retryConfig: RetryConfig?): (number, number, number, { string })
	-- If no retry configuration is provided, use the default values.
	if not retryConfig then return MAX_ATTEMPTS, RETRY_INTERVAL, EXPONENTIAL_BACKOFF, RetryableNetworkErrors end

	-- Validate and return the retry configuration values.
	local maxAttempts = math.max(retryConfig.MaxAttempts or MAX_ATTEMPTS, 1)
	local retryInterval = math.max(retryConfig.RetryInterval or RETRY_INTERVAL, 0)
	local exponentialBackoff = math.max(retryConfig.ExponentialBackoff or EXPONENTIAL_BACKOFF, 1)
	local retryableNetworkErrors = retryConfig.RetryableNetworkErrors or RetryableNetworkErrors

	return maxAttempts, retryInterval, exponentialBackoff, retryableNetworkErrors
end

-- A robust wrapper for MemoryStore/MessagingService operations that automatically retries on failure.
-- It employs an exponential backoff strategy to avoid overwhelming services during outages.
-- @param func The function to execute and retry.
-- @param maxAttempts The maximum number of retry attempts.
-- @param retryInterval The initial wait time (in seconds) before the first retry.
-- @param exponentialBackoff The multiplier for increasing the wait time between retries.
-- @param retryableNetworkErrors A list of error message substrings that signify transient network issues, which are safe to retry.
-- @param ... Arguments to pass to the function.
-- @returns A tuple: (success, ...results)
local function retryAsyncWithConfig<T..., R...>(func: (T...) -> R..., retryConfig: RetryConfig?, ...: T...): (boolean, R...)
	local maxAttempts, retryInterval, exponentialBackoff, retryableNetworkErrors = parseRetryConfig(retryConfig)

	for retryAttempt = 1, maxAttempts - 1 do
		local thread = coroutine.create(captureResult) :: any

		-- Execute the function in a protected call to catch errors.
		local _, success = coroutine.resume(thread, pcall(func, ...))
		if success then
			return coroutine.resume(thread) -- Return the successful result.
		end

		local _, errorMsg: any = coroutine.resume(thread)

		-- Retry only if there are defined retryable errors.
		if #retryableNetworkErrors > 0 then
			local shouldRetry = false

			for _, errorCode in retryableNetworkErrors do
				if errorMsg:find(errorCode) then
					shouldRetry = true
					break
				end
			end

			if not shouldRetry then
				logMessage(`[Retry] Non-retryable error for function '{func}': {errorMsg}`, LOG_FATAL, true)
				return false, errorMsg -- Non-retryable error.
			end

			logMessage(
				`[Retry] Network operation failed for function '{func}', attempt ({retryAttempt}/{maxAttempts}): {errorMsg}`,
				LOG_NETWORK_ISSUE
			)
		else
			logMessage(
				`[Retry] No retryable errors defined. Function '{func}' failed with: {errorMsg}, attempt ({retryAttempt}/{maxAttempts})`,
				LOG_WARNING,
				true
			)
		end

		-- Wait longer before the next attempt.
		task.wait(retryInterval * exponentialBackoff ^ (retryAttempt - 1))
	end

	-- If all attempts fail, return the result of the final attempt.
	return pcall(func, ...)
end

-- A robust wrapper for MemoryStore/MessagingService operations that automatically retries on failure.
-- It employs an exponential backoff strategy to avoid overwhelming services during outages.
-- This function uses the default retry configuration.
-- @param func The function to execute and retry.
-- @param ... Arguments to pass to the function.
-- @returns A tuple: (success, ...results)
local function retryAsync<T..., R...>(func: (T...) -> R..., ...: T...): (boolean, R...)
	return retryAsyncWithConfig(func, nil, ...)
end

-- Response reader support
type ResponsePayload = { [number]: any }
local ResponseReaderThread: thread?

local function updateResponseReader()
	if ResponseReaderThread then task.cancel(ResponseReaderThread) end

	ResponseReaderThread = task.spawn(function()
		local resultQueue = MemoryStoreService:GetQueue(MEMORY_STORE_SERVER_RESPONSE_QUEUE_FORMAT:format(ServerId), INVISIBILITY_TIMEOUT)

		while not ServerShutdownInProgress do
			task.wait(DEFAULT_QUEUE_POLL_INTERVAL)

			local success, items: { ResponsePayload }?, id: string? =
				retryAsync(resultQueue.ReadAsync, resultQueue, MAX_MEMORY_STORE_READ_COUNT, false, 0)

			if success then
				if not (items and id) then continue end

				local removed = retryAsync(resultQueue.RemoveAsync, resultQueue, id)
				if not removed then logMessage(`[ResponseReader] Failed to remove read batch from response queue.`, LOG_NETWORK_ISSUE) end

				for _, payload in items do
					local requestId = payload[1]
					local okFlag = payload[2]
					local result = payload[3]

					if type(requestId) ~= "string" or type(okFlag) ~= "boolean" then
						logMessage(`[ResponseReader] Malformed invocation response payload received.`, LOG_FATAL)
						continue
					end

					local thread = InvokeThreads[requestId]
					if not thread then
						logMessage(`[ResponseReader] No waiting thread found for request {requestId}. It may have timed out.`, LOG_WARNING)
						continue
					end

					InvokeThreads[requestId] = nil
					coroutine.resume(thread, okFlag, result)
				end
			else
				logMessage(`[ResponseReader] Failed to read response queue: {items}`, LOG_NETWORK_ISSUE)
			end
		end
	end)
end

-- A list of primitive types that are considered safe for serialization.
local VALID_TYPES = {
	"boolean",
	"number",
	"string",
	"buffer",
	"table", -- table is a primitive type, but we need to check its contents.
	"userdata", -- userdata is a primitive type, but we need to check its contents.
}

-- Recursively validates that a value and all its nested elements (for tables)
-- are of a type permitted for serialization. It checks against the VALID_TYPES list.
-- @param value The value whose type needs to be checked.
-- @returns A tuple: (boolean, string?). The first value is true if the type is valid,
-- false otherwise. The second value is an error message if the type is invalid.
local function checkValidTypes(value: any): (boolean, string?)
	local valueType = type(value)
	if valueType == "table" then
		-- Using `next` to iterate over the table in case there is a custom `__iter` metamethod.
		for k, v in next, value do
			local isValid, errorMsg = checkValidTypes(v)
			if not isValid then return false, errorMsg end

			isValid, errorMsg = checkValidTypes(k)
			if not isValid then return false, errorMsg end
		end
		return true, nil
	elseif valueType == "userdata" then
		-- For userdata, we perform a more specific check.
		-- This ensures we don't try to serialize complex userdata types like Instances.
		local exactType = typeof(value)
		if exactType ~= valueType then return false, `Type {exactType} cannot be serialized.` end
		return true, nil
	else
		-- For other primitive types, check if they are in the allowed list.
		if table.find(VALID_TYPES, valueType) ~= nil then return true, nil end
		return false, `Type {valueType} cannot be serialized.`
	end
end

-- Performs a comprehensive check on a value to ensure it is not nil, can be
-- serialized to JSON, does not exceed size limits, and contains only valid types.
-- This function will throw an error if any of the validation checks fail.
-- @param value The value to be validated.
-- @param level An optional number indicating the stack level for error reporting,
-- allowing errors to point to the original calling location. Defaults to 1.
local function checkValue(value: any, level: number?)
	local currentLevel = level or 1
	if value == nil then error("Value cannot be nil.", currentLevel + 1) end

	-- Attempt to encode the value to JSON to ensure it's serializable.
	local success, encodedValue: string = pcall(HttpService.JSONEncode, HttpService, value)
	if not success then error(`Value cannot be serialized to JSON: {encodedValue}`, currentLevel + 1) end

	-- Check if the encoded value exceeds the maximum size limit (e.g., for MemoryStoreService).
	if #encodedValue > MAX_ITEM_VALUE_SIZE then
		error(`Value exceeds maximum size of {MAX_ITEM_VALUE_SIZE} bytes: {#encodedValue} bytes`, currentLevel + 1)
	end

	-- Check if the value is of a valid type.
	local isValid, errorMsg = checkValidTypes(value)
	if not isValid then error(`Value cannot be serialized: {errorMsg}`, currentLevel + 1) end
end

-- Checks if the module has been initialized before allowing public functions to be called.
local function checkInit(init: boolean, level: number?)
	local currentLevel = level or 1
	if not init then error("Queue is not initialized. Call :Init() first.", currentLevel + 1) end
end

local function executeInvocation<T>(invocationHandler: ((any) -> any)?, value: T, serverId: string, requestId: string, duration: number)
	local resultQueue = MemoryStoreService:GetQueue(MEMORY_STORE_SERVER_RESPONSE_QUEUE_FORMAT:format(serverId), INVISIBILITY_TIMEOUT)
	local start = os.clock()

	if not invocationHandler then
		logMessage(`No invocation handler defined on server. Cannot process request {requestId} from server {serverId}.`, LOG_WARNING)
		resultQueue:AddAsync({ requestId, false, "No invocation handler defined on server." }, duration, DEFAULT_QUEUE_PRIORITY)
		return
	end

	task.spawn(function()
		local success, returnValue: any = pcall(invocationHandler, value)
		local addSuccess, addError: string? = retryAsync(function()
			-- Include requestId so the caller can correlate the response.
			return resultQueue:AddAsync({ requestId, success, returnValue }, duration - (os.clock() - start), DEFAULT_QUEUE_PRIORITY)
		end)
		if not addSuccess then
			logMessage(
				`Failed to enqueue invocation response for request {requestId} from server {serverId}: {addError}`,
				LOG_NETWORK_ISSUE
			)
		end
	end)
end

-- Executes all registered callbacks for a list of processed items.
local function executeCallbacks<T>(callbacks: Callbacks<T>, invocationHandler: ((any) -> any)?, items: { { T | any } })
	-- Executes all registered callbacks for a given value.
	for _, item in items do
		local value = item[1] :: T
		local metadata = item[2] :: { string | number }?

		if metadata then
			local serverId, requestId, expirationDate = metadata[1] :: string, metadata[2] :: string, metadata[3] :: number
			assert(serverId and requestId and expirationDate, "Invalid metadata format.")

			local leftOverDuration = expirationDate - os.time()

			if leftOverDuration < 0 then
				logMessage(`Invocation request {requestId} from server {serverId} has expired.`, LOG_INFO)
				continue
			end

			executeInvocation(invocationHandler, value, serverId, requestId, leftOverDuration)
		else
			if #callbacks == 0 then
				logMessage("No callbacks registered to process queue items.", LOG_WARNING)
				continue
			end

			for _, callback in callbacks do
				task.spawn(callback, value)
			end
		end
	end
end

--// Queue Management Functions

-- Retrieves the internal properties table for a given queue proxy.
local function getQueueProperties(self: userdata): InternalBaseProperties & InternalDistributedQueueProperties
	local queueProperties = ProxyMap[self]
	if not queueProperties then error("BaseQueueMap is not initialized for this instance.", 3) end
	return queueProperties
end

local function processQueue(
	properties: InternalBaseProperties,
	queue: MemoryStoreQueue,
	callbacks: Callbacks<any>,
	invocationHandler: ((any) -> any)?,
	retryConfig: RetryConfig?
): boolean
	if properties[INDEX_SERVER_ROLE] == NON_PROCESSOR_SERVER then return true end

	-- Read a batch of items from the queue.
	local readCount = properties.ReadCount
	local maxReadPerInterval = properties.MaxReadPerInterval
	local batchWaitTime = if properties.BatchEnabled then properties.BatchWaitTime else 0
	local batchEnabled = properties.BatchEnabled
	local itemsProcessedThisInterval = 0

	local processSuccess = false

	while maxReadPerInterval == NO_LIMIT or itemsProcessedThisInterval < maxReadPerInterval do
		local readAmount = if maxReadPerInterval == NO_LIMIT
			then readCount
			else math.min(readCount, maxReadPerInterval - itemsProcessedThisInterval)
		if readAmount <= 0 then break end

		local success, items: { any }?, id: string? =
			retryAsyncWithConfig(queue.ReadAsync, retryConfig, queue, readAmount, batchEnabled, batchWaitTime)
		if properties[INDEX_SERVER_ROLE] == NON_PROCESSOR_SERVER then
			logMessage(`[{properties.ClassName}][{properties.InstanceId}] Server is not a processor. Skipping queue processing.`, LOG_TRACE)
			processSuccess = true
			break
		end

		if success then
			if not (items and id) then
				logMessage(
					`[{properties.ClassName}][{properties.InstanceId}] No items read from {queue.Name} queue. Queue may be empty.`,
					LOG_TRACE
				)
				processSuccess = true
				break
			end

			local nItems = #items
			itemsProcessedThisInterval += nItems

			-- If read is successful, permanently remove the items to prevent reprocessing.
			local removeSuccess, removeError: string? = retryAsyncWithConfig(queue.RemoveAsync, retryConfig, queue, id)
			if not removeSuccess then
				logMessage(
					`[{properties.ClassName}][{properties.InstanceId}] Failed to remove items from {queue.Name} queue after reading. Items may be processed again. Error: {removeError}`,
					LOG_NETWORK_ISSUE
				)
				break
			end

			executeCallbacks(callbacks, invocationHandler, items)
			logMessage(`[{properties.ClassName}][{properties.InstanceId}] Processed {nItems} items from {queue.Name} queue.`, LOG_TRACE)

			-- If we read fewer items than requested, it indicates the queue is now empty.
			if nItems < readAmount then
				processSuccess = true
				break
			end
		else
			logMessage(`[{properties.ClassName}][{properties.InstanceId}] Failed to read from {queue.Name} queue: {items}`, LOG_TRACE)
			-- Break on read failure to avoid a tight loop of failed reads.
			break
		end
	end

	return processSuccess
end

-- Creates and starts the main processing thread for a queue.
local function startUpdateThread(properties: InternalBaseProperties & InternalDistributedQueueProperties)
	if properties[INDEX_UPDATE_THREAD] then return end -- Avoid starting multiple threads.
	if properties[INDEX_SERVER_ROLE] == NON_PROCESSOR_SERVER then
		logMessage(`[{properties.ClassName}] Attempted to start update thread, but this is not a processor server.`, LOG_WARNING, true)
		return
	end
	if properties.AutomateLifecycle == false then
		logMessage(
			`[{properties.ClassName}][{properties.InstanceId}] Lifecycle automation is disabled. Not starting update thread.`,
			LOG_WARNING,
			true
		)
		return
	end

	logMessage(
		`[{properties.ClassName}][{properties.InstanceId}] This server is now an active processor. Starting queue processing.`,
		LOG_TRACE
	)

	properties[INDEX_UPDATE_THREAD] = task.spawn(function()
		if (properties :: InternalBaseProperties).ClassName == "CentralizedQueue" then
			while true do
				assert(
					properties[INDEX_SERVER_ROLE] ~= NON_PROCESSOR_SERVER,
					"Invariant: Non-processor server should not run update thread."
				)
				local primaryQueue, primaryCallback = properties[INDEX_MEMORY_STORE_QUEUE], properties[INDEX_PRIMARY_CALLBACKS]
				-- Only process the primary queue if there is at least one handler (callback or invoke)
				local currentPrimaryInvocation = properties.OnMainInvoke
				local hasPrimaryHandlers = (currentPrimaryInvocation ~= nil) or (#primaryCallback > 0)
				if hasPrimaryHandlers then
					processQueue(properties, primaryQueue, primaryCallback, currentPrimaryInvocation)
				else
					logMessage(
						`[{properties.ClassName}][{properties.InstanceId}] No primary handlers set (callbacks/invoke). Skipping processing.`,
						LOG_TRACE
					)
				end
				task.wait((properties :: InternalBaseProperties).PollInterval) -- Wait before processing the next batch.
			end
		else
			while true do
				assert(
					properties[INDEX_SERVER_ROLE] ~= NON_PROCESSOR_SERVER,
					"Invariant: Non-processor server should not run update thread."
				)
				local primaryQueue, primaryCallback = properties[INDEX_MEMORY_STORE_QUEUE], properties[INDEX_PRIMARY_CALLBACKS]
				local processorQueue, processorCallback =
					properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE], properties[INDEX_PROCESSOR_CALLBACKS]

				-- Only process queues if there is at least one handler (callback or invoke) for each
				local currentPrimaryInvocation = properties.OnMainInvoke
				local hasPrimaryHandlers = (currentPrimaryInvocation ~= nil) or (#primaryCallback > 0)
				if hasPrimaryHandlers then
					processQueue(properties, primaryQueue, primaryCallback, currentPrimaryInvocation)
				else
					logMessage(
						`[{properties.ClassName}][{properties.InstanceId}] No primary handlers set (callbacks/invoke). Skipping processing.`,
						LOG_TRACE
					)
				end

				local currentProcessorInvocation = properties.OnProcessorInvoke
				local hasProcessorHandlers = (currentProcessorInvocation ~= nil) or (#processorCallback > 0)
				if hasProcessorHandlers then
					processQueue(properties, processorQueue, processorCallback, currentProcessorInvocation)
				else
					logMessage(
						`[{properties.ClassName}][{properties.InstanceId}] No processor handlers set (callbacks/invoke). Skipping processing.`,
						LOG_TRACE
					)
				end
				task.wait(properties.PollInterval) -- Wait before processing the next batch.
			end
		end
	end)
end

-- Stops the queue processing thread for a given queue.
local function stopUpdateThread(properties: InternalBaseProperties)
	local updateThread = properties[INDEX_UPDATE_THREAD] :: thread?
	if updateThread then
		task.cancel(updateThread)
		properties[INDEX_UPDATE_THREAD] = nil
		logMessage(`[{properties.ClassName}][{properties.InstanceId}] Stopping queue processing thread.`, LOG_TRACE)
	end
end

local function encodeMessageData(messageData: MessageData): EncodedMessageData

end

local function decodeMessageData(encodedMessageData: EncodedMessageData): MessageData

end

local function createMessageCallback(callback: (Message) -> ())
	return function(encodedMessage: EncodedMessage)
		local messageData = decodeMessageData(encodedMessage.Data)
		callback({
			Data = messageData,
			Sent = encodedMessage.Sent
		})
	end
end

local function publishMessage(topic: string, messageData: MessageData, retryConfig: RetryConfig?): (boolean, string?)
	local encodedMessageData: EncodedMessageData = encodeMessageData(messageData)
	local success, errorMsg: string? = retryAsyncWithConfig(MessagingService.PublishAsync, retryConfig, MessagingService, topic, encodedMessageData)
	if not success then logMessage(`Failed to publish message to {topic}: {errorMsg}`, LOG_NETWORK_ISSUE) end
	return success, errorMsg
end

local function subscribeToTopic(topic: string, callback: (Message) -> (), retryConfig: RetryConfig?): (boolean, RBXScriptConnection)
	local success, subscription: RBXScriptConnection = retryAsyncWithConfig(
		MessagingService.SubscribeAsync,
		retryConfig,
		MessagingService,
		topic,
		createMessageCallback(callback)
	)

	return success, subscription
end

-- After an enqueue, check size and nudge the processor/main server via MessagingService when small
local function publishProcessHintIfBelowBatch(
	properties: InternalBaseProperties & InternalDistributedQueueProperties,
	which: "Primary" | "Processor",
	retryConfig: RetryConfig?
)
	-- Run asynchronously to avoid blocking AddAsync call path
	task.spawn(function()
		local queueToCheck: MemoryStoreQueue
		if which == "Primary" then
			queueToCheck = properties[INDEX_MEMORY_STORE_QUEUE]
		else
			queueToCheck = properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE]
		end

		local ok, sizeOrErr: number = retryAsyncWithConfig(queueToCheck.GetSizeAsync, retryConfig, queueToCheck, true)
		if not ok then
			logMessage(
				`[{properties.ClassName}][{properties.InstanceId}] ProcessHint size check failed for {which} queue: {sizeOrErr}`,
				LOG_NETWORK_ISSUE
			)
			return
		end

		local batchSize = properties.ReadCount
		if sizeOrErr < batchSize then
			-- Publish a ProcessHint to the relevant topic
			local topic = if properties.ClassName == "DistributedQueue"
				then DISTRIBUTED_QUEUE_CHANGES_TOPIC
				else CENTRALIZED_QUEUE_CHANGES_TOPIC

			publishMessage(topic, {
				Action = "ProcessHint" :: "ProcessHint",
				InstanceId = properties.InstanceId,
				Queue = which,
			}, retryConfig)

			logMessage(
				`[{properties.ClassName}][{properties.InstanceId}] Published ProcessHint for {which} queue (size {sizeOrErr} < batch {batchSize}).`,
				LOG_TRACE
			)
		end
	end)
end

--// Classes \\--

-- Metatable for all queue objects, delegating key access to their internal properties table.
local ClassMetatable = {
	__index = function(self: userdata, key: any)
		local properties = getQueueProperties(self)
		if type(key) ~= "string" then error("Index must be a string.", 2) end

		local value = properties[key]
		if value ~= nil then return value end

		local func = properties[INDEX_PROTOTYPE][key]
		if func then return func end

		error(`{key} is not a valid member of {properties.ClassName} {properties.InstanceId}`, 2)
	end,
	__newindex = function(self: userdata, key: any, value: any)
		local properties = getQueueProperties(self)
		if key == "OnMainInvoke" then
			if type(value) ~= "function" and value ~= nil then
				error("OnMainInvoke must be a function or nil.", 2)
			end
			properties[key] = value
			return
		elseif key == "OnProcessorInvoke" and properties.ClassName == "DistributedQueue" then
			if type(value) ~= "function" and value ~= nil then
				error("OnProcessorInvoke must be a function or nil.", 2)
			end
			properties[key] = value
			return
		end
		error(`Cannot set {key} on {properties.ClassName} {properties.InstanceId}. Class is read-only.`, 2)
	end,
	__tostring = function(self: userdata)
		local properties = getQueueProperties(self)
		return `{properties.ClassName}_{properties and properties.InstanceId or "Unknown"}`
	end,
	__metatable = "Locked.",
}

-- The default template for creating the internal properties table of a new queue instance.
local BASE_QUEUE_TEMPLATE: { [any]: any } = {
	[INDEX_PROTOTYPE] = nil,
	[INDEX_INITIALIZED] = false,
	[INDEX_MEMORY_STORE_LOCK] = nil,
	[INDEX_MEMORY_STORE_QUEUE] = nil,
	[INDEX_MAIN_SERVER_ID] = nil,
	[INDEX_SERVER_ROLE] = nil,
	[INDEX_PRIMARY_CALLBACKS] = nil,
	[INDEX_UPDATE_THREAD] = nil,
	[INDEX_DISTRIBUTION_THREAD] = nil,
	[INDEX_UPDATE_FLAG] = false,
	[INDEX_SUBSCRIPTION] = nil,
	[INDEX_SERVER_COUNT] = 0,
	[INDEX_RALLY_LAST_UPDATE] = 0,
	[INDEX_RALLY_THREADS] = nil,
	[INDEX_ROLE_CHANGED_CALLBACKS] = nil,
	[INDEX_MEMORY_STORE_PROCESSOR_QUEUE] = nil,

	InstanceId = "global",
	ClassName = "BaseQueue",
	IsDestroyed = false,
	ReadCount = DEFAULT_READ_COUNT,
	MaxReadPerInterval = DEFAULT_MAX_READ_PER_INTERVAL,
	PollInterval = DEFAULT_QUEUE_POLL_INTERVAL,
	BatchEnabled = ENABLE_BATCH_BY_DEFAULT,
	BatchWaitTime = DEFAULT_BATCH_WAIT_TIME,
	ItemExpirationTime = DEFAULT_QUEUE_EXPIRATION,
	CanBeMainServer = DEFAULT_CAN_BE_MAIN_SERVER,
	AutomateLifecycle = AUTOMATE_LIFECYCLE_BY_DEFAULT,
	AutomaticShutdown = AUTOMATIC_SHUTDOWN_BY_DEFAULT,
}

table.freeze(BASE_QUEUE_TEMPLATE) -- Prevent modification of the base template.
table.freeze(ClassMetatable)

--// BaseQueue Prototype \\--

local BaseQueuePrototype = {}
local BaseQueueMetatable = {
	__index = BaseQueuePrototype,
	__metatable = "Locked.",
}

-- Maps internal numeric role to public-facing string role name.
local function roleToName(role: number): "MainServer" | "ProcessorServer" | "NonProcessorServer"
	if role == MAIN_SERVER then
		return "MainServer"
	elseif role == PROCESSOR_SERVER then
		return "ProcessorServer"
	else
		return "NonProcessorServer"
	end
end

-- Internal utility to update server role and fire OnRoleChanged callbacks when role actually changes.
local function setServerRole(properties: InternalBaseProperties, newRole: number)
	local oldRole = properties[INDEX_SERVER_ROLE]
	if oldRole == newRole then return end

	properties[INDEX_SERVER_ROLE] = newRole

	local callbacks = properties[INDEX_ROLE_CHANGED_CALLBACKS]
	if not callbacks or #callbacks == 0 then return end

	local roleName = roleToName(newRole)
	for _, cb in callbacks :: Callbacks<"MainServer" | "ProcessorServer" | "NonProcessorServer"> do
		task.spawn(cb, roleName)
	end
end

local function becomeProcessorServer(properties: InternalBaseProperties & InternalDistributedQueueProperties): ()
	if properties[INDEX_SERVER_ROLE] ~= NON_PROCESSOR_SERVER then
		logMessage(`[DistributedQueue][{properties.InstanceId}] Already a processor server.`, LOG_WARNING, true)
		return
	end

	if not properties.CanBeProcessor then
		logMessage(
			`[DistributedQueue][{properties.InstanceId}] Cannot become processor server. CanBeProcessor is false.`,
			LOG_WARNING,
			true
		)
		return
	end

	setServerRole(properties, PROCESSOR_SERVER)
	if properties.AutomateLifecycle then
		logMessage(`[DistributedQueue][{properties.InstanceId}] Lifecycle automation is enabled. Starting update thread.`, LOG_TRACE)
		startUpdateThread(properties)
	else
		logMessage(`[DistributedQueue][{properties.InstanceId}] Lifecycle automation is disabled. Not starting update thread.`, LOG_TRACE)
	end
end

local function calculateActiveServerCount(properties: InternalBaseProperties, retryConfig: RetryConfig?): number | false
	local className, instanceId = properties.ClassName, properties.InstanceId
	local rallyThreads = properties[INDEX_RALLY_THREADS]

	local rallyKey = RALLY_KEY:format(className, instanceId)
	local setSuccess, setError: string? =
		retryAsyncWithConfig(GLOBAL_SERVER_DATASTORE.SetAsync, retryConfig, GLOBAL_SERVER_DATASTORE, rallyKey, 0, nil, nil)

	if not setSuccess then
		logMessage(`[{className}][{instanceId}] Failed to set rally key: {setError}`, LOG_NETWORK_ISSUE)
		return false
	end

	logMessage(`[{className}][{instanceId}] Rally key set successfully. Publishing rally request...`, LOG_TRACE)

	local publishSuccess = publishMessage(QUEUE_CHANGES_TOPIC:format(properties.ClassName), {
		Action = "RallyServerCount" :: "RallyServerCount",
		InstanceId = properties.InstanceId,
		FromMainServer = true,
	}, retryConfig)

	if not publishSuccess then
		logMessage(`[{className}][{instanceId}] Failed to publish rally request.`, LOG_NETWORK_ISSUE)
		return false
	end

	logMessage(`[{className}][{instanceId}] Published rally request, waiting for rally responses...`, LOG_TRACE)
	task.wait(RALLY_TIME)
	logMessage(`[{className}][{instanceId}] Checking rally results.`, LOG_TRACE)

	local success, rallyData: number =
		retryAsyncWithConfig(GLOBAL_SERVER_DATASTORE.GetAsync, retryConfig, GLOBAL_SERVER_DATASTORE, rallyKey, nil)

	if not success then
		logMessage(`[{className}][{instanceId}] Failed to get rally data: {rallyData}`, LOG_NETWORK_ISSUE)
		for _, thread in rallyThreads do
			coroutine.resume(thread, nil) -- Notify waiting threads that rally failed.
		end
		table.clear(rallyThreads) -- Clear the rally threads list.
		properties[INDEX_RALLY_LAST_UPDATE] = 0 -- Reset the rally last update time.
		return false
	end

	local serverCount = (rallyData or 0) + 1

	publishMessage(QUEUE_CHANGES_TOPIC:format(properties.ClassName), {
		Action = "UpdateServerCount" :: "UpdateServerCount",
		InstanceId = properties.InstanceId,
		ServerCount = serverCount,
	}, retryConfig)

	properties[INDEX_RALLY_LAST_UPDATE] = os.time() -- Update the last rally time to now.
	properties[INDEX_SERVER_COUNT] = serverCount -- Update the server count in properties.

	for _, thread in rallyThreads do
		coroutine.resume(thread, serverCount) -- Notify waiting threads with the server count.
	end
	table.clear(rallyThreads) -- Clear the rally threads list.

	return serverCount
end

local function requestActiveServerCount(properties: InternalBaseProperties, retryConfig: RetryConfig?): number | false
	local className, instanceId = properties.ClassName, properties.InstanceId
	local rallyThreads = properties[INDEX_RALLY_THREADS]

	local publishSuccess = publishMessage(QUEUE_CHANGES_TOPIC:format(properties.ClassName), {
		Action = "RallyServerCount" :: "RallyServerCount",
		InstanceId = properties.InstanceId,
		FromMainServer = false,
	}, retryConfig)

	if not publishSuccess then
		logMessage(`[{className}][{instanceId}] Failed to publish rally request.`, LOG_NETWORK_ISSUE)
		return false
	end

	logMessage(
		`[{className}][{instanceId}] This server is not the main server. Requesting main server for the rally count.`,
		LOG_WARNING,
		true
	)

	local thread = coroutine.running()
	local timedOut = false

	local resumer = task.delay(RALLY_SERVER_ACKNOWLEDGE_TIMEOUT, function()
		timedOut = true
		local index = table.find(rallyThreads, thread)
		if index then table.remove(rallyThreads, index) end
		coroutine.resume(thread)
	end)

	table.insert(rallyThreads, thread)
	local serverCount: number? = coroutine.yield()

	if timedOut then
		logMessage(`[{className}][{instanceId}] Rally request timed out.`, LOG_INFO)
		return false
	end

	task.cancel(resumer)

	if serverCount then return serverCount end

	resumer = task.delay(RALLY_SERVER_COUNT_TIMEOUT, function()
		timedOut = true
		local index = table.find(rallyThreads, thread)
		if index then table.remove(rallyThreads, index) end
		coroutine.resume(thread)
	end)

	repeat
		table.insert(rallyThreads, thread)
		local count: number? = coroutine.yield() -- type checker x_x
		serverCount = count
	until serverCount or timedOut

	if timedOut then
		logMessage(
			`[{className}][{instanceId}] Rally request timed out after {RALLY_SERVER_COUNT_TIMEOUT} seconds.`,
			LOG_INFO
		)
		return false
	end

	task.cancel(resumer)

	assert(serverCount, "Invariant: serverCount should be set if not timed out.")
	return serverCount
end

-- Registers a callback fired when this server's role changes for this queue instance.
-- The callback receives one of: "MainServer" | "ProcessorServer" | "NonProcessorServer".
function BaseQueuePrototype:OnRoleChanged(
	callback: (role: "MainServer" | "ProcessorServer" | "NonProcessorServer") -> ()
): DisconnectFunction
	local properties = getQueueProperties(self)
	if type(callback) ~= "function" then error("OnRoleChanged callback must be a function.", 2) end

	local callbacks = properties[INDEX_ROLE_CHANGED_CALLBACKS] :: Callbacks<"MainServer" | "ProcessorServer" | "NonProcessorServer">
	table.insert(callbacks, callback)

	local disconnected = false
	return function()
		if disconnected then
			logMessage(`[{self.ClassName}][{self.InstanceId}] RoleChanged callback already disconnected.`, LOG_WARNING, true)
			return
		end
		local index = table.find(callbacks, callback)
		if index then table.remove(callbacks, index) end
		disconnected = true
	end
end

local function initServerSubscription()
	if ServerSubscription then
		logMessage("[Constructor] Server subscription already initialized.", LOG_WARNING, true)
		return
	end

	if ServerSubscriptionInProgress then
		table.insert(ServerSubscriptionQueue, coroutine.running())
		coroutine.yield()
		return
	end

	ServerSubscriptionInProgress = true

	local success, subscription: RBXScriptConnection = subscribeToTopic(
		ServerId,
		function(message: Message)
			local messageData = message.Data
			if messageData.Action == "CreateProcessor" then
				local instanceId = messageData.InstanceId
				local queueInstance = BaseQueueMap[`DistributedQueue_{instanceId}`]
				if not queueInstance then
					logMessage(`[DistributedQueue][{instanceId}] Received CreateProcessor message, but queue does not exist.`, LOG_WARNING)
					return
				end

				local properties = getQueueProperties(queueInstance)
				-- This server's request was approved by the main server.
				logMessage(`[DistributedQueue][{instanceId}] Processor request approved. This server is now a processor.`, LOG_INFO)
				becomeProcessorServer(properties)
			elseif messageData.Action == "EvictProcessor" then
				local instanceId = messageData.InstanceId
				local queueInstance = BaseQueueMap[`DistributedQueue_{instanceId}`] :: DistributedQueue
				if not queueInstance then
					logMessage(`[DistributedQueue][{instanceId}] Received EvictProcessor message, but queue does not exist.`, LOG_WARNING)
					return
				end

				local properties = getQueueProperties(queueInstance) :: DistributedQueue
				logMessage(`[DistributedQueue][{instanceId}] This server is being evicted from processors:.`, LOG_INFO)

				if properties[INDEX_SERVER_ROLE] ~= PROCESSOR_SERVER then return end
				queueInstance:ReleaseLock(true, nil) -- Release the lock and stop processing.
			end
		end
	)

	if not success then
		logMessage("[Constructor] Failed to subscribe to server ID changes.", LOG_NETWORK_ISSUE)
	else
		logMessage("[Constructor] Successfully subscribed to server ID changes.", LOG_TRACE)
		ServerSubscription = subscription
	end

	for _, thread in ServerSubscriptionQueue do
		coroutine.resume(thread) -- Resume all waiting threads.
	end

	ServerSubscriptionInProgress = false

	return
end

function BaseQueuePrototype:AddToPrimaryQueue<T>(value: T, priority: number?, expirationTime: number?, retryConfig: RetryConfig?): boolean
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)
	checkValue(value, 2)

	local queue = properties[INDEX_MEMORY_STORE_QUEUE] :: MemoryStoreQueue
	logMessage(`[{self.ClassName}][{self.InstanceId}] Adding item to queue.`, LOG_TRACE)

	local success, errorMsg: string? = retryAsyncWithConfig(
		queue.AddAsync,
		retryConfig,
		queue,
		{ value },
		expirationTime or properties.ItemExpirationTime,
		priority or DEFAULT_QUEUE_PRIORITY
	)
	if success then
		logMessage(`[{self.ClassName}][{self.InstanceId}] Item added to queue successfully.`, LOG_TRACE)
		-- Hint main/processor if small batch to reduce latency
		publishProcessHintIfBelowBatch(getQueueProperties(self), "Primary", retryConfig)
	else
		logMessage(`[{self.ClassName}][{self.InstanceId}] Failed to add item to queue: {errorMsg}`, LOG_NETWORK_ISSUE)
	end

	return success
end

function BaseQueuePrototype:InvokeMain<T>(value: T, priority: number?, expirationTime: number?, retryConfig: RetryConfig?): (boolean, any)
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)
	checkValue(value, 2)

	local queue = properties[INDEX_MEMORY_STORE_QUEUE] :: MemoryStoreQueue
	logMessage(`[{self.ClassName}][{self.InstanceId}] Adding item to queue.`, LOG_TRACE)

	local duration = expirationTime or properties.ItemExpirationTime
	local requestId = generateRequestId()

	local addSuccess, errorMsg: string? = retryAsyncWithConfig(
		queue.AddAsync,
		retryConfig,
		queue,
		{ value, { ServerId, requestId, os.time() + duration } },
		duration,
		priority or DEFAULT_QUEUE_PRIORITY
	)
	if addSuccess then
		logMessage(`[{self.ClassName}][{self.InstanceId}] Item added to invoke queue successfully.`, LOG_TRACE)
		-- Hint main/processor if small batch to reduce latency
		publishProcessHintIfBelowBatch(getQueueProperties(self), "Primary", retryConfig)
	else
		logMessage(`[{self.ClassName}][{self.InstanceId}] Failed to add item to invoke queue: {errorMsg}`, LOG_NETWORK_ISSUE)
	end

	if not ResponseReaderThread then updateResponseReader() end

	local requestThread = coroutine.running()
	InvokeThreads[requestId] = requestThread

	local timeoutThread
	timeoutThread = task.delay(duration, function()
		timeoutThread = nil
		coroutine.resume(requestThread, false, "Timeout")
	end)

	local invokeSuccess: boolean, result: any = coroutine.yield()
	if timeoutThread then task.cancel(timeoutThread) end

	if not invokeSuccess then
		logMessage(`[{self.ClassName}][{self.InstanceId}] InvokeMain failed or timed out: {result}`, LOG_TRACE)
		InvokeThreads[requestId] = nil
		table.insert(AvailableIds, requestId) -- Recycle the request ID.
		return false, result
	end

	return invokeSuccess, result
end

function BaseQueuePrototype:AddPrimaryCallback<T>(callback: Callback<T>): () -> ()
	local properties = getQueueProperties(self)
	local callbacks = properties[INDEX_PRIMARY_CALLBACKS] :: Callbacks<T>

	logMessage(`[{self.ClassName}][{self.InstanceId}] Registering a new primary callback.`, LOG_TRACE)
	table.insert(callbacks, callback)

	local disconnected = false
	return function()
		if disconnected then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Primary callback already disconnected.`, LOG_WARNING, true)
			return
		end

		local index = table.find(callbacks, callback)
		if index then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Disconnecting a primary callback.`, LOG_TRACE)
			table.remove(callbacks, index)
		end

		disconnected = true
	end
end

function BaseQueuePrototype:GetQueueSize(): number | false
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)

	local memoryStoreQueue = properties[INDEX_MEMORY_STORE_QUEUE] :: MemoryStoreQueue
	local success, size: number = retryAsync(memoryStoreQueue.GetSizeAsync, memoryStoreQueue, true)
	if not success then
		logMessage(`[{self.ClassName}][{self.InstanceId}] Failed to get queue size.`, LOG_NETWORK_ISSUE)
		return false
	end

	return size
end

function BaseQueuePrototype:GetActiveServerCount(useCache: boolean?, retryConfig: RetryConfig?): number | false
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)

	local isMainServer = properties[INDEX_SERVER_ROLE] == MAIN_SERVER
	local lastUpdate = properties[INDEX_RALLY_LAST_UPDATE]

	local isCacheValid = useCache ~= false and lastUpdate + SERVER_COUNT_CACHE_TIME > os.time()
	if isCacheValid and properties[INDEX_SERVER_COUNT] > 0 then
		logMessage(`[{self.ClassName}][{self.InstanceId}] Using cached server count: {properties[INDEX_SERVER_COUNT]}`, LOG_TRACE)
		return properties[INDEX_SERVER_COUNT]
	end

	local rallyThreads = properties[INDEX_RALLY_THREADS] :: { thread }

	if lastUpdate == RALLYING_IN_PROGRESS then -- flag for rallying in progress
		local thread = coroutine.running()
		logMessage(`[{self.ClassName}][{self.InstanceId}] Rallying in progress. Waiting for rally response...`, LOG_TRACE)
		table.insert(rallyThreads, thread)

		local serverCount: number? = coroutine.yield()
		if serverCount then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Rally response received: {serverCount} servers.`, LOG_TRACE)
			return serverCount
		else
			logMessage(`[{self.ClassName}][{self.InstanceId}] Rally response was nil.`, LOG_TRACE)
			return false
		end
	end

	properties[INDEX_RALLY_LAST_UPDATE] = RALLYING_IN_PROGRESS -- Set the rallying in progress flag.

	if isMainServer then
		logMessage(`[{self.ClassName}][{self.InstanceId}] This server is the main server. Rallying server count...`, LOG_TRACE)
		return calculateActiveServerCount(properties, retryConfig)
	else
		return requestActiveServerCount(properties, retryConfig)
	end
end

function BaseQueuePrototype:ProcessQueue(retryConfig: RetryConfig?)
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)

	if properties[INDEX_SERVER_ROLE] == NON_PROCESSOR_SERVER then
		logMessage(`[{self.ClassName}][{self.InstanceId}] This server is not a processor. Cannot process queue.`, LOG_WARNING, true)
		return false
	end

	logMessage(`[{self.ClassName}][{self.InstanceId}] Processing queue...`, LOG_TRACE)

	local isMain = properties[INDEX_SERVER_ROLE] == MAIN_SERVER
	if isMain then
		return processQueue(
			properties,
			properties[INDEX_MEMORY_STORE_QUEUE],
			properties[INDEX_PRIMARY_CALLBACKS],
			properties.OnMainInvoke,
			retryConfig
		)
	else
		return processQueue(
			properties,
			properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE],
			properties[INDEX_PROCESSOR_CALLBACKS],
			properties.OnProcessorInvoke,
			retryConfig
		)
	end
end

function BaseQueuePrototype:IsMainServer()
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)

	return properties[INDEX_SERVER_ROLE] == MAIN_SERVER
end

function BaseQueuePrototype:GetMainServerId(): string?
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)
	return properties[INDEX_MAIN_SERVER_ID]
end

function BaseQueuePrototype:SetReadCount(readCount: number)
	local properties = getQueueProperties(self)
	if type(readCount) ~= "number" then error("Read count must be a number.", 2) end
	if readCount <= 0 then error("Read count must be greater than 0.", 2) end
	if readCount > MAX_MEMORY_STORE_READ_COUNT then
		logMessage(`Read count {readCount} exceeds MemoryStore limit of {MAX_MEMORY_STORE_READ_COUNT}. Clamping value.`, LOG_WARNING, true)
		readCount = MAX_MEMORY_STORE_READ_COUNT
	end
	properties.ReadCount = readCount
end

function BaseQueuePrototype:SetMaxReadPerInterval(maxReadPerInterval: number)
	local properties = getQueueProperties(self)
	if type(maxReadPerInterval) ~= "number" then error("Max read per interval must be a number.", 2) end
	if maxReadPerInterval ~= NO_LIMIT and maxReadPerInterval < 1 then error("Invalid max read per interval.", 2) end
	properties.MaxReadPerInterval = maxReadPerInterval
end

function BaseQueuePrototype:SetPollInterval(pollInterval: number)
	local properties = getQueueProperties(self)
	if type(pollInterval) ~= "number" then error("Poll interval must be a number.", 2) end
	if pollInterval <= 0 then error("Poll interval must be greater than 0.", 2) end
	properties.PollInterval = pollInterval
end

function BaseQueuePrototype:SetBatchEnabled(shouldBatch: boolean)
	local properties = getQueueProperties(self)
	if type(shouldBatch) ~= "boolean" then error("Batch enabled must be a boolean.", 2) end
	properties.BatchEnabled = shouldBatch
end

function BaseQueuePrototype:SetBatchWaitTime(waitTime: number)
	local properties = getQueueProperties(self)
	if type(waitTime) ~= "number" then error("Batch wait time must be a number.", 2) end
	properties.BatchWaitTime = waitTime
end

function BaseQueuePrototype:SetItemExpirationTime(expiration: number)
	local properties = getQueueProperties(self)
	if type(expiration) ~= "number" then error("Item expiration time must be a number.", 2) end
	if expiration <= 0 then error("Item expiration time must be greater than 0.", 2) end
	properties.ItemExpirationTime = expiration
end

function BaseQueuePrototype:SetCanBeMainServer(canBeMainServer: boolean)
	local properties = getQueueProperties(self)
	if type(canBeMainServer) ~= "boolean" then error("Can be main server must be a boolean.", 2) end
	properties.CanBeMainServer = canBeMainServer

	if not canBeMainServer and (properties[INDEX_SERVER_ROLE] == MAIN_SERVER) then
		logMessage(`[{self.ClassName}][{self.InstanceId}] CanBeMainServer set to false. Releasing main server lock.`, LOG_TRACE)
		self:ReleaseLock(true)
	end
end

function BaseQueuePrototype:SetAutomaticShutdown(automaticShutdown: boolean)
	local properties = getQueueProperties(self)
	if type(automaticShutdown) ~= "boolean" then error("Automatic shutdown must be a boolean.", 2) end
	properties.AutomaticShutdown = automaticShutdown
end

function BaseQueuePrototype:SubscribeToCustomMessages<U>(callback: (message: U) -> ()): DisconnectFunction
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)

	local customMessageCallbacks = properties[INDEX_CUSTOM_MESSAGE_CALLBACKS] :: Callbacks<U>
	table.insert(customMessageCallbacks, callback)
	logMessage(`[{self.ClassName}][{self.InstanceId}] Subscribed to custom messages.`, LOG_TRACE)

	local disconnected = false
	return function()
		if disconnected then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Callback already disconnected.`, LOG_WARNING, true)
			return
		end

		local index = table.find(customMessageCallbacks, callback)
		if index then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Unsubscribing from custom messages.`, LOG_TRACE)
			table.remove(customMessageCallbacks, index)
		end

		disconnected = true
		logMessage(`[{self.ClassName}][{self.InstanceId}] Unsubscribed from custom messages.`, LOG_TRACE)
	end
end

function BaseQueuePrototype:PublishCustomMessage<U>(message: U, retryConfig: RetryConfig?): boolean
	local properties = getQueueProperties(self)
	checkInit(properties[INDEX_INITIALIZED], 2)

	logMessage(`[{self.ClassName}][{self.InstanceId}] Publishing custom message.`, LOG_TRACE)
	local success = publishMessage(QUEUE_CHANGES_TOPIC:format(properties.ClassName), {
		Action = "Custom" :: "Custom",
		InstanceId = properties.InstanceId,
		Data = message,
	}, retryConfig)

	if success then
		logMessage(`[{self.ClassName}][{self.InstanceId}] Custom message published successfully.`, LOG_TRACE)
	else
		logMessage(`[{self.ClassName}][{self.InstanceId}] Failed to publish custom message.`, LOG_NETWORK_ISSUE)
	end

	return success
end

function BaseQueuePrototype:Shutdown(retryConfig: RetryConfig?)
	local properties: InternalBaseProperties & InternalDistributedQueueProperties = getQueueProperties(self)
	logMessage(`[{self.ClassName}][{self.InstanceId}] Shutting down...`, LOG_TRACE)

	local index = table.find(ActiveSessionQueues, self)
	if index then table.remove(ActiveSessionQueues, index) end

	if properties[INDEX_SUBSCRIPTION] then
		properties[INDEX_SUBSCRIPTION]:Disconnect()
		properties[INDEX_SUBSCRIPTION] = nil
	end

	if properties[INDEX_UPDATE_FLAG] then task.cancel(properties[INDEX_UPDATE_FLAG]) end

	local serverRole = properties[INDEX_SERVER_ROLE]
	if serverRole == MAIN_SERVER then
		logMessage(`[{self.ClassName}][{self.InstanceId}] This server is the main server. Releasing main server lock.`, LOG_TRACE)
		self:ReleaseLock(true, retryConfig)
	elseif serverRole == PROCESSOR_SERVER then
		logMessage(`[{self.ClassName}][{self.InstanceId}] This server is a processor. Releasing processor lock.`, LOG_TRACE)
		self:ReleaseLock(false, retryConfig)
	else
		logMessage(`[{self.ClassName}][{self.InstanceId}] This server is non-processor. No lock to release.`, LOG_TRACE)
	end

	local entryName = `{properties.ClassName}_{properties.InstanceId}`
	BaseQueueMap[entryName] = nil
	ProxyMap[self] = nil

	logMessage(`[{properties.ClassName}][{properties.InstanceId}] Shutdown complete.`, LOG_INFO)
	properties.IsDestroyed = true
	table.freeze(properties :: {})
	table.freeze(properties[INDEX_METATABLE] :: {})
end

table.freeze(BaseQueuePrototype)
table.freeze(BaseQueueMetatable)

local MessageHandler = {
	["ServerReleased"] = function(self: userdata, messageData: ServerReleasedMessage)
		local properties = getQueueProperties(self)
		local instanceId = properties.InstanceId

		if messageData.LastServerId == ServerId then return end

		if properties.ClassName == "DistributedQueue" then
			if not properties.CanBeProcessor or self:IsActiveProcessor() then return end
			-- A slot has opened up. Try to take it.
			logMessage(`[DistributedQueue][{instanceId}] Received release message. Checking for available processor slots.`, LOG_TRACE)
			self:UpdateSession(nil)
		else
			if not properties.CanBeMainServer or self:IsMainServer() then return end
			-- CentralizedQueue: a main lock was released; try to take over
			logMessage(`[CentralizedQueue][{instanceId}] Main lock released. Attempting takeover...`, LOG_TRACE)
			self:UpdateSession(nil)
		end
	end,

	["RallyServerCount"] = function(self: userdata, messageData: RallyServerCountMessage)
		local properties = getQueueProperties(self)
		local instanceId = properties.InstanceId

		-- This is a rally message to count active servers.
		logMessage(`[DistributedQueue][{instanceId}] Received rally message.`, LOG_TRACE)
		local isMainServer = properties[INDEX_SERVER_ROLE] == MAIN_SERVER
		local isMessageFromMainServer = messageData.FromMainServer

		-- Ignore rally messages from the main server if this is the main server,
		-- or if this isn't main server and the message is to the main server.
		if isMainServer == isMessageFromMainServer then return end

		if isMessageFromMainServer then
			-- This is a rally message from the main server. Update server count.
			for _, thread in properties[INDEX_RALLY_THREADS] do
				task.defer(thread, nil)
			end
			table.clear(properties[INDEX_RALLY_THREADS]) -- Clear the rally threads list.

			local rallyKey = RALLY_KEY:format(properties.ClassName, instanceId)
			local thread, resumer: thread

			thread = task.spawn(function()
				local success, errorMsg: string =
					retryAsync(GLOBAL_SERVER_DATASTORE.IncrementAsync, GLOBAL_SERVER_DATASTORE, rallyKey, 1, nil, nil)

				task.cancel(resumer)
				if not success then
					logMessage(`[DistributedQueue][{instanceId}] Failed to increment rally count: {errorMsg}`, LOG_NETWORK_ISSUE)
				else
					logMessage(`[DistributedQueue][{instanceId}] Rally count incremented successfully.`, LOG_TRACE)
				end
			end)

			resumer = task.delay(RALLY_SERVER_COUNT_TIMEOUT, task.cancel, thread)
		else
			-- This is a request to the main server to count active servers.
			self:GetActiveServerCount(false, nil)
		end
	end,

	["UpdateServerCount"] = function(self: userdata, messageData: UpdateServerCountMessage)
		local properties = getQueueProperties(self)
		local instanceId = properties.InstanceId

		-- This is a message from the main server to update the active server count.
		logMessage(`[DistributedQueue][{instanceId}] Received update server count message.`, LOG_TRACE)
		local activeServerCount = messageData.ServerCount
		logMessage(`[DistributedQueue][{instanceId}] Received active server count: {activeServerCount}.`, LOG_TRACE)

		properties[INDEX_SERVER_COUNT] = activeServerCount
		properties[INDEX_RALLY_LAST_UPDATE] = os.time() -- Update the last rally time.

		for _, thread in properties[INDEX_RALLY_THREADS] do
			task.defer(thread, activeServerCount)
		end
		table.clear(properties[INDEX_RALLY_THREADS]) -- Clear the rally threads list.
	end,

	["Custom"] = function(self: userdata, messageData: CustomMessage<any>)
		local properties = getQueueProperties(self)
		local instanceId = properties.InstanceId

		logMessage(`[DistributedQueue][{instanceId}] Received custom message.`, LOG_TRACE)

		local customMessageCallbacks = properties[INDEX_CUSTOM_MESSAGE_CALLBACKS]
		if #customMessageCallbacks == 0 then
			logMessage(`[DistributedQueue][{instanceId}] No custom message callbacks registered.`, LOG_TRACE, true)
			return
		end

		logMessage(`[DistributedQueue][{instanceId}] Executing {#customMessageCallbacks} custom message callbacks.`, LOG_TRACE)
		for _, callback in customMessageCallbacks do
			task.spawn(callback, messageData.Data)
		end
	end,

	["ProcessHint"] = function(self: userdata, messageData: ProcessHintMessage)
		local properties = getQueueProperties(self)
		if messageData.InstanceId ~= properties.InstanceId then return end

		-- Only wake if this server can process the indicated queue
		if properties.ClassName == "CentralizedQueue" then
			if properties[INDEX_SERVER_ROLE] ~= MAIN_SERVER then return end
			-- Nudge the update thread by processing once
			processQueue(
				properties,
				properties[INDEX_MEMORY_STORE_QUEUE],
				properties[INDEX_PRIMARY_CALLBACKS],
				properties.OnMainInvoke,
				nil
			)
		else -- DistributedQueue
			if messageData.Queue == "Primary" then
				if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then
					processQueue(
						properties,
						properties[INDEX_MEMORY_STORE_QUEUE],
						properties[INDEX_PRIMARY_CALLBACKS],
						properties.OnMainInvoke,
						nil
					)
				end
			else -- Processor queue
				if properties[INDEX_SERVER_ROLE] ~= NON_PROCESSOR_SERVER then
					processQueue(
						properties,
						properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE],
						properties[INDEX_PROCESSOR_CALLBACKS],
						properties.OnProcessorInvoke,
						nil
					)
				end
			end
		end
	end,
}

--// Constructors \\--

-- Internal function to create a new base queue object, or return an existing one.
local function createBaseQueue<T>(
	instanceId: string,
	className: string
): (BaseQueue<userdata>, InternalBaseProperties & InternalDistributedQueueProperties)
	if ServerShutdownInProgress then error("Cannot create new queue while server shutdown is in progress.", 3) end

	if type(instanceId) ~= "string" then error("InstanceId must be a string.", 3) end
	if #instanceId > MAX_INSTANCE_ID_LENGTH then
		error(`InstanceId "{instanceId}" exceeds maximum length of {MAX_INSTANCE_ID_LENGTH} characters.`, 3)
	end

	local entryName = `{className}_{instanceId}`
	logMessage(`Creating new {className} with instanceId "{instanceId}".`, LOG_TRACE)

	local proxy = newproxy(true)
	local proxyMetatable = getmetatable(proxy)
	local properties = table.clone(BASE_QUEUE_TEMPLATE) :: InternalBaseProperties & InternalDistributedQueueProperties

	if instanceId then properties.InstanceId = instanceId end
	properties.ClassName = className
	properties[INDEX_METATABLE] = proxyMetatable
	properties[INDEX_RALLY_THREADS] = {}
	properties[INDEX_CUSTOM_MESSAGE_CALLBACKS] = {}
	properties[INDEX_ROLE_CHANGED_CALLBACKS] = {}

	BaseQueueMap[entryName] = proxy
	ProxyMap[proxy] = properties

	for key, value in ClassMetatable :: { [string]: (...T) -> () } do
		proxyMetatable[key] = value
	end

	return proxy, properties
end

--// Subclasses \\--

local DistributedQueuePrototype = {}

do -- DistributedQueue
	--[[
		A DistributedQueue allows multiple servers to process items concurrently.
		Each server can add items to the queue, and a specific number of servers (processors)
		can process them.  The queue is managed using MemoryStoreService.  Servers can become
		processors based on a defined concurrency limit.

		A single "main" server is elected among the processors. Only this main server can
		approve new servers to become processors.  This prevents a race condition where multiple
		servers might try to become processors simultaneously, ensuring the total number of
		processors does not exceed the specified limit.
	]]

	setmetatable(DistributedQueuePrototype, BaseQueueMetatable)

	-- Atomically sets a server as a processor in the MemoryStore lock.
	local function createProcessor(memoryStoreQueue: MemoryStoreSortedMap, serverId: string, instanceId: string): (boolean, boolean)
		local success, becameProcessor: boolean = retryAsync(
			memoryStoreQueue.UpdateAsync,
			memoryStoreQueue,
			serverId,
			function(value): (boolean?, number?)
				if value then
					return nil, nil
				else
					return true, os.time()
				end
			end,
			SESSION_TIMEOUT
		)

		if not success then
			logMessage(
				`[DistributedQueue][{instanceId}] Failed to create processor for server {serverId}: {becameProcessor}`,
				LOG_NETWORK_ISSUE
			)
			return false, false
		end

		logMessage(`[DistributedQueue][{instanceId}] Server {serverId} is now a processor.`, LOG_TRACE)
		return true, becameProcessor
	end

	local function getProcessorDistributionQueue(instanceId: string): MemoryStoreQueue
		local memoryStoreQueue =
			MemoryStoreService:GetQueue(MEMORY_STORE_PROCESSOR_DISTRIBUTION_QUEUE_FORMAT:format(instanceId), INVISIBILITY_TIMEOUT)
		return memoryStoreQueue
	end

	local function getProcessorList(
		memoryStoreSortedMap: MemoryStoreSortedMap,
		instanceId: string,
		count: number,
		allOrNothing: boolean?,
		exclusiveLowerBound: SortedMapItem?,
		callback: (({ SortedMapItem }) -> boolean)?
	): { SortedMapItem } | false
		local items: { SortedMapItem } = {}
		local nItems = 0

		while count > nItems do
			local readCount = count and math.min(count - nItems, MAX_MEMORY_STORE_GET_RANGE_COUNT) or MAX_MEMORY_STORE_GET_RANGE_COUNT

			local success, nextItems: { SortedMapItem } = retryAsync(
				memoryStoreSortedMap.GetRangeAsync,
				memoryStoreSortedMap,
				Enum.SortDirection.Ascending,
				readCount,
				exclusiveLowerBound,
				nil
			)

			if not success then
				logMessage(`[DistributedQueue][{instanceId}] Failed to get additional active processors: {nextItems}`, LOG_NETWORK_ISSUE)
				return if allOrNothing then false else items
			end

			local nNextItems = #nextItems
			if nNextItems == 0 then break end -- No more items to process.
			if callback and callback(nextItems) == false then break end
			table.move(nextItems, 1, nNextItems, nItems + 1, items)

			nItems = nItems + nNextItems
			if nNextItems ~= readCount then break end -- No more items to process.
			exclusiveLowerBound = nextItems[nNextItems]
		end

		return items
	end

	local function distributeProcessors(
		processorDistributionQueue: MemoryStoreQueue,
		instanceId: string,
		maxQueueProcessor: number,
		memoryStoreLock: MemoryStoreSortedMap
	)
		local getSizeSuccess, processorCount: number = retryAsync(memoryStoreLock.GetSizeAsync, memoryStoreLock)
		if not getSizeSuccess then
			logMessage(`[DistributedQueue][{instanceId}] Failed to get processor count: {processorCount}`, LOG_NETWORK_ISSUE)
			return false
		end

		logMessage(`[DistributedQueue][{instanceId}] Current processor count: {processorCount}`, LOG_TRACE)
		if processorCount == maxQueueProcessor then
			logMessage(`[DistributedQueue][{instanceId}] Maximum processor limit reached ({maxQueueProcessor}).`, LOG_TRACE)
			return true -- No need to add more processors.
		end

		if processorCount > maxQueueProcessor then -- This can happen if MaxProcessorCount was reduced.
			-- If the processor count exceeds the maximum limit, we need to evict some processors
			logMessage(
				`[DistributedQueue][{instanceId}] Processor count ({processorCount}) exceeds maximum limit ({maxQueueProcessor}).`,
				LOG_INFO
			)

			local excessProcessors = processorCount - maxQueueProcessor
			logMessage(`[DistributedQueue][{instanceId}] Evicting {excessProcessors} processors.`, LOG_TRACE)

			local function evictProcessor(processorsToEvict: { SortedMapItem })
				for _, processor in processorsToEvict do
					local processorId = processor.key
					publishMessage(processorId, {
						Action = "EvictProcessor" :: "EvictProcessor",
						InstanceId = instanceId,
					})
				end

				return true
			end

			local processorsList =
				getProcessorList(memoryStoreLock, instanceId, excessProcessors, nil, nil, evictProcessor) :: { SortedMapItem }
			logMessage(`[DistributedQueue][{instanceId}] Found {#processorsList} processors to evict.`, LOG_TRACE)

			return true
		else
			logMessage(`[DistributedQueue][{instanceId}] Processor count is below maximum limit.`, LOG_TRACE)

			local leftoverProcessors = maxQueueProcessor - processorCount
			logMessage(`[DistributedQueue][{instanceId}] Attempting to add {leftoverProcessors} more processors.`, LOG_TRACE)

			local processedProcessor = 0
			local processingProcessor = 0

			while processedProcessor < leftoverProcessors do
				local readAmount = math.min(MAX_MEMORY_STORE_READ_COUNT, leftoverProcessors - processedProcessor)

				local success, items: { any }?, id: string? =
					retryAsync(processorDistributionQueue.ReadAsync, processorDistributionQueue, readAmount, false, 0)

				if not success then
					logMessage(
						`[DistributedQueue][{instanceId}] Failed to read from processor distribution queue: {items}`,
						LOG_NETWORK_ISSUE
					)
					return false -- Exit on read failure.
				end

				if not (items and id) then
					logMessage(`[DistributedQueue][{instanceId}] No items read from processor distribution queue.`, LOG_TRACE)
					return true -- Queue may be empty, no more processors to process.
				end

				local nItems = #items
				if nItems == 0 then return true end -- Queue is empty.

				processingProcessor += nItems

				-- If read is successful, permanently remove the items to prevent reprocessing.
				local removeSuccess, removeError: string? =
					retryAsync(processorDistributionQueue.RemoveAsync, processorDistributionQueue, id)
				if not removeSuccess then
					logMessage(
						`[DistributedQueue][{instanceId}] Failed to remove items from queue after reading. Items may be processed again. Error: {removeError}`,
						LOG_NETWORK_ISSUE
					)
					return false -- Exit on remove failure.
				end

				local mainThread = coroutine.running() -- Capture the main thread to resume later.

				local function processItem(serverId: string)
					local createProcessorSuccess, becameProcessor = createProcessor(memoryStoreLock, serverId, instanceId)
					processingProcessor -= 1

					if createProcessorSuccess then
						if becameProcessor then
							logMessage(`[DistributedQueue][{instanceId}] Successfully created processor for server {serverId}.`, LOG_TRACE)
							publishMessage(serverId, {
								Action = "CreateProcessor" :: "CreateProcessor",
								ServerId = serverId,
								InstanceId = instanceId,
							}, nil)
							processedProcessor += 1 -- Increment the count of successfully processed servers.
						else
							logMessage(`[DistributedQueue][{instanceId}] Server {serverId} is already a processor.`, LOG_INFO)
						end
					else
						logMessage(`[DistributedQueue][{instanceId}] Failed to create processor for server {serverId}.`, LOG_NETWORK_ISSUE)
					end

					if processingProcessor == 0 then
						logMessage(`[DistributedQueue][{instanceId}] All processors processed. Resuming main thread.`, LOG_TRACE)
						coroutine.resume(mainThread) -- Resume the main thread to continue processing.
					end
				end

				for _, serverId in items do
					task.spawn(processItem, serverId)
				end

				if processingProcessor > 0 then coroutine.yield() end

				-- If we read fewer items than requested, it indicates the queue is now empty.
				if nItems < readAmount then return true end
			end

			return true -- Successfully distributed processors.
		end
	end

	local function startProcessorDistributionThread(properties: InternalBaseProperties & InternalDistributedQueueProperties)
		if properties[INDEX_DISTRIBUTION_THREAD] then return end -- Avoid starting multiple threads
		if properties.MaxQueueProcessor == NO_LIMIT then
			logMessage(
				`[DistributedQueue][{properties.InstanceId}] No limit on queue processors. Distribution thread not started.`,
				LOG_WARNING,
				true
			)
			return
		end

		-- Only the main server can start the distribution thread.
		if properties[INDEX_SERVER_ROLE] ~= MAIN_SERVER then
			logMessage(
				`[DistributedQueue][{properties.InstanceId}] This server is not the main server. Cannot start distribution thread.`,
				LOG_WARNING,
				true
			)
			return
		end

		logMessage(`[DistributedQueue][{properties.InstanceId}] Starting processor distribution thread.`, LOG_TRACE)
		properties[INDEX_DISTRIBUTION_THREAD] = task.spawn(function()
			local processorDistributionQueue = getProcessorDistributionQueue(properties.InstanceId)
			while true do
				task.wait(SESSION_REFRESH_INTERVAL)
				distributeProcessors(
					processorDistributionQueue,
					properties.InstanceId,
					properties.MaxQueueProcessor,
					properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreSortedMap
				)
			end
		end)
	end

	local function stopProcessorDistributionThread(properties: BaseProperties & InternalDistributedQueueProperties)
		local distributionThread = properties[INDEX_DISTRIBUTION_THREAD]
		if distributionThread then
			task.cancel(distributionThread)
			properties[INDEX_DISTRIBUTION_THREAD] = nil
			logMessage(`[DistributedQueue][{properties.InstanceId}] Stopping processor distribution thread.`, LOG_TRACE)
		end
	end

	local function becomeMainServer(properties: InternalBaseProperties & InternalDistributedQueueProperties): ()
		local previousRole = properties[INDEX_SERVER_ROLE]
		if previousRole == MAIN_SERVER then
			logMessage(`[DistributedQueue][{properties.InstanceId}] Already the main server.`, LOG_WARNING, true)
			return
		end

		if properties.MaxQueueProcessor == NO_LIMIT then
			logMessage(
				`[DistributedQueue][{properties.InstanceId}] No limit on queue processors. Cannot become main server.`,
				LOG_WARNING,
				true
			)
			return
		end

		if not properties.CanBeMainServer then
			logMessage(
				`[DistributedQueue][{properties.InstanceId}] Cannot become main server. CanBeMainServer is false.`,
				LOG_WARNING,
				true
			)
			return
		end

		setServerRole(properties, MAIN_SERVER)
		properties[INDEX_MAIN_SERVER_ID] = ServerId

		if not properties.AutomateLifecycle then
			logMessage(
				`[DistributedQueue][{properties.InstanceId}] Lifecycle automation is disabled. Not starting update thread.`,
				LOG_TRACE
			)
			return
		end

		if previousRole == NON_PROCESSOR_SERVER then startUpdateThread(properties) end
		startProcessorDistributionThread(properties)
	end

	local function updateMainServerLock(
		properties: InternalBaseProperties & InternalDistributedQueueProperties,
		retryConfig: RetryConfig?
	): (boolean, (MainLockInfo | string)?, boolean)
		local memoryStoreLock = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreSortedMap
		local releaseLock = false

		local updateSuccess, updateResult: (MainLockInfo | string)? = retryAsyncWithConfig(
			memoryStoreLock.UpdateAsync,
			retryConfig,
			memoryStoreLock,
			MAIN_SERVER_LOCK_NAME,
			function(value: MainLockInfo?): MainLockInfo?
				if not properties.CanBeMainServer then
					releaseLock = true
					return nil -- Abort update, this server cannot be main.
				end

				if not value or value[INDEX_MAIN_SERVER_LOCK] == ServerId then
					return {
						[INDEX_MAIN_SERVER_LOCK] = ServerId,
						[INDEX_MAX_QUEUE_PROCESSOR] = properties.MaxQueueProcessor,
					}
				end

				properties.MaxQueueProcessor = value[INDEX_MAX_QUEUE_PROCESSOR] :: number
				return nil -- Abort update, another server took the lock.
			end,
			SESSION_TIMEOUT
		)

		return updateSuccess, updateResult, releaseLock
	end

	function DistributedQueuePrototype:AddToProcessorQueue<T>(
		value: T,
		priority: number?,
		expirationTime: number?,
		retryConfig: RetryConfig?
	): boolean
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)
		checkValue(value, 2)

		-- Use the dedicated processor queue
		local queue = properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE] :: MemoryStoreQueue
		logMessage(`[{self.ClassName}][{self.InstanceId}] Adding item to PROCESSOR queue.`, LOG_TRACE)

		local success, errorMsg: string? = retryAsyncWithConfig(
			queue.AddAsync,
			retryConfig,
			queue,
			{ value },
			expirationTime or properties.ItemExpirationTime,
			priority or DEFAULT_QUEUE_PRIORITY
		)
		if success then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Item added to PROCESSOR queue successfully.`, LOG_TRACE)
			publishProcessHintIfBelowBatch(getQueueProperties(self), "Processor", retryConfig)
		else
			logMessage(`[{self.ClassName}][{self.InstanceId}] Failed to add item to PROCESSOR queue: {errorMsg}`, LOG_NETWORK_ISSUE)
		end

		return success
	end

	function DistributedQueuePrototype:InvokeProcessor<T>(
		value: T,
		priority: number?,
		expirationTime: number?,
		retryConfig: RetryConfig?
	): (boolean, any)
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)
		checkValue(value, 2)

		-- Use the dedicated processor queue
		local queue = properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE] :: MemoryStoreQueue
		logMessage(`[{self.ClassName}][{self.InstanceId}] Adding item to PROCESSOR queue.`, LOG_TRACE)

		local duration = expirationTime or properties.ItemExpirationTime
		local requestId = generateRequestId()

		local addSuccess, errorMsg: string? = retryAsyncWithConfig(
			queue.AddAsync,
			retryConfig,
			queue,
			{ value, { ServerId, requestId, os.time() + duration } },
			duration,
			priority or DEFAULT_QUEUE_PRIORITY
		)
		if addSuccess then
			logMessage(`[{self.ClassName}][{self.InstanceId}] Item added to PROCESSOR invoke queue successfully.`, LOG_TRACE)
			publishProcessHintIfBelowBatch(getQueueProperties(self), "Processor", retryConfig)
		else
			logMessage(`[{self.ClassName}][{self.InstanceId}] Failed to add item to PROCESSOR invoke queue: {errorMsg}`, LOG_NETWORK_ISSUE)
		end

		if not ResponseReaderThread then updateResponseReader() end

		local requestThread = coroutine.running()
		InvokeThreads[requestId] = requestThread

		local timeoutThread
		timeoutThread = task.delay(duration, function()
			timeoutThread = nil
			coroutine.resume(requestThread, false, "Timeout")
		end)

		local invokeSuccess: boolean, result: any = coroutine.yield()
		if timeoutThread then task.cancel(timeoutThread) end

		if not invokeSuccess then
			logMessage(`[{self.ClassName}][{self.InstanceId}] InvokeProcessor failed or timed out: {result}`, LOG_WARNING)
			InvokeThreads[requestId] = nil
			return false, result
		end

		return invokeSuccess, result
	end

	function DistributedQueuePrototype:AddProcessorCallback<T>(callback: Callback<T>): () -> ()
		local properties = getQueueProperties(self)
		local callbacks = properties[INDEX_PROCESSOR_CALLBACKS] :: Callbacks<T>

		logMessage(`[{self.ClassName}][{self.InstanceId}] Registering a new processor callback.`, LOG_TRACE)
		table.insert(callbacks, callback)

		local disconnected = false
		return function()
			if disconnected then
				logMessage(`[{self.ClassName}][{self.InstanceId}] Proccessor callback already disconnected.`, LOG_WARNING, true)
				return
			end

			local index = table.find(callbacks, callback)
			if index then
				logMessage(`[{self.ClassName}][{self.InstanceId}] Disconnecting a processor callback.`, LOG_TRACE)
				table.remove(callbacks, index)
			end

			disconnected = true
		end
	end

	function DistributedQueuePrototype:UpdateProcessorDistribution()
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		if properties[INDEX_SERVER_ROLE] ~= MAIN_SERVER then
			logMessage(
				`[{self.ClassName}][{properties.InstanceId}] This server is not the main server. Cannot update distribution.`,
				LOG_WARNING,
				true
			)
			return false
		end

		return distributeProcessors(
			getProcessorDistributionQueue(properties.InstanceId),
			properties.InstanceId,
			properties.MaxQueueProcessor,
			properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreSortedMap
		)
	end

	function DistributedQueuePrototype:IsActiveProcessor()
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		return (properties[INDEX_SERVER_ROLE] ~= NON_PROCESSOR_SERVER)
	end

	function DistributedQueuePrototype:GetActiveProcessorCount(): number | false
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		logMessage(`[{self.ClassName}][{properties.InstanceId}] Getting active processor count...`, LOG_TRACE)

		local memoryStoreLock = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreSortedMap
		local success, count: number = retryAsync(memoryStoreLock.GetSizeAsync, memoryStoreLock)
		if not success then
			logMessage(`[{self.ClassName}][{properties.InstanceId}] Failed to get active processor count: {count}`, LOG_NETWORK_ISSUE)
			return false
		end

		return count
	end

	function DistributedQueuePrototype:GetActiveProcessorList(count: number?, allOrNothing: boolean?): { string } | false
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		local memoryStoreLock = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreSortedMap
		local processorList = getProcessorList(memoryStoreLock, properties.InstanceId, count or math.huge, allOrNothing)

		if not processorList then
			logMessage(`[DistributedQueue][{properties.InstanceId}] Failed to get active processor list.`, LOG_NETWORK_ISSUE)
			return false
		end

		local activeProcessors = {}
		for _, item in processorList do
			table.insert(activeProcessors, item.key) -- Extract the server ID from each SortedMapItem.
		end
		logMessage(
			`[DistributedQueue][{properties.InstanceId}] Active processor list retrieved: {#activeProcessors} processors.`,
			LOG_TRACE
		)
		return activeProcessors
	end

	function DistributedQueuePrototype:UpdateMaxQueueProcessor(concurrency: number)
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		if type(concurrency) ~= "number" then error("Concurrency must be a number.", 2) end
		if concurrency == NO_LIMIT then error("Concurrency cannot be set to -1.", 2) end
		if concurrency < 1 then error("Invalid Concurrency. Must be >= 1.", 2) end
		if properties.MaxQueueProcessor == NO_LIMIT then
			logMessage(
				`[{self.ClassName}][{properties.InstanceId}] Cannot update max queue processor. No limit was set.`,
				LOG_WARNING,
				true
			)
			return false
		end

		if properties[INDEX_SERVER_ROLE] ~= MAIN_SERVER then
			logMessage(
				`[{self.ClassName}][{properties.InstanceId}] This server is not the main server. Cannot update max queue processor.`,
				LOG_WARNING,
				true
			)
			return false
		end

		local previousThread = properties[INDEX_UPDATE_MAX_PROCESSOR_THREAD] :: thread?
		if previousThread then task.cancel(previousThread) end

		properties[INDEX_UPDATE_MAX_PROCESSOR_THREAD] = coroutine.running()

		local instanceId = properties.InstanceId
		local updateSuccess, updateResult, releaseLock = updateMainServerLock(properties)

		if releaseLock then
			logMessage(`[DistributedQueue][{instanceId}] This server cannot be the main server. Releasing lock.`, LOG_TRACE)
			self:ReleaseLock(true, nil) -- Relinquish role if it cannot be main server.
			properties[INDEX_UPDATE_MAX_PROCESSOR_THREAD] = false -- Reset the update flag.
			return true
		end

		-- Refresh successful.
		if updateSuccess and updateResult then
			logMessage(`[DistributedQueue][{instanceId}] Successfully refreshed main server lock.`, LOG_TRACE)

			if not properties.CanBeMainServer then
				logMessage(`[DistributedQueue][{instanceId}] This server is not eligible to be the main server.`, LOG_TRACE)
				self:ReleaseLock(true, nil) -- If this server cannot be main, release the lock.
				properties[INDEX_UPDATE_MAX_PROCESSOR_THREAD] = false -- Reset the update flag.
				return true
			end
		end

		properties.MaxQueueProcessor = concurrency
		logMessage(`[{self.ClassName}][{properties.InstanceId}] Max queue processor updated to {concurrency}.`, LOG_TRACE)

		task.spawn(function()
			local publishSuccess = publishMessage(DISTRIBUTED_QUEUE_CHANGES_TOPIC, {
				Action = "UpdateMaxQueueProcessor" :: "UpdateMaxQueueProcessor",
				InstanceId = properties.InstanceId,
				MaxQueueProcessor = concurrency,
			})

			if not publishSuccess then
				logMessage(`[{self.ClassName}][{properties.InstanceId}] Failed to publish max queue processor update.`, LOG_NETWORK_ISSUE)
			end
		end)

		return true
	end

	function DistributedQueuePrototype:SetCanBeProcessor(canBeProcessor: boolean)
		local properties = getQueueProperties(self)
		if type(canBeProcessor) ~= "boolean" then error("Can be processor must be a boolean.", 2) end
		properties.CanBeProcessor = canBeProcessor
		if not canBeProcessor then
			properties.CanBeMainServer = false -- If a server cannot be a processor, it also cannot be the main server.
		end

		if not canBeProcessor and properties[INDEX_SERVER_ROLE] ~= NON_PROCESSOR_SERVER then
			logMessage(`[{self.ClassName}][{self.InstanceId}] CanBeProcessor set to false. Releasing processor lock.`, LOG_TRACE)
			self:ReleaseLock(true, nil)
		end
	end

	function DistributedQueuePrototype:SetProcessorCandidacyPriority(priority: number)
		local properties = getQueueProperties(self)
		if type(priority) ~= "number" then error("Processor candidacy priority must be a number.", 2) end
		properties.ProcessorCandidacyPriority = priority
	end

	function DistributedQueuePrototype:ReleaseLock(immediateRelease: boolean?, retryConfig: RetryConfig?)
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		local currentServerType = properties[INDEX_SERVER_ROLE]

		if currentServerType == NON_PROCESSOR_SERVER then
			logMessage("[DistributedQueue] This server is not an active processor. No lock to release.", LOG_WARNING, true)
			return
		end

		stopUpdateThread(properties)
		setServerRole(properties, NON_PROCESSOR_SERVER)

		if currentServerType == MAIN_SERVER then
			stopProcessorDistributionThread(properties)
			logMessage(`[{self.ClassName}][{self.InstanceId}] Releasing main server lock...`, LOG_TRACE)
		else
			logMessage(`[{self.ClassName}][{self.InstanceId}] Releasing processor lock...`, LOG_TRACE)
		end

		if immediateRelease == false then
			logMessage(
				`[{self.ClassName}][{self.InstanceId}] Lock ownership lost locally. Waiting for session to expire in MemoryStore.`,
				LOG_TRACE
			)
			return
		end

		if properties.MaxQueueProcessor == NO_LIMIT then
			logMessage("[DistributedQueue] No limit on queue processors. Lock release is not applicable.", LOG_TRACE)
			return
		end

		-- Immediately remove the lock from MemoryStore instead of waiting for it to expire.
		local memoryStore = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreHashMap
		local instanceId = properties.InstanceId

		if currentServerType == MAIN_SERVER then
			logMessage(`[{self.ClassName}][{instanceId}] Releasing main server lock...`, LOG_TRACE)
			-- Remove the main server lock from MemoryStore.
			local success = retryAsyncWithConfig(memoryStore.RemoveAsync, retryConfig, memoryStore, MAIN_SERVER_LOCK_NAME)
			if success then
				logMessage(`[{self.ClassName}][{instanceId}] Main server lock released.`, LOG_TRACE)

				-- Notify other servers via MessagingService that they can now attempt to claim the main server role.
				logMessage(`[{self.ClassName}][{instanceId}] Notifying other servers of main server release.`, LOG_TRACE)
				publishMessage(CENTRALIZED_QUEUE_CHANGES_TOPIC, {
					Action = "ServerReleased" :: "ServerReleased",
					InstanceId = instanceId,
					LastServerId = ServerId,
				}, retryConfig)
			else
				logMessage(
					`[{self.ClassName}][{instanceId}] Failed to remove main server lock from MemoryStore during release.`,
					LOG_NETWORK_ISSUE
				)
			end
		else -- currentServerType == PROCESSOR_SERVER
			logMessage(`[{self.ClassName}][{instanceId}] Releasing processor lock...`, LOG_TRACE)
			-- Remove the processor lock from MemoryStore.
			local success = retryAsyncWithConfig(memoryStore.RemoveAsync, retryConfig, memoryStore, ServerId)
			if success then
				logMessage(`[{self.ClassName}][{instanceId}] Processor lock released.`, LOG_TRACE)

				-- Notify other servers via MessagingService that this server has released its processor role.
				logMessage(`[{self.ClassName}][{instanceId}] Notifying other servers of processor slot availability.`, LOG_TRACE)
				publishMessage(DISTRIBUTED_QUEUE_CHANGES_TOPIC, {
					Action = "ServerReleased" :: "ServerReleased",
					LastServerId = ServerId,
					InstanceId = instanceId,
				}, retryConfig)
			else
				logMessage(
					`[{self.ClassName}][{instanceId}] Failed to remove processor lock from MemoryStore during release.`,
					LOG_NETWORK_ISSUE
				)
			end
		end
	end

	function DistributedQueuePrototype:SetLifecycleAutomation(automateLifecycle: boolean)
		local properties = getQueueProperties(self)
		if type(automateLifecycle) ~= "boolean" then error("Automate lifecycle must be a boolean.", 2) end

		local previousLifecycleAutomation = properties.AutomateLifecycle
		if automateLifecycle == previousLifecycleAutomation then
			logMessage(`[DistributedQueue][{properties.InstanceId}] Lifecycle automation already set to {automateLifecycle}.`, LOG_TRACE)
			return
		end

		properties.AutomateLifecycle = automateLifecycle

		if automateLifecycle then
			logMessage(`[DistributedQueue][{properties.InstanceId}] Lifecycle automation enabled.`, LOG_TRACE)
			if properties[INDEX_SERVER_ROLE] == PROCESSOR_SERVER then
				logMessage(`[DistributedQueue][{properties.InstanceId}] This server is a processor. Starting update thread.`, LOG_TRACE)
				startUpdateThread(properties)
			end
			if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then
				logMessage(
					`[DistributedQueue][{properties.InstanceId}] This server is the main server. Starting distribution thread.`,
					LOG_TRACE
				)
				startProcessorDistributionThread(properties)
			end
			local index = table.find(ActiveSessionQueues, self)
			if not index then
				logMessage(`[DistributedQueue][{properties.InstanceId}] Adding queue to active session queues.`, LOG_TRACE)
				table.insert(ActiveSessionQueues, self)
			end
		else
			logMessage(`[DistributedQueue][{properties.InstanceId}] Lifecycle automation disabled.`, LOG_TRACE)
			if properties[INDEX_SERVER_ROLE] == PROCESSOR_SERVER then
				logMessage(`[DistributedQueue][{properties.InstanceId}] This server is a processor. Stopping update thread.`, LOG_TRACE)
				stopUpdateThread(properties)
			end
			if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then
				logMessage(
					`[DistributedQueue][{properties.InstanceId}] This server is the main server. Stopping distribution thread.`,
					LOG_TRACE
				)
				stopProcessorDistributionThread(properties)
			end
			local index = table.find(ActiveSessionQueues, self)
			if index then
				logMessage(`[DistributedQueue][{properties.InstanceId}] Removing queue from active session queues.`, LOG_TRACE)
				table.remove(ActiveSessionQueues, index)
			end
		end
	end

	function DistributedQueuePrototype:UpdateSession(retryConfig: RetryConfig?): boolean
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		if properties[INDEX_UPDATE_FLAG] then
			logMessage(`[DistributedQueue][{properties.InstanceId}] Session is being updated.`, LOG_TRACE)
			return true -- Session is being updated
		end

		logMessage(`[DistributedQueue][{properties.InstanceId}] Updating session...`, LOG_TRACE)
		properties[INDEX_UPDATE_FLAG] = coroutine.running() -- Set the flag to prevent re-entrancy.

		local memoryStore = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreSortedMap
		local serverLevel = properties[INDEX_SERVER_ROLE]
		local instanceId = properties.InstanceId

		local maxQueueProcessor = properties.MaxQueueProcessor
		if maxQueueProcessor == NO_LIMIT then
			-- No limit on the number of servers processing this queue. This server will always process.
			logMessage(`[DistributedQueue][{instanceId}] No limit on queue processors. This server will always process.`, LOG_WARNING, true)
			properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
			return true
		end

		-- local releaseLock = false

		if serverLevel == MAIN_SERVER then
			if not properties.CanBeMainServer then
				logMessage(`[DistributedQueue][{instanceId}] This server cannot be the main server. Releasing lock.`, LOG_TRACE)
				self:ReleaseLock(true, retryConfig) -- Relinquish role if it cannot be main server.
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			-- This server is the main server. Attempt to refresh the lock.
			local success, updateResult, releaseLock = updateMainServerLock(properties, retryConfig)

			if releaseLock then
				logMessage(`[DistributedQueue][{instanceId}] This server cannot be the main server. Releasing lock.`, LOG_TRACE)
				self:ReleaseLock(true, retryConfig) -- Relinquish role if it cannot be main server.
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			-- Refresh successful.
			if success and updateResult then
				logMessage(`[DistributedQueue][{instanceId}] Successfully refreshed main server lock.`, LOG_TRACE)

				if not properties.CanBeMainServer then
					logMessage(`[DistributedQueue][{instanceId}] This server is not eligible to be the main server.`, LOG_TRACE)
					self:ReleaseLock(true) -- If this server cannot be main, release the lock.
				end

				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			logMessage(`[DistributedQueue][{instanceId}] Failed to refresh main server lock. Relinquishing role.`, LOG_INFO)
			-- If the atomic update fails, this server must assume it has lost the lock.
			self:ReleaseLock(false, retryConfig)
			properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
			return false
		end

		if properties.CanBeMainServer then
			-- Check on the main server, is it still active?
			local success, updateResult = updateMainServerLock(properties, retryConfig)

			if not success then
				logMessage(`[DistributedQueue][{instanceId}] Failed to check main server status.`, LOG_NETWORK_ISSUE)
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return false
			end

			if updateResult then
				logMessage(`[DistributedQueue][{instanceId}] Successfully became the main processor.`, LOG_INFO)
				if not properties.CanBeMainServer then
					logMessage(`[DistributedQueue][{instanceId}] This server cannot be a processor. Releasing lock.`, LOG_TRACE)
					setServerRole(properties, MAIN_SERVER)
					self:ReleaseLock(true, retryConfig) -- Relinquish role if it cannot be a processor.
					properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
					return true
				end

				becomeMainServer(properties)
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end
		end

		if serverLevel == PROCESSOR_SERVER then
			if not properties.CanBeProcessor then
				logMessage(`[DistributedQueue][{instanceId}] This server cannot be a processor. Releasing lock.`, LOG_WARNING)
				self:ReleaseLock(true) -- Relinquish role if it cannot be a processor.
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			local releaseLock = false

			-- This server is a regular processor. Attempt to refresh the lock.
			local success, updateResult: boolean = retryAsyncWithConfig(
				memoryStore.UpdateAsync,
				retryConfig,
				memoryStore,
				ServerId,
				function(value): boolean?
					if not properties.CanBeProcessor then
						releaseLock = true
						return nil -- Abort update, this server cannot be a processor.
					end

					if value then return true end -- Lock exists, refresh it.
					return nil -- Lock expired, abort refresh.
				end,
				SESSION_TIMEOUT
			)

			if releaseLock then
				logMessage(`[DistributedQueue][{instanceId}] This server cannot be a processor. Releasing lock.`, LOG_TRACE)
				self:ReleaseLock(true, retryConfig) -- Relinquish role if it cannot be a processor.
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			if success and updateResult then
				logMessage(`[DistributedQueue][{instanceId}] Successfully refreshed processor lock.`, LOG_TRACE)

				if not properties.CanBeProcessor then
					logMessage(`[DistributedQueue][{instanceId}] This server is not eligible to be a processor.`, LOG_TRACE)
					self:ReleaseLock(true) -- If this server cannot be a processor, release the lock.
				end

				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			logMessage(
				`[DistributedQueue][{instanceId}] Session expired or failed to refresh. This server is no longer a processor.`,
				LOG_INFO
			)
			self:ReleaseLock(success, retryConfig) -- If refresh failed due to network, don't publish release.

			properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
			return false
		elseif serverLevel == NON_PROCESSOR_SERVER then
			-- This server is not a processor. Check if it can become one.
			if not properties.CanBeProcessor then
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end -- Not eligible to be a processor.

			local getSizeSuccess, currentProcessorsAmount: number = retryAsyncWithConfig(memoryStore.GetSizeAsync, retryConfig, memoryStore)
			if not getSizeSuccess then
				logMessage(`[DistributedQueue][{instanceId}] Failed to get current processor count.`, LOG_NETWORK_ISSUE)
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return false
			end

			-- If there are no active processors, attempt to become the main processor.
			if currentProcessorsAmount == 0 and properties.CanBeMainServer then
				logMessage(`[DistributedQueue][{instanceId}] No active processors. Attempting to become main processor.`, LOG_TRACE)
				local success, updateResult = updateMainServerLock(properties, retryConfig)

				if not success then
					logMessage(`[DistributedQueue][{instanceId}] Failed to become main processor: {updateResult}`, LOG_NETWORK_ISSUE)
					properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
					return false
				end

				if updateResult then
					logMessage(`[DistributedQueue][{instanceId}] Successfully became the main processor.`, LOG_INFO)

					if not properties.CanBeMainServer then
						logMessage(`[DistributedQueue][{instanceId}] This server cannot be a processor. Releasing lock.`, LOG_TRACE)
						setServerRole(properties, MAIN_SERVER)
						self:ReleaseLock(true, retryConfig) -- Relinquish role if it cannot be a processor.
						properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
						return true
					end

					becomeMainServer(properties)
					properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
					return true
				else
					logMessage(`[DistributedQueue][{instanceId}] Another server is already the main processor.`, LOG_TRACE)
				end
			end

			-- If capacity is full, do nothing.
			if currentProcessorsAmount >= maxQueueProcessor then
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			-- Request to become a processor.
			logMessage(`[DistributedQueue][{instanceId}] Requesting to become a processor...`, LOG_TRACE)
			local processorDistributionQueue = getProcessorDistributionQueue(instanceId)

			local success, errorMsg: string? = retryAsyncWithConfig(
				processorDistributionQueue.AddAsync,
				retryConfig,
				processorDistributionQueue,
				ServerId,
				SESSION_REFRESH_INTERVAL,
				properties.ProcessorCandidacyPriority
			)
			if not success then
				logMessage(`[DistributedQueue][{instanceId}] Failed to request processor role: {errorMsg}`, LOG_NETWORK_ISSUE)
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return false
			end
		end
		properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
		return true
	end

	function DistributedQueuePrototype:Init(retryConfig: RetryConfig?): boolean
		local properties = getQueueProperties(self)
		if properties[INDEX_INITIALIZED] then
			logMessage(`[DistributedQueue][{properties.InstanceId}] DistributedQueue is already initialized.`, LOG_WARNING, true)
			return false
		end
		logMessage(`[DistributedQueue][{properties.InstanceId}] Initializing.`, LOG_TRACE)
		properties[INDEX_INITIALIZED] = true

		if not ServerSubscription then
			initServerSubscription()
			if not ServerSubscription then
				properties[INDEX_INITIALIZED] = false -- Reset initialization state.
				return false
			end
		end

		if properties.MaxQueueProcessor == NO_LIMIT then
			-- No limit on processors. Every server can process.
			if properties.CanBeProcessor then
				logMessage(
					`[DistributedQueue][{properties.InstanceId}] No limit on queue processors. This server will process items.`,
					LOG_TRACE
				)
				becomeProcessorServer(properties)
			else
				logMessage(
					`[DistributedQueue][{properties.InstanceId}] No limit on queue processors. This server will not process items, as it cannot be processor.`,
					LOG_TRACE
				)
			end
			return true
		end

		local instanceId = properties.InstanceId

		-- Subscribe to messages for faster state changes.
		local success, subscription: RBXScriptConnection = subscribeToTopic(
			DISTRIBUTED_QUEUE_CHANGES_TOPIC,
			function(message: Message)
				local messageData = message.Data
				if messageData.InstanceId ~= instanceId then return end -- Ignore messages for other instances.

				if messageData.Action == "UpdateMaxQueueProcessor" then
					if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then return end
					-- Update the maximum number of processors allowed.
					local newMax = messageData.MaxQueueProcessor
					properties.MaxQueueProcessor = newMax
					logMessage(`[DistributedQueue][{instanceId}] MaxQueueProcessor updated to {newMax}.`, LOG_TRACE)
				else
					local handlerFunction = MessageHandler[messageData.Action] :: (any, any) -> ()

					if not handlerFunction then
						logMessage(`[DistributedQueue][{instanceId}] Received unknown message action: {messageData.Action}`, LOG_WARNING)
						return
					end

					handlerFunction(self, messageData)
				end
			end,
			retryConfig
		)

		if not success then
			logMessage(
				`[DistributedQueue][{instanceId}] Failed to subscribe to DistributedQueue changes: {subscription}`,
				LOG_NETWORK_ISSUE
			)
			properties[INDEX_INITIALIZED] = false -- Reset initialization state.
			return false
		end

		properties[INDEX_SUBSCRIPTION] = subscription -- Store the subscription for later cleanup.

		if properties.AutomateLifecycle then
			logMessage(`[CentralizedQueue][{instanceId}] Lifecycle automation is enabled. Starting session update.`, LOG_TRACE)
			-- Immediately try to become the main server on initialization.
			task.spawn(DistributedQueuePrototype.UpdateSession, self)
			-- Start a persistent thread to periodically refresh the session lock.
			table.insert(ActiveSessionQueues :: any, self :: {})
		end

		logMessage(`[DistributedQueue][{instanceId}] Initialized successfully.`, LOG_TRACE)
		return true
	end
end

local CentralizedQueuePrototype = {}

do -- CentralizedQueue
	--[[
		A CentralizedQueue is a queue where a single "main" server is elected to process all items.
		This is useful for tasks that must not be run in parallel. Other servers can add items
		to this queue, but only the elected main server will read and process them.
	]]

	setmetatable(CentralizedQueuePrototype, BaseQueueMetatable)

	local function becomeMainServer(properties: InternalBaseProperties): ()
		if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then
			logMessage(`[CentralizedQueue][{properties.InstanceId}] Already the main server.`, LOG_WARNING, true)
			return
		end

		if not properties.CanBeMainServer then
			logMessage(
				`[CentralizedQueue][{properties.InstanceId}] Cannot become main server. CanBeMainServer is false.`,
				LOG_WARNING,
				true
			)
			return
		end

		setServerRole(properties, MAIN_SERVER)
		properties[INDEX_MAIN_SERVER_ID] = ServerId -- Mark this server as the main server.
		if properties.AutomateLifecycle then
			logMessage(`[CentralizedQueue][{properties.InstanceId}] Lifecycle automation is enabled. Starting update thread.`, LOG_TRACE)
			startUpdateThread(properties :: any)
		else
			logMessage(
				`[CentralizedQueue][{properties.InstanceId}] Lifecycle automation is disabled. Not starting update thread.`,
				LOG_TRACE
			)
		end
	end

	function CentralizedQueuePrototype:ReleaseLock(immediateRelease: boolean?, retryConfig: RetryConfig?)
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		if properties[INDEX_SERVER_ROLE] ~= MAIN_SERVER then
			logMessage(
				`[CentralizedQueue][{properties.InstanceId}] Attempted to release lock, but this is not the main server.`,
				LOG_WARNING,
				true
			)
			return
		end

		stopUpdateThread(properties)
		setServerRole(properties, NON_PROCESSOR_SERVER) -- Reset server role to non-processor
		properties[INDEX_MAIN_SERVER_ID] = nil

		if immediateRelease == false then
			logMessage(
				`[CentralizedQueue][{properties.InstanceId}] Lock ownership lost locally. Waiting for session to expire in MemoryStore.`,
				LOG_TRACE
			)
			return
		end

		logMessage(`[CentralizedQueue][{properties.InstanceId}] Releasing main server lock...`, LOG_TRACE)
		local memoryStore = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreHashMap
		local instanceId = properties.InstanceId
		local success, errorMsg: string? = retryAsyncWithConfig(memoryStore.RemoveAsync, retryConfig, memoryStore, MAIN_SERVER_LOCK_NAME)
		if success then
			logMessage(`[CentralizedQueue][{instanceId}] Main server lock released.`, LOG_TRACE)

			-- Notify other servers that they can now attempt to claim the main server role.
			logMessage(`[CentralizedQueue][{instanceId}] Notifying other servers of main server release.`, LOG_TRACE)
			publishMessage(CENTRALIZED_QUEUE_CHANGES_TOPIC, {
				Action = "ServerReleased" :: "ServerReleased",
				InstanceId = instanceId,
				LastServerId = ServerId,
			}, retryConfig)
		else
			logMessage(
				`[CentralizedQueue][{instanceId}] Failed to remove main server lock from MemoryStore during release: {errorMsg}`,
				LOG_NETWORK_ISSUE
			)
		end
	end

	-- Attempts to claim or refresh the main server lock using a transactional update.
	-- This function is the core of the main server election process.
	function CentralizedQueuePrototype:UpdateSession(retryConfig: RetryConfig?): boolean
		local properties = getQueueProperties(self)
		checkInit(properties[INDEX_INITIALIZED], 2)

		if properties[INDEX_UPDATE_FLAG] then
			logMessage(`[CentralizedQueue][{properties.InstanceId}] Session is being updated.`, LOG_TRACE)
			return true -- Session is being updated
		end

		properties[INDEX_UPDATE_FLAG] = coroutine.running() -- Set the flag to prevent re-entrancy.

		local memoryStore = properties[INDEX_MEMORY_STORE_LOCK] :: MemoryStoreHashMap
		local instanceId = properties.InstanceId

		if not properties.CanBeMainServer then -- Not eligible to be main server.
			logMessage(`[CentralizedQueue][{instanceId}] This server cannot be the main server.`, LOG_TRACE)
			properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
			return true
		end

		local currentMainServerId: string
		local releaseLock = false

		local wasMainServer = self:IsMainServer()

		-- UpdateAsync provides an atomic way to read and write the MAIN_SERVER_LOCK_NAME key.
		local success, errorMsg: string = retryAsyncWithConfig(
			memoryStore.UpdateAsync,
			retryConfig,
			memoryStore,
			MAIN_SERVER_LOCK_NAME,
			function(value): string?
				currentMainServerId = value or ServerId

				if not properties.CanBeMainServer then
					releaseLock = true
					return nil -- Abort update, this server cannot be main.
				end

				-- If no server is main, or if this server is already main, claim/refresh the lock.
				if not value or value == ServerId then return ServerId end

				-- Otherwise, another server holds the lock. Do not change it.
				return nil -- Abort the update operation.
			end,
			SESSION_TIMEOUT
		)

		if wasMainServer and releaseLock then
			logMessage(`[CentralizedQueue][{instanceId}] This server cannot be the main server. Releasing lock.`, LOG_TRACE)
			-- Relinquish role if it cannot be main server.
			-- Publish a message only if the lock wasn't held by other server.
			self:ReleaseLock(currentMainServerId == ServerId, retryConfig)
			properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
			return true
		end

		if not success then
			logMessage(`[CentralizedQueue][{instanceId}] Failed to update session lock: {errorMsg}`, LOG_NETWORK_ISSUE)
			if wasMainServer then self:ReleaseLock(false, retryConfig) end
			properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
			return false
		end

		-- Update local state based on the outcome.
		local isMainServer = currentMainServerId == ServerId

		if isMainServer and not wasMainServer then
			logMessage(`[CentralizedQueue][{instanceId}] This server has become the main server.`, LOG_INFO)

			if not properties.CanBeMainServer then
				logMessage(`[CentralizedQueue][{instanceId}] This server cannot be the main server. Releasing lock.`, LOG_TRACE)
				setServerRole(properties, MAIN_SERVER) -- Mark this server as the main server.
				self:ReleaseLock(true, retryConfig) -- Relinquish role if it cannot be main server.
				properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
				return true
			end

			becomeMainServer(properties)
		elseif not isMainServer then
			if wasMainServer then
				logMessage(`[CentralizedQueue][{instanceId}] This server has lost its main server status.`, LOG_INFO)
				self:ReleaseLock(false, retryConfig)
			else
				properties[INDEX_MAIN_SERVER_ID] = currentMainServerId
			end
		end

		properties[INDEX_UPDATE_FLAG] = false -- Reset the update flag.
		return true
	end

	function CentralizedQueuePrototype:SetLifecycleAutomation(automateLifecycle: boolean)
		local properties = getQueueProperties(self)
		if type(automateLifecycle) ~= "boolean" then error("AutomateLifecycle must be a boolean.", 2) end

		local previousLifecycleAutomation = properties.AutomateLifecycle
		if automateLifecycle == previousLifecycleAutomation then
			logMessage(`[CentralizedQueue][{properties.InstanceId}] Lifecycle automation already set to {automateLifecycle}.`, LOG_TRACE)
			return
		end

		properties.AutomateLifecycle = automateLifecycle
		if automateLifecycle then
			logMessage(`[CentralizedQueue][{properties.InstanceId}] Lifecycle automation enabled.`, LOG_TRACE)
			if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then startUpdateThread(properties) end
			local index = table.find(ActiveSessionQueues, self)
			if not index then
				table.insert(ActiveSessionQueues, self) -- Add to active session queues if not already present.
			end
		else
			logMessage(`[CentralizedQueue][{properties.InstanceId}] Lifecycle automation disabled.`, LOG_TRACE)
			if properties[INDEX_SERVER_ROLE] == MAIN_SERVER then stopUpdateThread(properties) end
			local index = table.find(ActiveSessionQueues, self)
			if index then
				table.remove(ActiveSessionQueues, index) -- Remove from active session queues.
			end
		end
	end

	function CentralizedQueuePrototype:Init(retryConfig: RetryConfig?)
		local properties = getQueueProperties(self)
		if properties[INDEX_INITIALIZED] then
			logMessage(`[CentralizedQueue][{properties.InstanceId}] CentralizedQueue is already initialized.`, LOG_WARNING, true)
			return false
		end
		logMessage(`[CentralizedQueue][{properties.InstanceId}] Initializing.`, LOG_TRACE)
		properties[INDEX_INITIALIZED] = true

		if not ServerSubscription then
			initServerSubscription()
			if not ServerSubscription then
				properties[INDEX_INITIALIZED] = false -- Reset initialization state.
				return false
			end
		end

		local instanceId = properties.InstanceId
		-- Subscribe to messages indicating the main server lock has been released.
		-- This allows for a faster takeover than waiting for the session lock to expire.
		local success, subscription: RBXScriptConnection = subscribeToTopic(
			CENTRALIZED_QUEUE_CHANGES_TOPIC,
			function(message: Message)
				local messageData = message.Data
				if messageData.InstanceId ~= instanceId then return end
				local handlerFunction = MessageHandler[messageData.Action :: any] :: (any, any) -> ()

				if not handlerFunction then
					logMessage(`[CentralizedQueue][{instanceId}] Received unknown message action: {messageData.Action}`, LOG_WARNING)
					return
				end

				handlerFunction(self, messageData)
			end,
			retryConfig
		)

		if not success then
			logMessage(`[CentralizedQueue][{instanceId}] Failed to subscribe to CentralizedQueue changes: {subscription}`, LOG_INFO)
			properties[INDEX_INITIALIZED] = false
			return false
		end

		properties[INDEX_SUBSCRIPTION] = subscription -- Store the subscription for later cleanup.

		if properties.AutomateLifecycle then
			logMessage(`[CentralizedQueue][{instanceId}] Lifecycle automation is enabled. Starting session update.`, LOG_TRACE)
			-- Immediately try to become the main server on initialization.
			task.spawn(CentralizedQueuePrototype.UpdateSession, self)
			-- Start a persistent thread to periodically refresh the session lock.
			table.insert(ActiveSessionQueues :: any, self :: {})
		end

		logMessage(`[CentralizedQueue][{instanceId}] Initialized successfully.`, LOG_TRACE)
		return true
	end
end

--// Global Update & Shutdown Hooks \\--

-- This background thread periodically calls UpdateSession for all active queues
-- to refresh locks and handle state transitions.
local GlobalSessionUpdateThread = task.spawn(function()
	while true do
		task.wait(SESSION_REFRESH_INTERVAL)
		logMessage(`[CentralizedServer] Periodically refreshing session locks for {#ActiveSessionQueues} active queues.`, LOG_TRACE)
		for _, queue in ActiveSessionQueues do
			task.spawn(queue.UpdateSession, queue, nil)
		end
	end
end)

-- Ensures graceful shutdown by releasing all held locks when the server shuts down.
Constructor.BindToClose = function()
	if ServerShutdownInProgress then return end
	ServerShutdownInProgress = true

	-- Stop the global session updater immediately so no more UpdateSession calls run during shutdown.
	if GlobalSessionUpdateThread then task.cancel(GlobalSessionUpdateThread) end

	-- Disconnect the global server subscription (server-wide MessagingService listener).
	if ServerSubscription then
		ServerSubscription:Disconnect()
		ServerSubscription = nil
	end

	-- Defensive: ensure any remaining per-queue MessagingService subscriptions are disconnected
	-- (covers queues that opted out of AutomaticShutdown or were not in ActiveSessionQueues).
	if AUTOMATIC_SUBSCRIPTION_DISCONNECT_BY_DEFAULT then
		for _, queue in BaseQueueMap do
			local properties = getQueueProperties(queue)
			local sub = properties[INDEX_SUBSCRIPTION]
			if sub then
				sub:Disconnect()
				properties[INDEX_SUBSCRIPTION] = nil
			end
		end
	end

	if #ActiveSessionQueues == 0 then
		logMessage("[CentralizedServer] No active queues. BindToClose cleanup complete.", LOG_TRACE)
		return
	end
	logMessage(`[CentralizedServer] Server shutting down. Releasing locks for {#ActiveSessionQueues} active queues.`, LOG_TRACE)

	local nThreads = #ActiveSessionQueues
	local mainThread = coroutine.running()

	local function shutdownQueue(queue)
		local queueName = tostring(queue)
		if queue.AutomaticShutdown == false then
			logMessage(`[CentralizedServer] Queue {queueName} is set to not automatically shut down. Skipping shutdown.`, LOG_TRACE)
		else
			logMessage(`[CentralizedServer] Shutting down queue {queueName}.`, LOG_TRACE)
			queue:Shutdown(nil)
			logMessage(`[CentralizedServer] Queue {queueName} has been shut down.`, LOG_TRACE)
		end

		nThreads -= 1
		if nThreads > 0 then return end
		logMessage("[CentralizedServer] All shutdown threads completed.", LOG_TRACE)
		-- coroutine.resume(mainThread) -- Resume the main thread to continue shutdown.
		task.spawn(mainThread) -- Using task.spawn as using coroutine.resume will not finish game:BindToClose() properly.
	end

	for _, queue in ActiveSessionQueues do
		task.defer(shutdownQueue, queue)
	end

	-- Wait for all shutdown threads to complete.
	if nThreads > 0 then
		logMessage("[CentralizedServer] Waiting for all shutdown threads to complete...", LOG_TRACE)
		coroutine.yield()
	end

	logMessage("[CentralizedServer] All queues have been shut down.", LOG_INFO)
end

game:BindToClose(Constructor.BindToClose)

--// Constructor \\--

Constructor.CreateCentralizedQueue = function(instanceId: string?): CentralizedQueue
	local id = instanceId or DEFAULT_QUEUE_INSTANCE_ID
	local entryName = `CentralizedQueue_{id}`
	local existingQueue = BaseQueueMap[entryName]

	if existingQueue then
		logMessage(`CentralizedQueue with instanceId "{id}" already exists. Using existing instance.`, LOG_WARNING, true)
		return existingQueue :: CentralizedQueue
	end

	local proxy, properties = createBaseQueue(id, "CentralizedQueue")
	properties[INDEX_PROTOTYPE] = CentralizedQueuePrototype
	properties[INDEX_PRIMARY_CALLBACKS] = {} :: Callbacks<any>
	properties[INDEX_SERVER_ROLE] = NON_PROCESSOR_SERVER -- Start as a non-processor
	properties[INDEX_MEMORY_STORE_LOCK] = MemoryStoreService:GetHashMap(MEMORY_STORE_LOCK_FORMAT:format(properties.ClassName, id) :: string)
	properties[INDEX_MEMORY_STORE_QUEUE] =
		MemoryStoreService:GetQueue(MEMORY_STORE_PRIMARY_TASK_QUEUE_FORMAT:format(properties.ClassName, id), INVISIBILITY_TIMEOUT)

	return proxy :: CentralizedQueue
end

Constructor.CreateDistributedQueue = function(instanceId: string?, defaultMaxQueueProcessor: number?): DistributedQueue
	local id = instanceId or DEFAULT_QUEUE_INSTANCE_ID
	local entryName = `DistributedQueue_{id}`
	local existingQueue = BaseQueueMap[entryName]

	if existingQueue then
		logMessage(`DistributedQueue with instanceId "{id}" already exists. Using existing instance.`, LOG_WARNING, true)
		return existingQueue :: DistributedQueue
	end

	local proxy, properties = createBaseQueue(id, "DistributedQueue")

	properties[INDEX_PROTOTYPE] = DistributedQueuePrototype
	properties[INDEX_PRIMARY_CALLBACKS] = {} :: Callbacks<any>
	properties[INDEX_PROCESSOR_CALLBACKS] = {} :: Callbacks<any>
	properties[INDEX_MEMORY_STORE_LOCK] =
		MemoryStoreService:GetSortedMap(MEMORY_STORE_LOCK_FORMAT:format(properties.ClassName, id) :: string)
	properties[INDEX_MEMORY_STORE_QUEUE] =
		MemoryStoreService:GetQueue(MEMORY_STORE_PRIMARY_TASK_QUEUE_FORMAT:format(properties.ClassName, id), INVISIBILITY_TIMEOUT)
	properties[INDEX_MEMORY_STORE_PROCESSOR_QUEUE] =
		MemoryStoreService:GetQueue(MEMORY_STORE_PROCESSOR_TASK_QUEUE_FORMAT:format(properties.ClassName, id), INVISIBILITY_TIMEOUT)
	properties[INDEX_SERVER_ROLE] = NON_PROCESSOR_SERVER -- Start as a non-processor

	properties.MaxQueueProcessor = defaultMaxQueueProcessor or DEFAULT_MAX_QUEUE_PROCESSOR
	properties.CanBeProcessor = DEFAULT_CAN_BE_PROCESSOR
	properties.ProcessorCandidacyPriority = DEFAULT_PROCESSOR_CANDIDACY_PRIORITY

	return proxy :: DistributedQueue
end

Constructor.SetServerId = function(serverId: string)
	-- Set the server ID for the current server.
	if type(serverId) ~= "string" then error("Server ID must be a string.", 2) end
	if serverId == "" then error("Server ID cannot be an empty string.", 2) end

	if ServerSubscription then error("[Constructor] Cannot set ServerId after a queue has been initialized.", 2) end

	ServerId = serverId
	logMessage(`[Constructor] Server ID set to {serverId}.`, LOG_TRACE)
end

Constructor.SetRetryableErrors = function(errors: { string })
	-- Set the retryable errors for the retryAsync function.
	if type(errors) ~= "table" then error("Expected a table of retryable errors.", 2) end
	if getmetatable(errors :: any) ~= nil then error("Retryable errors must be a plain table without metatable.", 2) end

	for _, value in errors do
		if type(value) ~= "string" then error("Retryable errors must be an array of string.", 2) end
	end

	RetryableNetworkErrors = errors
	logMessage("[Constructor] Retryable errors set successfully.", LOG_TRACE)
end

Constructor.SetLogSuppression = function(level: number, suppress: boolean?)
	-- Suppress logging for the specified severity level.
	if type(level) ~= "number" then error("Log level must be a number.", 2) end
	if level < 1 or level > 5 or level // 1 ~= level then error("Log level must be an integer between 1 and 5.", 2) end

	SuppressedLogLevels[level] = suppress ~= false
	logMessage(`[Constructor] Log level {level} suppresion state: {suppress ~= false}.`, LOG_TRACE)
end

Constructor.AddLogCallback = function(callback: (message: string, severity: number) -> ())
	-- Add a callback to be called on every log message.
	if type(callback) ~= "function" then error("Log callback must be a function.", 2) end

	table.insert(LogCallbacks, callback)
	logMessage("[Constructor] Log callback added successfully.", LOG_TRACE)

	local disconnected = false
	return function()
		if disconnected then
			logMessage("[Constructor] Log callback already disconnected.", LOG_WARNING, true)
			return
		end

		local index = table.find(LogCallbacks, callback)
		if index then
			logMessage("[Constructor] Disconnecting log callback.", LOG_TRACE)
			table.remove(LogCallbacks, index)
		end

		disconnected = true
	end
end

--// Return \\--

return table.freeze(Constructor) :: Constructor
