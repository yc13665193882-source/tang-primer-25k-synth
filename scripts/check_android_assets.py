"""Check the native filename policy with Java and the actual packaged resources."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import re
import subprocess
import zipfile
from html.parser import HTMLParser

ROOT=Path(__file__).resolve().parents[1]

class Dependencies(HTMLParser):
    def __init__(self):
        super().__init__();self.assets={'index.html'}
    def handle_starttag(self,tag,attrs):
        attrs=dict(attrs)
        if tag=='script' and 'src' in attrs:self.assets.add(attrs['src'])
        if tag=='link' and attrs.get('rel')=='stylesheet':self.assets.add(attrs['href'])

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--apk',type=Path);args=parser.parse_args()
    directory=ROOT/'build/android_assets';directory.mkdir(parents=True,exist_ok=True)
    activity=ROOT/'android/src/com/tang/instrument/MainActivity.java'
    matches=re.findall(r'if\(!name\.matches\(("[^\n]+?")\)\)return denied\(\);',activity.read_text(encoding='utf-8'))
    assert len(matches)==1,'Expected the actual unique deny-on-mismatch resource policy'
    pattern=json.loads(matches[0])
    dependency=Dependencies();dependency.feed((ROOT/'app/index.html').read_text(encoding='utf-8'))
    required=dependency.assets|{p.relative_to(ROOT/'app').as_posix() for p in (ROOT/'app/scores').glob('*.fsc')}|{'vendor/osmd-2.2.1.min.js','vendor/osmd-LICENSE.txt'}
    assert {'preset_catalog.js','challenge.js'}.issubset(required)
    for name in required:
        assert (ROOT/'app'/name).is_file(),name
    pattern_file=directory/'native_asset_policy.txt';pattern_file.write_text(pattern,encoding='utf-8')
    tools=json.loads((ROOT/'build/android_toolchain/paths.json').read_text(encoding='utf-8-sig'))
    result=subprocess.run([str(Path(tools['java_home'])/'bin'/('java.exe' if os.name=='nt' else 'java')),str(ROOT/'android/test/com/tang/instrument/NativeAssetPolicyTest.java'),str(pattern_file),*sorted(required)],capture_output=True,text=True,encoding='utf-8')
    print(result.stdout,end='');print(result.stderr,end='')
    if result.returncode:raise SystemExit(result.returncode)
    proof={'status':'PASS','required_assets':sorted(required),'native_policy':pattern,'apk':None,
           'scope':'actual Java filename policy and packaged file checks; physical Android execution pending',
           'sources':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in [activity,ROOT/'app/index.html',Path(__file__),ROOT/'android/test/com/tang/instrument/NativeAssetPolicyTest.java']}}
    if args.apk:
        with zipfile.ZipFile(args.apk) as package:
            assets={name.removeprefix('assets/') for name in package.namelist() if name.startswith('assets/') and not name.endswith('/')}
            assert assets==required,{'extra':sorted(assets-required),'missing':sorted(required-assets)}
            for name in required:assert package.read('assets/'+name)==(ROOT/'app'/name).read_bytes(),name
            assert pattern.encode('ascii') in package.read('classes.dex'),'Shipped native policy differs from tested source'
        proof['apk']=str(args.apk);proof['apk_sha256']=hashlib.sha256(args.apk.read_bytes()).hexdigest()
    target=directory/('packaged_verification.json' if args.apk else 'source_verification.json')
    target.write_text(json.dumps(proof,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print('ANDROID_NATIVE_ASSETS_RESULT: PASS')

if __name__=='__main__':main()
