// SPDX-License-Identifier: GPL-2.0
/*
 * The SD slot of the lowRISC system on the VC707 through the SD Host Controller standard's registers
 * (src/sdhci_regs.sv: version 3.00, SDMA, 3.3 V, no high-speed mode), "lowrisc,sdhci" in the device tree.
 * Everything is Linux's sdhci; what is here says what this host has not:
 *   - no buffer data port: all data goes by SDMA. sdhci takes every transfer through one buffer of its own
 *     when a host has SDMA and one segment, so nothing falls back to the data port; if DMA could not be set
 *     up at all the slot is refused here and not left to fail at the first block.
 *   - no preset values, no 1.8 V.
 * The same slot has lowRISC's own registers and driver ("lowrisc-mmc", lowrisc_sd.c): a device tree has the
 * one node or the other, never both.
 */
#include <linux/err.h>
#include <linux/io.h>
#include <linux/mmc/host.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>

#include "sdhci-pltfm.h"

static const struct sdhci_ops sdhci_lowrisc_ops = {
	.set_clock		= sdhci_set_clock,
	.set_bus_width		= sdhci_set_bus_width,
	.reset			= sdhci_reset,
	.set_uhs_signaling	= sdhci_set_uhs_signaling,
};

static const struct sdhci_pltfm_data sdhci_lowrisc_pdata = {
	.ops	 = &sdhci_lowrisc_ops,
	.quirks	 = SDHCI_QUIRK_NO_HISPD_BIT,
	.quirks2 = SDHCI_QUIRK2_PRESET_VALUE_BROKEN | SDHCI_QUIRK2_NO_1_8_V,
};

static int sdhci_lowrisc_probe(struct platform_device *pdev)
{
	struct sdhci_host *host;
	int ret;

	host = sdhci_pltfm_init(pdev, &sdhci_lowrisc_pdata, 0);
	if (IS_ERR(host))
		return PTR_ERR(host);

	sdhci_get_of_property(pdev);
	ret = mmc_of_parse(host->mmc);
	if (ret)
		return ret;

	ret = sdhci_setup_host(host);
	if (ret)
		return ret;
	if (!(host->flags & SDHCI_USE_SDMA)) {
		dev_err(&pdev->dev, "no DMA: this host has no other way for data\n");
		ret = -ENODEV;
		goto cleanup;
	}
	ret = __sdhci_add_host(host);
	if (ret)
		goto cleanup;
	return 0;

cleanup:
	sdhci_cleanup_host(host);
	return ret;
}

static const struct of_device_id sdhci_lowrisc_of_match[] = {
	{ .compatible = "lowrisc,sdhci", },
	{}
};
MODULE_DEVICE_TABLE(of, sdhci_lowrisc_of_match);

static struct platform_driver sdhci_lowrisc_driver = {
	.driver		= {
		.name	= "sdhci-lowrisc",
		.probe_type = PROBE_PREFER_ASYNCHRONOUS,
		.of_match_table = sdhci_lowrisc_of_match,
	},
	.probe		= sdhci_lowrisc_probe,
	.remove		= sdhci_pltfm_remove,
};
module_platform_driver(sdhci_lowrisc_driver);

MODULE_DESCRIPTION("SDHCI for the lowRISC SD host on the VC707 (legend64)");
MODULE_LICENSE("GPL");
