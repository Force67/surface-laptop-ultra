// SPDX-License-Identifier: GPL-2.0
/*
 * UCSI over the Surface Aggregator HID device.
 *
 * On the Surface Laptop Ultra the USB-C PD controllers sit behind the EC (SAM).
 * The EC exposes a UCSI 1.2 PPM as a HID device on SAM HID instance 7
 * (045E:0C97, usage page 0xFF00, usage 0xF900), which surface_hid binds once
 * the SSAM client node is registered. Windows drives it with
 * SurfaceUcmUcsiHidClient.sys; this driver does the same:
 *
 *   feature report 0x32  byte 0 report ID, bytes 1..48 the UCSI 1.2 data
 *                        structure (VERSION, RESERVED, CCI, CONTROL,
 *                        MESSAGE_IN, MESSAGE_OUT). GET reads it; SET with
 *                        CONTROL and MESSAGE_OUT filled in sends a command.
 *   input report 0x32    the PPM changed CCI (a notification).
 *   feature report 0x33  number of connectors, USB device controller present.
 *
 * Command completion is polled: a GET of report 0x32 is one EC round trip,
 * and the PPM's notifications are then only needed for connector changes.
 *
 * The PPM reports UCSI 1.2 but, like UCSI 2.x, only answers GET_ERROR_STATUS
 * that names a connector. Without one (what the core sends to a 1.2 PPM) the
 * command never completes, and every failed command stalls for the timeout.
 */

#include <linux/delay.h>
#include <linux/hid.h>
#include <linux/jiffies.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/workqueue.h>

#include "ucsi.h"

#define SURFACE_UCSI_RID_DATA	0x32
#define SURFACE_UCSI_RID_INFO	0x33
#define SURFACE_UCSI_DATA_LEN	(1 + 48)
#define SURFACE_UCSI_MSG_LEN	16
/* As UCSI_TIMEOUT_MS in ucsi.c. */
#define SURFACE_UCSI_TIMEOUT_MS	10000

struct surface_ucsi {
	struct hid_device *hdev;
	struct ucsi *ucsi;
	struct work_struct notify_work;
	struct mutex lock;		/* protects buf and msg_out */
	u8 *buf;
	u8 msg_out[SURFACE_UCSI_MSG_LEN];
	u8 last_connector;		/* of the last command, for GET_ERROR_STATUS */
};

static int surface_ucsi_read(struct surface_ucsi *su, unsigned int offset, void *val, size_t len)
{
	int ret;

	if (offset + len > SURFACE_UCSI_DATA_LEN - 1)
		return -EINVAL;

	mutex_lock(&su->lock);
	ret = hid_hw_raw_request(su->hdev, SURFACE_UCSI_RID_DATA, su->buf, SURFACE_UCSI_DATA_LEN,
				 HID_FEATURE_REPORT, HID_REQ_GET_REPORT);
	if (ret >= 0 && su->buf[0] != SURFACE_UCSI_RID_DATA)
		ret = -EPROTO;
	if (ret >= 0) {
		memcpy(val, su->buf + 1 + offset, len);
		ret = 0;
	}
	mutex_unlock(&su->lock);

	return ret;
}

static int surface_ucsi_read_version(struct ucsi *ucsi, u16 *version)
{
	struct surface_ucsi *su = ucsi_get_drvdata(ucsi);
	__le16 v;
	int ret;

	ret = surface_ucsi_read(su, UCSI_VERSION, &v, sizeof(v));
	if (!ret)
		*version = le16_to_cpu(v);
	return ret;
}

static int surface_ucsi_read_cci(struct ucsi *ucsi, u32 *cci)
{
	struct surface_ucsi *su = ucsi_get_drvdata(ucsi);
	__le32 v;
	int ret;

	ret = surface_ucsi_read(su, UCSI_CCI, &v, sizeof(v));
	if (!ret)
		*cci = le32_to_cpu(v);
	return ret;
}

static int surface_ucsi_read_message_in(struct ucsi *ucsi, void *val, size_t val_len)
{
	struct surface_ucsi *su = ucsi_get_drvdata(ucsi);

	return surface_ucsi_read(su, UCSI_MESSAGE_IN, val, val_len);
}

static int surface_ucsi_write_message_out(struct ucsi *ucsi, void *data, size_t data_len)
{
	struct surface_ucsi *su = ucsi_get_drvdata(ucsi);

	if (!data || !data_len || data_len > SURFACE_UCSI_MSG_LEN)
		return -EINVAL;

	mutex_lock(&su->lock);
	memset(su->msg_out, 0, sizeof(su->msg_out));
	memcpy(su->msg_out, data, data_len);
	mutex_unlock(&su->lock);

	return 0;
}

/* Fill in the connector GET_ERROR_STATUS needs on this PPM, see above. */
static u64 surface_ucsi_fix_command(struct surface_ucsi *su, u64 command)
{
	switch (UCSI_COMMAND(command)) {
	case UCSI_PPM_RESET:
	case UCSI_CANCEL:
	case UCSI_ACK_CC_CI:
	case UCSI_SET_NOTIFICATION_ENABLE:
	case UCSI_GET_CAPABILITY:
		break;
	case UCSI_GET_ALTERNATE_MODES:
		su->last_connector = UCSI_GET_ALTMODE_GET_CONNECTOR_NUMBER(command);
		break;
	case UCSI_GET_ERROR_STATUS:
		/* After a failed command without a connector, ask connector 1. */
		if (!UCSI_DEFAULT_GET_CONNECTOR_NUMBER(command))
			command |= UCSI_CONNECTOR_NUMBER(su->last_connector ?: 1);
		break;
	default:
		su->last_connector = UCSI_DEFAULT_GET_CONNECTOR_NUMBER(command);
		break;
	}

	return command;
}

static int surface_ucsi_async_control(struct ucsi *ucsi, u64 command)
{
	struct surface_ucsi *su = ucsi_get_drvdata(ucsi);
	__le64 control;
	int ret;

	mutex_lock(&su->lock);
	control = cpu_to_le64(surface_ucsi_fix_command(su, command));
	memset(su->buf, 0, SURFACE_UCSI_DATA_LEN);
	su->buf[0] = SURFACE_UCSI_RID_DATA;
	memcpy(su->buf + 1 + UCSI_CONTROL, &control, sizeof(control));
	memcpy(su->buf + 1 + UCSI_MESSAGE_OUT, su->msg_out, sizeof(su->msg_out));
	memset(su->msg_out, 0, sizeof(su->msg_out));
	ret = hid_hw_raw_request(su->hdev, SURFACE_UCSI_RID_DATA, su->buf, SURFACE_UCSI_DATA_LEN,
				 HID_FEATURE_REPORT, HID_REQ_SET_REPORT);
	mutex_unlock(&su->lock);

	return ret < 0 ? ret : 0;
}

static int surface_ucsi_sync_control(struct ucsi *ucsi, u64 command, u32 *cci, void *data,
				     size_t size, void *msg_out, size_t msg_out_size)
{
	bool ack = UCSI_COMMAND(command) == UCSI_ACK_CC_CI;
	u32 done = ack ? UCSI_CCI_ACK_COMPLETE : UCSI_CCI_COMMAND_COMPLETE;
	unsigned long timeout;
	u32 status = 0;
	int ret;

	if (msg_out && msg_out_size) {
		ret = surface_ucsi_write_message_out(ucsi, msg_out, msg_out_size);
		if (ret)
			return ret;
	}

	ret = surface_ucsi_async_control(ucsi, command);
	if (ret)
		return ret;

	timeout = jiffies + msecs_to_jiffies(SURFACE_UCSI_TIMEOUT_MS);
	for (;;) {
		usleep_range(2000, 4000);

		ret = surface_ucsi_read_cci(ucsi, &status);
		if (ret)
			return ret;
		if (!(status & UCSI_CCI_BUSY) && (status & done))
			break;
		if (time_after(jiffies, timeout))
			return -ETIMEDOUT;
	}

	/* Connector changes reported along with the completion. */
	ucsi_notify_common(ucsi, status);

	if (cci)
		*cci = status;
	if (data && (status & UCSI_CCI_COMMAND_COMPLETE))
		ret = surface_ucsi_read_message_in(ucsi, data, size);

	return ret;
}

static const struct ucsi_operations surface_ucsi_ops = {
	.read_version = surface_ucsi_read_version,
	.read_cci = surface_ucsi_read_cci,
	.poll_cci = surface_ucsi_read_cci,
	.read_message_in = surface_ucsi_read_message_in,
	.write_message_out = surface_ucsi_write_message_out,
	.sync_control = surface_ucsi_sync_control,
	.async_control = surface_ucsi_async_control,
};

static void surface_ucsi_notify_work(struct work_struct *work)
{
	struct surface_ucsi *su = container_of(work, struct surface_ucsi, notify_work);
	u32 cci;

	if (!surface_ucsi_read_cci(su->ucsi, &cci))
		ucsi_notify_common(su->ucsi, cci);
}

static int surface_ucsi_raw_event(struct hid_device *hdev, struct hid_report *report, u8 *data,
				  int size)
{
	struct surface_ucsi *su = hid_get_drvdata(hdev);

	if (report->type == HID_INPUT_REPORT && report->id == SURFACE_UCSI_RID_DATA)
		queue_work(system_long_wq, &su->notify_work);

	return 0;
}

static int surface_ucsi_probe(struct hid_device *hdev, const struct hid_device_id *id)
{
	struct surface_ucsi *su;
	u8 *info;
	int ret;

	su = devm_kzalloc(&hdev->dev, sizeof(*su), GFP_KERNEL);
	if (!su)
		return -ENOMEM;

	su->buf = devm_kzalloc(&hdev->dev, SURFACE_UCSI_DATA_LEN, GFP_KERNEL);
	if (!su->buf)
		return -ENOMEM;

	su->hdev = hdev;
	mutex_init(&su->lock);
	INIT_WORK(&su->notify_work, surface_ucsi_notify_work);
	hid_set_drvdata(hdev, su);

	ret = hid_parse(hdev);
	if (ret)
		return ret;

	ret = hid_hw_start(hdev, HID_CONNECT_HIDRAW);
	if (ret)
		return ret;

	ret = hid_hw_open(hdev);
	if (ret)
		goto err_stop;

	/* Informational only: the PPM's GET_CAPABILITY is what UCSI uses. */
	info = kzalloc(3, GFP_KERNEL);
	if (info && hid_hw_raw_request(hdev, SURFACE_UCSI_RID_INFO, info, 3, HID_FEATURE_REPORT,
				       HID_REQ_GET_REPORT) == 3)
		hid_info(hdev, "UCSI PPM: %u connectors, USB device controller: %s\n", info[1],
			 info[2] ? "yes" : "no");
	kfree(info);

	su->ucsi = ucsi_create(&hdev->dev, &surface_ucsi_ops);
	if (IS_ERR(su->ucsi)) {
		ret = PTR_ERR(su->ucsi);
		goto err_close;
	}
	ucsi_set_drvdata(su->ucsi, su);

	ret = ucsi_register(su->ucsi);
	if (ret)
		goto err_destroy;

	return 0;

err_destroy:
	disable_work_sync(&su->notify_work);
	ucsi_destroy(su->ucsi);
err_close:
	hid_hw_close(hdev);
err_stop:
	hid_hw_stop(hdev);
	return ret;
}

static void surface_ucsi_remove(struct hid_device *hdev)
{
	struct surface_ucsi *su = hid_get_drvdata(hdev);

	/* No connector work may be queued once the connectors are gone. */
	disable_work_sync(&su->notify_work);
	ucsi_unregister(su->ucsi);
	hid_hw_close(hdev);
	hid_hw_stop(hdev);
	ucsi_destroy(su->ucsi);
}

static int surface_ucsi_suspend(struct hid_device *hdev, pm_message_t message)
{
	struct surface_ucsi *su = hid_get_drvdata(hdev);

	return ucsi_suspend(su->ucsi);
}

static int surface_ucsi_resume(struct hid_device *hdev)
{
	struct surface_ucsi *su = hid_get_drvdata(hdev);

	return ucsi_resume(su->ucsi);
}

static const struct hid_device_id surface_ucsi_devices[] = {
	{ HID_DEVICE(BUS_HOST, HID_GROUP_ANY, 0x045e, 0x0c97) },
	{ }
};
MODULE_DEVICE_TABLE(hid, surface_ucsi_devices);

static struct hid_driver surface_ucsi_driver = {
	.name = "surface_ucsi",
	.id_table = surface_ucsi_devices,
	.probe = surface_ucsi_probe,
	.remove = surface_ucsi_remove,
	.raw_event = surface_ucsi_raw_event,
	.suspend = pm_ptr(surface_ucsi_suspend),
	.resume = pm_ptr(surface_ucsi_resume),
	.reset_resume = pm_ptr(surface_ucsi_resume),
};
module_hid_driver(surface_ucsi_driver);

MODULE_DESCRIPTION("UCSI over the Surface Aggregator HID device");
MODULE_LICENSE("GPL");
