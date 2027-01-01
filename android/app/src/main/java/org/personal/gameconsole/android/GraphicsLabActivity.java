package org.personal.gameconsole.android;

import android.app.Activity;
import android.app.ActivityManager;
import android.content.Intent;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.provider.OpenableColumns;
import android.view.Gravity;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Independent original model preview; no cartridge asset extraction or map reconstruction. */
public final class GraphicsLabActivity extends Activity {
    private static final int PICK_MODEL=41;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private FrameLayout holder;
    private TextView status;
    private GraphicsSurface surface;
    private Button load;
    private boolean resumed,destroyed;
    private int generation;
    static boolean supported(Context c){ActivityManager m=(ActivityManager)c.getSystemService(Context.ACTIVITY_SERVICE);return m!=null&&m.getDeviceConfigurationInfo().reqGlEsVersion>=0x30000;}
    @Override protected void onCreate(Bundle state){
        super.onCreate(state);
        LinearLayout root=new LinearLayout(this);root.setOrientation(LinearLayout.VERTICAL);root.setBackgroundColor(0xff101b20);root.setFitsSystemWindows(true);root.setPadding(dp(12),dp(8),dp(12),dp(8));
        TextView title=new TextView(this);title.setText("3D Graphics Lab");title.setTextSize(23);title.setTextColor(0xfff0faf7);root.addView(title);
        status=new TextView(this);status.setTextColor(0xff80dcc7);status.setText("Initializing OpenGL ES 3…");status.setPadding(0,dp(4),0,dp(8));root.addView(status);
        holder=new FrameLayout(this);root.addView(holder,new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,0,1));
        LinearLayout row=new LinearLayout(this);row.setGravity(Gravity.CENTER);load=new Button(this);load.setText("Open GLB");load.setAllCaps(false);load.setOnClickListener(v->pick());row.addView(load,new LinearLayout.LayoutParams(0,dp(56),1));
        Button original=new Button(this);original.setText("Test scene");original.setAllCaps(false);original.setOnClickListener(v->show(SceneModel.sample()));row.addView(original,new LinearLayout.LayoutParams(0,dp(56),1));
        Button close=new Button(this);close.setText("Back");close.setAllCaps(false);close.setOnClickListener(v->finish());row.addView(close,new LinearLayout.LayoutParams(0,dp(56),1));root.addView(row);
        TextView note=new TextView(this);note.setText("Drag to orbit. Static, embedded GLB 2.0 triangle models; no skins, animation or game-specific packs yet.");note.setTextColor(0xffa2bbb8);note.setTextSize(12);root.addView(note);
        setContentView(root);
        if(!supported(this)){status.setText("OpenGL ES 3 is not supported on this device. Classic remains available.");load.setEnabled(false);original.setEnabled(false);return;}
        show(SceneModel.sample());
    }
    private int dp(float n){return Math.round(n*getResources().getDisplayMetrics().density);}
    private void show(SceneModel scene){
        if(destroyed)return;
        final int ticket=++generation;
        status.setText("Loading "+scene.name+"…");
        if(surface!=null){if(resumed)surface.onPause();holder.removeView(surface);}
        surface=new GraphicsSurface(this,scene,new GraphicsSurface.Listener(){
            @Override public void ready(){if(!destroyed&&ticket==generation)status.setText(scene.name+" · OpenGL ES 3 · "+scene.parts.size()+" mesh parts");}
            @Override public void failed(String reason){if(!destroyed&&ticket==generation)status.setText("3D unavailable: "+reason+". Try Test scene or return to Classic.");}
        });holder.addView(surface,new FrameLayout.LayoutParams(-1,-1));
        if(!resumed)surface.onPause();
    }
    @Override protected void onResume(){super.onResume();resumed=true;if(surface!=null)surface.onResume();}
    @Override protected void onPause(){resumed=false;if(surface!=null)surface.onPause();super.onPause();}
    @Override protected void onDestroy(){destroyed=true;worker.shutdownNow();super.onDestroy();}
    private void pick(){
        Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE);
        try{startActivityForResult(i,PICK_MODEL);}catch(RuntimeException e){Toast.makeText(this,"File picker unavailable",Toast.LENGTH_LONG).show();}
    }
    @Override protected void onActivityResult(int request,int result,Intent data){super.onActivityResult(request,result,data);
        if(request!=PICK_MODEL||result!=RESULT_OK||data==null||data.getData()==null)return;
        Uri uri=data.getData();load.setEnabled(false);status.setText("Reading local model…");worker.execute(()->{
            try{String name="Imported model";try(Cursor c=getContentResolver().query(uri,new String[]{OpenableColumns.DISPLAY_NAME},null,null,null)){if(c!=null&&c.moveToFirst())name=c.getString(0);}catch(RuntimeException ignored){}
                byte[] bytes;try(InputStream in=getContentResolver().openInputStream(uri)){if(in==null)throw new IOException("File cannot be read");ByteArrayOutputStream out=new ByteArrayOutputStream();byte[] chunk=new byte[65536];int n;while((n=in.read(chunk))!=-1){if(n>GlbReader.MAX_BYTES-out.size())throw new IOException("File exceeds 48 MB");out.write(chunk,0,n);}bytes=out.toByteArray();}
                SceneModel model=GlbReader.read(bytes,name);runOnUiThread(()->{if(!destroyed){load.setEnabled(true);show(model);}});
            }catch(Exception e){runOnUiThread(()->{if(!destroyed){load.setEnabled(true);status.setText("Model not loaded: "+(e.getMessage()==null?e.toString():e.getMessage()));}});}
        });
    }
}
