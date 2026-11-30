--!native

--[[
	AnalyticsUtils.luau
	
	A collection of statistical and analytical utilities for Axon.
	Provides tools for quantile estimation, statistical calculations,
	and data analysis using streaming algorithms.
	
	Last Modified: November 7, 2025
--]]

--!strict

--// Types \\--

-- Centroid structure
type Centroid = {
	--[1]: number, -- mean
	--[2]: number, -- weight
	[number]: any,
}

-- TDigest structure
type TDigest = {
	--[1]: number, -- compression
	--[2]: number, -- totalWeight
	--[3]: number, -- t-digest state (sorted/unsorted)
	--[4]: array -- centroids: { Centroid }[]
	[number]: any,
}

-- HDR Histogram structure
type HdrHistogram = {
	--[1]: number, -- lowestTrackableValue
	--[2]: number, -- highestTrackableValue
	--[3]: number, -- significantFigures
	--[4]: number, -- unitMagnitude
	--[5]: number, -- subBucketHalfCountMagnitude
	--[6]: number, -- subBucketCount
	--[7]: number, -- subBucketHalfCount
	--[8]: number, -- subBucketMask
	--[9]: number, -- bucketCount
	--[10]: number, -- minValue
	--[11]: number, -- maxValue
	--[12]: number, -- totalCount
	--[13]: number, -- countsLength
	--[14]: { number }, -- counts array
	--[15]: number?, -- startTimeStampMsec
	--[16]: number?, -- endTimeStampMsec
	--[17]: string?, -- tag
	[number]: any,
}

-- HDR Histogram Iterator Value
type HdrIteratorValue = {
	valueIteratedTo: number,
	countAtThisValue: number,
	countAddedInThisIterStep: number,
	totalCountToThisValue: number,
	percentileLevelIteratedTo: number,
}

type AnalyticsUtils = {

	--[[===================================================================================]]

	--[[
		Creates a new t-digest data structure for streaming quantile estimation.
		
		The t-digest summarizes data distributions using a configurable number of centroids.
		Higher compression values provide better accuracy at the cost of more memory.
		
		@param compression - Compression parameter (δ), default 100. Controls accuracy vs memory.
							Higher values = more accurate but more memory usage.
		@param allocationFactor - Memory allocation multiplier, default 5. 
							maxSize = compression * allocationFactor
		@return A new TDigest structure
		
		Example:
			local digest = AnalyticsUtils.CreateTDigest(100, 5) -- Creates digest with max 500 centroids
	]]
	CreateTDigest: (compression: number?, allocationFactor: number?) -> TDigest,

	--[[
		Deserializes a t-digest from a buffer.
		
		Reconstructs a TDigest structure from a previously serialized buffer.
		Supports both f32 and f64 precision formats.
		
		@param TDigestBuffer - The buffer containing serialized t-digest data
		@param allocationFactor - Memory allocation multiplier, default 5. 
							maxSize = compression * allocationFactor
		@return The deserialized TDigest structure
		
		@throws Error if buffer is invalid
		
		Example:
			local digest = AnalyticsUtils.CreateTDigestFromBuffer(myBuffer)
	]]
	CreateTDigestFromBuffer: (buffer: buffer, allocationFactor: number?) -> TDigest,

	--[[===================================================================================]]

	--[[
		Adds a centroid to a TDigest data structure.
		
		A centroid represents a cluster of data points with a value (mean) and weight (count).
		This function is used to incrementally update the TDigest sketch for approximate
		quantile estimation.
		
		@param TDigest - The t-digest structure to update
		@param value - The numerical value of the centroid to add
		@param weight - Optional weight (count) for the centroid. Defaults to 1 if not provided
		@param sort - Optional flag to maintain sorted order of centroids after adding. Defaults to false.

		Note: This bypass online merging.
	]]
	TDigestAddCentroid: (TDigest: TDigest, value: number, weight: number?, sort: boolean?) -> (),

	--[[
		Batch adds multiple centroids to the t-digest.
		
		This convenience function adds multiple centroids at once with optional automatic
		compression. This is more efficient than calling TDigestAddCentroid repeatedly when
		you have many values to add.
		
		@param TDigest - The t-digest structure to update
		@param values - An array of numeric values to add
		
		Note: All values are assumed to have weight 1.
		Note: This bypass online merging.
		
		Example:
			local data = {1.5, 2.3, 4.7, 3.2, 5.1}
			AnalyticsUtils.TDigestBatchAddCentroids(digest, data)
	]]
	TDigestBatchAddCentroids: (TDigest: TDigest, values: { number }) -> (),

	--[[===================================================================================]]

	--[[
		Adds a value to the t-digest assuming t-digest is sorted.
		
		This function performs online merging as values are inserted, maintaining
		the sorted invariant and immediately attempting to merge with nearby centroids.
		
		When a value is equidistant from two centroids, both are considered as candidates
		and one is randomly selected, which helps break data patterns for better distribution.
		
		@param TDigest - The t-digest structure to update
		@param value - The numeric value to add
		@param weight - Optional weight for the value. Defaults to 1 if not provided
		
		Example:
			AnalyticsUtils.TDigestAddValue(digest, value)
			AnalyticsUtils.TDigestAddValue(digest, value, 2.5) -- with weight
	]]
	TDigestAddValue: (TDigest: TDigest, value: number, weight: number?) -> (),

	--[[
		Batch adds multiple values to the t-digest.
		
		This convenience function adds multiple values at once with optional automatic
		compression. This is more efficient than calling TDigestAddValue repeatedly when
		you have many values to add. It also shuffles the input values to improve distribution.
		Values will be merged online and maintain sorted order.
		
		@param TDigest - The t-digest structure to update
		@param values - An array of numeric values to add
		@param shuffle - Optional flag to shuffle values before adding to improve distribution. Defaults to true.
		
		Note: All values are assumed to have weight 1.
		
		Example:
			local data = {1.5, 2.3, 4.7, 3.2, 5.1}
			AnalyticsUtils.TDigestBatchAddValues(digest, data)
	]]
	TDigestBatchAddValues: (TDigest: TDigest, values: { number }, shuffle: boolean?) -> (),

	--[[
		Compresses the t-digest by merging nearby centroids.
		
		This function reduces the number of centroids while maintaining accuracy
		by merging centroids according to the scaling function k(q, δ). Centroids
		at extreme quantiles are preserved more aggressively than those in the middle.
		
		@param TDigest - The t-digest structure to compress
		
		Algorithm: 
		1. Sorts centroids by mean value (if not already sorted)
		2. Merges adjacent centroids when both conditions are met:
		- k-values are within 1 unit (maintains quantile accuracy)
		- Combined weight doesn't exceed threshold (4 * n * δ * q * (1-q))
		3. Preserves more centroids at extreme quantiles (tails)
		
		Note: This is a deterministic greedy algorithm. For the same set of centroids,
		it will always produce the same compressed result.
		
		Example:
			AnalyticsUtils.CompressTDigest(digest)
	]]
	TDigestCompress: (TDigest: TDigest) -> (),

	--[[
		Merges two t-digest structures into a new digest.
		
		Creates a new t-digest by combining all centroids from two existing digests
		and compressing them. This is useful for distributed computing scenarios where
		partial digests are computed independently and need to be combined.
		
		The resulting digest uses the compression and allocationFactor factor from the first digest.
		
		@param TDigest1 - The first t-digest to merge
		@param TDigest2 - The second t-digest to merge
		@return A new TDigest containing the merged data from both inputs
		
		Example:
			local digest1 = AnalyticsUtils.CreateTDigest()
			local digest2 = AnalyticsUtils.CreateTDigest()
			-- ... add data to both digests ...
			local combined = AnalyticsUtils.TDigestMerge(digest1, digest2)
	]]
	TDigestMerge: (TDigest1: TDigest, TDigest2: TDigest) -> TDigest,

	--[[
		Clears all centroids from the t-digest.
		
		Resets the t-digest to an empty state, removing all stored centroids
		and resetting the total weight to zero. The compression and max size
		parameters remain unchanged.
		
		@param TDigest - The t-digest structure to clear
		
		Example:
			AnalyticsUtils.TDigestClear(digest)
	]]
	TDigestClear: (TDigest: TDigest) -> (),

	--[[
		Sorts the centroids in the t-digest by their mean values.
		
		Ensures that the centroids are ordered from smallest to largest mean.
		This is important for accurate quantile estimation and merging operations.
		If the t-digest is already marked as sorted, this function does nothing.
		
		@param TDigest - The t-digest structure to sort
		
		Example:
			AnalyticsUtils.TDigestSort(digest)
	]]
	TDigestSort: (TDigest: TDigest) -> (),

	--[[===================================================================================]]

	--[[
		Estimates a quantile value from the t-digest.
		
		Returns the approximate value at the specified quantile position using
		linear interpolation between centroids. Common quantiles:
		- 0.5 = median
		- 0.25 = first quartile (Q1)
		- 0.75 = third quartile (Q3)
		- 0.95 = 95th percentile
		
		@param TDigest - The t-digest structure to query
		@param quantile - The quantile to estimate, must be in range [0, 1]
		@return The estimated value at the given quantile
		
		@throws Error if quantile is not in [0, 1]
		
		Example:
			local median = AnalyticsUtils.QuantileTDigest(digest, 0.5)
			local p95 = AnalyticsUtils.QuantileTDigest(digest, 0.95)
	]]
	QuantileTDigest: (TDigest: TDigest, quantile: number) -> number,

	--[[
		Computes the cumulative distribution function (CDF) for a given value.
		
		Returns the estimated probability that a random sample from the distribution
		is less than or equal to the given value. This is essentially F(x) where F
		denotes the CDF of the distribution.
		
		@param TDigest - The t-digest structure to query
		@param value - The value at which to evaluate the CDF
		@return A probability in [0, 1] representing the estimated CDF at the given value

		@throws Error if TDigest is empty
		
		Example:
			local prob = AnalyticsUtils.CDFTDigest(digest, 42.5)
			-- prob ≈ 0.75 means ~75% of data points are <= 42.5
	]]
	CDFTDigest: (TDigest: TDigest, value: number) -> number,

	--[[
		Computes the trimmed mean between two percentiles.
		
		Calculates the mean of the distribution between two percentile boundaries,
		effectively computing the average while excluding outliers outside the range.
		This is useful for robust statistics that are resistant to extreme values.
		
		@param TDigest - The t-digest structure to query
		@param percentileLow - Lower percentile boundary (0-100)
		@param percentileHigh - Upper percentile boundary (0-100), must be > percentileLow
		@return The mean of values between the two percentiles
		
		@throws Error if percentileLow >= percentileHigh or values not in [0, 100]
		
		Example:
			-- Compute mean of middle 50% of data (interquartile mean)
			local iqm = AnalyticsUtils.TrimmedMeanTDigest(digest, 25, 75)
			
			-- Compute mean excluding bottom and top 10%
			local trimmed = AnalyticsUtils.TrimmedMeanTDigest(digest, 10, 90)
	]]
	TrimmedMeanTDigest: (TDigest: TDigest, percentileLow: number, percentileHigh: number) -> number,

	--[[===================================================================================]]

	--[[
		Serializes a t-digest to a compact binary buffer format.
		
		Converts the t-digest structure into a portable binary format suitable for
		storage or network transmission. The format includes a header with metadata
		followed by centroid data.
		
		Buffer Format:
		- Byte 0: Combined flags (0x01 = f32, 0x02 = f64, 0x04 = sorted, 0x08 = unsorted)
		- Bytes 1-3: Compression value (24-bit)
		- Bytes 4-7: Total weight (32-bit)
		- Bytes 8+: Centroid data (mean + weight per centroid)
		
		@param TDigest - The t-digest structure to serialize
		@param precision - Precision for centroid means: "f32" (32-bit) or "f64" (64-bit), default "f32"
						f32: 8 bytes per centroid, f64: 12 bytes per centroid
		@return A buffer containing the serialized t-digest
		
		@throws Error if precision is not "f32" or "f64"
		
		Example:
			local buffer = AnalyticsUtils.SerializeTDigest(digest, "f32") -- Compact
			local bufferHD = AnalyticsUtils.SerializeTDigest(digest, "f64") -- High precision
	]]
	SerializeTDigest: (TDigest: TDigest, precision: "f32" | "f64") -> buffer,

	--[[===================================================================================]]

	--[[
		HDR HISTOGRAM FUNCTIONS
		
		High Dynamic Range (HDR) Histogram is a data structure designed for recording
		and analyzing value distributions with configurable precision across a wide
		dynamic range. It maintains a fixed cost in space and time.
		
		Key features:
		- Configurable value range and precision
		- Constant space overhead regardless of recorded value range
		- Low latency recording (typically < 10ns)
		- Accurate percentile calculation
		- Suitable for latency/response time measurements
	]]

	--[[===================================================================================]]

	--[[
		Creates a new HDR Histogram for recording value distributions.
		
		The histogram supports recording values from lowestTrackableValue to
		highestTrackableValue while maintaining the specified number of significant
		digits of precision throughout the range.
		
		For example, with significantFigures=3, values will be tracked with ≤0.1%
		quantization error across the entire range.
		
		@param lowestTrackableValue - Minimum value that can be distinguished from 0.
									Must be >= 1, will be rounded down to nearest power of 2.
		@param highestTrackableValue - Maximum value to track.
									Must be >= (2 * lowestTrackableValue).
		@param significantFigures - Number of significant decimal digits (1-5).
									Controls value resolution and separation.
									Higher = more precision but more memory.
		@return A new HdrHistogram structure
		
		@throws Error if parameters are invalid
		
		Example:
			-- Track response times from 1µs to 1 hour with 3 significant digits
			local hist = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)
	]]
	CreateHdrHistogram: (
		lowestTrackableValue: number,
		highestTrackableValue: number,
		significantFigures: number
	) -> HdrHistogram,

	--[[
		Decodes an HDR Histogram from a compressed/encoded buffer.
		
		Reconstructs a histogram from a previously encoded format. Supports
		standard HdrHistogram V2 compressed format.
		
		@param encodedBuffer - The buffer containing encoded histogram data
		@return The decoded HdrHistogram structure
		
		@throws Error if buffer is invalid or corrupted
		
		Example:
			local hist = AnalyticsUtils.DecodeHdrHistogram(buffer)
	]]
	DecodeHdrHistogram: (encodedBuffer: buffer) -> HdrHistogram,

	--[[===================================================================================]]

	--[[
		Records a value in the histogram.
		
		Increments the count for the bucket representing the given value.
		Values outside the trackable range will be rejected.
		
		@param histogram - The HdrHistogram to update
		@param value - The value to record (must be >= 0 and within trackable range)
		@param count - Optional count to add (defaults to 1)
		@return true if successful, false if value is out of range
		
		Example:
			AnalyticsUtils.HdrRecordValue(hist, 1500) -- Record single occurrence
			AnalyticsUtils.HdrRecordValue(hist, 2000, 5) -- Record 5 occurrences
	]]
	HdrRecordValue: (histogram: HdrHistogram, value: number, count: number?) -> boolean,

	--[[
		Records a value with coordinated omission correction.
		
		When measuring latency in a system, if a measurement takes longer than
		expected, you may miss other measurements that should have occurred.
		This method corrects for that by filling in assumed missing values.
		
		@param histogram - The HdrHistogram to update
		@param value - The observed value to record
		@param expectedInterval - Expected interval between measurements
		@param count - Optional count to add (defaults to 1)
		@return true if successful, false if value is out of range
		
		Example:
			-- If expecting measurements every 100ms but got 350ms
			AnalyticsUtils.HdrRecordCorrectedValue(hist, 350, 100)
			-- This will record: 350, 250, 150 (filling in the "missed" samples)
	]]
	HdrRecordCorrectedValue: (
		histogram: HdrHistogram,
		value: number,
		expectedInterval: number,
		count: number?
	) -> boolean,

	--[[===================================================================================]]

	--[[
		Gets the value at a specific percentile.
		
		Returns the approximate value at the specified percentile of the distribution.
		Common percentiles:
		- 50.0 = median
		- 95.0 = 95th percentile
		- 99.0 = 99th percentile
		- 99.9 = 99.9th percentile
		
		@param histogram - The HdrHistogram to query
		@param percentile - The percentile to query (0.0 to 100.0)
		@return The value at the given percentile
		
		@throws Error if percentile is not in valid range
		
		Example:
			local median = AnalyticsUtils.HdrGetValueAtPercentile(hist, 50.0)
			local p99 = AnalyticsUtils.HdrGetValueAtPercentile(hist, 99.0)
	]]
	HdrGetValueAtPercentile: (histogram: HdrHistogram, percentile: number) -> number,

	--[[
		Gets values for multiple percentiles efficiently.
		
		More efficient than calling HdrGetValueAtPercentile multiple times.
		Returns a dictionary mapping each percentile to its value.
		
		@param histogram - The HdrHistogram to query
		@param percentiles - Array of percentiles to query (0.0 to 100.0 each)
		@return Dictionary mapping percentile -> value
		
		Example:
			local values = AnalyticsUtils.HdrGetPercentileToValueDict(
				hist,
				{50, 90, 95, 99, 99.9}
			)
			print("Median:", values[50])
			print("P99:", values[99])
	]]
	HdrGetPercentileToValueDict: (histogram: HdrHistogram, percentiles: { number }) -> { [number]: number },

	--[[===================================================================================]]

	--[[
		Gets the count of recorded values at a specific value.
		
		@param histogram - The HdrHistogram to query
		@param value - The value to get count for
		@return The count at the specified value
		
		Example:
			local count = AnalyticsUtils.HdrGetCountAtValue(hist, 1000)
	]]
	HdrGetCountAtValue: (histogram: HdrHistogram, value: number) -> number,

	--[[
		Gets the total count of all recorded values.
		
		@param histogram - The HdrHistogram to query
		@return The total count of all recorded values
		
		Example:
			local total = AnalyticsUtils.HdrGetTotalCount(hist)
	]]
	HdrGetTotalCount: (histogram: HdrHistogram) -> number,

	--[[
		Gets the minimum recorded value.
		
		@param histogram - The HdrHistogram to query
		@return The minimum value (or 0 if no values recorded)
		
		Example:
			local min = AnalyticsUtils.HdrGetMinValue(hist)
	]]
	HdrGetMinValue: (histogram: HdrHistogram) -> number,

	--[[
		Gets the maximum recorded value.
		
		@param histogram - The HdrHistogram to query
		@return The maximum value (or 0 if no values recorded)
		
		Example:
			local max = AnalyticsUtils.HdrGetMaxValue(hist)
	]]
	HdrGetMaxValue: (histogram: HdrHistogram) -> number,

	--[[
		Gets the mean (average) of all recorded values.
		
		Calculated as the weighted average across all buckets using
		the median value of each bucket.
		
		@param histogram - The HdrHistogram to query
		@return The mean value (or 0.0 if no values recorded)
		
		Example:
			local mean = AnalyticsUtils.HdrGetMean(hist)
	]]
	HdrGetMean: (histogram: HdrHistogram) -> number,

	--[[
		Gets the standard deviation of recorded values.
		
		Measures the amount of variation in the recorded values.
		
		@param histogram - The HdrHistogram to query
		@return The standard deviation (or 0.0 if no values recorded)
		
		Example:
			local stddev = AnalyticsUtils.HdrGetStdDeviation(hist)
	]]
	HdrGetStdDeviation: (histogram: HdrHistogram) -> number,

	--[[===================================================================================]]

	--[[
		Checks if two values are equivalent in the histogram.
		
		Two values are equivalent if they fall in the same bucket/range,
		meaning they would be recorded to the same counter.
		
		@param histogram - The HdrHistogram to use for comparison
		@param value1 - First value to compare
		@param value2 - Second value to compare
		@return true if values are equivalent (same bucket)
		
		Example:
			local equiv = AnalyticsUtils.HdrValuesAreEquivalent(hist, 1000, 1001)
	]]
	HdrValuesAreEquivalent: (histogram: HdrHistogram, value1: number, value2: number) -> boolean,

	--[[
		Gets the lowest value equivalent to the given value.
		
		Returns the lowest value that would be recorded in the same bucket.
		
		@param histogram - The HdrHistogram to query
		@param value - The value to find equivalent for
		@return The lowest equivalent value
		
		Example:
			local lowest = AnalyticsUtils.HdrGetLowestEquivalentValue(hist, 1500)
	]]
	HdrGetLowestEquivalentValue: (histogram: HdrHistogram, value: number) -> number,

	--[[
		Gets the highest value equivalent to the given value.
		
		Returns the highest value that would be recorded in the same bucket.
		
		@param histogram - The HdrHistogram to query
		@param value - The value to find equivalent for
		@return The highest equivalent value
		
		Example:
			local highest = AnalyticsUtils.HdrGetHighestEquivalentValue(hist, 1500)
	]]
	HdrGetHighestEquivalentValue: (histogram: HdrHistogram, value: number) -> number,

	--[[===================================================================================]]

	--[[
		Resets the histogram to a pristine state.
		
		Clears all recorded values while maintaining the histogram configuration.
		Min/max values reset, total count becomes 0, all buckets cleared.
		
		@param histogram - The HdrHistogram to reset
		
		Example:
			AnalyticsUtils.HdrReset(hist)
	]]
	HdrReset: (histogram: HdrHistogram) -> (),

	--[[
		Adds another histogram's data to this histogram.
		
		Merges counts from the other histogram into this one. Both histograms
		must be compatible (same configuration) or the source histogram's values
		must fit within this histogram's range.
		
		@param histogram - The HdrHistogram to add to
		@param otherHistogram - The HdrHistogram to add from
		@return true if successful, false if incompatible
		
		@throws Error if histograms are incompatible
		
		Example:
			AnalyticsUtils.HdrAdd(hist1, hist2) -- Merge hist2 into hist1
	]]
	HdrAdd: (histogram: HdrHistogram, otherHistogram: HdrHistogram) -> boolean,

	--[[
		Checks if two histograms are equal.
		
		Compares configuration, counts, and statistics.
		
		@param histogram - First histogram
		@param otherHistogram - Second histogram
		@return true if histograms are equal
		
		Example:
			local equal = AnalyticsUtils.HdrEquals(hist1, hist2)
	]]
	HdrEquals: (histogram: HdrHistogram, otherHistogram: HdrHistogram) -> boolean,

	--[[===================================================================================]]

	--[[
		Sets the start timestamp for the histogram.
		
		Timestamps are typically in milliseconds since epoch.
		Useful for tracking when measurement period began.
		
		@param histogram - The HdrHistogram to update
		@param timeStampMsec - Timestamp in milliseconds
		
		Example:
			AnalyticsUtils.HdrSetStartTimeStamp(hist, os.clock() * 1000)
	]]
	HdrSetStartTimeStamp: (histogram: HdrHistogram, timeStampMsec: number) -> (),

	--[[
		Gets the start timestamp for the histogram.
		
		@param histogram - The HdrHistogram to query
		@return Start timestamp in milliseconds (or 0 if not set)
		
		Example:
			local startTime = AnalyticsUtils.HdrGetStartTimeStamp(hist)
	]]
	HdrGetStartTimeStamp: (histogram: HdrHistogram) -> number,

	--[[
		Sets the end timestamp for the histogram.
		
		Timestamps are typically in milliseconds since epoch.
		Useful for tracking when measurement period ended.
		
		@param histogram - The HdrHistogram to update
		@param timeStampMsec - Timestamp in milliseconds
		
		Example:
			AnalyticsUtils.HdrSetEndTimeStamp(hist, os.clock() * 1000)
	]]
	HdrSetEndTimeStamp: (histogram: HdrHistogram, timeStampMsec: number) -> (),

	--[[
		Gets the end timestamp for the histogram.
		
		@param histogram - The HdrHistogram to query
		@return End timestamp in milliseconds (or 0 if not set)
		
		Example:
			local endTime = AnalyticsUtils.HdrGetEndTimeStamp(hist)
	]]
	HdrGetEndTimeStamp: (histogram: HdrHistogram) -> number,

	--[[===================================================================================]]

	--[[
		Sets a tag for the histogram.
		
		Tags are arbitrary string identifiers useful for labeling histograms.
		
		@param histogram - The HdrHistogram to update
		@param tag - The tag string to associate
		
		Example:
			AnalyticsUtils.HdrSetTag(hist, "api_latency")
	]]
	HdrSetTag: (histogram: HdrHistogram, tag: string) -> (),

	--[[
		Gets the tag for the histogram.
		
		@param histogram - The HdrHistogram to query
		@return The tag string (or nil if not set)
		
		Example:
			local tag = AnalyticsUtils.HdrGetTag(hist)
	]]
	HdrGetTag: (histogram: HdrHistogram) -> string?,

	--[[===================================================================================]]

	--[[
		Encodes the histogram to a compressed buffer.
		
		Serializes the histogram to the standard HdrHistogram V2 compressed format
		suitable for storage or network transmission.
		
		@param histogram - The HdrHistogram to encode
		@return A buffer containing the encoded histogram
		
		Example:
			local buffer = AnalyticsUtils.HdrEncode(hist)
			-- Store or transmit buffer...
	]]
	HdrEncode: (histogram: HdrHistogram) -> buffer,

	--[[
		Outputs percentile distribution to a file/buffer.
		
		Generates a human-readable or CSV format percentile distribution table.
		Useful for analysis and visualization.
		
		@param histogram - The HdrHistogram to output
		@param outputValueUnitScalingRatio - Scale values for output (e.g., 1000 to convert µs to ms)
		@param ticksPerHalfDistance - Percentile iteration granularity (default 5)
		@param useCsv - true for CSV format, false for human-readable table
		@return String containing formatted percentile distribution
		
		Example:
			-- Human readable format
			local output = AnalyticsUtils.HdrOutputPercentileDistribution(hist, 1000, 5, false)
			
			-- CSV format scaled from nanoseconds to microseconds
			local csv = AnalyticsUtils.HdrOutputPercentileDistribution(hist, 1000, 5, true)
	]]
	HdrOutputPercentileDistribution: (
		histogram: HdrHistogram,
		outputValueUnitScalingRatio: number,
		ticksPerHalfDistance: number?,
		useCsv: boolean?
	) -> string,

	--[[===================================================================================]]

	--[[
		Creates an iterator for all recorded values.
		
		Iterates through all values that have non-zero counts.
		Useful for custom analysis of the distribution.
		
		@param histogram - The HdrHistogram to iterate
		@return Iterator function returning HdrIteratorValue or nil
		
		Example:
			for value in AnalyticsUtils.HdrGetRecordedIterator(hist) do
				print(value.valueIteratedTo, value.countAtThisValue)
			end
	]]
	HdrGetRecordedIterator: (histogram: HdrHistogram) -> () -> HdrIteratorValue?,

	--[[
		Creates an iterator for percentiles.
		
		Iterates through percentile levels with logarithmic spacing.
		Useful for generating percentile distribution reports.
		
		@param histogram - The HdrHistogram to iterate
		@param ticksPerHalfDistance - Controls iteration granularity (default 5)
									Higher = more granular percentile steps
		@return Iterator function returning HdrIteratorValue or nil
		
		Example:
			for value in AnalyticsUtils.HdrGetPercentileIterator(hist, 5) do
				print(string.format("%.2f%%: %d",
					value.percentileLevelIteratedTo,
					value.valueIteratedTo))
			end
	]]
	HdrGetPercentileIterator: (
		histogram: HdrHistogram,
		ticksPerHalfDistance: number?
	) -> () -> HdrIteratorValue?,

	--[[
		Creates a linear iterator over value range.
		
		Iterates through the value range in fixed-size steps.
		
		@param histogram - The HdrHistogram to iterate
		@param valueUnitsPerBucket - Step size for iteration
		@return Iterator function returning HdrIteratorValue or nil
		
		Example:
			-- Iterate in steps of 100
			for value in AnalyticsUtils.HdrGetLinearIterator(hist, 100) do
				print(value.valueIteratedTo, value.countAddedInThisIterStep)
			end
	]]
	HdrGetLinearIterator: (
		histogram: HdrHistogram,
		valueUnitsPerBucket: number
	) -> () -> HdrIteratorValue?,

	--[[
		Creates a logarithmic iterator over value range.
		
		Iterates through the value range with logarithmic spacing.
		
		@param histogram - The HdrHistogram to iterate
		@param valueUnitsFirstBucket - Size of first bucket
		@param logBase - Base for logarithmic spacing
		@return Iterator function returning HdrIteratorValue or nil
		
		Example:
			-- Iterate with log base 2 spacing
			for value in AnalyticsUtils.HdrGetLogIterator(hist, 1, 2) do
				print(value.valueIteratedTo, value.countAddedInThisIterStep)
			end
	]]
	HdrGetLogIterator: (
		histogram: HdrHistogram,
		valueUnitsFirstBucket: number,
		logBase: number
	) -> () -> HdrIteratorValue?,

	--[[===================================================================================]]
}

--// Constants \\--

local DEFAULT_COMPRESSION = 100
local DEFAULT_ALLOCATION_FACTOR = 5

local MAX_COMPRESSION = 2 ^ 24 - 1
local SET_TO_GET_RATIO = 1

local BLOCK_SIZE_UPDATE_THRESHOLD = 2

--// Flags

local F32_FLAG = 0b00000001
local F64_FLAG = 0b00000010
local IS_SORTED_FLAG = 0b00000100
local IS_UNSORTED_FLAG = 0b00001000

--// Index mapping

local INDEX_COMPRESSION = 1
local INDEX_TOTALWEIGHT = 2
local INDEX_TDIGEST_STATE = 3
local INDEX_CENTROIDS = 4
local INDEX_BLOCK_SIZE = 5
local INDEX_BLOCK_SUMS = 6

local INDEX_CENTROID_MEAN = 1
local INDEX_CENTROID_WEIGHT = 2

--// Variables \\--

local Randomizer = Random.new()

--// Utils \\--

local AnalyticsUtils = {} :: AnalyticsUtils

--// Auxiliary Functions \\--

--[[
	Validates that a number is valid (not inf, NaN, or negative).
	
	@param value - The number to validate
	@param name - The parameter name for error messages
	@param allowNegative - Whether negative numbers are allowed, default false
	@throws Error if validation fails
]]
local function validateNumber(value: number, name: string, allowNegative: boolean?): ()
	if value ~= value then error(`{name} cannot be NaN`, 3) end
	if value == math.huge or value == -math.huge then error(`{name} cannot be infinite`, 3) end
	if not allowNegative and value < 0 then error(`{name} cannot be negative`, 3) end
end

--[[
	Computes the scaling function k(q, δ) used in t-digest merging.
	
	This function determines how many centroids should be allocated to represent
	data at quantile q. It provides tighter compression at the extremes (0 and 1)
	and looser compression in the middle.
	
	@param q - The quantile position [0, 1]
	@param compression - The compression parameter (δ)
	@return The k-value used for centroid merging decisions
]]
local function k(q: number, compression: number): number
	return (math.asin(2 * q - 1) * compression) * (1 / math.pi)
end

--[[
	Computes the optimal interval I for storing cumulative weights.
	Using decomposition to optimize query performance.

	@param size - The amount of centroids
	@return The optimal interval I for storing cumulative weights
]]
local function srd(size: number): number
	return ((size * SET_TO_GET_RATIO * 4 + 1) ^ 0.5) * 0.25 + 0.25
end

--[[
	Performs binary search to find the insertion point for a value in sorted centroids.
	
	@param targetList - The list of centroids sorted by mean
	@param targetValue - The value to search for
	@return The index where targetValue should be inserted or merged
]]
local function binarySearch(targetList: { Centroid }, targetValue: number): number
	local base = 1
	local rest = #targetList

	while true do
		local half = rest // 2
		if half == 0 then return base end

		local idx = base + half
		local value = targetList[idx][INDEX_CENTROID_MEAN] :: number

		if value == targetValue then return idx end
		if value < targetValue then base = idx end

		rest = rest - half
	end
end

--[[
	Inserts a centroid into a sorted list of centroids.
	
	@param centroids - The list of centroids sorted by mean
	@param insertIdx - The index of nearest minimum centroid
	@param value - The mean value of the centroid to insert
	@param weight - The weight (count) of the centroid to insert
]]
local function insertCentroidSorted(centroids, insertIdx: number, value: number, weight: number): ()
	if insertIdx == 1 then
		local closestCentroid = centroids[insertIdx]
		assert(closestCentroid, "Invariant: centroids cannot be empty here")

		local closestCentroidMean = closestCentroid[INDEX_CENTROID_MEAN]
		if value < closestCentroidMean then
			table.insert(centroids, 1, { value, weight })
		else
			table.insert(centroids, 2, { value, weight })
		end
	else
		table.insert(centroids, insertIdx + 1, { value, weight })
	end
end

--[[
	Updates block sums for cumulative weight tracking.
	
	@param blockSums - The table of block sums to update
	@param blockSize - The size of each block
	@param compression - The compression parameter (δ)
	@param weight - The weight to add
	@param idx - The index of the centroid being added
]]
local function updateBlockSums(blockSums: { number }, blockSize: number, compression: number, weight: number, idx: number): ()
	-- Last block is not used for queries, so we can skip updating it
	if idx > compression * BLOCK_SIZE_UPDATE_THRESHOLD then return end

	local blockIdx = (idx - 1) // blockSize + 1
	blockSums[blockIdx] = (blockSums[blockIdx] or 0) + weight
end

--[[
	Builds the block sums for cumulative weight tracking.
	
	@param centroids - The list of centroids
	@param blockSums - The table to populate with block sums
	@param blockSize - The size of each block
]]
local function buildBlockSums(centroids: { Centroid }, blockSums: { number }, blockSize: number): ()
	table.clear(blockSums)

	local cumulativeWeight = 0
	for i, centroid in centroids do
		cumulativeWeight += centroid[INDEX_CENTROID_WEIGHT]

		if i % blockSize == 0 then
			local blockIdx = i // blockSize
			blockSums[blockIdx] = cumulativeWeight
			cumulativeWeight = 0
		end
	end
end

local function getCumulativeWeightUpToIndex(centroids: { Centroid }, blockSums: { number }, blockSize: number, idx: number): number
	local blockIdx = (idx - 1) // blockSize
	local cumulativeWeight = 0

	for i, block in blockSums do
		if i > blockIdx then break end
		cumulativeWeight += block
	end

	local startIdx = blockIdx * blockSize + 1
	for i = startIdx, idx do
		cumulativeWeight += (centroids[i] and centroids[i][INDEX_CENTROID_WEIGHT]) or 0
	end

	return cumulativeWeight
end

--// Constructor \\--

function AnalyticsUtils.CreateTDigest(compression: number?, allocationFactor: number?): TDigest
	compression = compression or DEFAULT_COMPRESSION
	allocationFactor = allocationFactor or DEFAULT_ALLOCATION_FACTOR

	validateNumber(compression, "compression", false)
	validateNumber(allocationFactor, "allocationFactor", false)

	local allocationSize = compression * allocationFactor

	if compression >= MAX_COMPRESSION then error(`TDigest compression {compression} exceeds maximum allowed {MAX_COMPRESSION}`, 2) end
	local blockSize = srd(compression) // 1

	local TDigest = {
		[INDEX_COMPRESSION] = compression,
		[INDEX_TOTALWEIGHT] = 0,
		[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG,
		[INDEX_CENTROIDS] = table.create(allocationSize),
		[INDEX_BLOCK_SIZE] = blockSize,
		[INDEX_BLOCK_SUMS] = table.create((compression * BLOCK_SIZE_UPDATE_THRESHOLD - 1) // blockSize),
	}

	return TDigest
end

function AnalyticsUtils.CreateTDigestFromBuffer(TDigestBuffer: buffer, allocationFactor: number?): TDigest
	allocationFactor = allocationFactor or DEFAULT_ALLOCATION_FACTOR
	validateNumber(allocationFactor, "allocationFactor", false)

	local bufferSize = buffer.len(TDigestBuffer)
	if bufferSize < 11 then error(`TDigest buffer size {bufferSize} is too small`, 2) end

	local flags = buffer.readu8(TDigestBuffer, 0)
	local compression = buffer.readu16(TDigestBuffer, 1) * (2 ^ 8) + buffer.readu8(TDigestBuffer, 3)
	local totalWeight = buffer.readu32(TDigestBuffer, 4)

	-- Extract precision flag (F32 or F64)
	local precisionFlag = bit32.band(flags, bit32.bor(F32_FLAG, F64_FLAG))
	-- Extract state flag (sorted or unsorted)
	local stateFlag = bit32.band(flags, bit32.bor(IS_SORTED_FLAG, IS_UNSORTED_FLAG))

	local allocationSize = compression * allocationFactor
	local offset = 8

	local blockSize = srd(compression) // 1
	local blockSums = table.create((compression * BLOCK_SIZE_UPDATE_THRESHOLD - 1) // blockSize) :: { number }

	if precisionFlag == F32_FLAG then
		local totalCentroids = (bufferSize - offset) // 8
		local centroids = table.create(math.max(totalCentroids, allocationSize)) :: { Centroid }

		for i = 1, totalCentroids do
			local mean = buffer.readf32(TDigestBuffer, offset)
			local weight = buffer.readu32(TDigestBuffer, offset + 4)
			centroids[i] = { mean, weight }
			offset += 8
		end

		buildBlockSums(centroids, blockSums, blockSize)

		return {
			[INDEX_COMPRESSION] = compression,
			[INDEX_TOTALWEIGHT] = totalWeight,
			[INDEX_TDIGEST_STATE] = stateFlag,
			[INDEX_CENTROIDS] = centroids,
			[INDEX_BLOCK_SIZE] = blockSize,
			[INDEX_BLOCK_SUMS] = blockSums,
		}
	elseif precisionFlag == F64_FLAG then
		local totalCentroids = (bufferSize - offset) // 12
		local centroids = table.create(math.max(totalCentroids, allocationSize)) :: { Centroid }

		for i = 1, totalCentroids do
			local mean = buffer.readf64(TDigestBuffer, offset)
			local weight = buffer.readu32(TDigestBuffer, offset + 8)
			centroids[i] = { mean, weight }
			offset += 12
		end

		buildBlockSums(centroids, blockSums, blockSize)

		return {
			[INDEX_COMPRESSION] = compression,
			[INDEX_TOTALWEIGHT] = totalWeight,
			[INDEX_TDIGEST_STATE] = stateFlag,
			[INDEX_CENTROIDS] = centroids,
			[INDEX_BLOCK_SIZE] = blockSize,
			[INDEX_BLOCK_SUMS] = blockSums,
		}
	else
		error(`Unsupported TDigest serialization format: {precisionFlag}`)
	end
end

--// Functions \\--

function AnalyticsUtils.TDigestAddCentroid(TDigest: TDigest, value: number, weight: number?, sort: boolean?): ()
	validateNumber(value, "value", true)

	weight = weight or 1
	validateNumber(weight, "weight", false)

	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	-- If digest is empty, just add the centroid
	if totalCentroids == 0 then
		centroids[1] = { value, weight }
		TDigest[INDEX_TOTALWEIGHT] = weight
		return
	end

	TDigest[INDEX_TOTALWEIGHT] += weight

	if sort then
		if TDigest[INDEX_TDIGEST_STATE] ~= IS_SORTED_FLAG then error(`Cannot add centroid in sorted mode to an unsorted TDigest`, 2) end

		local insertIdx = binarySearch(centroids, value)
		insertCentroidSorted(centroids, insertIdx, value, weight)
	else
		TDigest[INDEX_TDIGEST_STATE] = IS_UNSORTED_FLAG
		centroids[totalCentroids + 1] = { value, weight }
	end
end

function AnalyticsUtils.TDigestBatchAddCentroids(TDigest: TDigest, values: { number }): ()
	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	local valuesToAdd = #values
	local totalWeight = TDigest[INDEX_TOTALWEIGHT]

	for i, value in values do
		centroids[totalCentroids + i] = { value, 1 }
	end

	TDigest[INDEX_TOTALWEIGHT] = totalWeight + valuesToAdd
	TDigest[INDEX_TDIGEST_STATE] = IS_UNSORTED_FLAG
end

function AnalyticsUtils.TDigestAddValue(TDigest: TDigest, value: number, weight: number?): ()
	validateNumber(value, "value", true)

	if TDigest[INDEX_TDIGEST_STATE] ~= IS_SORTED_FLAG then error(`Cannot add value to an unsorted TDigest.`, 2) end

	weight = weight or 1
	validateNumber(weight, "weight", false)

	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	if totalCentroids == 0 then
		centroids[1] = { value, weight }
		TDigest[INDEX_TOTALWEIGHT] = weight
		return
	end

	local totalWeight = TDigest[INDEX_TOTALWEIGHT]
	local compression = TDigest[INDEX_COMPRESSION]
	local blockSize = TDigest[INDEX_BLOCK_SIZE]
	local blockSums = TDigest[INDEX_BLOCK_SUMS]

	local newTotalWeight = totalWeight + weight

	-- Find closest centroid(s)
	local floorIdx = binarySearch(centroids, value)
	local ceilIdx = floorIdx + 1

	local floorCentroid = centroids[floorIdx]
	local floorMean = floorCentroid[INDEX_CENTROID_MEAN]
	local floorDist = math.abs(floorMean - value)

	local cumulativeWeight = getCumulativeWeightUpToIndex(centroids, blockSums, blockSize, floorIdx - 1)

	local function tryMerge(centroid: Centroid, idx: number)
		local centroidPrevWeight = centroid[INDEX_CENTROID_WEIGHT]

		local currentTotalWeight = newTotalWeight - weight
		local q = (cumulativeWeight + centroidPrevWeight * 0.5) / currentTotalWeight
		local maxWeight = 4 * currentTotalWeight * q * (1 - q) / compression

		-- Check if centroid has room for any weight
		if centroidPrevWeight < maxWeight then
			-- Absorb as much weight as possible (partial absorption allowed)
			local deltaWeight = math.min(maxWeight - centroidPrevWeight, weight :: number)

			local centroidNewWeight = centroidPrevWeight + deltaWeight
			local centroidPrevMean = centroid[INDEX_CENTROID_MEAN]
			local centroidNewMean = (centroidPrevMean * centroidPrevWeight + value * deltaWeight) / centroidNewWeight

			centroid[INDEX_CENTROID_MEAN] = centroidNewMean
			centroid[INDEX_CENTROID_WEIGHT] = centroidNewWeight

			weight = weight :: number - deltaWeight
			updateBlockSums(blockSums, blockSize, compression, deltaWeight, idx)
		end
	end

	-- Determine candidate(s) based on distance
	if floorIdx < totalCentroids then
		local ceilCentroid = centroids[ceilIdx]
		local ceilMean = ceilCentroid[INDEX_CENTROID_MEAN]
		local ceilDist = math.abs(ceilMean - value)

		if ceilDist < floorDist then
			-- Ceiling is strictly closer
			tryMerge(ceilCentroid, ceilIdx)
		elseif ceilDist == floorDist then
			-- Equidistant - use both candidates with random selection
			if Randomizer:NextInteger(1, 2) == 1 then
				local currentCumulativeWeight = cumulativeWeight
				cumulativeWeight += floorCentroid[INDEX_CENTROID_WEIGHT]

				tryMerge(ceilCentroid, ceilIdx)

				if weight > 0 then
					cumulativeWeight = currentCumulativeWeight
					tryMerge(floorCentroid, floorIdx)
				end
			else
				tryMerge(floorCentroid, floorIdx)

				if weight > 0 then
					cumulativeWeight += floorCentroid[INDEX_CENTROID_WEIGHT]
					tryMerge(ceilCentroid, ceilIdx)
				end
			end
		end
	else
		-- else: floor is strictly closer (default)
		tryMerge(floorCentroid, floorIdx)
	end

	-- Update final total weight
	TDigest[INDEX_TOTALWEIGHT] = newTotalWeight

	-- If there's leftover weight, create a new centroid
	if weight > 0 then
		local insertIdx = binarySearch(centroids, value)
		insertCentroidSorted(centroids, insertIdx, value, weight)
		buildBlockSums(centroids, blockSums, blockSize)
	end
end

function AnalyticsUtils.TDigestBatchAddValues(TDigest: TDigest, values: { number }, shuffle: boolean?): ()
	if TDigest[INDEX_TDIGEST_STATE] ~= IS_SORTED_FLAG then error(`Cannot add value to an unsorted TDigest`, 2) end

	if shuffle ~= false then
		values = table.clone(values)
		Randomizer:Shuffle(values)
	end

	for _, value in values do
		AnalyticsUtils.TDigestAddValue(TDigest, value, 1)
	end
end

function AnalyticsUtils.TDigestCompress(TDigest: TDigest): ()
	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	if totalCentroids < 2 then return end

	-- Compression: in-place adjacent merging
	-- Sort by mean value for adjacent merging
	if TDigest[INDEX_TDIGEST_STATE] ~= IS_SORTED_FLAG then
		table.sort(centroids, function(a: Centroid, b: Centroid)
			return a[INDEX_CENTROID_MEAN] < b[INDEX_CENTROID_MEAN]
		end)
		TDigest[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG
	end

	-- Pre-compute constants
	local totalWeight = TDigest[INDEX_TOTALWEIGHT]
	local compression = TDigest[INDEX_COMPRESSION]
	local invTotalWeight = 1 / totalWeight
	local thresholdFactor = 4 * totalWeight / compression

	local mergedCount = 0
	local cumulative = 0

	-- Initialize with first centroid
	local current = centroids[1]
	local currentMean = current[INDEX_CENTROID_MEAN]
	local currentWeight = current[INDEX_CENTROID_WEIGHT]

	for i, nextC in centroids do
		if i == 1 then continue end

		local nextMean = nextC[INDEX_CENTROID_MEAN]
		local nextWeight = nextC[INDEX_CENTROID_WEIGHT]

		-- Calculate quantile position of current centroid
		local q = (cumulative + currentWeight * 0.5) * invTotalWeight

		-- Calculate k-values for both positions
		local k1 = k(q, compression)

		-- Calculate combined weight
		local combinedWeight = currentWeight + nextWeight

		-- Calculate what quantile position we'd have after merging
		local qNext = (cumulative + combinedWeight * 0.5) * invTotalWeight
		local k2 = k(qNext, compression)

		-- Compute threshold: 4 * n * δ * q * (1-q)
		local threshold = thresholdFactor * q * (1 - q)

		-- Merge if:
		-- 1. k-values are close enough (within 1 unit), AND
		-- 2. Combined weight doesn't exceed threshold
		if math.abs(k2 - k1) <= 1 and combinedWeight <= threshold then
			-- Merge centroids using weighted average (update in place)
			currentMean = (currentMean * currentWeight + nextMean * nextWeight) / combinedWeight
			currentWeight = combinedWeight
		else
			-- Can't merge, save current and move to next
			mergedCount += 1

			local merged = centroids[mergedCount]
			merged[INDEX_CENTROID_MEAN] = currentMean
			merged[INDEX_CENTROID_WEIGHT] = currentWeight

			cumulative += currentWeight
			currentMean = nextMean
			currentWeight = nextWeight
		end
	end

	-- Don't forget the last centroid
	do
		mergedCount += 1
		local merged = centroids[mergedCount]
		merged[INDEX_CENTROID_MEAN] = currentMean
		merged[INDEX_CENTROID_WEIGHT] = currentWeight
	end

	-- Clear any remaining centroids beyond mergedCount
	local xnil = nil
	for i = mergedCount + 1, totalCentroids do
		centroids[i] = xnil
	end

	-- Rebuild block sums
	local blockSize = TDigest[INDEX_BLOCK_SIZE]
	local blockSums = TDigest[INDEX_BLOCK_SUMS]
	buildBlockSums(centroids, blockSums, blockSize)
end

function AnalyticsUtils.TDigestMerge(TDigest1: TDigest, TDigest2: TDigest): TDigest
	local centroids1 = TDigest1[INDEX_CENTROIDS]
	local centroids2 = TDigest2[INDEX_CENTROIDS]

	local newDigest = table.clone(TDigest1)
	local newCentroids = table.clone(centroids1)
	newDigest[INDEX_CENTROIDS] = newCentroids

	local totalWeight = TDigest1[INDEX_TOTALWEIGHT] + TDigest2[INDEX_TOTALWEIGHT]
	newDigest[INDEX_TOTALWEIGHT] = totalWeight

	local totalCentroids = #centroids1

	for _, centroid in centroids2 do
		totalCentroids += 1
		newCentroids[totalCentroids] = table.clone(centroid)
	end

	AnalyticsUtils.TDigestCompress(newDigest)
	return newDigest
end

function AnalyticsUtils.TDigestClear(TDigest: TDigest): ()
	table.clear(TDigest[INDEX_CENTROIDS])
	TDigest[INDEX_TOTALWEIGHT] = 0
	TDigest[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG
	table.clear(TDigest[INDEX_BLOCK_SUMS])
end

function AnalyticsUtils.TDigestSort(TDigest: TDigest): ()
	if TDigest[INDEX_TDIGEST_STATE] == IS_SORTED_FLAG then return end

	local centroids = TDigest[INDEX_CENTROIDS]

	table.sort(centroids, function(a: Centroid, b: Centroid)
		return a[INDEX_CENTROID_MEAN] < b[INDEX_CENTROID_MEAN]
	end)

	TDigest[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG

	local blockSize = TDigest[INDEX_BLOCK_SIZE]
	local blockSums = TDigest[INDEX_BLOCK_SUMS]
	buildBlockSums(centroids, blockSums, blockSize)
end

--//

function AnalyticsUtils.QuantileTDigest(TDigest: TDigest, quantile: number): number
	validateNumber(quantile, "quantile", false)

	if quantile < 0 or quantile > 1 then error(`Quantile q={quantile} must be in [0, 1] range`, 2) end

	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	-- Fast paths
	if totalCentroids == 0 then return 0 end
	if totalCentroids == 1 then return centroids[1][INDEX_CENTROID_MEAN] end
	if quantile == 0 then return centroids[1][INDEX_CENTROID_MEAN] end
	if quantile == 1 then return centroids[totalCentroids][INDEX_CENTROID_MEAN] end

	local blockSize = TDigest[INDEX_BLOCK_SIZE]
	local blockSums = TDigest[INDEX_BLOCK_SUMS]

	if TDigest[INDEX_TDIGEST_STATE] == IS_UNSORTED_FLAG then
		table.sort(centroids, function(a: Centroid, b: Centroid)
			return a[INDEX_CENTROID_MEAN] < b[INDEX_CENTROID_MEAN]
		end)
		TDigest[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG

		buildBlockSums(centroids, blockSums, blockSize)
	end

	local totalWeight = TDigest[INDEX_TOTALWEIGHT]
	local target = quantile * totalWeight

	local prevCentroid = centroids[1]
	local cumulative = 0
	local floorIdx = 0

	for i, block in blockSums do
		local newCumulative = cumulative + block
		if newCumulative >= target then
			floorIdx = (i - 1) * blockSize
			break
		end

		cumulative = newCumulative
	end

	for i = floorIdx + 1, totalCentroids do
		local prevWeight = prevCentroid[INDEX_CENTROID_WEIGHT]
		cumulative += prevWeight

		if target > cumulative then
			prevCentroid = centroids[i]
			continue
		end

		-- Interpolate between prevCentroid and centroid
		-- cumulative now includes previous centroid's weight
		-- so we compensate by adding 1
		local t = (target - cumulative) / prevWeight + 1
		return prevCentroid[INDEX_CENTROID_MEAN] + t * (centroids[i][INDEX_CENTROID_MEAN] - prevCentroid[INDEX_CENTROID_MEAN])
	end

	error("Failed to compute quantile from TDigest")
end

function AnalyticsUtils.CDFTDigest(TDigest: TDigest, value: number): number
	validateNumber(value, "value", true)

	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	if totalCentroids == 0 then error("Cannot compute CDF on empty TDigest", 2) end

	-- Single centroid case
	if totalCentroids == 1 then return if value >= centroids[1][INDEX_CENTROID_MEAN] then 1 else 0 end

	if TDigest[INDEX_TDIGEST_STATE] == IS_UNSORTED_FLAG then
		table.sort(centroids, function(a: Centroid, b: Centroid)
			return a[INDEX_CENTROID_MEAN] < b[INDEX_CENTROID_MEAN]
		end)
		TDigest[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG

		local blockSize = TDigest[INDEX_BLOCK_SIZE]
		local blockSums = TDigest[INDEX_BLOCK_SUMS]
		buildBlockSums(centroids, blockSums, blockSize)
	end

	-- Early exit: check if value is outside range
	local firstMean = centroids[1][INDEX_CENTROID_MEAN]
	local lastMean = centroids[totalCentroids][INDEX_CENTROID_MEAN]

	if value < firstMean then return 0 end
	if value > lastMean then return 1 end

	local totalWeight = TDigest[INDEX_TOTALWEIGHT]
	local invTotalWeight = 1 / totalWeight

	-- Binary search to find the centroid where value falls
	local idx = binarySearch(centroids, value) -- closest index where centroids[idx] mean <= value

	-- Value is between idx and idx + 1 centroids
	local centroid = centroids[idx]
	local centroidMean = centroid[INDEX_CENTROID_MEAN]
	local centroidWeight = centroid[INDEX_CENTROID_WEIGHT]

	-- ( Wᵢ + wᵢ * 0.5 * (1 + (value - meanᵢ) / (midpoint_distance) ) ) / totalWeight
	local W = getCumulativeWeightUpToIndex(centroids, TDigest[INDEX_BLOCK_SUMS], TDigest[INDEX_BLOCK_SIZE], idx) - centroidWeight * 0.5

	-- half-spread around centroid
	local left = (idx > 1) and (centroidMean - centroids[idx-1][INDEX_CENTROID_MEAN]) * 0.5 or 0
	local right = (idx < totalCentroids) and (centroids[idx+1][INDEX_CENTROID_MEAN] - centroidMean) * 0.5 or 0
	local spread = math.max(left, right, 1e-12)

	return (W + centroidWeight * (0.5 + (value - centroidMean) / (2 * spread))) * invTotalWeight
end

function AnalyticsUtils.TrimmedMeanTDigest(TDigest: TDigest, percentileLow: number, percentileHigh: number): number
	validateNumber(percentileLow, "percentileLow", false)
	validateNumber(percentileHigh, "percentileHigh", false)

	if percentileLow < 0 or percentileLow > 100 then error(`Lower percentile {percentileLow} must be in [0, 100]`, 2) end
	if percentileHigh < 0 or percentileHigh > 100 then error(`Upper percentile {percentileHigh} must be in [0, 100]`, 2) end
	if percentileLow >= percentileHigh then
		error(`Lower percentile {percentileLow} must be less than upper percentile {percentileHigh}`, 2)
	end

	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	if totalCentroids == 0 then return 0 end

	local blockSize = TDigest[INDEX_BLOCK_SIZE]
	local blockSums = TDigest[INDEX_BLOCK_SUMS]

	if TDigest[INDEX_TDIGEST_STATE] == IS_UNSORTED_FLAG then
		table.sort(centroids, function(a: Centroid, b: Centroid)
			return a[INDEX_CENTROID_MEAN] < b[INDEX_CENTROID_MEAN]
		end)
		TDigest[INDEX_TDIGEST_STATE] = IS_SORTED_FLAG

		buildBlockSums(centroids, blockSums, blockSize)
	end

	local totalWeight = TDigest[INDEX_TOTALWEIGHT]
	local minCount = percentileLow * 0.01 * totalWeight
	local maxCount = percentileHigh * 0.01 * totalWeight

	local trimmedSum = 0
	local trimmedCount = 0
	local currCount = 0

	for _, centroid in centroids do
		local centroidWeight = centroid[INDEX_CENTROID_WEIGHT]
		local nextCount = currCount + centroidWeight

		-- Skip centroids entirely below the lower bound
		if nextCount <= minCount then
			currCount = nextCount
			continue
		end

		-- Calculate how much of this centroid's weight falls in the range
		local count = centroidWeight

		-- Adjust if this centroid spans the lower boundary
		if currCount < minCount then count = nextCount - minCount end

		-- Adjust if this centroid spans the upper boundary
		if nextCount > maxCount then
			count -= nextCount - maxCount
		end

		trimmedSum += count * centroid[INDEX_CENTROID_MEAN]
		trimmedCount += count

		-- Stop if we've passed the upper boundary
		if nextCount >= maxCount then break end

		currCount = nextCount
	end

	if trimmedCount == 0 then return 0 end

	return trimmedSum / trimmedCount
end

function AnalyticsUtils.SerializeTDigest(TDigest: TDigest, precision: "f32" | "f64" | nil): buffer
	precision = precision or "f32"

	local centroids = TDigest[INDEX_CENTROIDS]
	local totalCentroids = #centroids

	local TDigestBuffer

	local offset = 8
	local flags = TDigest[INDEX_TDIGEST_STATE] or IS_SORTED_FLAG

	if precision == "f32" then
		TDigestBuffer = buffer.create(totalCentroids * 8 + offset)
		buffer.writeu8(TDigestBuffer, 0, bit32.bor(F32_FLAG, flags))

		for _, centroid in centroids do
			buffer.writef32(TDigestBuffer, offset, centroid[INDEX_CENTROID_MEAN])
			buffer.writeu32(TDigestBuffer, offset + 4, centroid[INDEX_CENTROID_WEIGHT])
			offset += 8
		end
	elseif precision == "f64" then
		TDigestBuffer = buffer.create(totalCentroids * 12 + offset)
		buffer.writeu8(TDigestBuffer, 0, bit32.bor(F64_FLAG, flags))

		for _, centroid in centroids do
			buffer.writef64(TDigestBuffer, offset, centroid[INDEX_CENTROID_MEAN])
			buffer.writeu32(TDigestBuffer, offset + 8, centroid[INDEX_CENTROID_WEIGHT])
			offset += 12
		end
	else
		error(`Unsupported precision type: {precision}`, 2)
	end

	buffer.writeu16(TDigestBuffer, 1, TDigest[INDEX_COMPRESSION] // (2 ^ 8))
	buffer.writeu8(TDigestBuffer, 3, TDigest[INDEX_COMPRESSION] % (2 ^ 8))
	buffer.writeu32(TDigestBuffer, 4, TDigest[INDEX_TOTALWEIGHT])

	return TDigestBuffer
end

--// Return \\--

return AnalyticsUtils
