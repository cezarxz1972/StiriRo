import urllib.request, time, json
def get(u,t=40):
    s=time.time()
    try:
        r=urllib.request.urlopen(urllib.request.Request(u,headers={"User-Agent":"NewsRo/1.0 (macOS; personal news archive)"}),timeout=t); d=r.read().decode("utf-8","replace"); c=r.status
    except urllib.error.HTTPError as e: c=e.code; d=e.read().decode("utf-8","replace")[:200]
    except Exception as e: c=str(e); d=""
    print(f"--- {c} {time.time()-s:.1f}s {len(d)} {u}"); return d if c==200 else ""
C="https://web.archive.org/cdx/search/cdx?url="
for page in ["stirileprotv.ro/autor/adriana-stere*","stirileprotv.ro/autor/adriana-stere-1-1-1/*","stirileprotv.ro/autor/cristian-matei*","www.digi24.ro/autor/ioana-coman*","www.kanald.ro/autor/amalia-georgescu*","observatornews.ro/autori/alexandra-marin*"]:
    print(get(C+page+"&from=20200101&to=20240301&fl=original,timestamp,statuscode&collapse=timestamp:6&limit=12")[:1500]); time.sleep(3)
for frm,to,words in [("20200401","20200430",["nefrologie","spitalului"]),("20200518","20200618",["gcs","carantina"]),("20220716","20220830",["capela","cernihiv"])]:
    f="".join(f"&filter=original:.*{w}.*" for w in words)
    print(get(C+f"agerpres.ro&matchType=domain&from={frm}&to={to}&fl=original,timestamp&collapse=urlkey{f}&limit=20",60)[:800]); time.sleep(3)
for sec,d in [("sanatate","2020/04/01"),("social","2020/05/18"),("sanatate","2020/05/18"),("social","2022/07/17"),("politic-extern","2022/07/17")]:
    print(get(C+f"agerpres.ro/{sec}/{d}/*&fl=original,timestamp&collapse=urlkey&limit=400")[:700]); time.sleep(3)
