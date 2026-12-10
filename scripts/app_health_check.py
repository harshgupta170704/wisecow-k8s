#!/usr/bin/env python3
"""Application health checker.

Decides whether a web application is UP or DOWN from the HTTP status code it
returns. A status in the expected range (200-399 by default) means UP; any other
status, a timeout, a refused connection or a TLS error means DOWN. Each URL gets a
few attempts before it is reported DOWN, so one dropped request doesn't raise a
false alarm.

Exit code: 0 = every URL is up, 1 = at least one URL is down, 2 = bad arguments.

Examples:
  python3 app_health_check.py https://example.com
  python3 app_health_check.py https://wisecow.local --cafile ca.crt --retries 5
  python3 app_health_check.py http://localhost:4499 --interval 30 --log health.log
"""

import argparse
import datetime
import ssl
import sys
import time
import urllib.error
import urllib.request


def parse_ranges(text):
    """Turn '200-399,404' into a list of (low, high) pairs."""
    ranges = []
    for part in text.split(","):
        part = part.strip()
        if not part:
            continue
        if "-" in part:
            low, high = part.split("-", 1)
            ranges.append((int(low), int(high)))
        else:
            ranges.append((int(part), int(part)))
    if not ranges:
        raise ValueError("no status codes given")
    return ranges


def status_ok(code, ranges):
    return any(low <= code <= high for low, high in ranges)


def check_once(url, timeout, ssl_context):
    """Return (status code or None, detail, elapsed milliseconds)."""
    request = urllib.request.Request(url, headers={"User-Agent": "app-health-check/1.0"})
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=timeout, context=ssl_context) as response:
            code = response.status
            detail = "status %d" % code
    except urllib.error.HTTPError as err:
        # the server answered, just not with a success code
        code = err.code
        detail = "status %d" % code
    except urllib.error.URLError as err:
        code = None
        detail = "no response (%s)" % err.reason
    except (TimeoutError, ConnectionError, OSError) as err:
        code = None
        detail = "no response (%s)" % err
    elapsed_ms = int((time.monotonic() - started) * 1000)
    return code, detail, elapsed_ms


def check_url(url, args, ranges, ssl_context):
    """Try a URL up to args.retries times. Return (is_up, detail, elapsed_ms)."""
    detail, elapsed = "", 0
    for attempt in range(1, args.retries + 1):
        code, detail, elapsed = check_once(url, args.timeout, ssl_context)
        if code is not None and status_ok(code, ranges):
            return True, detail, elapsed
        if attempt < args.retries:
            time.sleep(args.delay)
    return False, detail, elapsed


def report(line, log_file):
    print(line, flush=True)
    if log_file:
        with open(log_file, "a", encoding="utf-8") as handle:
            handle.write(line + "\n")


def run(args, ranges, ssl_context):
    all_up = True
    for url in args.urls:
        is_up, detail, elapsed = check_url(url, args, ranges, ssl_context)
        stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        state = "UP  " if is_up else "DOWN"
        report("%s %s %s (%s, %d ms)" % (stamp, state, url, detail, elapsed), args.log)
        all_up = all_up and is_up
    return all_up


def main():
    parser = argparse.ArgumentParser(description="Check if web applications are up using their HTTP status codes.")
    parser.add_argument("urls", nargs="+", help="one or more URLs to check")
    parser.add_argument("--expect", default="200-399",
                        help="status codes that count as up, e.g. '200-399' or '200,204' (default 200-399)")
    parser.add_argument("--timeout", type=float, default=5.0, help="seconds to wait for each request (default 5)")
    parser.add_argument("--retries", type=int, default=3, help="attempts before a URL is reported down (default 3)")
    parser.add_argument("--delay", type=float, default=2.0, help="seconds between attempts (default 2)")
    parser.add_argument("--cafile", help="CA certificate to trust for HTTPS (for private or self-signed CAs)")
    parser.add_argument("--insecure", action="store_true", help="skip TLS certificate checks (not recommended)")
    parser.add_argument("--interval", type=float, default=0,
                        help="repeat the check every N seconds instead of running once")
    parser.add_argument("--log", help="also append results to this file")
    args = parser.parse_args()

    try:
        ranges = parse_ranges(args.expect)
    except ValueError as err:
        parser.error("bad --expect value: %s" % err)
    if args.retries < 1:
        parser.error("--retries must be at least 1")

    ssl_context = ssl.create_default_context(cafile=args.cafile)
    if args.insecure:
        ssl_context.check_hostname = False
        ssl_context.verify_mode = ssl.CERT_NONE

    if args.interval > 0:
        try:
            while True:
                run(args, ranges, ssl_context)
                time.sleep(args.interval)
        except KeyboardInterrupt:
            return 0

    return 0 if run(args, ranges, ssl_context) else 1


if __name__ == "__main__":
    sys.exit(main())
