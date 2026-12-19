# infra/slack

**In one sentence:** The Slack app my pipeline posts through, written as an app manifest so I can recreate it in a minute.

<p align="center"><img src="../../docs/diagrams/gif/retries_and_alerts.gif" alt="What happens when a task fails, and what reaches Slack" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/retries_and_alerts.png) · Source: [retries_and_alerts.mmd](../../docs/diagrams/src/retries_and_alerts.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- A failed task retries first; only when its retries run out does a red message go to Slack.
- Green arrows: messages to Slack. The run summary always goes out, green or red.

## What's here

`manifest.json` describes the app "CDEBite Alerts": its name, a bot user, and one permission, `incoming-webhook`. Nothing else: it can post into the one channel I picked, and it can't read anything.

## Creating the app

1. Open https://api.slack.com/apps, choose **Create New App**, then **From a manifest**.
2. Pick my workspace and paste `manifest.json`.
3. Under **Incoming Webhooks**, add a webhook to the alerts channel and copy its URL.
4. Save the URL to SSM on my data key:

```bash
aws ssm put-parameter --region eu-central-1 --type SecureString --key-id alias/cdebite-data \
  --name /cdebite/shared/slack/alerts_webhook_url --value '<webhook url>' --overwrite
```

The URL is a secret (anyone with it can post to my channel), so it lives only in SSM, never in this repo.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Used by | [orchestration/alerts.py](../../pipeline/orchestration/README.md) | Task alerts and run summaries |
| Used by | [infra/modules/host](../modules/host/README.md) server notices | Server up, stopping, boot failed, Spot notice |
| Secret in | AWS SSM `/cdebite/shared/slack/alerts_webhook_url` | The webhook URL |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| No messages at all | Webhook removed or app uninstalled | `aws ssm get-parameter --name /cdebite/shared/slack/alerts_webhook_url --with-decryption` exists | Add a new webhook, save it to SSM |
| `404 no_service` from Slack | The webhook URL was revoked | Same | Same |
| Messages reach the wrong channel | The webhook belongs to another channel | Slack app page, Incoming Webhooks | Make a webhook for the right channel |
