import sys
W,H=338,240
for fn in sys.argv[1:]:
    d=open(fn,'rb').read(); out=[]
    for r in range(12):
        y=144+8*r+4; v=0
        for c in range(32):
            x=int((c+0.5)*270.4/32)
            p=d[(y*W+x)*3:(y*W+x)*3+3]
            v=(v<<1)|(1 if p[1]>150 and p[0]<120 else 0)
        out.append('%08X'%v)
    print(' '.join(out))
