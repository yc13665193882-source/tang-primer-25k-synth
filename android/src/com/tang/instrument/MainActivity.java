package com.tang.instrument;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.util.Base64;
import android.webkit.*;
import android.view.View;
import android.view.WindowInsets;
import android.widget.FrameLayout;
import android.widget.ImageView;
import java.io.*;
import java.net.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import org.json.JSONObject;

/** Native permissions/GATT/file/HTTPS adapter; music business stays in app.js. */
@SuppressWarnings("deprecation")
public final class MainActivity extends Activity {
    private static final String ORIGIN="https://appassets.androidplatform.net/assets/";
    private WebView web;
    private ImageView launchCover;
    private BleClient ble;
    private RecordingBridge recordings;
    private final ExecutorService files=Executors.newSingleThreadExecutor();
    private final ExecutorService downloads=Executors.newSingleThreadExecutor();
    private final java.util.concurrent.atomic.AtomicBoolean downloadPending=new java.util.concurrent.atomic.AtomicBoolean();
    private ValueCallback<Uri[]> fileSelection;
    private String pendingSession;
    private byte[] pendingSave;
    private boolean destroyed;

    @Override public void onCreate(Bundle saved){
        setTheme(getResources().getIdentifier("TangAppTheme","style",getPackageName()));
        super.onCreate(saved);web=new WebView(this);
        FrameLayout content=new FrameLayout(this);
        content.addView(web,new FrameLayout.LayoutParams(-1,-1));
        launchCover=new ImageView(this);launchCover.setScaleType(ImageView.ScaleType.CENTER);
        launchCover.setImageDrawable(getDrawable(getResources().getIdentifier("launch_brand","drawable",getPackageName())));
        launchCover.setBackgroundColor(android.graphics.Color.rgb(17,17,17));
        launchCover.setContentDescription("Tang 乐器启动封面");
        content.addView(launchCover,new FrameLayout.LayoutParams(-1,-1));setContentView(content);
        web.setBackgroundColor(android.graphics.Color.rgb(250,250,250));
        web.setOnApplyWindowInsetsListener((v,insets)->{
            v.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());
            return insets.consumeSystemWindowInsets();
        });
        WebSettings settings=web.getSettings();settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);settings.setAllowContentAccess(true);
        // The trusted packaged page must reach the user's local ws:// ESP.
        // All navigations/resources remain confined to our packaged origin.
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_ALWAYS_ALLOW);
        web.setWebViewClient(new WebViewClient(){
            @Override public void onPageCommitVisible(WebView view,String url){dismissLaunchCover();}
            @Override public void onReceivedError(WebView view,WebResourceRequest request,WebResourceError error){if(request.isForMainFrame())dismissLaunchCover();}
            @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest request){
                return !request.getUrl().toString().startsWith(ORIGIN);
            }
            @Override public WebResourceResponse shouldInterceptRequest(WebView view,WebResourceRequest request){
                String url=request.getUrl().toString();
                if(!url.startsWith(ORIGIN))return denied();
                String name=request.getUrl().getPath().substring("/assets/".length());
                if(!name.matches("(?:index\\.html|app\\.js|c_comm\\.js|score_import\\.js|score_document\\.js|preset_catalog\\.js|challenge\\.js|score_catalog\\.js|score_library\\.js|recording_library\\.js|vendor/osmd-2\\.2\\.1\\.min\\.js|vendor/osmd-LICENSE\\.txt|style\\.css|scores/[^/]+\\.fsc)"))return denied();
                try{
                    String mime=name.endsWith(".html") ? "text/html" : name.endsWith(".js") ? "application/javascript" : name.endsWith(".css") ? "text/css" : "application/octet-stream";
                    return new WebResourceResponse(mime,"UTF-8",getAssets().open(name));
                }catch(IOException error){return denied();}
            }
        });
        web.setWebChromeClient(new WebChromeClient(){
            @Override public boolean onShowFileChooser(WebView view,ValueCallback<Uri[]> callback,FileChooserParams params){
                if(fileSelection!=null)fileSelection.onReceiveValue(null);
                fileSelection=callback;
                Intent select=new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
                startActivityForResult(select,20);return true;
            }
        });
        ble=new BleClient(this,this::nativeEvent);
        recordings=new RecordingBridge(this,(kind,value,ticket)->nativeEvent("",kind,value,ticket));
        web.addJavascriptInterface(new Bridge(),"TangNative");
        web.loadUrl(ORIGIN+"index.html");
    }
    private void dismissLaunchCover(){
        if(launchCover!=null){((android.view.ViewGroup)launchCover.getParent()).removeView(launchCover);launchCover=null;}
    }
    private WebResourceResponse denied(){return new WebResourceResponse("text/plain","UTF-8",403,"Blocked",null,new ByteArrayInputStream(new byte[0]));}
    private void nativeEvent(String session,String kind,String value,int ticket){
        if(destroyed)return;
        try{
            JSONObject event=new JSONObject().put("session",session).put("kind",kind).put("value",value).put("ticket",ticket);
            String script="if(window.CCommNativeEvent)window.CCommNativeEvent("+event.toString()+");";
            runOnUiThread(()->{if(!destroyed)web.evaluateJavascript(script,null);});
        }catch(Exception ignored){}
    }
    private void openBle(String session){
        String[] required=Build.VERSION.SDK_INT>=31 ? new String[]{Manifest.permission.BLUETOOTH_SCAN,Manifest.permission.BLUETOOTH_CONNECT} : new String[]{Manifest.permission.ACCESS_FINE_LOCATION};
        boolean missing=false;for(String permission:required)if(checkSelfPermission(permission)!=PackageManager.PERMISSION_GRANTED)missing=true;
        if(missing){pendingSession=session;requestPermissions(required,10);return;}
        ble.open(session);
    }
    @Override public void onRequestPermissionsResult(int request,String[] permissions,int[] grants){
        super.onRequestPermissionsResult(request,permissions,grants);
        if(request==10 && pendingSession!=null){
            String id=pendingSession;pendingSession=null;
            for(int result:grants)if(result!=PackageManager.PERMISSION_GRANTED){nativeEvent(id,"error","需要附近设备权限才能连接蓝牙。",0);nativeEvent(id,"close","",0);return;}
            if(grants.length==0){nativeEvent(id,"close","",0);return;}ble.open(id);
        }
    }
    private final class Bridge {
        @JavascriptInterface public void openScoreBrowser(String address){runOnUiThread(()->startActivityForResult(new Intent(MainActivity.this,ScoreBrowserActivity.class).putExtra("url",address),23));}
        @JavascriptInterface public void openWifiSettings(){runOnUiThread(()->startActivity(new Intent(android.provider.Settings.ACTION_WIFI_SETTINGS)));}
        @JavascriptInterface public void networkRead(String id,int ticket){runOnUiThread(()->ble.network(id,ticket,null));}
        @JavascriptInterface public void networkConfigure(String id,int ticket,String command){runOnUiThread(()->ble.network(id,ticket,command));}
        @JavascriptInterface public void recordingBegin(int ticket,String id,String name,int rate,String source){recordings.begin(ticket,id,name,rate,source);}
        @JavascriptInterface public void recordingAppend(String id,String data){recordings.append(id,data);}
        @JavascriptInterface public void recordingFinish(int ticket,String id,String stats){recordings.finish(ticket,id,stats);}
        @JavascriptInterface public void recordingList(int ticket){recordings.list(ticket);}
        @JavascriptInterface public void recordingRename(int ticket,String id,String name){recordings.rename(ticket,id,name);}
        @JavascriptInterface public void recordingPlay(int ticket,String id){recordings.play(ticket,id);}
        @JavascriptInterface public void recordingPause(){recordings.pause();}
        @JavascriptInterface public void recordingStop(){recordings.stop();}
        @JavascriptInterface public void recordingSeek(int milliseconds){recordings.seek(milliseconds);}
        @JavascriptInterface public void recordingExport(int ticket,String id){recordings.export(ticket,id);}
        @JavascriptInterface public void bleOpen(String id){runOnUiThread(()->openBle(id));}
        @JavascriptInterface public void bleClose(String id){runOnUiThread(()->{if(id.equals(pendingSession))pendingSession=null;ble.close(id);});}
        @JavascriptInterface public void bleSend(String id,int ticket,String encoded){
            if(encoded==null || encoded.length()>700){nativeEvent(id,"error","蓝牙帧超过上限。",ticket);return;}
            try{byte[] bytes=Base64.decode(encoded,Base64.DEFAULT);runOnUiThread(()->ble.send(id,ticket,bytes));}
            catch(IllegalArgumentException error){nativeEvent(id,"error","蓝牙帧编码无效。",ticket);}
        }
        @JavascriptInterface public void saveFile(String name,String mime,String encoded){
            if(encoded==null || encoded.length()>6000000){nativeEvent("","file-error","导出文件过大。",0);return;}
            try{
                byte[] data=Base64.decode(encoded,Base64.DEFAULT);
                runOnUiThread(()->{
                    if(pendingSave!=null){nativeEvent("","file-error","请先完成当前文件保存。",0);return;}
                    pendingSave=data;
                    Intent intent=new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType(mime==null ? "application/octet-stream" : mime).putExtra(Intent.EXTRA_TITLE,name.replaceAll("[/\\\\]","_"));
                    startActivityForResult(intent,21);
                });
            }catch(IllegalArgumentException error){nativeEvent("","file-error","导出数据无效。",0);}
        }
        @JavascriptInterface public void downloadHttps(int ticket,String address){
            if(!downloadPending.compareAndSet(false,true)){nativeEvent("","download-error","已有下载正在进行，请稍后重试。",ticket);return;}
            downloads.execute(()->{
                try{
                    byte[] data=fetchHttps(address);
                    nativeEvent("","download",Base64.encodeToString(data,Base64.NO_WRAP),ticket);
                }catch(Exception error){nativeEvent("","download-error",error.getMessage(),ticket);}
                finally{downloadPending.set(false);}
            });
        }
    }
    private static byte[] fetchHttps(String address)throws IOException {
        URL url=new URL(address);
        long deadline=android.os.SystemClock.elapsedRealtime()+30000;
        for(int redirect=0;redirect<4;redirect++){
            if(!"https".equals(url.getProtocol()) || url.getUserInfo()!=null)throw new IOException("曲谱地址必须为 HTTPS。");
            HttpURLConnection connection=(HttpURLConnection)url.openConnection();
            connection.setInstanceFollowRedirects(false);connection.setConnectTimeout(15000);connection.setReadTimeout(15000);
            connection.setRequestProperty("User-Agent","TangInstrument/1.25");
            String cookie=android.webkit.CookieManager.getInstance().getCookie(url.toString());if(cookie!=null)connection.setRequestProperty("Cookie",cookie);
            try{
                if(android.os.SystemClock.elapsedRealtime()>deadline)throw new IOException("下载超时，请重试。");
                int code=connection.getResponseCode();
                if(code>=300 && code<400){String target=connection.getHeaderField("Location");if(target==null)throw new IOException("下载重定向缺少地址。");url=new URL(url,target);continue;}
                if(code!=200)throw new IOException("曲谱下载失败，HTTP "+code);
                if(connection.getContentLengthLong()>1048576)throw new IOException("曲谱文件超过 1 MiB。");
                try(InputStream input=connection.getInputStream();ByteArrayOutputStream output=new ByteArrayOutputStream()){
                    byte[] buffer=new byte[4096];int count;
                    while((count=input.read(buffer))!=-1){if(android.os.SystemClock.elapsedRealtime()>deadline)throw new IOException("下载超时，请重试。");if(output.size()+count>1048576)throw new IOException("曲谱文件超过 1 MiB。");output.write(buffer,0,count);}
                    return output.toByteArray();
                }
            }finally{connection.disconnect();}
        }
        throw new IOException("下载重定向次数过多。");
    }
    @Override protected void onActivityResult(int request,int result,Intent data){
        super.onActivityResult(request,result,data);
        Uri uri=result==RESULT_OK && data!=null ? data.getData() : null;
        if(request==23){nativeEvent("",result==RESULT_OK&&data!=null?"score-picked":"score-browser-closed",result==RESULT_OK&&data!=null?data.getStringExtra("url"):"",0);}
        if(request==20 && fileSelection!=null){fileSelection.onReceiveValue(uri==null ? null : new Uri[]{uri});fileSelection=null;}
        if(request==22)recordings.exported(uri);
        if(request==21){
            byte[] bytes=pendingSave;pendingSave=null;
            if(uri!=null && bytes!=null)files.execute(()->{
                try(OutputStream output=getContentResolver().openOutputStream(uri)){
                    if(output==null)throw new IOException("无法写入所选文件。");output.write(bytes);nativeEvent("","file-saved","文件已保存。",0);
                }catch(IOException error){nativeEvent("","file-error",error.getMessage(),0);}
            });
        }
    }
    @Override public void onBackPressed(){if(web.canGoBack())web.goBack();else super.onBackPressed();}
    @Override protected void onDestroy(){destroyed=true;if(ble!=null)ble.close();if(recordings!=null)recordings.close();if(fileSelection!=null)fileSelection.onReceiveValue(null);files.shutdown();downloads.shutdownNow();web.removeJavascriptInterface("TangNative");web.destroy();super.onDestroy();}
}
