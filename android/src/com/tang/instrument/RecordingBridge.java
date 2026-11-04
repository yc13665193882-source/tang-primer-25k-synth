package com.tang.instrument;

import android.app.Activity;
import android.content.Intent;
import android.media.MediaPlayer;
import android.os.Handler;
import android.os.Looper;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;
import org.json.*;

/** Ordered disk writes, private-file playback and streamed system export. */
final class RecordingBridge {
    interface Listener { void event(String kind,String value,int ticket); }
    private final Activity activity;
    private final Listener listener;
    private final ExecutorService io=Executors.newSingleThreadExecutor();
    private RecordingStore store;
    private boolean appendFailed;
    private MediaPlayer player;
    private String playing="";
    private boolean paused;
    private boolean playerReady;
    private final AtomicInteger playbackRequest=new AtomicInteger();
    private final Handler main=new Handler(Looper.getMainLooper());
    private final Runnable progress=new Runnable(){public void run(){
        if(player!=null&&playerReady&&!paused){playState("playing",playing);main.postDelayed(this,500);}
    }};
    private File exporting;
    RecordingBridge(Activity a,Listener l){activity=a;listener=l;}
    private RecordingStore store()throws IOException {
        if(store==null)store=new RecordingStore(new File(activity.getFilesDir(),"recordings"));return store;
    }
    private JSONObject json(Properties p)throws JSONException {
        JSONObject result=new JSONObject();for(String key:p.stringPropertyNames())result.put(key,p.getProperty(key));return result;
    }
    private interface Work { Object run()throws Exception; }
    private void task(int ticket,Work work){io.execute(()->{
        try{listener.event("recording-result",String.valueOf(work.run()),ticket);}
        catch(Exception error){listener.event("recording-error",error.getMessage(),ticket);}
    });}
    void begin(int ticket,String id,String name,int rate,String source){task(ticket,()->{
        store().begin(id,name,rate,source);appendFailed=false;return "{}";
    });}
    void append(String id,String encoded){
        if(encoded==null||encoded.length()>44000)return;
        io.execute(()->{
            if(appendFailed)return;
            try{store().append(id,android.util.Base64.decode(encoded,android.util.Base64.DEFAULT));}
            catch(Exception error){appendFailed=true;listener.event("recording-error","录音写入失败："+error.getMessage(),0);}
        });
    }
    void finish(int ticket,String id,String stats){task(ticket,()->{
        JSONObject value=new JSONObject(stats);Map<String,String> fields=new HashMap<>();
        Iterator<String> keys=value.keys();while(keys.hasNext()){String key=keys.next();fields.put(key,String.valueOf(value.get(key)));}
        if(appendFailed)fields.put("interrupted","true");return json(store().finish(id,fields));
    });}
    void list(int ticket){task(ticket,()->{
        JSONArray entries=new JSONArray();for(Properties p:store().list())entries.put(json(p));return entries;
    });}
    void rename(int ticket,String id,String title){task(ticket,()->json(store().rename(id,title)));}
    void play(int ticket,String id){final int request=playbackRequest.incrementAndGet();task(ticket,()->{
        File file=store().wav(id);
        activity.runOnUiThread(()->{
            if(request!=playbackRequest.get())return;
            if(player!=null&&id.equals(playing)){
                if(playerReady&&paused){paused=false;player.start();playState("playing",id);main.removeCallbacks(progress);main.postDelayed(progress,500);}
                return;
            }
            stopPlayer();MediaPlayer next=new MediaPlayer();player=next;playing=id;
            try(FileInputStream stream=new FileInputStream(file)){
                next.setDataSource(stream.getFD());
                next.setOnPreparedListener(p->{if(player==p){playerReady=true;p.start();playState("playing",id);main.postDelayed(progress,500);}});
                next.setOnCompletionListener(p->{if(player==p){paused=true;main.removeCallbacks(progress);playState("ended",id);}});
                next.setOnErrorListener((p,what,extra)->{if(player==p){stopPlayer();playState("error",id);}return true;});
                next.setOnSeekCompleteListener(p->{if(player==p){playState(paused?"paused":"playing",id);main.removeCallbacks(progress);if(!paused)main.postDelayed(progress,500);}});
                next.prepareAsync();
            }catch(Exception error){stopPlayer();playState("error",id);listener.event("recording-error","无法播放："+error.getMessage(),0);}
        });return "{}";
    });}
    void pause(){playbackRequest.incrementAndGet();activity.runOnUiThread(()->{
        String id=playing;if(player==null)return;
        if(!playerReady){stopPlayer();playState("paused",id);return;}
        if(!paused){player.pause();paused=true;main.removeCallbacks(progress);playState("paused",id);}
    });}
    void stop(){playbackRequest.incrementAndGet();activity.runOnUiThread(()->{String id=playing;stopPlayer();playState("stopped",id);});}
    void seek(int milliseconds){activity.runOnUiThread(()->{
        if(player==null||!playerReady)return;
        main.removeCallbacks(progress);player.seekTo(Math.max(0,Math.min(milliseconds,player.getDuration())));
    });}
    private void playState(String state,String id){
        int position=0,duration=0;
        if(player!=null&&playerReady)try{position=player.getCurrentPosition();duration=player.getDuration();}catch(IllegalStateException ignored){}
        try{listener.event("recording-playback",new JSONObject().put("id",id).put("state",state).put("positionMs",position).put("durationMs",duration).toString(),0);}catch(JSONException ignored){}
    }
    private void stopPlayer(){main.removeCallbacks(progress);if(player!=null){player.release();player=null;}playing="";paused=false;playerReady=false;}
    void export(int ticket,String id){task(ticket,()->{
        File file=store().wav(id);String name=store().exportName(id);
        activity.runOnUiThread(()->{
            if(exporting!=null){listener.event("recording-error","请先完成当前录音导出。",0);return;}
            exporting=file;
            Intent intent=new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("audio/wav").putExtra(Intent.EXTRA_TITLE,name);
            activity.startActivityForResult(intent,22);
        });return "{}";
    });}
    void exported(android.net.Uri uri){
        File file=exporting;exporting=null;if(file==null||uri==null)return;
        task(0,()->{
            try(InputStream input=new FileInputStream(file);OutputStream output=activity.getContentResolver().openOutputStream(uri)){
                if(output==null)throw new IOException("无法写入所选位置");byte[] buffer=new byte[8192];int n;
                while((n=input.read(buffer))!=-1)output.write(buffer,0,n);
            }
            listener.event("recording-exported","WAV 已导出。",0);return "{}";
        });
    }
    void close(){playbackRequest.incrementAndGet();stopPlayer();io.execute(()->{try{if(store!=null)store.close();}catch(IOException ignored){}});io.shutdown();}
}
