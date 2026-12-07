#!/usr/bin/env python3
"""
Conexant CX93010 USB Modem Voice Auto-Dialer & AT Command Tester.
Supports single or dual-port modems (/dev/ttyACM0, /dev/ttyACM1) and optional
8kHz 8-bit Mono PCM audio playback (AT+VTX) converted via SoX.
"""

import argparse
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

try:
    import serial
except ImportError:
    serial = None


def send_cmd(ser, cmd: str, timeout: float = 3.0) -> str:
    """Send an AT command and wait for a modem result code."""
    ser.write(f"{cmd}\r\n".encode("ascii"))
    time.sleep(0.3)

    response = b""
    deadline = time.time() + timeout
    terminators = (b"OK", b"ERROR", b"CONNECT", b"NO CARRIER", b"BUSY", b"NO DIALTONE", b"NO ANSWER")
    while time.time() < deadline:
        waiting = ser.in_waiting
        if waiting > 0:
            response += ser.read(waiting)
            if any(token in response for token in terminators):
                break
        time.sleep(0.1)

    res_str = response.decode("ascii", errors="ignore").strip()
    print(f">> {cmd}\n<< {res_str}\n")
    return res_str


def convert_wav_for_modem(wav_path: Path) -> bytes:
    """Convert an input audio file to 8kHz 8-bit unsigned mono raw PCM for CX93010 AT+VTX."""
    if not shutil.which("sox"):
        raise RuntimeError("'sox' is required for WAV playback. Install with: sudo apt install sox libsox-fmt-all")

    with tempfile.NamedTemporaryFile(suffix=".raw", delete=False) as tmp:
        raw_path = Path(tmp.name)

    try:
        subprocess.run(
            ["sox", str(wav_path), "-r", "8000", "-c", "1", "-b", "8", "-e", "unsigned-integer", "-t", "raw", str(raw_path)],
            check=True,
            capture_output=True,
            text=True,
        )
        return raw_path.read_bytes()
    finally:
        raw_path.unlink(missing_ok=True)


def stream_voice_pcm(ser, pcm_data: bytes) -> None:
    """Stream 8-bit unsigned PCM data over AT+VTX (escaping DLE 0x10 bytes)."""
    send_cmd(ser, "AT+VSM=1,8000", timeout=3.0)
    res = send_cmd(ser, "AT+VTX", timeout=5.0)
    if "CONNECT" not in res and "OK" not in res:
        print("[!] Modem did not enter voice transmit (AT+VTX) mode.", file=sys.stderr)
        return

    print(f"[*] Streaming {len(pcm_data)} bytes of 8kHz PCM audio...")
    escaped = pcm_data.replace(b"\x10", b"\x10\x10")
    chunk_size = 1024
    for offset in range(0, len(escaped), chunk_size):
        ser.write(escaped[offset : offset + chunk_size])
        time.sleep(chunk_size / 8000.0)

    # Terminate voice transmit stream with <DLE><ETX>
    ser.write(b"\x10\x03")
    time.sleep(0.5)


def run_at_test(ser) -> None:
    """Verify serial communication and print modem firmware/model info."""
    send_cmd(ser, "AT")
    send_cmd(ser, "ATZ")
    send_cmd(ser, "ATI0")
    send_cmd(ser, "ATI3")
    send_cmd(ser, "AT+FCLASS=?")


def make_voice_call(port: str, baud: int, phone_number: str, duration: int, wav_path: Path | None) -> int:
    if serial is None:
        print("[!] pyserial is not installed. Run: sudo apt install -y python3-serial", file=sys.stderr)
        return 1

    pcm_data = None
    if wav_path is not None:
        if not wav_path.is_file():
            print(f"[!] WAV file not found: {wav_path}", file=sys.stderr)
            return 1
        pcm_data = convert_wav_for_modem(wav_path)

    ser = None
    try:
        ser = serial.Serial(
            port=port,
            baudrate=baud,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=1,
        )
        print(f"[*] Opened modem port: {port} ({baud} 8N1)")

        send_cmd(ser, "AT")
        send_cmd(ser, "ATZ")

        res = send_cmd(ser, "AT+FCLASS=8")
        if "ERROR" in res:
            print("[!] Warning: Modem rejected AT+FCLASS=8; attempting standard voice dial.")

        print(f"[*] Dialing voice call to {phone_number}...")
        dial_res = send_cmd(ser, f"ATD{phone_number};", timeout=15.0)
        if any(err in dial_res for err in ("BUSY", "NO DIALTONE", "NO CARRIER", "NO ANSWER", "ERROR")):
            print(f"[!] Call did not connect: {dial_res}")
            return 2

        if pcm_data is not None:
            stream_voice_pcm(ser, pcm_data)
        else:
            print(f"[*] Holding call for {duration} seconds...")
            time.sleep(duration)

        print("[*] Hanging up...")
        send_cmd(ser, "ATH")
        print("[*] Call finished.")
        return 0
    except serial.SerialException as exc:
        print(f"[!] Serial error on {port}: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\n[!] Interrupted by user; hanging up...")
        if ser and ser.is_open:
            try:
                ser.write(b"ATH\r\n")
            except Exception:
                pass
        return 130
    finally:
        if ser and ser.is_open:
            ser.close()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Conexant CX93010 voice auto-dialer & AT tester")
    parser.add_argument("--port", default="/dev/ttyACM0", help="Modem serial device (default: /dev/ttyACM0)")
    parser.add_argument("--baud", type=int, default=115200, help="Baud rate (default: 115200)")
    parser.add_argument("--number", help="Phone number to dial (e.g. 0912345678)")
    parser.add_argument("--duration", type=int, default=15, help="Call hold duration in seconds (default: 15)")
    parser.add_argument("--wav", type=Path, help="Optional WAV file to play via AT+VTX (converted with sox)")
    parser.add_argument("--at-test", action="store_true", help="Query modem AT/firmware info without dialing")
    parser.add_argument("--dry-run", action="store_true", help="Show planned modem actions without opening serial port")
    return parser.parse_args()


def main() -> int:
    args = parse_args()

    if not args.at_test and not args.number:
        print("[!] Provide either --number <PHONE> or --at-test.", file=sys.stderr)
        return 1

    if args.dry_run:
        if args.at_test:
            print(f"[DRY-RUN] Open {args.port} ({args.baud} 8N1) -> AT, ATZ, ATI0, ATI3, AT+FCLASS=?")
        else:
            print(f"[DRY-RUN] Open {args.port} ({args.baud} 8N1) -> AT, ATZ, AT+FCLASS=8, ATD{args.number}; (hold {args.duration}s) -> ATH")
            if args.wav:
                print(f"[DRY-RUN] Convert & play {args.wav} via sox + AT+VTX")
        return 0

    if args.at_test:
        if serial is None:
            print("[!] pyserial is not installed. Run: sudo apt install -y python3-serial", file=sys.stderr)
            return 1
        with serial.Serial(port=args.port, baudrate=args.baud, timeout=1) as ser:
            run_at_test(ser)
        return 0

    return make_voice_call(args.port, args.baud, args.number, args.duration, args.wav)


if __name__ == "__main__":
    raise SystemExit(main())
