package com.tang.instrument;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;

public final class BleFramesTest {
    private static int checks;
    private static void check(boolean condition, String label) {
        checks++; if (!condition) throw new AssertionError(label);
    }
    private static void rejects(Runnable action, String label) {
        boolean rejected = false;
        try { action.run(); } catch (IllegalArgumentException expected) { rejected = true; }
        check(rejected, label);
    }
    private static byte[] frame(int payload) {
        byte[] b = new byte[payload+10]; b[0]=(byte)0xa5;b[1]=0x5a;b[2]=1;b[3]=0x41;
        b[4]=(byte)0xff;b[5]=(byte)0x80;b[6]=(byte)payload;b[7]=(byte)(payload>>8);
        for(int i=8;i<b.length-2;i++)b[i]=(byte)(i*23+7);
        int crc=BleFrames.crc(b,2,b.length-2);b[b.length-2]=(byte)crc;b[b.length-1]=(byte)(crc>>8);
        return b;
    }
    public static void main(String[] args) {
        byte[] standard="123456789".getBytes(StandardCharsets.US_ASCII);
        check(BleFrames.crc(standard,0,standard.length)==0x29b1,"frozen CCITT-FALSE check");
        for(int mtu:new int[]{23,64,247,517})for(int size=0;size<=512;size++) {
            byte[] original=frame(size);byte[][] pieces=BleFrames.fragment(original,mtu);
            BleFrames.Reassembler receiver=new BleFrames.Reassembler();byte[] result=null;
            for(int i=0;i<pieces.length;i++) {
                check(pieces[i].length<=mtu-3,"ATT capacity");
                result=receiver.accept(pieces[i],mtu,i*8L);
                check((result!=null)==(i==pieces.length-1),"deliver only complete frame");
            }
            check(Arrays.equals(original,result),"byte-identical frame for every payload length");
        }
        byte[][] full=BleFrames.fragment(frame(512),23);
        check(full.length==31,"MTU23 max frame uses 31 fragments");
        BleFrames.Reassembler r=new BleFrames.Reassembler();
        rejects(()->r.accept(full[1],23,0),"middle fragment cannot start");
        r.accept(full[0],23,0);rejects(()->r.accept(full[2],23,1),"missing fragment");
        r.accept(full[0],23,0);r.accept(full[1],23,1);
        rejects(()->r.accept(full[1],23,2),"duplicate middle fragment");
        r.accept(full[0],23,0);rejects(()->r.accept(full[1],23,1000),"inter-fragment timeout");
        r.accept(full[0],23,0);r.reset();rejects(()->r.accept(full[1],23,1),"disconnect clears partial");
        byte[] broken=frame(8);broken[8]^=1;rejects(()->BleFrames.fragment(broken,23),"reject corrupt outgoing frame");
        byte[][] corrupt=BleFrames.fragment(frame(8),23);corrupt[0][11]^=1;
        r.accept(corrupt[0],23,0);rejects(()->r.accept(corrupt[1],23,1),"reject corrupt incoming frame");
        byte[][] good=BleFrames.fragment(frame(3),23);
        check(Arrays.equals(r.accept(good[0],23,2),frame(3)),"recover after malformed frame");
        rejects(()->BleFrames.fragment(frame(0),22),"invalid MTU");
        System.out.println("ANDROID_BLE_FRAMES_RESULT: PASS checks="+checks);
    }
}
