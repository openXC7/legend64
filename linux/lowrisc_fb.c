// SPDX-License-Identifier: GPL-2.0
/*
 * lowrisc_fb.c -- the frame buffer of lowRISC's display
 *
 * After lowRISC's drivers/video/fbdev/lowrisc_fb.c (lowrisc-chip, branch ariane-v0.7; Jonathan Kimmitt,
 * based on the Sun XVR-1000 driver by David S. Miller), written for the frame buffer interface of
 * Linux 6.18 and for the display of the legend64 system on the VC707 (lowrisc-chip fpga/board/vc707:
 * video_periph.sv, fstore2.v), whose graphics are 1024 x 768 pixels of a byte each, a pixel's byte one
 * of 256 colours, on the board's HDMI connector at 70 Hz.
 *
 * The frame buffer is memory on the processor's register port and is used where it is: the kernel's
 * drawing (the frame buffer console) and a program that maps /dev/fb0 (an X server) both write to it
 * directly. Register 0 bit 0 shows the graphics in place of the display's text; registers 256 to 511
 * are the colours, 0xRRGGBB.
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
#define LR_WIDTH	1024
#define LR_HEIGHT	768
#define LR_REG_MODE	0		/* bit 0: the graphics are shown */
#define LR_REG_GPAL	256		/* colour n at register 256 + n */

struct lowrisc_fb {
	void __iomem *regs;
};

static int lowrisc_fb_setcolreg(unsigned int regno, unsigned int red, unsigned int green,
				unsigned int blue, unsigned int transp, struct fb_info *info)
{
	struct lowrisc_fb *par = info->par;

	if (regno > 255)
		return 1;
	writeq((u64)(red >> 8) << 16 | (green >> 8) << 8 | (blue >> 8),
	       par->regs + 8 * (LR_REG_GPAL + regno));
	return 0;
}

static const struct fb_ops lowrisc_fb_ops = {
	.owner		= THIS_MODULE,
	FB_DEFAULT_IOMEM_OPS,
	.fb_setcolreg	= lowrisc_fb_setcolreg,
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
	if (resource_size(res) < LR_WIDTH * LR_HEIGHT) {
		rc = -EINVAL;
		goto free;
	}

	strscpy(info->fix.id, "lowrisc", sizeof(info->fix.id));
	info->fix.type = FB_TYPE_PACKED_PIXELS;
	info->fix.visual = FB_VISUAL_PSEUDOCOLOR;
	info->fix.accel = FB_ACCEL_NONE;
	info->fix.line_length = LR_WIDTH;
	info->fix.smem_start = res->start;
	info->fix.smem_len = LR_WIDTH * LR_HEIGHT;

	info->var.xres = info->var.xres_virtual = LR_WIDTH;
	info->var.yres = info->var.yres_virtual = LR_HEIGHT;
	info->var.bits_per_pixel = 8;
	info->var.red.length = info->var.green.length = info->var.blue.length = 8;
	info->var.activate = FB_ACTIVATE_NOW;
	info->var.height = info->var.width = -1;
	info->var.vmode = FB_VMODE_NONINTERLACED;
	/* (what the display makes of a 75 MHz clock: 1328 x 806 in all, 70 Hz) */
	info->var.pixclock = 13333;
	info->var.left_margin = 144;
	info->var.right_margin = 24;
	info->var.hsync_len = 136;
	info->var.upper_margin = 29;
	info->var.lower_margin = 3;
	info->var.vsync_len = 6;

	info->fbops = &lowrisc_fb_ops;
	info->screen_size = LR_WIDTH * LR_HEIGHT;

	rc = fb_alloc_cmap(&info->cmap, 256, 0);
	if (rc)
		goto free;

	memset_io(info->screen_base, 0, LR_WIDTH * LR_HEIGHT);
	writeq(1, par->regs + 8 * LR_REG_MODE);

	rc = register_framebuffer(info);
	if (rc) {
		writeq(0, par->regs + 8 * LR_REG_MODE);
		fb_dealloc_cmap(&info->cmap);
		goto free;
	}
	platform_set_drvdata(pdev, info);
	dev_info(&pdev->dev, "lowRISC frame buffer, %dx%d, 256 colours, at %pa\n", LR_WIDTH, LR_HEIGHT, &res->start);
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
