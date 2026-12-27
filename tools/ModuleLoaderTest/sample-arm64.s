// Every relocation the loader applies on arm64 (the 16 and 32-bit
// absolute ones against small_absolute, which the test places low). Calls to the "kernel"
// are more than 128 MiB away (they need veneers), global data is
// reached through the GOT as Free Pascal reaches it.
	.section .text.first,"ax",@progbits
	.globl module_entry
module_entry:
	bl	kernel_routine
	b	kernel_routine
	bl	local_routine
	adrp	x0, :got:kernel_variable
	ldr	x0, [x0, :got_lo12:kernel_variable]
	adrp	x1, :got:module_variable
	ldr	x1, [x1, :got_lo12:module_variable]
	adrp	x2, module_constant
	add	x2, x2, :lo12:module_constant
	ldrb	w3, [x2, :lo12:module_bytes]
	ldrh	w3, [x2, :lo12:module_halves]
	ldr	w3, [x2, :lo12:module_words]
	ldr	x3, [x2, :lo12:module_doubles]
	ldr	q3, [x2, :lo12:module_quads]
	b.eq	local_routine
	tbz	x3, #3, local_routine
	ldr	x4, module_literal
	adr	x5, module_constant
	adrp	x6, :pg_hi21_nc:module_constant
	ret

	.section .text.second,"ax",@progbits
	.p2align 4
local_routine:
	ret
	.p2align 3
module_literal:
	.quad	0

	.section .rodata.table,"a",@progbits
	.p2align 4
module_constant:
	.quad	module_entry
	.quad	kernel_variable + 8
	.long	local_routine - .
	.quad	kernel_routine - .
	.p2align 4
module_quads:
	.zero	16
module_doubles:
	.zero	8
module_words:
	.zero	4
module_halves:
	.zero	2
module_bytes:
	.zero	2

	.section .data.values,"aw",@progbits
	.p2align 3
	.globl module_variable
module_variable:
	.quad	module_variable
	.long	module_variable - .
	.long	small_absolute
	.hword	small_absolute + 2
	.hword	module_counter - .

	.section .bss.counter,"aw",@nobits
	.p2align 4
module_counter:
	.zero	64
