"""Second film: a ledger with gaps, an Alipay bill (5 known, 7 missing) and a WeChat bill (9 new, 1 known). All invented."""
import re,shutil,json,zipfile
from pathlib import Path
from xml.sax.saxutils import escape
R=Path(__file__).resolve().parent.parent; S=R/'ledgers/zh'; T=R/'ledgers/auto'
if T.exists(): shutil.rmtree(T)
shutil.copytree(S,T)
NAMES={'饿了么':'外卖','喜茶':'茶饮店','Manner':'街角咖啡','滴滴出行':'打车','山姆会员店':'仓储超市','网易云音乐':'音乐会员','楼下面馆':'面馆'}
AL=[('2026-12-20 20:15:30','文化休闲','电影院','看电影',68.35,None),('2026-12-20 16:45:09','运动户外','羽毛球馆','场地 2 小时',80.00,'Expenses:Health:Fitness'),
 ('2026-12-21 12:08:11','餐饮美食','外卖','午饭',24.22,None),('2026-12-21 09:02:45','文化休闲','音乐会员','音乐会员',15.00,None),
 ('2026-12-22 19:12:26','餐饮美食','日料小店','晚饭',67.10,None),('2026-12-22 08:12:40','餐饮美食','面包房','早餐',18.50,'Expenses:Food:Meals'),
 ('2026-12-23 18:15:02','日用百货','超市','日用和食品',86.40,'Expenses:Food:Groceries'),('2026-12-23 08:51:19','餐饮美食','咖啡店','拿铁',16.90,'Expenses:Food:Coffee'),
 ('2026-12-24 19:22:10','餐饮美食','火锅店','晚餐',186.00,'Expenses:Food:Meals'),('2026-12-25 21:40:33','交通出行','打车','回家',34.60,'Expenses:Transport:Taxi'),
 ('2026-12-25 08:30:18','交通出行','上海地铁','通勤',10.00,None),('2026-12-26 10:11:26','医疗健康','药房','感冒药',42.50,'Expenses:Health:Medical')]
WX=[('2026-12-20 15:20:00','书店','买书',45.00,'Expenses:Education:Books'),('2026-12-21 08:45:12','茶饮店','奶茶',19.00,'Expenses:Food:Coffee'),
 ('2026-12-21 18:40:21','水果店','水果',39.80,'Expenses:Food:Groceries'),('2026-12-22 12:05:33','食堂','午饭',27.50,'Expenses:Food:Meals'),
 ('2026-12-22 18:20:08','共享单车','骑行',3.50,'Expenses:Transport:Metro'),('2026-12-23 12:10:54','外卖','午饭',41.60,'Expenses:Food:Meals'),
 ('2026-12-24 12:20:16','便利店','午饭',24.65,None),('2026-12-24 19:30:42','鲜花店','鲜花',59.00,'Expenses:Shopping:Daily'),
 ('2026-12-25 12:15:27','沙拉店','午饭',24.70,'Expenses:Food:Meals'),('2026-12-26 20:10:05','水果店','水果',28.90,'Expenses:Food:Groceries')]
for f in T.rglob('*.bean'):
    t=f.read_text()
    for a,b in NAMES.items(): t=t.replace(f'"{a}"',f'"{b}"')
    t=t.replace('"茶饮店" "咖啡"','"茶饮店" "奶茶"'); f.write_text(t)
def txn(d,p,n,a,acc,pay): return f'{d} * "{p}" "{n}"\n  {acc:<36}{a:>12.2f} CNY\n  {pay:<36}{-a:>12.2f} CNY'
A,W='Assets:CN:Alipay:Balance','Assets:CN:Wechat:Balance'
known={(r[0][:10],r[4]) for r in AL if r[5] is None}|{(r[0][:10],r[3]) for r in WX if r[4] is None}
f=T/'transactions/2026/12.bean'; out=[]; kept=0
for b in f.read_text().strip().split('\n\n'):
    d=b[:10]; m=re.search(r'Expenses:\S+\s+([\d.]+) CNY\n  (?:%s|%s)\s'%(A,W),b)
    if '2026-12-20'<=d<='2026-12-26' and m:
        if (d,float(m[1])) not in known: continue
        kept+=1
    out.append(b)
f.write_text('\n\n'.join(out)+'\n'); assert kept==6,kept
g=T/'transactions/2026/11.bean'
h=[('2026-11-06','水果店','水果',31.20,'Expenses:Food:Groceries'),('2026-11-09','共享单车','骑行',3.00,'Expenses:Transport:Metro'),('2026-11-13','鲜花店','鲜花',52.00,'Expenses:Shopping:Daily'),('2026-11-18','水果店','水果',26.50,'Expenses:Food:Groceries'),('2026-11-24','共享单车','骑行',3.50,'Expenses:Transport:Metro')]
g.write_text(g.read_text().rstrip()+'\n\n'+'\n\n'.join(txn(*x,W) for x in h)+'\n')
(T/'imports/wechat-config.yaml').write_text('''defaultMinusAccount: Income:Other
defaultPlusAccount: Expenses:Unknown
defaultCashAccount: Assets:CN:Wechat:Balance
defaultCurrency: CNY
title: 微信支付
wechat:
  rules:
    - method: 零钱
      fullMatch: true
      methodAccount: Assets:CN:Wechat:Balance
''')
D=R/'statements/auto'; D.mkdir(parents=True,exist_ok=True)
rows=sorted(AL,reverse=True); tot=sum(r[4] for r in AL)
L=['-'*84,'导出信息：','姓名：示例用户','支付宝账户：demo@example.com','起始时间：[2026-12-20 00:00:00]    终止时间：[2026-12-26 23:59:59]','导出交易类型：[全部]','导出时间：[2026-12-27 09:30:00]',f'共{len(AL)}笔记录','收入：0笔 0.00元',f'支出：{len(AL)}笔 {tot:.2f}元','不计收支：0笔 0.00元','','特别提示：']+[f'{i}.提示' for i in range(1,9)]+['','-'*24+'支付宝支付科技有限公司  电子客户回单'+'-'*24,'交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注,']
for i,(t,c,p,n,a,_) in enumerate(rows): L.append(f'{t},{c},{p},demo***@example.com,{n},支出,{a:.2f},余额,交易成功,20261227000001{i:04d},M20261228{i:04d},,')
(D/'支付宝交易明细(20261220-20261226).csv').write_bytes('\r\n'.join(L).encode('gb18030'))
w=sorted(WX,reverse=True); wt=sum(r[3] for r in WX)
X=[['微信支付账单明细'],['微信昵称：[示例用户]'],['起始时间：[2026-12-20 00:00:00] 终止时间：[2026-12-26 23:59:59]'],['导出类型：[全部]'],['导出时间：[2026-12-27 09:31:00]'],[],[f'共{len(WX)}笔记录'],['收入：0笔 0.00元'],[f'支出：{len(WX)}笔 {wt:.2f}元'],['中性交易：0笔 0.00元'],['注：'],['1. 示例'],['2. 示例'],['3. 示例'],['4. 示例'],[],['----------------------微信支付账单明细列表--------------------'],['交易时间','交易类型','交易对方','商品','收/支','金额(元)','支付方式','当前状态','交易单号','商户单号','备注']]
for i,(t,p,n,a,_) in enumerate(w): X.append([t,'商户消费',p,n,'支出',f'{a:.2f}','零钱','支付成功',f'42000000{i:06d}',f'W2026{i:06d}','/'])
def cell(r,c,v): return f'<c r="{chr(65+c)}{r}" t="inlineStr"><is><t xml:space="preserve">{escape(v)}</t></is></c>'
sheet='<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'+''.join(f'<row r="{i}">'+''.join(cell(i,j,v) for j,v in enumerate(r))+'</row>' for i,r in enumerate(X,1))+'</sheetData></worksheet>'
P='http://schemas.openxmlformats.org/'; H='<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
with zipfile.ZipFile(D/'微信支付账单流水文件(20261220-20261226).xlsx','w',zipfile.ZIP_DEFLATED) as z:
    z.writestr('[Content_Types].xml',H+f'<Types xmlns="{P}package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>')
    z.writestr('_rels/.rels',H+f'<Relationships xmlns="{P}package/2006/relationships"><Relationship Id="rId1" Type="{P}officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>')
    z.writestr('xl/workbook.xml',H+f'<workbook xmlns="{P}spreadsheetml/2006/main" xmlns:r="{P}officeDocument/2006/relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>')
    z.writestr('xl/_rels/workbook.xml.rels',H+f'<Relationships xmlns="{P}package/2006/relationships"><Relationship Id="rId1" Type="{P}officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>')
    z.writestr('xl/worksheets/sheet1.xml',sheet)
miss=sorted(r for r in AL if r[5]); s=round(sum(r[4] for r in miss),2)
header=next(i for i,l in enumerate(L,1) if l.startswith('交易时间'))
json.dump({'headerRow':header,'total':round(tot,2),'n':len(AL),'miss':[[r[0][:10],r[2],r[3],r[4],r[5]] for r in miss],'sum':s,'text':'\n\n'.join(txn(r[0][:10],r[2],r[3],r[4],r[5],A).replace('"\n','"\n  platform: "alipay"\n',1) for r in miss)},open(R/'tools/auto.json','w'),ensure_ascii=False,indent=1)
print('alipay',len(AL),round(tot,2),'missing',len(miss),s,'| wechat',len(WX),round(wt,2),'new',round(sum(r[3] for r in WX if r[4]),2),'header',header)
