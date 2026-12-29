"""Post one message to my Slack alerts channel.

python -m pipeline.slack "hello"
"""

import json
import os
import sys
import urllib.request

from pipeline.ssm import secret


def post(text: str) -> None:
    request = urllib.request.Request(  # noqa: S310 (the URL is my own secret)
        secret("slack/alerts_webhook_url").strip(),
        data=json.dumps({"text": text}).encode(),
        headers={"Content-Type": "application/json"},
    )
    urllib.request.urlopen(request, timeout=10).close()  # noqa: S310


if __name__ == "__main__":
    try:
        if os.environ.get("CDEBITE_SLACK_ALERTS") != "off":
            post(sys.argv[1])
    except Exception as error:  # a Slack problem must never fail the pipeline
        print(f"Slack message not sent: {error}")
