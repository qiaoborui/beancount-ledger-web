// Synthesises the film's soundtrack, all from oscillators and seeded noise. node audio/score-auto.mjs [out.wav] [music|fx]
import { writeFileSync } from 'node:fs';
const SR=48000, DUR=38, N=Math.round(SR*DUR), only=process.argv[3]==='all'?'':process.argv[3], TALL=process.argv[4]==='tall';
const dry=[new Float64Array(N),new Float64Array(N)], wet=[new Float64Array(N),new Float64Array(N)];
let seed=7; const rnd=()=>(seed=(seed*16807)%2147483647)/2147483647*2-1;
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
const pop=fx((t,g=.16,a=420,b=880,pan=0)=>{a*=1;const q=[2,4,7,9,11],mm=69+12*Math.log2(b/440);let bm=0;for(let o=48;o<108;o++)if(q.includes(o%12)&&Math.abs(o-mm)<Math.abs(bm-mm))bm=o;const w=hz(bm);a*=w/b;b=w;CUE.push([t,'pop']);const s=Math.round(t*SR);let ph=0;for(let i=0;i<SR*.14;i++){const x=i/SR;ph+=2*Math.PI*(a+(b-a)*(1-Math.exp(-x*45)))/SR;put(s+i,Math.sin(ph)*Math.exp(-x*32)*Math.min(1,x/.003)*g*1.4,pan,.3)}});
const thud=fx((t,g=.3,f=62)=>{const s=Math.round(t*SR);let ph=0;for(let i=0;i<SR*.5;i++){const x=i/SR;ph+=2*Math.PI*(f+70*Math.exp(-x*45))/SR;put(s+i,Math.sin(ph)*Math.exp(-x*9)*Math.min(1,x/.003)*g,0,.25)}});
// air moving: band-passed noise swelling to its peak, p0 -> p1 across the stereo field
const air=fx((t,d,g=.05,fa=500,fb=1800,p0=0,p1=0,peak=.45)=>{const s=Math.round(t*SR),len=Math.round(d*SR);let lo=0,bd=0;for(let i=0;i<len;i++){const q=i/len,fc=fa+(fb-fa)*q,k=2*Math.sin(Math.PI*fc/SR);lo+=k*bd;const hi=rnd()-lo-.9*bd;bd+=k*hi;const e=q<peak?Math.sin(q/peak*Math.PI/2)**2:Math.cos((q-peak)/(1-peak)*Math.PI/2)**2;put(s+i,bd*e*g*2.2,p0+(p1-p0)*q,.3)}});
const bell=fx((t,m,g=.07,pan=0)=>{const f=hz(m),s=Math.round(t*SR);for(let i=0;i<SR*2;i++){const x=i/SR;put(s+i,(Math.sin(2*Math.PI*f*x)*Math.exp(-x*3)+.35*Math.sin(2*Math.PI*f*2.76*x)*Math.exp(-x*8))*Math.min(1,x/.003)*g,pan,.6)}});

// ---- 120 bpm in G, the picture is cut on the same grid
const mark=(n,t)=>CUE.push([t,n]);
const G=[43,[55,59,62,67],[62,67,71,74,79]],Dd=[38,[54,57,62,66],[62,66,69,74,78]],Em=[40,[55,59,64,67],[64,67,71,74,79]],C=[36,[55,60,64,67],[64,67,72,74,79]],Am=[45,[57,60,64,67],[64,69,72,76,79]],Bm=[47,[54,59,62,66],[62,66,71,74,78]];
const BARS=[[5,G],[7,Dd],[9,Em],[11,C],[13,G],[15,Dd],[17.5,C],[19.5,G],[21.5,Am],[23.5,Dd],[25.5,Em],[27.5,Dd],[28.5,G],[30.5,C],[32.5,Dd],[34.5,null]];
const soft=t=>t>=34.5?0:t>=32.5?.75:t>=28.5?1:t>=26.5?.8:t>=17.5?.95:t>=15?.85:t>=9?1:.85;
// dark opening: a held fifth and nothing else under the falling rows
pad(0,3.2,[40,47,55],.024);bass(.25,3,40,.1);pad(3.7,1.2,[50,57,62,67],.02);
const PAT=[0,3,2,4,1,3,2,4];
BARS.forEach(([t,c],i)=>{if(!c)return;const e=BARS[i+1][0],n=Math.round((e-t)*4);pad(t-.1,e-t,c[1],.013*soft(t));
 for(let j=0;j<n;j++){const x=t+j*.25,L=soft(x),q=j%8;key(x+Math.abs(rnd())*.004,c[2][PAT[q]],(q===0?.1:q%2?.055:.075)*L,(c[2][PAT[q]]-69)/16);
  if(q===0||q===3||q===6)bass(x,q===0?.62:.3,c[0]+(q===6?12:0),(q===0?.17:.11)*L);
  if(only!=='fx'){if(q%4===0)kick(x,.13*L);if(q%2===1)shake(x,.018*L);if(q===4)shake(x,.05*L)}}});
function kick(t,g){const s=Math.round(t*SR);let ph=0;for(let i=0;i<SR*.22;i++){const x=i/SR;ph+=2*Math.PI*(52+60*Math.exp(-x*60))/SR;put(s+i,Math.sin(ph)*Math.exp(-x*17)*Math.min(1,x/.003)*g,0,.08)}}
function shake(t,g){const s=Math.round(t*SR);let lp=0;for(let i=0;i<SR*.07;i++){const x=i/SR,n=rnd();lp+=.5*(n-lp);put(s+i,(n-lp)*Math.exp(-x*70)*Math.min(1,x/.004)*g,.25,.2)}}
// the tune: a short hopping figure, answered a step up each time
const say=(t,ms,g)=>{if(only!=='fx')ms.forEach(([d,m])=>key(t+d*.25,m,g,.12))};
say(5,[[0,79],[1,78],[2,74],[5,76],[6,74],[8,78],[9,76],[10,74],[13,69]],.12);
say(13,[[0,79],[1,78],[2,74],[5,81],[6,79],[8,78],[11,76],[12,74]],.12);
say(17.5,[[0,76],[1,79],[2,83],[5,81],[6,79],[8,79],[9,78],[10,74],[13,71]],.11);
say(25.5,[[0,79],[2,78],[4,76],[6,74]],.1);
say(28.5,[[0,79],[1,83],[2,86],[5,83],[6,81],[8,79],[9,81],[10,83],[13,79],[14,76],[16,78],[18,81],[20,78],[22,74]],.135);
// last chord, when the bean has closed
pad(35.3,2.2,[55,59,62,67],.02);bass(35.5,2.2,43,.16);[43+12,59,62,67].forEach((m,i)=>key(35.5+i*.03,m,.13,-.3+i*.2));[[0,79],[.25,78],[.5,74]].forEach(([d,m])=>key(35.5+d,m,.15,.1));key(36.5,83,.07,.2);

// ---- effects, on the film's own times
const SC=[55,57,59,62,64,67,69,71,74,76,79,81,83,86,88,91],up=(i,o=0)=>hz(SC[Math.min(SC.length-1,i+o)]);
// every row that falls is a note, so the rush writes its own run
{let t=.25,g=.5;for(let i=0;i<22;i++){const v=i<3?.19:i<7?.13:.075;pop(t,v,up(i%14)*.75,up(i%14),i?(i%2?.45:-.45)*Math.min(1,i/6):0);if(i<7)thud(t,.13-.012*i,70);t+=g;g=i<1?.5:i<3?.25:i<7?.125:.0625}}
air(3.4,.5,.12,1700,300,0,0,.8);thud(3.85,.26);mark('snap',3.85);tick(3.85,.12,1300);air(3.9,.6,.07,500,2200,0,0,.4);
air(4.85,.8,.06,700,1700,-.3,0);pop(6.5,.17,380,784);air(6.75,.5,.045,1500,600,.6,-.2);
for(let i=0;i<9;i++)tick(7.45+(i+1)*.95/9,.05,1700,rnd()*.25);pop(8.5,.17,380,880,.2);air(8.9,.8,.055,600,1700,.4,-.4);
const KN=[2,6,8,9,10];for(let i=0;i<12;i++){const t=10+i*.125;KN.includes(i)?(tick(t,.09,2500,-.4),bell(t,83,.018,-.4)):pop(t,.07,up(3)*.8,up(3),-.35)}
air(11.5,.55,.035,1300,500,-.4,-.4);for(let i=0;i<7;i++)pop(12+i*.125,.085,up(4+i)*.7,up(4+i),-.35);
for(let i=0;i<7;i++){air(13.25+i*.125,.4,.018,700,1700,-.4,.4);tick(13.25+i*.125+.42,.09,1500+i*90,.35);mark('land',13.67+i*.125)}
air(14.45,.6,.05,600,1400,.4,0);bell(14.75,83,.05);bell(14.875,86,.045,.2);
air(17.1,.8,.05,1200,400);air(17.65,.75,.06,1500,600,.8,0);thud(18.35,.12,90);pop(18.75,.17,380,784);air(18.85,.45,.05,400,1100);air(19.15,.8,.05,600,1700,-.4,.4);
for(let i=0;i<9;i++)pop(20.5+i*.125,.09,up(3+i)*.7,up(3+i),.35);pop(21.625,.12,330,220,.35);thud(21.625,.1,85);air(21.7,.5,.035,1300,500,.4,.4);
for(let i=0;i<10;i++){air(22+i*.125,.4,.018,700,1700,.4,-.4);tick(22+i*.125+.42,.09,1500+i*70,-.35);mark('land',22.42+i*.125)}
air(23.15,.7,.045,600,1500,-.4,0);pop(24.75,.18,380,784);air(25,.45,.05,400,1100);pop(26,.17,420,880,.3);air(26.2,.5,.045,1500,600,.6,-.2);bell(26.75,83,.055);bell(26.875,88,.045,.2);
air(28.15,.9,.055,700,1700,0,.6);air(28.15,.9,.055,700,1700,0,-.6);for(let i=0;i<16;i++)pop(29.25+i*.125,.06,up(i%12+2)*.8,up(i%12+2),-.4+.05*i);
air(TALL?31.9:32.3,.9,.05,TALL?1500:700,TALL?600:1400,TALL?.7:0,TALL?-.7:.2);air(34.4,.65,.11,300,1500,0,0,.75);air(35,1,.11,1400,240,0,0,.55);thud(35.5,.22);mark('bean',35.5);

// ---- room: eight damped combs a side, two allpasses
const room=(x,off)=>{const o=new Float64Array(N);for(const d0 of[1557,1617,1491,1422,1277,1356,1188,1116]){const d=Math.round((d0+off)*1.6),b=new Float64Array(d);let j=0,lp=0;for(let i=0;i<N;i++){const y=b[j];lp+=.42*(y-lp);b[j]=x[i]+lp*.86;j=(j+1)%d;o[i]+=y*.125}}
 for(const d0 of[556,441]){const d=d0+off,b=new Float64Array(d);let j=0;for(let i=0;i<N;i++){const y=b[j],v=o[i]+y*.5;b[j]=v;o[i]=y-v*.5;j=(j+1)%d}}return o};
const R=[room(wet[0],0),room(wet[1],23)],out=[0,1].map(c=>{const o=new Float64Array(N);let hp=0,px=0;for(let i=0;i<N;i++){const x=dry[c][i]+R[c][i]*.55;hp=.9965*(hp+x-px);px=x;const t=i/SR;o[i]=hp*Math.min(1,t/.02)*Math.min(1,Math.max(0,(DUR-t)/.9))}return o});
let pk=0;for(const o of out)for(const v of o)pk=Math.max(pk,Math.abs(v));const g=.8/pk;
const buf=Buffer.alloc(44+N*6);buf.write('RIFF',0);buf.writeUInt32LE(36+N*6,4);buf.write('WAVEfmt ',8);buf.writeUInt32LE(16,16);buf.writeUInt16LE(1,20);buf.writeUInt16LE(2,22);buf.writeUInt32LE(SR,24);buf.writeUInt32LE(SR*6,28);buf.writeUInt16LE(6,32);buf.writeUInt16LE(24,34);buf.write('data',36);buf.writeUInt32LE(N*6,40);
for(let i=0;i<N;i++)for(let c=0;c<2;c++)buf.writeIntLE(Math.round(out[c][i]*(only?1/1.0:g)*8388607*(only?.8/Math.max(pk,.8):1)),44+i*6+c*3,3);writeFileSync(process.argv[2]||'audio/score.wav',buf);

if(process.argv[5])writeFileSync(process.argv[5],JSON.stringify(CUE));