// See LICENSE for license details.
// The SD Host Controller standard's registers (src/sdhci_regs.sv, at byte 0x100 of the SD host's range) tried
// from the boot monitor as a standard driver uses them: the simulation's monitor only ('C', after the write
// test). It resets the host, sets the clock, brings the card up from CMD0, compares its CID with what this
// board's own registers read, reads four blocks the write test wrote and writes and reads back one of its
// own, all by SDMA, and tries the interrupt line. Then the host is given back to the board's own registers.
#define SDH_BASE     (LSD_BASE + 0x100)
#define SDH8(o)      (*(volatile uint8_t *)(SDH_BASE + (o)))
#define SDH16(o)     (*(volatile uint16_t *)(SDH_BASE + (o)))
#define SDH32(o)     (*(volatile uint32_t *)(SDH_BASE + (o)))
enum { SDH_SDMA = 0x00, SDH_BLKSZ = 0x04, SDH_BLKCNT = 0x06, SDH_ARG = 0x08, SDH_TMODE = 0x0c, SDH_CMD = 0x0e, SDH_RESP = 0x10,
       SDH_PRESENT = 0x24, SDH_HOSTCTL = 0x28, SDH_POWER = 0x29, SDH_CLOCK = 0x2c, SDH_TIMEOUT = 0x2e, SDH_SWRESET = 0x2f,
       SDH_INT = 0x30, SDH_ERR = 0x32, SDH_INT_EN = 0x34, SDH_ERR_EN = 0x36, SDH_INT_SIG = 0x38, SDH_ERR_SIG = 0x3a,
       SDH_CAPS = 0x40, SDH_VERSION = 0xfe };
// the command register's low byte: the response, and whether data goes with it
enum { SDH_R0 = 0x00, SDH_R2 = 0x09, SDH_R3 = 0x02, SDH_R1 = 0x1a, SDH_R1B = 0x1b, SDH_DATA = 0x20 };
// transfer mode
enum { SDH_T_DMA = 1, SDH_T_COUNT = 2, SDH_T_READ = 0x10, SDH_T_MULTI = 0x20 };
static uint32_t sdh_r[4], sdh_bs = 512;   // the answer; the block size of the next data
// 0, or the error interrupt status (0x8000: nothing came)
static int sdh_cmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t tmode, uint32_t blocks, uint64_t mem) {
  uint32_t st;
  for (uint64_t t0 = MTIME; SDH32(SDH_PRESENT) & 3; ) if (MTIME - t0 > CLOCK_HZ) return 0x8000;
  SDH16(SDH_INT) = 0xffff; SDH16(SDH_ERR) = 0xffff;
  if (how & SDH_DATA) { SDH32(SDH_SDMA) = (uint32_t)mem; SDH16(SDH_BLKSZ) = sdh_bs | 7 << 12; SDH16(SDH_BLKCNT) = blocks; }
  SDH32(SDH_ARG) = arg;
  SDH16(SDH_TMODE) = tmode;
  SDH16(SDH_CMD) = cmd << 8 | how;
  for (uint64_t t0 = MTIME; !((st = SDH16(SDH_INT)) & 0x8001); ) if (MTIME - t0 > CLOCK_HZ) return 0x8000;
  if (st & 0x8000) return SDH16(SDH_ERR);
  for (int i = 0; i < 4; i++) sdh_r[i] = SDH32(SDH_RESP + 4 * i);
  if ((how & SDH_DATA) || (how & 3) == 3) {
    for (uint64_t t0 = MTIME; !((st = SDH16(SDH_INT)) & 0x8002); ) if (MTIME - t0 > 2 * (uint64_t)CLOCK_HZ) return 0x8000;
    if (st & 0x8000) return SDH16(SDH_ERR);
  }
  return 0;
}
static void sdh_clock(uint32_t n) {        // the standard's divider: the base clock / 2n (0: the base clock)
  SDH16(SDH_CLOCK) = 0;
  SDH16(SDH_CLOCK) = (n & 0xff) << 8 | (n >> 8) << 6 | 1;
  while (!(SDH16(SDH_CLOCK) & 2)) ;
  SDH16(SDH_CLOCK) |= 4;
}
static int sdh_fail(const char *what, int e) {
  puts_("  SDHCI: "); puts_(what); puts_(" FAILED ("); puthex(e, 4); puts_(", present state "); puthex(SDH32(SDH_PRESENT), 8); puts_(")\n");
  LSD(lsd_reset) = 0;                       // the host back to the board's own registers
  sd_ready = 0;
  return 0;
}
static int sdh_test(const uint32_t *cid) {
  int e, n, bad = 0;
  uint32_t rca, hc, m;
  volatile uint8_t *mem = (volatile uint8_t *)(DDR_BASE + 0x200000);
  SDH8(SDH_SWRESET) = 1;
  // what the host says of itself: version 3.00; SDMA, 3.3 V, the base and timeout clocks in MHz
  uint32_t caps = SDH32(SDH_CAPS), base = caps >> 8 & 0xff;
  if (SDH16(SDH_VERSION) != 2 || !(caps & 1 << 22) || !(caps & 1 << 24) || !base) return sdh_fail("version and capabilities", caps >> 16);
  SDH32(SDH_ARG) = 0xdeadbeef; SDH16(SDH_BLKSZ) = 0x1234; SDH8(SDH_HOSTCTL) = 0x5a;
  if (SDH32(SDH_ARG) != 0xdeadbeef || SDH16(SDH_BLKSZ) != 0x1234 || SDH8(SDH_HOSTCTL) != 0x5a || SDH16(SDH_BLKCNT) != 0) return sdh_fail("registers", 0);
  SDH8(SDH_HOSTCTL) = 0;
  SDH8(SDH_POWER) = 0x0f; SDH8(SDH_TIMEOUT) = 0x0e;
  SDH16(SDH_INT_EN) = 0xffff; SDH16(SDH_ERR_EN) = 0xffff; SDH16(SDH_INT_SIG) = 0; SDH16(SDH_ERR_SIG) = 0;
  for (n = 1; base * 1000000 / (2 * n) > 400000; n++) ;
  sdh_clock(n);
  wait_ms(2);
  if ((e = sdh_cmd(0, 0, SDH_R0, 0, 0, 0))) return sdh_fail("CMD0", e);
  if ((e = sdh_cmd(8, 0x1aa, SDH_R1, 0, 0, 0)) || (sdh_r[0] & 0xfff) != 0x1aa) return sdh_fail("CMD8", e);
  for (n = 0; ; n++) {
    if ((e = sdh_cmd(55, 0, SDH_R1, 0, 0, 0)) || (e = sdh_cmd(41, 0x40ff8000, SDH_R3, 0, 0, 0))) return sdh_fail("ACMD41", e);
    if (sdh_r[0] >> 31) break;
    if (n == 1000) return sdh_fail("ACMD41 (busy)", 0);
    wait_ms(1);
  }
  hc = sdh_r[0] >> 30 & 1; m = hc ? 1 : 512;
  if ((e = sdh_cmd(2, 0, SDH_R2, 0, 0, 0))) return sdh_fail("CMD2", e);
  // the standard has the 136-bit answer less its CRC: bits 127..8 in 119..0
  for (int i = 0; i < 4; i++) if ((i == 3 ? sdh_r[0] << 8 : sdh_r[3 - i] << 8 | sdh_r[2 - i] >> 24) != cid[i]) bad++;
  if (bad) return sdh_fail("the CID", bad);
  if ((e = sdh_cmd(3, 0, SDH_R1, 0, 0, 0))) return sdh_fail("CMD3", e);
  rca = sdh_r[0] >> 16;
  if ((e = sdh_cmd(9, rca << 16, SDH_R2, 0, 0, 0))) return sdh_fail("CMD9", e);
  if ((e = sdh_cmd(7, rca << 16, SDH_R1B, 0, 0, 0))) return sdh_fail("CMD7", e);
  // what the card says of itself, 8 bytes on one line, by SDMA as Linux has it
  for (int i = 0; i < 32; i++) mem[i] = 0xee;
  sdh_bs = 8;
  if ((e = sdh_cmd(55, rca << 16, SDH_R1, 0, 0, 0)) || (e = sdh_cmd(51, 0, SDH_R1 | SDH_DATA, SDH_T_DMA | SDH_T_READ, 1, (uint64_t)mem))) return sdh_fail("ACMD51", e);
  if (mem[0] != 0x02 || mem[1] != 0x35 || mem[2] != 0x80 || mem[4] || mem[7]) bad++;
  for (int i = 8; i < 32; i++) if (mem[i] != 0xee) bad++;
  if (bad) return sdh_fail("the SCR", bad);
  if ((e = sdh_cmd(55, rca << 16, SDH_R1, 0, 0, 0)) || (e = sdh_cmd(6, 2, SDH_R1, 0, 0, 0))) return sdh_fail("ACMD6", e);
  SDH8(SDH_HOSTCTL) = 2;                     // four data lines
  sdh_clock(0);
  // its status, 64 bytes on four lines
  sdh_bs = 64;
  for (int i = 0; i < 96; i++) mem[i] = 0xee;
  if ((e = sdh_cmd(55, rca << 16, SDH_R1, 0, 0, 0)) || (e = sdh_cmd(13, 0, SDH_R1 | SDH_DATA, SDH_T_DMA | SDH_T_READ, 1, (uint64_t)mem))) return sdh_fail("ACMD13", e);
  if (mem[0] != 0x80 || mem[8] != 0x04 || mem[10] != 0x10 || mem[12] != 0x01 || mem[13] != 0x04 || mem[63]) bad++;
  for (int i = 64; i < 96; i++) if (mem[i] != 0xee) bad++;
  if (bad) return sdh_fail("the SD status", bad);
  sdh_bs = 512;
  // the four blocks the write test left at 200
  for (int i = 0; i < 2048 + 16; i++) mem[i] = 0xee;
  if ((e = sdh_cmd(18, 200 * m, SDH_R1 | SDH_DATA, SDH_T_DMA | SDH_T_COUNT | SDH_T_READ | SDH_T_MULTI, 4, (uint64_t)mem))) return sdh_fail("reading four blocks", e);
  if ((e = sdh_cmd(12, 0, SDH_R1B, 0, 0, 0))) return sdh_fail("CMD12", e);
  for (int i = 0; i < 2048; i++) if (mem[i] != sd_pat(200 + i / 512, i % 512)) bad++;
  for (int i = 2048; i < 2048 + 16; i++) if (mem[i] != 0xee) bad++;
  if (bad) return sdh_fail("four blocks read", bad);
  // one of its own, written and read back, with the interrupt line this time
  for (int i = 0; i < 512; i++) mem[4096 + i] = sd_pat(300, i);
  if ((e = sdh_cmd(24, 300 * m, SDH_R1 | SDH_DATA, SDH_T_DMA, 1, (uint64_t)(mem + 4096)))) return sdh_fail("writing a block", e);
  if ((e = sdh_cmd(13, rca << 16, SDH_R1, 0, 0, 0)) || (sdh_r[0] >> 9 & 15) != 4) return sdh_fail("the card's state after the write", sdh_r[0] >> 9 & 15);
  SDH16(SDH_INT_SIG) = 2; PLIC(4 * 4) = 1; PLIC(0x2000) = 1 << 4;
  uint32_t before = PLIC(0x200004);
  PLIC(0x200004) = before;
  if ((e = sdh_cmd(17, 300 * m, SDH_R1 | SDH_DATA, SDH_T_DMA | SDH_T_READ, 1, (uint64_t)(mem + 8192)))) return sdh_fail("reading a block", e);
  uint32_t claim = PLIC(0x200004);
  SDH16(SDH_INT) = 0xffff;
  PLIC(0x200004) = claim;
  uint32_t after = PLIC(0x200004);
  SDH16(SDH_INT_SIG) = 0; PLIC(0x2000) = 0; PLIC(4 * 4) = 0;
  for (int i = 0; i < 512; i++) if (mem[8192 + i] != sd_pat(300, i)) bad++;
  if (bad) return sdh_fail("the block read back", bad);
  if (before != 0 || claim != 4 || after != 0) return sdh_fail("the interrupt", claim << 8 | before << 4 | after);
  // twelve blocks, more than the host's buffer holds, written and read back with the count sent first (CMD23)
  for (int i = 0; i < 12 * 512; i++) { mem[0x4000 + i] = sd_pat(400 + i / 512, i % 512); mem[0x8000 + i] = 0; }
  for (int i = 0; i < 16; i++) mem[0x8000 + 12 * 512 + i] = 0xee;
  if ((e = sdh_cmd(23, 12, SDH_R1, 0, 0, 0)) || (e = sdh_cmd(25, 400 * m, SDH_R1 | SDH_DATA, SDH_T_DMA | SDH_T_COUNT | SDH_T_MULTI, 12, (uint64_t)(mem + 0x4000))))
    return sdh_fail("writing twelve blocks", e);
  for (n = 0; ; n++) {
    if ((e = sdh_cmd(13, rca << 16, SDH_R1, 0, 0, 0))) return sdh_fail("CMD13", e);
    if ((sdh_r[0] >> 9 & 15) == 4) break;
    if (n == 1000) return sdh_fail("the card's state after twelve blocks", sdh_r[0] >> 9 & 15);
  }
  if ((e = sdh_cmd(23, 12, SDH_R1, 0, 0, 0)) || (e = sdh_cmd(18, 400 * m, SDH_R1 | SDH_DATA, SDH_T_DMA | SDH_T_COUNT | SDH_T_READ | SDH_T_MULTI, 12, (uint64_t)(mem + 0x8000))))
    return sdh_fail("reading twelve blocks", e);
  for (int i = 0; i < 12 * 512; i++) if (mem[0x8000 + i] != sd_pat(400 + i / 512, i % 512)) bad++;
  for (int i = 0; i < 16; i++) if (mem[0x8000 + 12 * 512 + i] != 0xee) bad++;
  if (bad) return sdh_fail("twelve blocks read back", bad);
  // a command that gets no answer (CMD0, with one asked for): the standard's time-out, and no more
  if ((e = sdh_cmd(0, 0, SDH_R1, 0, 0, 0)) != 1) return sdh_fail("a command without an answer", e);
  // then, as Linux does after any error, the command and data sides reset: the bits stand until it is done
  SDH8(SDH_SWRESET) = 6;
  for (uint64_t t0 = MTIME; SDH8(SDH_SWRESET) & 6; ) if (MTIME - t0 > CLOCK_HZ) return sdh_fail("the reset after a time-out", SDH8(SDH_SWRESET));
  if (SDH32(SDH_PRESENT) & 3) return sdh_fail("the host idle after a time-out", 0);
  if ((e = sdh_cmd(0, 0, SDH_R0, 0, 0, 0))) return sdh_fail("CMD0 after the reset", e);
  puts_("  SDHCI: version 3.00, base clock "); putdec(base); puts_(" MHz; card brought up, CID as before, SCR and status, 4 blocks read, 1 and 12 written and read back by SDMA, interrupt, time-out: OK\n");
  LSD(lsd_reset) = 0;                       // the host back to the board's own registers
  sd_ready = 0;
  return 1;
}
