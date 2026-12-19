// SPDX-License-Identifier: GPL-2.0
/*
 * lowrisc_fb.c -- the frame buffer of lowRISC's display
 *
 * After lowRISC's drivers/video/fbdev/lowrisc_fb.c (lowrisc-chip, branch ariane-v0.7; Jonathan Kimmitt,
 * based on the Sun XVR-1000 driver by David S. Miller), written for the frame buffer interface of
 * Linux 6.18 and for the display of the legend64 system on the VC707 (lowrisc-chip fpga/board/vc707:
 * video_periph.sv, fstore2.v, fb_ddr.sv), whose graphics are 1920 x 1080 pixels of 32 bits (blue in the
 * low byte, then green, then red: XRGB8888), on the board's HDMI connector at 60 Hz.
 *
 * The frame buffer is on the processor's register port and is used where it is: the kernel's drawing
 * (the frame buffer console) and a program that maps /dev/fb0 (an X server) both write to it directly.
 * Behind the port it is the last 8 MiB of the main memory, which the device tree therefore does not
 * give to Linux as memory: the display reads it from there, past the processor's cache. Register 0
 * bit 0 shows the graphics in place of the display's text.
 *
 * Scrolling is the display's: it shows the memory's scan line (first + y) mod 1080 at screen line y, and
 * `first' is a register (the frame buffer's last memory line, doubleword 4; taken at a frame's beginning).
 * So the driver offers wrap-around panning (ywrapstep 1), and the frame buffer console, with a font whose
 * height divides 1080 (10x18) and CONFIG_FRAMEBUFFER_CONSOLE_LEGACY_ACCELERATION, scrolls by that and
 * clears a row, where it would otherwise draw the whole screen again.
 *
 * Device tree: compatible "lowrisc-fb", reg = the frame buffer, then the display's registers. The text
 * console (lowrisc_con.c, "lowrisc-vga") uses the same registers: a device tree has one or the other.
 */
#include <linux/fb.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>

#define DRIVER_NAME	"lowrisc-fb"
#define LR_WIDTH	1920
#define LR_HEIGHT	1080
#define LR_REG_MODE	0		/* bit 0: the graphics are shown */
#define LR_BYTES		(LR_WIDTH * LR_HEIGHT * 4)
#define LR_SCROLL	0x7fffe0	/* in the frame buffer's range: bits 10:0 the first scan line shown, 26:16 the round */

struct lowrisc_fb {
	void __iomem *regs;
	u32 pseudo_palette[16];		/* the console's sixteen colours as pixels */
};

static int lowrisc_fb_setcolreg(unsigned int regno, unsigned int red, unsigned int green,
				unsigned int blue, unsigned int transp, struct fb_info *info)
{
	struct lowrisc_fb *par = info->par;

	if (regno > 15)
		return 1;
	par->pseudo_palette[regno] = (red >> 8) << 16 | (green >> 8) << 8 | (blue >> 8);
	return 0;
}

static int lowrisc_fb_check_var(struct fb_var_screeninfo *var, struct fb_info *info)
{
	if (var->xres != LR_WIDTH || var->yres != LR_HEIGHT || var->xres_virtual != LR_WIDTH ||
	    var->yres_virtual != LR_HEIGHT || var->bits_per_pixel != 32 || var->xoffset ||
	    var->yoffset >= LR_HEIGHT)
		return -EINVAL;
	if (!(var->vmode & FB_VMODE_YWRAP) && var->yoffset)
		return -EINVAL;
	return 0;
}

static int lowrisc_fb_pan_display(struct fb_var_screeninfo *var, struct fb_info *info)
{
	if (var->xoffset || var->yoffset >= LR_HEIGHT || (var->yoffset && !(var->vmode & FB_VMODE_YWRAP)))
		return -EINVAL;
	writeq((u64)LR_HEIGHT << 16 | var->yoffset, info->screen_base + LR_SCROLL);
	return 0;
}

static const struct fb_ops lowrisc_fb_ops = {
	.owner		= THIS_MODULE,
	FB_DEFAULT_IOMEM_OPS,
	.fb_setcolreg	= lowrisc_fb_setcolreg,
	.fb_check_var	= lowrisc_fb_check_var,
	.fb_pan_display	= lowrisc_fb_pan_display,
};

static int lowrisc_fb_probe(struct platform_device *pdev)
{
	struct lowrisc_fb *par;
	struct fb_info *info;
	struct resource *res;
	int rc;

	info = framebuffer_alloc(sizeof(*par), &pdev->dev);
	if (!info)
		return -ENOMEM;
	par = info->par;

	info->screen_base = devm_platform_get_and_ioremap_resource(pdev, 0, &res);
	if (IS_ERR(info->screen_base)) {
		rc = PTR_ERR(info->screen_base);
		goto free;
	}
	par->regs = devm_platform_ioremap_resource(pdev, 1);
	if (IS_ERR(par->regs)) {
		rc = PTR_ERR(par->regs);
		goto free;
	}
	if (resource_size(res) < LR_SCROLL + 8) {
		rc = -EINVAL;
		goto free;
	}

	strscpy(info->fix.id, "lowrisc", sizeof(info->fix.id));
	info->fix.type = FB_TYPE_PACKED_PIXELS;
	info->fix.visual = FB_VISUAL_TRUECOLOR;
	info->fix.accel = FB_ACCEL_NONE;
	info->fix.line_length = LR_WIDTH * 4;
	info->fix.ywrapstep = 1;
	info->fix.smem_start = res->start;
	info->fix.smem_len = LR_BYTES;

	info->var.xres = info->var.xres_virtual = LR_WIDTH;
	info->var.yres = info->var.yres_virtual = LR_HEIGHT;
	info->var.bits_per_pixel = 32;
	info->var.red.length = info->var.green.length = info->var.blue.length = 8;
	info->var.red.offset = 16;
	info->var.green.offset = 8;
	info->var.blue.offset = 0;
	info->var.activate = FB_ACTIVATE_NOW;
	info->var.height = info->var.width = -1;
	info->var.vmode = FB_VMODE_NONINTERLACED;
	/* (what the display makes of its 148.5 MHz clock: 2200 x 1125 in all, 60 Hz, both syncs high) */
	info->var.pixclock = 6734;
	info->var.left_margin = 148;
	info->var.right_margin = 88;
	info->var.hsync_len = 44;
	info->var.upper_margin = 36;
	info->var.lower_margin = 4;
	info->var.vsync_len = 5;
	info->var.sync = FB_SYNC_HOR_HIGH_ACT | FB_SYNC_VERT_HIGH_ACT;

	info->fbops = &lowrisc_fb_ops;
	info->flags = FBINFO_HWACCEL_YWRAP | FBINFO_READS_FAST;
	info->screen_size = LR_BYTES;
	info->pseudo_palette = par->pseudo_palette;

	rc = fb_alloc_cmap(&info->cmap, 256, 0);
	if (rc)
		goto free;

	memset_io(info->screen_base, 0, LR_BYTES);
	writeq((u64)LR_HEIGHT << 16, info->screen_base + LR_SCROLL);
	writeq(1, par->regs + 8 * LR_REG_MODE);

	rc = register_framebuffer(info);
	if (rc) {
		writeq(0, par->regs + 8 * LR_REG_MODE);
		fb_dealloc_cmap(&info->cmap);
		goto free;
	}
	platform_set_drvdata(pdev, info);
	dev_info(&pdev->dev, "lowRISC frame buffer, %dx%d, 32 bits a pixel, at %pa\n", LR_WIDTH, LR_HEIGHT, &res->start);
	return 0;
free:
	framebuffer_release(info);
	return rc;
}

static const struct of_device_id lowrisc_fb_of_match[] = {
	{ .compatible = DRIVER_NAME },
	{ /* end of list */ },
};
MODULE_DEVICE_TABLE(of, lowrisc_fb_of_match);

static struct platform_driver lowrisc_fb_driver = {
	.driver = {
		.name = DRIVER_NAME,
		.of_match_table = lowrisc_fb_of_match,
		.suppress_bind_attrs = true,
	},
	.probe = lowrisc_fb_probe,
};
builtin_platform_driver(lowrisc_fb_driver);

MODULE_AUTHOR("Jonathan Kimmitt");
MODULE_DESCRIPTION("lowRISC display frame buffer");
MODULE_LICENSE("GPL");
