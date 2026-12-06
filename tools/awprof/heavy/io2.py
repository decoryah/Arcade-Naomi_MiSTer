import sys, struct, collections
f = open(sys.argv[1], 'rb')
u = lambda: struct.unpack('<I', f.read(4))[0]
assert u() == 0x31535741
n = u(); f.seek(n, 1)
n = u(); f.seek(n, 1)
n = u(); f.seek(4 * n, 1)
io = collections.Counter(); pcs = collections.Counter(); pc = 0
while True:
    t = f.read(1)
    if not t: break
    if t == b'S':
        d = struct.unpack('<25I', f.read(100)); pc = d[0]
    elif t == b'X': f.seek(8, 1)
    elif t in b'RW':
        a, s, l, h = struct.unpack('<4I', f.read(16))
        p = a & 0x1FFFFFFF
        if (p >> 26) != 3 and not (p < 0x200000):
            io[(t.decode(), a >> 12)] += 1; pcs[(t.decode(), pc)] += 1
    elif t in b'DE':
        a, s = struct.unpack('<2I', f.read(8)); f.seek(s, 1)
    elif t == b'I': f.seek(4, 1)
    elif t == b'U': f.seek(768, 1)
    elif t == b'Q': f.seek(8, 1)
print('by page:', ' '.join('%s %05Xxxx x%d' % (k[0], k[1], v) for k, v in io.most_common(14)))
print('by pc:', ' '.join('%s@%08X x%d' % (k[0], k[1], v) for k, v in pcs.most_common(10)))
