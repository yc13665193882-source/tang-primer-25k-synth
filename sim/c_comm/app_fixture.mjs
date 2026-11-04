// DOM/socket fixture for the shipped App. No browser or network is involved.
import fs from 'node:fs';
import vm from 'node:vm';
export function fixture({init = true, resourceAllowed = () => true, clock = false, appFile = 'app/app.js'} = {}) {
  const html = fs.readFileSync('app/index.html', 'utf8'), elements = new Map(), timers = new Map(), sockets = [];
  let timerId = 0;
  let clockMs=25;const deadlines=new Map();
  class Element {
    constructor(tag = 'div') { this.tagName = tag.toUpperCase(); this.children = []; this.listeners = {}; this.dataset = {}; this.textContent = ''; this.value = ''; this.className = ''; this.style = {}; this.disabled = false; }
    set value(value) { this._value=String(value); }
    get value() { return this._value || ''; }
    appendChild(el) { this.children.push(el); return el; }
    removeChild(el) { this.children = this.children.filter(x => x !== el); }
    set innerHTML(text) { this.children = text.startsWith('<svg') ? [new Element('svg')] : []; this.html = text; }
    get innerHTML() { return this.html || ''; }
    get firstElementChild() { return this.children[0] || null; }
    setAttribute(name, value) { this[name] = String(value); }
    getAttribute(name) { return this[name]; }
    addEventListener(name, fn) { (this.listeners[name] ||= []).push(fn); }
    dispatch(name, event = {}) { for (const fn of this.listeners[name] || []) fn.call(this, {target: this, ...event}); }
    click() { if (!this.disabled) this.dispatch('click'); }
    focus() {}
    pause() {}
    removeAttribute(name) { delete this[name]; }
    getElementsByTagName(tag) { return this.children.flatMap(c => [...(c.tagName === tag.toUpperCase() ? [c] : []), ...c.getElementsByTagName(tag)]); }
    getContext() { return {clearRect(){}, fillRect(){}, beginPath(){}, moveTo(){}, lineTo(){}, stroke(){}}; }
  }
  for (const match of html.matchAll(/<(\w+)\b([^>]*\bid="([^"]+)"[^>]*)>/g)) {
    const el = new Element(match[1]); el.id = match[3];
    for (const attr of match[2].matchAll(/([\w-]+)="([^"]*)"/g)) {
      if (attr[1] === 'class') el.className = attr[2]; else el[attr[1]] = attr[2];
    }
    el.checked = /\bchecked\b/.test(match[2]);
    if (match[1] === 'textarea') el.value = html.slice(match.index + match[0].length).split('</textarea>')[0];
    elements.set(el.id, el);
  }
  const tabs = elements.get('tabs');
  for (const match of html.matchAll(/<button\b[^>]*data-tab="([^"]+)"[^>]*>/g)) { const el = new Element('button'); el.dataset.tab = match[1]; tabs.appendChild(el); }
  elements.get('paramTable').appendChild(new Element('tbody'));
  class Socket {
    constructor(url) { this.url = url; this.readyState = 0; this.bufferedAmount = 0; this.sent = []; sockets.push(this); }
    send(bytes) { this.sent.push(new Uint8Array(bytes)); }
    open() { this.readyState = 1; this.onopen(); }
    close() { this.readyState = 3; }
  }
  const document = {readyState:'loading', body:new Element('body'),
    getElementById:id => elements.get(id) || null, createElement:tag => new Element(tag),
    getElementsByClassName:name => [...elements.values()].filter(el => el.className.split(' ').includes(name)),
    addEventListener() {}};
  const stored=new Map();
  const ctx = vm.createContext({console, document, TextEncoder, TextDecoder, Uint8Array, Int16Array, ArrayBuffer, DataView, btoa, atob,
    localStorage:{getItem:key=>stored.get(key)||null,setItem:(key,value)=>stored.set(key,value),removeItem:key=>stored.delete(key)},
    WebSocket:Socket, URL, Blob, performance:{now:()=>clockMs}, location:{protocol:'http:',host:'192.168.4.1'},
    setTimeout:(fn,ms=0)=>{timers.set(++timerId,fn);if(clock)deadlines.set(timerId,clockMs+ms);return timerId;},
    clearTimeout:id=>{timers.delete(id);deadlines.delete(id);},
    setInterval:()=>0, clearInterval(){}, alert(){}, confirm:()=>true});
  for(const name of ['c_comm.js','score_import.js','score_document.js','preset_catalog.js','challenge.js','score_catalog.js','score_library.js','recording_library.js','app.js']) {
    if(resourceAllowed(name))vm.runInContext(fs.readFileSync(name==='app.js'?appFile:'app/'+name,'utf8'),ctx);
  }
  if (init) ctx.init();
  const receive = (type,payload,seq=1) => ctx.link._binary(ctx.CComm.encodeFrame(type,seq,Uint8Array.from(payload),false));
  async function advance(ms){
    if(!clock)throw new Error('virtual clock is not enabled');
    const target=clockMs+ms;let iterations=0;
    for(;;){
      let next=null,due=Infinity;
      for(const [id,time] of deadlines)if(timers.has(id)&&time<due){next=id;due=time;}
      if(next===null || due>target)break;
      if(++iterations>100000)throw new Error('timer loop did not settle');
      clockMs=due;const fn=timers.get(next);timers.delete(next);deadlines.delete(next);fn();await Promise.resolve();
    }
    clockMs=target;await Promise.resolve();
  }
  return {ctx,elements,timers,sockets,P:ctx.CComm,receive,advance};
}
