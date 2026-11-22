"""CLI & GUI entry point supporting `--headless` diagnostics/server mode."""

from __future__ import annotations

import argparse
import asyncio
import logging
import signal
import sys

from .app_controller import AppController, format_headless_diagnostics


async def _run_headless_server(controller: AppController, print_only: bool) -> int:
    if print_only:
        print(format_headless_diagnostics(controller), flush=True)
        return 0

    await controller.start_services()
    print(format_headless_diagnostics(controller), flush=True)

    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass

    try:
        await stop_event.wait()
    except KeyboardInterrupt:
        pass
    finally:
        await controller.stop_services()
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="SpeakToText Cross-Platform Desktop Receiver")
    parser.add_argument(
        "--headless",
        action="store_true",
        help="Run without Qt GUI (prints environment diagnostics and serves TCP/mDNS).",
    )
    parser.add_argument(
        "--diagnose",
        action="store_true",
        help="With --headless, print diagnostics and exit immediately.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Use DryRunTextInjector instead of OS keyboard injection.",
    )
    parser.add_argument(
        "--minimized",
        action="store_true",
        help="Start minimized to the system tray.",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=None,
        help="Override TCP listening port (default from config or 19876).",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Enable debug logging.",
    )
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )

    controller = AppController(dry_run=args.dry_run)
    if args.port is not None:
        controller.config.tcp_port = args.port
        controller.server.port = args.port
        controller.snapshot.tcp_port = args.port

    if args.headless:
        return asyncio.run(_run_headless_server(controller, print_only=args.diagnose))

    from .ui.app import run_desktop_app

    return run_desktop_app(controller=controller, start_minimized=args.minimized)


if __name__ == "__main__":
    sys.exit(main())
