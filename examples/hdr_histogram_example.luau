--!strict

--[[
	HDR Histogram Example
	
	This example demonstrates how to use the HDR Histogram functionality
	in AnalyticsUtils for recording and analyzing latency measurements.
	
	HDR Histogram is ideal for:
	- Recording response times / latencies
	- Analyzing performance metrics
	- Calculating percentiles with high accuracy
	- Maintaining fixed memory overhead
]]

local AnalyticsUtils = require(script.Parent.Parent.src.AnalyticsUtils)

print("=== HDR Histogram Example ===\n")

-- Example 1: Basic Usage
print("Example 1: Recording Response Times")
print("------------------------------------")

-- Create a histogram to track response times from 1µs to 1 hour (3,600,000,000 µs)
-- with 3 significant figures of precision
local histogram = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)

-- Simulate recording some response times (in microseconds)
local responseTimes = {
	100, 150, 200, 250, 300, 350, 400, 450, 500,
	550, 600, 650, 700, 750, 800, 850, 900, 950,
	1000, 1100, 1200, 1300, 1400, 1500, 2000, 2500,
	3000, 5000, 10000, 15000, 20000, 50000, 100000
}

for _, time in responseTimes do
	AnalyticsUtils.HdrRecordValue(histogram, time)
end

print(string.format("Total samples recorded: %d", AnalyticsUtils.HdrGetTotalCount(histogram)))
print(string.format("Min value: %d µs", AnalyticsUtils.HdrGetMinValue(histogram)))
print(string.format("Max value: %d µs", AnalyticsUtils.HdrGetMaxValue(histogram)))
print(string.format("Mean: %.2f µs", AnalyticsUtils.HdrGetMean(histogram)))
print(string.format("Std Dev: %.2f µs", AnalyticsUtils.HdrGetStdDeviation(histogram)))

-- Example 2: Percentile Queries
print("\n\nExample 2: Percentile Analysis")
print("-------------------------------")

-- Query specific percentiles
local p50 = AnalyticsUtils.HdrGetValueAtPercentile(histogram, 50)
local p90 = AnalyticsUtils.HdrGetValueAtPercentile(histogram, 90)
local p95 = AnalyticsUtils.HdrGetValueAtPercentile(histogram, 95)
local p99 = AnalyticsUtils.HdrGetValueAtPercentile(histogram, 99)
local p999 = AnalyticsUtils.HdrGetValueAtPercentile(histogram, 99.9)

print(string.format("P50 (median): %d µs", p50))
print(string.format("P90: %d µs", p90))
print(string.format("P95: %d µs", p95))
print(string.format("P99: %d µs", p99))
print(string.format("P99.9: %d µs", p999))

-- Example 3: Batch Percentile Query
print("\n\nExample 3: Batch Percentile Query")
print("----------------------------------")

local percentiles = {25, 50, 75, 90, 95, 99}
local percentileValues = AnalyticsUtils.HdrGetPercentileToValueDict(histogram, percentiles)

print("Percentile Distribution:")
for _, p in percentiles do
	print(string.format("  P%.1f: %d µs", p, percentileValues[p]))
end

-- Example 4: Recording with Count
print("\n\nExample 4: Recording Multiple Occurrences")
print("------------------------------------------")

local histogram2 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)

-- Record that we saw 100 requests at 500µs
AnalyticsUtils.HdrRecordValue(histogram2, 500, 100)
-- Record that we saw 50 requests at 1000µs
AnalyticsUtils.HdrRecordValue(histogram2, 1000, 50)
-- Record that we saw 10 requests at 5000µs
AnalyticsUtils.HdrRecordValue(histogram2, 5000, 10)

print(string.format("Total samples: %d", AnalyticsUtils.HdrGetTotalCount(histogram2)))
print(string.format("Median: %d µs", AnalyticsUtils.HdrGetValueAtPercentile(histogram2, 50)))

-- Example 5: Coordinated Omission Correction
print("\n\nExample 5: Coordinated Omission Correction")
print("-------------------------------------------")

local histogram3 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)

-- Expected interval: 100µs between measurements
-- If we measure 350µs, we missed 2 measurements
AnalyticsUtils.HdrRecordCorrectedValue(histogram3, 350, 100)

print("Recorded 350µs with expected interval of 100µs")
print(string.format("Total samples (with correction): %d", AnalyticsUtils.HdrGetTotalCount(histogram3)))
print("This accounts for the 'missed' measurements at 150µs and 250µs")

-- Example 6: Merging Histograms
print("\n\nExample 6: Merging Histograms")
print("------------------------------")

local hist1 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)
local hist2 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)

-- Record some values in each histogram
for i = 1, 10 do
	AnalyticsUtils.HdrRecordValue(hist1, i * 100)
	AnalyticsUtils.HdrRecordValue(hist2, i * 200)
end

print(string.format("Histogram 1 count: %d", AnalyticsUtils.HdrGetTotalCount(hist1)))
print(string.format("Histogram 2 count: %d", AnalyticsUtils.HdrGetTotalCount(hist2)))

-- Merge hist2 into hist1
AnalyticsUtils.HdrAdd(hist1, hist2)

print(string.format("After merge, Histogram 1 count: %d", AnalyticsUtils.HdrGetTotalCount(hist1)))

-- Example 7: Using Iterators
print("\n\nExample 7: Iterating Over Recorded Values")
print("------------------------------------------")

local histogram4 = AnalyticsUtils.CreateHdrHistogram(1, 100000, 3)
AnalyticsUtils.HdrRecordValue(histogram4, 100, 5)
AnalyticsUtils.HdrRecordValue(histogram4, 500, 10)
AnalyticsUtils.HdrRecordValue(histogram4, 1000, 3)

print("Recorded values:")
for value in AnalyticsUtils.HdrGetRecordedIterator(histogram4) do
	print(string.format("  Value: %d, Count: %d, Percentile: %.2f%%",
		value.valueIteratedTo,
		value.countAtThisValue,
		value.percentileLevelIteratedTo))
end

-- Example 8: Percentile Distribution Output
print("\n\nExample 8: Percentile Distribution Table")
print("-----------------------------------------")

local histogram5 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)

-- Simulate a realistic latency distribution
local rand = Random.new(12345)
for _ = 1, 1000 do
	-- Most values around 500µs with some outliers
	local value = math.floor(500 + rand:NextNumber(-200, 200) + rand:NextNumber(0, 5000))
	value = math.max(1, value)
	AnalyticsUtils.HdrRecordValue(histogram5, value)
end

-- Output percentile distribution (convert from µs to ms for display)
local distribution = AnalyticsUtils.HdrOutputPercentileDistribution(
	histogram5,
	1000, -- Scale factor: divide by 1000 to convert µs to ms
	5,    -- Ticks per half distance
	false -- Human-readable format (not CSV)
)

print("\nPercentile Distribution (in milliseconds):")
print(distribution)

-- Example 9: Metadata (Tags and Timestamps)
print("\n\nExample 9: Metadata")
print("-------------------")

local histogram6 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 3)
AnalyticsUtils.HdrSetTag(histogram6, "api_endpoint_/users")
AnalyticsUtils.HdrSetStartTimeStamp(histogram6, os.clock() * 1000)

-- Record some values...
for i = 1, 10 do
	AnalyticsUtils.HdrRecordValue(histogram6, i * 1000)
	task.wait(0.001)
end

AnalyticsUtils.HdrSetEndTimeStamp(histogram6, os.clock() * 1000)

print(string.format("Tag: %s", AnalyticsUtils.HdrGetTag(histogram6) or "none"))
print(string.format("Start time: %.3f ms", AnalyticsUtils.HdrGetStartTimeStamp(histogram6)))
print(string.format("End time: %.3f ms", AnalyticsUtils.HdrGetEndTimeStamp(histogram6)))
print(string.format("Duration: %.3f ms",
	AnalyticsUtils.HdrGetEndTimeStamp(histogram6) - AnalyticsUtils.HdrGetStartTimeStamp(histogram6)))

-- Example 10: Value Equivalence
print("\n\nExample 10: Value Equivalence")
print("------------------------------")

local histogram7 = AnalyticsUtils.CreateHdrHistogram(1, 3600000000, 2)

-- With 2 significant figures, values are bucketed more coarsely
local value1 = 1000
local value2 = 1001
local value3 = 1100

print(string.format("Are %d and %d equivalent? %s",
	value1, value2,
	AnalyticsUtils.HdrValuesAreEquivalent(histogram7, value1, value2)))

print(string.format("Are %d and %d equivalent? %s",
	value1, value3,
	AnalyticsUtils.HdrValuesAreEquivalent(histogram7, value1, value3)))

print(string.format("\nLowest equivalent to %d: %d",
	value1,
	AnalyticsUtils.HdrGetLowestEquivalentValue(histogram7, value1)))

print(string.format("Highest equivalent to %d: %d",
	value1,
	AnalyticsUtils.HdrGetHighestEquivalentValue(histogram7, value1)))

print("\n=== Example Complete ===")
