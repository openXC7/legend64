// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * lowRISC SD host (sd_top) as legend64 has it on the VC707 (lowrisc-chip fpga/board/vc707/src/sd_periph.sv).
 *
 * From lowRISC's driver for its Rocket systems (riscv-linux, branch refresh-v0.6,
 * drivers/mmc/host/lowrisc_sd.c: Copyright (C) 2018 LowRISC CIC, based on toshsd.c,
 * Copyright (C) 2014 Ondrej Zary, Copyright (C) 2007 Richard Betts; asic3_mmc.c,
 * Copyright (c) 2005 SDG Systems, LLC; sdhci.c, Copyright (C) 2005-2006 Pierre Ossman),
 * for a current kernel and this system:
 *  - register 1 is a divider of the system clock (SD clock = clk / (2 * (n + 1))), where the
 *    Rocket systems reprogram a clock generator; the clock's rate comes from the device tree;
 *  - the data goes by DMA, straight between the card and the pages of the request (register 10:
 *    the address, bit 0 set), so a transfer is as many blocks as the request has; the host's
 *    buffer (4 KiB at 0x4000 from the registers, eight blocks) is used only for a request whose
 *    memory is not on a four-byte boundary;
 *  - the command engine is waited for before it is given the next command: it leaves a command
 *    only when it has seen "start" low for one SD clock, which at 400 kHz is longer than this
 *    processor takes to come back with the next request.
 *  - a request's stop command (the CMD12 that ends an open-ended transfer of several blocks) is
 *    sent here after the data; the Rocket systems' driver never met one, a block to a request.
 * Registers are doublewords: the number of each is its index in 64-bit words from the base.
 */
#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/mmc/host.h>
#include <linux/mmc/mmc.h>
#include <linux/mmc/sd.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/scatterlist.h>

#define DRIVER_NAME "lowrisc-mmc"

enum { align_reg, clk_div_reg, arg_reg, cmd_reg, setting_reg, start_reg, reset_reg, blkcnt_reg,
       blksiz_reg, timeout_reg, dma_reg, irq_en_reg, led_reg = 15 };
enum { resp0, resp1, resp2, resp3, wait_resp, status_resp, packet_resp0, packet_resp1,
       data_wait_resp, trans_cnt_resp, detect_resp = 12, xfr_addr_resp, irq_stat_resp,
       timeout_resp = 25 };
enum { SD_CARD_RESP_END = 1, SD_CARD_RW_END = 2, SD_CARD_CARD_REMOVED_0 = 4, SD_CARD_CARD_INSERTED_0 = 8 };
enum { ST_DATA_CRC_OK = BIT(5), ST_CRC_OK = BIT(6), ST_CMD_END = BIT(8), ST_DATA_BUSY = BIT(9), ST_DATA_END = BIT(10) };
enum { SET_RESP = 1, SET_LONG = 2, SET_DATA = 4, SET_WRITE = 8, SET_READ = 0x10, SET_WIDE = 0x20 };
#define LOWRISC_SD_BUF		0x4000		/* the buffer, from the registers */
#define LOWRISC_SD_BUF_SIZE	4096
#define LOWRISC_SD_MAX_BLOCKS	256		/* by DMA: 128 KiB in a request */

struct lowrisc_sd_host {
	struct platform_device *pdev;
	struct mmc_host *mmc;
	spinlock_t lock;
	struct mmc_request *mrq;	/* current request */
	struct mmc_command *cmd;	/* current command */
	struct mmc_data *data;		/* current data request */
	void __iomem *ioaddr;
	unsigned long ref_clk;		/* the system clock, Hz */
	u32 timeout;			/* SD clocks: a second, for a command's answer and for read data */
	u32 cur_timeout;		/* the current request's: longer for a write, whose card may be busy for seconds */
	int irq;
	int int_en, width_setting;
	struct timer_list watchdog;	/* a request the host never finishes */
	unsigned long short_reads;	/* DMA reads the host ended early (see lowrisc_sd_data_end_irq) */
	bool dma;			/* the current data request is mapped for DMA */
	u32 dma_addr;			/* and where */
};

static inline void sd_wr(struct lowrisc_sd_host *host, int reg, u64 val)
{
	writeq(val, host->ioaddr + 8 * reg);
}

static inline u32 sd_rd(struct lowrisc_sd_host *host, int reg)
{
	return readq(host->ioaddr + 8 * reg);
}

static void sd_reset(struct lowrisc_sd_host *host, int sd_rst, int clk_rst, int data_rst, int cmd_rst)
{
	sd_wr(host, reset_reg, ((sd_rst & 1) << 3) | ((clk_rst & 1) << 2) | ((data_rst & 1) << 1) | (cmd_rst & 1));
}

static void sd_irq_en(struct lowrisc_sd_host *host, int mask)
{
	sd_wr(host, irq_en_reg, mask);
	host->int_en = mask;
}

/* Set MMC clock / power */
static void lowrisc_sd_set_ios(struct mmc_host *mmc, struct mmc_ios *ios)
{
	struct lowrisc_sd_host *host = mmc_priv(mmc);
	unsigned long flags;

	spin_lock_irqsave(&host->lock, flags);
	if (ios->clock) {
		u32 n = DIV_ROUND_UP(host->ref_clk, 2 * ios->clock);

		n = clamp_t(u32, n, 1, 256) - 1;
		sd_wr(host, clk_div_reg, n);
		mmc->actual_clock = host->ref_clk / (2 * (n + 1));
		host->timeout = mmc->actual_clock;	/* a second */
	}
	switch (ios->bus_width) {
	case MMC_BUS_WIDTH_1:
		host->width_setting = 0;
		break;
	case MMC_BUS_WIDTH_4:
		host->width_setting = SET_WIDE;
		break;
	}
	spin_unlock_irqrestore(&host->lock, flags);
}

static void lowrisc_sd_finish_request(struct lowrisc_sd_host *host)
{
	struct mmc_request *mrq = host->mrq;
	u64 st;

	timer_delete(&host->watchdog);
	if (host->dma) {
		dma_unmap_sg(&host->pdev->dev, mrq->data->sg, 1, mmc_get_dma_dir(mrq->data));
		host->dma = false;
	}
	/* (no DMA until the next request: the host fetches ahead for a write as soon as its data engine runs) */
	sd_wr(host, dma_reg, 0);
	/* Write something to end the command */
	host->mrq = NULL;
	host->cmd = NULL;
	host->data = NULL;
	sd_reset(host, 0, 1, 0, 1);
	sd_wr(host, start_reg, 0);
	/*
	 * The data engine starts on the level of its start input (the command engine's "data follows",
	 * gated with the direction in the setting register), and that stays up until the command engine
	 * has seen "start" low, an SD clock or so from now. Let out of reset before then, the data engine
	 * began the written block over again, with the card not listening, and was stopped part way by the
	 * next request's reset: the level shifter then held the lines at the last data bits driven, and
	 * with DAT0 left low the card refused the next write. So: no direction, and wait for the command
	 * engine to let go.
	 */
	sd_wr(host, setting_reg, 0);
	readq_poll_timeout_atomic(host->ioaddr + 8 * status_resp, st, !(st & ST_CMD_END), 1, 200);
	udelay(2);
	sd_reset(host, 0, 1, 1, 1);
	mmc_request_done(host->mmc, mrq);
}

static void lowrisc_sd_start_cmd(struct lowrisc_sd_host *host, struct mmc_command *cmd);

static void lowrisc_sd_cmd_irq(struct lowrisc_sd_host *host, u32 status)
{
	struct mmc_command *cmd = host->cmd;
	int i;

	if (!cmd) {
		dev_warn(&host->pdev->dev, "Spurious CMD irq\n");
		return;
	}
	host->cmd = NULL;
	if (cmd->flags & MMC_RSP_PRESENT) {
		if (sd_rd(host, wait_resp) >= host->cur_timeout)
			cmd->error = -ETIMEDOUT;
		else if ((cmd->flags & MMC_RSP_CRC) && !(cmd->flags & MMC_RSP_136) && !(status & ST_CRC_OK))
			cmd->error = -EILSEQ;
	}
	if (cmd->flags & MMC_RSP_136) {
		/* R2 */
		for (i = 0; i < 4; i++) {
			cmd->resp[i] = sd_rd(host, resp0 + (3 - i)) << 8;
			if (i != 3)
				cmd->resp[i] |= sd_rd(host, resp0 + (2 - i)) >> 24;
		}
	} else if (cmd->flags & MMC_RSP_PRESENT) {
		/* R1, R1B, R3, R6, R7 */
		cmd->resp[0] = sd_rd(host, resp0);
	}
	if (cmd->error && cmd->opcode != SD_SEND_IF_COND && cmd->opcode != MMC_SEND_OP_COND &&
	    cmd->opcode != 5 && cmd->opcode != MMC_APP_CMD)
		dev_warn_ratelimited(&host->pdev->dev, "command error %d: cmd %u arg %08x, status %08x, waited %u of %u clocks\n",
				     cmd->error, cmd->opcode, cmd->arg, status, sd_rd(host, wait_resp), host->cur_timeout);
	/* If there is data to handle we will finish the request in the data end handler. */
	if (host->data && !cmd->error) {
		host->int_en |= SD_CARD_RW_END;
	} else {
		if (host->data)
			host->data->error = cmd->error;
		lowrisc_sd_finish_request(host);
	}
}

/* (for tests) every transfer through the host's buffer: only requests that fit it then work */
static bool nodma;
module_param(nodma, bool, 0644);

static void lowrisc_sd_data_end_irq(struct lowrisc_sd_host *host, u32 status)
{
	struct mmc_data *data = host->data;
	size_t len;

	host->data = NULL;
	if (!data) {
		dev_warn(&host->pdev->dev, "Spurious data end IRQ\n");
		return;
	}
	len = data->blocks * data->blksz;
	if (!(data->flags & MMC_DATA_READ) && sd_rd(host, data_wait_resp) >= 0xffffffe0)
		data->error = -EILSEQ;	/* the card refused a block: the wait count's low bits are its answer (x101x a bad CRC, x110x a write error) */
	else if (sd_rd(host, data_wait_resp) >= host->cur_timeout)
		data->error = -ETIMEDOUT;
	else if ((data->flags & MMC_DATA_READ) && host->width_setting && !(status & ST_DATA_CRC_OK))
		data->error = -EILSEQ;	/* (the flag is the four lines' together: it says nothing on one line) */
	else if (!(data->flags & MMC_DATA_READ) && sd_rd(host, data_wait_resp) >= host->cur_timeout)
		data->error = -ETIMEDOUT;	/* the card did not acknowledge a block, or stayed busy */
	if (!data->error && (data->flags & MMC_DATA_READ) && !host->dma) {
		static u8 bounce[LOWRISC_SD_BUF_SIZE] __aligned(8);
		size_t i;

		for (i = 0; i < len; i += 8)
			*(u64 *)(bounce + i) = __raw_readq(host->ioaddr + LOWRISC_SD_BUF + i);
		sg_copy_from_buffer(data->sg, data->sg_len, bounce, len);
	}
	if (data->error)
		dev_warn(&host->pdev->dev,
			"data error %d: cmd %u arg %08x, %u blocks of %u, %s at %08x, %u blocks begun, status %08x, waited %u of %u clocks, transfer count %u\n",
			data->error, host->mrq->cmd->opcode, host->mrq->cmd->arg, data->blocks, data->blksz,
			host->dma ? "DMA" : "buffer", host->dma_addr, sd_rd(host, dma_reg), status, sd_rd(host, data_wait_resp), host->cur_timeout,
			sd_rd(host, trans_cnt_resp));
	else if (!(data->flags & MMC_DATA_READ) && sd_rd(host, data_wait_resp) > host->timeout / 4)
		dev_info_ratelimited(&host->pdev->dev, "slow write: cmd %u arg %08x, %u blocks, the card was busy for %u clocks of %u a second\n",
				     host->mrq->cmd->opcode, host->mrq->cmd->arg, data->blocks, sd_rd(host, data_wait_resp), host->timeout);
	/*
	 * A read by DMA may end short, without an error: the host never stops the card's clock, and ends the
	 * transfer between blocks if it has no room for the next (the memory was slow to take the last ones).
	 * Register 10 reads as the blocks that are in memory; the block layer asks for the rest again.
	 */
	if (!data->error && host->dma && (data->flags & MMC_DATA_READ)) {
		u32 done = sd_rd(host, dma_reg);

		if (done < data->blocks) {
			host->short_reads++;
			dev_dbg(&host->pdev->dev, "short read: %u blocks of %u\n", done, data->blocks);
			len = (size_t)done * data->blksz;
			if (!done)
				data->error = -EIO;	/* (the first block always has room) */
		}
	}
	data->bytes_xfered = data->error ? 0 : len;
	/* the card goes on sending or expecting blocks until it is told to stop */
	if (host->mrq->stop) {
		lowrisc_sd_start_cmd(host, host->mrq->stop);
		return;
	}
	lowrisc_sd_finish_request(host);
}

static irqreturn_t lowrisc_sd_irq(int irq, void *dev_id)
{
	struct lowrisc_sd_host *host = dev_id;
	u32 int_reg, status;
	irqreturn_t ret = IRQ_HANDLED;

	spin_lock(&host->lock);
	int_reg = sd_rd(host, irq_stat_resp) & host->int_en;
	/* nothing to do: it's not our IRQ */
	if (!int_reg) {
		ret = IRQ_NONE;
		goto irq_end;
	}
	status = sd_rd(host, status_resp);
	/* Card insert/remove. The mmc controlling code is stateless. */
	if (int_reg & SD_CARD_CARD_REMOVED_0) {
		host->int_en = (host->int_en & ~SD_CARD_CARD_REMOVED_0) | SD_CARD_CARD_INSERTED_0;
		mmc_detect_change(host->mmc, 1);
	}
	if (int_reg & SD_CARD_CARD_INSERTED_0) {
		host->int_en = (host->int_en & ~SD_CARD_CARD_INSERTED_0) | SD_CARD_CARD_REMOVED_0;
		mmc_detect_change(host->mmc, 1);
	}
	/* Command completion */
	if (int_reg & SD_CARD_RESP_END) {
		host->int_en &= ~SD_CARD_RESP_END;
		lowrisc_sd_cmd_irq(host, status);
	}
	/* Data transfer completion */
	else if (int_reg & SD_CARD_RW_END) {
		host->int_en &= ~SD_CARD_RW_END;
		lowrisc_sd_data_end_irq(host, status);
	}
irq_end:
	sd_irq_en(host, host->int_en);
	spin_unlock(&host->lock);
	return ret;
}

static void lowrisc_sd_start_cmd(struct lowrisc_sd_host *host, struct mmc_command *cmd)
{
	struct mmc_data *data = host->data;
	int setting = 0;
	u32 st;

	if (cmd->flags & MMC_RSP_PRESENT)
		setting = (cmd->flags & MMC_RSP_136) ? SET_RESP | SET_LONG : SET_RESP;
	host->cmd = cmd;
	if (data) {
		setting |= SET_DATA | host->width_setting;
		setting |= (data->flags & MMC_DATA_READ) ? SET_READ : SET_WRITE;
	}
	/* the engine must have left the last command: "start" low for an SD clock (the request before
	 * ended with it low; at 400 kHz that may have been less than a clock ago) */
	sd_wr(host, start_reg, 0);
	if (readq_poll_timeout_atomic(host->ioaddr + 8 * status_resp, st, !(st & ST_CMD_END), 1, 200)) {
		sd_reset(host, 0, 1, 0, 0);	/* it has not: put it there */
		udelay(10);
	}
	/* Send the command */
	sd_reset(host, 0, 1, 0, 1);
	sd_wr(host, dma_reg, (host->dma && data) ? host->dma_addr | 1 : 0);
	sd_wr(host, align_reg, 0);
	sd_wr(host, arg_reg, cmd->arg);
	sd_wr(host, cmd_reg, cmd->opcode);
	sd_wr(host, setting_reg, setting);
	sd_wr(host, start_reg, 0);
	sd_reset(host, 0, 1, 1, 1);
	/*
	 * The host's one timeout covers the answer, the wait for read data and the card's busy time after a
	 * written block. A card rewriting used space can stay busy for well over a second (the core allows
	 * an SD card three): a write gets five seconds, everything else one.
	 */
	host->cur_timeout = (data && !(data->flags & MMC_DATA_READ)) ? 5 * host->timeout : host->timeout;
	sd_wr(host, timeout_reg, host->cur_timeout);
	/* start the transaction */
	sd_wr(host, start_reg, 1);
	sd_irq_en(host, (host->int_en & ~SD_CARD_RW_END) | SD_CARD_RESP_END);
	/* the host's own timeouts are a second of the card's clock; this is for what they do not cover */
	mod_timer(&host->watchdog, jiffies + 10 * HZ);
}

/* The host did not finish the request: stop its engines and fail the request, so that the core tries again. */
static void lowrisc_sd_watchdog(struct timer_list *t)
{
	struct lowrisc_sd_host *host = timer_container_of(host, t, watchdog);
	unsigned long flags;

	spin_lock_irqsave(&host->lock, flags);
	if (host->mrq) {
		struct mmc_request *mrq = host->mrq;

		dev_err(&host->pdev->dev,
			"no end to cmd %u arg %08x%s: status %08x, waited %u/%u of %u clocks, transfer count %u, interrupts %x of %x\n",
			mrq->cmd->opcode, mrq->cmd->arg, mrq->data ? (host->dma ? " (data by DMA)" : " (data in the buffer)") : "",
			sd_rd(host, status_resp), sd_rd(host, wait_resp), sd_rd(host, data_wait_resp), host->cur_timeout,
			sd_rd(host, trans_cnt_resp), sd_rd(host, irq_stat_resp), host->int_en);
		sd_irq_en(host, host->int_en & ~(SD_CARD_RESP_END | SD_CARD_RW_END));
		sd_reset(host, 0, 1, 0, 0);
		mrq->cmd->error = -ETIMEDOUT;
		if (mrq->data) {
			mrq->data->error = -ETIMEDOUT;
			mrq->data->bytes_xfered = 0;
		}
		lowrisc_sd_finish_request(host);
	}
	spin_unlock_irqrestore(&host->lock, flags);
}

static void lowrisc_sd_start_data(struct lowrisc_sd_host *host, struct mmc_data *data)
{
	size_t len = data->blocks * data->blksz;

	host->data = data;
	/* Set transfer length and blocksize */
	sd_wr(host, blkcnt_reg, data->blocks);
	sd_wr(host, blksiz_reg, data->blksz);
	if (host->dma)
		return;
	if (!(data->flags & MMC_DATA_READ)) {
		static u8 bounce[LOWRISC_SD_BUF_SIZE] __aligned(8);
		size_t i;

		sg_copy_to_buffer(data->sg, data->sg_len, bounce, len);
		for (i = 0; i < len; i += 8)
			__raw_writeq(*(u64 *)(bounce + i), host->ioaddr + LOWRISC_SD_BUF + i);
	}
}

/* Process requests from the MMC layer */
static void lowrisc_sd_request(struct mmc_host *mmc, struct mmc_request *mrq)
{
	struct lowrisc_sd_host *host = mmc_priv(mmc);
	unsigned long flags;
	bool dma = false;
	u32 dma_addr = 0;

	/* abort if card not present */
	if (sd_rd(host, detect_resp) & 1) {
		mrq->cmd->error = -ENOMEDIUM;
		mmc_request_done(mmc, mrq);
		return;
	}
	/* DMA if the request is 512-byte blocks in one piece of memory, on an eight-byte boundary, below 4 GiB
	 * (the host moves whole blocks between the card and the memory, and begins one on the card's lines
	 * only when it can finish it, whatever else is using the memory); else the
	 * host's buffer, which takes no more than its size */
	if (mrq->data) {
		struct mmc_data *data = mrq->data;
		size_t len = data->blocks * data->blksz;

		dma = !nodma && data->sg_len == 1 && data->blksz == 512 &&
		      dma_map_sg(&host->pdev->dev, data->sg, 1, mmc_get_dma_dir(data)) == 1;
		if (dma) {
			dma_addr_t a = sg_dma_address(data->sg);

			if ((a & 7) || sg_dma_len(data->sg) < len || upper_32_bits(a + len - 1)) {
				dma_unmap_sg(&host->pdev->dev, data->sg, 1, mmc_get_dma_dir(data));
				dma = false;
			} else {
				dma_addr = lower_32_bits(a);
			}
		}
		if (!dma && len > LOWRISC_SD_BUF_SIZE) {
			mrq->cmd->error = -EINVAL;
			mmc_request_done(mmc, mrq);
			return;
		}
	}
	spin_lock_irqsave(&host->lock, flags);
	WARN_ON(host->mrq);
	host->mrq = mrq;
	host->dma = dma;
	host->dma_addr = dma_addr;
	if (mrq->data)
		lowrisc_sd_start_data(host, mrq->data);
	lowrisc_sd_start_cmd(host, mrq->cmd);
	spin_unlock_irqrestore(&host->lock, flags);
}

static int lowrisc_sd_get_cd(struct mmc_host *mmc)
{
	struct lowrisc_sd_host *host = mmc_priv(mmc);

	return !(sd_rd(host, detect_resp) & 1);
}

static int lowrisc_sd_card_busy(struct mmc_host *mmc)
{
	struct lowrisc_sd_host *host = mmc_priv(mmc);

	return !!(sd_rd(host, status_resp) & ST_DATA_BUSY);	/* DAT0 low */
}

static const struct mmc_host_ops lowrisc_sd_ops = {
	.request = lowrisc_sd_request,
	.set_ios = lowrisc_sd_set_ios,
	.get_cd = lowrisc_sd_get_cd,
	.card_busy = lowrisc_sd_card_busy,
};

static int lowrisc_sd_probe(struct platform_device *pdev)
{
	struct lowrisc_sd_host *host;
	struct mmc_host *mmc;
	struct clk *clk;
	int ret;

	mmc = devm_mmc_alloc_host(&pdev->dev, sizeof(*host));
	if (!mmc)
		return -ENOMEM;
	host = mmc_priv(mmc);
	host->mmc = mmc;
	host->pdev = pdev;
	platform_set_drvdata(pdev, host);
	spin_lock_init(&host->lock);
	timer_setup(&host->watchdog, lowrisc_sd_watchdog, 0);

	host->ioaddr = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(host->ioaddr))
		return PTR_ERR(host->ioaddr);
	clk = devm_clk_get(&pdev->dev, NULL);
	if (IS_ERR(clk))
		return dev_err_probe(&pdev->dev, PTR_ERR(clk), "the system clock is not given\n");
	host->ref_clk = clk_get_rate(clk);
	if (!host->ref_clk)
		return dev_err_probe(&pdev->dev, -EINVAL, "the system clock has no rate\n");
	host->irq = platform_get_irq(pdev, 0);
	if (host->irq < 0)
		return host->irq;

	mmc->ops = &lowrisc_sd_ops;
	mmc->ocr_avail = MMC_VDD_32_33 | MMC_VDD_33_34;
	mmc->f_min = DIV_ROUND_UP(host->ref_clk, 512);
	/* the card's lines come in through two flip-flops on the system clock: an eighth of it is safe */
	mmc->f_max = host->ref_clk / 8;
	ret = mmc_of_parse(mmc);
	if (ret)
		return ret;
	mmc->caps |= MMC_CAP_4_BIT_DATA;
	mmc->caps &= ~MMC_CAP_8_BIT_DATA;
	mmc->caps2 |= MMC_CAP2_NO_SDIO | MMC_CAP2_NO_MMC | MMC_CAP2_NO_WRITE_PROTECT;
	mmc->max_blk_size = 512;
	mmc->max_blk_count = LOWRISC_SD_MAX_BLOCKS;
	mmc->max_req_size = LOWRISC_SD_MAX_BLOCKS * 512;
	mmc->max_seg_size = mmc->max_req_size;
	mmc->max_segs = 1;
	ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
	if (ret)
		return ret;
	host->timeout = host->ref_clk / 512;

	sd_irq_en(host, 0);
	sd_reset(host, 0, 0, 0, 0);
	sd_wr(host, dma_reg, 0);
	sd_wr(host, clk_div_reg, 255);
	sd_wr(host, start_reg, 0);
	sd_reset(host, 0, 1, 0, 1);
	ret = devm_request_irq(&pdev->dev, host->irq, lowrisc_sd_irq, IRQF_SHARED, DRIVER_NAME, host);
	if (ret)
		return dev_err_probe(&pdev->dev, ret, "request_irq failed\n");
	ret = mmc_add_host(mmc);
	if (ret)
		return ret;
	dev_info(&pdev->dev, "lowRISC SD host, system clock %lu Hz, card clock %u..%u Hz, irq %d\n",
		 host->ref_clk, mmc->f_min, mmc->f_max, host->irq);
	return 0;
}

static void lowrisc_sd_remove(struct platform_device *pdev)
{
	struct lowrisc_sd_host *host = platform_get_drvdata(pdev);

	mmc_remove_host(host->mmc);
	timer_delete_sync(&host->watchdog);
	sd_irq_en(host, 0);
	sd_reset(host, 0, 0, 0, 0);
}

static const struct of_device_id lowrisc_sd_of_match[] = {
	{ .compatible = DRIVER_NAME },
	{ }
};
MODULE_DEVICE_TABLE(of, lowrisc_sd_of_match);

static struct platform_driver lowrisc_sd_driver = {
	.driver = {
		.name = DRIVER_NAME,
		.of_match_table = lowrisc_sd_of_match,
	},
	.probe = lowrisc_sd_probe,
	.remove = lowrisc_sd_remove,
};
module_platform_driver(lowrisc_sd_driver);

MODULE_DESCRIPTION("lowRISC SD host (legend64 on the VC707)");
MODULE_LICENSE("GPL");
