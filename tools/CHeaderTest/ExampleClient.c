/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

/*
 * Calls ExampleLibrary (a Pascal library) through example.h, the header
 * scripts/make-c-headers.py wrote from ExampleInterface.pas: constants,
 * an opaque handle, a record passed by reference and filled in, a
 * callback and a string buffer (make c-header-example-test). Prints every
 * failed check and exits with 1 if there was one.
 */
#include <stdio.h>
#include <string.h>

#include <example.h>

static int failures;

static void check(int condition, const char *what) {
	if (!condition) {
		printf("c-header-example: FAILED: %s\n", what);
		failures++;
	}
}

static bool stop_after_three(int64_t value, void *context) {
	int64_t *sum = context;
	*sum += value;
	return value < 3;
}

int main(void) {
	check(EXAMPLE_VERSION == 3, "EXAMPLE_VERSION");
	check(EXAMPLE_COUNTER_SATURATE == 0x80000000u, "EXAMPLE_COUNTER_SATURATE");
	check(strcmp(EXAMPLE_GREETING, "hello from Pascal") == 0, "EXAMPLE_GREETING");

	example_counter up = example_create_counter(10, 0);
	example_counter down = example_create_counter(10, EXAMPLE_COUNTER_COUNT_DOWN);
	check(example_step(up, 5) == 15, "counting up");
	check(example_step(up, -20) == -5, "a negative step");
	check(example_step(down, 4) == 6, "counting down");
	example_destroy_counter(up);
	example_destroy_counter(down);

	struct example_point first = { 1, -2, "first" };
	struct example_point second = { 40, 7, "second" };
	struct example_point sum;
	memset(&sum, 0xAA, sizeof(sum));
	check(example_add_points(&first, &second, &sum) == 41, "the sum's x returned");
	check(sum.x == 41 && sum.y == 5, "the sum filled in");
	check(strcmp(sum.name, "first") == 0, "the sum's name");

	int64_t visited_sum = 0;
	check(example_visit_values(10, stop_after_three, &visited_sum) == 3, "the callback stops the visit");
	check(visited_sum == 6, "the callback's context");

	char greeting[EXAMPLE_NAME_CAPACITY];
	example_greet(greeting, sizeof(greeting));
	check(strcmp(greeting, EXAMPLE_GREETING) == 0, "the greeting copied");
	example_greet(greeting, 6);
	check(strcmp(greeting, "hello") == 0, "the greeting cut to the buffer");

	if (failures)
		return 1;
	printf("c-header-example: all checks passed\n");
	return 0;
}
