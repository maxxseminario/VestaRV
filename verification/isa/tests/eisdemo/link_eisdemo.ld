/* link_eisdemo.ld -- rv32ui-p-eisdemo: one image for hart 0 and tile hart 1 (8 KiB TCM, 0x8000-0x9FFF).
 * No ISR, no NPU sections: the image runs from 0x8200 to at most 0x9B80; the reference table
 * (eisdemo_main.c TAB_ADDR, 150 cos/sin pairs) is 0x9B80-0x9DD7;
 * the stack grows down from 0x9FF0 (eis_main 192 B + deepest finish chain ~260 B, -fstack-usage). */
OUTPUT_ARCH( "riscv" )
ENTRY(_start)

SECTIONS
{
  . = 0x00008000;
  .ivt : {
    KEEP(*(.ivt))
    . = ALIGN(4);
  }
  /* .bss (the calibration table, a counter: 128 B) in the IVT slack below 0x8200; not loaded,
   * the tile writes every byte it reads */
  .bss : { *(.bss .bss.* .sbss .sbss.* COMMON) }
  ASSERT(. <= 0x8200, "eisdemo .bss overruns the IVT slack")
  . = 0x00008200;
  .text.init 0x00008200 : SUBALIGN(4) { *(.text.init) }
  .tohost : { *(.tohost) }
  . = ALIGN(4);
  .text : { *(.text .text.*) *(.rodata .rodata.* .srodata .srodata.*) }
  . = ALIGN(4);
  .data : { *(.data .data.* .sdata .sdata.*) }
  ASSERT(. <= 0x9B80, "eisdemo image reaches the reference table")
  _end = .;
}
