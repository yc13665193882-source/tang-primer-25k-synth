"""Build the packaged console with official JDK/Android command-line tools, no Gradle."""
from pathlib import Path
import hashlib,json,os,re,shutil,subprocess,sys,zipfile
import xml.etree.ElementTree as ET

ROOT=Path(__file__).resolve().parents[1]
sys.stdout.reconfigure(encoding='utf-8',errors='replace');sys.stderr.reconfigure(encoding='utf-8',errors='replace')
config=ROOT/'build/android_toolchain/paths.json'
if not config.is_file():
    raise SystemExit('Run python scripts/configure_android.py first; see docs/BUILD_SOFTWARE.md')
paths=json.loads(config.read_text('utf-8-sig'))
EXE='.exe' if os.name=='nt' else ''
java=Path(paths['java_home']);tools=Path(paths['build_tools']);jar=Path(paths['android_jar'])
out=ROOT/'build/android_app';out.mkdir(parents=True,exist_ok=True)
# Generated intermediates must never preserve classes/assets removed from source.
# The development signing key and previous APKs deliberately stay outside these dirs.
for name in ('classes','dex','assets'):
    generated=(out/name).resolve()
    if generated.parent!=out.resolve() or generated.name!=name:
        raise ValueError('Generated Android directory escapes build/android_app: '+str(generated))
    if generated.exists():shutil.rmtree(generated)
classes=out/'classes';classes.mkdir(exist_ok=True)
dex=out/'dex';dex.mkdir(exist_ok=True)
manifest=ET.parse(ROOT/'android/AndroidManifest.xml').getroot()
android='{http://schemas.android.com/apk/res/android}'
version_code=int(manifest.attrib[android+'versionCode']);version_name=manifest.attrib[android+'versionName']
web_version=re.search(r'id="appBuild">([^<]+)',(ROOT/'app/index.html').read_text('utf-8')).group(1)
revision=int(web_version.rsplit('-r',1)[1])
if version_name not in (f'1.{revision}-candidate',f'1.{revision}') or version_code!=100+revision:
    raise ValueError('Android and packaged webpage release versions do not agree')
if web_version not in (ROOT/'app/app.js').read_text('utf-8'):
    raise ValueError('Webpage footer and App runtime version do not agree')
env=dict(os.environ,JAVA_HOME=str(java));env['PATH']=str(java/'bin')+os.pathsep+env['PATH']
def run(*args,cwd=ROOT):
    result=subprocess.run([str(x) for x in args],cwd=cwd,env=env,text=True,encoding='utf-8',errors='replace',capture_output=True)
    print(result.stdout,end='');print(result.stderr,end='')
    if result.returncode:raise SystemExit(result.returncode)
run(sys.executable,ROOT/'scripts/check_android_assets.py')
sources=sorted((ROOT/'android/src').rglob('*.java'))
run(java/'bin'/('javac'+EXE),'-encoding','UTF-8','-source','8','-target','8','-Xlint:-options','-classpath',jar,'-d',classes,*sources)
classjar=out/'classes.jar'
with zipfile.ZipFile(classjar,'w',compression=zipfile.ZIP_DEFLATED) as package:
    for p in sorted(classes.rglob('*.class')):package.write(p,p.relative_to(classes).as_posix())
run(java/'bin'/('java'+EXE),'-cp',tools/'lib/d8.jar','com.android.tools.r8.D8','--lib',jar,'--min-api','26','--output',dex,classjar)
base=out/'unsigned.apk'
assets=out/'assets';assets.mkdir(exist_ok=True)
asset_inputs=[ROOT/'app'/name for name in ('index.html','app.js','c_comm.js','score_import.js','score_document.js','preset_catalog.js','challenge.js','style.css','score_catalog.js','score_library.js','recording_library.js','vendor/osmd-2.2.1.min.js','vendor/osmd-LICENSE.txt')]+sorted((ROOT/'app/scores').glob('*.fsc'))
for source in asset_inputs:
    if source.suffix=='.fsc':continue  # Windows aapt2 cannot open these Unicode filenames; ZIP them below.
    target=assets/source.relative_to(ROOT/'app');target.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(source,target)
resource_sources=sorted((ROOT/'android/res').rglob('*.xml'))
compiled_resources=out/'resources.zip'
if compiled_resources.exists():compiled_resources.unlink()
run(tools/('aapt2'+EXE),'compile','--dir',ROOT/'android/res','-o',compiled_resources)
run(tools/('aapt2'+EXE),'link','--manifest',ROOT/'android/AndroidManifest.xml','-I',jar,'-A',assets,'-o',base,compiled_resources)
with zipfile.ZipFile(base,'a',compression=zipfile.ZIP_DEFLATED) as package:
    for p in sorted(dex.glob('classes*.dex')):package.write(p,p.name)
    for source in asset_inputs:
        if source.suffix=='.fsc':package.write(source,'assets/'+source.relative_to(ROOT/'app').as_posix())
aligned=out/'aligned.apk';run(tools/('zipalign'+EXE),'-f','4',base,aligned)
key=out/'development.keystore'
if not key.exists():run(java/'bin'/('keytool'+EXE),'-genkeypair','-keystore',key,'-storepass','android','-keypass','android','-alias','tang-development','-keyalg','RSA','-keysize','2048','-validity','10000','-dname','CN=Tang Instrument Development')
apk=out/f'TangInstrument-r{revision}{"-candidate" if version_name.endswith("-candidate") else ""}.apk'
run(java/'bin'/('java'+EXE),'-jar',tools/'lib/apksigner.jar','sign','--ks',key,'--ks-key-alias','tang-development','--ks-pass','pass:android','--key-pass','pass:android','--out',apk,aligned)
run(java/'bin'/('java'+EXE),'-jar',tools/'lib/apksigner.jar','verify','--verbose',apk)
run(tools/('aapt2'+EXE),'dump','badging',apk)
native_resources=subprocess.run([str(tools/('aapt2'+EXE)),'dump','resources',str(apk)],text=True,encoding='utf-8',capture_output=True,check=True).stdout
for resource in ['TangAppTheme','TangLaunchTheme','ic_launcher','ic_launcher_round','launch_brand','launch_background']:
    if resource not in native_resources:raise ValueError('Missing Android brand resource: '+resource)
(out/'native_resources.txt').write_text(native_resources,'utf-8')
print('ANDROID_BRAND_RESOURCES_RESULT: PASS adaptive launcher, legacy launch and Android 12+ splash themes')
asset_hashes={}
with zipfile.ZipFile(apk) as package:
    for source in asset_inputs:
        name='assets/'+source.relative_to(ROOT/'app').as_posix()
        if package.read(name)!=source.read_bytes():raise ValueError('Packaged App asset differs from source: '+name)
        asset_hashes[name]=hashlib.sha256(package.read(name)).hexdigest()
    if {name for name in package.namelist() if name.startswith('assets/') and not name.endswith('/')}!=set(asset_hashes):
        raise ValueError('APK has unexpected stale assets')
run(sys.executable,ROOT/'scripts/check_android_assets.py','--apk',apk)
inputs=sources+resource_sources+[ROOT/'android/AndroidManifest.xml',Path(__file__),ROOT/'scripts/check_android_assets.py',ROOT/'android/test/com/tang/instrument/NativeAssetPolicyTest.java']+asset_inputs
report={'status':'PASS','apk':str(apk),'bytes':apk.stat().st_size,'sha256':hashlib.sha256(apk.read_bytes()).hexdigest(),
        'web_version':web_version,'version_code':version_code,'version_name':version_name,'packaged_assets':asset_hashes,
        'signing':'development key; not a store release','installed_or_hardware_tested':False,
        'native_assets_verification':str(ROOT/'build/android_assets/packaged_verification.json'),
        'sources':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}}
(out/'verification.json').write_text(json.dumps(report,ensure_ascii=False,indent=2),'utf-8')
print('ANDROID_APK_BUILD_RESULT: PASS')
