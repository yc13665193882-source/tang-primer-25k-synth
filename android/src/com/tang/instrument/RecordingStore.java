package com.tang.instrument;

import java.io.*;
import java.nio.file.*;
import java.util.*;

/** File-backed canonical PCM; called only on the recording IO executor. */
public final class RecordingStore implements Closeable {
    private final File directory;
    private RandomAccessFile active;
    private Properties current;
    public RecordingStore(File directory)throws IOException {
        this.directory=directory;
        if(!directory.isDirectory()&&!directory.mkdirs())throw new IOException("无法创建录音目录");
        recover();
    }
    private String id(String value)throws IOException {
        if(value==null||!value.matches("[a-zA-Z0-9-]{8,80}"))throw new IOException("录音标识无效");return value;
    }
    private File file(String identity,String suffix)throws IOException{return new File(directory,id(identity)+suffix);}
    public static String title(String value){
        String result=value==null?"":value.replaceAll("[\\p{Cntrl}]"," ").trim();
        return result.isEmpty()?"未命名录音":result.substring(0,Math.min(result.length(),80));
    }
    private Properties metadata(String identity)throws IOException {
        Properties p=new Properties();try(InputStream in=new FileInputStream(file(identity,".properties"))){p.load(in);}return p;
    }
    private void save(Properties p)throws IOException {
        String identity=p.getProperty("id");File temp=file(identity,".properties.tmp");
        try(FileOutputStream output=new FileOutputStream(temp)){p.store(output,"Tang recording");output.getFD().sync();}
        Files.move(temp.toPath(),file(identity,".properties").toPath(),StandardCopyOption.REPLACE_EXISTING);
    }
    public void begin(String identity,String name,int rate,String source)throws IOException {
        id(identity);if(rate!=16000)throw new IOException("不支持的录音采样率");
        if(active!=null)finish(current.getProperty("id"),Collections.singletonMap("interrupted","true"));
        if(file(identity,".part").exists()||file(identity,".wav").exists())throw new IOException("录音已存在");
        current=new Properties();current.setProperty("id",identity);current.setProperty("title",title(name));
        current.setProperty("created",Long.toString(System.currentTimeMillis()));current.setProperty("rate",Integer.toString(rate));
        current.setProperty("source",source==null?"unknown":source);current.setProperty("complete","false");current.setProperty("interrupted","true");
        save(current);active=new RandomAccessFile(file(identity,".part"),"rw");active.write(header(0,rate));
    }
    public void append(String identity,byte[] pcm)throws IOException {
        if(active==null||!identity.equals(current.getProperty("id")))throw new IOException("录音会话已结束");
        if(pcm.length%2!=0||pcm.length>32768)throw new IOException("PCM块大小无效");
        if(active.length()+pcm.length>0xFFFFFFFFL)throw new IOException("WAV文件已达到容量上限");active.write(pcm);
    }
    public Properties finish(String identity,Map<String,String> stats)throws IOException {
        if(active==null||!identity.equals(current.getProperty("id")))throw new IOException("录音会话不匹配");
        Properties p=current;RandomAccessFile output=active;active=null;current=null;
        long bytes=Math.max(0,output.length()-44);bytes-=bytes%2;
        try{output.setLength(44+bytes);output.seek(0);output.write(header(bytes,Integer.parseInt(p.getProperty("rate"))));output.getFD().sync();}finally{output.close();}
        boolean interrupted="true".equals(stats.get("interrupted"));
        for(String key:new String[]{"frames","gap_events","inserted_silence_samples","duplicated_frames","out_of_order_frames","samples"})if(stats.containsKey(key))p.setProperty(key,stats.get(key));
        if(stats.containsKey("samples")&&Long.parseLong(stats.get("samples"))*2!=bytes)interrupted=true;
        p.setProperty("bytes",Long.toString(bytes));p.setProperty("saved_samples",Long.toString(bytes/2));
        p.setProperty("complete",Boolean.toString(!interrupted&&"true".equals(stats.get("complete"))));p.setProperty("interrupted",Boolean.toString(interrupted));
        Files.move(file(identity,".part").toPath(),file(identity,".wav").toPath());save(p);return p;
    }
    private void recover()throws IOException {
        File[] parts=directory.listFiles((dir,name)->name.endsWith(".part"));if(parts==null)return;
        for(File part:parts){
            String identity=part.getName().substring(0,part.getName().length()-5);Properties p;
            try{p=metadata(identity);}catch(IOException error){continue;}
            try(RandomAccessFile output=new RandomAccessFile(part,"rw")){
                long bytes=Math.max(0,output.length()-44);bytes-=bytes%2;output.setLength(bytes+44);output.seek(0);output.write(header(bytes,Integer.parseInt(p.getProperty("rate","16000"))));
                p.setProperty("bytes",Long.toString(bytes));p.setProperty("saved_samples",Long.toString(bytes/2));p.setProperty("complete","false");p.setProperty("interrupted","true");
            }
            Files.move(part.toPath(),file(identity,".wav").toPath());save(p);
        }
    }
    public List<Properties> list()throws IOException {
        ArrayList<Properties> entries=new ArrayList<>();File[] files=directory.listFiles((dir,name)->name.endsWith(".wav"));
        if(files!=null)for(File f:files){try{entries.add(metadata(f.getName().substring(0,f.getName().length()-4)));}catch(IOException ignored){}}
        entries.sort((a,b)->Long.compare(Long.parseLong(b.getProperty("created","0")),Long.parseLong(a.getProperty("created","0"))));return entries;
    }
    public Properties rename(String identity,String name)throws IOException {Properties p=metadata(identity);p.setProperty("title",title(name));save(p);return p;}
    public File wav(String identity)throws IOException {File f=file(identity,".wav");if(!f.isFile())throw new IOException("录音文件不存在");return f;}
    public String exportName(String identity)throws IOException {
        Properties p=metadata(identity);String prefix="simulated".equals(p.getProperty("source"))?"simulated_":"";
        if(!"true".equals(p.getProperty("complete")))prefix+="incomplete_";
        return prefix+p.getProperty("title").replaceAll("[/\\\\:*?\"<>|]","_")+".wav";
    }
    public void close()throws IOException {if(active!=null)finish(current.getProperty("id"),Collections.singletonMap("interrupted","true"));}
    private static byte[] header(long count,int rate){
        byte[] b=new byte[44];System.arraycopy("RIFF".getBytes(java.nio.charset.StandardCharsets.US_ASCII),0,b,0,4);
        System.arraycopy("WAVEfmt ".getBytes(java.nio.charset.StandardCharsets.US_ASCII),0,b,8,8);
        System.arraycopy("data".getBytes(java.nio.charset.StandardCharsets.US_ASCII),0,b,36,4);
        put(b,4,count+36,4);put(b,16,16,4);put(b,20,1,2);put(b,22,1,2);put(b,24,rate,4);put(b,28,rate*2,4);put(b,32,2,2);put(b,34,16,2);put(b,40,count,4);return b;
    }
    private static void put(byte[] b,int offset,long value,int count){for(int i=0;i<count;i++)b[offset+i]=(byte)(value>>>(i*8));}
}
