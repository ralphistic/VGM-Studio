"""Generate a tiny original two-preset bank. No copyrighted tracks or samples."""
import math
import pathlib
import struct
import sys


def chunk(code, payload):
    return code + struct.pack("<I", len(payload)) + payload + bytes(len(payload) % 2)


def name(value):
    return value.encode("ascii").ljust(20, b"\0")


def phdr(label, program, index):
    return name(label) + struct.pack("<HHHIII", program, 0, index, 0, 0, 0)


def shdr(label, start, end, first, last):
    return name(label) + struct.pack("<IIIIIBbHH", start, end, first, last, 32000, 60, 0, 0, 1)


samples, headers = [], []
for label, cycles in [("Low sine", 32), ("High sine", 64)]:
    start = len(samples)
    wave = [round(math.sin(2 * math.pi * cycles * i / 4096) * 12000) for i in range(4096)]
    samples.extend(wave)
    headers.append(shdr(label, start, start + len(wave), start + 128, start + 3968))
    samples.extend([0] * 46)
end = len(samples)
headers.append(shdr("EOS", end, end, end, end))

info = chunk(b"LIST", b"INFO" + chunk(b"ifil", struct.pack("<HH", 2, 1))
             + chunk(b"isng", b"EMU8000\0") + chunk(b"INAM", b"VGM Studio test\0"))
sdta = chunk(b"LIST", b"sdta" + chunk(b"smpl", struct.pack("<" + "h" * len(samples), *samples)))
words = lambda *items: struct.pack("<" + "H" * len(items), *items)
pdta = chunk(b"LIST", b"pdta"
             + chunk(b"phdr", phdr("Low sine", 0, 0) + phdr("High sine", 1, 1) + phdr("EOP", 0, 2))
             + chunk(b"pbag", words(0, 0, 1, 0, 2, 0))
             + chunk(b"pmod", bytes(10))
             + chunk(b"pgen", words(41, 0, 41, 1, 0, 0))
             + chunk(b"inst", name("Low") + words(0) + name("High") + words(1) + name("EOI") + words(2))
             + chunk(b"ibag", words(0, 0, 2, 0, 4, 0))
             + chunk(b"imod", bytes(10))
             + chunk(b"igen", words(54, 1, 53, 0, 54, 1, 53, 1, 0, 0))
             + chunk(b"shdr", b"".join(headers)))
pathlib.Path(sys.argv[1]).write_bytes(chunk(b"RIFF", b"sfbk" + info + sdta + pdta))
