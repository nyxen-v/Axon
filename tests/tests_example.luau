--// Types \\--

type TestCase = {
	Name: string?,
	Description: string?,

	ShouldRun: boolean?,
	TestCases: { TestCase }?,
} & {
	Input: { any },
	Expected: any?,
	Function: (...any) -> any,
}

type table<K = any, V = any> = { [K]: V }

--// Auxiliary Functions \\--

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

--// Tests \\--

local UnitTest = {
	Name = "UnitTestTemplate",
	Description = [[
A concise, self-contained template for writing unit tests.

Guidelines:
- Purpose: Verify a single unit of behavior (function, module) in isolation.
- Structure: Each TestCase should include Function or TestCases fields. If Function is present, Input and Expected may be provided.
- Determinism: Tests must be deterministic and not depend on external or mutable global state.
- Independence: Tests must be independent of one another; reset any shared state between tests.
- Assertions: Prefer returning values for comparison or use assertions inside Function. If manual inspection is required, mark that in the Description.
- Edge cases: Cover normal, boundary, and error conditions where appropriate.
- Time and side-effects: Keep runtime short and avoid long-running or side-effectful operations. Use mocking/stubbing for external dependencies.
- Skipping: Use ShouldRun = false to skip unstable or environment-dependent cases.
- Organization: Use nested TestCases to group related checks and improve readability.

This template is intended as a starting point; adapt it for your project's conventions and test runner.
    ]],
	ShouldRun = false,
	TestCases = {

		{
			Name = "Nested Test Cases Example",
			Description = "This is an example of nested test cases. It can be used in order to categorize related tests.",

			ShouldRun = true,
			TestCases = {
				{
					Name = "Test Case #1",
					Description = "This is an example test case.",
					ShouldRun = true,
					Input = { 1, 2 },
					Expected = 3,
					Function = function(a: number, b: number): number
						return a + b
					end,
				},

				{
					Name = "Test Case #2",
					Description = "This is another example test case.",
					ShouldRun = false, -- This test case will be skipped.
					Input = { 5, 7 },
					Expected = 12,
					Function = function(a: number, b: number): number
						assert(false, "This test case will fail if ran.")
						return a + b
					end,
				},
			},
		},

		{
			Name = "Test Case #3",
			Description = "If direct comparsion isn't possible, use assertions inside Function.",
			ShouldRun = false, -- This test case will be skipped.
			-- Input and Expected are optional.
			Function = function()
				local input = { "a" }
				local expected = { "a" }

				-- Direct comparison of tables won't work; use assertions instead.
				assert(deepEqual(input, expected), "Tables are not deeply equal.")

				return
			end,
		},
	},
}

--// Return \\--

return UnitTest
