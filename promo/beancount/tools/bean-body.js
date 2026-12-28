// ---- times, on a 100 bpm grid: one beat is .6 s
const B_=.6,T={ask:.3,type:2.4,yes:5.4,wipe:6.6,phone:7.2,top:7.8,rows:9.6,ok:11.4,
 lib:13.2,lift:14.1,ltap:15.0,tree:15.3,tri:16.8,
 wr:21.0,off:21.6,tap1:22.8,err:23.1,fix:25.2,tap2:26.1,conf:26.4,tap3:28.2,done:28.5,
 bql:30.0,q:30.6,run:32.4,res:32.7,chart:34.2,
 file:36.0,open:36.6,term:37.2,c1:37.8,c2:39.0,wall:41.4,eat:42.3,end:42.6};
const DUR=window.DUR=46.2;window.T=T;
/*PHONE*/
const A=$('#A'),B=$('#B'),E=$('#E'),big=$('#big');[A,B].forEach((e,i)=>e.style.cssText=`left:0;top:0;width:${W}px;height:${H}px;overflow:hidden;z-index:${i+1}`);
E.style.cssText=`left:0;top:0;width:${W}px;height:${H}px;z-index:97`;big.setAttribute('width',W);big.setAttribute('height',H);big.style.zIndex=96;
const stage=()=>el(B,`left:0;top:0;width:${W}px;height:${H}px`);
const GREEN='#0f7f4a',RED='#c0272d';
const mono=(p,css,html)=>el(p,css,html,'mono');
const cw=s=>[...s].reduce((a,c)=>a+(c.charCodeAt(0)>255?1:.6),0);
const mask=el(B,`left:0;top:0;width:${W}px;z-index:70`);
const setMask=(h,o=1)=>{mask.style.height=h+40+'px';mask.style.background=`linear-gradient(#fafafa ${h/(h+40)*100}%,#fafafa00)`;vis(mask,o)};

// ---- 1: one entry, typed
const ENT=[[['d','2026-12-28'],['',' * '],['p','"餐厅"'],['',' '],['n','"和小周吃饭，我先付"']],
 [['','  '],['a0','Expenses:Social:Treat'],['','  '],['m0','248.81 CNY']],[['','  '],['a1','Assets:Receivable:Friends'],['','  '],['m1','248.81 CNY']],[['','  '],['a2','Liabilities:CN:CreditCard:CMB'],['','  '],['m2','-497.62 CNY']]];
const toks=[];ENT.forEach((l,r)=>{let x=0;for(const[id,s]of l){toks.push({id,s,r,x,w:cw(s)});x+=cw(s)}});
const nCh=ENT.flat().reduce((a,[,s])=>a+s.length,0);
const src1=toks.map(t=>{t.e=mono(E,'left:0;top:0;transform-origin:0 0;z-index:60',t.s);return t});
const cur=el(E,'left:0;top:0;background:#fafafa;z-index:59');
const q1=cap('换个 App，|账还带得走吗？',{y:V?CY-170:CY-110,s:V?126:150,c:'#fff'}),q2=cap('能，|因为它是 Beancount',{y:V?430:210,s:V?112:120,c:'#fff'});
const BLK0=V?{x:CX-13.2*37,y:860,f:37,l:74}:{x:CX-13.2*56,y:470,f:56,l:100},BLK1=V?{x:90,y:572,f:34,l:56}:{x:110,y:470,f:32,l:58};
const blkAt=p=>({x:L(BLK0.x,BLK1.x,p),y:L(BLK0.y,BLK1.y,p),f:L(BLK0.f,BLK1.f,p),l:L(BLK0.l,BLK1.l,p)});
const typed=t=>{const g=clamp((t-T.type)/2.55);return Math.floor(g*nCh+.0001)};
const card=el(E,'background:#fff;border-radius:34px;box-shadow:0 0 0 1.5px rgba(17,17,19,.07),0 24px 70px rgba(17,17,19,.10);z-index:50'),cardN=mono(E,'color:#8a8a90;z-index:61;font-size:'+(V?26:24)+'px','transactions/2026/12.bean');
const flood=el(E,'background:#fafafa;z-index:1');
const FLY={d:T.top,p:T.top+.15,n:T.top+.3,a2:T.rows,m2:T.rows+.15,a1:T.rows+.3,m1:T.rows+.45,a0:T.rows+.6,m0:T.rows+.75};

// ---- 2: the same entry, in the app
const s2=stage(),P2=new Phone(s2,['b-tall']);P2.im['b-tall'].style.height='3250px';
const hd=el(P2.s,'left:0;top:0;width:1320px;height:350px;overflow:hidden;z-index:8','<img src="stills/b-tx.png">'),tb=el(P2.s,'left:0;top:2560px;width:1320px;height:308px;overflow:hidden;z-index:8','<img src="stills/b-tx.png" style="top:-2560px">'),tg=el(P2.s,'left:0;top:2440px;width:1320px;height:120px;background:linear-gradient(#fafafa00,#fafafa);z-index:8');
const C='#f0f0f1',cv=(p,x,y,w,h,c)=>p.cover(x,y,w,h,c);
const c2={d:cv(P2,100,505,240,44,C),amt:cv(P2,400,620,520,88,C),p:cv(P2,560,722,200,60,C),n:cv(P2,440,785,440,50,C)};
const RY=[2282,2417,2549],AY=[2254,2389,2521];
const cN=RY.map(y=>P2.cover(50,y-78,600,52)),cP=RY.map(y=>P2.cover(50,y-24,800,46)),cM=AY.map(y=>P2.cover(860,y-34,350,68)),cB=P2.cover(1060,2125,210,62);
const okP=P2.piece('b-tall',[1060,2116,214,80],40,'#fafafa');okP.e.querySelector('img').style.height='3250px';
// where each flying token ends: [x, y centre, size, colour, final text, anchor]
const LAND={d:[108,527,31,'#6b6b71','2026-12-28',0],p:[660,752,41,'#0b0b0c','餐厅',.5],n:[660,809,31,'#6b6b71','和小周吃饭，我先付',.5]};
RY.forEach((y,i)=>{LAND['a'+i]=[60,y,33.6,'#6b6b71',toks.find(t=>t.id==='a'+i).s,0];LAND['m'+i]=[1193,AY[i],42,'#0b0b0c',['¥248.81','¥248.81','−¥497.62'][i],1]});
const fl={};for(const id in LAND)fl[id]=[mono(E,'left:0;top:0;transform-origin:0 0;z-index:75',toks.find(t=>t.id===id).s),el(E,'left:0;top:0;transform-origin:0 0;z-index:75;font-weight:500;'+(/[da]/.test(id[0])?'font-family:Mono;font-weight:400':''),LAND[id][4],'t')];
const h2=cap('每一笔，|都是纯文本');

function scene12(t){
 const on=t<T.wipe+.7;vis(A,on?1:0);A.style.background=t>=T.wipe+.3?'#fafafa':'#111113';
 const bm=m(t,T.wipe,.8),b=blkAt(bm),n=typed(t);let seen=0,cx=b.x,cy=b.y;const show=t<T.lib;
 for(const k_ of src1){const c=Math.max(0,Math.min(k_.s.length,n-seen));if(n>=seen&&(c>0||n===seen)){cx=b.x+(k_.x+cw(k_.s.slice(0,c)))*b.f;cy=b.y+k_.r*b.l}seen+=k_.s.length;
  const f=FLY[k_.id],sent=f?fade(t,f,.15):0;k_.e.textContent=k_.s.slice(0,c);k_.e.style.fontSize='100px';k_.e.style.transform=`translate(${b.x+k_.x*b.f}px,${b.y+k_.r*b.l-b.f/2}px) scale(${b.f/100})`;
  const dark=t>=T.wipe+.32,col=t>=T.wipe&&!dark?'#efefef':dark?'#0b0b0c':/^[am]/.test(k_.id)?'#e8e8e6':'#fff';k_.e.style.color=col;const inv=t>=T.wipe&&t<T.wipe+.32;k_.e.style.mixBlendMode=inv?'difference':'';const hot=0;k_.e.style.color=hot>.05?GREEN:col;
  vis(k_.e,c&&show?(1-acc((t-T.lib+.35)/.35))*(f&&t>=f?.15+.85*fade(t,f+.55,.25):1):0)}
 // the cursor, then the cursor becomes the page
 const w0=b.f*.6,h0=b.f*1.2,g=acc((t-T.wipe)/.3);
 const blink=t<T.type||n>=nCh?(Math.floor((t-T.type)/.3)%2===0):true;
 if(t<T.type-.25)vis(cur,0);else if(t<T.wipe+.32){rect(cur,LL([cx+4,cy-h0/2,w0,h0,4],[-20,-20,W+40,H+40,0],g));vis(cur,g>0||blink?1:0)}else vis(cur,0);
 cur.style.zIndex=g>0?2:59;vis(flood,0);
 const co=k(t,T.wipe+.45,.5),ex=acc((t-T.lib+.35)/.35);
 rect(card,V?[56,484,968,298,34]:[70,382,925,326,34]);vis(card,t<T.lib?co*(1-ex):0);tf(cardN,V?90:110,V?510:414);vis(cardN,t<T.lib?co*(1-ex):0);
 // phone
 const on2=t>=T.phone-.35&&t<T.lib+.1;vis(s2,on2?1:0);
 const r=k(t,T.phone-.3,.9),u=m(t,T.rows-.75,.9);
 const g0=V?[CX,820,900]:[1470,206,760],g1=V?[CX,-60,900]:[1470,-490,760];let G=LL(g0,g1,u);G[1]+=(1-r)*(H-200)-ex*H*1.3;
 P2.put(...G,20);P2.show(t,[[0,'b-tall']]);const sc=380*u,im=P2.im['b-tall'];im.style.transform=P2.ov.style.transform=`translateY(${-sc}px)`;
 for(const id in LAND){const f=FLY[id],p=m(t,f,.6),L_=LAND[id],tk=toks.find(q=>q.id===id),[lx,ly,ls]=P2.at(L_[0],L_[1]-sc);const x0=b.x+tk.x*b.f,y0=b.y+tk.r*b.l,s1=L_[2]*ls,w1=cwPx(fl[id][1],L_[2])*ls,w0=tk.w*b.f;
  const xe=lx-w1*L_[5],x=L(x0,xe,p),y=L(y0,ly,p)-bump(p,0,1)*50,wd=L(w0,w1,p),mix=clamp((p-.45)/.2);
  const go=t>=f&&t<T.lib-.3;const land=fade(t,f+.58,.1);
  const[a_,b_]=fl[id];a_.style.fontSize='100px';b_.style.fontSize='100px';const sa=wd/(tk.w*100),sb=wd/(cwPx(b_,L_[2])/L_[2]*100);
  a_.style.transform=`translate(${x}px,${y-50*sa}px) scale(${sa})`;b_.style.transform=`translate(${x}px,${y-50*sb}px) scale(${sb})`;a_.style.color=GREEN;b_.style.color=p>.8?L_[3]:GREEN;
  vis(a_,go&&p<1?1-mix:0);vis(b_,go&&land<1?Math.min(mix,1)*(1-land):0)}
 const hid=(e,at)=>vis(e,t<at?1:0);hid(c2.d,FLY.d+.56);hid(c2.p,FLY.p+.56);hid(c2.n,FLY.n+.56);vis(c2.amt,1-fade(t,FLY.p+.6,.3));
 [0,1,2].forEach(i=>{vis(cN[i],1-fade(t,FLY['a'+i]+.55,.25));hid(cP[i],FLY['a'+i]+.56);hid(cM[i],FLY['m'+i]+.56)});hid(cB,T.ok);
 const ot=P2.at(1167,2156-sc),q=k(t,T.ok,.45)*(1-m(t,T.lib-.75,.35));P2.lift(okP,t>=T.ok&&t<T.lib-.35?Math.max(q,.001):0,V?[CX,1010-0,2.6]:[1480,L(560,560,q),2.1],41);
 // the lift starts from the scrolled place
 if(t>=T.ok&&t<T.lib-.35){const[X,Y,s]=[ot[0]-107*ot[2],ot[1]-40*ot[2],ot[2]],S1=V?2.6:2.1,TX=V?CX-107*S1:1470-107*S1,TY=V?1560:830,uu=L(s,S1,q),x=L(X,TX,q),y=L(Y,TY,q);okP.e.style.transform=`translate(${x}px,${y}px) scale(${uu})`;rect(okP.sh,[x,y,214*uu,80*uu,40*uu])}
}
const _w={};const cwPx=(e,size)=>{const k_=e.textContent+e.style.fontFamily;if(!_w[k_]){const o=e.style.fontSize;e.style.fontSize='100px';_w[k_]=e.offsetWidth;e.style.fontSize=o}return _w[k_]*size/100};

// ---- 3: a folder of .bean files becomes three screens
const s3=stage(),PL=new Phone(s3,['b-lib']),row3=PL.piece('b-lib',[36,1262,1248,157],50,'#fafafa');
const h3=cap('已有账本，|直接打开');
const TREE=['main.bean','accounts.bean','prices.bean','budgets.bean',...Array.from({length:V?8:8},(_,i)=>`transactions/2026/${String(i+5).padStart(2,'0')}.bean`)];
const TRI=[['accounts.bean','b-ac'],['prices.bean','b-inv'],['budgets.bean','b-bud']];
const tri=TRI.map(([,n])=>new Phone(s3,[n]));
const trC=[tri[0].cover(50,735,1205,425),tri[1].cover(50,676,1220,486)];
const BARS=[[108,640,836,'#0b0b0c'],[108,1146,484,RED],[724,1146,474],[108,1574,470],[724,1574,400]].map(b=>({b,e:tri[2].cover(b[0],b[1],b[2],20,'#d3d3d6')}));
const tr=TREE.map(n=>mono(s3,'left:0;top:0;transform-origin:0 0;z-index:60;font-size:100px;color:#0b0b0c',n));
const TF=V?46:38,TL=V?84:62;
function scene3(t){const on=t>=T.lib-.35&&t<T.wr+.1;vis(s3,on?1:0);if(!on)return;
 const r=k(t,T.lib-.3,.8),a=m(t,T.tree,.7),gone=acc((t-T.wr+.4)/.4);
 PL.put(CX,(V?500:206)+(1-r)*(H-300)-acc((t-T.tree+.05)/.45)*H*1.6,V?860:760,20);PL.show(t,[[0,'b-lib']]);vis(PL.e,t<T.tree+.5?1:0);
 const pr=1-.05*bump(t,T.ltap-.16,.3),q=k(t,T.lift,.55),qo=m(t,T.tree,.4);PL.lift(row3,t<T.tree+.35?q:0,V?[CX,980+(1-pr)*60,.8*pr]:[CX,470+(1-pr)*60,1.02*pr],41,1-fade(t,T.tree+.05,.25));
 // file names stream out of the row, then three of them take a screen each
 const cy0=V?1040:560;
 tr.forEach((e,i)=>{const p=k(t,T.tree+i*.055,.5),j=TRI.findIndex(x=>x[0]===TREE[i]),q=j<0?0:m(t,T.tri-.2+j*.1,.65),off=j<0?acc((t-T.tri+.3)/.3):0;
  const x0=CX-(V?300:240),y0=(V?600:282)+i*TL;const g=triG(t,j<0?0:j),s1=(V?48:38)/100;
  const w=cw(TREE[i])*TF;let x=L(L(CX-w/2,x0,p),j<0?x0:g[0]-cw(TREE[i])*s1*100/2,q),y=L(L(cy0,y0,p),j<0?y0:g[1]-(V?52:46),q),s=L(TF/100,s1,q);
  x+=off*0;tf(e,x,y-s*50-gone*H*1.2-off*60,s);vis(e,t<T.tree?0:fade(p,0,.3)*(1-off));e.style.fontWeight=j>=0&&q>.5?500:400;e.style.color=j<0&&t>T.tree?'#6b6b71':'#0b0b0c'});
 tri.forEach((p,i)=>{const g=triG(t,i),r=k(t,T.tri+i*.12,.85);p.put(g[0],g[1]+(1-r)*H-gone*H*1.6,g[2],20);p.show(t,[[0,TRI[i][1]]])});
 const st=i=>T.tri+.45+i*(V?1.2:.18);
 trC.forEach((c,i)=>{const p=m(t,st(i),1.3),[x,w]=i?[50,1220]:[50,1205];c.style.left=x+w*p+'px';c.style.width=w*(1-p)+'px';vis(c,p<1?1:0)});
 BARS.forEach((o,i)=>{const p=k(t,st(2)+i*.1,.9),[x,,w]=o.b;o.e.style.left=x+w*p+'px';o.e.style.width=w*(1-p)+'px';vis(o.e,p<1?1:0)})}
function triG(t,i){if(!V)return[[400,320,500],[960,320,500],[1520,320,500]][i];const pan=m(t,T.tri+1.15,.7)+m(t,T.tri+2.4,.7);return[CX+(i-pan)*900,590,800]}

// ---- 4: written only when it adds up
const s4=stage(),PW=new Phone(s4,['b-post-off','b-post-err','b-post-ok','b-conf2','b-done0','b-done']),h4=cap('写进去之前，|先过校验');
const bk=[20,1010,1280,520],pOff=PW.piece('b-post-off',bk,44,'#fafafa'),pOk=PW.piece('b-post-ok',bk,44,'#fafafa'),pErr=PW.piece('b-post-err',[106,2316,1108,226],110,'#fafafa'),pCf=PW.piece('b-conf2',[34,1850,1252,585],60,'#fafafa'),pDn=PW.piece('b-done',[14,1316,1292,170],44,'#fafafa');
const scr4=[[0,'b-post-off'],[T.err,'b-post-err','f'],[T.fix,'b-post-ok','f'],[T.conf,'b-conf2','f'],[T.done,'b-done0','f'],[T.done+.65,'b-done','f']];
const dot=el(s4,'width:70px;height:70px;border-radius:50%;background:rgba(17,17,19,.28);z-index:48');
function scene4(t){const on=t>=T.wr-.35&&t<T.bql+.1;vis(s4,on?1:0);if(!on)return;
 const r=k(t,T.wr-.3,.85),gone=acc((t-T.bql+.4)/.4),up=(1-r)*H-gone*H*1.5;
 PW.put(...(V?[CX,470+up,650]:[430,206+up,385]),20);PW.show(t,scr4);
 const X=V?CX:1270,s=V?.78:.89,Y=V?[700,1240]:[300,820],fl_=-gone*H*1.5;
 const o=k(t,T.off,.6),x=m(t,T.conf-.05,.35);
 const sh=t>=T.err&&t<T.err+.45?Math.sin((t-T.err)*42)*14*(1-(t-T.err)/.45):0;
 PW.lift(pOff,t<T.fix+.2?o:0,[X+sh,Y[0],s],41);PW.lift(pOk,t>=T.fix&&t<T.conf+.35?1-x:0,[X,Y[0],s],42,fade(t,T.fix,.2));
 PW.lift(pErr,t<T.fix+.2?k(t,T.err,.5)*(1-m(t,T.fix-.15,.3)):0,[X,Y[1],V?.88:.95],45);
 const cf=k(t,T.conf+.2,.6)*(1-m(t,T.tap3+.12,.35));PW.lift(pCf,t<T.done+.3?cf:0,[X,V?760:330,s*1.01],43);
 PW.lift(pDn,k(t,T.done+.35,.5),[X,(V?1000:520)+fl_,s],44);
 let d=0;for(const[at,y]of[[T.tap1,2670],[T.tap2,2670],[T.tap3,2540]]){const b=bump(t,at-.25,.5);if(b>0){const[a,c]=PW.at(660,y);tf(dot,a-35,c-35,(V?1.3:.9)*(1.25-.35*b));d=b}}vis(dot,d)}

// ---- 5: ask it in BQL
const s5=stage(),PQ=new Phone(s5,['b-bql-q','b-bql-r','b-bql-t','b-bql-c']),h5=cap('想查什么，|写一句 BQL');
const QL=['SELECT month, sum(value) AS total','FROM postings',"WHERE account LIKE 'Expenses:Food:%'","  AND date >= '2026-07-01'",'GROUP BY month','ORDER BY month'];
const qc=QL.map((s,i)=>PQ.cover(100,638+i*39.3,1100,41,C)),caret=PQ.cover(0,0,4,38,'#0b0b0c'),qn=QL.reduce((a,s)=>a+s.length,0);
const rc=Array.from({length:6},(_,i)=>PQ.cover(62,997+i*126,1196,126,'#f1f1f1')),BX=[207,402,596,784,976,1164],BT_=[396,342,369,397,402,417].map(y=>y*3.1884),bc=BX.map(x=>PQ.cover(x-24,940,48,718,C));
const bars=BX.map(()=>el(s5,'left:0;top:0;background:#0b0b0c;z-index:44')),rbtn=PQ.piece('b-bql-q',[928,412,286,124],62,'#0b0b0c'),covR=PQ.cover(920,404,302,140,C);
function scene5(t){const on=t>=T.bql-.35&&t<T.file+.1;vis(s5,on?1:0);if(!on)return;
 const r=k(t,T.bql-.3,.85),z=m(t,T.res,.6),gone=acc((t-T.file+.4)/.4);
 const zq=m(t,T.q-.25,.8);let G=LL(V?[CX,480,1010]:[CX,206,1080],V?[720,380,1540]:[CX,-150,1560],zq);G=LL(G,V?[CX,293,1180]:[CX,-250,960],z);G[1]+=(1-r)*H-gone*H*1.7;PQ.put(...G,20);
 PQ.show(t,[[0,'b-bql-q'],[T.res,'b-bql-t','u'],[T.chart,'b-bql-c']]);
 const n=Math.floor(clamp((t-T.q)/1.6)*qn);let s=0,cx=111,cy=653;QL.forEach((l,i)=>{const c=Math.max(0,Math.min(l.length,n-s));if(n>=s){cx=111+c*20.28;cy=653+i*39.3}s+=l.length;const x=111+c*20.28;qc[i].style.left=(c?x:100)+'px';qc[i].style.width=1210-(c?x:100)+'px';vis(qc[i],t<T.res+.4&&c<l.length?1:0)});
 caret.style.left=cx+'px';caret.style.top=cy-19+'px';vis(caret,t<T.res&&n<qn?1:0);
 const pr=1-.07*bump(t,T.run-.16,.3);PQ.lift(rbtn,t<T.res+.3?k(t,T.run-.4,.4)*(1-m(t,T.run+.1,.25)):0,V?[CX+150,1530,1.7*pr]:[CX+470,800,1.7*pr],45);vis(covR,t>=T.run-.4&&t<T.run+.36?1:0);
 rc.forEach((e,i)=>{const p=t-(T.res+.5+i*.1);e.style.background=i%2?'#f5f5f6':'#f0f0f1';vis(e,t>=T.res&&t<T.chart?1-fade(p,0,.2):0)});
 bc.forEach((e,i)=>vis(e,t>=T.chart&&t<T.chart+1.14?1:0));
 bars.forEach((e,i)=>{const p=m(t,T.chart+i*.04,.45),gr=k(t,T.chart+.36+i*.04,.55),a=PQ.at(420,1058+i*126),w=PQ.g[2],b=PQ.at(BX[i]-12,BT_[i]),base=PQ.at(0,1655)[1];{const R=LL([a[0]+40*w,a[1]-12*w,115*w,24*w],[b[0],base-24*w,24*w,24*w],p),h=(base-b[1]-24*w)*gr;R[1]-=h;R[3]+=h;rect(e,[...R,8*w])};vis(e,t>=T.chart&&t<T.chart+1.3?1*(1-fade(t,T.chart+1.16,.12)):0)})}

// ---- 6: the same folder, another tool
const s6=stage(),PF=new Phone(s6,['b-files2','b-edit']),h6=cap('换个工具，|照样能开');
const tw=V?960:1010,th=V?700:640,term=el(s6,`left:0;top:0;width:${tw}px;height:${th}px;border-radius:30px;background:#151517;color:#ececea;z-index:50;transform-origin:50% 50%;box-shadow:0 40px 110px rgba(17,17,19,.32);overflow:hidden`);
const TS=V?36:33,TH=TS*1.52,TT=[['$ ','bean-check main.bean',T.c1,.5],['$ ','bean-query main.bean < food.bql',T.c2,.6]];
const tln=Array.from({length:12},(_,i)=>mono(term,`left:44px;top:${52+i*TH}px;font-size:${TS}px`));
const OUT=['mo   total ','--  -------',' 7  2245.79',' 8  3215.62',' 9  2738.36','10  2225.99','11  2140.51','12  1853.78'];
const tcur=el(term,`left:0;top:0;width:${TS*.6}px;height:${TS*1.2}px;background:#ececea`);
function scene6(t){const on=t>=T.file-.35&&t<T.wall+.5;vis(s6,on?1:0);if(!on)return;
 const r=k(t,T.file-.3,.8),a=m(t,T.term-.1,.75),gone=acc((t-T.wall+.42)/.42);
 const G=LL(V?[CX,500,860]:[CX,206,700],V?[CX,450,700]:[420,206,600],a);G[1]+=(1-r)*H-gone*H*1.6;PF.put(...G,20);PF.show(t,[[0,'b-files2'],[T.open,'b-edit','s']]);
 const p=k(t,T.term,.75);tf(term,V?CX-tw/2:820,(V?1130:300)+(1-p)*H-gone*H*1.4,.9+.1*p);vis(term,t>=T.term?1:0);
 const lines=[],ty=i=>{const[x,s,at,d]=TT[i];return x+s.slice(0,Math.floor(clamp((t-at)/d)*s.length+1e-6))};
 lines.push(ty(0));if(t>=T.c1+.8)lines.push(ty(1));if(t>=T.c2+.85){const n=Math.min(OUT.length,1+Math.floor((t-T.c2-.85)/.05));lines.push(...OUT.slice(0,n));if(n===OUT.length)lines.push('$ ')}
 tln.forEach((e,i)=>{e.textContent=lines[i]||'';e.style.color=/^ ?\d+  /.test(lines[i]||'')?'#7fd6a4':/^(mo|--)/.test(lines[i]||'')?'#98989d':''});const li=lines.length-1;tf(tcur,46+lines[li].length*TS*.6,52+li*TH-TS*.1);vis(tcur,Math.floor(t/.3)%2||t<T.c1+.5&&t>T.c1||t>T.c2&&t<T.c2+.6?1:0)}

// ---- 7: every line, one bean
/*BEAN*/
$('#bg').innerHTML=`<path d="${BN}" transform="${BT}" fill="#111113"/>`;
const wall=el(E,`left:0;top:0;width:${W}px;height:${H}px;overflow:hidden;z-index:90`),WF=V?30:29,WL=V?50:46,WC=V?1:2,WN=Math.ceil(H/WL);
const wl=[];for(let c=0;c<WC;c++)for(let i=0;i<WN;i++){const s=LINES[(i+c*WN)%LINES.length];wl.push({e:mono(wall,`left:0;top:0;transform-origin:0 50%;font-size:${WF}px;color:${/^\d/.test(s)?'#0b0b0c':'#77777d'}`,s),x:(V?120:130)+c*920,y:i*WL+10,w:cw(s)*WF,i,c})}
const lk=el(E,`left:0;width:${W}px;top:${V?730:310}px;font:500 ${V?170:172}px/1.2 Heading;letter-spacing:-.015em;z-index:96`,`<div class="in" style="display:flex;justify-content:center;align-items:center;gap:.39em"><span id="mk" style="width:1.087em;height:1.087em;margin-top:-.217em"></span><span id="wm">BeanPilot</span></div>`);
const line=cap('你的 Beancount 账本，|装进 iPhone',{y:V?1010:570,s:V?72:64});
const soon=el(E,`left:0;width:${W}px;top:${V?1260:720}px;text-align:center;font-size:${V?46:44}px;color:#6b6b71;z-index:96`,'即将上架 App Store'),note=el(E,`left:0;width:${W}px;top:${V?1580:976}px;text-align:center;font-size:${V?28:26}px;font-weight:400;color:#6b6b71;z-index:96`,'画面为示例数据');
let MK;const shut=bez(.35,0,.15,1);
function scene7(t){vis(wall,t>=T.wall-.1&&t<T.end+.35?1:0);const u=t-T.end;
 for(const o of wl){const p=k(t,T.wall-.05+o.i*.016+o.c*.05,.5),d=Math.abs(o.y-CY)/CY,q=acc((t-T.eat-(1-d)*.0-d*.12)/.42),x=L(o.x+(1-p)*(o.c||V&&o.i%2?200:-200),CX,q),y=L(o.y-(t-T.wall)*26,CY,q),s=L(1,.04,q);o.e.style.transform=`translate(${x}px,${y}px) scale(${s})`;vis(o.e,p*(q>=1?0:1))}
 const g=k(t,T.eat+.25,.45);big.style.visibility=t>=T.eat+.25?'visible':'hidden';vis(lk,u>=.5?1:0);vis(soon,fade(u,1.35,.45));vis(note,fade(u,1.5,.45));if(t<T.eat+.25)return;
 const p=shut((u-.45)/.9),s1=MK[2]/45.7,S0=(V?11:9.5)*(g+.12*bump(t,T.eat+.3,.4)),s=Math.exp(L(Math.log(Math.max(.02,S0)),Math.log(s1),p)),ax=30,ay=34,x=L(CX,MK[0]+(ax-12.7)*s1,p),y=L(CY,MK[1]+(ay-13.8)*s1,p);$('#bg').setAttribute('transform',`translate(${x} ${y}) scale(${s}) translate(${-ax} ${-ay})`);
 $('#wm').style.cssText=`display:inline-block;opacity:${fade(u,1.0,.4)};transform:translateX(${(1-k(u,1.0,.8))*-40}px)`}

window.render=async t=>{t=Math.round(t*60)/60;q1.show(t,T.ask,T.type-.15);q2.show(t,T.yes-.15,T.wipe-.05);h2.show(t,T.phone,T.lib-.2);h3.show(t,T.lib+.05,T.wr-.2);h4.show(t,T.wr+.05,T.bql-.2);h5.show(t,T.bql+.05,T.file-.2);h6.show(t,T.file+.05,T.wall-.3);line.show(t,T.end+1.15,99);
 scene12(t);scene3(t);scene4(t);scene5(t);scene6(t);scene7(t);
 const h=V?(t>=T.rows-.75&&t<T.lib?790:468):196;setMask(h,t>T.phone&&t<T.wall-.02?1:0)};
Promise.all([document.fonts.load('500 90px Heading','BeanPilot'),document.fonts.load('400 30px Mono','a'),document.fonts.load('500 30px Mono','a'),document.fonts.load('560 90px "Heading CJK"','账').then(f=>window.full=f.length>0)]).then(()=>document.fonts.ready).then(()=>Promise.all([...document.images].map(i=>i.decode()))).then(()=>{const b=$('#mk').getBoundingClientRect();MK=[b.left,b.top,b.width];window.ready=true});
