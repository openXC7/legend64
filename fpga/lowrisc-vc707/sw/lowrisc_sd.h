// See LICENSE for license details.
// The VC707's SD slot from legend64's boot monitor, through lowRISC's SD host (src/main/verilog/sd_top.sv in
// board/vc707/src/sd_periph.sv), for judging the hardware before Linux has it. The sequences are those of
// lowRISC's bare-metal driver (bare_metal/examples/drivers/mmc/lowrisc_mmc.c); the register numbers are its
// (arch/riscv/include/asm/lowrisc-sdhi.h), except that register 1 is a clock divider here.
// sd_report() ('c') writes nothing to the card: the registers, the interrupt line, the card's initialisation
// (CMD0, 8, ACMD41, CMD2, 3, 9, 7), its SCR over one data line and block 0 over four, eight blocks in one
// transfer through the buffer, then 40 blocks by DMA into main memory (20 KiB a little below the top of RAM,
// put back afterwards), the processor reading what the DMA wrote over what it had itself just written there
// (so through the cache). With -DSD_WRITE_TEST (the simulation's monitor only) 'C' also writes block 100 from
// the buffer and blocks 200..203 by DMA, and reads them back.
#define LSD_BASE     0x40008000UL
#define LSD(n)       REG64(LSD_BASE + 8 * (n))
#define LSD_BUF      ((volatile uint8_t *)(LSD_BASE + 0x4000))      /* 4 KiB: eight blocks */
enum { lsd_align, lsd_div, lsd_arg, lsd_cmd, lsd_setting, lsd_start, lsd_reset, lsd_blkcnt, lsd_blksize, lsd_timeout,
       lsd_dma, lsd_irq_en, lsd_led = 15 };
enum { lsd_resp0, lsd_resp1, lsd_resp2, lsd_resp3, lsd_wait, lsd_status, lsd_packet0, lsd_packet1, lsd_data_wait,
       lsd_trans_cnt, lsd_detect = 12, lsd_xfr_addr, lsd_irq_stat };
enum { LSD_NONE = 0, LSD_SHORT = 1, LSD_LONG = 3, LSD_DATA = 4, LSD_WRITE = 8, LSD_READ = 0x10, LSD_WIDE = 0x20 };
enum { LSD_ST_DATA_CRC_OK = 1 << 5, LSD_ST_CRC_OK = 1 << 6, LSD_ST_INDEX_OK = 1 << 7, LSD_ST_CMD_END = 1 << 8, LSD_ST_DATA_END = 1 << 10 };
#define PLIC(o)      REG32(0x0c000000UL + (o))
static int sd_hc;                          // the card takes block numbers (else byte addresses)
static int sd_ready;                       // the card has been initialised and switched to four data lines (sd_start)
static uint32_t sd_rca, sd_wide, sd_tmo_clocks, sd_r[4];
static uint32_t sd_done;                   // blocks the last DMA transfer did (a read may end short: see sd_read_mem)
static uint64_t sd_dma;                    // the next data command's place in main memory (0: the buffer)
#define LSD_MEM      (DDR_BASE + DDR_SIZE - 0x8000)                /* for the DMA test: 20 KiB and a guard each side */

// the SD clock: the system clock / (2 * (n + 1)), not above hz
static uint32_t sd_clock(uint32_t hz) {
  uint32_t n = (CLOCK_HZ + 2 * hz - 1) / (2 * hz);
  n = n ? n - 1 : 0; if (n > 255) n = 255;
  LSD(lsd_div) = n;
  sd_tmo_clocks = CLOCK_HZ / (2 * (n + 1)) / 2;      // half a second of SD clocks
  return CLOCK_HZ / (2 * (n + 1));
}
static void sd_idle(void) { LSD(lsd_reset) = 5; LSD(lsd_start) = 0; LSD(lsd_reset) = 7; }
// 0, or what went wrong: 1 no answer, 2 the answer's CRC, 0x10 the data did not end, 0x20 the data's CRC,
// 0x40 the card refused a written block (its answer is in the low bits of the data wait count: 5 a bad CRC, 6 a write error)
// (the host's "index ok" flag is only right for a long answer, and lowRISC's drivers do not look at it)
static int sd_read_mem(uint32_t lba, uint32_t n, uint64_t dest);
static int sd_cmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t blocks, uint32_t blksize) {
  int e = 0;
  uint32_t st;
  // the command engine leaves its last command when it has seen "start" low for an SD clock: wait for that
  LSD(lsd_start) = 0;
  for (uint64_t t0 = MTIME; LSD(lsd_status) & LSD_ST_CMD_END; ) if (MTIME - t0 > CLOCK_HZ / 100) break;
  LSD(lsd_reset) = 5;                       // the clock on, the command engine out of reset, the data engine in
  LSD(lsd_align) = 0; LSD(lsd_arg) = arg; LSD(lsd_cmd) = cmd;
  LSD(lsd_setting) = how | ((how & LSD_DATA) ? sd_wide : 0);
  if (how & LSD_DATA) { LSD(lsd_blkcnt) = blocks; LSD(lsd_blksize) = blksize; }
  LSD(lsd_dma) = (how & LSD_DATA) && sd_dma ? sd_dma | 1 : 0;
  LSD(lsd_start) = 0;
  LSD(lsd_reset) = 7;
  LSD(lsd_timeout) = sd_tmo_clocks;
  LSD(lsd_start) = 1;
  for (uint64_t t0 = MTIME; !((st = LSD(lsd_status)) & LSD_ST_CMD_END); ) if (MTIME - t0 > CLOCK_HZ) { e = 1; break; }
  if (!e && (how & 3)) {
    if (LSD(lsd_wait) >= sd_tmo_clocks) e = 1;
    else if (!(st & LSD_ST_CRC_OK) && cmd != 41 && !(how == LSD_LONG)) e = 2;
  }
  for (int i = 0; i < 4; i++) sd_r[i] = LSD(lsd_resp0 + i);
  if (!e && (how & LSD_DATA)) {
    for (uint64_t t0 = MTIME; !((st = LSD(lsd_status)) & LSD_ST_DATA_END); ) if (MTIME - t0 > 2 * (uint64_t)CLOCK_HZ) { e = 0x10; break; }
    if (!e && LSD(lsd_data_wait) >= 0xffffffe0u) e = 0x40;     // the card's answer to a written block was not "taken"
    else if (!e && LSD(lsd_data_wait) >= sd_tmo_clocks) e = 0x10;
    // the host's "data CRC ok" is the four lines' together after a read: it says nothing of a read on one line
    // (three lines carry no CRC) or of a write (the card's answer to each block is checked by the host: see above)
    else if (!e && (how & LSD_READ) && sd_wide && !(st & LSD_ST_DATA_CRC_OK)) e = 0x20;
  }
  if (how & LSD_DATA) sd_done = LSD(lsd_dma);
  sd_idle();
  sd_dma = 0;
  return e;
}
#define SD_RSP (sd_r[0])                   /* a short response's 32 bits */
static uint32_t sd_long(int i) { return i == 3 ? sd_r[0] << 8 : sd_r[3 - i] << 8 | sd_r[2 - i] >> 24; }   // 0: bits 127:96 ... 3: bits 31:8
static int sd_acmd(uint32_t cmd, uint32_t arg, uint32_t how, uint32_t blocks, uint32_t blksize) {
  int e = sd_cmd(55, sd_rca << 16, LSD_SHORT, 0, 0);
  return e ? e : sd_cmd(cmd, arg, how, blocks, blksize);
}
static uint32_t sd_cid[4];                 // the card's CID as sd_init() read it
static int sd_fail(const char *what, int e) {
  puts_("  SD "); puts_(what); puts_(": FAILED (");
  puts_(e & 1 ? "no answer" : e & 2 ? "the answer's CRC" : e & 0x10 ? "no data" : e & 0x40 ? "the card refused a written block" : "the data's CRC");
  puts_(", status "); puthex(LSD(lsd_status), 8); puts_(", waited "); putdec(LSD(lsd_wait)); puts_(" / "); putdec(LSD(lsd_data_wait));
  puts_(" clocks, transferred "); putdec(LSD(lsd_trans_cnt)); puts_(")\n");
  return 0;
}
static int sd_init(void) {
  int e, n;
  uint32_t r[4];
  sd_rca = 0; sd_hc = 0; sd_wide = 0;
  LSD(lsd_reset) = 0; wait_ms(1);
  puts_("  SD clock "); putdec(sd_clock(400000)); puts_(" Hz");
  LSD(lsd_reset) = 4; wait_ms(2);                               // the clock alone, for more than 74 periods
  sd_cmd(0, 0, LSD_NONE, 0, 0);
  int v2 = !sd_cmd(8, 0x1aa, LSD_SHORT, 0, 0) && (SD_RSP & 0xfff) == 0x1aa;
  for (n = 1; ; n++) {
    if ((e = sd_acmd(41, 0x00ff8000 | (v2 ? 1u << 30 : 0), LSD_SHORT, 0, 0))) { putch('\n'); return sd_fail("ACMD41", e); }
    if (SD_RSP >> 31) break;
    if (n == 1000) { puts_("\n  SD: the card stays busy (OCR "); puthex(SD_RSP, 8); puts_(")\n"); return 0; }
    wait_ms(1);
  }
  sd_hc = (SD_RSP >> 30) & 1;
  puts_("; card: OCR "); puthex(SD_RSP, 8); puts_(sd_hc ? " (block addressed" : " (byte addressed");
  puts_(v2 ? ", answers CMD8), ready after " : ", no CMD8), ready after "); putdec(n); puts_(n == 1 ? " try\n" : " tries\n");
  if ((e = sd_cmd(2, 0, LSD_LONG, 0, 0))) return sd_fail("CMD2", e);
  puts_("  CID "); for (int i = 0; i < 4; i++) puthex(sd_cid[i] = sd_long(i), 8);
  if ((e = sd_cmd(3, 0, LSD_SHORT, 0, 0))) return sd_fail("CMD3", e);
  sd_rca = SD_RSP >> 16;
  if ((e = sd_cmd(9, sd_rca << 16, LSD_LONG, 0, 0))) return sd_fail("CMD9", e);
  for (int i = 0; i < 4; i++) r[i] = sd_long(i);
  puts_("\n  CSD "); for (int i = 0; i < 4; i++) puthex(r[i], 8);
  uint64_t blocks = (r[0] >> 30) == 1 ? ((uint64_t)((r[1] & 0x3f) << 16 | r[2] >> 16) + 1) << 10
                  : (uint64_t)(((r[1] & 0x3ff) << 2 | r[2] >> 30) + 1) << (((r[2] >> 15) & 7) + 2 + ((r[1] >> 16) & 15) - 9);
  puts_(": "); putdec(blocks); puts_(" blocks, "); putsize(blocks << 9); puts_(", RCA "); puthex(sd_rca, 4); putch('\n');
  if ((e = sd_cmd(7, sd_rca << 16, LSD_SHORT, 0, 0))) return sd_fail("CMD7", e);
  return 1;
}
static uint32_t sd_sum(const volatile uint8_t *p, int n) { uint32_t s = 0; while (n--) s = s * 31 + *p++; return s; }
#ifndef SD_FAST_HZ
#define SD_FAST_HZ 6250000                 /* the clock for data, once the card is known */
#endif
static int sd_report(void) {
  int e, ok = 0;
  sd_ready = 0;
  LSD(lsd_arg) = 0xdeadbeef;
  int reg_ok = LSD(16 + lsd_arg) == 0xdeadbeef;
  LSD(lsd_arg) = 0x12345678;
  reg_ok &= LSD(16 + lsd_arg) == 0x12345678 && LSD(31) == 0xdeadbeef;
  for (int i = 0; i < 16; i++) LSD_BUF[4080 + i] = 0x30 + i;
  for (int i = 0; i < 16; i++) reg_ok &= LSD_BUF[4080 + i] == 0x30 + i;
  puts_("  SD host registers and buffer: "); puts_(reg_ok ? "OK" : "FAILED");
  // the interrupt line: "card present" is a level; through the PLIC (source 4)
  LSD(lsd_irq_en) = LSD(lsd_detect) & 1 ? 4 : 8; PLIC(4 * 4) = 1; PLIC(0x2000) = 1 << 4;
  wait_ms(1);
  uint32_t claim = PLIC(0x200004);
  LSD(lsd_irq_en) = 0; PLIC(0x200004) = claim; PLIC(0x2000) = 0; PLIC(4 * 4) = 0;
  puts_(claim == 4 ? ", interrupt OK" : ", interrupt FAILED");
  puts_(LSD(lsd_detect) & 1 ? ", no card in the slot\n" : ", a card is in the slot\n");
  if (LSD(lsd_detect) & 1) return 0;
  if (sd_init()) {
    puts_("  data at "); putdec(sd_clock(SD_FAST_HZ)); puts_(" Hz\n");
    // the SCR, eight bytes on one data line
    for (int i = 0; i < 8; i++) LSD_BUF[i] = 0xa5;
    if ((e = sd_acmd(51, 0, LSD_SHORT | LSD_DATA | LSD_READ, 1, 8))) sd_fail("SCR (one data line)", e);
    else { puts_("  SCR "); for (int i = 0; i < 8; i++) puthex(LSD_BUF[i], 2); puts_(" (one data line)\n"); }
    // block 0 on four
    if ((e = sd_acmd(6, 2, LSD_SHORT, 0, 0))) sd_fail("ACMD6", e);
    else {
      sd_wide = LSD_WIDE;
      for (int i = 0; i < 512; i++) LSD_BUF[i] = 0x5a;
      if ((e = sd_cmd(17, 0, LSD_SHORT | LSD_DATA | LSD_READ, 1, 512))) sd_fail("block 0 (four data lines)", e);
      else {
        const volatile uint8_t *b = LSD_BUF;
        puts_("  SD block 0: checksum "); puthex(sd_sum(b, 512), 8); puts_(", signature "); puthex(b[510] << 8 | b[511], 4); putch('\n');
        for (int p = 0; p < 4; p++) {
          uint8_t q[16];
          for (int i = 0; i < 16; i++) q[i] = b[446 + 16 * p + i];
          if (!q[4]) continue;
          puts_("    partition "); putdec(p + 1); puts_(": type "); puthex(q[4], 2); puts_(", from block "); putdec(rdle32(q + 8));
          puts_(", "); putsize((uint64_t)rdle32(q + 12) << 9); putch('\n');
        }
        ok = 1;
        // eight blocks in one transfer (the whole buffer)
        if ((e = sd_cmd(18, 0, LSD_SHORT | LSD_DATA | LSD_READ, 8, 512)) | sd_cmd(12, 0, LSD_SHORT, 0, 0)) { if (e) sd_fail("blocks 0..7 in one transfer", e); ok = !e; }
        if (!e) { puts_("  SD blocks 0..7 in one transfer: checksum "); puthex(sd_sum(LSD_BUF, 4096), 8); putch('\n'); }
        if (!e) {      // 40 blocks by DMA
          static uint8_t keep[40 * 512 + 512];
          volatile uint8_t *m = (volatile uint8_t *)LSD_MEM;
          int n = 40 * 512, clean = 1, same = 1;
          for (int i = 0; i < n + 512; i++) { keep[i] = m[i]; m[i] = 0x5a; }
          sd_dma = LSD_MEM + 256;
          if ((e = sd_read_mem(0, 40, LSD_MEM + 256))) { sd_fail("blocks 0..39 by DMA", e); ok = 0; }
          if (!e) {
            for (int i = 0; i < 256; i++) if (m[i] != 0x5a || m[256 + n + i] != 0x5a) clean = 0;
            // against the same blocks read one at a time through the buffer (not in the simulation's monitor:
            // there the testbench compares the checksum with the card's)
#ifndef SD_WRITE_TEST
            for (int b = 0; b < 40 && !e; b++) {
              if ((e = sd_cmd(17, sd_hc ? b : b * 512, LSD_SHORT | LSD_DATA | LSD_READ, 1, 512))) { sd_fail("a block of 0..39", e); break; }
              for (int i = 0; i < 512; i++) if (m[256 + 512 * b + i] != LSD_BUF[i]) same = 0;
            }
#else
            // (the data went through the buffer, eight blocks at a time: what is left in it is the last eight)
            for (int i = 0; i < 4096; i++) if (m[256 + 32 * 512 + i] != LSD_BUF[i]) same = 0;
#endif
            puts_("  SD blocks 0..39 by DMA: checksum "); puthex(sd_sum(m + 256, n), 8);
            puts_(clean ? ", memory round them untouched" : ", THE MEMORY ROUND THEM WAS CHANGED");
            puts_(same ? ", as the buffer read them\n" : ", NOT AS THE BUFFER READ THEM\n");
            ok = clean && same;
          }
          for (int i = 0; i < n + 512; i++) m[i] = keep[i];
        }
      }
    }
  }
  return ok;
}
#ifdef SD_WRITE_TEST
static uint8_t sd_pat(uint32_t blk, int i) { return (uint8_t)((i * 7 + blk * 13 + 5) ^ (i >> 3)); }
#include "lowrisc_sdhci.h"
static void sd_write_test(void) {
  uint32_t m = sd_hc ? 1 : 512;
  int e, bad = 0;
  if (!sd_report()) return;
  for (int i = 0; i < 512; i++) LSD_BUF[i] = sd_pat(100, i);
  if ((e = sd_cmd(24, 100 * m, LSD_SHORT | LSD_DATA | LSD_WRITE, 1, 512))) { sd_fail("writing a block", e); return; }
  volatile uint8_t *mem = (volatile uint8_t *)(DDR_BASE + 0x100000);
  for (int i = 0; i < 2048; i++) mem[i] = sd_pat(200 + i / 512, i % 512);
  sd_dma = DDR_BASE + 0x100000;
  if ((e = sd_cmd(25, 200 * m, LSD_SHORT | LSD_DATA | LSD_WRITE, 4, 512)) | sd_cmd(12, 0, LSD_SHORT, 0, 0)) if (e) { sd_fail("writing four blocks", e); return; }
  for (int i = 0; i < 2048; i++) mem[4096 + i] = 0;
  sd_dma = DDR_BASE + 0x101000;
  if ((e = sd_cmd(18, 200 * m, LSD_SHORT | LSD_DATA | LSD_READ, 4, 512)) | sd_cmd(12, 0, LSD_SHORT, 0, 0)) if (e) { sd_fail("reading four blocks", e); return; }
  for (int i = 0; i < 2048; i++) if (mem[4096 + i] != sd_pat(200 + i / 512, i % 512)) bad++;
  if ((e = sd_cmd(17, 100 * m, LSD_SHORT | LSD_DATA | LSD_READ, 1, 512))) { sd_fail("reading a block", e); return; }
  for (int i = 0; i < 512; i++) if (LSD_BUF[i] != sd_pat(100, i)) bad++;
  puts_("  SD write test: "); if (bad) { putdec(bad); puts_(" bytes differ: FAILED\n"); } else puts_("OK\n");
  if (!bad) sdh_test(sd_cid);               // the standard host controller's registers (lowrisc_sdhci.h)
}
#endif

// ---------------------------------------------------------------- starting a system from the card
// 's', and by itself before the network is tried: the first FAT partition of the card (FAT16 or FAT32, 512-byte
// sectors) is looked in for the directory LEGEND64 and in it the three files a system is started from, by their
// 8.3 names:  FW_JUMP.BIN (OpenSBI, to 0x8000_0000)  IMAGE (the kernel, to 0x8020_0000)  LEGEND64.DTB (the
// device tree, to 0x8600_0000) -- what the network boot loads, at the same addresses. They are taken as a
// system if the kernel has a RISC-V Image header and the device tree its magic number; then OpenSBI is jumped
// to with the device tree's address. Nothing is written. The directory and the allocation table are read a
// sector at a time through the host's buffer, the files by DMA straight to where they go.
static int sd_read_buf(uint32_t lba) {     // one sector into the host's buffer
  sd_dma = 0;
  return sd_cmd(17, sd_hc ? lba : lba * 512, LSD_SHORT | LSD_DATA | LSD_READ, 1, 512);
}
static int sd_read_mem(uint32_t lba, uint32_t n, uint64_t dest) {    // n sectors to main memory
  while (n) {
    uint32_t c = n > 1024 ? 1024 : n;
    int e;
    sd_dma = dest;
    if (c == 1) e = sd_cmd(17, sd_hc ? lba : lba * 512, LSD_SHORT | LSD_DATA | LSD_READ, 1, 512);
    else { e = sd_cmd(18, sd_hc ? lba : lba * 512, LSD_SHORT | LSD_DATA | LSD_READ, c, 512); sd_cmd(12, 0, LSD_SHORT, 0, 0); }
    if (e) return e;
    // the host never stops the card's clock: with no room for the next block it ends the read there, and
    // the rest is asked for again
    if (sd_done < c) { if (!sd_done) return 0x10; c = sd_done; }
    lba += c; n -= c; dest += 512UL * c;
  }
  return 0;
}
static int sd_start(void) {
  int e;
  if (sd_ready) return 1;
  if (LSD(lsd_detect) & 1) return 0;
  if (!sd_init()) return 0;
  sd_clock(SD_FAST_HZ);
  if ((e = sd_acmd(6, 2, LSD_SHORT, 0, 0))) return sd_fail("ACMD6", e);
  sd_wide = LSD_WIDE;
  return sd_ready = 1;
}
static struct { uint32_t fat, data, root, root_secs, spc, fat32, clusters, cached; } fs;
static uint8_t fat_sec[512];
static uint16_t b16(int o) { return LSD_BUF[o] | LSD_BUF[o + 1] << 8; }
static uint32_t b32(int o) { return b16(o) | (uint32_t)b16(o + 2) << 16; }
static int fat_mount(void) {
  uint32_t start = 0, fatsz, total;
  int p;
  if (sd_read_buf(0)) return 0;
  if (b16(510) != 0xaa55) return 0;
  for (p = 0; p < 4; p++) {
    uint8_t t = LSD_BUF[446 + 16 * p + 4];
    if (t == 0x01 || t == 0x04 || t == 0x06 || t == 0x0b || t == 0x0c || t == 0x0e) { start = b32(446 + 16 * p + 8); break; }
  }
  if (p == 4) return 0;
  if (sd_read_buf(start) || b16(510) != 0xaa55 || b16(11) != 512 || !LSD_BUF[13]) return 0;
  fs.spc = LSD_BUF[13];
  fatsz = b16(22) ? b16(22) : b32(36);
  total = b16(19) ? b16(19) : b32(32);
  fs.fat = start + b16(14);
  fs.root_secs = (b16(17) * 32 + 511) / 512;
  fs.root = fs.fat + LSD_BUF[16] * fatsz;                // (FAT16: the root directory's first sector)
  fs.data = fs.root + fs.root_secs;
  fs.clusters = (start + total - fs.data) / fs.spc;
  if (fs.clusters < 4085) return 0;                      // (FAT12: not read)
  fs.fat32 = fs.clusters >= 65525;
  if (fs.fat32) fs.root = b32(44);                       // (FAT32: the root directory's first cluster)
  fs.cached = 0xffffffff;
  return 1;
}
static uint32_t fat_next(uint32_t cl) {                 // the cluster after cl in its chain, or 0 at the end
  uint32_t sec = fs.fat + (fs.fat32 ? cl / 128 : cl / 256), v;
  if (sec != fs.cached) {
    if (sd_read_buf(sec)) return 0;
    for (int i = 0; i < 512; i++) fat_sec[i] = LSD_BUF[i];
    fs.cached = sec;
  }
  if (fs.fat32) { const uint8_t *q = fat_sec + 4 * (cl % 128); v = rdle32(q) & 0x0fffffff; return v >= 0x0ffffff8 || v < 2 ? 0 : v; }
  v = fat_sec[2 * (cl % 256)] | fat_sec[2 * (cl % 256) + 1] << 8;
  return v >= 0xfff8 || v < 2 ? 0 : v;
}
// the entry `name` (11 characters, as on the disk) of the directory that begins at cluster `dir` (0: the root):
// its first cluster and its length; 0 if it is not there
static int fat_find(uint32_t dir, const char *name, uint32_t *cluster, uint32_t *size) {
  int fixed = !dir && !fs.fat32;                         // FAT16's root directory: a run of sectors
  uint32_t cl = dir ? dir : fs.root, sec = fixed ? fs.root : fs.data + (cl - 2) * fs.spc, left = fixed ? fs.root_secs : fs.spc;
  for (;;) {
    if (sd_read_buf(sec)) return 0;
    for (int o = 0; o < 512; o += 32) {
      int same = 1;
      if (LSD_BUF[o] == 0) return 0;                     // the end of the directory
      if (LSD_BUF[o] == 0xe5 || (LSD_BUF[o + 11] & 0x0f) == 0x0f || (LSD_BUF[o + 11] & 0x08)) continue;   // deleted, a long name's part, the label
      for (int i = 0; i < 11; i++) if (LSD_BUF[o + i] != (uint8_t)name[i]) same = 0;
      if (same) { *cluster = b16(o + 26) | (fs.fat32 ? (uint32_t)b16(o + 20) << 16 : 0); *size = b32(o + 28); return 1; }
    }
    sec++;
    if (--left) continue;
    if (fixed || !(cl = fat_next(cl))) return 0;
    sec = fs.data + (cl - 2) * fs.spc; left = fs.spc;
  }
}
// a file's `size` bytes from its first cluster to main memory at dest (whole sectors are written); runs of
// clusters that follow one another on the card go in one transfer
static int fat_load(uint32_t cl, uint32_t size, uint64_t dest) {
  uint32_t secs = (size + 511) / 512;
  while (secs) {
    uint32_t first = cl, n = 1, next, want;
    if (cl < 2 || cl >= fs.clusters + 2) return 0;
    while ((next = fat_next(cl)) == cl + 1 && n * fs.spc < secs) { cl = next; n++; }
    want = n * fs.spc < secs ? n * fs.spc : secs;
    if (sd_read_mem(fs.data + (first - 2) * fs.spc, want, dest)) return 0;
    dest += 512UL * want; secs -= want;
    cl = next;
    if (secs && !cl) return 0;                           // the chain ends before the length does
  }
  return 1;
}
#define SDB_SBI  0x80000000UL
#define SDB_KRN  0x80200000UL
#define SDB_DTB  0x86000000UL
// 1: a system is in memory (boot_entry and boot_arg are set); 0: there is none on the card (why, if `say`)
static int sd_boot(int say) {
  static const struct { const char *name; const char *shown; uint64_t addr; uint32_t max; } f[3] = {
    { "FW_JUMP BIN", "fw_jump.bin", SDB_SBI, SDB_KRN - SDB_SBI }, { "IMAGE      ", "Image", SDB_KRN, SDB_DTB - SDB_KRN }, { "LEGEND64DTB", "legend64.dtb", SDB_DTB, 0x100000 } };
  uint32_t dir, cl[3], sz[3], x;
  if (!sd_start()) { if (say) puts_("  SD: no card to start from\n"); return 0; }
  if (!fat_mount()) { if (say) puts_("  SD: no FAT16 or FAT32 partition on the card\n"); return 0; }
  if (!fat_find(0, "LEGEND64   ", &dir, &x)) { if (say) puts_("  SD: no directory LEGEND64 in the FAT partition\n"); return 0; }
  for (int i = 0; i < 3; i++)
    if (!fat_find(dir, f[i].name, &cl[i], &sz[i]) || !sz[i] || sz[i] > f[i].max) {
      if (say) { puts_("  SD: LEGEND64/"); puts_(f[i].shown); puts_(" is not there (or is empty, or too long)\n"); }
      return 0;
    }
  puts_("  SD: loading");
  for (int i = 0; i < 3; i++) {
    puts_(i ? ", " : " "); puts_(f[i].shown); puts_(" ("); putdec(sz[i]); puts_(" bytes)");
    if (!fat_load(cl[i], sz[i], f[i].addr)) { puts_(": READ FAILED\n"); return 0; }
  }
  putch('\n');
  // a kernel: the RISC-V Image header's magic "RSC\x05" at 0x38; a device tree: d00dfeed, big-endian
  if (REG32(SDB_KRN + 0x38) != 0x05435352) { puts_("  SD: LEGEND64/Image is not a RISC-V kernel image: not started\n"); return 0; }
  if (REG32(SDB_DTB) != 0xedfe0dd0) { puts_("  SD: LEGEND64/legend64.dtb is not a device tree: not started\n"); return 0; }
  boot_entry = (void (*)(uint64_t, uint64_t))SDB_SBI;
  boot_arg = SDB_DTB;
  return 1;
}
