package com.tang.instrument;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.regex.Pattern;

/** Execute the actual MainActivity filename policy against packaged assets. */
public final class NativeAssetPolicyTest {
    public static void main(String[] args) throws Exception {
        String regex=new String(Files.readAllBytes(Paths.get(args[0])),StandardCharsets.UTF_8);
        int checks=0;
        for(int i=1;i<args.length;i++) {
            checks++;
            if(!Pattern.matches(regex,args[i]))throw new AssertionError("Packaged resource blocked: "+args[i]);
        }
        for(String denied:new String[]{"missing.js","../app.js","scores/x.js","https://example.test/app.js"}) {
            checks++;
            if(Pattern.matches(regex,denied))throw new AssertionError("Unexpected resource allowed: "+denied);
        }
        System.out.println("ANDROID_NATIVE_ASSET_POLICY: PASS checks="+checks);
    }
}
