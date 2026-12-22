OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  . = 0x8000;
  .text : { *(.ivt) . = 0x200; *(.text.init) *(.text*) }
  . = 0x10000;
  .flash : { *(.flash) }
}
