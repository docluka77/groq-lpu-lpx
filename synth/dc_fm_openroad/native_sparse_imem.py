"""Single-height ASAP7 legalization for the fixed native IMEM macro grid."""
from pathlib import Path
import sys, json, bisect
from collections import defaultdict

# Two exact geometries. Require an explicit mode to accept the parent.
NX, NY, COUNT, MIN_CELLS = 31660, 5340, 512, 61605
MACRO = ("fakeram7_2048x39", 20330, 166600)

def ck(ok, message):
    if not ok:
        raise ValueError(message)

def geometry(root):
    lines = (root/'rows.tsv').read_text().splitlines()
    rows = {}
    for line in lines:
        x,y,ori,w,h,n,step = line.split()
        ck((int(x),int(w),int(h),int(n),int(step)) == (5400,54,270,NX,54),line)
        ck(ori in ('R0','MX') and int(y) not in rows, line)
        rows[int(y)] = ori
    ck(sorted(rows)==list(range(5400,5400+NY*270,270)), 'row gap')
    fixed, movable = {}, {}
    for line in (root/'cells.tsv').read_text().splitlines():
        key,x,y,ori,w,h,st,lock,typ = line.split()
        x,y,w,h = map(int,(x,y,w,h))
        ck(key not in fixed and key not in movable,line)
        if lock=='1':
            ck((typ,w,h)==MACRO and st=='LOCKED',line)
            fixed[key]=(x,y,w,h,ori,typ)
        else:
            ck(typ.endswith('_ASAP7_75t_R') and h==270 and w%54==0 and w>0,line)
            movable[key]=(x,y,w,h,ori,typ)
    ck(len(fixed)==COUNT and len(movable)>=MIN_CELLS,'incomplete')
    return rows,fixed,movable

def legalize(root,dest):
    rows,fixed,cells=geometry(root)
    # Keep one full site and one whole placement row clear of macro edges.
    free=[[(0,NX)] for _ in rows]
    for x,y,w,h,ori,typ in fixed.values():
        lo=(x-5400)//54-1
        hi=(x+w-5400+53)//54+1
        for row in range((y-5400)//270-1,(y+h-5400+269)//270+1):
            spaces=free[row]
            i=bisect.bisect_right(spaces,(lo,NX+1))-1
            a,b=spaces[i]
            ck(a<lo<hi<b,'macro clearance')
            spaces[i:i+1]=[(a,lo),(hi,b)]
    def closest(x,y,width):
        best=None
        r=max(0,min((NY-1),(y-5400+135)//270))
        target=(x-5400+27)//54
        for gap in range(len(free)):
            if best and gap*270-135>best[0] and 5400<=y<=5400+(NY-1)*270:
                break
            for j in ([r] if gap==0 else (r-gap,r+gap)):
                if not 0<=j<len(free):continue
                dy=abs(5400+270*j-y)
                if best and dy>best[0]: continue
                spaces=free[j]
                right=bisect.bisect_right(spaces,(target,NX+1))
                for start,step in ((right-1,-1),(right,1)):
                    i=start
                    while 0<=i<len(spaces):
                        a,b=spaces[i]
                        if b-a>=width:
                            pos=max(a,min(target,b-width))
                            cost=dy+abs(x-5400-pos*54)
                            if not best or cost<best[0]:
                                best=(cost,j,i,pos)
                            break
                        i+=step
            if best and (y<5400 or y>5400+(NY-1)*270) and gap*270>best[0]:break
        ck(best is not None,'no legal site')
        cost,j,i,p=best
        a,b=free[j][i]
        free[j][i:i+1]=([(a,p)] if a<p else [])+([(p+width,b)] if p+width<b else [])
        return 5400+54*p,5400+270*j,cost
    moves=[]
    def order(key):
        x,y,w,h,ori,_=cells[key]
        # Preserve already legal cells when inserting CTS buffers.
        return (not ((x-5400)%54==0 and rows.get(y)==ori),-w,y,x,key)
    with (dest/'place.tsv').open('x') as file:
        for key in sorted(cells,key=order):
            x,y,w,h,ori,typ=cells[key]
            nx,ny,cost=closest(x,y,w//54)
            print(key,nx,ny,rows[ny],typ,file=file)
            moves.append(cost)
    print(json.dumps(dict(instances=len(moves),moved=sum(v!=0 for v in moves),
        mean_manhattan_dbu=sum(moves)/len(moves),max_manhattan_dbu=max(moves))))

def verify(base,result):
    # Independent overlap sweep on actual OpenDB geometry. No allocator state.
    rows,mac,cells=geometry(base)
    rr,mm,cc=geometry(result)
    ck(rows==rr and mac==mm and cells.keys()==cc.keys(),'design drift')
    occupied=defaultdict(list)
    for k,(x,y,w,h,o,t) in mm.items():
        ck(x>=5400 and x+w<=5400+NX*54 and y>=5400 and y+h<=5400+NY*270,k)
        for j in range((y-5400)//270,(y+h-5401)//270+1):
            occupied[5400+270*j].append((x,x+w,k))
    for k,(x,y,w,h,o,t) in cc.items():
        ck((w,h,t)==(cells[k][2],cells[k][3],cells[k][5]),k)
        ck(rows.get(y)==o and (x-5400)%54==0 and x>=5400 and x+w<=5400+NX*54,k)
        occupied[y].append((x,x+w,k))
    for y,items in occupied.items():
        items.sort()
        for left,right in zip(items,items[1:]):
            if left[1]>right[0]:
                raise ValueError((y,left,right))
    print('IMEM_GEOMETRY_OK',len(rows),len(mm),len(cc))

if __name__=='__main__':
    args=sys.argv[1:]
    if args[:1] in (['--slot-parent'], ['--prefetch-parent']):
        NX, NY, COUNT, MIN_CELLS = 34800, 6560, 8, 18000
        if args[0] == '--prefetch-parent':
            MIN_CELLS = 6589  # mapped logic before tie repair and buffering
        MACRO = ("groq_native_slot", 891000, 389880)
        args=args[1:]
    cmd,src,out=args
    {'place':legalize,'verify':verify}[cmd](Path(src),Path(out))
