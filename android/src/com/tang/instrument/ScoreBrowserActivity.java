package com.tang.instrument;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.os.Bundle;
import android.view.inputmethod.EditorInfo;
import android.webkit.*;
import android.widget.*;
import java.util.Locale;

/** One disposable website view. No TangNative interface or device connection. */
public final class ScoreBrowserActivity extends Activity {
    private WebView browser;
    private EditText address;
    private TextView status;
    private boolean returning;
    @Override public void onCreate(Bundle saved) {
        setTheme(getResources().getIdentifier("TangAppTheme","style",getPackageName()));
        super.onCreate(saved);
        LinearLayout root=new LinearLayout(this);root.setOrientation(LinearLayout.VERTICAL);root.setBackgroundColor(Color.WHITE);
        root.setOnApplyWindowInsetsListener((v,insets)->{v.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());return insets.consumeSystemWindowInsets();});
        LinearLayout controls=new LinearLayout(this);
        Button back=new Button(this);back.setText("后退");back.setOnClickListener(v->{if(browser!=null&&browser.canGoBack())browser.goBack();});controls.addView(back,new LinearLayout.LayoutParams(0,-2,1));
        Button close=new Button(this);close.setText("返回乐器");close.setOnClickListener(v->finish());controls.addView(close,new LinearLayout.LayoutParams(0,-2,1));
        Button home=new Button(this);home.setText("曲谱站");home.setOnClickListener(v->navigate("https://www.mutopiaproject.org/browse.html"));controls.addView(home,new LinearLayout.LayoutParams(0,-2,1));root.addView(controls);
        LinearLayout location=new LinearLayout(this);address=new EditText(this);address.setSingleLine(true);address.setTextSize(16);address.setHint("网站地址 https://…");address.setContentDescription("网站地址");address.setInputType(17);address.setImeOptions(EditorInfo.IME_ACTION_GO);
        location.addView(address,new LinearLayout.LayoutParams(0,-2,1));Button go=new Button(this);go.setText("前往");go.setOnClickListener(v->navigate(address.getText().toString()));location.addView(go);root.addView(location);
        address.setOnEditorActionListener((v,action,event)->{if(action==EditorInfo.IME_ACTION_GO){navigate(address.getText().toString());return true;}return false;});
        status=new TextView(this);status.setTextColor(Color.rgb(50,50,50));status.setPadding(16,8,16,8);status.setText("自由浏览网站，点击 MIDI / MusicXML / MXL 文件导入；PDF 不能转成琴键练习。");root.addView(status);
        browser=new WebView(this);root.addView(browser,new LinearLayout.LayoutParams(-1,0,1));setContentView(root);
        WebSettings settings=browser.getSettings();settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setSupportMultipleWindows(false);settings.setJavaScriptCanOpenWindowsAutomatically(false);
        browser.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest request){
                if(!request.isForMainFrame())return false;
                String url=request.getUrl().toString();
                if(!https(url)){status.setText("请使用 HTTPS 网站地址。");return true;}
                if(scoreFile(url)){select(url);return true;}return false;
            }
            @Override public void onPageFinished(WebView view,String url){address.setText(url);}
            @Override public void onReceivedError(WebView view,WebResourceRequest request,WebResourceError error){if(request.isForMainFrame())status.setText("网页未打开，请检查互联网连接或更换网址。ESP 热点本身不提供互联网。");}
            @Override public boolean onRenderProcessGone(WebView view,RenderProcessGoneDetail detail){
                if(browser!=null){((android.view.ViewGroup)browser.getParent()).removeView(browser);browser.destroy();browser=null;}
                finish();return true;
            }
        });
        browser.setDownloadListener((url,agent,disposition,mime,length)->{
            if(length>1048576){status.setText("文件超过 1 MiB，请选择分段曲谱。");return;}
            String filename=URLUtil.guessFileName(url,disposition,mime);
            if(scoreFile(url)||scoreFile(filename)||mime!=null&&(mime.contains("midi")||mime.contains("musicxml")))select(url);
            else status.setText("此文件不能装载。请选择 MIDI、MusicXML、MXL 或 FSC1；PDF、图片和音频不包含可直接装载的音符事件。");
        });
        navigate(getIntent().getStringExtra("url"));
    }
    static boolean https(String value){try{java.net.URI uri=new java.net.URI(value);return "https".equalsIgnoreCase(uri.getScheme())&&uri.getHost()!=null&&uri.getRawUserInfo()==null;}catch(Exception error){return false;}}
    static boolean scoreFile(String value){return value!=null&&value.toLowerCase(Locale.ROOT).split("[?#]",2)[0].matches(".*\\.(mid|midi|xml|musicxml|mxl|fsc)$");}
    private void navigate(String value){
        if(value==null||value.trim().isEmpty())value="https://www.mutopiaproject.org/browse.html";
        value=value.trim();if(!value.contains("://"))value="https://"+value;
        if(!https(value)){status.setText("请输入有效的 HTTPS 网站地址。");return;}
        if(scoreFile(value)){select(value);return;}address.setText(value);browser.loadUrl(value);
    }
    private void select(String url){if(returning)return;if(!https(url)){status.setText("此站使用临时或非 HTTPS 下载链接，请下载到手机后使用文件导入。");return;}returning=true;setResult(RESULT_OK,new Intent().putExtra("url",url));finish();}
    @Override public void onBackPressed(){if(browser!=null&&browser.canGoBack())browser.goBack();else super.onBackPressed();}
    @Override protected void onDestroy(){if(browser!=null){browser.stopLoading();((android.view.ViewGroup)browser.getParent()).removeView(browser);browser.destroy();browser=null;}super.onDestroy();}
}
