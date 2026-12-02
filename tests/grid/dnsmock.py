"""Minimal UDP DNS sidecar for the zero-libc discovery acceptance tests.

Follows the same harness pattern as secondary_server.py: it is the *service
under integration* (a real DNS endpoint), not a simulated dependency.

Modes:
  answer  - replies to A queries with the fixed list DNS_ANSWERS and records
            the last raw query to /tmp/last_query.bin for wire assertions.
  fuzz    - replies with malformed payloads (truncation, absurd ANCOUNT,
            oversized RDLENGTH, garbage) to prove the bounded parser never
            crashes the engine.
"""
import os
import socket
import struct
import sys

PORT = 53


def a_records(ips):
    out = b""
    for ip in ips:
        out += b"\xc0\x0c" + b"\x00\x01\x00\x01" + b"\x00\x00\x00\x3c"
        out += b"\x00\x04" + bytes(int(o) for o in ip.split("."))
    return out


def question_of(data):
    """Echo the question section (labels end at NUL or compression pointer)."""
    end = 12
    while end < len(data):
        length = data[end]
        if length == 0:
            end += 1
            break
        if length & 0xC0:
            end += 2
            break
        end += length + 1
    return data[12:end] + data[end:end + 4]


def main():
    mode = os.environ.get("MOCK_MODE", "answer")
    answers = [ip.strip() for ip in os.environ.get("DNS_ANSWERS", "").split(",") if ip.strip()]

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", PORT))
    print(f"dnsmock up mode={mode} answers={answers}", flush=True)

    fuzz_payloads = [
        b"\x00\x00\x81",                      # truncated header
        b"\x81\x80\x00\x01" + b"\xff\xff" + b"\x00" * 6,  # absurd ANCOUNT
        None,                                  # oversized RDLENGTH (built below)
        bytes(range(64)),                      # garbage
    ]
    fuzz_index = 0

    while True:
        data, addr = sock.recvfrom(4096)
        if mode == "answer":
            with open("/tmp/last_query.bin", "wb") as handle:
                handle.write(data)
            # Runtime answer set: the scale tests overwrite this file live.
            try:
                with open(os.environ.get("DNS_ANSWERS_FILE", "/tmp/answers.txt")) as handle:
                    live = [ip.strip() for ip in handle.read().split(",") if ip.strip()]
                if live:
                    answers = live
            except OSError:
                pass  # keep the boot-time answer list

        if mode == "fuzz":
            index = fuzz_index % len(fuzz_payloads)
            fuzz_index += 1
            if index == 2:
                # Valid header/question plus an RR whose RDLENGTH claims 65KB.
                resp = data[:2] + b"\x81\x80" + b"\x00\x01\x00\x01" + b"\x00" * 6
                resp += question_of(data)
                resp += b"\xc0\x0c" + b"\x00\x01\x00\x01" + b"\x00\x00\x00\x3c"
                resp += b"\xff\xff" + b"junk"
            else:
                resp = fuzz_payloads[index]
        else:
            resp = data[:2] + b"\x81\x80"
            resp += struct.pack(">HHHH", 1, len(answers), 0, 0)
            resp += question_of(data)
            resp += a_records(answers)

        try:
            sock.sendto(resp, addr)
        except OSError as exc:
            print(f"sendto failed: {exc}", file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
