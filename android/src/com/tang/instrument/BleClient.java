package com.tang.instrument;

import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.*;
import android.bluetooth.le.*;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.UUID;

/** One GATT connection; callbacks are serialized on the main looper. */
@SuppressWarnings("deprecation")
final class BleClient {
    interface Listener { void event(String session,String kind,String value,int ticket); }
    private static final UUID SERVICE=uuid(1),CONFIG=uuid(2),STATUS=uuid(3),WRITE=uuid(4),NOTIFY=uuid(5);
    private static final UUID CCCD=UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private static UUID uuid(int n){return UUID.fromString(String.format("f5c0000%d-1b3e-4a72-9c8d-2e6a7f0b5d10",n));}
    private final Activity activity;
    private final Listener listener;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final ArrayList<BluetoothDevice> found=new ArrayList<>();
    private final ArrayDeque<Send> queue=new ArrayDeque<>();
    private final BleFrames.Reassembler receiver=new BleFrames.Reassembler();
    private BluetoothLeScanner scanner;
    private ScanCallback scanCallback;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic write;
    private BluetoothGattCharacteristic config,statusRead;
    private String session="";
    private int attempt,mtu=23;
    private boolean opened,writing;
    private Runnable deadline;
    private AlertDialog chooser;
    private static final class Send {
        final byte[][] parts;final int ticket;
        int kind;
        int next;
        Send(byte[] frame,int mtu,int ticket){parts=BleFrames.fragment(frame,mtu);this.ticket=ticket;}
        Send(byte[] value,int ticket,boolean read){parts=new byte[][]{value};this.ticket=ticket;kind=read?2:1;}
    }
    BleClient(Activity a,Listener l){activity=a;listener=l;}
    private void event(String kind,String value,int ticket){listener.event(session,kind,value,ticket);}
    private void status(String text){event("progress",text,0);}
    private void timeout(String why,int ms){
        if(deadline!=null)main.removeCallbacks(deadline);
        final int token=attempt;
        deadline=()->{if(token==attempt)fail(why);};main.postDelayed(deadline,ms);
    }
    private void cancelTimeout(){if(deadline!=null)main.removeCallbacks(deadline);deadline=null;}
    void open(String id){
        close();session=id;attempt++;
        BluetoothManager manager=(BluetoothManager)activity.getSystemService(Activity.BLUETOOTH_SERVICE);
        BluetoothAdapter adapter=manager==null ? null : manager.getAdapter();
        if(adapter==null || !adapter.isEnabled()){fail("请先打开手机蓝牙，再重试连接。");return;}
        scanner=adapter.getBluetoothLeScanner();found.clear();final int token=attempt;
        if(scanner==null){fail("手机蓝牙扫描不可用。");return;}
        status("正在扫描 FPGA-Instr…");
        scanCallback=new ScanCallback(){
            @Override public void onScanResult(int type,ScanResult result){main.post(()->{
                if(token!=attempt)return;
                String name=result.getScanRecord()==null ? null : result.getScanRecord().getDeviceName();
                if(!"FPGA-Instr".equals(name) || found.contains(result.getDevice()))return;
                found.add(result.getDevice());status("已找到 "+found.size()+" 台乐器，扫描结束后请选择。");
            });}
            @Override public void onScanFailed(int error){main.post(()->{if(token==attempt)fail("蓝牙扫描失败："+error);});}
        };
        try{scanner.startScan(null,new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),scanCallback);}
        catch(SecurityException error){fail("缺少附近设备权限，请在系统设置中允许。");return;}
        main.postDelayed(()->{
            if(token!=attempt)return;stopScan();
            if(found.isEmpty()){fail("未发现 FPGA-Instr。请检查 ESP 电源、固件和附近设备权限。");return;}
            String[] names=new String[found.size()];
            for(int i=0;i<names.length;i++)names[i]="FPGA-Instr · "+found.get(i).getAddress();
            chooser=new AlertDialog.Builder(activity).setTitle("选择乐器")
                .setItems(names,(dialog,index)->{if(token==attempt)connect(found.get(index));})
                .setOnCancelListener(dialog->{if(token==attempt)fail("已取消连接。");}).show();
        },4000);
    }
    private void stopScan(){
        if(scanner!=null && scanCallback!=null)try{scanner.stopScan(scanCallback);}catch(SecurityException ignored){}
        scanCallback=null;scanner=null;
    }
    private void connect(BluetoothDevice device){
        status("正在连接并协商蓝牙服务…");timeout("蓝牙服务连接超时。",15000);
        gatt=device.connectGatt(activity,false,callback,BluetoothDevice.TRANSPORT_LE);
        if(gatt==null)fail("无法建立蓝牙连接。");
    }
    private final BluetoothGattCallback callback=new BluetoothGattCallback(){
        @Override public void onConnectionStateChange(BluetoothGatt g,int status,int state){main.post(()->{
            if(g!=gatt)return;
            if(status!=BluetoothGatt.GATT_SUCCESS || state==BluetoothProfile.STATE_DISCONNECTED){fail("蓝牙连接已断开（"+status+"）。");return;}
            if(state==BluetoothProfile.STATE_CONNECTED && !g.requestMtu(247) && !g.discoverServices())fail("服务发现启动失败。");
        });}
        @Override public void onMtuChanged(BluetoothGatt g,int value,int status){main.post(()->{
            if(g!=gatt)return;
            if(opened){if(status==0 && value!=mtu)fail("传输中 MTU 改变，请重新连接。");return;}
            mtu=status==0 ? value : 23;
            if(!g.discoverServices())fail("服务发现启动失败。");
        });}
        @Override public void onServicesDiscovered(BluetoothGatt g,int status){main.post(()->{
            if(g!=gatt)return;
            BluetoothGattService service=g.getService(SERVICE);
            if(status!=0 || service==null){fail("ESP 尚未提供乐器蓝牙服务，请下载配套的生产固件。");return;}
            write=service.getCharacteristic(WRITE);BluetoothGattCharacteristic notify=service.getCharacteristic(NOTIFY);
            config=service.getCharacteristic(CONFIG);statusRead=service.getCharacteristic(STATUS);
            BluetoothGattDescriptor cccd=notify==null ? null : notify.getDescriptor(CCCD);
            if(write==null || notify==null || cccd==null || !g.setCharacteristicNotification(notify,true)){
                fail("设备缺少二进制控制或通知特征，请检查固件。");return;
            }
            status("正在订阅设备回应…");
            boolean ok;
            if(Build.VERSION.SDK_INT>=33)ok=g.writeDescriptor(cccd,BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)==BluetoothStatusCodes.SUCCESS;
            else{cccd.setValue(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);ok=g.writeDescriptor(cccd);}
            if(!ok)fail("通知订阅启动失败。");
        });}
        @Override public void onDescriptorWrite(BluetoothGatt g,BluetoothGattDescriptor d,int status){main.post(()->{
            if(g!=gatt || !CCCD.equals(d.getUuid()))return;
            if(status!=0){fail("通知订阅失败："+status);return;}
            cancelTimeout();opened=true;event("open","",0);
        });}
        @Override public void onCharacteristicWrite(BluetoothGatt g,BluetoothGattCharacteristic c,int status){main.post(()->{
            if(g!=gatt || !writing)return;
            Send queued=queue.peek();if(queued==null||!(queued.kind==1?CONFIG:WRITE).equals(c.getUuid()))return;
            cancelTimeout();writing=false;
            if(status!=0){fail("蓝牙写入未完成："+status);return;}
            Send next=queue.peek();
            if(next==null){fail("蓝牙发送状态不一致。");return;}
            next.next++;
            if(next.next==next.parts.length){queue.remove();event(next.kind==1?"network-result":"sent",next.kind==1?"{}":"",next.ticket);}
            pump();
        });}
        @Override public void onCharacteristicRead(BluetoothGatt g,BluetoothGattCharacteristic c,int status){byte[] value=c.getValue();readResult(g,c,value==null?new byte[0]:value.clone(),status);}
        @Override public void onCharacteristicRead(BluetoothGatt g,BluetoothGattCharacteristic c,byte[] value,int status){readResult(g,c,value.clone(),status);}
        @Override public void onCharacteristicChanged(BluetoothGatt g,BluetoothGattCharacteristic c){
            byte[] value=c.getValue();if(value!=null)received(g,c,value.clone());
        }
        @Override public void onCharacteristicChanged(BluetoothGatt g,BluetoothGattCharacteristic c,byte[] value){received(g,c,value.clone());}
    };
    private void readResult(BluetoothGatt g,BluetoothGattCharacteristic c,byte[] value,int status){main.post(()->{
        Send next=queue.peek();if(g!=gatt||!writing||next==null||next.kind!=2||!STATUS.equals(c.getUuid()))return;
        cancelTimeout();writing=false;queue.remove();event(status==0?"network-result":"network-error",status==0?new String(value,java.nio.charset.StandardCharsets.UTF_8):"读取网络状态失败："+status,next.ticket);pump();
    });}
    void network(String id,int ticket,String command){
        if(!id.equals(session)||!opened||config==null||statusRead==null){event("network-error","请先连接乐器蓝牙。",ticket);return;}
        byte[] bytes=command==null?new byte[0]:command.getBytes(java.nio.charset.StandardCharsets.UTF_8);
        if(bytes.length>mtu-3||queue.size()>=8){event("network-error","蓝牙配置通道繁忙或 MTU 太小，请重新连接再试。",ticket);return;}
        queue.add(new Send(bytes,ticket,command==null));pump();
    }
    private void received(BluetoothGatt g,BluetoothGattCharacteristic c,byte[] value){main.post(()->{
        if(g!=gatt || !opened || !NOTIFY.equals(c.getUuid()))return;
        try{
            byte[] frame=receiver.accept(value,mtu,SystemClock.elapsedRealtime());
            if(frame!=null)event("data",android.util.Base64.encodeToString(frame,android.util.Base64.NO_WRAP),0);
        }catch(IllegalArgumentException error){fail("蓝牙回应损坏："+error.getMessage());}
    });}
    void send(String id,int ticket,byte[] frame){
        if(!id.equals(session))return;
        if(!opened || queue.size()>=8){fail("蓝牙未连接或发送队列已满。");return;}
        try{queue.add(new Send(frame,mtu,ticket));pump();}
        catch(IllegalArgumentException error){fail("发送帧无效："+error.getMessage());}
    }
    private void pump(){
        if(writing || !opened || queue.isEmpty())return;
        Send next=queue.peek();byte[] value=next.parts[next.next];writing=true;
        timeout("蓝牙分片写入超时，请重新连接。",1000);
        boolean ok;
        if(next.kind==2){ok=gatt.readCharacteristic(statusRead);}
        else{
            BluetoothGattCharacteristic target=next.kind==1?config:write;
            if(Build.VERSION.SDK_INT>=33)ok=gatt.writeCharacteristic(target,value,BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)==BluetoothStatusCodes.SUCCESS;
            else{target.setWriteType(BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);target.setValue(value);ok=gatt.writeCharacteristic(target);}
        }
        if(!ok)fail("蓝牙写入忙或已断开。");
    }
    private void fail(String why){event("error",why,0);close();}
    void close(){
        String old=session;attempt++;cancelTimeout();stopScan();
        if(chooser!=null){chooser.setOnCancelListener(null);chooser.dismiss();chooser=null;}
        BluetoothGatt oldGatt=gatt;gatt=null;opened=false;writing=false;mtu=23;write=null;
        queue.clear();receiver.reset();
        if(oldGatt!=null){oldGatt.disconnect();oldGatt.close();}
        if(!old.isEmpty()){event("close","",0);session="";}
    }
    void close(String id){if(id.equals(session))close();}
}
