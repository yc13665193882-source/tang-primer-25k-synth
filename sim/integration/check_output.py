from pathlib import Path
import sys,re,struct,binascii,math,json
out=Path.cwd()
lines=Path(sys.argv[1]).read_text(encoding='utf-8-sig',errors='replace')
source={int(a):int(b) for a,b in (line.split(',') for line in (out/'record_source.csv').read_text().splitlines())}
actual={};blocks=0;status=[]
for hx in re.findall(r'FULL_WIRE_HEX ([0-9a-f]+)',lines):
    raw=bytes.fromhex(hx);n=int.from_bytes(raw[6:8],'little')
    assert len(raw)==n+10 and raw[:3]==b'\xa5\x5a\x01'
    assert binascii.crc_hqx(raw[2:-2],0xffff)==int.from_bytes(raw[-2:],'little')
    p=raw[8:-2]
    if raw[3]==0x62:
        block,first=struct.unpack_from('<II',p);assert block==blocks;blocks+=1
        assert (n-8)%2==0 and 1<=(n-8)//2<=250
        for j,value in enumerate(struct.unpack('<'+'h'*((n-8)//2),p[8:])):
            assert first+j not in actual;actual[first+j]=value
    elif raw[3]==0x63:raise AssertionError('unexpected gap in bounded CTS stall')
    elif raw[3]==0x11:
        i=0;tags={}
        while i<len(p):
            tag,size=p[i:i+2];assert i+2+size<=len(p);tags[tag]=p[i+2:i+2+size];i+=2+size
        assert len(p)==70 and tags[2]==b'\x08\x01' and len(tags[14])==4 and len(tags[15])==4
        assert int.from_bytes(tags[10],'little')==4095 and int.from_bytes(tags[11],'little')==127
        status.append(tags)
assert len(source)>700 and source==actual, (len(source),len(actual))
samples=[int(s) for s in (out/'i2s_id6.csv').read_text().splitlines()];assert len(samples)==9600
def magnitude(freq):
    a=2*math.pi*freq/48000
    return 2/len(samples)*abs(sum(v*complex(math.cos(a*i),-math.sin(a*i)) for i,v in enumerate(samples)))
peaks=[]
for i in range(256):
    freq=400+20*i;mag=magnitude(freq)
    noise=max(magnitude(freq-5),magnitude(freq+5))
    assert mag>100 and mag>noise*3,(i,freq,mag,noise)
    peaks.append(dict(frequency_hz=freq,amplitude=mag,adjacent_bin=noise))
report=dict(Status='PASS',RecordedSamples=len(actual),AudioPackets=blocks,StatusFrames=len(status),
            I2SSamples=len(samples),IndependentPeaks=len(peaks),MinimumPeak=min(p['amplitude'] for p in peaks),Peaks=peaks)
(out/'output_verification.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
print(f"C_U1_OUTPUT_RESULT: PASS actual_FIR_samples={len(actual)} physical_I2S_peaks={len(peaks)}")
