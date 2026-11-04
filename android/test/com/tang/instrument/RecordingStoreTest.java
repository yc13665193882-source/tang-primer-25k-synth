package com.tang.instrument;
import java.io.*;
import java.nio.file.*;
import java.util.*;
public final class RecordingStoreTest {
    private static int checks;
    private static void check(boolean result,String name){checks++;if(!result)throw new AssertionError(name);}
    public static void main(String[] args)throws Exception {
        File dir=Files.createTempDirectory(Paths.get(args[0]).getParent(),"store-test-").toFile();
        byte[] pcm=Files.readAllBytes(Paths.get(args[0])),expected=Files.readAllBytes(Paths.get(args[1]));
        RecordingStore store=new RecordingStore(dir);store.begin("recording-0001","中文作品",16000,"simulated");
        store.append("recording-0001",pcm);
        Map<String,String> stats=new HashMap<>();stats.put("complete","false");stats.put("samples",Integer.toString(pcm.length/2));stats.put("gap_events","1");
        Properties p=store.finish("recording-0001",stats);check(Arrays.equals(Files.readAllBytes(store.wav("recording-0001").toPath()),expected),"bit-exact WAV vs JS canonical assembler");
        check(p.getProperty("interrupted").equals("false"),"gaps differ from interruption");
        check(store.exportName("recording-0001").startsWith("simulated_incomplete_中文作品"),"honest export name");
        store.rename("recording-0001","新名称/作品");check(store.exportName("recording-0001").contains("新名称_作品"),"rename safe export");
        store.close();store=new RecordingStore(dir);check(store.list().size()==1,"reopen local library");
        store.begin("recording-0002","中断",16000,"fpga");store.append("recording-0002",pcm);store.close();
        check(store.list().size()==2,"close preserves partial");
        store.begin("recording-0003","崩溃恢复",16000,"fpga");store.append("recording-0003",pcm);
        // Recreate the on-disk crash shape after releasing the Windows file handle.
        store.close();Files.move(new File(dir,"recording-0003.wav").toPath(),new File(dir,"recording-0003.part").toPath());
        RecordingStore recovered=new RecordingStore(dir);check(recovered.list().size()==3,"crash .part recovery");
        check(recovered.list().stream().anyMatch(row->row.getProperty("id").equals("recording-0003")&&row.getProperty("interrupted").equals("true")),"recovery explicit interruption");
        check(Files.size(recovered.wav("recording-0003").toPath())==pcm.length+44,"recovery WAV size");
        try{store.wav("../../secret");throw new AssertionError("path");}catch(IOException e){checks++;}
        check(recovered.list().stream().anyMatch(row->row.getProperty("title").equals("新名称/作品")),"rename persisted");
        recovered.close();System.out.println("RECORDING_STORE_RESULT: PASS checks="+checks+" byte-exact WAV, rename, private files, interruption/recovery");
    }
}
