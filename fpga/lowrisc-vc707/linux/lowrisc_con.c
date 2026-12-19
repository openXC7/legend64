// SPDX-License-Identifier: GPL-2.0
/*
 * lowrisc_con.c -- the Linux console on lowRISC's text display
 *
 * From lowRISC's drivers/video/console/lowrisc-con.c (Jonathan Kimmitt; based on dummycon.c), brought to
 * the console interface of Linux 6.18 for the legend64 system on the VC707 (lowrisc-chip
 * fpga/board/vc707: video_periph.sv, the display on the board's HDMI connector).
 *
 * The display is 120 columns by 45 rows (1920 x 1080; a row of its memory is 128 cells, the last eight
 * not shown) of 16-bit cells laid out as a PC's text screen is: the
 * character, its colour in bits 11:8, the background's in bits 14:12, with the PC's palette. So the
 * virtual terminal's cells are written to it as they are. Only the first 128 characters have a
 * shape; a cell is written with one 16-bit store and the screen is moved a doubleword at a time (the
 * register port answers a read with the whole doubleword).
 *
 * Device tree: compatible "lowrisc-vga", reg = the text, then the registers.
 * Command line: console=tty0 beside the serial console for the kernel's messages on the screen.
 */
#include <linux/console.h>
#include <linux/io.h>
#include <linux/kd.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/vt_buffer.h>
#include <linux/vt_kern.h>

#define DRIVER_NAME	"lowrisc-vga"
#define LR_STRIDE	128			/* cells in a row of the text memory */
#define LR_COLS		120			/* of which the screen shows these */
#define LR_ROWS		45
#define LR_QROW		(LR_STRIDE / 4)		/* doublewords in a row */
#define LR_REG_CURSV	1			/* the row of the font the cursor is on: past the cell, none */
#define LR_REG_XCUR	2
#define LR_REG_YCUR	3

static void __iomem *lr_text, *lr_regs;

static inline void lr_cell(unsigned int y, unsigned int x, u16 c)
{
	if (y < LR_ROWS && x < LR_COLS)
		writew(c, lr_text + 2 * (y * LR_STRIDE + x));
}

static const char *lowrisc_con_startup(void)
{
	return "lowRISC text display 120x45";
}

static void lowrisc_con_init(struct vc_data *vc, bool init)
{
	vc->vc_can_do_color = 1;
	vc->vc_complement_mask = 0x7700;
	vc->vc_hi_font_mask = 0;
	if (init) {
		vc->vc_cols = LR_COLS;
		vc->vc_rows = LR_ROWS;
	} else
		vc_resize(vc, LR_COLS, LR_ROWS);
}

static void lowrisc_con_deinit(struct vc_data *vc) { }

static void lowrisc_con_clear(struct vc_data *vc, unsigned int y, unsigned int x, unsigned int count)
{
	while (count--)
		lr_cell(y, x++, vc->vc_video_erase_char);
}

static void lowrisc_con_putc(struct vc_data *vc, u16 ca, unsigned int y, unsigned int x)
{
	lr_cell(y, x, ca);
}

static void lowrisc_con_putcs(struct vc_data *vc, const u16 *s, unsigned int count,
			      unsigned int y, unsigned int x)
{
	while (count--)
		lr_cell(y, x++, scr_readw(s++));
}

static void lowrisc_con_cursor(struct vc_data *vc, bool enable)
{
	if (enable && vc->vc_mode == KD_TEXT && CUR_SIZE(vc->vc_cursor_type) != CUR_NONE) {
		writeq(vc->state.x, lr_regs + 8 * LR_REG_XCUR);
		writeq(vc->state.y, lr_regs + 8 * LR_REG_YCUR);
		writeq(10, lr_regs + 8 * LR_REG_CURSV);
	} else
		writeq(15, lr_regs + 8 * LR_REG_CURSV);
}

/* The rows top to bottom are moved on the screen; the virtual terminal moves its own copy (false). */
static bool lowrisc_con_scroll(struct vc_data *vc, unsigned int top, unsigned int bottom,
			       enum con_scroll dir, unsigned int lines)
{
	u64 __iomem *t = lr_text;
	u64 blank = vc->vc_video_erase_char * 0x0001000100010001ULL;
	unsigned int n, i;

	if (bottom > LR_ROWS || top >= bottom || lines == 0 || lines > bottom - top)
		return false;
	n = (bottom - top - lines) * LR_QROW;
	if (dir == SM_UP) {
		for (i = 0; i < n; i++)
			writeq(readq(t + (top + lines) * LR_QROW + i), t + top * LR_QROW + i);
		for (i = 0; i < lines * LR_QROW; i++)
			writeq(blank, t + (bottom - lines) * LR_QROW + i);
	} else {
		for (i = n; i-- > 0; )
			writeq(readq(t + top * LR_QROW + i), t + (top + lines) * LR_QROW + i);
		for (i = 0; i < lines * LR_QROW; i++)
			writeq(blank, t + top * LR_QROW + i);
	}
	return false;
}

static bool lowrisc_con_switch(struct vc_data *vc)
{
	return true;		/* the screen is to be drawn again */
}

static bool lowrisc_con_blank(struct vc_data *vc, enum vesa_blank_mode blank, bool mode_switch)
{
	return false;
}

static const struct consw lowrisc_con = {
	.owner		= THIS_MODULE,
	.con_startup	= lowrisc_con_startup,
	.con_init	= lowrisc_con_init,
	.con_deinit	= lowrisc_con_deinit,
	.con_clear	= lowrisc_con_clear,
	.con_putc	= lowrisc_con_putc,
	.con_putcs	= lowrisc_con_putcs,
	.con_cursor	= lowrisc_con_cursor,
	.con_scroll	= lowrisc_con_scroll,
	.con_switch	= lowrisc_con_switch,
	.con_blank	= lowrisc_con_blank,
};

static int lowrisc_con_probe(struct platform_device *pdev)
{
	int rc;

	lr_text = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(lr_text))
		return PTR_ERR(lr_text);
	lr_regs = devm_platform_ioremap_resource(pdev, 1);
	if (IS_ERR(lr_regs))
		return PTR_ERR(lr_regs);
	dev_info(&pdev->dev, "lowRISC text display, %d columns by %d rows\n", LR_COLS, LR_ROWS);
	console_lock();
	rc = do_take_over_console(&lowrisc_con, 0, MAX_NR_CONSOLES - 1, 1);
	console_unlock();
	return rc;
}

static const struct of_device_id lowrisc_con_of_match[] = {
	{ .compatible = DRIVER_NAME },
	{ /* end of list */ },
};
MODULE_DEVICE_TABLE(of, lowrisc_con_of_match);

static struct platform_driver lowrisc_con_driver = {
	.driver = {
		.name = DRIVER_NAME,
		.of_match_table = lowrisc_con_of_match,
		.suppress_bind_attrs = true,
	},
	.probe = lowrisc_con_probe,
};
builtin_platform_driver(lowrisc_con_driver);

MODULE_AUTHOR("Jonathan Kimmitt");
MODULE_DESCRIPTION("lowRISC text display console");
MODULE_LICENSE("GPL");
