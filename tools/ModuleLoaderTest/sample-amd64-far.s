# A 32-bit absolute field holding a kernel address: it does not fit and
# must be refused, never truncated.
	.section .data.far,"aw",@progbits
	.long	kernel_variable
