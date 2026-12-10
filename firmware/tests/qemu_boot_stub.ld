MEMORY { flash (rx) : ORIGIN = 0x08000000, LENGTH = 64K }
SECTIONS { .vectors : { KEEP(*(.vectors)) } > flash  .text : { *(.text*) } > flash }
