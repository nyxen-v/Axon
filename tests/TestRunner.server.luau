--!strict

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

local RUN_EACH_GROUP_IN_PARALLEL = true

local TestCases = {}

for _, v in script.Parent:GetChildren() do
	if v:IsA("ModuleScript") then
		local success, testModule: TestCase = pcall(require, v)
		if not success then
			warn(`Failed to load test module "{v.Name}": {testModule}`)
			continue
		end

		if testModule.ShouldRun == false then continue end
		table.insert(TestCases, testModule)
	end
end

local totalTests = 0
local totalPassed = 0

local function runTests(testCase: TestCase): boolean?
	local name = testCase.Name
	print(`Running test case: {name}`)

	if testCase.ShouldRun == false then
		print(`Test case "{name}" is disabled, skipping.`)
		return nil
	end

	if testCase.Description then print(`Description: {testCase.Description}`) end

	local func = testCase.Function
	local passed

	if func then
		totalTests += 1
		local input = testCase.Input or {}
		local expected = testCase.Expected

		local success, result = pcall(func :: any, unpack(input))
		if success then
			if result ~= expected then
				warn(`Test case "{name}" failed: Expected {expected}, got {result}`)
				passed = false
			else
				print(`Test case "{name}" passed.`)
				passed = true
				totalPassed += 1
			end
		else
			warn(`Test case "{name}" failed with error: {result}`)
			passed = false
		end
	end

	if testCase.TestCases then
		for _, test in testCase.TestCases do
			if runTests(test) == false then passed = false end
		end
	end

	return passed ~= false
end

local groupTested = 0
local groupPassed = 0

local testStartTime = os.clock()
warn("Starting tests...")

local function runTestGroup(testGroup: TestCase)
	warn(`Running test group: {testGroup.Name}`)
	local start = os.clock()
	local passed = runTests(testGroup)
	if passed == true then
		groupTested += 1
		groupPassed += 1
	elseif passed == false then
		groupTested += 1
	end
	local duration = os.clock() - start
	warn(`Test group "{testGroup.Name}" completed in {duration} seconds.`)
end

local mainThread = coroutine.running()
local runningThreadCount = #TestCases

for i, testGroup in TestCases do
	if RUN_EACH_GROUP_IN_PARALLEL then
		local finished = false
		local thread = task.spawn(function()
			runTestGroup(testGroup)
			finished = true
			runningThreadCount -= 1
			if runningThreadCount == 0 and coroutine.status(mainThread) == "suspended" then coroutine.resume(mainThread) end
		end)

		if coroutine.status(thread) == "suspended" then warn(`Test group "{testGroup.Name}" yielded, running the next test...`) end
		if coroutine.status(thread) == "dead" and not finished then
			warn(`Test group "{testGroup.Name}" thread ended unexpectedly.`)
			runningThreadCount -= 1
			if runningThreadCount == 0 and coroutine.status(mainThread) == "suspended" then coroutine.resume(mainThread) end
		end
	else
		runTestGroup(testGroup)
	end
end

if runningThreadCount > 0 then coroutine.yield() end

local testEndTime = os.clock()
local totalDuration = testEndTime - testStartTime

warn(`Total tests run: {totalTests}, Passed: {totalPassed}, Failed: {totalTests - totalPassed}`)
warn(`Total test groups: {#TestCases}, Groups tested: {groupTested}`)
warn(`Groups passed: {groupPassed}, Groups failed: {groupTested - groupPassed}`)
warn(`Total duration: {totalDuration} seconds`)
warn(`All tests completed.`)
