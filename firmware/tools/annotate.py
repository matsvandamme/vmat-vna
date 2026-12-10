#!/usr/bin/env python3
"""Annotate Ghidra pseudocode: append the 32-bit literal behind each DAT_/PTR_ token that lies inside the image.
usage: annotate.py IMAGE BASE(hex) IN.c OUT.c"""
import re, struct, sys
img = open(sys.argv[1], 'rb').read(); base = int(sys.argv[2], 16)
PERIPH = {0x40000000:'TIM2',0x40000400:'TIM3',0x40000800:'TIM4',0x40000C00:'TIM5',0x40001000:'TIM6',0x40001400:'TIM7',
 0x40002800:'RTC',0x40002C00:'WWDG',0x40003000:'IWDG',0x40003800:'SPI2',0x40003C00:'SPI3',0x40004400:'USART2',
 0x40004800:'USART3',0x40004C00:'UART4',0x40005000:'UART5',0x40005400:'I2C1',0x40005800:'I2C2',0x40005C00:'USB',
 0x40006000:'USBRAM',0x40006400:'CAN',0x40006C00:'BKP',0x40007000:'PWR',0x40007400:'DAC',0x40010000:'AFIO',
 0x40010400:'EXTI',0x40010800:'GPIOA',0x40010C00:'GPIOB',0x40011000:'GPIOC',0x40011400:'GPIOD',0x40011800:'GPIOE',
 0x40011C00:'GPIOF',0x40012000:'GPIOG',0x40012400:'ADC1',0x40012800:'ADC2',0x40012C00:'TIM1',0x40013000:'SPI1',
 0x40013400:'TIM8',0x40013800:'USART1',0x40013C00:'ADC3',0x40018000:'SDIO',0x40020000:'DMA1',0x40020400:'DMA2',
 0x40021000:'RCC',0x40022000:'FLASH',0x40023000:'CRC',0xA0000000:'FSMC',0xE000E000:'SCS',0xE000ED00:'SCB',0xE000E100:'NVIC',0xE000E010:'SysTick'}
def name(v):
    for b, n in PERIPH.items():
        if b <= v < b + 0x400:
            return n + ('+0x%x' % (v - b) if v != b else '')
    if 0x42000000 <= v < 0x44000000:
        off = v - 0x42000000; byte = 0x40000000 + off // 32; bit = (off % 32) // 4
        return 'BB(%s bit%d)' % (name(byte) or hex(byte), bit)
    return ''
def sub(m):
    a = int(m.group(2), 16); o = a - base
    if 0 <= o <= len(img) - 4:
        v = struct.unpack_from('<I', img, o)[0]
        n = name(v)
        return '%s/*=0x%x%s*/' % (m.group(0), v, ' ' + n if n else '')
    return m.group(0)
src = open(sys.argv[3]).read()
out = re.sub(r'\b(_?DAT_|PTR_[A-Za-z_]*_?)(0[0-9a-f]{7})\b', sub, src)
open(sys.argv[4], 'w').write(out)
