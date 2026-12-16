import subprocess,bisect,collections,sys
syms=[]
for l in subprocess.run(['llvm-nm','-n','--defined-only','cube.elf'],capture_output=True,text=True).stdout.splitlines():
    f=l.split()
    if len(f)==3 and f[1] in 'tTwW': syms.append((int(f[0],16),f[2]))
syms.sort(); addrs=[a for a,_ in syms]
c=collections.Counter(); tot=0
for l in open('pcsamples.txt'):
    pc,n=l.split(); pc=int(pc,16); n=int(n); tot+=n
    i=bisect.bisect_right(addrs,pc)-1; c[syms[i][1] if i>=0 else '?']+=n
for k,n in c.most_common(int(sys.argv[1]) if len(sys.argv)>1 else 16): print(f"{100*n/tot:5.1f}% {k[:100]}")
