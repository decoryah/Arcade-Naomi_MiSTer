/* mie.ld: the MIE processor's 8 KB RAM (rtl/naomi_maple.sv) */
MEMORY { ram (rwx) : ORIGIN = 0, LENGTH = 8K }
SECTIONS
{
	.text : { *(.vectors) *(.text*) *(.rodata*) } > ram
	.data : { *(.data*) } > ram
	. = ALIGN(4);
	__bss_start = .;
	.bss : { *(.bss*) *(COMMON) } > ram
	. = ALIGN(4);
	__bss_end = .;
	__stack_top = 8K;
	/DISCARD/ : { *(.ARM.exidx*) *(.ARM.attributes) *(.comment) }
}
