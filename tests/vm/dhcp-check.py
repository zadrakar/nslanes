#!/usr/bin/python3 -I
"""dhcp-check.py PCAP FIRST NAME – what DHCP clients sent in a qemu filter-dump from the first packet of the
address FIRST on (the first tunnel on the port; what the system's network manager sent before does not count):
the options of their messages, and whether one carried the host name NAME (12), a vendor class (60) or a
client identifier (61). nslanes' dhcpcd must send none of them."""
import struct
import sys

path, first, name = sys.argv[1], bytes(int(b) for b in sys.argv[2].split('.')), sys.argv[3].encode()
data = open(path, 'rb').read()
off, msgs, seen, bad, started = 24, 0, set(), [], False
while off + 16 <= len(data):
    incl = struct.unpack('<I', data[off + 8:off + 12])[0]
    pkt = data[off + 16:off + 16 + incl]
    off += 16 + incl
    if len(pkt) < 42 or pkt[12:14] != b'\x08\x00':
        continue
    started = started or pkt[26:30] == first
    if not started or pkt[23] != 17:
        continue
    ihl = (pkt[14] & 15) * 4
    udp = 14 + ihl
    if struct.unpack('>HH', pkt[udp:udp + 4]) != (68, 67):
        continue
    dhcp = pkt[udp + 8:]
    if len(dhcp) < 240 or dhcp[236:240] != b'\x63\x82\x53\x63':
        continue
    msgs += 1
    i = 240
    while i < len(dhcp) and dhcp[i] != 255:
        if dhcp[i] == 0:
            i += 1
            continue
        code, length = dhcp[i], dhcp[i + 1]
        seen.add(code)
        if code in (12, 60, 61) or name in dhcp[i + 2:i + 2 + length]:
            bad.append(code)
        i += 2 + length
print(f'{msgs} DHCP messages from clients, options {sorted(seen)}; '
      + (f'NOT EXPECTED: options {sorted(set(bad))}' if bad else 'no host name, vendor class or client identifier'))
