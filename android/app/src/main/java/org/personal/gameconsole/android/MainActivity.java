package org.personal.gameconsole.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.Configuration;
import android.database.Cursor;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.OpenableColumns;
import android.util.AtomicFile;
import android.view.Choreographer;
import android.view.Gravity;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.Spinner;
import android.widget.TextView;
import android.widget.Toast;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Comparator;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Independent Android host; one core owner on the main/display thread. */
public final class MainActivity extends Activity {
    private static final int PICK_ROM = 10, EXPORT_SAVE = 11, IMPORT_SAVE = 12;
    private static final int BG = 0xff101b20, PANEL = 0xff193139, INK = 0xfff0faf7, ACCENT = 0xff80dcc7;
    private static final double[] SPEEDS = {1, 1.5, 2, 3, 4};
    private final AudioOutput audio = new AudioOutput();
    private final PlaybackClock clock = new PlaybackClock();
    private final ExecutorService imports = Executors.newSingleThreadExecutor();
    private SharedPreferences prefs;
    private GameScreen screen;
    private FrameLayout displayRegion;
    private GraphicsSurface liveSurface;
    private boolean liveMode;
    private int graphicsGeneration;
    private long nativeTick=-1;
    private TextView title, status;
    private Button speedButton, menuButton;
    private File current;
    private int[] pixels;
    private int width, height, touchHeld, keyHeld, axisHeld, taps;
    private double rate = 60, speed = 1;
    private boolean resumed, running, busy, destroyed, cheats;
    private long lastSave;
    private byte[] exportData;

    private final Choreographer.FrameCallback frameCallback = this::frame;
    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        prefs = getSharedPreferences("console", MODE_PRIVATE);
        buildUi();
        File last = new File(romDir(), prefs.getString("last", ""));
        if (isRom(last)) openGame(last, true);
    }
    @Override protected void onResume() { super.onResume(); resumed = true; if(liveSurface!=null)liveSurface.onResume(); startPlayback(); }
    @Override protected void onPause() { resumed = false; stopPlayback(true); if(liveSurface!=null)liveSurface.onPause(); super.onPause(); }
    @Override protected void onDestroy() {
        destroyed = true;
        stopPlayback(true);
        if (current != null) NativeBridge.close();
        current = null;
        imports.shutdownNow();
        disposeLiveSurface();
        super.onDestroy();
    }
    @Override public void onConfigurationChanged(Configuration config) {
        super.onConfigurationChanged(config);
        clearInput();
        buildUi();
    }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (!focused) clearInput();
    }

    private void startPlayback() {
        if (current == null || !resumed || busy || running || destroyed) return;
        running = true;
        clock.reset();
        NativeBridge.clearAudio();
        if (speed == 1) audio.start();
        lastSave = 0;
        Choreographer.getInstance().postFrameCallback(frameCallback);
    }
    private void stopPlayback(boolean persist) {
        running = false;
        Choreographer.getInstance().removeFrameCallback(frameCallback);
        audio.stop();
        if (current != null) NativeBridge.clearAudio();
        clearInput();
        if (persist && current != null) saveResume(false);
    }
    private void clearInput() { touchHeld = keyHeld = axisHeld = taps = 0; }
    private void frame(long nanos) {
        if (!running || current == null) return;
        int due = clock.due(nanos, rate, speed);
        if (due > 0) {
            nativeTick=NativeBridge.frame(touchHeld | keyHeld | axisHeld, taps, due, pixels);
            taps = 0;
            if(liveSurface!=null)liveSurface.present(width,height,pixels,nativeTick);
            else screen.show(pixels);
        }
        if (lastSave == 0) lastSave = nanos;
        if (nanos-lastSave > 45_000_000_000L) { saveResume(false); lastSave = nanos; }
        if (running) Choreographer.getInstance().postFrameCallback(frameCallback);
    }
    private void setSpeed(double next) {
        if (next == speed) return;
        stopPlayback(false);
        speed = next;
        updateLabels();
        startPlayback();
    }
    private void openGame(File rom, boolean resume) {
        setLiveMode(false);nativeTick=-1;
        stopPlayback(true);
        if (current != null) NativeBridge.close();
        current = null; pixels = null; width = height = 0; screen.configure(0,0);
        try {
            if (!isRom(rom) || !NativeBridge.recognizes(rom.getAbsolutePath()) ||
                    NativeBridge.boot(rom.getAbsolutePath(), batteryFile(rom).getAbsolutePath()) <= 0)
                throw new IOException("This cartridge is unsupported or could not be opened.");
            width = NativeBridge.width(); height = NativeBridge.height(); rate = NativeBridge.rate();
            if (width <= 0 || height <= 0 || width > 256 || height > 224) throw new IOException("Invalid core video dimensions.");
            if (!Double.isFinite(rate) || rate < 20 || rate > 150) rate = 60;
            current = rom;
            pixels = new int[width*height];
            screen.configure(width,height);
            speed = 1; cheats = false;
            if (resume && stateFile(rom).isFile()) {
                try (InputStream input = new FileInputStream(stateFile(rom))) {
                    if (!NativeBridge.restoreState(readBounded(input, 32*1024*1024)))
                        toast("Resume state incompatible; opened cartridge normally.");
                } catch (IOException e) { toast("Resume state unavailable; opened cartridge normally."); }
            }
            prefs.edit().putString("last", rom.getName()).apply();
        } catch (IOException | RuntimeException e) {
            NativeBridge.close(); current = null; pixels = null; width = height = 0;
            prefs.edit().remove("last").apply();
            screen.configure(0,0);
            showError("Could not open cartridge", e);
        }
        updateLabels();
        startPlayback();
    }
    private void saveResume(boolean show) {
        if (current == null) return;
        try {
            byte[] data = NativeBridge.saveState();
            if (data == null) throw new IOException("Core did not return a state.");
            atomicWrite(stateFile(current), data);
            if (show) toast("Resume point saved locally.");
        } catch (Exception e) {
            android.util.Log.e("Console", "Resume save failed", e);
            if (show) showError("Could not save resume point", e);
        }
    }

    private File romDir() { File f = new File(getFilesDir(), "cartridges"); f.mkdirs(); return f; }
    private File saveDir() { File f = new File(getFilesDir(), "saves"); f.mkdirs(); return f; }
    private boolean isRom(File f) { return f.isFile() && f.getName().matches("[0-9a-f]{40}\\.(gba|gb|gbc)"); }
    private static String digest(File f) { return f.getName().split("\\.")[0]; }
    private File batteryFile(File f) { return new File(saveDir(), digest(f)+".sav"); }
    private File stateFile(File f) { return new File(saveDir(), digest(f)+".state"); }
    private String name(File f) { return prefs.getString("name."+digest(f), f.getName()); }
    private static void atomicWrite(File target, byte[] data) throws IOException {
        AtomicFile atomic = new AtomicFile(target);
        FileOutputStream output = atomic.startWrite();
        try { output.write(data); atomic.finishWrite(output); }
        catch (IOException e) { atomic.failWrite(output); throw e; }
    }
    private static byte[] readBounded(InputStream input, int max) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream(); byte[] b = new byte[65536]; int n;
        while ((n=input.read(b)) != -1) {
            if (n > max-out.size()) throw new IOException("File is too large.");
            out.write(b,0,n);
        }
        return out.toByteArray();
    }
    private String displayName(Uri uri) {
        try (Cursor c = getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst()) return c.getString(0);
        } catch (RuntimeException ignored) {}
        return uri.getLastPathSegment() == null ? "cartridge.gba" : uri.getLastPathSegment();
    }
    private void pickRom() {
        busy = true; stopPlayback(true);
        Intent i = new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE);
        try { startActivityForResult(i,PICK_ROM); }
        catch (RuntimeException e) { busy = false; startPlayback(); showError("File picker unavailable", e); }
    }
    private void importRom(Uri uri) {
        busy = true; stopPlayback(true);
        status.setText("Importing cartridge…");
        imports.execute(() -> {
            File temp = null;
            try {
                String title = displayName(uri);
                String lower = title.toLowerCase(Locale.ROOT);
                String ext = lower.endsWith(".gba") ? ".gba" : lower.endsWith(".gbc") ? ".gbc" : lower.endsWith(".gb") ? ".gb" : "";
                if (ext.isEmpty()) throw new IOException("Choose an unzipped .gba, .gbc or .gb file.");
                MessageDigest hash = MessageDigest.getInstance("SHA-1");
                temp = File.createTempFile("incoming-",ext,romDir());
                long total = 0;
                try (InputStream input = getContentResolver().openInputStream(uri); FileOutputStream out = new FileOutputStream(temp)) {
                    if (input == null) throw new IOException("File cannot be read.");
                    byte[] data = new byte[65536]; int n;
                    while ((n=input.read(data)) != -1) {
                        total += n;
                        if (total > 32L*1024*1024) throw new IOException("Cartridge exceeds 32 MB.");
                        hash.update(data,0,n); out.write(data,0,n);
                    }
                }
                if (total < 192) throw new IOException("Cartridge is too short.");
                StringBuilder key = new StringBuilder();
                for (byte b : hash.digest()) key.append(String.format(Locale.ROOT,"%02x",b & 255));
                File rom = new File(romDir(),key+ext);
                if (!rom.exists() && !temp.renameTo(rom)) throw new IOException("Could not store cartridge.");
                runOnUiThread(() -> {
                    if (destroyed) return;
                    prefs.edit().putString("name."+digest(rom),title).apply();
                    busy = false;
                    openGame(rom,true);
                });
            } catch (Exception e) {
                runOnUiThread(() -> { if (!destroyed) { busy = false; updateLabels(); showError("Import failed",e); startPlayback(); } });
            } finally { if (temp != null) temp.delete(); }
        });
    }
    private void library() {
        if (busy) return;
        File[] entries = romDir().listFiles(this::isRom);
        if (entries == null || entries.length == 0) { pickRom(); return; }
        Arrays.sort(entries, Comparator.comparing(this::name, String.CASE_INSENSITIVE_ORDER));
        String[] names = new String[entries.length+1]; names[0]="Import another ROM…";
        for (int i=0; i<entries.length; i++) names[i+1]=name(entries[i]);
        busy = true; stopPlayback(true);
        final boolean[] selected = {false};
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle("Cartridge library")
            .setItems(names,(d,index) -> { selected[0]=true; if(index==0) pickRom(); else { busy=false; openGame(entries[index-1],true); } })
            .setNegativeButton("Close",null).create();
        dialog.setOnDismissListener(d -> { if(!selected[0]) { busy=false; startPlayback(); } });
        dialog.show();
    }
    private void exportBattery() {
        if (current == null || busy) return;
        exportData=NativeBridge.batterySave();
        if (exportData==null || exportData.length==0) { toast("No battery save yet. Save in the game first."); return; }
        busy=true; stopPlayback(true);
        String filename=name(current).replaceFirst("\\.[^.]+$", "")+".sav";
        Intent i=new Intent(Intent.ACTION_CREATE_DOCUMENT).setType("application/octet-stream")
            .addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_TITLE,filename);
        try { startActivityForResult(i,EXPORT_SAVE); }
        catch (RuntimeException e) { exportData=null; busy=false; startPlayback(); showError("Export failed",e); }
    }
    private void chooseBattery() {
        if(current==null || busy) return;
        new AlertDialog.Builder(this).setTitle("Import battery save?")
            .setMessage("Use a raw .sav for this exact game. The current battery save and resume state will be backed up locally. The cartridge will restart from the imported save.")
            .setNegativeButton("Cancel",null).setPositiveButton("Choose file",(d,w)->{
                busy=true;stopPlayback(true);
                Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE);
                try { startActivityForResult(i,IMPORT_SAVE); }
                catch (RuntimeException e) { busy=false; startPlayback(); showError("Import failed",e); }
            }).show();
    }
    private void importBattery(Uri uri) throws IOException {
        if(current==null) throw new IOException("Open the matching cartridge first.");
        byte[] data;
        try(InputStream in=getContentResolver().openInputStream(uri)) {
            if(in==null) throw new IOException("Cannot read save."); data=readBounded(in,1024*1024);
        }
        if(data.length==0) throw new IOException("Save is empty.");
        File rom=current, battery=batteryFile(rom), state=stateFile(rom);
        stopPlayback(true); NativeBridge.close(); current=null;
        String stamp=".backup-"+System.currentTimeMillis();
        boolean replaced=false;
        try {
            if(battery.isFile()) Files.copy(battery.toPath(),new File(battery.getPath()+stamp).toPath());
            if(state.isFile()) Files.copy(state.toPath(),new File(state.getPath()+stamp).toPath());
            atomicWrite(battery,data); replaced=true;
            if(state.exists() && !state.delete()) throw new IOException("Could not retire previous resume point.");
        } finally {
            busy=false; openGame(rom,!replaced);
        }
    }
    @Override protected void onActivityResult(int request,int result,Intent data) {
        super.onActivityResult(request,result,data);
        if(request!=PICK_ROM && request!=EXPORT_SAVE && request!=IMPORT_SAVE) return;
        if(result!=RESULT_OK || data==null || data.getData()==null) { exportData=null;busy=false;startPlayback();return; }
        Uri uri=data.getData();
        if(request==PICK_ROM){ importRom(uri);return; }
        try {
            if(request==EXPORT_SAVE) {
                if(exportData==null) throw new IOException("No pending save.");
                try(OutputStream out=getContentResolver().openOutputStream(uri,"wt")) {
                    if(out==null) throw new IOException("Cannot write save."); out.write(exportData);
                }
                toast("Battery save exported.");
            } else { importBattery(uri); toast("Battery save imported. Load it in the game."); }
        } catch(Exception e) { showError("Save transfer failed",e); }
        finally { exportData=null;busy=false;startPlayback(); }
    }

    private void cheatEditor() {
        if (current==null || busy || width!=240) { toast("Cheat entry is available for GBA cartridges."); return; }
        busy=true;stopPlayback(true);
        String key="cheats."+digest(current);
        LinearLayout form=new LinearLayout(this);form.setOrientation(LinearLayout.VERTICAL);form.setPadding(dp(20),0,dp(20),0);
        TextView help=new TextView(this);help.setText("One code per line. Back up your save first: cheats may change it permanently. Codes are never enabled automatically.");form.addView(help);
        Spinner formats=new Spinner(this);
        ArrayAdapter<String> options=new ArrayAdapter<>(this,android.R.layout.simple_spinner_dropdown_item,new String[]{"Auto detect","CodeBreaker","GameShark","Action Replay"});
        formats.setAdapter(options);formats.setSelection(Math.max(0,Math.min(3,prefs.getInt(key+".format",0))));form.addView(formats);
        EditText edit=new EditText(this);edit.setHint("Paste your own codes");edit.setTypeface(Typeface.MONOSPACE);edit.setMinLines(4);edit.setGravity(Gravity.TOP);edit.setText(prefs.getString(key,""));
        edit.setInputType(android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE|android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS|android.text.InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS);form.addView(edit);
        AlertDialog dialog=new AlertDialog.Builder(this).setTitle("GBA cheat codes").setView(form)
            .setPositiveButton("Enable",null).setNeutralButton("Disable all",null).setNegativeButton("Cancel",null).create();
        dialog.setOnDismissListener(d->{busy=false;updateLabels();startPlayback();});dialog.show();
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{
            try {
                int format=formats.getSelectedItemPosition();String lines=CheatCodes.normalize(edit.getText().toString(),format);
                if(!NativeBridge.setCheats(lines,format)) throw new IllegalArgumentException("The core rejected this group. Check its code format and ROM revision.");
                prefs.edit().putString(key,lines).putInt(key+".format",format).apply();cheats=true;dialog.dismiss();
            } catch(IllegalArgumentException e){edit.setError(e.getMessage());}
        });
        dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener(v->{
            if(NativeBridge.setCheats("",0)){cheats=false;dialog.dismiss();}else edit.setError("Could not disable group.");
        });
    }

    private int dp(float n){ return Math.round(n*getResources().getDisplayMetrics().density); }
    private GradientDrawable shape(int fill,int radius){ GradientDrawable d=new GradientDrawable();d.setColor(fill);d.setCornerRadius(dp(radius));return d; }
    private Button button(String text,int color){ Button b=new Button(this);b.setText(text);b.setAllCaps(false);b.setTextColor(INK);b.setTextSize(14);b.setMinWidth(0);b.setMinimumWidth(0);b.setMinHeight(0);b.setMinimumHeight(0);b.setPadding(dp(8),0,dp(8),0);b.setBackground(shape(color,13));return b; }
    private LinearLayout row(){ LinearLayout l=new LinearLayout(this);l.setGravity(Gravity.CENTER);return l; }
    private void addButton(LinearLayout row,Button b,int w,int h){ LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(dp(w),dp(h));p.setMargins(dp(3),dp(3),dp(3),dp(3));row.addView(b,p); }
    private Button key(String label,int bit){
        Button b=button(label,PANEL);b.setContentDescription(label);
        b.setOnTouchListener((v,event)->{
            int a=event.getActionMasked();
            if(a==MotionEvent.ACTION_DOWN){if(running){touchHeld|=bit;taps|=bit;}v.setAlpha(0.60f);return true;}
            if(a==MotionEvent.ACTION_UP || a==MotionEvent.ACTION_CANCEL){touchHeld&=~bit;v.setAlpha(1);v.performClick();return true;}
            return true;
        });return b;
    }
    private LinearLayout dpad(){
        LinearLayout col=new LinearLayout(this);col.setOrientation(LinearLayout.VERTICAL);col.setGravity(Gravity.CENTER);
        LinearLayout upper=row();addButton(upper,key("▲",64),54,50);col.addView(upper);
        LinearLayout middle=row();addButton(middle,key("◀",32),54,50);View dot=new View(this);dot.setBackground(shape(0xff34545c,13));middle.addView(dot,new LinearLayout.LayoutParams(dp(46),dp(46)));addButton(middle,key("▶",16),54,50);col.addView(middle);
        LinearLayout lower=row();addButton(lower,key("▼",128),54,50);col.addView(lower);return col;
    }
    private LinearLayout actions(){
        LinearLayout col=new LinearLayout(this);col.setOrientation(LinearLayout.VERTICAL);col.setGravity(Gravity.CENTER);
        LinearLayout upper=row();addButton(upper,key("A",1),66,60);col.addView(upper);
        LinearLayout lower=row();addButton(lower,key("B",2),66,60);col.addView(lower);return col;
    }
    private void disposeLiveSurface(){
        graphicsGeneration++;
        if(liveSurface!=null){if(resumed)liveSurface.onPause();if(displayRegion!=null)displayRegion.removeView(liveSurface);liveSurface=null;}
    }
    private void setLiveMode(boolean enabled){
        if(enabled&&(current==null||!GraphicsLabActivity.supported(this))){toast("The live 3D display needs an OpenGL ES 3 device and an open cartridge.");return;}
        liveMode=enabled;disposeLiveSurface();
        if(displayRegion==null)return;
        screen.setVisibility(enabled?View.GONE:View.VISIBLE);
        if(enabled){
            final int generation=graphicsGeneration;
            liveSurface=new GraphicsSurface(this,SceneModel.liveDisplay(),new GraphicsSurface.Listener(){
                @Override public void ready(){if(generation==graphicsGeneration)updateLabels();}
                @Override public void failed(String reason){if(!destroyed&&generation==graphicsGeneration){setLiveMode(false);toast("3D display unavailable; returned to Classic. "+reason);}}
            });
            displayRegion.addView(liveSurface,new FrameLayout.LayoutParams(-1,-1));
            if(!resumed)liveSurface.onPause();
            if(pixels!=null)liveSurface.present(width,height,pixels,nativeTick);
        }else if(pixels!=null)screen.show(pixels);
        updateLabels();
    }
    private void buildUi(){
        disposeLiveSurface();
        boolean wide=getResources().getConfiguration().orientation==Configuration.ORIENTATION_LANDSCAPE;
        LinearLayout root=new LinearLayout(this);root.setOrientation(LinearLayout.VERTICAL);root.setBackgroundColor(BG);
        root.setPadding(dp(10),dp(6),dp(10),dp(6));
        root.setOnApplyWindowInsetsListener((v,insets)->{
            int l,t,r,b;if(Build.VERSION.SDK_INT>=30){android.graphics.Insets i=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());l=i.left;t=i.top;r=i.right;b=i.bottom;}
            else {l=insets.getSystemWindowInsetLeft();t=insets.getSystemWindowInsetTop();r=insets.getSystemWindowInsetRight();b=insets.getSystemWindowInsetBottom();}
            // Target 35 lays out edge-to-edge on Android 15+. Older systems inset the window for us.
            if(Build.VERSION.SDK_INT>=35)v.setPadding(l+dp(10),t+dp(6),r+dp(10),b+dp(6));return insets;
        });
        LinearLayout header=row();header.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout info=new LinearLayout(this);info.setOrientation(LinearLayout.VERTICAL);
        title=new TextView(this);title.setTextColor(INK);title.setTextSize(19);title.setTypeface(Typeface.DEFAULT,Typeface.BOLD);title.setSingleLine(true);title.setEllipsize(android.text.TextUtils.TruncateAt.END);info.addView(title);
        status=new TextView(this);status.setTextColor(ACCENT);status.setTextSize(12);info.addView(status);
        header.addView(info,new LinearLayout.LayoutParams(0,ViewGroup.LayoutParams.WRAP_CONTENT,1));
        Button lib=button("Library",PANEL);lib.setOnClickListener(v->library());addButton(header,lib,78,44);
        speedButton=button("1×",PANEL);speedButton.setOnClickListener(v->speedMenu());addButton(header,speedButton,55,44);
        menuButton=button("⋯",PANEL);menuButton.setContentDescription("Game options");menuButton.setOnClickListener(v->optionsMenu());addButton(header,menuButton,43,44);root.addView(header);
        screen=new GameScreen(this);screen.configure(width,height);if(pixels!=null)screen.show(pixels);
        displayRegion=new FrameLayout(this);displayRegion.addView(screen,new FrameLayout.LayoutParams(-1,-1));
        if(wide){LinearLayout play=row();play.addView(dpad(),new LinearLayout.LayoutParams(dp(176),ViewGroup.LayoutParams.MATCH_PARENT));play.addView(displayRegion,new LinearLayout.LayoutParams(0,ViewGroup.LayoutParams.MATCH_PARENT,1));play.addView(actions(),new LinearLayout.LayoutParams(dp(90),ViewGroup.LayoutParams.MATCH_PARENT));root.addView(play,new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,0,1));}
        else {root.addView(displayRegion,new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,0,1));LinearLayout deck=row();deck.addView(dpad());View spacer=new View(this);deck.addView(spacer,new LinearLayout.LayoutParams(0,1,1));deck.addView(actions());root.addView(deck);}
        LinearLayout bottom=row();addButton(bottom,key("L",512),55,42);addButton(bottom,key("Select",4),70,42);addButton(bottom,key("Start",8),70,42);addButton(bottom,key("R",256),55,42);root.addView(bottom);
        setContentView(root);root.requestApplyInsets();updateLabels();if(liveMode&&current!=null)setLiveMode(true);
    }
    private void updateLabels(){if(title==null)return;title.setText(current==null?"Console 3D Lab":name(current));status.setText(current==null?"Classic · 3D renderer lab available":(liveMode?"3D display demo · ":"Classic · ")+speedLabel(speed)+(speed>1?" · muted":"")+(cheats?" · cheats on":""));speedButton.setText(speedLabel(speed));speedButton.setEnabled(current!=null);}
    private static String speedLabel(double n){return n==(int)n?((int)n)+"×":n+"×";}
    private void speedMenu(){if(current==null||busy)return;PopupMenu menu=new PopupMenu(this,speedButton);for(int i=0;i<SPEEDS.length;i++)menu.getMenu().add(0,i,i,speedLabel(SPEEDS[i])+(SPEEDS[i]==speed?" ✓":""));menu.setOnMenuItemClickListener(item->{setSpeed(SPEEDS[item.getItemId()]);return true;});menu.show();}
    private void optionsMenu(){if(busy)return;PopupMenu m=new PopupMenu(this,menuButton);m.getMenu().add(0,1,1,"Import ROM");m.getMenu().add(0,2,2,"Save resume point");m.getMenu().add(0,3,3,"Cheat codes");m.getMenu().add(0,4,4,"Export battery save");m.getMenu().add(0,5,5,"Import battery save");m.getMenu().add(0,6,6,"About this alpha");m.getMenu().add(0,7,7,"3D graphics lab / Open GLB");m.getMenu().add(0,8,8,liveMode?"Return to Classic display":"Live 3D display (experimental)");m.getMenu().findItem(8).setEnabled(current!=null);for(int i=2;i<=5;i++)m.getMenu().findItem(i).setEnabled(current!=null&&(i!=3||width==240));m.setOnMenuItemClickListener(item->{switch(item.getItemId()){case 1:pickRom();break;case 2:saveResume(true);break;case 3:cheatEditor();break;case 4:exportBattery();break;case 5:chooseBattery();break;case 6:new AlertDialog.Builder(this).setTitle("Console 3D Lab alpha").setMessage("Independent personal-use host using mGBA 0.10.5 and the superdream core interface. The OpenGL ES 3 lab renders original sample geometry and local static GLB models. The live 3D display is a texture on 3D geometry, not enhanced game scenery. No ROMs or game artwork are included.").setPositiveButton("OK",null).show();break;case 7:startActivity(new Intent(this,GraphicsLabActivity.class));break;case 8:setLiveMode(!liveMode);break;}return true;});m.show();}
    private static int bit(int key){switch(key){case KeyEvent.KEYCODE_BUTTON_A:case KeyEvent.KEYCODE_Z:return 1;case KeyEvent.KEYCODE_BUTTON_B:case KeyEvent.KEYCODE_X:return 2;case KeyEvent.KEYCODE_BUTTON_SELECT:case KeyEvent.KEYCODE_SHIFT_RIGHT:return 4;case KeyEvent.KEYCODE_BUTTON_START:case KeyEvent.KEYCODE_ENTER:return 8;case KeyEvent.KEYCODE_DPAD_RIGHT:return 16;case KeyEvent.KEYCODE_DPAD_LEFT:return 32;case KeyEvent.KEYCODE_DPAD_UP:return 64;case KeyEvent.KEYCODE_DPAD_DOWN:return 128;case KeyEvent.KEYCODE_BUTTON_R1:case KeyEvent.KEYCODE_S:return 256;case KeyEvent.KEYCODE_BUTTON_L1:case KeyEvent.KEYCODE_A:return 512;default:return 0;}}
    @Override public boolean dispatchKeyEvent(KeyEvent event){int b=bit(event.getKeyCode());if(b!=0&&running&&!busy){if(event.getAction()==KeyEvent.ACTION_DOWN){if((keyHeld&b)==0)taps|=b;keyHeld|=b;}else if(event.getAction()==KeyEvent.ACTION_UP)keyHeld&=~b;return true;}return super.dispatchKeyEvent(event);}
    @Override public boolean onGenericMotionEvent(MotionEvent e){if(running&&!busy&&e.isFromSource(InputDevice.SOURCE_JOYSTICK)&&e.getAction()==MotionEvent.ACTION_MOVE){float x=e.getAxisValue(MotionEvent.AXIS_HAT_X),y=e.getAxisValue(MotionEvent.AXIS_HAT_Y);if(Math.abs(x)<0.4)x=e.getAxisValue(MotionEvent.AXIS_X);if(Math.abs(y)<0.4)y=e.getAxisValue(MotionEvent.AXIS_Y);int next=(x>0.45?16:x< -0.45?32:0)|(y>0.45?128:y< -0.45?64:0);taps|=next&~axisHeld;axisHeld=next;return true;}return super.onGenericMotionEvent(e);}
    private void toast(String s){Toast.makeText(this,s,Toast.LENGTH_LONG).show();}
    private void showError(String title,Exception e){new AlertDialog.Builder(this).setTitle(title).setMessage(e.getMessage()==null?e.toString():e.getMessage()).setPositiveButton("OK",null).show();}
}
