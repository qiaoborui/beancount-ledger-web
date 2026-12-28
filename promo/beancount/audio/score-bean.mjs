// Synthesises the film's soundtrack, all from oscillators and seeded noise. node audio/score-bean.mjs [out.wav] [music|fx]
import { writeFileSync } from 'node:fs';
const SR=48000, DUR=46.2, N=Math.round(SR*DUR), only=process.argv[3]==='all'?'':process.argv[3], TALL=process.argv[4]==='tall';
const dry=[new Float64Array(N),new Float64Array(N)], wet=[new Float64Array(N),new Float64Array(N)];
let seed=19; const rnd=()=>(seed=(seed*16807)%2147483647)/2147483647*2-1;
const hz=m=>440*2**((m-69)/12);
const put=(i,v,pan,send)=>{if(i<0||i>=N)return;const l=Math.cos((pan+1)*Math.PI/4),r=Math.sin((pan+1)*Math.PI/4);dry[0][i]+=v*l;dry[1][i]+=v*r;wet[0][i]+=v*l*send;wet[1][i]+=v*r*send};
// felt piano: few partials, dull hammer
function key(t,m,g,pan=0){if(only==='fx')return;const f=hz(m),s=Math.round(t*SR),len=Math.round(SR*4.2);const d=1.1+ (72-m)*.03;
 for(let i=0;i<len;i++){const x=i/SR,a=Math.min(1,x/.006),end=Math.min(1,(len-i)/(SR*.3));let v=0;for(let h=1;h<=6;h++)v+=Math.sin(2*Math.PI*f*h*(1+h*h*.00012)*x)*Math.exp(-x*d*(.8+h*.55))/h**1.9;put(s+i,v*a*end*g,pan,.55)}}
function pad(t,dur,ms,g){if(only==='fx')return;const s=Math.round(t*SR),len=Math.round((dur+1.4)*SR);ms.forEach((m,j)=>{for(const[c,det]of[[-.7,-.0016],[.7,.0016]]){const f=hz(m)*(1+det),ph=j*1.7+c;
 for(let i=0;i<len;i++){const x=i/SR,e=Math.min(1,x/1.1)*Math.min(1,(len-i)/SR/1.4),w=2*Math.PI*f*x+ph;put(s+i,(Math.sin(w)+.22*Math.sin(2*w)+.06*Math.sin(3*w))*Math.sin(e*Math.PI/2)*g*(1+.12*Math.sin(x*1.3+j)),c*.8,.35)}}})}
function bass(t,dur,m,g){if(only==='fx')return;const f=hz(m),s=Math.round(t*SR),len=Math.round(dur*SR);for(let i=0;i<len;i++){const x=i/SR,e=Math.min(1,x/.03)*Math.min(1,(len-i)/SR/.25);put(s+i,(.75*Math.sin(2*Math.PI*f*x)+.5*Math.sin(4*Math.PI*f*x)+.3*Math.sin(6*Math.PI*f*x)+.14*Math.sin(8*Math.PI*f*x))*e*g*Math.exp(-x*.35),0,.05)}}
// effects
const CUE=[];const fx=f=>(...a)=>{if(only!=='music')f(...a)};
const tick=fx((t,g=.05,f0=1900,pan=0)=>{const s=Math.round(t*SR),f=f0*(1+rnd()*.12);let lp=0;for(let i=0;i<SR*.035;i++){const x=i/SR;lp+=.24*(rnd()-lp);put(s+i,(lp*1.3*Math.exp(-x*420)+.5*Math.sin(2*Math.PI*f*x)*Math.exp(-x*230))*g*2.4,pan,.12)}});
const pop=fx((t,g=.16,a=420,b=880,pan=0)=>{a*=1;const q=[1,4,6,9,11],mm=69+12*Math.log2(b/440);let bm=0;for(let o=48;o<108;o++)if(q.includes(o%12)&&Math.abs(o-mm)<Math.abs(bm-mm))bm=o;const w=hz(bm);a*=w/b;b=w;CUE.push([t,'pop']);const s=Math.round(t*SR);let ph=0;for(let i=0;i<SR*.14;i++){const x=i/SR;ph+=2*Math.PI*(a+(b-a)*(1-Math.exp(-x*45)))/SR;put(s+i,Math.sin(ph)*Math.exp(-x*32)*Math.min(1,x/.003)*g*1.4,pan,.3)}});
const thud=fx((t,g=.3,f=62)=>{const s=Math.round(t*SR);let ph=0;for(let i=0;i<SR*.5;i++){const x=i/SR;ph+=2*Math.PI*(f+70*Math.exp(-x*45))/SR;put(s+i,Math.sin(ph)*Math.exp(-x*9)*Math.min(1,x/.003)*g,0,.25)}});
// air moving: band-passed noise swelling to its peak, p0 -> p1 across the stereo field
const air=fx((t,d,g=.05,fa=500,fb=1800,p0=0,p1=0,peak=.45)=>{const s=Math.round(t*SR),len=Math.round(d*SR);let lo=0,bd=0;for(let i=0;i<len;i++){const q=i/len,fc=fa+(fb-fa)*q,k=2*Math.sin(Math.PI*fc/SR);lo+=k*bd;const hi=rnd()-lo-.9*bd;bd+=k*hi;const e=q<peak?Math.sin(q/peak*Math.PI/2)**2:Math.cos((q-peak)/(1-peak)*Math.PI/2)**2;put(s+i,bd*e*g*2.2,p0+(p1-p0)*q,.3)}});
const bell=fx((t,m,g=.07,pan=0)=>{const f=hz(m),s=Math.round(t*SR);for(let i=0;i<SR*2;i++){const x=i/SR;put(s+i,(Math.sin(2*Math.PI*f*x)*Math.exp(-x*3)+.35*Math.sin(2*Math.PI*f*2.76*x)*Math.exp(-x*8))*Math.min(1,x/.003)*g,pan,.6)}});

// ---- 100 bpm in A, the picture is cut on the same grid. Sparse, dry, exact.
const mark=(n,t)=>CUE.push([t,n]);
const A_=[45,[57,61,64,69],[64,69,73,76]],Fs=[42,[54,61,64,69],[61,66,69,73]],D_=[38,[57,62,66,69],[62,66,69,74]],E_=[40,[56,59,64,68],[64,68,71,76]],Bm=[47,[54,59,62,66],[62,66,71,74]],Es=[40,[57,59,64,69],[64,69,71,76]];
const BARS=[[7.2,Es],[11.4,A_],[13.2,A_],[15.6,Fs],[18,D_],[20.4,E_],[21,Bm],[23.1,null],[25.2,E_],[26.4,D_],[28.8,A_],[30,Fs],[32.4,D_],[34.2,A_],[36,D_],[38.4,E_],[40.8,Es],[42,null]];
// quiet pulse: a dry pluck on the half beat, a bass on the bar
const PAT=[0,2,1,3,2,1];
BARS.forEach(([t,c],i)=>{if(!c)return;const e=BARS[i+1][0],n=Math.round((e-t)/.3),L=t<11.4?.7:t>=30&&t<36?1:t>=36?.8:.9;pad(t-.1,e-t,c[1],.013*L);
 for(let j=0;j<n;j++){const x=t+j*.3,q=j%8;if(t>=11.4||j%2===0)key(x,c[2][PAT[j%6]],(j%4===0?.085:j%2?.04:.06)*L,(c[2][PAT[j%6]]-69)/14);
  if(q===0)bass(x,1.1,c[0],.14*L);if(q===5)bass(x,.3,c[0]+12,.07*L);if(t>=13.2&&j%2===0)kick(x,(j%4?.05:.1)*L)}});
function kick(t,g){if(only==='fx')return;const s=Math.round(t*SR);let ph=0;for(let i=0;i<SR*.2;i++){const x=i/SR;ph+=2*Math.PI*(50+55*Math.exp(-x*60))/SR;put(s+i,Math.sin(ph)*Math.exp(-x*18)*Math.min(1,x/.003)*g,0,.06)}}
const say=(t,ms,g)=>{if(only!=='fx')ms.forEach(([d,m])=>key(t+d*.3,m,g,.12))};
// opening: one low fifth, one question
pad(.1,5,[40,47],.024);bass(.3,2.4,40,.09);say(.3,[[0,71],[1,73],[3,76],[5,74]],.075);
pad(5.3,1.6,[52,57,61,64],.02);say(5.4,[[0,73],[1,76],[2,81]],.11);
// a single held note waits for the entry to balance, and is let go when it does
pad(9.5,1.9,[69,74],.012);say(11.4,[[0,69],[0,73],[0,76],[1,81],[3,80],[4,76]],.12);
say(13.2,[[0,76],[2,73],[3,74],[5,76],[8,81],[10,80],[11,76],[13,73],[16,74],[18,78],[19,76],[21,74],[24,71]],.1);
say(26.4,[[0,74],[1,78],[3,81],[5,80],[8,85],[9,81],[11,76]],.115);
say(30,[[0,81],[2,80],[3,76],[5,73],[8,74],[10,78],[11,81],[14,85],[15,83],[17,81]],.1);
say(36,[[0,78],[2,76],[3,74],[6,73],[8,76],[11,80],[14,83]],.095);
// refused: the pulse stops on a close, low pair
pad(23.1,1.7,[47,48,54],.022);bass(23.1,1.8,35,.12);
pad(42.5,2.6,[57,61,64,69],.02);bass(42.6,2.6,45,.16);[57,61,64,69].forEach((m,i)=>key(42.6+i*.03,m,.13,-.3+i*.2));[[0,81],[.3,80],[.6,76],[1.2,85]].forEach(([d,m],i)=>key(42.6+d,m,i===3?.08:.14,.1));

// ---- effects, on the film's own times
const SC=[57,59,61,64,66,69,71,73,76,78,81,83,85,88,90,93],up=(i,o=0)=>hz(SC[Math.min(SC.length-1,i+o)]);
const typing=(t,d,n,g,f,pan)=>{for(let i=1;i<=n;i++){if(rnd()<-.62)continue;tick(t+d*i/n,g*(1+rnd()*.25),f,pan+rnd()*.15)}};
air(.05,.7,.03,300,900);typing(2.4,2.55,60,.05,1900,0);[.31,.62,.85,1].forEach((p,i)=>pop(2.4+2.55*p,.05,up(3+i)*.8,up(3+i)));
air(6.45,.5,.1,300,2200,.3,-.2,.65);thud(6.9,.2);mark('page',6.9);air(6.9,.8,.05,600,1700,.4,.4);
// each piece of the line lands a step higher
[7.8,7.95,8.1,9.6,9.75,9.9,10.05,10.2,10.35].forEach((t,i)=>{air(t,.45,.018,700,1800,-.5,.5);tick(t+.5,.09,1600+i*90,.4);bell(t+.5,SC[4+i]+12-12,.022,.4);mark('land',t+.5)});
air(8.8,.9,.04,1300,600,.4,.4);pop(11.4,.17,440,880,.4);bell(11.4,85,.055,.3);bell(11.55,88,.04,.4);
air(12.85,1,.055,600,1700,.3,-.1);pop(14.1,.1,300,659);pop(15,.17,380,880);
air(15.2,.6,.05,1400,500);for(let i=0;i<12;i++)tick(15.33+i*.055,.075,1500+i*90,-.1);
[0,1,2].forEach(i=>{air(16.6+i*.12,.9,.045,700,1700,-.5+i*.5,-.5+i*.5);pop(17.2+i*.1,.11,up(5+i*2)*.7,up(5+i*2),-.5+i*.5)});
air(17.25,1.3,.022,500,2600,-.3,.3,.8);if(TALL){air(17.95,.7,.05,1500,600,.6,-.6);air(19.2,.7,.05,1500,600,.6,-.6)}
air(20.6,1,.055,1200,400);pop(21.6,.11,300,554,.3);pop(22.8,.15,380,784,-.4);
thud(23.1,.3,52);pop(23.1,.15,330,196,.3);mark('refused',23.1);tick(23.12,.12,700,.3);
pop(25.2,.13,440,880,.3);tick(25.2,.08,2300,.3);pop(26.1,.15,380,784,-.4);air(26.3,.6,.045,600,1600,-.2,.4);bell(26.7,83,.05,.3);bell(26.85,88,.04,.4);
pop(28.2,.17,380,880,-.4);thud(28.5,.14,80);air(28.6,.6,.04,700,1700,-.4,.4);bell(28.95,81,.045,.3);
air(29.65,1,.055,600,1700);air(30.35,.8,.035,500,1300);typing(30.6,1.6,56,.05,1900,-.1);pop(32,.1,300,659,.2);pop(32.4,.17,380,880,.2);air(32.6,.7,.055,500,1700);
for(let i=0;i<6;i++)tick(33.2+i*.1,.075,1500+i*110,-.1);
for(let i=0;i<6;i++){tick(34.2+i*.04,.05,1300+i*80,-.3+i*.1);pop(34.56+i*.04+.12,.075,up(9-[3,0,1,3,4,5][i])*.5,up(9-[3,0,1,3,4,5][i]),-.4+i*.16)}
air(35.65,1,.055,700,1600);pop(36.55,.14,380,784);air(36.6,.45,.04,1500,600,.5,-.3);air(37.1,.8,.06,400,1300,.5,.3);thud(37.6,.13,75);
typing(37.8,.5,20,.06,1500,.3);tick(38.32,.12,1100,.3);typing(39,.6,31,.06,1500,.3);tick(39.62,.12,1100,.3);for(let i=0;i<8;i++)tick(39.85+i*.05,.07,2100+i*60,.3);
air(41,.7,.06,1300,500);for(let i=0;i<20;i++)tick(41.4+i*.03,.045,1700+i*50,i%2?.5:-.5);
air(41.9,.75,.12,300,1800,0,0,.8);thud(42.6,.26);mark('bean',42.6);

// ---- room: eight damped combs a side, two allpasses
const room=(x,off)=>{const o=new Float64Array(N);for(const d0 of[1557,1617,1491,1422,1277,1356,1188,1116]){const d=Math.round((d0+off)*1.6),b=new Float64Array(d);let j=0,lp=0;for(let i=0;i<N;i++){const y=b[j];lp+=.42*(y-lp);b[j]=x[i]+lp*.86;j=(j+1)%d;o[i]+=y*.125}}
 for(const d0 of[556,441]){const d=d0+off,b=new Float64Array(d);let j=0;for(let i=0;i<N;i++){const y=b[j],v=o[i]+y*.5;b[j]=v;o[i]=y-v*.5;j=(j+1)%d}}return o};
const R=[room(wet[0],0),room(wet[1],23)],out=[0,1].map(c=>{const o=new Float64Array(N);let hp=0,px=0;for(let i=0;i<N;i++){const x=dry[c][i]+R[c][i]*.55;hp=.9965*(hp+x-px);px=x;const t=i/SR;o[i]=hp*Math.min(1,t/.02)*Math.min(1,Math.max(0,(DUR-t)/.9))}return o});
let pk=0;for(const o of out)for(const v of o)pk=Math.max(pk,Math.abs(v));const g=.8/pk;
const buf=Buffer.alloc(44+N*6);buf.write('RIFF',0);buf.writeUInt32LE(36+N*6,4);buf.write('WAVEfmt ',8);buf.writeUInt32LE(16,16);buf.writeUInt16LE(1,20);buf.writeUInt16LE(2,22);buf.writeUInt32LE(SR,24);buf.writeUInt32LE(SR*6,28);buf.writeUInt16LE(6,32);buf.writeUInt16LE(24,34);buf.write('data',36);buf.writeUInt32LE(N*6,40);
for(let i=0;i<N;i++)for(let c=0;c<2;c++)buf.writeIntLE(Math.round(out[c][i]*(only?1/1.0:g)*8388607*(only?.8/Math.max(pk,.8):1)),44+i*6+c*3,3);writeFileSync(process.argv[2]||'audio/score.wav',buf);

if(process.argv[5])writeFileSync(process.argv[5],JSON.stringify(CUE));