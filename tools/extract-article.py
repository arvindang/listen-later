import sys,re,json,html
from html.parser import HTMLParser
class P(HTMLParser):
    def __init__(s):
        super().__init__(); s.depth=0; s.on=False; s.skip=0; s.cur=None; s.buf=''; s.out=[]; s.title=''; s.h1=False; s.stack=[]
    def handle_starttag(s,t,a):
        a=dict(a)
        if t in('br','img','meta','link','input','hr','source'): 
            if t=='br' and s.cur: s.buf+=' '
            return
        s.stack.append((t,s.on,s.skip))
        if t=='h1': s.h1=True
        if a.get('itemprop')=='articleBody': s.on=True
        if s.on and t in('figure','aside','script','style','table','iframe','figcaption'): s.skip+=1
        if s.on and not s.skip and t in('p','h2','h3','li','blockquote') and not s.cur: s.cur=t; s.buf=''
    def handle_endtag(s,t):
        if t=='h1': s.h1=False
        if s.cur==t:
            x=re.sub(r'\s+',' ',s.buf).strip()
            if x: s.out.append({'type':'heading' if t[0]=='h' else 'para','text':x})
            s.cur=None
        while s.stack:
            tt,on,sk=s.stack.pop()
            if tt==t: s.on,s.skip=on,sk; break
    def handle_data(s,d):
        if s.h1: s.title+=d
        if s.cur and not s.skip: s.buf+=d
t=open(sys.argv[1]).read(); p=P(); p.feed(t)
json.dump({'title':re.sub(r'\s+',' ',p.title).strip(),'blocks':p.out},open(sys.argv[2],'w'),ensure_ascii=False,indent=1)
print(p.title.strip(),'| blocks',len(p.out),'| words',sum(len(b['text'].split()) for b in p.out))
