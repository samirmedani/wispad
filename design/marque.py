"""Dessine la marque Wispad : symbole, logotype, signature, icône, couleur d'accentuation.

    python3 design/marque.py <Archivo[wdth,wght].ttf ou .woff2>

Écrit les SVG dans design/, l'icône dans Sources/Wispad/AppIcon.icon et la couleur des contrôles de macOS dans
Assets.xcassets/AccentColor.colorset. Demande fonttools (et brotli pour un .woff2).
Archivo est sous licence OFL : https://fonts.google.com/specimen/Archivo

L'icône du README (docs/images/icon.png) sort de l'app compilée, avec le relief que macOS lui donne :
    iconutil -c iconset <Wispad.app>/Contents/Resources/AppIcon.icns -o icone.iconset   puis icon_128x128@2x.png
"""
import json, math, os, sys

# --- Le trait : la voix entre par la gauche, fine comme un souffle, enfle, puis se redresse en curseur de texte.
# Arcs de cercle et droites, lissés le long du trait pour une courbure continue. Repère : 100 × 100.
def arc(c,r,a0,a1,step=.25):
    n=max(2,int(abs(math.radians(a1-a0))*r/step)); return [(c[0]+r*math.cos(math.radians(a0+(a1-a0)*i/n)),c[1]+r*math.sin(math.radians(a0+(a1-a0)*i/n))) for i in range(n+1)]
def resample(P,step=.25):
    out=[P[0]]; need=step
    for a,b in zip(P,P[1:]):
        L=math.dist(a,b); pos=0
        while L-pos>=need:
            pos+=need; u=pos/L; out.append((a[0]+(b[0]-a[0])*u,a[1]+(b[1]-a[1])*u)); need=step
        need-=L-pos
    if math.dist(out[-1],P[-1])>1e-6: out.append(P[-1])
    return out
def smooth(P,sigma,step=.25):
    r=int(3*sigma/step); K=[math.exp(-.5*(i*step/sigma)**2) for i in range(-r,r+1)]; S=sum(K)
    a0=(P[0][0]-P[1][0],P[0][1]-P[1][1]); a1=(P[-1][0]-P[-2][0],P[-1][1]-P[-2][1])
    E=[(P[0][0]+a0[0]*i,P[0][1]+a0[1]*i) for i in range(r,0,-1)]+P+[(P[-1][0]+a1[0]*i,P[-1][1]+a1[1]*i) for i in range(1,r+1)]
    return [tuple(sum(K[j]*E[i+j][k] for j in range(2*r+1))/S for k in (0,1)) for i in range(len(P))]
def tangent(c1,r1,s1,c2,r2,s2):
    """Droite tangente intérieure à deux cercles : angles de contact (sens de parcours s : +1 horaire à l'écran)."""
    dx,dy=c2[0]-c1[0],c2[1]-c1[1]; d=math.hypot(dx,dy); base=math.atan2(dy,dx)
    off=math.acos((r1+r2)/d)
    a=base-s1*off
    return math.degrees(a),math.degrees(a)+180
def trait(x0=-6,y0=51,c1=(26.5,52),r1=11,c2=(46,50),r2=9.6,c3=(68.6,58.6),r3=12.6,top=21,lead=6,sigma=2.6):
    """silence → creux (c1) → crête (c2) → grand creux (c3) → curseur."""
    # entrée : de la droite horizontale y0 au premier creux
    P=[(x0,y0),(lead,y0)]
    # petite épaule d'entrée : cercle au-dessous de la ligne, tangent à elle
    r0=9; c0=(lead,y0+r0)
    a0,b0=tangent(c0,r0,1,c1,r1,-1)
    P+=arc(c0,r0,-90,a0)
    # creux 1 : parcouru de gauche à droite par le bas (angles décroissants à l'écran)
    a1,b1=tangent(c1,r1,-1,c2,r2,1)
    P+=arc(c1,r1,b0 if b0<=180 else b0-0, a1 if a1<b0 else a1-360)
    a2,b2=tangent(c2,r2,1,c3,r3,-1)
    s=b1 if b1<=0 else b1-360
    while a2<s: a2+=360
    P+=arc(c2,r2,s,a2)
    b2=(b2+360)%360
    P+=arc(c3,r3,b2,0)
    P+=[(c3[0]+r3,top)]
    return smooth(resample(P),sigma)
def outline(P,width,round0=True,round1=True):
    L=[0]
    for a,b in zip(P,P[1:]): L.append(L[-1]+math.dist(a,b))
    T=L[-1]; A=[];B=[]
    for i,p in enumerate(P):
        a=P[max(0,i-1)]; b=P[min(len(P)-1,i+1)]; dx,dy=b[0]-a[0],b[1]-a[1]; m=math.hypot(dx,dy) or 1
        w=width(L[i]/T)/2; A.append((p[0]-dy/m*w,p[1]+dx/m*w)); B.append((p[0]+dy/m*w,p[1]-dx/m*w))
    return A,B,width(0)/2,width(1)/2
def souffle(a,b,p=.95,end=.7):
    # enfle en douceur puis garde son épaisseur : le curseur est droit
    def w(t):
        u=min(1,t/end); u=u*u*(3-2*u)*.45+u*.55
        return a+(b-a)*u**p
    return w

def fit(P, tol=.02):
    """Courbes de Bézier passant par les points (Schneider), pour un tracé court et propre."""
    def sub(a,b): return (a[0]-b[0],a[1]-b[1])
    def add(a,b): return (a[0]+b[0],a[1]+b[1])
    def mul(a,k): return (a[0]*k,a[1]*k)
    def dot(a,b): return a[0]*b[0]+a[1]*b[1]
    def unit(a): n=math.hypot(*a) or 1; return (a[0]/n,a[1]/n)
    def bez(b,t): v=1-t; return tuple(v**3*b[0][k]+3*v*v*t*b[1][k]+3*v*t*t*b[2][k]+t**3*b[3][k] for k in (0,1))
    def gen(p,u,t1,t2):
        C=[[0,0],[0,0]]; X=[0,0]
        for q,t in zip(p,u):
            v=1-t; A=(mul(t1,3*v*v*t),mul(t2,3*v*t*t))
            C[0][0]+=dot(A[0],A[0]); C[0][1]+=dot(A[0],A[1]); C[1][1]+=dot(A[1],A[1])
            tmp=sub(q,add(mul(p[0],v**3+3*v*v*t),mul(p[-1],3*v*t*t+t**3)))
            X[0]+=dot(A[0],tmp); X[1]+=dot(A[1],tmp)
        d=C[0][0]*C[1][1]-C[0][1]**2; L=math.dist(p[0],p[-1])
        a1=(X[0]*C[1][1]-X[1]*C[0][1])/d if abs(d)>1e-12 else L/3; a2=(C[0][0]*X[1]-C[0][1]*X[0])/d if abs(d)>1e-12 else L/3
        if a1<1e-6*L or a2<1e-6*L: a1=a2=L/3
        return [p[0],add(p[0],mul(t1,a1)),add(p[-1],mul(t2,a2)),p[-1]]
    def rec(p,t1,t2):
        if len(p)==2:
            d=math.dist(*p)/3; return [[p[0],add(p[0],mul(t1,d)),add(p[1],mul(t2,d)),p[1]]]
        u=[0]
        for a,b in zip(p,p[1:]): u.append(u[-1]+math.dist(a,b))
        u=[x/u[-1] for x in u]
        for _ in range(12):
            b=gen(p,u,t1,t2); e=[math.dist(bez(b,t),q) for t,q in zip(u,p)]; m=max(range(len(e)),key=e.__getitem__)
            if e[m]<tol: return [b]
            if e[m]>tol*40: break
            nu=[]
            for t,q in zip(u,p):
                v=1-t; d=sub(bez(b,t),q); d1=tuple(3*(v*v*(b[1][k]-b[0][k])+2*v*t*(b[2][k]-b[1][k])+t*t*(b[3][k]-b[2][k])) for k in (0,1))
                d2=tuple(6*(v*(b[2][k]-2*b[1][k]+b[0][k])+t*(b[3][k]-2*b[2][k]+b[1][k])) for k in (0,1))
                den=dot(d1,d1)+dot(d,d2); nu.append(min(1,max(0,t-dot(d,d1)/den if abs(den)>1e-12 else t)))
            u=nu
        m=min(max(m,1),len(p)-2); c=unit(sub(p[m-1],p[m+1]))
        return rec(p[:m+1],t1,c)+rec(p[m:],mul(c,-1),t2)
    return rec(P,unit(sub(P[1],P[0])),unit(sub(P[-2],P[-1])))

G=dict(y0=50,c1=(23,54),r1=8,c2=(41,46),r2=8,c3=(64.2,57.5),r3=13.4,top=20)
W=souffle(2.6,13.2)

def shape(P,width,k=1.0,digits=2):
    A,B,r0,r1=outline(P,width); f=lambda q:f'{q[0]*k:.{digits}f} {q[1]*k:.{digits}f}'
    d='M'+f(A[0])
    for b in fit(A): d+=f'C{f(b[1])} {f(b[2])} {f(b[3])}'
    d+=f'A{r1*k:.{digits}f} {r1*k:.{digits}f} 0 0 0 {f(B[-1])}'
    for b in fit(B[::-1]): d+=f'C{f(b[1])} {f(b[2])} {f(b[3])}'
    return d+f'A{r0*k:.{digits}f} {r0*k:.{digits}f} 0 0 0 {f(A[0])}Z'

def symbol():
    """Le trait de l'icône, sans la partie qui sort du cadre : mêmes épaisseurs, un bout rond."""
    P=trait(**G); n=len(P); i=next(k for k,p in enumerate(P) if p[0]>=7)
    T=n-1
    return P[i:], (lambda t: W((i+t*(n-1-i))/T))

def wordmark(font):
    from fontTools.ttLib import TTFont
    from fontTools.varLib.instancer import instantiateVariableFont
    from fontTools.pens.svgPathPen import SVGPathPen
    from fontTools.pens.transformPen import TransformPen
    x=0; out=[]
    for c,w,d in zip('wispad',(230,330,450,600,760,900),(94,99,105,111,118,125)):
        f=instantiateVariableFont(TTFont(font),{'wght':w,'wdth':d}); gs=f.getGlyphSet(); g=f.getBestCmap()[ord(c)]
        pen=SVGPathPen(gs,ntos=lambda v:f'{v:.1f}'.rstrip('0').rstrip('.')); k=100/f['head'].unitsPerEm
        gs[g].draw(TransformPen(pen,(k,0,0,-k,x,0))); out.append(pen.getCommands()); x+=gs[g].width*k-1.6
    return ''.join(out),x

if __name__=='__main__':
    font=sys.argv[1]; out=os.path.dirname(os.path.abspath(__file__))
    V,N,E,P='#F0381B','#FF4A28','#141211','#F5F6F4'  # vermillon, vermillon de nuit, encre, papier
    S,sw=symbol(); s=shape(S,sw)
    svg=lambda vb,b:f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb}">{b}</svg>\n'
    w=lambda n,t:open(os.path.join(out,n),'w').write(t)
    w('symbole.svg',svg('0 0 84 84',f'<path transform="translate(-.2 -3.5)" fill="{V}" d="{s}"/>'))
    w('symbole-encre.svg',svg('0 0 84 84',f'<path transform="translate(-.2 -3.5)" fill="{E}" d="{s}"/>'))
    m,L=wordmark(font)
    w('logotype.svg',svg(f'0 0 {L:.1f} 104',f'<path transform="translate(0 78)" fill="{E}" d="{m}"/>'))
    for n,a,b in (('signature.svg',V,E),('signature-papier.svg','#FFFFFF','#FFFFFF'),('signature-nuit.svg',N,P)):
        w(n,svg(f'0 0 {102+L:.1f} 104',f'<path transform="translate(-6 -4.6) scale(1.08)" fill="{a}" d="{s}"/><path transform="translate(100 78)" fill="{b}" d="{m}"/>'))
    app=os.path.join(out,'..','Sources','Wispad')
    accent=os.path.join(app,'Assets.xcassets','AccentColor.colorset'); os.makedirs(accent,exist_ok=True)
    tone=lambda c:{"color-space":"srgb","components":{"red":f"0x{c[1:3]}","green":f"0x{c[3:5]}","blue":f"0x{c[5:7]}","alpha":"1.000"}}
    open(accent+'/Contents.json','w').write(json.dumps({
      "colors":[{"idiom":"universal","color":tone(V)},
        {"idiom":"universal","appearances":[{"appearance":"luminosity","value":"dark"}],"color":tone(N)}],
      "info":{"author":"xcode","version":1}},indent=2)+'\n')
    icon=os.path.join(app,'AppIcon.icon'); os.makedirs(icon+'/Assets',exist_ok=True)
    open(icon+'/Assets/trait.svg','w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path fill="#fff" d="{shape(trait(**G),W,10.24)}"/></svg>\n')
    open(icon+'/icon.json','w').write(json.dumps({
      "fill-specializations":[
        {"value":{"linear-gradient":["display-p3:0.98,0.34,0.20,1.00","display-p3:0.86,0.15,0.05,1.00"]}},
        {"appearance":"dark","value":{"linear-gradient":["display-p3:0.17,0.15,0.145,1.00","display-p3:0.06,0.052,0.05,1.00"]}}],
      "groups":[{"layers":[{
          "fill-specializations":[{"value":{"solid":"display-p3:1.00,1.00,1.00,1.00"}},
            {"appearance":"dark","value":{"solid":"display-p3:1.00,0.34,0.20,1.00"}},
            {"appearance":"tinted","value":{"solid":"display-p3:1.00,1.00,1.00,1.00"}}],
          "glass":True,"image-name":"trait.svg","name":"trait"}],
        "lighting":"individual","shadow":{"kind":"neutral","opacity":0.35},"specular":True,
        "translucency":{"enabled":False,"value":0.5}}],
      "supported-platforms":{"squares":["macOS"]}},indent=2)+'\n')
    print('symbole',len(s),'caractères ; logotype',len(m),'largeur',round(L,1))
