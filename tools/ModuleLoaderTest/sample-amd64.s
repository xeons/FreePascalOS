# Every relocation the loader applies on amd64, against symbols of the
# module and of the "kernel" (undefined here, given addresses by the
# test), in sections of each region. run-module-loader-test.py links it
# with GNU ld at the same places and compares.
	.section .text.first,"ax",@progbits
	.globl module_entry
module_entry:
	call	kernel_routine
	call	kernel_routine@PLT
	call	local_routine
	movq	$kernel_variable, %rax
	movq	$module_variable, %rax
	movabsq	$kernel_variable, %rax
	leaq	module_constant(%rip), %rax
	leaq	kernel_variable+16(%rip), %rax
	jmp	*jump_table(,%rax,8)
	ret

	.section .text.second,"ax",@progbits
	.p2align 4
local_routine:
	movl	module_counter(%rip), %eax
	ret

	.section .rodata.table,"a",@progbits
	.p2align 3
jump_table:
	.quad	module_entry
	.quad	local_routine
	.quad	kernel_routine
module_constant:
	.long	kernel_routine - .
	.quad	kernel_variable - .
	.long	local_routine - .

	.section .data.values,"aw",@progbits
	.p2align 3
module_variable:
	.quad	module_variable
	.quad	kernel_variable + 8
	.quad	module_counter
	.long	small_absolute
	.long	small_absolute + 4

	.section .bss.counter,"aw",@nobits
	.p2align 6
module_counter:
	.zero	256
