src=open('film/film-auto.html').read()
head=src[:src.index('// ---- the two bills')]
i=src.index('// ---- a phone:'); j=src.index("const A=$('#A')")
phone=src[i:j]
bean=[l for l in src.split('\n') if l.startswith("const BN=")][0]
head=head.replace(':root{','@font-face{font-family:Mono;src:url(fonts/IBMPlexMono-Regular.ttf);font-weight:400}\n@font-face{font-family:Mono;src:url(fonts/IBMPlexMono-Medium.ttf);font-weight:500}\n:root{').replace('.pc{','.mono{font-family:Mono,"PingFang SC";white-space:pre;line-height:1;font-weight:400}\n.pc{').replace('<div id="F"></div>','').replace('<script>','<script src="lines.js"></script>\n<script>',1)
body=open('try/bean-body.js').read().replace('/*PHONE*/',phone).replace('/*BEAN*/',bean)
open('film/film-bean.html','w').write(head+body+'\n</script>')
