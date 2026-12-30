"""Build a 7.1 E-AC-3 elementary stream from FFmpeg's 5.1 and stereo output.

FFmpeg has no encoder for E-AC-3 dependent substreams. A 7.1 E-AC-3 access
unit is an independent 5.1 frame followed by a dependent frame whose channel
map adds the rear pair (Lrs/Rrs). This turns each stereo frame into such a
dependent frame: strmtyp=1, chanmape=1, chanmap=Lrs/Rrs, the fields that
exist only in independent frames removed (the 5*nfchans-bit converter
exponent strategies in audfrm and the per-block convsnroffste flag; their
positions come from an instrumented FFmpeg 6.1.7 decoder), padding, and a recomputed
CRC so err_detect=crccheck decoders accept it.

usage: make_eac3_71.py indep.eac3 dep.eac3 decoder-positions.txt out.eac3
"""
import sys


def frames(data):
    out, i = [], 0
    while i + 4 <= len(data):
        assert data[i] == 0x0B and data[i + 1] == 0x77, i
        words = ((data[i + 2] & 0x07) << 8) | data[i + 3]
        size = (words + 1) * 2
        out.append(data[i:i + size])
        i += size
    return out


def bits(frame):
    return ''.join(f'{b:08b}' for b in frame)


def crc16(data):
    crc = 0
    for byte in data:
        crc ^= byte << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x8005) if crc & 0x8000 else (crc << 1)
            crc &= 0xFFFF
    return crc


LRS_RRS = 1 << (15 - 6)  # chanmap bit 6 (MSB first): Lrs/Rrs pair


def dependent(stereo, convsnr, convexp):
    b = bits(stereo)
    removed = 0
    for position in sorted(convsnr, reverse=True):
        assert b[position] == '0', 'converter SNR offset must be absent'
        b = b[:position] + b[position + 1:]
        removed += 1
    start, length = convexp
    b = b[:start] + b[start + length:]
    b = b + '0' * (removed + length)
    assert b[16:18] == '00' and int(b[36:39], 2) == 2, 'expects an independent 2/0 frame'
    # syncword 16, strmtyp 2, substreamid 3, frmsiz 11, fscod 2, numblkscod 2,
    # acmod 3, lfeon 1, bsid 5, dialnorm 5, compre 1 [compr 8]
    pos = 16 + 2 + 3 + 11 + 2 + 2 + 3 + 1 + 5 + 5
    compre = b[pos] == '1'
    pos += 1 + (8 if compre else 0)
    assert b[pos] == '0', 'mixing metadata would change meaning for a dependent frame'
    payload = b[:pos] + '1' + f'{LRS_RRS:016b}' + b[pos:len(b) - 17]  # drop crcrsv + crc2
    new_size = len(stereo) + 4  # 17 inserted bits fit in two extra words
    total_bits = new_size * 8
    payload = payload + '0' * (total_bits - 16 - len(payload))
    words = new_size // 2 - 1
    payload = payload[:16] + '01' + payload[18:21] + f'{words:011b}' + payload[32:]
    body = bytes(int(payload[i:i + 8], 2) for i in range(0, len(payload), 8))
    crc = crc16(body[2:])
    out = body + bytes([crc >> 8, crc & 0xFF])
    assert len(out) == new_size and crc16(out[2:]) == 0
    return out


def main():
    indep = frames(open(sys.argv[1], 'rb').read())
    dep = frames(open(sys.argv[2], 'rb').read())
    convsnr = sorted({int(line.split()[2]) for line in open(sys.argv[3]) if line.startswith('CONVSNR')})
    convexp = {tuple(int(v) for v in line.split()[1:3]) for line in open(sys.argv[3]) if line.startswith('CONVEXP')}
    assert len(convexp) == 1
    convexp = convexp.pop()
    assert len(convsnr) == 6 and len({frame[4:] for frame in dep}) == 1, 'positions apply to identical silent frames only'
    count = min(len(indep), len(dep))
    with open(sys.argv[4], 'wb') as out:
        for a, b in zip(indep[:count], dep[:count]):
            out.write(a)
            out.write(dependent(b, convsnr, convexp))
    print(f'{count} access units')


main()
