/* Frozen challenge snapshot protocol. The phone reads five metadata pages;
 * the full collector remains available for protocol/vector verification.
 * No scoring or note animation runs in the browser. */
(function(root,factory){
  var api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.CChallenge=api;
})(typeof globalThis!=='undefined'?globalThis:this,function(){
  'use strict';
  function query(operation,page,token){
    if(!Number.isInteger(operation)||operation<0||operation>1||!Number.isInteger(page)||page<0||page>15||
       !Number.isInteger(token)||token<0||token>65535||(operation===0&&(page!==0||token!==0)))throw new Error('Invalid challenge query');
    return new Uint8Array([operation,page,token&255,token>>>8]);
  }
  function response(payload){
    if(payload.length!==16||payload[1]>15||payload[0]>7)throw new Error('Invalid challenge page');
    return {status:payload[0],page:payload[1],token:payload[2]|payload[3]<<8,data:payload.slice(4)};
  }
  function word(bytes,offset){return bytes[offset]|bytes[offset+1]<<8;}
  function dword(bytes,offset){return (bytes[offset]|bytes[offset+1]<<8|bytes[offset+2]<<16|bytes[offset+3]<<24)>>>0;}
  function collectSummary(pages){
    if(pages.length!==5)throw new Error('Incomplete challenge results');
    var status=new Uint8Array(32),header,meta,token;
    pages.forEach(function(payload,index){
      var page=response(payload);
      if(page.status!==0||page.page!==index||(index>0&&page.token!==token))throw new Error('Mixed or rejected challenge snapshot');
      token=page.token;
      if(index===0)header=page.data;
      else if(index<4){status.set(page.data.subarray(0,index===3?8:12),(index-1)*12);if(index===3&&page.data.slice(8).some(Boolean))throw new Error('Nonzero status padding');}
      else if(index===4)meta=page.data;
    });
    if(header[0]!==1||header[1]!==16||word(header,10)!==64||word(header,2)!==word(status,2)||word(header,8)!==word(status,4))throw new Error('Challenge schema or session mismatch');
    var phase=status[0],total=word(status,29),points=status[26]|status[27]<<8|status[28]<<16;
    if(phase>6||total>512||points>total*1000||(status[31]&0xe0)||((status[31]>>>1)&7)>4||meta[1]>2||word(meta,10)!==0)throw new Error('Invalid challenge metadata');
    return {token:token,session:word(status,2),generation:word(status,4),deviceFrame:dword(header,4),
      phase:phase,reason:status[1],gridSample:dword(status,6),sample:dword(status,10),
      perfect:word(status,14),good:word(status,16),miss:word(status,18),wrong:word(status,20),
      combo:word(status,22),maxCombo:word(status,24),points:points,total:total,
      score:total?Math.floor(points*100000/(total*1000)):0,pausedEver:!!(status[31]&1),lastGrade:(status[31]>>>1)&7,densityWarning:!!(status[31]&16),
      keymapRevision:meta[0],selection:meta[1],scoreVersion:word(meta,2),bpm:word(meta,4),scale:word(meta,6),ppq:word(meta,8)};
  }
  function collect(pages){
    if(pages.length!==16)throw new Error('Incomplete challenge snapshot');
    var snapshot=collectSummary(pages.slice(0,5)),rows=new Uint16Array(64);
    for(var index=5;index<16;index++){
      var page=response(pages[index]);
      if(page.status!==0||page.page!==index||page.token!==snapshot.token)throw new Error('Mixed or rejected challenge snapshot');
      for(var i=0;i<6;i++){
        var row=(index-5)*6+i,value=word(page.data,i*2);
        if(row<64)rows[row]=value;else if(value)throw new Error('Nonzero grid padding');
      }
    }
    snapshot.rows=rows;return snapshot;
  }
  // The device grid spans a fixed two seconds, 1500 samples per pixel row.
  // Only running/countdown snapshots advance; pause/finish remain frozen.
  function shift(snapshot,ageMs){
    var base=(snapshot.sample-snapshot.gridSample)>>>0;
    return (base+((snapshot.phase===2||snapshot.phase===3)?Math.min(1000,Math.max(0,ageMs))*48:0))/1500;
  }
  return {query:query,response:response,collect:collect,collectSummary:collectSummary,shift:shift};
});
