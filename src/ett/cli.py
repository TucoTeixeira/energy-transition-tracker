"""Command line entry point: `ett ingest`."""

from __future__ import annotations

import argparse
import logging
import sys

from ett.config import ConfigError, load_settings
from ett.datasets import DATASETS
from ett.ingest import ingest
from ett.targets import ingest_targets


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="ett")
    sub = parser.add_subparsers(dest="command", required=True)
    p_ingest = sub.add_parser("ingest", help="Pull Ember data into the bronze layer")
    p_ingest.add_argument("--dataset", action="append", choices=sorted(DATASETS))
    p_ingest.add_argument("--start-date", default="2000")
    sub.add_parser("ingest-targets", help="Pull Ember's 2030 renewable targets into bronze")
    args = parser.parse_args(argv)

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    try:
        settings = load_settings()
    except ConfigError as exc:
        print(exc, file=sys.stderr)
        return 2

    if args.command == "ingest":
        rows = ingest(settings, args.dataset, start_date=args.start_date)
    else:
        rows = ingest_targets(settings)
    for name, n in rows.items():
        print(f"{name}: {n} rows")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
