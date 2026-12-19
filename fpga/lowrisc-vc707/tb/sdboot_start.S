.section .text.start
.globl _start
_start:
  la sp, _stack
  call payload
1: j 1b
