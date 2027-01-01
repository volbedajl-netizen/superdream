package org.personal.gameconsole.android;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.opengl.GLES30;
import android.opengl.GLSurfaceView;
import android.opengl.GLUtils;
import android.opengl.Matrix;
import android.view.MotionEvent;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.nio.IntBuffer;
import java.util.ArrayList;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import javax.microedition.khronos.egl.EGLConfig;
import javax.microedition.khronos.opengles.GL10;

/** OpenGL ES 3 backend. GL objects and bitmap decoding are confined to the GL thread. */
final class GraphicsSurface extends GLSurfaceView {
    interface Listener { void ready(); void failed(String reason); }
    private final Backend backend;
    private float lastX,lastY;
    GraphicsSurface(Context context,SceneModel scene,Listener listener){
        super(context);setEGLContextClientVersion(3);setEGLConfigChooser(8,8,8,8,24,0);setPreserveEGLContextOnPause(true);
        backend=new Backend(scene,listener);setRenderer(backend);setRenderMode(RENDERMODE_WHEN_DIRTY);setContentDescription("Experimental 3D graphics display; drag to orbit camera");
    }
    void setScene(SceneModel scene){backend.desired.set(scene);resetCamera();requestRender();}
    void resetCamera(){SceneModel s=backend.desired.get();backend.yaw=s.live?0f:26f;backend.pitch=s.live?4f:20f;requestRender();}
    void present(int width,int height,int[] pixels,long tick){
        if(width<=0||height<=0||pixels==null||pixels.length!=width*height||pixels.length>256*224)return;
        int[] owned=backend.spare.getAndSet(null);if(owned==null||owned.length!=pixels.length)owned=new int[pixels.length];
        System.arraycopy(pixels,0,owned,0,pixels.length);
        Frame previous=backend.latest.getAndSet(new Frame(width,height,owned,tick));
        if(previous!=null)backend.spare.compareAndSet(null,previous.argb);
        requestRender();
    }
    @Override public boolean onTouchEvent(MotionEvent e){
        if(e.getActionMasked()==MotionEvent.ACTION_DOWN){lastX=e.getX();lastY=e.getY();return true;}
        if(e.getActionMasked()==MotionEvent.ACTION_MOVE){float x=e.getX(),y=e.getY();backend.yaw+=(x-lastX)*.35f;backend.pitch=Math.max(-35,Math.min(65,backend.pitch+(y-lastY)*.25f));lastX=x;lastY=y;requestRender();return true;}
        if(e.getActionMasked()==MotionEvent.ACTION_UP){performClick();return true;}return true;
    }
    @Override public boolean performClick(){super.performClick();return true;}
    private static final class Frame {final int w,h;final int[] argb;final long tick;Frame(int w,int h,int[] p,long t){this.w=w;this.h=h;argb=p;tick=t;}}
    private static final class GpuMesh {int vao,vbo,ebo,count;}
    private static final class Draw {final SceneModel.Part part;final GpuMesh mesh;final int texture;Draw(SceneModel.Part p,GpuMesh m,int t){part=p;mesh=m;texture=t;}}

    private final class Backend implements GLSurfaceView.Renderer {
        final AtomicReference<SceneModel> desired;
        final AtomicReference<Frame> latest=new AtomicReference<>();
        final AtomicReference<int[]> spare=new AtomicReference<>();
        final Listener listener;
        volatile float yaw,pitch;
        private SceneModel active;
        private final IdentityHashMap<SceneModel.Mesh,GpuMesh> geometries=new IdentityHashMap<>();
        private final IdentityHashMap<SceneModel.Material,Integer> textures=new IdentityHashMap<>();
        private final List<Draw> draws=new ArrayList<>();
        private int program,liveTexture,liveW,liveH,viewW=1,viewH=1,texturePixels;
        private int modelLoc,vpLoc,colorLoc,texturedLoc,unlitLoc,cutoffLoc;
        private boolean failed,reported;
        private ByteBuffer rgba;
        private long displayedTick=-1;
        private final float[] projection=new float[16],view=new float[16],vp=new float[16];
        Backend(SceneModel scene,Listener listener){this.listener=listener;desired=new AtomicReference<>(scene);yaw=scene.live?0:26;pitch=scene.live?4:20;}
        @Override public void onSurfaceCreated(GL10 unused,EGLConfig config){
            // The old names belong to the old EGL context. Do not delete them in this one.
            geometries.clear();textures.clear();draws.clear();active=null;liveTexture=liveW=liveH=0;reported=false;failed=false;
            try{
                program=link(VERTEX,FRAGMENT);modelLoc=uniform("uModel");vpLoc=uniform("uVP");colorLoc=uniform("uColor");texturedLoc=uniform("uTextured");unlitLoc=uniform("uUnlit");cutoffLoc=uniform("uCutoff");
                GLES30.glUseProgram(program);GLES30.glUniform1i(uniform("uTexture"),0);GLES30.glEnable(GLES30.GL_DEPTH_TEST);GLES30.glDepthFunc(GLES30.GL_LEQUAL);GLES30.glDisable(GLES30.GL_CULL_FACE);
                GLES30.glClearColor(.035f,.065f,.085f,1);liveTexture=newTexture(true);
                ByteBuffer blank=ByteBuffer.allocateDirect(4);blank.put(new byte[]{8,15,18,(byte)255}).position(0);
                GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D,0,GLES30.GL_RGBA,1,1,0,GLES30.GL_RGBA,GLES30.GL_UNSIGNED_BYTE,blank);
                check("Renderer initialization");
            }catch(RuntimeException e){error(e);}
        }
        @Override public void onSurfaceChanged(GL10 unused,int w,int h){viewW=Math.max(1,w);viewH=Math.max(1,h);GLES30.glViewport(0,0,viewW,viewH);}
        @Override public void onDrawFrame(GL10 unused){
            GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT|GLES30.GL_DEPTH_BUFFER_BIT);if(failed)return;
            try{
                SceneModel next=desired.get();if(active!=next){releaseScene();uploadScene(next);active=next;}
                Frame f=latest.getAndSet(null);if(f!=null){try{if(active.live)uploadFrame(f);}finally{spare.compareAndSet(null,f.argb);}}
                GLES30.glUseProgram(program);camera(active.live);GLES30.glUniformMatrix4fv(vpLoc,1,false,vp,0);GLES30.glActiveTexture(GLES30.GL_TEXTURE0);
                for(Draw d:draws){SceneModel.Material m=d.part.material;float[] transform=d.part.transform;
                    if(m.live&&liveW>0&&liveH>0){float aspect=(float)liveW/liveH;float halfW=Math.min(1.85f,1.23f*aspect),halfH=halfW/aspect;transform=SceneModel.trs(0,0,.034f,halfW,halfH,1);}
                    GLES30.glUniformMatrix4fv(modelLoc,1,false,transform,0);GLES30.glUniform4fv(colorLoc,1,m.color,0);GLES30.glUniform1i(unlitLoc,m.unlit?1:0);GLES30.glUniform1f(cutoffLoc,m.alphaCutoff);
                    int texture=m.live?liveTexture:d.texture;GLES30.glUniform1i(texturedLoc,texture!=0?1:0);GLES30.glBindTexture(GLES30.GL_TEXTURE_2D,texture);
                    GLES30.glBindVertexArray(d.mesh.vao);GLES30.glDrawElements(GLES30.GL_TRIANGLES,d.mesh.count,GLES30.GL_UNSIGNED_INT,0);
                }
                GLES30.glBindVertexArray(0);check("3D scene draw");
                if(!reported){reported=true;GraphicsSurface.this.post(()->listener.ready());}
            }catch(RuntimeException e){error(e);}
        }
        private void camera(boolean live){
            float aspect=(float)viewW/viewH,radius=live?6.5f:5.6f;
            // Keep the whole scene visible in tall portrait display regions.
            if(aspect<1)radius/=Math.max(.42f,aspect);
            double y=Math.toRadians(yaw),p=Math.toRadians(pitch);float x=(float)(radius*Math.cos(p)*Math.sin(y)),h=(float)(radius*Math.sin(p)),z=(float)(radius*Math.cos(p)*Math.cos(y));
            Matrix.perspectiveM(projection,0,live?40:44,aspect,.05f,100f);Matrix.setLookAtM(view,0,x,h,z,0,live?-.1f:0,0,0,1,0);Matrix.multiplyMM(vp,0,projection,0,view,0);
        }
        private void uploadScene(SceneModel scene){
            texturePixels=0;for(SceneModel.Part p:scene.parts){GpuMesh mesh=geometries.get(p.mesh);if(mesh==null){mesh=uploadMesh(p.mesh);geometries.put(p.mesh,mesh);}int texture=0;
                if(p.material.image!=null){Integer prior=textures.get(p.material);if(prior==null){prior=uploadTexture(p.material.image);textures.put(p.material,prior);}texture=prior;}
                draws.add(new Draw(p,mesh,texture));
            }check("Mesh and material upload");
        }
        private GpuMesh uploadMesh(SceneModel.Mesh m){
            GpuMesh gpu=new GpuMesh();int[] names=new int[2],vao=new int[1];GLES30.glGenVertexArrays(1,vao,0);GLES30.glGenBuffers(2,names,0);gpu.vao=vao[0];gpu.vbo=names[0];gpu.ebo=names[1];gpu.count=m.indices.length;
            FloatBuffer v=ByteBuffer.allocateDirect(m.vertices.length*4).order(ByteOrder.nativeOrder()).asFloatBuffer();v.put(m.vertices).position(0);
            IntBuffer i=ByteBuffer.allocateDirect(m.indices.length*4).order(ByteOrder.nativeOrder()).asIntBuffer();i.put(m.indices).position(0);
            GLES30.glBindVertexArray(gpu.vao);GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER,gpu.vbo);GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER,m.vertices.length*4,v,GLES30.GL_STATIC_DRAW);
            GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER,gpu.ebo);GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER,m.indices.length*4,i,GLES30.GL_STATIC_DRAW);
            GLES30.glEnableVertexAttribArray(0);GLES30.glVertexAttribPointer(0,3,GLES30.GL_FLOAT,false,32,0);
            GLES30.glEnableVertexAttribArray(1);GLES30.glVertexAttribPointer(1,3,GLES30.GL_FLOAT,false,32,12);
            GLES30.glEnableVertexAttribArray(2);GLES30.glVertexAttribPointer(2,2,GLES30.GL_FLOAT,false,32,24);GLES30.glBindVertexArray(0);return gpu;
        }
        private int uploadTexture(byte[] data){
            BitmapFactory.Options o=new BitmapFactory.Options();o.inJustDecodeBounds=true;BitmapFactory.decodeByteArray(data,0,data.length,o);
            if(o.outWidth<=0||o.outHeight<=0||o.outWidth>8192||o.outHeight>8192)throw new IllegalArgumentException("Invalid or oversized texture");
            o.inJustDecodeBounds=false;o.inSampleSize=1;while(Math.max(o.outWidth,o.outHeight)/o.inSampleSize>2048)o.inSampleSize*=2;
            Bitmap bitmap=BitmapFactory.decodeByteArray(data,0,data.length,o);if(bitmap==null)throw new IllegalArgumentException("Texture could not be decoded");
            try{texturePixels+=bitmap.getWidth()*bitmap.getHeight();if(texturePixels>16_000_000)throw new IllegalArgumentException("Model exceeds texture memory budget");int id=newTexture(false);GLUtils.texImage2D(GLES30.GL_TEXTURE_2D,0,bitmap,0);return id;}finally{bitmap.recycle();}
        }
        private void uploadFrame(Frame f){
            if(rgba==null||rgba.capacity()<f.argb.length*4)rgba=ByteBuffer.allocateDirect(f.argb.length*4);rgba.clear();
            for(int p:f.argb){rgba.put((byte)(p>>16));rgba.put((byte)(p>>8));rgba.put((byte)p);rgba.put((byte)255);}rgba.flip();
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D,liveTexture);GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT,1);
            if(liveW!=f.w||liveH!=f.h){GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D,0,GLES30.GL_RGBA,f.w,f.h,0,GLES30.GL_RGBA,GLES30.GL_UNSIGNED_BYTE,rgba);liveW=f.w;liveH=f.h;}
            else GLES30.glTexSubImage2D(GLES30.GL_TEXTURE_2D,0,0,0,f.w,f.h,GLES30.GL_RGBA,GLES30.GL_UNSIGNED_BYTE,rgba);
            displayedTick=f.tick; // presentation metadata, not emulation time
        }
        private int newTexture(boolean nearest){int[] a=new int[1];GLES30.glGenTextures(1,a,0);GLES30.glBindTexture(GLES30.GL_TEXTURE_2D,a[0]);int filter=nearest?GLES30.GL_NEAREST:GLES30.GL_LINEAR;GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D,GLES30.GL_TEXTURE_MIN_FILTER,filter);GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D,GLES30.GL_TEXTURE_MAG_FILTER,filter);GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D,GLES30.GL_TEXTURE_WRAP_S,GLES30.GL_CLAMP_TO_EDGE);GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D,GLES30.GL_TEXTURE_WRAP_T,GLES30.GL_CLAMP_TO_EDGE);return a[0];}
        private void releaseScene(){for(GpuMesh m:geometries.values()){GLES30.glDeleteVertexArrays(1,new int[]{m.vao},0);GLES30.glDeleteBuffers(2,new int[]{m.vbo,m.ebo},0);}for(int t:textures.values())GLES30.glDeleteTextures(1,new int[]{t},0);geometries.clear();textures.clear();draws.clear();}
        private int uniform(String name){int location=GLES30.glGetUniformLocation(program,name);if(location<0)throw new IllegalStateException("Missing shader uniform "+name);return location;}
        private void check(String stage){int e=GLES30.glGetError();if(e!=GLES30.GL_NO_ERROR)throw new IllegalStateException(stage+" failed: GL 0x"+Integer.toHexString(e));}
        private void error(RuntimeException e){failed=true;android.util.Log.e("Console3D","Renderer failure",e);GraphicsSurface.this.post(()->listener.failed(e.getMessage()==null?e.toString():e.getMessage()));}
    }
    private static int shader(int type,String source){int s=GLES30.glCreateShader(type);GLES30.glShaderSource(s,source);GLES30.glCompileShader(s);int[] ok=new int[1];GLES30.glGetShaderiv(s,GLES30.GL_COMPILE_STATUS,ok,0);if(ok[0]==0){String log=GLES30.glGetShaderInfoLog(s);GLES30.glDeleteShader(s);throw new IllegalStateException("Shader compilation: "+log);}return s;}
    private static int link(String vertex,String fragment){int a=shader(GLES30.GL_VERTEX_SHADER,vertex),b=shader(GLES30.GL_FRAGMENT_SHADER,fragment),program=GLES30.glCreateProgram();GLES30.glAttachShader(program,a);GLES30.glAttachShader(program,b);GLES30.glLinkProgram(program);GLES30.glDeleteShader(a);GLES30.glDeleteShader(b);int[] ok=new int[1];GLES30.glGetProgramiv(program,GLES30.GL_LINK_STATUS,ok,0);if(ok[0]==0)throw new IllegalStateException("Shader link: "+GLES30.glGetProgramInfoLog(program));return program;}
    private static final String VERTEX="""
        #version 300 es
        precision highp float;
        layout(location=0) in vec3 aPosition;
        layout(location=1) in vec3 aNormal;
        layout(location=2) in vec2 aUV;
        uniform mat4 uModel;
        uniform mat4 uVP;
        out vec3 vNormal;
        out vec2 vUV;
        void main(){vec4 p=uModel*vec4(aPosition,1.0);gl_Position=uVP*p;vNormal=normalize(mat3(transpose(inverse(uModel)))*aNormal);vUV=aUV;}
        """;
    private static final String FRAGMENT="""
        #version 300 es
        precision highp float;
        in vec3 vNormal;
        in vec2 vUV;
        uniform vec4 uColor;
        uniform sampler2D uTexture;
        uniform int uTextured;
        uniform int uUnlit;
        uniform float uCutoff;
        out vec4 frag;
        void main(){vec4 c=uColor;if(uTextured==1)c*=texture(uTexture,vUV);if(c.a<uCutoff)discard;vec3 n=normalize(vNormal);float light=uUnlit==1?1.0:0.42+0.58*max(dot(n,normalize(vec3(0.4,0.8,0.6))),0.0);frag=vec4(c.rgb*light,1.0);}
        """;
}
