"""Reads my NAT gateway's VPC Flow Logs from S3 and says who my private network talked to.

    uv run python scripts/review_flow_logs.py              the last 24 hours
    uv run python scripts/review_flow_logs.py --hours 6    a shorter window (after a drill)

The NAT gateway is the only way out of my VPC, so its flow log is every connection between
my private subnets and the internet. The review answers three questions:
  - which internet hosts and ports did my host reach, and how much data went each way
  - what from the internet tried to open a connection in (scanners knock on every public IP;
    a NAT gateway never forwards an unsolicited connection, and my host's security group
    has no inbound rule, so these stop at the gateway)
  - what did the NAT gateway reject

Read only. Needs my admin AWS session (aws sso login) and the root uv environment (boto3,
pyarrow). Flow logs only exist while the runtime is on: the NAT gateway and its log come
and go together.
"""

from __future__ import annotations

import argparse
import io
import ipaddress
import os
import sys
from collections import Counter, defaultdict
from datetime import UTC, datetime, timedelta

import boto3
import pyarrow.parquet as pq

REGION = os.environ.get("AWS_REGION", "eu-central-1")
# Ports I expect my host to reach on the internet: HTTPS (AWS APIs that have no endpoint in
# my VPC, Snowflake, Google, Slack, GitHub, PyPI, image registries) and Postgres (Supabase,
# session pooler 5432 or transaction pooler 6543).
EXPECTED_PORTS = {443, 5432, 6543}
PROTOCOLS = {1: "icmp", 6: "tcp", 17: "udp"}


def is_private(ip: str) -> bool:
    try:
        return ipaddress.ip_address(ip).is_private
    except ValueError:
        return True


def flow_log_bucket(s3) -> str:
    names = [b["Name"] for b in s3.list_buckets()["Buckets"]]
    matches = [n for n in names if n.startswith("cdebite-flow-logs-")]
    if not matches:
        sys.exit("No cdebite-flow-logs-* bucket. Has infra/network been applied?")
    return matches[0]


def hour_prefixes(account: str, since: datetime, until: datetime) -> list[str]:
    base = f"nat/AWSLogs/aws-account-id={account}/aws-service=vpcflowlogs/aws-region={REGION}/"
    out, t = [], since.replace(minute=0, second=0, microsecond=0)
    while t <= until:
        out.append(f"{base}year={t:%Y}/month={t:%m}/day={t:%d}/hour={t:%H}/")
        t += timedelta(hours=1)
    return out


def read_records(s3, bucket: str, prefixes: list[str]) -> list[dict]:
    rows: list[dict] = []
    paginator = s3.get_paginator("list_objects_v2")
    for prefix in prefixes:
        for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
            for obj in page.get("Contents", []):
                body = s3.get_object(Bucket=bucket, Key=obj["Key"])["Body"].read()
                rows.extend(pq.read_table(io.BytesIO(body)).to_pylist())
    return rows


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--hours", type=int, default=24, help="how far back to look (default 24)")
    args = parser.parse_args(argv)

    session = boto3.Session(region_name=REGION)
    s3 = session.client("s3")
    account = session.client("sts").get_caller_identity()["Account"]
    bucket = flow_log_bucket(s3)
    until = datetime.now(UTC)
    since = until - timedelta(hours=args.hours)
    rows = read_records(s3, bucket, hour_prefixes(account, since, until))
    print(
        f"NAT gateway flow log, {since:%Y-%m-%d %H:%M} to {until:%H:%M} UTC: {len(rows):,} records"
    )
    if not rows:
        print("Nothing logged in this window (was the runtime on?).")
        return 0

    actions = Counter(r.get("action") or "-" for r in rows)
    print(f"  actions: {dict(actions)}")

    # Each record is one direction of a connection between two addresses. The internet
    # side tells me who; the lower port of the pair is the service (443, 5432...), the
    # higher one is the client's temporary port.
    by_remote: dict[tuple[str, int, str], list[int]] = defaultdict(lambda: [0, 0])
    inbound: list[dict] = []
    unexpected: Counter = Counter()
    for r in rows:
        src, dst = r.get("srcaddr") or "", r.get("dstaddr") or ""
        if is_private(src) == is_private(dst):
            continue  # host to NAT gateway inside the VPC, or no address
        sport, dport = int(r.get("srcport") or 0), int(r.get("dstport") or 0)
        proto = PROTOCOLS.get(int(r.get("protocol") or 0), str(r.get("protocol")))
        outgoing = is_private(src)
        remote, remote_port, local_port = (dst, dport, sport) if outgoing else (src, sport, dport)
        service_port = min(remote_port, local_port) if proto in ("tcp", "udp") else 0
        # Traffic in from the internet to a low port on my side is someone trying to open
        # a connection, not a reply to one of mine.
        if not outgoing and local_port < remote_port and r.get("action") == "ACCEPT":
            inbound.append(r)
            continue
        key = (remote, service_port, proto)
        by_remote[key][0 if outgoing else 1] += int(r.get("bytes") or 0)
        if service_port not in EXPECTED_PORTS and proto != "icmp":
            unexpected[key] += 1

    print("\n  Top internet hosts my network connected to (by bytes):")
    print(f"    {'address':<18} {'port':>5} {'proto':<5} {'sent':>12} {'received':>12}")
    top = sorted(by_remote.items(), key=lambda kv: -(kv[1][0] + kv[1][1]))[:15]
    for (remote, port, proto), (sent, received) in top:
        print(f"    {remote:<18} {port:>5} {proto:<5} {sent:>12,} {received:>12,}")
    ports = Counter()
    for (_, port, proto), _b in by_remote.items():
        ports[f"{proto}/{port}"] += 1
    print(f"\n  Service ports reached (distinct addresses): {dict(ports.most_common())}")

    if inbound:
        knocked = Counter(int(r.get("dstport") or 0) for r in inbound)
        senders = len({r["srcaddr"] for r in inbound})
        print(
            f"\n  INFO  {len(inbound)} unsolicited packets from {senders} internet addresses "
            f"at my Elastic IP (ports {dict(knocked.most_common(8))}). The NAT "
            "gateway doesn't forward them: only replies to my own connections come back in."
        )
    else:
        print("\n  OK    nothing from the internet tried to connect in")
    if unexpected:
        print(f"  CHECK traffic on ports I don't expect ({sorted(EXPECTED_PORTS)}):")
        for (remote, port, proto), n in unexpected.most_common(10):
            print(f"        {remote} {proto}/{port}: {n} records")
    else:
        print(f"  OK    only the ports I expect: {sorted(EXPECTED_PORTS)}")
    rejected = actions.get("REJECT", 0)
    print(
        f"  {'OK   ' if rejected == 0 else 'INFO '} {rejected} records rejected by the NAT gateway"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
